import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/core/design_system/design_system.dart';
import 'package:optifin/core/network/api_failure.dart';
import 'package:optifin/core/network/jellyfin_auth.dart';
import 'package:optifin/core/providers.dart';
import 'package:optifin/features/settings/data/app_updater.dart';
import 'package:optifin/features/settings/presentation/update_providers.dart';
import 'package:optifin/features/settings/presentation/update_sheet.dart';

import '../../helpers/fake_http.dart';

Map<String, Object?> _release(String tag, String name, {bool prerelease = false, String? digest}) => {
  'tag_name': tag,
  'name': name,
  'draft': false,
  'prerelease': prerelease,
  'assets': [
    for (final f in [
      'OptiFin-android-arm64-v8a.apk',
      'OptiFin-android-armeabi-v7a.apk',
      'OptiFin.ipa',
      'OptiFin-macos.dmg',
    ])
      {'name': f, 'size': 60000000, 'digest': digest, 'browser_download_url': 'https://dl.test/$tag/$f'},
  ],
};

void main() {
  final releases = [
    _release('windows-27', 'OptiFin Windows 1.1.27'),
    _release('tv-7', 'OptiFin TV 1.2.7'),
    _release('build-80', 'OptiFin 1.0.80', prerelease: true),
    _release('build-79', 'OptiFin 1.0.79', digest: 'sha256:ABCD'),
    _release('build-78', 'OptiFin 1.0.78'),
  ];
  final arm = AppUpdater.assetNames(ios: false, abis: ['arm64-v8a', 'armeabi-v7a']);

  test('dernière build mobile, jamais une version PC ou TV ni une préversion', () {
    final u = AppUpdater.latest(releases, current: '1.0.78', assets: arm)!;
    expect(u.version, '1.0.79');
    expect(u.url.path, '/build-79/OptiFin-android-arm64-v8a.apk');
    expect(u.sha256, 'abcd');
    expect(AppUpdater.latest(releases, current: '1.0.79', assets: arm), isNull);
    expect(AppUpdater.latest(releases, current: '1.0.100', assets: arm), isNull);
  });

  test('bon fichier selon l’appareil', () {
    String? file(List<String> assets) =>
        AppUpdater.latest(releases, current: '1.0.1', assets: assets)?.url.pathSegments.last;
    expect(file(AppUpdater.assetNames(ios: true, abis: const [])), 'OptiFin.ipa');
    expect(file(AppUpdater.assetNames(ios: false, mac: true, abis: const [])), 'OptiFin-macos.dmg');
    expect(file(AppUpdater.assetNames(ios: false, abis: ['armeabi-v7a'])), 'OptiFin-android-armeabi-v7a.apk');
    expect(file(AppUpdater.assetNames(ios: false, abis: ['riscv64'])), isNull);
  });

  test('nouveautés : texte de la release sans signatures ni Markdown', () {
    expect(
      AppUpdater.cleanNotes(
        '## Titre\n\n- **Un** point\n* deux : suite\n\n\n\nCo-Authored-By: X <x@y>\nClaude-Session: https://z\n',
      ),
      'Titre\n\n• Un point\n• deux : suite',
    );
  });

  testWidgets('feuille : nouveautés, bouton toujours visible', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final update = AppUpdate(
      version: '1.0.99',
      url: Uri.parse('https://dl.test/a.apk'),
      size: 60000000,
      notes: List.generate(60, (i) => '• point $i').join('\n'),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          availableUpdateProvider.overrideWithBuild((_, _) => update),
          clientIdentityProvider.overrideWithValue(
            const ClientIdentity(clientName: 'OptiFin', deviceName: 'T', deviceId: 'd', version: '1.0.1'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Align(alignment: Alignment.topRight, child: UpdateButton()))),
      ),
    );
    await tester.tap(find.byType(UpdateButton));
    await tester.pumpAndSettle();
    expect(find.textContaining('La version 1.0.99 est disponible (60 Mo)'), findsOneWidget);
    expect(find.textContaining('• point 0'), findsOneWidget);
    expect(tester.getBottomLeft(find.byType(OFButton)).dy, lessThanOrEqualTo(568));
    expect(tester.takeException(), isNull);
  });

  test('GitHub injoignable : une erreur, pas « à jour »', () async {
    final dio = Dio()..httpClientAdapter = FakeHttpAdapter({});
    await expectLater(AppUpdater(dio).check(current: '1.0.1', assets: arm), throwsA(isA<UnreachableFailure>()));
  });

  test('empreinte vérifiée après le téléchargement', () async {
    final dir = await Directory.systemTemp.createTemp('optifin_update');
    addTearDown(() => dir.delete(recursive: true));
    final dio = Dio()
      ..httpClientAdapter = FakeHttpAdapter({'GET https://dl.test/x.apk': const FakeResponse(200, 'abc')});
    AppUpdate update(String sha) =>
        AppUpdate(version: '1.0.79', url: Uri.parse('https://dl.test/x.apk'), size: 3, sha256: sha);
    const sha = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final file = await AppUpdater(dio).download(update(sha), directory: dir);
    expect(file.readAsStringSync(), 'abc');
    await expectLater(
      AppUpdater(dio).download(update('0' * 64), directory: dir),
      throwsA(isA<CorruptedUpdateFailure>()),
    );
    expect(file.existsSync(), isFalse);
  });
}
