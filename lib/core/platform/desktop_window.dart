import 'package:flutter/services.dart';

import '../logging/app_log.dart';

/// Fenêtre de l'appli Mac (canal `optifin/window`, voir `MainFlutterWindow.swift`).
abstract final class DesktopWindow {
  static const _channel = MethodChannel('optifin/window');

  /// Plein écran demandé par le lecteur : lui seul le quitte à la fermeture. Si l'utilisateur
  /// avait déjà mis la fenêtre en plein écran, elle y reste.
  static bool _enteredByPlayer = false;

  static Future<bool> isFullScreen() async {
    try {
      return await _channel.invokeMethod<bool>('isFullScreen') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Faux sur un Mac sans carte graphique utilisable (Mac virtuel) : image rendue par le processeur.
  static Future<bool> acceleratedVideo() async {
    try {
      return await _channel.invokeMethod<bool>('acceleratedVideo') ?? true;
    } on MissingPluginException {
      return true;
    }
  }

  static Future<void> _set(bool on) async {
    try {
      await _channel.invokeMethod<void>('setFullScreen', on);
    } catch (e) {
      AppLog.w('window', 'Plein écran impossible : $e');
    }
  }

  static Future<void> toggleFullScreen() async {
    final on = !await isFullScreen();
    _enteredByPlayer = on;
    await _set(on);
  }

  static Future<void> leavePlayer() async {
    if (!_enteredByPlayer) return;
    _enteredByPlayer = false;
    if (await isFullScreen()) await _set(false);
  }
}
