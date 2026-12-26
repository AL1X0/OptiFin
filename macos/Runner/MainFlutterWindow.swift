import Cocoa
import FlutterMacOS

/// Fenêtre unique d'OptiFin : barre de titre noire, taille et position retenues, plein écran
/// demandé par le lecteur (canal `optifin/window`).
class MainFlutterWindow: NSWindow {
  private var channel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = .black
    contentViewController = flutterViewController

    title = "OptiFin"
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    backgroundColor = .black
    appearance = NSAppearance(named: .darkAqua)
    collectionBehavior.insert(.fullScreenPrimary)
    // Hauteur utile d'au moins 600 points : toujours la mise en page grand écran.
    contentMinSize = NSSize(width: 900, height: 620)
    setContentSize(NSSize(width: 1280, height: 800))
    center()
    setFrameAutosaveName("OptiFin")

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "optifin/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(false) }
      let active = self.styleMask.contains(.fullScreen)
      switch call.method {
      case "isFullScreen":
        result(active)
      case "setFullScreen":
        if let wanted = call.arguments as? Bool, wanted != active { self.toggleFullScreen(nil) }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    super.awakeFromNib()
  }
}
