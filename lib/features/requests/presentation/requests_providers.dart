import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logging/app_log.dart';
import '../../../core/providers.dart';
import '../../../core/storage/app_database.dart';
import '../data/requests_repository.dart';
import '../domain/request_blocks.dart';

final requestsRepositoryProvider = Provider<RequestsRepository>(
  (ref) => RequestsRepository(ref.watch(jellyfinDioProvider)),
);

/// L'onglet « Demande » du serveur connecté, ou null s'il n'a pas le greffon AskFin.
final requestsTabProvider = NotifierProvider<RequestsTabController, RequestsTab?>(RequestsTabController.new);

class RequestsTabController extends Notifier<RequestsTab?> {
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _checking = false;
  int _failures = 0;

  @override
  RequestsTab? build() {
    // Autre compte ou autre serveur : on repart de zéro.
    final session = ref.watch(sessionControllerProvider);
    _failures = 0;
    _checking = false;
    ref.onDispose(() {
      _timer?.cancel();
      _lifecycle?.dispose();
    });
    if (session == null) return null;
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(check()));
    _timer = Timer(Duration.zero, () => unawaited(check()));
    return null;
  }

  /// Le greffon peut être installé, coupé ou relié pendant que l'appli est ouverte.
  Future<void> check() async {
    if (_checking) return;
    _checking = true;
    final session = ref.read(sessionControllerProvider);
    bool stale() => !ref.mounted || !identical(ref.read(sessionControllerProvider), session);
    var next = const Duration(minutes: 10);
    try {
      final tab = await ref.read(requestsRepositoryProvider).describe();
      if (stale()) return;
      if (tab != state) AppLog.i('requests', tab == null ? 'Onglet absent' : 'Onglet « ${tab.name} » disponible');
      state = tab;
      _failures = 0;
    } catch (e) {
      if (stale()) return;
      // Serveur muet : l'onglet garde son état, on réessaie de moins en moins souvent.
      _failures++;
      next = Duration(seconds: (15 * _failures).clamp(15, 300));
      AppLog.d('requests', 'Greffon de demandes non vérifié : $e');
    } finally {
      if (!stale()) {
        _checking = false;
        _timer?.cancel();
        _timer = Timer(next, () => unawaited(check()));
      }
    }
  }
}

/// Une page de l'onglet. Relue sans disparaître : l'ancienne reste affichée pendant ce temps.
final requestsPageProvider = FutureProvider.autoDispose.family<RequestsPageData, String>((ref, page) {
  ref.watch(requestsRevisionProvider);
  return ref.watch(requestsRepositoryProvider).page(page);
}, retry: (_, _) => null);

/// Change après chaque action réussie : les pages ouvertes se relisent.
final requestsRevisionProvider = NotifierProvider<RequestsRevision, int>(RequestsRevision.new);

class RequestsRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

/// Nombre de nouvelles à signaler sur l'onglet.
final requestsNewsProvider = NotifierProvider<RequestsNewsController, int>(RequestsNewsController.new);

class RequestsNewsController extends Notifier<int> {
  Timer? _timer;
  final _announcements = StreamController<RequestNewsItem>.broadcast();

  /// Ce qui vient d'arriver, une seule fois par nouvelle et par appareil.
  Stream<RequestNewsItem> get announcements => _announcements.stream;

  @override
  int build() {
    final tab = ref.watch(requestsTabProvider);
    ref.onDispose(() => _timer?.cancel());
    if (tab != null) _schedule(Duration.zero, tab);
    return 0;
  }

  void _schedule(Duration delay, RequestsTab tab) {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_read(tab)));
  }

  /// Marquées lues par la page « Mes demandes ».
  void clear() => state = 0;

  Future<void> _read(RequestsTab tab) async {
    // Appli en arrière-plan : rien à annoncer, et la batterie compte.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle == null || lifecycle == AppLifecycleState.resumed || lifecycle == AppLifecycleState.inactive) {
      try {
        final news = await ref.read(requestsRepositoryProvider).news();
        if (!ref.mounted || ref.read(requestsTabProvider) != tab) return;
        state = news.count;
        await _announce(news.items);
      } catch (e) {
        AppLog.d('requests', 'Nouvelles non lues : $e');
      }
    }
    if (ref.mounted && ref.read(requestsTabProvider) == tab) _schedule(Duration(seconds: tab.newsSeconds), tab);
  }

  Future<void> _announce(List<RequestNewsItem> items) async {
    final account = ref.read(sessionControllerProvider)?.account.id;
    if (account == null || items.isEmpty) return;
    final db = ref.read(appDatabaseProvider);
    final key = 'requests-news/$account';
    final row = await (db.select(db.keyValues)..where((t) => t.key.equals(key))).getSingleOrNull();
    final seen = row?.value ?? '';
    final fresh = [for (final n in items) if (n.when.compareTo(seen) > 0) n]..sort((a, b) => a.when.compareTo(b.when));
    if (fresh.isEmpty) return;
    await db.into(db.keyValues).insertOnConflictUpdate(KeyValuesCompanion.insert(key: key, value: fresh.last.when));
    if (!ref.mounted) return;
    // Longtemps sans ouvrir l'appli : seulement les plus récentes.
    for (final n in fresh.skip(fresh.length > 3 ? fresh.length - 3 : 0)) {
      _announcements.add(n);
    }
    ref.read(requestsRevisionProvider.notifier).bump();
  }
}

/// Page affichée en tête de l'onglet (« Découvrir », « Mes demandes »…).
final requestsSectionProvider = NotifierProvider<RequestsSectionController, String?>(RequestsSectionController.new);

class RequestsSectionController extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionControllerProvider);
    return null;
  }

  void show(String page) => state = page;
}
