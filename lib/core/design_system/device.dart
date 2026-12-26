import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Type d'appareil, fixé au démarrage (voir `bootstrap`).
abstract final class OFDevice {
  /// Ordinateur (Mac) : souris et clavier, fenêtre redimensionnable, pas de réseau cellulaire.
  static bool get desktop => defaultTargetPlatform == TargetPlatform.macOS;

  /// Mise en page « grand écran » : tablette, ordinateur.
  static bool large(BuildContext context) => MediaQuery.sizeOf(context).shortestSide >= 600;
}
