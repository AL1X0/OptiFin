import 'package:flutter/services.dart';

/// Installation d'un APK de mise à jour (Android uniquement).
abstract final class AppUpdateInstaller {
  static const _channel = MethodChannel('optifin_native_player');

  /// Architectures de l'appareil, de la préférée à la moins bonne (`arm64-v8a`, `armeabi-v7a`…).
  static Future<List<String>> abis() async => await _channel.invokeListMethod<String>('updateAbis') ?? const [];

  /// L'utilisateur a-t-il autorisé OptiFin à installer des applis ?
  static Future<bool> canInstall() async => await _channel.invokeMethod<bool>('updateCanInstall') ?? false;

  /// Ouvre le réglage « Installer des applis inconnues » d'OptiFin.
  static Future<void> openPermission() => _channel.invokeMethod<void>('updateOpenPermission');

  /// false : APK signé avec une autre clé, Android refusera de l'installer par-dessus. null : inconnu.
  static Future<bool?> sameSignature(String path) => _channel.invokeMethod<bool>('updateSameSignature', {'path': path});

  /// Ouvre l'installateur du système sur [path] (dossier `updates/` du cache).
  static Future<void> install(String path) => _channel.invokeMethod<void>('updateInstall', {'path': path});
}
