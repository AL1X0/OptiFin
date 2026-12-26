/// Plein écran voulu et en cours. macOS ignore les demandes faites pendant l'animation : l'état voulu
/// est retenu, puis appliqué à la fin. Sans dépendance, testé par `tool/mac_check/fullscreen_test.swift`.
final class FullScreenState {
  private(set) var wanted = false
  private var changing = false
  private let isActive: () -> Bool
  private let toggle: () -> Void

  init(isActive: @escaping () -> Bool, toggle: @escaping () -> Void) {
    self.isActive = isActive
    self.toggle = toggle
  }

  func request(_ on: Bool) {
    wanted = on
    apply()
  }

  /// Début d'animation, demandée ici ou par le bouton vert de la fenêtre.
  func willChange(to on: Bool) {
    wanted = on
    changing = true
  }

  /// Fin d'animation ; à suivre de `apply()` une fois revenu à la boucle principale.
  func didChange() { changing = false }

  func failed() {
    changing = false
    wanted = isActive()
  }

  func apply() {
    if !changing, wanted != isActive() { toggle() }
  }
}
