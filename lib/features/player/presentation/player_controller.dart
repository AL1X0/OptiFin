import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:optifin_native_player/optifin_native_player.dart' show NativePlayers;

import '../../../core/logging/app_log.dart';
import '../../../core/media/media_item.dart';
import '../../../core/media/media_mapper.dart';
import '../../../core/network/api_failure.dart';
import '../../details/presentation/details_providers.dart';
import '../../downloads/data/downloads_repository.dart';
import '../../downloads/presentation/downloads_providers.dart';
import '../../home/presentation/home_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../../syncplay/domain/syncplay_models.dart';
import '../../syncplay/domain/syncplay_sync.dart';
import '../../syncplay/presentation/watch_party_controller.dart';
import '../data/offline_progress.dart';
import '../data/playback_preparer.dart';
import '../data/playback_repository.dart';
import '../domain/engine_selector.dart';
import '../domain/playback_engine.dart';
import '../domain/playback_extras.dart';
import '../domain/playback_plan.dart';
import '../domain/playback_reporter.dart';
import '../domain/source_profile.dart';
import 'playback_providers.dart';
import '../../../core/l10n/l.dart';

export 'playback_providers.dart';

enum PlayerPhase { preparing, playing, error, closed }

class PlayerUiState {
  const PlayerUiState({
    this.phase = PlayerPhase.preparing,
    this.item,
    this.plan,
    this.engine,
    this.decision,
    this.selection,
    this.preference,
    this.error,
    this.subtitleStyle = const SubtitleStyle(),
    this.reloading = false,
    this.notice,
    this.technicalError,
    this.extras = PlaybackExtras.empty,
    this.segment,
    this.upNext = false,
    this.nextItemId,
    this.subtitleDelay = Duration.zero,
    this.audioDelay = Duration.zero,
    this.pictureInPicture = false,
    this.party,
  });

  final PlayerPhase phase;
  final MediaItem? item;
  final PlaybackPlan? plan;
  final PlaybackEngine? engine;

  /// Décision de l'EngineSelector en cours (moteur, livraison, sous-titres, raison).
  final EngineDecision? decision;
  final EngineSelection? selection;

  /// Moteur imposé pour cette lecture (null = réglage global).
  final EnginePreference? preference;
  final String? error;
  final SubtitleStyle subtitleStyle;

  /// Rechargement du flux en cours (changement de piste, de moteur, bascule).
  final bool reloading;

  /// Message discret affiché pendant une bascule automatique.
  final String? notice;

  /// Détail technique de l'erreur (affiché en mode debug).
  final String? technicalError;

  /// Chapitres, trickplay, segments, épisode suivant (chargés après le démarrage).
  final PlaybackExtras extras;

  /// Segment (intro, récap…) en cours que l'on peut passer.
  final MediaSegment? segment;

  /// Carte « Épisode suivant » affichée (générique en cours).
  final bool upNext;

  /// Élément à lire à la fermeture (enchaînement d'épisodes) : l'écran remplace
  /// le lecteur par celui de cet élément au lieu de revenir en arrière.
  final String? nextItemId;
  final Duration subtitleDelay;
  final Duration audioDelay;

  /// Android : l'activité est en Picture-in-Picture (contrôles masqués).
  final bool pictureInPicture;

  /// Soirée en cours : nom, participants ou attente du groupe (null hors soirée).
  final String? party;

  PlayerUiState copyWith({
    PlayerPhase? phase,
    MediaItem? item,
    PlaybackPlan? plan,
    PlaybackEngine? engine,
    EngineDecision? decision,
    EngineSelection? selection,
    EnginePreference? Function()? preference,
    String? error,
    SubtitleStyle? subtitleStyle,
    bool? reloading,
    String? Function()? notice,
    String? technicalError,
    PlaybackExtras? extras,
    MediaSegment? Function()? segment,
    bool? upNext,
    String? nextItemId,
    Duration? subtitleDelay,
    Duration? audioDelay,
    bool? pictureInPicture,
    String? Function()? party,
  }) => PlayerUiState(
    phase: phase ?? this.phase,
    item: item ?? this.item,
    plan: plan ?? this.plan,
    engine: engine ?? this.engine,
    decision: decision ?? this.decision,
    selection: selection ?? this.selection,
    preference: preference != null ? preference() : this.preference,
    error: error ?? this.error,
    subtitleStyle: subtitleStyle ?? this.subtitleStyle,
    reloading: reloading ?? this.reloading,
    notice: notice != null ? notice() : this.notice,
    technicalError: technicalError ?? this.technicalError,
    extras: extras ?? this.extras,
    segment: segment != null ? segment() : this.segment,
    upNext: upNext ?? this.upNext,
    nextItemId: nextItemId ?? this.nextItemId,
    subtitleDelay: subtitleDelay ?? this.subtitleDelay,
    audioDelay: audioDelay ?? this.audioDelay,
    pictureInPicture: pictureInPicture ?? this.pictureInPicture,
    party: party != null ? party() : this.party,
  );
}

/// Arguments d'une lecture : élément + position de départ + version optionnelle.
class PlayerArgs {
  const PlayerArgs(this.itemId, {this.start, this.mediaSourceId});

  final String itemId;

  /// null = reprendre à la position enregistrée sur le serveur.
  final Duration? start;

  /// Version choisie (null = première source du serveur).
  final String? mediaSourceId;

  @override
  bool operator ==(Object other) =>
      other is PlayerArgs && other.itemId == itemId && other.start == start && other.mediaSourceId == mediaSourceId;

  @override
  int get hashCode => Object.hash(itemId, start, mediaSourceId);
}

final playerControllerProvider = NotifierProvider.autoDispose.family<PlayerController, PlayerUiState, PlayerArgs>(
  PlayerController.new,
);

/// Orchestration d'une lecture, indépendante du moteur.
///
/// Démarre la décision principale de l'EngineSelector ; si le moteur échoue avant
/// la première image (erreur ou délai dépassé), bascule automatiquement sur le
/// repli suivant (autre moteur, puis transcodage) sans intervention.
class PlayerController extends Notifier<PlayerUiState> {
  PlayerController(this.args);

  final PlayerArgs args;

  /// Délai max avant la première image : au-delà, le moteur est considéré en échec.
  static Duration startupTimeout = const Duration(seconds: 25);

  /// Pause entre la libération d'un moteur et le démarrage du suivant (décodeur vidéo rendu
  /// au système ; une seule instance 4K sur bien des téléviseurs). Nulle dans les tests.
  static Duration engineSwitchPause = const Duration(milliseconds: 400);

  /// Attente de la fiche du serveur quand le fichier est déjà sur l'appareil.
  static const localItemPatience = Duration(milliseconds: 1500);

  // Créé dans build() : ref n'est plus utilisable pendant la destruction du provider.
  late PlaybackReporter _reporter;
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Abonnements indépendants du moteur (PiP Android), annulés à la fermeture.
  final _subscriptionsForever = <StreamSubscription<Object?>>[];
  bool _closed = false;
  bool _disposing = false;
  bool _reported = false;

  /// Références conservées hors de `state` : l'état n'est plus lisible pendant la
  /// destruction du provider (sortie du lecteur par « retour »), le moteur doit
  /// pourtant être libéré.
  PlaybackEngine? _engine;
  EngineKind? _engineKind;
  PreparedPlayback? _prepared;
  PlaybackPreparer? _preparer;

  /// Démarrage en cours : première image pas encore affichée.
  bool _starting = false;
  Timer? _startupTimer;
  Duration _startPosition = Duration.zero;
  final _failures = <String>[];

  /// Démarrages, bascules et changements de piste passent un par un : deux rechargements en
  /// même temps laissaient un moteur orphelin (son en double, écran noir).
  Future<void> _queue = Future.value();

  /// Numéro du démarrage en cours : l'échec d'un démarrage déjà remplacé est ignoré.
  int _launchId = 0;

  /// Moteurs et livraisons qui ont échoué pour cette lecture : jamais repris par un
  /// changement de piste.
  final _failedRoutes = <(EngineKind, Delivery)>{};

  /// Dernière position lue ; l'instantané d'un moteur arrêté peut être remis à zéro.
  Duration _lastPosition = Duration.zero;

  /// Position de la dernière reprise après coupure (null = aucune depuis le démarrage).
  Duration? _recoveredAt;

  /// Une nouvelle coupure à moins de cette distance de la reprise n'est plus une coupure.
  static const _recoveryProgress = Duration(seconds: 5);

  /// Segments déjà passés automatiquement (une seule fois chacun, même après un retour en arrière).
  final _autoSkipped = <MediaSegment>{};

  /// L'utilisateur a fermé la carte « Épisode suivant » : elle ne revient pas.
  bool _upNextDismissed = false;

  @override
  PlayerUiState build() {
    _reporter = PlaybackReporter(
      OfflineReportSink(ref.read(playbackRepositoryProvider), ref.read(offlineProgressProvider)),
    );
    final settings = ref.read(settingsProvider);
    ref.onDispose(() {
      _disposing = true;
      unawaited(close());
    });
    _setupParty();
    Future.microtask(() => _exclusive(_start));
    _subscriptionsForever.add(
      NativePlayers.pictureInPictureChanges.listen((active) {
        if (!_closed) state = state.copyWith(pictureInPicture: active);
      }),
    );
    return PlayerUiState(subtitleStyle: settings.subtitleStyle);
  }

  PlaybackEngine? get engine => state.engine;

  Future<PlaybackPreparer> _getPreparer() async => _preparer ??= await ref.read(playbackPreparerProvider)();

  /// Chronomètre du démarrage (clic sur Lecture → première image), dans les journaux.
  final _startClock = Stopwatch();

  void _mark(String step) => AppLog.i('player', 'Démarrage +${_startClock.elapsedMilliseconds} ms : $step');

  /// Exécute [action] après les rechargements déjà demandés.
  Future<void> _exclusive(Future<void> Function() action) {
    final run = _queue.then((_) => _closed ? null : action());
    _queue = run.catchError((Object _) {});
    return run;
  }

  /// « Réessayer » sur l'écran d'erreur : nouveau plan, à la dernière position lue.
  Future<void> retry() => _exclusive(() async {
    if (state.phase != PlayerPhase.error) return;
    AppLog.i('player', 'Nouvel essai demandé');
    _failures.clear();
    _failedRoutes.clear();
    _recoveredAt = null;
    state = state.copyWith(phase: PlayerPhase.preparing);
    if (_lastPosition > Duration.zero) _resumeAt = _lastPosition;
    ref.invalidate(playbackPrefetchProvider((args.itemId, args.mediaSourceId)));
    if (state.item == null) ref.invalidate(itemProvider(args.itemId));
    await _start();
  });

  /// Position de reprise d'un nouvel essai (null = celle demandée à l'ouverture).
  Duration? _resumeAt;

  Future<void> _start() async {
    _startClock.start();
    try {
      // Fiche : celle de la page d'où l'on vient (déjà en mémoire) plutôt qu'une nouvelle
      // requête ; hors connexion, celle du téléchargement (géré par itemProvider).
      final keepItem = ref.listen(itemProvider(args.itemId), (_, _) {});
      final itemFuture = ref.read(itemProvider(args.itemId).future).whenComplete(keepItem.close);
      // Fichier téléchargé : on ignore un plan préchargé plus tôt (flux du serveur) pour lire
      // le fichier local — indispensable hors connexion. Vérifié en parallèle de la fiche.
      final local = await _localFile();
      if (_closed) return;
      if (local != null) ref.invalidate(playbackPrefetchProvider((args.itemId, args.mediaSourceId)));
      // Plan et décision préchargés par la fiche si disponibles, sinon calculés maintenant.
      final preparedFuture = ref.read(playbackPrefetchProvider((args.itemId, args.mediaSourceId)).future);
      // Future.wait relance l'erreur d'origine (ApiFailure et son message précis).
      final results = await Future.wait<Object>([
        // Fichier sur l'appareil : la fiche enregistrée suffit si le serveur tarde à répondre.
        local == null
            ? itemFuture
            : itemFuture.timeout(
                localItemPatience,
                onTimeout: () => ref.read(offlineProgressProvider).apply(MediaMapper.fromDto(local.item)),
              ),
        preparedFuture,
      ]);
      final item = results[0] as MediaItem;
      final prepared = results[1] as PreparedPlayback;
      if (_closed) return;
      _mark('fiche et plan prêts (${prepared.decision.label})');
      state = state.copyWith(item: item);
      unawaited(_loadExtras(item, prepared.plan.mediaSourceId));
      await _launch(prepared, start: _resumeAt ?? args.start ?? item.resumePosition);
    } catch (e, stack) {
      _fail(e, stack);
    }
  }

  /// Démarre (ou redémarre) la lecture d'un plan avec le moteur de sa décision.
  /// Le moteur courant est réutilisé s'il est du bon type.
  Future<void> _launch(PreparedPlayback prepared, {required Duration start}) async {
    final previous = _prepared?.plan;
    final launch = ++_launchId;
    _prepared = prepared;
    _startPosition = start;
    _lastPosition = start;
    final plan = prepared.plan;
    _logPlan(prepared);
    state = state.copyWith(plan: plan, decision: prepared.decision, selection: prepared.selection);

    final kind = prepared.decision.engine;
    var engine = _engine;
    if (engine == null || _engineKind != kind) {
      final replacing = engine != null;
      await _releaseEngine();
      // Bascule d'un moteur à l'autre : on laisse au système le temps de libérer le
      // décodeur vidéo (une seule instance 4K sur bien des téléviseurs).
      if (replacing && !_closed && engineSwitchPause > Duration.zero) await Future<void>.delayed(engineSwitchPause);
      // Lecteur fermé pendant le remplacement : ref n'est plus utilisable.
      if (_closed) return;
      // Moteur préparé d'avance par la fiche si possible (libmpv : initialisation coûteuse).
      engine = await ref.read(enginePoolProvider).take(kind);
      if (_closed) {
        await engine.dispose();
        return;
      }
      _mark('moteur ${engine.name} prêt');
      _engine = engine;
      _engineKind = kind;
      await engine.setSubtitleStyle(state.subtitleStyle);
      if (state.subtitleDelay != Duration.zero) await engine.setSubtitleDelay(state.subtitleDelay);
      if (state.audioDelay != Duration.zero) await engine.setAudioDelay(state.audioDelay);
      // Fermé pendant les réglages : close() a déjà libéré ce moteur.
      if (_closed) return;
      _subscriptions.addAll([engine.snapshots.listen(_onSnapshot), engine.events.listen(_onEvent)]);
    }
    state = state.copyWith(engine: engine, phase: PlayerPhase.playing);

    _starting = true;
    _startupTimer?.cancel();
    _startupTimer = Timer(startupTimeout, () {
      _startupFailed(launch, _noImage);
    });
    try {
      // Délai aussi sur l'ouverture : un moteur bloqué retiendrait la file des rechargements.
      await engine.open(engineMediaFor(prepared, start: start)).timeout(startupTimeout);
    } catch (e) {
      await _onStartupFailure(launch, e is TimeoutException ? _noImage : '$e');
      return;
    }
    if (_closed) return;
    // Flux remplacé : le serveur peut arrêter tout de suite la conversion du précédent.
    if (previous != null && previous.playSessionId != plan.playSessionId) {
      unawaited(ref.read(playbackRepositoryProvider).stopEncoding(previous));
    }
    if (!_reported) {
      _reported = true;
      _reporter.started(plan, position: start);
    } else {
      _reporter.planChanged(plan);
    }
  }

  static String get _noImage => 'aucune image après ${startupTimeout.inSeconds} s';

  Future<LocalMedia?> _localFile() async {
    try {
      return await ref.read(downloadsRepositoryProvider).local(args.itemId);
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadExtras(MediaItem item, String mediaSourceId) async {
    final PlaybackExtras extras;
    try {
      extras = await ref.read(playbackExtrasRepositoryProvider).load(item, mediaSourceId: mediaSourceId);
    } catch (e) {
      AppLog.w('extras', 'Chapitres, segments et épisode suivant indisponibles : $e');
      return;
    }
    if (_closed) return;
    AppLog.i(
      'extras',
      '${extras.chapters.length} chapitres, trickplay ${extras.trickplay == null ? 'absent' : '${extras.trickplay!.width} px'}, '
          '${extras.segments.length} segments${extras.nextEpisode == null ? '' : ', suivant : « ${extras.nextEpisode!.name} »'}',
    );
    state = state.copyWith(extras: extras);
  }

  /// Segments et épisode suivant, à chaque instantané du moteur.
  void _trackPosition(PlayerSnapshot s) {
    if (_starting || s.status != PlaybackStatus.ready) return;
    final extras = state.extras;
    final segment = extras.skippableAt(s.position);
    if (segment != state.segment) state = state.copyWith(segment: () => segment);
    if (segment != null && _sync == null && ref.read(settingsProvider).autoSkipSegments && _autoSkipped.add(segment)) {
      AppLog.i('player', 'Segment passé automatiquement : ${segment.type.name}');
      unawaited(seek(segment.end));
    }
    final upNextAt = extras.upNextAt(s.duration);
    final showUpNext = upNextAt != null && s.position >= upNextAt && !_upNextDismissed;
    if (showUpNext != state.upNext) {
      state = state.copyWith(upNext: showUpNext);
      // Plan et moteur de l'épisode suivant préparés pendant le générique.
      if (showUpNext) ref.read(playbackPrefetchProvider((extras.nextEpisode!.id, null)));
    }
  }

  Future<void> skipSegment() async {
    final segment = state.segment;
    if (segment != null) await seek(segment.end);
  }

  void dismissUpNext() {
    _upNextDismissed = true;
    state = state.copyWith(upNext: false);
  }

  /// Enchaîne l'épisode suivant : fin de session propre, puis l'écran remplace le lecteur.
  Future<void> playNext() async {
    final next = state.extras.nextEpisode;
    if (next == null || _closed) return;
    AppLog.i('player', 'Épisode suivant : « ${next.name} »');
    state = state.copyWith(nextItemId: next.id);
    await close();
  }

  /// Recherche de sous-titres via les fournisseurs du serveur (langue ISO 639-2).
  Future<List<RemoteSubtitle>> searchSubtitles(String language) =>
      ref.read(playbackExtrasRepositoryProvider).searchSubtitles(args.itemId, language);

  /// Télécharge un sous-titre sur le serveur puis l'affiche, sans interrompre la lecture.
  Future<void> downloadSubtitle(RemoteSubtitle subtitle) async {
    final prepared = _prepared;
    final plan = state.plan;
    if (prepared == null || plan == null) return;
    await ref.read(playbackExtrasRepositoryProvider).downloadSubtitle(args.itemId, subtitle.id);
    final known = {for (final t in plan.subtitleTracks) t.index};
    final preparer = await _getPreparer();
    MediaTrack? added;
    PlaybackPlan? refreshed;
    // Le serveur enregistre le fichier puis rafraîchit l'élément : on laisse une seconde chance.
    for (var attempt = 0; attempt < 3 && added == null; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(seconds: 2));
      final next = await preparer.planFor(
        args.itemId,
        prepared.selection,
        prepared.attempt,
        audioIndex: plan.audioIndex,
        subtitleIndex: plan.subtitleIndex,
        start: engine?.snapshot.position ?? Duration.zero,
        mediaSourceId: plan.mediaSourceId,
      );
      refreshed = next.plan;
      added = refreshed.subtitleTracks.where((t) => !known.contains(t.index)).firstOrNull;
    }
    if (_closed || refreshed == null) return;
    if (added == null) throw UnexpectedFailure(L.t('Le serveur n’a pas encore ajouté ce sous-titre. Réessayez.'));
    AppLog.i('player', 'Sous-titre téléchargé : ${added.label} (index ${added.index})');
    final updated = state.plan!.withSubtitleTracks(refreshed.subtitleTracks);
    _prepared = PreparedPlayback(
      plan: updated,
      selection: prepared.selection,
      attempt: prepared.attempt,
      audioIndex: prepared.audioIndex,
      subtitleIndex: prepared.subtitleIndex,
    );
    state = state.copyWith(plan: updated);
    await selectSubtitle(added);
  }

  Future<bool> enterPictureInPicture() async => await engine?.enterPictureInPicture() ?? false;

  Future<void> setSubtitleDelay(Duration delay) async {
    state = state.copyWith(subtitleDelay: delay);
    await engine?.setSubtitleDelay(delay);
  }

  Future<void> setAudioDelay(Duration delay) async {
    state = state.copyWith(audioDelay: delay);
    await engine?.setAudioDelay(delay);
  }

  void _onSnapshot(PlayerSnapshot s) {
    _sync?.onBuffering(s.buffering && !_starting);
    if (_starting && s.status == PlaybackStatus.ready) {
      _starting = false;
      _startupTimer?.cancel();
      _onPartyLoaded();
      if (_startClock.isRunning) {
        _mark('première image');
        _startClock.stop();
      }
      // Android : quitter l'app pendant la lecture la réduit en Picture-in-Picture.
      if (_engine?.capabilities.pictureInPicture ?? false) {
        final size = s.videoSize;
        unawaited(
          NativePlayers.setAutoPictureInPicture(
            true,
            width: size?.width.round() ?? 16,
            height: size?.height.round() ?? 9,
          ),
        );
      }
      if (state.notice != null) state = state.copyWith(notice: () => null);
    }
    if (!_starting && s.status == PlaybackStatus.ready && s.position > Duration.zero) _lastPosition = s.position;
    // Fin ou erreur : le moteur peut annoncer 0, à ne pas envoyer comme position de reprise.
    if (s.status == PlaybackStatus.ended || s.status == PlaybackStatus.error) return;
    _reporter.update(position: s.position, paused: !s.playing);
    _trackPosition(s);
  }

  /// Échec avant la première image : repli suivant de la chaîne, sinon erreur.
  void _startupFailed(int launch, String message) {
    if (_starting && launch == _launchId) unawaited(_exclusive(() => _onStartupFailure(launch, message)));
  }

  /// À appeler dans la file des rechargements (voir [_startupFailed]).
  Future<void> _onStartupFailure(int launch, String message) async {
    if (_closed || !_starting || launch != _launchId) return;
    _starting = false;
    _startupTimer?.cancel();
    final prepared = _prepared;
    if (prepared == null) return;
    final attempt = '${prepared.decision.label} : $message';
    _failures.add(attempt);
    _failedRoutes.add((prepared.decision.engine, prepared.decision.delivery));
    AppLog.w('player', 'Échec au démarrage — $attempt');
    if (!prepared.hasFallback) {
      unawaited(_stopReport());
      state = state.copyWith(
        phase: PlayerPhase.error,
        error: L.t('Le lecteur n’a pas pu lire ce fichier.'),
        technicalError: _failures.join('\n'),
        notice: () => null,
      );
      return;
    }
    try {
      final preparer = await _getPreparer();
      final next = await preparer.planFor(
        args.itemId,
        prepared.selection,
        prepared.attempt + 1,
        probe: prepared.plan,
        audioIndex: prepared.audioIndex,
        subtitleIndex: prepared.subtitleIndex,
        start: _startPosition,
        mediaSourceId: prepared.plan.mediaSourceId,
      );
      if (_closed) return;
      AppLog.i('player', 'Bascule automatique → ${next.decision.label} (${next.decision.reason})');
      state = state.copyWith(notice: () => L.f('Bascule vers {0}…', [next.decision.label]));
      await _launch(next, start: _startPosition);
    } catch (e, stack) {
      _fail(e, stack);
    }
  }

  void _logPlan(PreparedPlayback prepared) {
    final plan = prepared.plan;
    final d = prepared.decision;
    AppLog.i(
      'player',
      '« ${state.item?.name ?? plan.itemId} » → ${d.label}${prepared.attempt > 0 ? ' (repli n° ${prepared.attempt})' : ''} : '
          '${d.reason}\n'
          '  serveur : ${plan.method.label}, conteneur ${plan.container ?? '?'}, vidéo ${plan.videoCodec ?? '?'}, '
          'débit ${plan.bitrate == null ? '?' : '${(plan.bitrate! / 1e6).toStringAsFixed(1)} Mb/s'}\n'
          '  URL : ${plan.streamUrl}\n'
          '  audio : ${plan.currentAudio?.label ?? '—'} (index ${plan.audioIndex}), '
          'sous-titres : ${plan.currentSubtitle?.label ?? 'aucun'} (index ${plan.subtitleIndex}, ${d.subtitles.name})',
    );
  }

  void _fail(Object error, [StackTrace? stack]) {
    AppLog.e('player', 'Échec du démarrage de la lecture', error, stack);
    if (_closed) return;
    state = state.copyWith(
      phase: PlayerPhase.error,
      error: error is ApiFailure ? error.userMessage : L.t('La lecture n’a pas pu démarrer.'),
      technicalError: error is UnexpectedFailure ? error.technicalDetail : error.toString(),
      notice: () => null,
    );
  }

  void _onEvent(PlaybackEvent event) {
    switch (event) {
      case PlaybackCompleted() when _isCut():
        unawaited(_recover('flux terminé à ${_lastPosition.inSeconds} s'));
      case PlaybackCompleted() when _sync != null:
        unawaited(close());
      case PlaybackCompleted():
        final autoNext = ref.read(settingsProvider).autoPlayNext && !_upNextDismissed;
        unawaited(state.extras.nextEpisode != null && autoNext ? playNext() : close());
      case PlaybackFailed(:final message):
        if (_starting) {
          _startupFailed(_launchId, message);
          return;
        }
        if (_canRecover()) {
          unawaited(_recover(message));
          return;
        }
        AppLog.e('player', 'Le moteur ${_engine?.name} a échoué : $message');
        unawaited(_stopReport());
        state = state.copyWith(
          phase: PlayerPhase.error,
          error: L.t('Le lecteur n’a pas pu lire ce fichier.'),
          technicalError: '${_engine?.name} : $message',
        );
    }
  }

  /// Session signalée terminée en échec ; un nouvel essai en ouvrira une autre.
  Future<void> _stopReport() {
    _reported = false;
    return _reporter.stop(failed: true);
  }

  /// « Fin » annoncée loin de la fin : le réseau ou le serveur a coupé le flux. Sans cela, une
  /// coupure marquait la lecture terminée et enchaînait l'épisode suivant.
  bool _isCut() {
    if (_starting || !_canRecover()) return false;
    final duration = _engine?.snapshot.duration ?? Duration.zero;
    if (duration <= Duration.zero) return false;
    // Durées annoncées un peu trop longues : 2 % de marge, entre 10 s et 1 min.
    final margin = Duration(milliseconds: (duration.inMilliseconds * 0.02).round().clamp(10000, 60000));
    return _lastPosition < duration - margin;
  }

  /// Reprise possible, sauf si la précédente n'a pas avancé (fichier réellement tronqué, panne).
  bool _canRecover() {
    final at = _recoveredAt;
    return at == null || (_lastPosition - at).abs() > _recoveryProgress;
  }

  /// Lecture coupée en cours de route : on rouvre le même flux là où il s'est arrêté.
  Future<void> _recover(String why) async {
    final launch = _launchId;
    final position = _lastPosition;
    AppLog.w('player', 'Lecture coupée à ${position.inSeconds} s ($why) : reprise');
    _recoveredAt = position;
    state = state.copyWith(notice: () => L.t('Connexion perdue. Reprise de la lecture…'));
    await _exclusive(() async {
      final prepared = _prepared;
      if (prepared == null || launch != _launchId) return;
      try {
        final preparer = await _getPreparer();
        final next = await preparer.planFor(
          args.itemId,
          prepared.selection,
          prepared.attempt,
          probe: prepared.plan.streamUrl.isScheme('file') ? prepared.plan : null,
          audioIndex: prepared.audioIndex,
          subtitleIndex: prepared.subtitleIndex,
          start: position,
          mediaSourceId: prepared.plan.mediaSourceId,
        );
        if (_closed) return;
        await _launch(next, start: position);
      } catch (e, stack) {
        unawaited(_stopReport());
        _fail(e, stack);
      }
    });
  }

  /// Traduit un plan en média pour le moteur (URL, en-têtes, pistes initiales).
  EngineMedia engineMediaFor(PreparedPlayback prepared, {required Duration start}) {
    final plan = prepared.plan;
    final headers = ref.read(playbackHeadersProvider);
    final embeddedSubtitles = _engine?.capabilities.embeddedSubtitles ?? true;
    final sub = plan.currentSubtitle;
    ExternalSubtitle? external;
    int? subtitleOrdinal;
    if (sub != null) {
      final local = plan.canSwitchTracksLocally && embeddedSubtitles;
      if (sub.deliveryUrl != null && (sub.isExternal || !local)) {
        external = ExternalSubtitle(
          url: PlaybackRepository.resolve(ref.read(playbackRepositoryProvider).baseUrl, sub.deliveryUrl!),
          title: sub.label,
          language: sub.language,
        );
      } else if (local) {
        subtitleOrdinal = embeddedOrdinal(plan.subtitleTracks, sub.index);
      }
      // Sinon : sous-titre incrusté par le serveur, rien à faire côté client.
    }
    return EngineMedia(
      url: plan.streamUrl,
      headers: headers,
      start: start,
      audioOrdinal: plan.canSwitchTracksLocally ? embeddedOrdinal(plan.audioTracks, plan.audioIndex) : null,
      subtitleOrdinal: subtitleOrdinal,
      externalSubtitle: external,
      title: state.item?.name,
      // Transcodage : le serveur livre du SDR.
      hdr: plan.method != PlayMethod.transcode && (plan.source?.video?.range ?? DynamicRange.sdr) != DynamicRange.sdr,
    );
  }

  // ------------------------------------------------------------ Soirée

  SyncPlayPlayback? _sync;
  SyncRequests? _partyRequests;
  PartyStart? _party;
  Timer? _syncTimer;
  Duration? _awaitedSeek;

  /// Lecture lancée par une soirée : synchronisation avec le groupe (même logique que sous Windows).
  void _setupParty() {
    _subscriptionsForever.add(ref.read(watchPartyProvider.notifier).remoteCommands.listen(_onRemoteCommand));
    final party = ref.read(watchPartyProvider.notifier).partyFor(args.itemId);
    final client = ref.read(watchPartyProvider.notifier).client;
    if (party == null || client == null) return;
    _party = party;
    _partyRequests = client;
    _sync = SyncPlayPlayback(_EngineTarget(this), client, client.time, party.playlistItemId);
    final controller = ref.read(watchPartyProvider.notifier);
    _partyController = controller;
    _subscriptionsForever
      ..add(controller.commands.listen(_onPartyCommand))
      ..add(
        controller.groupStates.listen((s) {
          _sync?.onGroupState(s);
          _updatePartyBadge();
        }),
      );
    ref.listen(watchPartyProvider, (_, _) => _updatePartyBadge());
    // Appelé depuis build() : l'état n'existe pas encore, le badge est posé juste après.
    Future.microtask(_updatePartyBadge);
  }

  /// Ordre d'un autre appareil (« Lire sur… ») ; en soirée, c'est le groupe qui décide.
  void _onRemoteCommand(RemoteCommand remote) {
    final e = engine;
    if (_sync != null || _closed || e == null) return;
    AppLog.i('remote', 'Commande reçue : ${remote.command}');
    switch (remote.command) {
      case 'Pause':
        unawaited(e.pause());
      case 'Unpause':
        unawaited(e.play());
      case 'PlayPause':
        unawaited(togglePlay());
      case 'Stop':
        unawaited(close());
      case 'Seek' when remote.seek != null:
        unawaited(seek(remote.seek!));
    }
  }

  void _onPartyLoaded() {
    final sync = _sync;
    final party = _party;
    if (sync == null || party == null) return;
    unawaited(_engine?.pause());
    unawaited(sync.loaded(isPlaying: party.isPlaying));
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(milliseconds: 250), (_) => _partyTick());
  }

  void _partyTick() {
    final sync = _sync;
    final e = _engine;
    if (sync == null || e == null || _closed) return;
    final target = _awaitedSeek;
    final snap = e.snapshot;
    if (target != null && !snap.buffering && (snap.position - target).abs() < const Duration(milliseconds: 1500)) {
      _awaitedSeek = null;
      sync.onSeekCompleted();
    }
    sync.tick();
  }

  bool _stoppedByParty = false;
  WatchPartyController? _partyController;

  void _onPartyCommand(SyncCommand command) {
    final sync = _sync;
    if (sync == null || _closed) return;
    if (command.kind == SyncCommandKind.stop) {
      if (command.playlistItemId.isNotEmpty && command.playlistItemId.replaceAll('0', '').isNotEmpty) {
        _stoppedByParty = true;
        unawaited(close());
      }
      return;
    }
    if (command.kind == SyncCommandKind.seek && command.playlistItemId == sync.playlistItemId) {
      _awaitedSeek = command.position;
    }
    sync.apply(command);
    _updatePartyBadge();
  }

  void _updatePartyBadge() {
    if (_closed || _disposing || _sync == null) return;
    final group = ref.read(watchPartyProvider).group;
    final count = group?.participants.length ?? 0;
    state = state.copyWith(
      party: () => group == null
          ? null
          : _sync!.waiting && group.state == GroupState.waiting
          ? L.f('{0} · en attente des autres…', [group.name])
          : L.f(count > 1 ? '{0} · {1} participants' : '{0} · {1} participant', [group.name, count]),
    );
  }

  // ------------------------------------------------------------ Commandes

  Future<void> togglePlay() async {
    final e = engine;
    if (e == null) return;
    final sync = _sync;
    if (sync != null) return e.snapshot.playing ? _partyRequests?.pause() : _partyRequests?.unpause();
    e.snapshot.playing ? await e.pause() : await e.play();
  }

  Future<void> seek(Duration position) async {
    final e = engine;
    if (e == null) return;
    // En soirée : le saut est demandé au groupe, appliqué chez tous en même temps.
    if (_sync != null) return _sync!.requestSeek(position < Duration.zero ? Duration.zero : position);
    final duration = e.snapshot.duration;
    final target = position < Duration.zero
        ? Duration.zero
        : (duration > Duration.zero && position > duration ? duration : position);
    await e.seek(target);
    _reporter.seeked(target);
  }

  Future<void> seekBy(Duration delta) async {
    final e = engine;
    if (e == null) return;
    await seek(e.snapshot.position + delta);
  }

  Future<void> setRate(double rate) async => engine?.setRate(rate);

  Future<void> selectAudio(MediaTrack track) async {
    final plan = state.plan;
    if (plan == null || track.index == plan.audioIndex) return;
    await _changeTracks(audio: () => track.index);
  }

  /// [track] null = désactiver les sous-titres.
  Future<void> selectSubtitle(MediaTrack? track) async {
    final plan = state.plan;
    if (plan == null || track?.index == plan.subtitleIndex) return;
    await _changeTracks(subtitle: () => track?.index);
  }

  /// Impose un moteur pour cette lecture (feuille « Audio et sous-titres »).
  Future<void> setEnginePreference(EnginePreference preference) async {
    final plan = state.plan;
    if (plan == null || preference == (state.preference ?? EnginePreference.auto)) return;
    // Choix explicite : l'utilisateur peut redonner sa chance à un moteur qui a échoué.
    _failedRoutes.clear();
    state = state.copyWith(preference: () => preference);
    await _changeTracks();
  }

  /// Nouvelles pistes : on relance l'EngineSelector. Même moteur et même mode de
  /// livraison en lecture directe → changement instantané ; sinon, nouveau plan
  /// (et nouveau moteur si besoin) à la position courante, sans que l'utilisateur
  /// ait à comprendre pourquoi (ex. choisir des PGS bascule du natif vers mpv).
  ///
  /// Une piste non précisée garde sa valeur **au moment où la demande est traitée** : deux
  /// choix rapprochés s'additionnent au lieu que le second annule le premier.
  Future<void> _changeTracks({int? Function()? audio, int? Function()? subtitle}) => _exclusive(
    () => _applyTracks(
      audio: audio != null ? audio() : state.plan?.audioIndex,
      subtitle: subtitle != null ? subtitle() : state.plan?.subtitleIndex,
    ),
  );

  Future<void> _applyTracks({required int? audio, required int? subtitle}) async {
    final prepared = _prepared;
    final plan = state.plan;
    final e = engine;
    if (prepared == null || plan == null || e == null) return;
    try {
      final preparer = await _getPreparer();
      final selection = preparer.select(plan, audioIndex: audio, subtitleIndex: subtitle, preference: state.preference);
      if (_closed) return;
      // Première option de la chaîne qui n'a pas déjà échoué pour cette lecture.
      final usable = selection.chain.indexWhere((d) => !_failedRoutes.contains((d.engine, d.delivery)));
      final attempt = usable < 0 ? 0 : usable;
      final next = selection.chain[attempt];
      final current = prepared.decision;
      final sameRoute = next.engine == current.engine && next.delivery == current.delivery;
      if (sameRoute && plan.canSwitchTracksLocally && await _applyLocally(plan, audio: audio, subtitle: subtitle)) {
        final updated = plan.withTracks(audioIndex: audio, subtitleIndex: () => subtitle);
        _prepared = PreparedPlayback(
          plan: updated,
          selection: selection,
          attempt: attempt,
          audioIndex: audio,
          subtitleIndex: subtitle,
        );
        if (_closed) return;
        state = state.copyWith(plan: updated, decision: next, selection: selection);
        _reporter.planChanged(updated);
        return;
      }
      await _switch(selection, attempt, audio: audio, subtitle: subtitle);
    } on ApiFailure catch (f) {
      if (!_closed) {
        state = state.copyWith(notice: () => f.userMessage);
        _noticeTimer?.cancel();
        _noticeTimer = Timer(const Duration(seconds: 4), () {
          if (!_closed) state = state.copyWith(notice: () => null);
        });
      }
    }
  }

  Timer? _noticeTimer;

  /// Applique un changement de pistes sans recharger. false si impossible localement.
  Future<bool> _applyLocally(PlaybackPlan plan, {required int? audio, required int? subtitle}) async {
    final e = engine!;
    if (audio != plan.audioIndex) await e.selectAudio(embeddedOrdinal(plan.audioTracks, audio));
    if (subtitle == plan.subtitleIndex) return true;
    final track = plan.subtitleTracks.where((t) => t.index == subtitle).firstOrNull;
    if (track == null) {
      await e.selectSubtitle(null);
      return true;
    }
    final embedded = e.capabilities.embeddedSubtitles;
    // ASS ou image décrits avec le profil du lecteur natif : mpv a besoin du fichier d'origine.
    if (embedded && !hasOriginalSubtitle(track)) return false;
    if (track.deliveryUrl != null && (track.isExternal || !embedded)) {
      final base = ref.read(playbackRepositoryProvider).baseUrl;
      await e.addExternalSubtitle(
        PlaybackRepository.resolve(base, track.deliveryUrl!),
        title: track.label,
        language: track.language,
      );
      return true;
    }
    if (embedded && !track.isExternal) {
      await e.selectSubtitle(embeddedOrdinal(plan.subtitleTracks, track.index));
      return true;
    }
    return false;
  }

  /// Recharge à la position courante avec une nouvelle décision (et ses replis).
  Future<void> _switch(EngineSelection selection, int attempt, {required int? audio, required int? subtitle}) async {
    final plan = state.plan!;
    final position = _starting ? _startPosition : _lastPosition;
    state = state.copyWith(reloading: true);
    try {
      AppLog.i('player', 'Rechargement : ${selection.chain[attempt].label} (audio $audio, sous-titres $subtitle)');
      final preparer = await _getPreparer();
      final next = await preparer.planFor(
        args.itemId,
        selection,
        attempt,
        probe: plan,
        audioIndex: audio,
        subtitleIndex: subtitle,
        start: position,
        mediaSourceId: plan.mediaSourceId,
      );
      if (_closed) return;
      _failures.clear();
      await _launch(next, start: position);
    } finally {
      if (!_closed) state = state.copyWith(reloading: false);
    }
  }

  Future<void> setSubtitleStyle(SubtitleStyle style) async {
    state = state.copyWith(subtitleStyle: style);
    await engine?.setSubtitleStyle(style);
  }

  Future<void> _releaseEngine() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
    _subscriptions.clear();
    final e = _engine;
    _engine = null;
    _engineKind = null;
    if (e == null) return;
    if (!_disposing && !_closed) {
      // La surface ne doit jamais pointer vers un moteur détruit : l'écran affiche
      // l'état « préparation » le temps du remplacement.
      state = state.copyWith(phase: PlayerPhase.preparing);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await e.dispose();
  }

  /// Termine la lecture : rapport final, libération du moteur, rafraîchissement
  /// des écrans qui affichent la progression.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _startupTimer?.cancel();
    _syncTimer?.cancel();
    _noticeTimer?.cancel();
    // L'hôte quitte : la lecture s'arrête chez tous les participants, sauf si la
    // soirée vient de remplacer le lecteur par un autre titre.
    final party = _party;
    final replaced = party != null && (_partyController?.consumeReplaced(party.playlistItemId) ?? false);
    if (_sync != null && !_stoppedByParty && !replaced) {
      unawaited(_partyController?.stopForAll());
    }
    unawaited(NativePlayers.setAutoPictureInPicture(false));
    for (final s in _subscriptionsForever) {
      unawaited(s.cancel());
    }
    // Le travail de fond (rapport au serveur, libération du moteur) se poursuit après la
    // fermeture de l'écran : le contrôleur reste en vie jusqu'à la fin.
    final link = _disposing ? null : ref.keepAlive();
    final e = _engine;
    _engine = null;
    // Le son s'arrête au toucher de la croix, sans attendre la suite.
    if (e != null) unawaited(e.pause().catchError((Object _) {}));
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    _subscriptions.clear();
    // L'écran se ferme tout de suite (phase closed) : ni le rapport « stop » (aller-retour
    // réseau, plus long si le serveur transcode) ni la libération du lecteur ne le retardent.
    if (!_disposing) state = state.copyWith(phase: PlayerPhase.closed);
    final report = _reporter.stop();
    // La surface vidéo est retirée de l'écran avant la destruction du lecteur.
    if (!_disposing) await Future<void>.delayed(const Duration(milliseconds: 50));
    await e?.dispose();
    await report;
    if (!_disposing) {
      // Après le rapport : l'accueil et la fiche affichent la nouvelle progression.
      ref.invalidate(homeProvider);
      ref.invalidate(itemProvider(args.itemId));
      // Session de lecture terminée : son plan ne resservira pas.
      ref.invalidate(playbackPrefetchProvider((args.itemId, args.mediaSourceId)));
    }
    link?.close();
  }
}

/// Moteur de lecture vu par la synchronisation de soirée (commandes directes, sans passer par le groupe).
class _EngineTarget implements SyncTarget {
  _EngineTarget(this._controller);
  final PlayerController _controller;

  @override
  Duration get position => _controller._engine?.snapshot.position ?? Duration.zero;

  @override
  bool get paused => !(_controller._engine?.snapshot.playing ?? false);

  @override
  void play() => unawaited(_controller._engine?.play());

  @override
  void pause() => unawaited(_controller._engine?.pause());

  @override
  void seek(Duration position) => unawaited(_controller._engine?.seek(position));

  @override
  void setRate(double rate) => unawaited(_controller._engine?.setRate(rate));
}
