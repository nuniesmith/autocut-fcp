// AutoCutPanel.swift — the window that appears inside Final Cut Pro
// (Window > Extensions > AutoCut). Add this file to the *extension* target.
//
// How it works:
//   1. You drag a project from the Final Cut browser onto the panel.
//   2. Final Cut hands over the project as FCPXML.
//   3. AutoCut reads each clip's audio, finds pauses and "um"/"uh", and builds a
//      new project with those parts cut out.
//   4. "Open in Final Cut Pro" imports it next to the original as "<name> (AutoCut)".
//      The original project is never changed.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AutoCutCore

// MARK: - View controller Final Cut loads

/// In the extension's Info.plist, under NSExtension, set
/// ProExtensionPrincipalViewControllerClass to AutoCutViewController.
@objc(AutoCutViewController)
final class AutoCutViewController: NSViewController {
    override func loadView() {
        let hosting = NSHostingView(rootView: AutoCutPanel())
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 560)
        view = hosting
        preferredContentSize = NSSize(width: 380, height: 560)
    }
}

// MARK: - State

@MainActor
final class AutoCutModel: ObservableObject {
    enum Phase {
        case idle
        case working(String)
        case done(AutoCutResult, URL)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var exportError: String?
    @Published var settings: AutoCutSettings {
        didSet { saveSettings() }
    }
    /// Comma-separated extra fillers, bound to a text field.
    @Published var extraFillersText: String {
        didSet {
            settings.extraFillers = extraFillersText.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// Kept between runs so the speech model only loads once.
    private var pipeline: AutoCutPipeline?
    private var pipelineModel: String?
    /// Bumped on every run, so a late progress message from an earlier run (or one
    /// that arrives after the result) can't put the panel back into "working".
    private var runID = 0

    private static let settingsKey = "AutoCutSettings"

    init() {
        var loaded = AutoCutSettings()
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(AutoCutSettings.self, from: data) {
            loaded = s
        }
        settings = loaded
        extraFillersText = loaded.extraFillers.joined(separator: ", ")
    }

    var isWorking: Bool { if case .working = phase { return true } else { return false } }
    var hasResult: Bool { if case .done = phase { return true } else { return false } }

    func process(fcpxml data: Data) {
        guard !isWorking else { return }
        exportError = nil
        phase = .working("Starting…")

        // Rebuild the pipeline only if the model changed.
        if pipeline == nil || pipelineModel != settings.model {
            pipeline = AutoCutPipeline.withWhisper(settings: settings)
            pipelineModel = settings.model
        }
        guard let pipeline else { return }
        pipeline.settings = settings
        runID += 1
        let run = runID

        Task {
            do {
                let result = try await pipeline.run(fcpxml: data) { message in
                    Task { @MainActor in
                        // Progress messages hop to the main actor separately and can
                        // arrive after the result; never let one undo .done/.failed.
                        guard self.runID == run, self.isWorking else { return }
                        self.phase = .working(message)
                    }
                }
                let url = try Self.writeTemporary(result)
                self.phase = .done(result, url)
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Imports the new project into Final Cut Pro.
    func openInFinalCut(_ url: URL) {
        exportError = nil
        let run = runID
        let ws = NSWorkspace.shared
        let app = ws.urlForApplication(withBundleIdentifier: "com.apple.FinalCut")
            ?? ws.urlForApplication(withBundleIdentifier: "com.apple.FinalCutTrial")
        guard let app else {
            exportError = "Couldn't find Final Cut Pro. Use \"Save XML…\" and import it with File > Import > XML."
            return
        }
        ws.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                Task { @MainActor in
                    guard self.runID == run, self.hasResult else { return }
                    self.exportError = "Final Cut didn't accept the file: \(error.localizedDescription). Try \"Save XML…\" instead."
                }
            }
        }
    }

    /// Fallback: save the .fcpxml somewhere and import it by hand.
    func saveAs(_ result: AutoCutResult, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [UTType(filenameExtension: "fcpxml") ?? .xml]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            try result.fcpxml.write(to: dest, options: .atomic)
            exportError = nil
        } catch {
            exportError = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func reset() { phase = .idle }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private static func writeTemporary(_ result: AutoCutResult) throws -> URL {
        let name = (result.report.projectNames.first ?? "AutoCut")
            .replacingOccurrences(of: "/", with: "-")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AutoCut", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name).appendingPathExtension("fcpxml")
        try result.fcpxml.write(to: url)
        return url
    }
}

// MARK: - UI

struct AutoCutPanel: View {
    @StateObject private var model = AutoCutModel()
    @State private var isTargeted = false

    static let models: [(id: String, label: String)] = [
        ("small.en", "Fast (small.en)"),
        ("large-v3-v20240930_626MB", "Most accurate (large v3)"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("AutoCut").font(.title2.bold())
            Text("Removes pauses and \"um\"/\"uh\" from a project. Your original project isn't changed.")
                .font(.callout).foregroundStyle(.secondary)

            if !model.hasResult { dropArea }

            GroupBox("Settings") {
                VStack(alignment: .leading, spacing: 10) {
                    labeledSlider("Cut pauses longer than", value: $model.settings.minPause, range: 0.3...2.0)
                    labeledSlider("Keep around speech", value: $model.settings.padding, range: 0.0...0.4)
                    Toggle("Cut filler words (um, uh, er, hmm)", isOn: $model.settings.cutFillers)
                    if model.settings.cutFillers {
                        Picker("Speech model", selection: $model.settings.model) {
                            ForEach(Self.models, id: \.id) { Text($0.label).tag($0.id) }
                        }
                        TextField("Also cut (comma-separated), e.g. you know, like", text: $model.extraFillersText)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(6)
            }
            .disabled(model.isWorking)

            status
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(minWidth: 340, minHeight: 500)
    }

    private var dropArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.5),
                              style: StrokeStyle(lineWidth: 2, dash: [6]))
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(isTargeted ? Color.accentColor.opacity(0.1) : Color.clear))
            VStack(spacing: 6) {
                Image(systemName: "scissors").font(.system(size: 28))
                Text(model.isWorking ? "Working…" : "Drag a project here")
                    .font(.headline)
                Text("from the Final Cut Pro browser, or drop an exported .fcpxml file")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
            FCPXMLDropZone(isTargeted: $isTargeted) { data in model.process(fcpxml: data) }
        }
        .frame(height: 130)
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .working(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout).lineLimit(3)
            }
        case .done(let result, let url):
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button("Open in Final Cut Pro") { model.openInFinalCut(url) }
                        .keyboardShortcut(.defaultAction)
                    Button("Save XML…") { model.saveAs(result, suggestedName: url.lastPathComponent) }
                    Spacer()
                    Button("Done") { model.reset() }
                }
                .controlSize(.small)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let message = model.exportError {
                            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                        Text(result.summary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.callout).textSelection(.enabled)
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                Button("OK") { model.reset() }
            }
        }
    }

    private func labeledSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f s", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.05)
        }
    }
}

// MARK: - Drop target

/// An AppKit drop target, because Final Cut hands over projects using its own
/// pasteboard type ("com.apple.finalcutpro.xml") that is filled in on demand.
struct FCPXMLDropZone: NSViewRepresentable {
    @Binding var isTargeted: Bool
    var onDrop: (Data) -> Void

    func makeNSView(context: Context) -> DropView {
        let v = DropView()
        v.onDrop = onDrop
        v.onTargetChange = { isTargeted = $0 }
        return v
    }

    func updateNSView(_ nsView: DropView, context: Context) {
        nsView.onDrop = onDrop
        nsView.onTargetChange = { isTargeted = $0 }
    }

    final class DropView: NSView {
        var onDrop: ((Data) -> Void)?
        var onTargetChange: ((Bool) -> Void)?

        /// Final Cut offers the unversioned type plus versioned ones, depending on release.
        static let fcpTypes: [NSPasteboard.PasteboardType] =
            [NSPasteboard.PasteboardType("com.apple.finalcutpro.xml")]
            + (9...14).map { NSPasteboard.PasteboardType("com.apple.finalcutpro.xml.v1-\($0)") }

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes(Self.fcpTypes + [.fileURL])
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            onTargetChange?(true)
            return .copy
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { onTargetChange?(false) }
        override func draggingEnded(_ sender: NSDraggingInfo) { onTargetChange?(false) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTargetChange?(false)
            let pb = sender.draggingPasteboard

            // 1. A project dragged straight from Final Cut.
            let offered = pb.types ?? []
            let fcpType = Self.fcpTypes.first { offered.contains($0) }
                ?? offered.first { $0.rawValue.hasPrefix("com.apple.finalcutpro.xml") }
            if let fcpType, let data = pb.data(forType: fcpType) ?? pb.string(forType: fcpType)?.data(using: .utf8) {
                onDrop?(data)
                return true
            }

            // 2. An exported .fcpxml file (or .fcpxmld bundle) from Finder.
            if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], var url = urls.first {
                if url.pathExtension == "fcpxmld" { url = url.appendingPathComponent("Info.fcpxml") }
                if let data = try? Data(contentsOf: url) {
                    onDrop?(data)
                    return true
                }
            }
            return false
        }
    }
}
