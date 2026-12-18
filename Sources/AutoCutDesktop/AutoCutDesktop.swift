import AutoCutPanelCheck
import Sparkle
import SwiftUI

@MainActor
private final class Updates: NSObject, SPUUpdaterDelegate {
    let model = AutoCutModel()
    let studio = Studio()
    private(set) var controller: SPUStandardUpdaterController?

    override init() {
        super.init()
        guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        if let updater = controller?.updater, updater.automaticallyChecksForUpdates, updater.canCheckForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }

    // A check can finish after a new edit has started.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        model.canRestart && !studio.busy
    }
}

private struct CheckForUpdates: View {
    let controller: SPUStandardUpdaterController
    @ObservedObject var model: AutoCutModel
    @State private var available = false

    var body: some View {
        Button("Check for Updates…") { controller.checkForUpdates(nil) }
            .disabled(!available || !model.canRestart)
            .onReceive(controller.updater.publisher(for: \.canCheckForUpdates)) { available = $0 }
    }
}

@main
struct AutoCutDesktop: App {
    private let updates = Updates()

    var body: some Scene {
        Window("AutoCut", id: "editor") {
            TabView {
                AutoCutPanel(model: updates.model).tabItem { Text("AutoCut") }
                StudioView(studio: updates.studio).tabItem { Text("B-Roll Studio") }
            }.padding(8)
        }
        .defaultSize(width: 420, height: 610)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                if let controller = updates.controller {
                    CheckForUpdates(controller: controller, model: updates.model)
                }
            }
        }
    }
}
