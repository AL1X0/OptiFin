import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/app/app.dart';
import 'package:optifin/core/design_system/design_system.dart';
import 'package:optifin/core/network/dio_factory.dart';
import 'package:optifin/core/network/jellyfin_auth.dart';
import 'package:optifin/core/providers.dart';
import 'package:optifin/core/storage/app_database.dart';
import 'package:optifin/features/auth/domain/entities.dart';
import 'package:optifin/features/requests/domain/request_blocks.dart';
import 'package:optifin/features/syncplay/presentation/watch_party_controller.dart';

import '../../helpers/fake_http.dart';
import '../../helpers/fixtures.dart';
import '../../helpers/requests_fixtures.dart';
import '../auth/account_store_test.dart' show MemoryVault;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  WatchPartyController.autoConnect = false;
  // Aucun accès réseau ni cache disque pour les affiches.
  OFImageSource.override((_) => MemoryImage(_pixel));

  group('description du greffon', () {
    test('onglet : absent, coupé ou trop récent → rien', () {
      expect(RequestsTab.parse(requestsDescription)!.pages.map((p) => p.title), ['Découvrir', 'Mes demandes']);
      expect(RequestsTab.parse({...requestsDescription, 'enabled': false}), isNull);
      expect(RequestsTab.parse({...requestsDescription, 'schema': 2}), isNull);
      expect(RequestsTab.parse('<html>'), isNull);
      expect(RequestsTab.parse(null), isNull);
    });

    test('bloc inconnu : remplacé ou ignoré ; données de travers jamais fatales', () {
      final blocks = RequestsPageData.parse(requestsDiscover).blocks;
      expect(blocks.map((b) => b.runtimeType), [SearchBlock, HeroBlock, NoticeBlock, CardsBlock]);
      final broken = RequestsPageData.parse({
        'blocks': [
          3,
          {'type': 'row', 'items': 'x'},
          {'type': 'list', 'items': [{'steps': 4, 'progress': {'percent': 'abc'}}]},
          {'type': 'form', 'fields': []},
        ],
      });
      expect(broken.blocks.length, 2);
    });

    test('images et liens : https seulement', () {
      expect(RequestAction.parse({'type': 'web', 'url': 'http://x'}), isNull);
      expect(RequestAction.parse({'type': 'web', 'url': 'https://x.fr'}), isA<OpenWebAction>());
      expect(RequestCard.parse({'title': 't', 'image': 'http://x/i.jpg'}).image, isNull);
    });

    test('recherche : texte encodé dans la page', () {
      expect(RequestsTab.searchPage('search?q={q}', 'l’été & moi'), 'search?q=l%E2%80%99%C3%A9t%C3%A9+%26+moi');
    });
  });

  group('écrans', () {
    late FakeHttpAdapter http;

    Future<void> settle(WidgetTester tester, [int ms = 1200]) async {
      for (var i = 0; i < ms ~/ 50; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpApp(WidgetTester tester, {Size size = const Size(390, 844), bool plugin = true}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const identity = ClientIdentity(clientName: 'OptiFin', deviceName: 'Test', deviceId: 'd', version: '1');
      final dio = createJellyfinDio(baseUrl: Uri.parse('http://s'), identity: identity, tokenProvider: () => 't');
      http = FakeHttpAdapter({
        'GET http://s/UserViews': FakeResponse(200, queryResult(const [])),
        'GET http://s/Items': FakeResponse(200, queryResult([dtoJson(id: 'm1', name: 'Dune')])),
        'GET http://s/UserItems/Resume': FakeResponse(200, queryResult(const [])),
        'GET http://s/Shows/NextUp': FakeResponse(200, queryResult(const [])),
        'GET http://s/Items/m1/Similar': FakeResponse(200, queryResult(const [])),
        'GET http://s/AskFin/App': plugin ? const FakeResponse(200, requestsDescription) : const FakeResponse(404),
        'GET http://s/AskFin/App/News': const FakeResponse(200, {
          'count': 2,
          'items': [
            {'when': '2026-01-01T10:00:00Z', 'title': 'Demande disponible', 'subtitle': 'Brume', 'icon': 'play_circle', 'action': {'type': 'open', 'page': 'requests'}},
          ],
        }),
        'GET http://s/AskFin/App/Page/discover': FakeResponse(200, requestsDiscover),
        'GET http://s/AskFin/App/Page/search': FakeResponse(200, requestsSearch),
        'GET http://s/AskFin/App/Page/requests': const FakeResponse(200, requestsMine),
        'GET http://s/AskFin/App/Page/title/movie/1': const FakeResponse(200, requestsTitle),
        'POST http://s/AskFin/App/Options/quality/tv/9': const FakeResponse(200, requestsQualities),
        'POST http://s/AskFin/App/Do/seen': const FakeResponse(200, {'ok': true, 'message': '', 'then': 'none'}),
        'POST http://s/AskFin/App/Do/requests/2/cancel': const FakeResponse(200, {'ok': true, 'message': 'Annulée.', 'then': 'reload'}),
        'POST http://s/AskFin/App/Do/request/tv/9': const FakeResponse(200, {'ok': true, 'message': 'Demande envoyée.', 'then': 'close'}),
      });
      dio.httpClientAdapter = http;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            tokenVaultProvider.overrideWithValue(MemoryVault()),
            clientIdentityProvider.overrideWithValue(identity),
            initialSessionProvider.overrideWithValue(
              ActiveSession(
                server: JellyfinServer(id: 's', name: 'Maison', baseUrl: Uri.parse('http://s'), version: '10.10.7'),
                account: const Account(serverId: 's', userId: 'u', userName: 'Léa'),
                token: 't',
              ),
            ),
            jellyfinDioProvider.overrideWithValue(dio),
          ],
          child: const OptiFinApp(),
        ),
      );
      await settle(tester);
    }

    int calls(String path) => http.requests.where((r) => r.uri.path == '/AskFin/App/$path').length;

    testWidgets('sans le greffon : pas d’onglet', (tester) async {
      await pumpApp(tester, plugin: false);
      expect(find.text('Demande'), findsNothing);
      expect(find.text('Téléchargements'), findsOneWidget);
      await tester.tap(find.text('Téléchargements'));
      await settle(tester);
      // Libellé de l'onglet et titre de l'écran : la branche ouverte est la bonne.
      expect(find.text('Téléchargements'), findsAtLeast(2));
    });

    testWidgets('onglet entre Bibliothèques et Téléchargements, nouvelle annoncée une fois', (tester) async {
      await pumpApp(tester);
      double x(String t) => tester.getCenter(find.text(t).last).dx;
      expect(x('Bibliothèques'), lessThan(x('Demande')));
      expect(x('Demande'), lessThan(x('Téléchargements')));
      expect(find.text('Demande disponible : Brume'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.text('Voir'));
      await settle(tester);
      // « Mes demandes » : ouverte par la nouvelle, tout est marqué lu.
      expect(find.text('Station Kepler'), findsOneWidget);
      expect(calls('Do/seen'), 1);
      expect(find.text('2'), findsNothing);
      await settle(tester, 31000);
      expect(find.text('Demande disponible : Brume'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('demander une série : saisons, qualité, envoi, retour', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Demande').last);
      await settle(tester);
      expect(find.text('Bloc de remplacement'), findsOneWidget);
      await tester.tap(find.text('Demander'));
      await settle(tester);
      expect(find.text('Les Veilleurs'), findsWidgets);
      expect(calls('Options/quality/tv/9'), 1);
      Future<void> tap(Finder f) async {
        await tester.scrollUntilVisible(f, 120, scrollable: find.byType(Scrollable).last);
        await tester.ensureVisible(f);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(f);
        await settle(tester, 300);
      }

      expect(find.text('Saisons'), findsNothing);
      await tester.ensureVisible(find.textContaining('Choisir les saisons'));
      await tester.pump();
      await tester.tap(find.textContaining('Choisir les saisons'));
      await settle(tester, 300);
      expect(find.text('Saisons'), findsOneWidget);
      await tester.ensureVisible(find.textContaining('Saison 2'));
      await tester.pump();
      await tester.tap(find.textContaining('Saison 2'));
      await settle(tester, 1500);
      // Les options suivent les choix, une seule fois après une pause.
      expect(calls('Options/quality/tv/9'), 2);
      await tester.ensureVisible(find.text('Automatique (conseillé)'));
      await tester.pump();
      await tester.tap(find.text('Automatique (conseillé)'));
      await settle(tester, 600);
      await tester.tap(find.text('1080p'));
      await settle(tester, 600);
      await tap(find.text('Envoyer la demande'));
      await settle(tester);
      final sent = http.requests.singleWhere((r) => r.uri.path.endsWith('/Do/request/tv/9'));
      expect(jsonDecode(jsonEncode(sent.data)), {
        'scope': 'pick',
        'seasons': ['2'],
        'quality': '1080p',
        'note': '',
      });
      expect(find.text('Demande envoyée.'), findsWidgets);
      expect(find.text('Bloc de remplacement'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('recherche : les résultats remplacent la page', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Demande').last);
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, 'brume');
      await settle(tester);
      expect(find.text('Brume'), findsOneWidget);
      expect(find.text('Films du moment'), findsNothing);
      expect(http.requests.where((r) => r.uri.path.endsWith('/search')).single.uri.queryParameters['q'], 'brume');
    });

    testWidgets('annuler demande une confirmation', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Demande').last);
      await settle(tester);
      await tester.tap(find.text('Mes demandes'));
      await settle(tester);
      await tester.ensureVisible(find.text('Annuler'));
      await tester.pump();
      await tester.tap(find.text('Annuler'));
      await settle(tester, 400);
      expect(calls('Do/requests/2/cancel'), 0);
      await tester.tap(find.text('Oui'));
      await settle(tester);
      expect(calls('Do/requests/2/cancel'), 1);
      expect(calls('Page/requests'), 2);
    });

    for (final size in const [Size(320, 568), Size(390, 844), Size(844, 390), Size(1024, 1366), Size(1440, 900)]) {
      testWidgets('aucun débordement en ${size.width.toInt()}×${size.height.toInt()}', (tester) async {
        await pumpApp(tester, size: size);
        await tester.tap(find.text('Demande').last);
        await settle(tester);
        await tester.tap(find.text('Mes demandes'));
        await settle(tester);
        await tester.tap(find.text('Découvrir'));
        await settle(tester);
        await tester.scrollUntilVisible(find.text('Demander'), 100, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(find.text('Demander'));
        await tester.pump();
        await tester.tap(find.text('Demander'), warnIfMissed: false);
        await settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);
