// Le Mac virtuel de la CI ne termine jamais l'animation du plein écran, même pour une fenêtre vide :
// la logique est donc vérifiée contre un macOS simulé.
//   swiftc macos/Runner/FullScreenState.swift tool/mac_check/fullscreen_test.swift -o /tmp/t && /tmp/t
import Foundation

/// macOS : l'état change dès le début de l'entrée, à la fin de la sortie ; toute demande pendant
/// l'animation est ignorée.
final class FakeMac {
  var active = false
  var animating: Bool?
  lazy var state = FullScreenState(isActive: { self.active }, toggle: { self.toggle() })

  func toggle() {
    guard animating == nil else { return }
    let on = !active
    state.willChange(to: on)
    animating = on
    if on { active = true }
  }

  func finish() {
    guard let on = animating else { return }
    animating = nil
    active = on
    state.didChange()
    state.apply()
  }

  func settle() { while animating != nil { finish() } }
}

@main struct FullScreenTest {
  static func check(_ name: String, _ ok: Bool) {
    print("  \(ok ? "ok" : "ÉCHEC") : \(name)")
    if !ok { exit(1) }
  }

  static func main() {
    var mac = FakeMac()
    mac.state.request(true)
    mac.settle()
    check("entrée", mac.active && mac.state.wanted)
    mac.state.request(false)
    mac.settle()
    check("sortie", !mac.active && !mac.state.wanted)

    mac.state.request(true)
    mac.state.request(false)
    mac.settle()
    check("sortie demandée pendant l'entrée", !mac.active && !mac.state.wanted)

    mac.state.request(true)
    mac.settle()
    mac.state.request(false)
    mac.state.request(true)
    mac.settle()
    check("entrée demandée pendant la sortie", mac.active && mac.state.wanted)

    mac = FakeMac()
    mac.toggle()  // bouton vert de la fenêtre
    mac.settle()
    check("bouton vert respecté", mac.active && mac.state.wanted)
    mac.state.request(false)
    mac.settle()
    check("sortie après le bouton vert", !mac.active)

    mac.state.request(true)
    mac.animating = nil
    mac.active = false
    mac.state.failed()
    check("refus de macOS", !mac.state.wanted)
    mac.state.request(true)
    mac.settle()
    check("nouvel essai après un refus", mac.active)
  }
}
