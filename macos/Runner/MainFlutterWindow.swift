import Cocoa
import FlutterMacOS
import OpenGL

/// Fenêtre unique d'OptiFin : barre de titre noire, taille et position retenues, plein écran
/// demandé par le lecteur (canal `optifin/window`).
class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var channel: FlutterMethodChannel?

  /// macOS ignore les demandes faites pendant l'animation du plein écran : l'état voulu est retenu,
  /// puis appliqué à la fin de l'animation.
  private var wantsFullScreen = false
  private var changingFullScreen = false

  private func applyFullScreen() {
    if !changingFullScreen, wantsFullScreen != styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    wantsFullScreen = true
    changingFullScreen = true
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    wantsFullScreen = false
    changingFullScreen = true
  }

  func windowDidEnterFullScreen(_ notification: Notification) { fullScreenChanged() }

  func windowDidExitFullScreen(_ notification: Notification) { fullScreenChanged() }

  private func fullScreenChanged() {
    changingFullScreen = false
    DispatchQueue.main.async { [weak self] in self?.applyFullScreen() }
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    wantsFullScreen = false
    changingFullScreen = false
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    wantsFullScreen = true
    changingFullScreen = false
  }

  /// Mêmes exigences que media_kit_video (`OpenGLHelpers.createPixelFormat`), qui plante si elles ne
  /// sont pas remplies : Mac virtuel, carte graphique absente.
  private static let acceleratedVideo: Bool = {
    let attributes: [CGLPixelFormatAttribute] = [
      kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
      kCGLPFAAccelerated, kCGLPFADoubleBuffer,
      kCGLPFAColorSize, CGLPixelFormatAttribute(rawValue: 64), kCGLPFAColorFloat,
      kCGLPFABackingStore, kCGLPFAAllowOfflineRenderers, kCGLPFASupportsAutomaticGraphicsSwitching,
      CGLPixelFormatAttribute(rawValue: 0),
    ]
    var format: CGLPixelFormatObj?
    var count: GLint = 0
    guard CGLChoosePixelFormat(attributes, &format, &count) == kCGLNoError, let format else { return false }
    defer { CGLReleasePixelFormat(format) }
    var context: CGLContextObj?
    guard CGLCreateContext(format, nil, &context) == kCGLNoError, let context else { return false }
    CGLReleaseContext(context)
    return true
  }()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = .black
    contentViewController = flutterViewController

    delegate = self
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
      switch call.method {
      case "isFullScreen":
        result(self.wantsFullScreen)
      case "setFullScreen":
        self.wantsFullScreen = call.arguments as? Bool ?? false
        self.applyFullScreen()
        result(nil)
      case "acceleratedVideo":
        result(MainFlutterWindow.acceleratedVideo)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    super.awakeFromNib()
  }
}
