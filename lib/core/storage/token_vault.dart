import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../logging/app_log.dart';

/// Stockage sécurisé des tokens d'accès, par compte.
abstract interface class TokenVault {
  Future<String?> read(String accountId);
  Future<void> write(String accountId, String token);
  Future<void> delete(String accountId);
}

/// Mac : fichier privé. Sans compte développeur Apple, la signature de l'appli change à chaque version :
/// le trousseau redemande alors le mot de passe du Mac, et l'appli restait noire en attendant la réponse.
Future<TokenVault> openTokenVault() async => Platform.isMacOS
    ? FileTokenVault(File('${(await getApplicationSupportDirectory()).path}/jetons.json'))
    : SecureTokenVault();

class SecureTokenVault implements TokenVault {
  SecureTokenVault([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
          );

  final FlutterSecureStorage _storage;

  static String _key(String accountId) => 'token.$accountId';

  @override
  Future<String?> read(String accountId) => _storage.read(key: _key(accountId));

  @override
  Future<void> write(String accountId, String token) => _storage.write(key: _key(accountId), value: token);

  @override
  Future<void> delete(String accountId) => _storage.delete(key: _key(accountId));
}

/// Tokens dans un fichier lisible par le seul utilisateur de la session.
class FileTokenVault implements TokenVault {
  FileTokenVault(this._file);

  final File _file;
  Map<String, String>? _tokens;
  Future<void> _last = Future.value();

  Future<Map<String, String>> _load() async {
    final loaded = _tokens;
    if (loaded != null) return loaded;
    var tokens = <String, String>{};
    try {
      if (_file.existsSync()) {
        tokens = (jsonDecode(await _file.readAsString()) as Map<String, Object?>).cast<String, String>().map(
          MapEntry.new,
        );
      }
    } catch (e) {
      // Fichier illisible : il faudra se reconnecter, l'appli s'ouvre quand même.
      AppLog.w('app', 'Jetons illisibles : ${e.runtimeType}');
      tokens = {};
    }
    return _tokens ??= tokens;
  }

  /// Écritures l'une après l'autre. Le fichier devient privé avant de recevoir les jetons, puis prend
  /// la place de l'ancien d'un coup : jamais de fichier à moitié écrit.
  Future<void> _update(void Function(Map<String, String> tokens) change) {
    final done = _last.then((_) async {
      final tokens = {...await _load()};
      change(tokens);
      final next = File('${_file.path}.nouveau');
      if (next.existsSync()) await next.delete();
      await next.create(recursive: true);
      if (!Platform.isWindows) {
        final chmod = await Process.run('/bin/chmod', ['600', next.path]);
        if (chmod.exitCode != 0) throw FileSystemException('Fichier des jetons non protégé', next.path);
      }
      await next.writeAsString(jsonEncode(tokens), flush: true);
      await next.rename(_file.path);
      _tokens = tokens;
    });
    _last = done.catchError((Object _) {});
    return done;
  }

  @override
  Future<String?> read(String accountId) async => (await _load())[accountId];

  @override
  Future<void> write(String accountId, String token) => _update((t) => t[accountId] = token);

  @override
  Future<void> delete(String accountId) => _update((t) => t.remove(accountId));
}
