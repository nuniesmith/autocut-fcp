import SwiftUI
import AVKit
import UniformTypeIdentifiers

@MainActor @Observable final class Studio {
    let player = AVPlayer()
    var source: URL?
    var duration = 0.0
    var mark = 0.0
    var end = 0.0
    var queue = [Span]()
    var suggestions = [Span]()
    var cuts = Set<Span>()
    var status = ""
    var progress: Float = 0
    var job: Task<Void, Never>?
    var busy: Bool { job != nil }
    var position: Double { min(duration, max(0, player.currentTime().seconds)) }

    func run(_ message: String, work: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        player.pause()
        status = message
        progress = 0
        job = Task {
            defer { job = nil }
            do { status = try await work() }
            catch { status = Task.isCancelled ? "Cancelled" : error.localizedDescription }
        }
    }

    func load(_ url: URL, framing: Framing) {
        run("Opening recording…") { [self] in
            let asset = AVURLAsset(url: url)
            let length = try await asset.load(.duration).seconds
            guard length.isFinite, length > 0, try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                return "Choose a video file with a playable video track."
            }
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = try framing.composition(asset)
            try Task.checkCancellation()
            source = url
            duration = length
            mark = 0
            end = length
            queue = []
            suggestions = []
            cuts = []
            player.replaceCurrentItem(with: item)
            return ""
        }
    }

    func scan() {
        guard let source else { return }
        run("Looking for still screens…") { [self] in
            suggestions = try await PhoneMovie.idle(AVURLAsset(url: source), duration: duration)
            cuts = []
            return suggestions.isEmpty ? "No idle sections found." : "Check sections to remove. Audio will also be cut."
        }
    }

    func export(_ ranges: [Span], framing: Framing, mute: Bool) {
        guard let source else { return }
        let parts = ranges.map { $0.keeping(excluding: Array(cuts)) }
        guard !parts.contains(where: { $0.isEmpty }) else { status = "Idle cuts remove an entire clip. Uncheck some cuts."; return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        run("Exporting 4K ProRes…") { [self] in
            let asset = AVURLAsset(url: source)
            let base = source.deletingPathExtension().lastPathComponent
            var files = [URL]()
            for (index, spans) in parts.enumerated() {
                try Task.checkCancellation()
                let name = base + String(format: "-B-Roll-%02d", index + 1)
                var url = folder.appendingPathComponent(name + ".mov")
                var suffix = 1
                while FileManager.default.fileExists(atPath: url.path) {
                    suffix += 1
                    url = folder.appendingPathComponent("\(name) (\(suffix)).mov")
                }
                try await PhoneMovie.export(asset, spans: spans, framing: framing, mute: mute, to: url) { value in
                    self.progress = (Float(index) + value) / Float(parts.count)
                }
                files.append(url)
            }
            NSWorkspace.shared.activateFileViewerSelecting(files)
            return "Exported \(files.count) to \(folder.lastPathComponent)."
        }
    }
}

private struct PhonePreview: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

struct StudioView: View {
    @Bindable var studio: Studio
    @AppStorage("phoneTransparent") var transparent = false
    @AppStorage("phoneMuted") var muted = false
    @AppStorage("phoneZoom") var zoom = 1.0
    @AppStorage("phoneX") var x = 0.0
    @AppStorage("phoneY") var y = 0.0
    private var framing: Framing { Framing(zoom: zoom, x: x, y: y, transparent: transparent) }

    private func time(_ value: Double) -> String {
        String(format: "%02d:%05.2f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(studio.source?.lastPathComponent ?? "B-Roll Studio").font(.headline).lineLimit(1)
                Spacer()
                Button("Open video…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.movie]
                    if panel.runModal() == .OK, let url = panel.url { studio.load(url, framing: framing) }
                }.disabled(studio.busy)
            }
            if studio.source == nil {
                ContentUnavailableView("Drop a screen recording here", systemImage: "iphone.gen3",
                    description: Text("Frame your video in a phone and export 4K clips for Final Cut Pro."))
            } else {
                PhonePreview(player: studio.player).aspectRatio(16/9, contentMode: .fit).frame(maxHeight: 300)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button("In  \(time(studio.mark))") { studio.mark = studio.position }
                            Button("Out  \(time(studio.end))") { studio.end = studio.position }
                            Spacer()
                            Button("Add clip") { studio.queue.append(studio.mark..<studio.end) }
                                .disabled(studio.end - studio.mark < 1/30.0)
                        }.monospacedDigit()
                        ForEach(studio.queue.indices, id: \.self) { i in
                            HStack {
                                Text("\(i+1).")
                                jump(studio.queue[i])
                                Spacer()
                                Button("Remove") { studio.queue.remove(at: i) }
                            }
                        }
                        Divider()
                        HStack {
                            Toggle("Transparent", isOn: $transparent)
                            Toggle("Mute", isOn: $muted)
                            Spacer()
                            Text(transparent ? "ProRes 4444" : "ProRes 422").foregroundStyle(.secondary)
                        }
                        DisclosureGroup("Adjust framing") {
                            Slider(value: $zoom, in: 1...3) { Text("Zoom") }
                            Slider(value: $x, in: -1...1) { Text("Horizontal") }
                            Slider(value: $y, in: -1...1) { Text("Vertical") }
                            Button("Reset framing") { zoom = 1; x = 0; y = 0 }
                        }
                        Button("Find idle sections…") { studio.scan() }
                        ForEach(studio.suggestions, id: \.self) { span in
                            HStack {
                                Toggle("Remove", isOn: Binding(get: { studio.cuts.contains(span) }, set: { enabled in
                                    if enabled { studio.cuts.insert(span) } else { studio.cuts.remove(span) }
                                }))
                                jump(span)
                            }
                        }
                    }.padding(3)
                }.disabled(studio.busy)
                HStack {
                    Button("Export full video") { studio.export([0..<studio.duration], framing: framing, mute: muted) }
                    Spacer()
                    Button("Export clips (\(studio.queue.count))") { studio.export(studio.queue, framing: framing, mute: muted) }
                        .buttonStyle(.borderedProminent).disabled(studio.queue.isEmpty)
                }.disabled(studio.busy)
            }
            Text(studio.status).font(.callout).foregroundStyle(.secondary)
            if studio.busy {
                HStack { ProgressView(value: studio.progress); Button("Cancel") { studio.job?.cancel() } }
            }
        }
        .padding().frame(minWidth: 390, minHeight: 510)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !studio.busy else { return false }
            studio.load(url, framing: framing)
            return true
        }
        .onAppear { studio.player.isMuted = muted }
        .onDisappear { studio.player.pause() }
        .onChange(of: muted) { studio.player.isMuted = muted }
        .task(id: framing) {
            guard let item = studio.player.currentItem else { return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                item.videoComposition = try framing.composition(item.asset)
            } catch { if !Task.isCancelled { studio.status = error.localizedDescription } }
        }
    }

    private func jump(_ span: Span) -> some View {
        Button("\(time(span.lowerBound)) – \(time(span.upperBound))") {
            studio.player.pause()
            studio.player.seek(to: span.times.start, toleranceBefore: .zero, toleranceAfter: .zero)
        }.buttonStyle(.link).monospacedDigit()
    }
}
