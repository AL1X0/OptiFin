import Cocoa
// Diagnostic temporaire : ordre des événements du plein écran sur le Mac de la CI.
let t0 = Date()
func log(_ s: String) { print(String(format: "%6.2f ", Date().timeIntervalSince(t0)) + s); fflush(stdout) }
let styled = CommandLine.arguments.contains("styled")
let early = CommandLine.arguments.contains("early")
let activate = CommandLine.arguments.contains("activate")

class Win: NSWindow, NSWindowDelegate {
  func state(_ s: String) {
    log("\(s) | mask=\(styleMask.contains(.fullScreen)) frame=\(frame.size) actif=\(NSApp.isActive) key=\(isKeyWindow) visible=\(occlusionState.contains(.visible)) space=\(isOnActiveSpace)")
  }
  func windowWillEnterFullScreen(_ n: Notification) { state("willEnter") }
  func windowDidEnterFullScreen(_ n: Notification) { state("didEnter") }
  func windowWillExitFullScreen(_ n: Notification) { state("willExit") }
  func windowDidExitFullScreen(_ n: Notification) { state("didExit") }
  func windowDidFailToEnterFullScreen(_ w: NSWindow) { state("failEnter") }
  func windowDidFailToExitFullScreen(_ w: NSWindow) { state("failExit") }
}
class App: NSObject, NSApplicationDelegate {
  var w: Win!
  func at(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
  func applicationDidFinishLaunching(_ n: Notification) {
    w = Win(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.delegate = w
    if styled {
      w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true; w.contentMinSize = NSSize(width: 900, height: 620)
    }
    w.collectionBehavior.insert(.fullScreenPrimary)
    w.center(); w.makeKeyAndOrderFront(nil)
    if activate { NSApp.activate(ignoringOtherApps: true) }
    log("écrans \(NSScreen.screens.map { $0.frame.size })")
    at(2) { self.w.state("-> entrer"); self.w.toggleFullScreen(nil); self.w.state("après appel") }
    if early { at(2.2) { self.w.state("-> sortir tôt"); self.w.toggleFullScreen(nil) } }
    at(8) { self.w.state("-> sortir"); if self.w.styleMask.contains(.fullScreen) { self.w.toggleFullScreen(nil) } }
    at(14) { self.w.state("-> sortir encore"); if self.w.styleMask.contains(.fullScreen) { self.w.toggleFullScreen(nil) } }
    at(20) { self.w.state("fin"); exit(0) }
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let d = App(); app.delegate = d; app.run()
