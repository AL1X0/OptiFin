import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/features/player/presentation/player_screen.dart';

void main() {
  for (final hold in [Duration.zero, const Duration(milliseconds: 150)]) {
    testWidgets('toucher la barre : un seul saut, à l’endroit touché (appui ${hold.inMilliseconds} ms)', (t) async {
      final ends = <Duration>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: Scrubber(
                  position: const Duration(minutes: 30),
                  duration: const Duration(minutes: 100),
                  buffered: Duration.zero,
                  onStart: (_) {},
                  onChanged: (_) {},
                  onEnd: ends.add,
                ),
              ),
            ),
          ),
        ),
      );
      final bar = t.getRect(find.byType(Scrubber));
      for (final dx in [200.0, 300.0]) {
        ends.clear();
        final gesture = await t.startGesture(Offset(bar.left + dx, bar.center.dy));
        await t.pump(hold);
        await gesture.up();
        await t.pump(const Duration(milliseconds: 500));
        expect(ends, [Duration(minutes: dx ~/ 4)]);
      }
    });
  }
}
