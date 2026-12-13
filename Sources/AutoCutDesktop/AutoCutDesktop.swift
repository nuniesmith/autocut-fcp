import AutoCutPanelCheck
import SwiftUI

@main
struct AutoCutDesktop: App {
    var body: some Scene {
        Window("AutoCut", id: "editor") {
            AutoCutPanel()
        }
        .defaultSize(width: 420, height: 610)
        .windowResizability(.contentMinSize)
    }
}
