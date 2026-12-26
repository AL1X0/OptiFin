import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/features/settings/data/mac_update_installer.dart';

/// Remplacement réel de l'appli, avec l'image disque construite par la CI (OPTIFIN_DMG).
void main() {
  test('jamais depuis une image disque, une copie isolée ou hors d’une appli', () async {
    for (final path in [
      '',
      '/Volumes/OptiFin/OptiFin.app',
      '/private/var/folders/x/AppTranslocation/y/d/OptiFin.app',
    ]) {
      expect(await MacUpdateInstaller(bundle: path).canReplace(), isFalse, reason: path);
    }
  });

  final dmg = Platform.environment['OPTIFIN_DMG'];
  group('image disque', skip: dmg == null ? 'Mac de la CI seulement' : false, () {
    late Directory folder;
    late Directory app;
    setUp(() async {
      folder = await Directory.systemTemp.createTemp('optifin-applications');
      app = Directory('${folder.path}/OptiFin.app')..createSync();
      File('${app.path}/ancienne').writeAsStringSync('1');
    });
    tearDown(() => folder.delete(recursive: true));

    test('la nouvelle version prend la place de l’ancienne, signature valide', () async {
      final installer = MacUpdateInstaller(bundle: app.path);
      expect(await installer.canReplace(), isTrue);
      await installer.replaceWith(File(dmg!));
      expect(File('${app.path}/ancienne').existsSync(), isFalse);
      expect(File('${app.path}/Contents/MacOS/OptiFin').existsSync(), isTrue);
      final check = await Process.run('codesign', ['--verify', '--deep', '--strict', app.path]);
      expect(check.exitCode, 0, reason: '${check.stderr}');
      expect((await Process.run('hdiutil', ['info'])).stdout, isNot(contains('optifin-dmg')));
    });

    test('appli inattendue ou image abîmée : l’appli actuelle reste en place', () async {
      await expectLater(
        MacUpdateInstaller(bundle: app.path, bundleId: 'autre.appli').replaceWith(File(dmg!)),
        throwsA(isA<StateError>()),
      );
      final broken = File('${folder.path}/abime.dmg')..writeAsStringSync('rien');
      await expectLater(MacUpdateInstaller(bundle: app.path).replaceWith(broken), throwsA(isA<ProcessException>()));
      expect(File('${app.path}/ancienne').existsSync(), isTrue);
      expect(folder.listSync().whereType<Directory>().map((d) => d.path), [app.path]);
    });
  });
}
