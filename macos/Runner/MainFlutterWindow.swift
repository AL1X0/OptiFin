import Cocoa
import FlutterMacOS
import OpenGL

/// Fenêtre unique d'OptiFin : barre de titre noire, taille et position retenues, plein écran
/// demandé par le lecteur (canal `optifin/window`).
class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var channel: FlutterMethodChannel?

  private lazy var fullScreen = FullScreenState(
    isActive: { [unowned self] in styleMask.contains(.fullScreen) },
    toggle: { [unowned self] in toggleFullScreen(nil) })

  func windowWillEnterFullScreen(_ notification: Notification) { fullScreen.willChange(to: true) }

  func windowWillExitFullScreen(_ notification: Notification) { fullScreen.willChange(to: false) }

  func windowDidEnterFullScreen(_ notification: Notification) { fullScreenChanged() }

  func windowDidExitFullScreen(_ notification: Notification) { fullScreenChanged() }

  private func fullScreenChanged() {
    fullScreen.didChange()
    DispatchQueue.main.async { [weak self] in self?.fullScreen.apply() }
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreen.failed() }

  func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreen.failed() }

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
        result(self.fullScreen.wanted)
      case "setFullScreen":
        self.fullScreen.request(call.arguments as? Bool ?? false)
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
