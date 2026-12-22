import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/logging/app_log.dart';
import '../domain/playback_engine.dart';

/// Garde l'écran allumé (true) ou rend la mise en veille au système (false).
final screenAwakeProvider = Provider<Future<void> Function(bool on)>(
  (_) =>
      (on) => WakelockPlus.toggle(enable: on),
);

/// Écran allumé pendant la lecture, quel que soit le moteur : Media3 ne le demande pas lui-même et
/// le téléphone se verrouillait en plein film. En pause, la veille normale reprend.
class KeepAwake extends ConsumerStatefulWidget {
  const KeepAwake({super.key, required this.engine, required this.hold, required this.child});

  final PlaybackEngine? engine;

  /// Rester allumé même sans lecture : préparation, changement de piste, attente du groupe.
  final bool hold;
  final Widget child;

  @override
  ConsumerState<KeepAwake> createState() => _KeepAwakeState();
}

class _KeepAwakeState extends ConsumerState<KeepAwake> {
  /// Épisode suivant : le nouveau lecteur s'ouvre avant la fermeture de l'ancien, qui ne doit pas
  /// lui retirer l'écran allumé.
  static _KeepAwakeState? _owner;

  late final _toggle = ref.read(screenAwakeProvider);
  StreamSubscription<PlayerSnapshot>? _subscription;
  bool? _on;

  @override
  void initState() {
    super.initState();
    _owner = this;
    _listen();
  }

  @override
  void didUpdateWidget(KeepAwake old) {
    super.didUpdateWidget(old);
    if (!identical(old.engine, widget.engine)) _listen();
    _update();
  }

  void _listen() {
    unawaited(_subscription?.cancel());
    _subscription = widget.engine?.snapshots.listen((_) => _update());
    _update();
  }

  void _update() => _set(widget.hold || (widget.engine?.snapshot.playing ?? false));

  void _set(bool on) {
    if (_on == on || _owner != this) return;
    _on = on;
    unawaited(_toggle(on).catchError((Object e) => AppLog.w('player', 'Veille de l’écran non réglée : $e')));
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _set(false);
    if (_owner == this) _owner = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
