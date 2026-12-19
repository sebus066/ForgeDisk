import SwiftUI

@main
struct BurinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Burin", id: "main") {
            ContentView(model: AppModel.shared)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 900, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choisir une image…") { AppModel.shared.chooseImage() }
                    .keyboardShortcut("o")
                    .disabled(AppModel.shared.isBusy)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        Snapshot.runIfRequested()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { AppModel.shared.load(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Une gravure est en cours"
        alert.informativeText = "Si tu quittes maintenant, le disque restera inutilisable jusqu'à la prochaine gravure."
        alert.addButton(withTitle: "Continuer la gravure")
        alert.addButton(withTitle: "Quitter quand même")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}
