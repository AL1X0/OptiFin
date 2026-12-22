import 'dart:convert';

import '../../../core/logging/app_log.dart';
import '../../../core/media/media_item.dart';
import '../../../core/network/api_failure.dart';
import '../../../core/storage/app_database.dart';
import '../domain/playback_plan.dart';
import '../domain/playback_reporter.dart';

/// Position lue sans serveur, à lui envoyer dès qu'il répond.
class PendingProgress {
  const PendingProgress({
    required this.itemId,
    required this.mediaSourceId,
    required this.position,
    required this.at,
  });

  final String itemId;
  final String mediaSourceId;
  final Duration position;
  final DateTime at;

  Map<String, Object?> toJson() => {
    'itemId': itemId,
    'mediaSourceId': mediaSourceId,
    'positionMs': position.inMilliseconds,
    'at': at.toUtc().toIso8601String(),
  };

  static PendingProgress fromJson(Map<String, Object?> j) => PendingProgress(
    itemId: j['itemId']! as String,
    mediaSourceId: j['mediaSourceId']! as String,
    position: Duration(milliseconds: (j['positionMs']! as num).toInt()),
    at: DateTime.parse(j['at']! as String),
  );
}

/// Progression des lectures faites hors connexion (téléchargements) : conservée sur
/// l'appareil, utilisée pour la reprise, puis envoyée au serveur.
class OfflineProgress {
  OfflineProgress(this._cache, this._accountId);

  final ResponseCache _cache;
  final String _accountId;

  String get _key => '$_accountId/offline-progress';

  Future<Map<String, PendingProgress>>? _loading;
  Future<void> _writes = Future.value();

  Future<Map<String, PendingProgress>> _entries() => _loading ??= () async {
    try {
      final raw = await _cache.read(_key);
      if (raw == null) return <String, PendingProgress>{};
      return {
        for (final e in jsonDecode(raw) as List<Object?>)
          (e! as Map<String, Object?>)['itemId']! as String: PendingProgress.fromJson(e as Map<String, Object?>),
      };
    } catch (_) {
      return <String, PendingProgress>{};
    }
  }();

  Future<void> _save(Map<String, PendingProgress> entries) {
    final json = jsonEncode([for (final e in entries.values) e.toJson()]);
    return _writes = _writes.then((_) => _cache.write(_key, json)).catchError((Object e) {
      AppLog.w('offline', 'Progression hors connexion non enregistrée : $e');
    });
  }

  Future<PendingProgress?> of(String itemId) async => (await _entries())[itemId];

  Future<void> record(PlaybackReport report, {DateTime? now}) async {
    final entries = await _entries();
    entries[report.itemId] = PendingProgress(
      itemId: report.itemId,
      mediaSourceId: report.mediaSourceId,
      position: report.position,
      at: now ?? DateTime.now(),
    );
    await _save(entries);
  }

  Future<void> clear(String itemId) async {
    final entries = await _entries();
    if (entries.remove(itemId) != null) await _save(entries);
  }

  /// Fiche enregistrée avec le téléchargement, à jour de ce qui a été lu depuis.
  Future<MediaItem> apply(MediaItem item) async {
    final pending = await of(item.id);
    if (pending == null) return item;
    final runtime = item.runtime;
    final fraction = runtime == null || runtime == Duration.zero
        ? null
        : pending.position.inMilliseconds / runtime.inMilliseconds;
    // Même seuil que le serveur par défaut : au-delà de 90 %, le titre est vu.
    final played = fraction != null && fraction >= 0.9;
    return item.withUser(
      UserState(
        played: played || item.user.played,
        favorite: item.user.favorite,
        positionTicks: played ? 0 : pending.position.inMicroseconds * 10,
        playedPercentage: played || fraction == null ? null : fraction * 100,
        unplayedCount: item.user.unplayedCount,
      ),
    );
  }

  /// Envoie ce qui attend ; retourne le nombre de titres mis à jour sur le serveur.
  ///
  /// [lastPlayed] : dernière lecture connue du serveur. Si elle est plus récente (titre repris
  /// ailleurs entre-temps), la position de cet appareil est abandonnée.
  Future<int> flush(PlaybackReportSink sink, Future<DateTime?> Function(String itemId) lastPlayed) async {
    var sent = 0;
    for (final p in [...(await _entries()).values]) {
      try {
        final server = await lastPlayed(p.itemId);
        if (server == null || server.isBefore(p.at)) {
          await sink.stopped(
            PlaybackReport(
              itemId: p.itemId,
              mediaSourceId: p.mediaSourceId,
              playSessionId: null,
              method: PlayMethod.directPlay,
              position: p.position,
            ),
          );
          sent++;
          AppLog.i('offline', 'Progression hors connexion envoyée (${p.itemId}, ${p.position.inSeconds} s)');
        }
      } catch (e) {
        final failure = ApiFailure.from(e);
        // Toujours sans serveur : on garde tout. Titre supprimé ou refusé : inutile d'insister.
        if (failure is! UnexpectedFailure) return sent;
        AppLog.w('offline', 'Progression abandonnée (${p.itemId}) : $failure');
      }
      // Relu entre-temps : la nouvelle position reste à envoyer.
      if (identical(await of(p.itemId), p)) await clear(p.itemId);
    }
    return sent;
  }
}

/// Rapports au serveur, conservés sur l'appareil quand il est injoignable.
class OfflineReportSink implements PlaybackReportSink {
  OfflineReportSink(this._server, this._offline);

  final PlaybackReportSink _server;
  final OfflineProgress _offline;

  @override
  Future<void> start(PlaybackReport report) => _server.start(report);

  @override
  Future<void> progress(PlaybackReport report) => _sendOrKeep(report, _server.progress);

  @override
  Future<void> stopped(PlaybackReport report) => _sendOrKeep(report, _server.stopped);

  Future<void> _sendOrKeep(PlaybackReport report, Future<void> Function(PlaybackReport) send) async {
    try {
      await send(report);
    } catch (e) {
      if (ApiFailure.from(e) is! UnexpectedFailure && !report.failed) await _offline.record(report);
      return;
    }
    await _offline.clear(report.itemId);
  }
}
