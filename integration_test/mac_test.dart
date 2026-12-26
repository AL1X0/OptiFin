// Vérifications sur un vrai Mac (CI) : flutter test integration_test/mac_test.dart -d macos --dart-define=REPO=$PWD
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:optifin/core/platform/desktop_window.dart';
import 'package:optifin/core/platform/device_identity.dart';
import 'package:optifin/core/storage/app_database.dart';
import 'package:optifin/core/storage/token_vault.dart';
import 'package:optifin/features/player/data/engines/mpv_engine.dart';
import 'package:optifin/features/player/domain/playback_engine.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const repo = String.fromEnvironment('REPO');

  Future<void> waitFor(WidgetTester t, String what, bool Function() ok) async {
    final end = DateTime.now().add(const Duration(seconds: 30));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('Attendu : $what');
      await t.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  testWidgets('libmpv lit une vidéo : image, avancement, volume, saut', (t) async {
    final engine = await MpvEngine.create();
    await t.pumpWidget(MaterialApp(home: engine.buildView()));
    await engine.open(EngineMedia(url: Uri.file('$repo/integration_test/mac_video.mkv')));
    await waitFor(t, 'dimensions de la vidéo', () => engine.snapshot.videoSize == const Size(320, 180));
    await waitFor(t, 'lecture qui avance', () => engine.snapshot.position > const Duration(milliseconds: 800));
    await waitFor(t, 'texture affichée', () => find.byType(Texture).evaluate().isNotEmpty);
    await engine.setVolume(0.4);
    await waitFor(t, 'volume réglé', () => (engine.volume - 0.4).abs() < 0.01);
    await engine.pause();
    await engine.seek(const Duration(seconds: 4));
    await waitFor(t, 'saut à 4 s', () => engine.snapshot.position >= const Duration(milliseconds: 3900));
    await t.pumpWidget(const SizedBox());
    await engine.dispose();
  });

  testWidgets('plein écran : entrée et sortie', (t) async {
    expect(await DesktopWindow.isFullScreen(), isFalse);
    Future<void> until(bool wanted) async {
      for (var i = 0; i < 60 && await DesktopWindow.isFullScreen() != wanted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      expect(await DesktopWindow.isFullScreen(), wanted);
      // Animation de macOS terminée.
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    await DesktopWindow.toggleFullScreen();
    await until(true);
    await DesktopWindow.leavePlayer();
    await until(false);
  });

  testWidgets('comptes et base : trousseau et dossier de l’appli, jamais « Documents »', (t) async {
    final vault = SecureTokenVault();
    await vault.write('test-ci', 'secret');
    expect(await vault.read('test-ci'), 'secret');
    await vault.delete('test-ci');
    expect(await vault.read('test-ci'), isNull);

    final identity = await loadClientIdentity();
    expect(identity.deviceId, isNotEmpty);
    expect((await loadClientIdentity()).deviceId, identity.deviceId);

    final db = AppDatabase.open();
    await db.customSelect('SELECT ?', variables: [Variable.withInt(1)]).get();
    await db.close();
    final support = (await getApplicationSupportDirectory()).path;
    expect(support, contains('app.optifin.optifin'));
    expect(File('$support/optifin.sqlite').existsSync(), isTrue);
  });
}
