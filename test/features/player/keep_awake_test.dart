import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/features/player/domain/playback_engine.dart';
import 'package:optifin/features/player/presentation/keep_awake.dart';

class _Engine implements PlaybackEngine {
  final _changes = StreamController<PlayerSnapshot>.broadcast(sync: true);
  @override
  PlayerSnapshot snapshot = const PlayerSnapshot();
  @override
  Stream<PlayerSnapshot> get snapshots => _changes.stream;

  void playing(bool on) => _changes.add(snapshot = PlayerSnapshot(playing: on));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late List<bool> calls;
  setUp(() => calls = []);

  Widget app(List<Widget> players) => ProviderScope(
    overrides: [screenAwakeProvider.overrideWithValue((on) async => calls.add(on))],
    child: Column(children: players),
  );
  Widget player(String key, _Engine? engine, {bool hold = false}) =>
      KeepAwake(key: ValueKey(key), engine: engine, hold: hold, child: const SizedBox());

  testWidgets('écran allumé pendant la lecture, veille rendue en pause et à la fermeture', (t) async {
    final engine = _Engine();
    await t.pumpWidget(app([player('a', null, hold: true)]));
    expect(calls, [true]);
    engine.playing(true);
    await t.pumpWidget(app([player('a', engine)]));
    engine.playing(true);
    expect(calls, [true], reason: 'aucun appel répété');
    engine.playing(false);
    expect(calls, [true, false]);
    engine.playing(true);
    expect(calls, [true, false, true]);
    await t.pumpWidget(app(const []));
    expect(calls, [true, false, true, false]);
  });

  testWidgets('épisode suivant : fermer l’ancien lecteur ne rend pas la veille', (t) async {
    final first = _Engine()..playing(true);
    await t.pumpWidget(app([player('a', first)]));
    await t.pumpWidget(app([player('a', first), player('b', null, hold: true)]));
    await t.pumpWidget(app([player('b', null, hold: true)]));
    expect(calls.last, isTrue);
  });
}
