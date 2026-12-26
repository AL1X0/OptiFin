import 'dart:io';

import '../../../core/logging/app_log.dart';

/// Mise à jour de l'appli Mac : l'image disque téléchargée (et vérifiée) remplace l'appli en
/// place, puis l'appli redémarre. Rien n'est supprimé tant que la nouvelle version n'est pas prête.
class MacUpdateInstaller {
  MacUpdateInstaller({String? bundle, this.bundleId = 'app.optifin.optifin'}) : bundle = bundle ?? _currentBundle();

  /// Dossier `OptiFin.app` à remplacer ; vide si l'exécutable n'est pas dans une appli.
  final String bundle;
  final String bundleId;

  static String _currentBundle() {
    final app = File(Platform.resolvedExecutable).parent.parent.parent.path;
    return app.endsWith('.app') ? app : '';
  }

  String get _folder => Directory(bundle).parent.path;
  String get _old => '$_folder/.OptiFin-ancienne.app';
  String get _new => '$_folder/.OptiFin-nouvelle.app';

  /// Appli lancée depuis l'image disque, isolée par macOS ou dans un dossier protégé : impossible.
  Future<bool> canReplace() async {
    if (bundle.isEmpty || bundle.startsWith('/Volumes/') || bundle.contains('/AppTranslocation/')) return false;
    try {
      await (await Directory(_folder).createTemp('.optifin-essai')).delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Remplace l'appli par celle de [dmg]. En cas d'échec, l'appli actuelle reste en place.
  Future<void> replaceWith(File dmg) async {
    final mount = await Directory.systemTemp.createTemp('optifin-dmg');
    try {
      await _run('hdiutil', ['attach', '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount.path, dmg.path]);
      try {
        final source = '${mount.path}/OptiFin.app';
        await _run('codesign', ['--verify', '--deep', '--strict', source]);
        final id = await _run('/usr/libexec/PlistBuddy', [
          '-c',
          'Print :CFBundleIdentifier',
          '$source/Contents/Info.plist',
        ]);
        if (id.trim() != bundleId) throw StateError('Appli inattendue dans la mise à jour : $id');
        await _delete(_new);
        await _run('ditto', [source, _new]);
      } finally {
        await Process.run('hdiutil', ['detach', '-force', mount.path]);
      }
      await _delete(_old);
      await Directory(bundle).rename(_old);
      try {
        await Directory(_new).rename(bundle);
      } catch (_) {
        await Directory(_old).rename(bundle);
        rethrow;
      }
      AppLog.i('update', 'Nouvelle version en place');
    } finally {
      await _delete(_new);
      if (mount.existsSync()) await mount.delete().catchError((Object _) => mount);
    }
  }

  /// Rouvre l'appli dès que le processus [pid] est terminé, et retire l'ancienne version.
  Future<void> relaunchAfter(int pid) => Process.start('/bin/sh', [
    '-c',
    r'while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; rm -rf "$2"; open "$3"',
    'sh',
    '$pid',
    _old,
    bundle,
  ], mode: ProcessStartMode.detached);

  Future<void> _delete(String path) async {
    final directory = Directory(path);
    if (directory.existsSync()) await directory.delete(recursive: true);
  }

  Future<String> _run(String command, List<String> arguments) async {
    final r = await Process.run(command, arguments);
    if (r.exitCode != 0) throw ProcessException(command, arguments, '${r.stderr}'.trim(), r.exitCode);
    return '${r.stdout}';
  }
}
