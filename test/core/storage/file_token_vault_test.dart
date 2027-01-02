import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:optifin/core/storage/token_vault.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('optifin-jetons');
    file = File('${dir.path}/appli/jetons.json');
  });
  tearDown(() => dir.delete(recursive: true));

  test('jetons relus au lancement suivant, dans un fichier privé', () async {
    final vault = FileTokenVault(file);
    expect(await vault.read('a'), isNull);
    // Ensemble : aucune écriture n'efface l'autre.
    await Future.wait([vault.write('a', 'un'), vault.write('b', 'deux')]);
    final next = FileTokenVault(file);
    expect(await next.read('a'), 'un');
    expect(await next.read('b'), 'deux');
    expect(file.statSync().modeString(), 'rw-------');
    await next.delete('a');
    expect(await FileTokenVault(file).read('a'), isNull);
    expect(await FileTokenVault(file).read('b'), 'deux');
  });

  test('fichier abîmé : reconnexion, sans erreur', () async {
    await file.create(recursive: true);
    await file.writeAsString('{"a": ');
    final vault = FileTokenVault(file);
    expect(await vault.read('a'), isNull);
    await vault.write('a', 'un');
    expect(await FileTokenVault(file).read('a'), 'un');
  });
}
