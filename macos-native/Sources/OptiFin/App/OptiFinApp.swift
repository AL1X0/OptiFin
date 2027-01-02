import AppKit
import SwiftUI
import OptiFinCore

@main
struct OptiFinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 420, minHeight: 240)
                .preferredColorScheme(.dark)
                .onAppear { model.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Lecture") {
                Button("Lecture / pause") { model.player?.toggle() }.keyboardShortcut(.space, modifiers: [])
                Button("Plein écran") { model.toggleFullScreen() }.keyboardShortcut("f", modifiers: [])
            }
            CommandGroup(after: .toolbar) {
                Button("Rechercher") { model.focusSearch = true }.keyboardShortcut("f", modifiers: .command)
                Button("Retour") { model.goBack() }.keyboardShortcut(.leftArrow, modifiers: .option)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        VulkanRuntime.prepare()
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first {
            window.title = "OptiFin"
            window.backgroundColor = .black
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.setFrameAutosaveName("OptiFin")
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.minSize = NSSize(width: 960, height: 620)
        }
        AppLog.open()
        AppLog.info("app", "Première image")
        AppLog.info("app", "args \(ProcessInfo.processInfo.arguments.joined(separator: " "))")
    }
}
