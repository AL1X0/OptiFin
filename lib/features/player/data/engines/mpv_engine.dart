import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:optifin_native_player/optifin_native_player.dart' show NativePlayers;

import '../../../../core/logging/app_log.dart';
import '../../../../core/platform/desktop_window.dart';
import '../../domain/playback_engine.dart';

/// Moteur libmpv (via media_kit) : lit quasiment tout (MKV, HEVC, AV1, DTS,
/// TrueHD, ASS, PGS…). Décodage matériel VideoToolbox / MediaCodec.
///
/// libmpv n'est chargé qu'à la première création d'un [MpvEngine] (jamais au
/// démarrage de l'app) : voir [MpvEngine.create].
class MpvEngine implements PlaybackEngine, VolumeHost {
  MpvEngine._(this._player, this._video) {
    _subscriptions.addAll([
      _player.stream.playing.listen((v) => _emit(_snapshot.copyWith(playing: v))),
      _player.stream.buffering.listen((v) => _emit(_snapshot.copyWith(buffering: v))),
      _player.stream.position.listen((v) => _emit(_snapshot.copyWith(position: v))),
      _player.stream.buffer.listen((v) => _emit(_snapshot.copyWith(buffered: v))),
      _player.stream.rate.listen((v) => _emit(_snapshot.copyWith(rate: v))),
      _player.stream.duration.listen((v) {
        if (v > Duration.zero) {
          _started = true;
          _emit(_snapshot.copyWith(duration: v, status: PlaybackStatus.ready));
        }
      }),
      _player.stream.width.listen((_) => _updateSize()),
      _player.stream.height.listen((_) => _updateSize()),
      _player.stream.completed.listen((done) {
        if (!done) return;
        _emit(_snapshot.copyWith(status: PlaybackStatus.ended, playing: false));
        _events.add(const PlaybackCompleted());
      }),
      _player.stream.log.listen(
        (log) => AppLog.instance.add(
          switch (log.level) {
            'fatal' || 'error' => LogLevel.error,
            'warn' => LogLevel.warning,
            'info' => LogLevel.info,
            _ => LogLevel.debug,
          },
          'mpv',
          '[${log.prefix}] ${log.text.trim()}',
        ),
      ),
      _player.stream.error.listen((message) {
        AppLog.w('mpv', 'Erreur : $message');
        // mpv signale aussi des erreurs non fatales (piste illisible…) une fois la lecture lancée.
        if (_started) return;
        _emit(_snapshot.copyWith(status: PlaybackStatus.error, error: message));
        _events.add(PlaybackFailed(message, duringStartup: true));
      }),
    ]);
    // Images perdues (overlay de debug) : lues toutes les 2 s, seulement pendant la lecture.
    _dropTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollDroppedFrames());
  }

  Timer? _dropTimer;

  Future<void> _pollDroppedFrames() async {
    final native = _native;
    if (native == null || !_snapshot.playing) return;
    try {
      final vo = int.tryParse(await native.getProperty('frame-drop-count')) ?? 0;
      final decoder = int.tryParse(await native.getProperty('decoder-frame-drop-count')) ?? 0;
      if (!_snapshots.isClosed) _emit(_snapshot.copyWith(droppedFrames: vo + decoder));
    } catch (_) {
      // Propriété indisponible : on n'affiche rien.
    }
  }

  static bool _initialized = false;

  /// Mac : un seul lecteur mpv, repris d'une vidéo à l'autre. En détruire un pendant que le suivant
  /// s'ouvre bloquait ou fermait l'appli.
  static (Player, VideoController)? _spare;
  static bool _lent = false;

  Future<void> _resetForReuse() async {
    await _player.setRate(1);
    await _player.setVolume(100);
    await _player.setAudioTrack(AudioTrack.auto());
    await _player.setSubtitleTrack(SubtitleTrack.auto());
    await setSubtitleDelay(Duration.zero);
    await setAudioDelay(Duration.zero);
  }

  /// Charge libmpv à la demande puis crée le moteur.
  /// [verbose] : logs mpv détaillés (mode debug).
  static Future<MpvEngine> create({bool verbose = false}) async {
    if (!_initialized) {
      MediaKit.ensureInitialized();
      _initialized = true;
    }
    const hwdec = 'auto-safe';
    if (Platform.isMacOS) {
      // Épisode suivant : l'écran précédent rend son lecteur juste après l'ouverture du nouveau.
      for (var i = 0; i < 30 && _lent && _spare == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final spare = _spare;
      if (spare != null) {
        _spare = null;
        AppLog.i('mpv', 'Reprise du lecteur précédent');
        final engine = MpvEngine._(spare.$1, spare.$2);
        await engine._resetForReuse();
        return engine;
      }
      _lent = true;
    }
    final gpu = !Platform.isMacOS || await DesktopWindow.acceleratedVideo();
    AppLog.i('mpv', 'Création du moteur (libmpv, décodage matériel $hwdec${gpu ? '' : ', image sans carte graphique'})');
    final player = Player(
      configuration: PlayerConfiguration(
        title: 'OptiFin',
        // Sous-titres rendus par mpv/libass dans l'image : styles ASS et PGS fidèles.
        libass: true,
        // Tampon démuxeur généreux : remux 4K à haut débit sans à-coups (réduit sur les box TV,
        // souvent limitées à 1,5 Go de mémoire).
        bufferSize: 96 * 1024 * 1024,
        logLevel: verbose ? MPVLogLevel.info : MPVLogLevel.warn,
      ),
    );
    final video = VideoController(
      player,
      configuration: VideoControllerConfiguration(enableHardwareAcceleration: gpu, hwdec: hwdec),
    );
    final engine = MpvEngine._(player, video);
    await engine._configure();
    return engine;
  }

  final Player _player;
  final VideoController _video;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _snapshots = StreamController<PlayerSnapshot>.broadcast();
  final _events = StreamController<PlaybackEvent>.broadcast();
  PlayerSnapshot _snapshot = const PlayerSnapshot();
  bool _started = false;

  NativePlayer? get _native => _player.platform is NativePlayer ? _player.platform! as NativePlayer : null;

  Future<void> _set(String property, String value) async {
    try {
      await _native?.setProperty(property, value);
    } catch (_) {
      // Propriété inconnue de cette version de mpv : ignorée.
    }
  }

  Future<void> _configure() async {
    // libass sur Android n'a pas d'accès fontconfig : on lui donne les polices système,
    // sinon les sous-titres texte seraient invisibles.
    if (Platform.isAndroid) {
      await _set('sub-fonts-dir', '/system/fonts');
      await _set('sub-font', 'Roboto');
    }
    await _set('sub-ass-override', 'scale'); // garde les styles ASS, applique la taille choisie
    await _set('demuxer-readahead-secs', '30');
    await _set('cache', 'yes');
  }

  void _updateSize() {
    final w = _player.state.width;
    final h = _player.state.height;
    if (w != null && h != null && w > 0 && h > 0) {
      _emit(_snapshot.copyWith(videoSize: Size(w.toDouble(), h.toDouble())));
    }
  }

  void _emit(PlayerSnapshot s) {
    _snapshot = s;
    if (!_snapshots.isClosed) _snapshots.add(s);
  }

  @override
  String get name => 'mpv';

  @override
  EngineCapabilities get capabilities => EngineCapabilities(
    // Android : PiP de l'activité entière, indépendant du moteur. iOS : réservé à AVPlayer.
    pictureInPicture: Platform.isAndroid,
    hdr: true, // tone-mapping / passthrough selon l'appareil
    assRendering: true,
    bitmapSubtitles: true,
    externalSubtitles: true,
    subtitleStyling: true,
    subtitleDelay: true,
    audioDelay: true,
  );

  @override
  PlayerSnapshot get snapshot => _snapshot;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  Stream<PlaybackEvent> get events => _events.stream;

  @override
  Future<void> open(EngineMedia media) async {
    _started = false;
    _emit(const PlayerSnapshot(status: PlaybackStatus.loading));
    final tracksReady = _player.stream.tracks
        .firstWhere((t) => t.audio.length > 2 || t.video.length > 2)
        .timeout(const Duration(seconds: 20), onTimeout: () => _player.state.tracks);
    await _player.open(Media(media.url.toString(), httpHeaders: media.headers, start: media.start), play: true);
    // Les pistes ne sont connues qu'après le démuxage : sélection initiale ensuite.
    unawaited(
      tracksReady.then((_) async {
        if (media.audioOrdinal != null) await selectAudio(media.audioOrdinal);
        final external = media.externalSubtitle;
        if (external != null) {
          await addExternalSubtitle(external.url, title: external.title, language: external.language);
        } else {
          await selectSubtitle(media.subtitleOrdinal);
        }
      }),
    );
  }

  static bool _isPseudo(String id) => id == 'auto' || id == 'no';

  /// Pistes réelles du fichier (sans les pseudo-pistes « auto » / « no » de mpv ni les externes).
  List<AudioTrack> get _audioTracks => [
    for (final t in _player.state.tracks.audio)
      if (!_isPseudo(t.id) && !t.uri) t,
  ];

  List<SubtitleTrack> get _subtitleTracks => [
    for (final t in _player.state.tracks.subtitle)
      if (!_isPseudo(t.id) && !t.uri && !t.data) t,
  ];

  @override
  Future<void> selectAudio(int? ordinal) async {
    final tracks = _audioTracks;
    if (ordinal == null || ordinal >= tracks.length) {
      await _player.setAudioTrack(AudioTrack.auto());
    } else {
      await _player.setAudioTrack(tracks[ordinal]);
    }
  }

  @override
  Future<void> selectSubtitle(int? ordinal) async {
    final tracks = _subtitleTracks;
    if (ordinal == null || ordinal >= tracks.length) {
      await _player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      await _player.setSubtitleTrack(tracks[ordinal]);
    }
  }

  @override
  Future<void> addExternalSubtitle(Uri url, {String? title, String? language}) =>
      _player.setSubtitleTrack(SubtitleTrack.uri(url.toString(), title: title, language: language));

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Future<void> setSubtitleStyle(SubtitleStyle style) async {
    String hex(Color c) =>
        '#${[c.a, c.r, c.g, c.b].map((v) => (v * 255).round().toRadixString(16).padLeft(2, '0')).join()}';
    await _set('sub-scale', style.scale.toStringAsFixed(2));
    await _set('sub-color', hex(style.color));
    // Marge exprimée dans la résolution de script de mpv (720 lignes).
    await _set('sub-margin-y', (style.bottomMargin * 720).round().toString());
    switch (style.background) {
      case SubtitleBackground.none:
        await _set('sub-border-style', 'outline-and-shadow');
        await _set('sub-border-size', '2.5');
        await _set('sub-shadow-offset', '0');
      case SubtitleBackground.shadow:
        await _set('sub-border-style', 'outline-and-shadow');
        await _set('sub-border-size', '1.5');
        await _set('sub-shadow-offset', '2');
      case SubtitleBackground.box:
        await _set('sub-border-style', 'opaque-box');
        await _set('sub-back-color', '#99000000');
    }
  }

  @override
  Future<bool> enterPictureInPicture() async {
    if (!Platform.isAndroid) return false;
    return NativePlayers.enterPictureInPicture(width: _player.state.width ?? 16, height: _player.state.height ?? 9);
  }

  @override
  double get volume => _player.state.volume / 100;

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume.clamp(0.0, 1.0) * 100);

  @override
  Future<void> setSubtitleDelay(Duration delay) => _set('sub-delay', (delay.inMilliseconds / 1000).toStringAsFixed(3));

  @override
  Future<void> setAudioDelay(Duration delay) => _set('audio-delay', (delay.inMilliseconds / 1000).toStringAsFixed(3));

  @override
  Widget buildView({BoxFit fit = BoxFit.contain}) => Platform.isMacOS
      // Lecteur repris : la dernière image de la vidéo précédente ne réapparaît pas.
      ? StreamBuilder<bool>(
          stream: snapshots.map((s) => s.status != PlaybackStatus.loading).distinct(),
          initialData: _snapshot.status != PlaybackStatus.loading,
          builder: (_, visible) => Visibility(
            visible: visible.data!,
            maintainState: true,
            child: _buildVideo(fit),
          ),
        )
      : _buildVideo(fit);

  Widget _buildVideo(BoxFit fit) => Video(
    controller: _video,
    controls: (_) => const SizedBox.shrink(),
    fit: fit,
    fill: Colors.black,
    // Écran allumé : géré pour tous les moteurs par KeepAwake (sinon la bascule vers le natif l'éteignait).
    wakelock: false,
    // Rendu des sous-titres délégué à libass (dans l'image).
    subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
  );

  @override
  Future<void> dispose() async {
    _dropTimer?.cancel();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _snapshots.close();
    await _events.close();
    if (Platform.isMacOS && _spare == null) {
      try {
        await _player.stop().timeout(const Duration(seconds: 5));
        _spare = (_player, _video);
        return;
      } catch (e) {
        AppLog.w('mpv', 'Lecteur non repris : $e');
        _lent = false;
      }
    }
    await _player.dispose();
  }
}
