// Contrôle de l'appli Mac sur la CI, à la place de l'interface : lecture réelle avec libmpv, plein
// écran, trousseau et base. Résultat dans « controle.txt » du dossier de l'appli.
//   flutter build macos --release -t tool/mac_check/main.dart --dart-define=VIDEO=/chemin/video.mkv
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:optifin/core/platform/desktop_window.dart';
import 'package:optifin/core/platform/device_identity.dart';
import 'package:optifin/core/storage/app_database.dart';
import 'package:optifin/core/storage/token_vault.dart';
import 'package:optifin/features/player/data/engines/mpv_engine.dart';
import 'package:optifin/features/player/domain/playback_engine.dart';
import 'package:path_provider/path_provider.dart';

late final File _result;

void _log(String line) => _result.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);

void _expect(String what, bool ok) {
  if (!ok) throw StateError(what);
  _log('  ok : $what');
}

Future<void> _until(String what, FutureOr<bool> Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!await ok()) {
    if (DateTime.now().isAfter(end)) throw StateError('$what (délai dépassé)');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  _log('  ok : $what');
}

Future<void> _accounts() async {
  final vault = SecureTokenVault();
  await vault.write('controle', 'secret');
  _expect('jeton relu dans le trousseau', await vault.read('controle') == 'secret');
  await vault.delete('controle');
  _expect('jeton effacé', await vault.read('controle') == null);
  final id = (await loadClientIdentity()).deviceId;
  _expect('identifiant stable', id.isNotEmpty && (await loadClientIdentity()).deviceId == id);
  final db = AppDatabase.open();
  await db.customSelect('SELECT ?', variables: [Variable.withInt(1)]).get();
  await db.close();
  _expect('base dans le dossier de l’appli', File('${_result.parent.path}/optifin.sqlite').existsSync());
}

bool _hasTexture() {
  var found = false;
  void visit(Element e) {
    if (e.widget is Texture) found = true;
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

Future<void> _playback() async {
  _log('  carte graphique utilisable : ${await DesktopWindow.acceleratedVideo()}');
  final engine = await MpvEngine.create(verbose: true);
  runApp(MaterialApp(home: engine.buildView()));
  await engine.open(EngineMedia(url: Uri.file(const String.fromEnvironment('VIDEO'))));
  await _until('dimensions de la vidéo', () => engine.snapshot.videoSize == const Size(320, 180));
  await _until('lecture qui avance', () => engine.snapshot.position > const Duration(milliseconds: 800));
  await _until('image affichée', _hasTexture);
  await engine.setVolume(0.4);
  await _until('volume', () => (engine.volume - 0.4).abs() < 0.01);
  await engine.pause();
  await _until('pause', () => !engine.snapshot.playing);
  await engine.seek(const Duration(seconds: 4));
  await _until('saut à 4 s', () => engine.snapshot.position >= const Duration(milliseconds: 3900));
  runApp(const ColoredBox(color: Colors.black));
  await engine.dispose();
}

/// Vidéos ouvertes et fermées à la suite, en pleine lecture ou à peine lancées, puis attente : media_kit
/// détruit mpv 5 s après une fermeture.
Future<void> _reopen() async {
  for (var i = 1; i <= 6; i++) {
    final watch = Stopwatch()..start();
    final engine = await MpvEngine.create(verbose: true);
    _log('  $i : lecteur prêt (${watch.elapsedMilliseconds} ms)');
    runApp(MaterialApp(home: engine.buildView()));
    await engine.open(EngineMedia(url: Uri.file(const String.fromEnvironment('VIDEO'))));
    _log('  $i : vidéo ouverte (${watch.elapsedMilliseconds} ms)');
    if (i.isOdd) {
      await _until('$i : image et lecture', () {
        final s = engine.snapshot;
        return s.videoSize == const Size(320, 180) && s.position > const Duration(milliseconds: 300) && _hasTexture();
      });
    }
    runApp(const ColoredBox(color: Colors.black));
    await engine.dispose();
    _log('  $i : fermée (${watch.elapsedMilliseconds} ms)');
  }
  await Future<void>.delayed(const Duration(seconds: 7));
  _log('  ok : toujours ouverte après 6 vidéos fermées');
}

/// Entrée seulement : le Mac virtuel de la CI ne termine jamais l'animation, même pour une fenêtre
/// vide. La sortie est vérifiée à part (`fullscreen_test.swift`).
Future<void> _fullScreen() async {
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  final normal = view.physicalSize;
  _expect('fenêtre normale au départ', !await DesktopWindow.isFullScreen());
  await DesktopWindow.toggleFullScreen();
  await _until(
    'entrée en plein écran',
    () => view.physicalSize.width * view.physicalSize.height > normal.width * normal.height,
  );
  _expect('plein écran annoncé', await DesktopWindow.isFullScreen());
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _result = File('${(await getApplicationSupportDirectory()).path}/controle.txt')..writeAsStringSync('');
  runApp(const ColoredBox(color: Colors.black));
  var failed = false;
  for (final (name, check) in [
    ('Lecture', _playback),
    ('Fermetures', _reopen),
    ('Comptes', _accounts),
    ('Plein écran', _fullScreen),
  ]) {
    _log(name);
    try {
      await check().timeout(const Duration(seconds: 120));
    } catch (e) {
      failed = true;
      _log('  ÉCHEC : $e');
    }
  }
  _log(failed ? 'FIN : échec' : 'FIN : tout est bon');
  if (!failed) exit(0);
}
