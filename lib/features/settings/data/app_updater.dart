import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/l10n/l.dart';
import '../../../core/logging/app_log.dart';
import '../../../core/network/api_failure.dart';

/// Version publiée plus récente que celle installée.
class AppUpdate {
  const AppUpdate({required this.version, required this.url, required this.size, this.sha256, this.notes = ''});

  final String version;
  final Uri url;
  final int size;

  /// Empreinte annoncée par GitHub, vérifiée après le téléchargement.
  final String? sha256;

  /// Nouveautés de la version, prêtes à afficher.
  final String notes;

  int get sizeMb => (size / 1e6).round();
}

/// Fichier téléchargé différent de celui publié (coupure, stockage plein, serveur intermédiaire).
class CorruptedUpdateFailure extends ApiFailure {
  const CorruptedUpdateFailure();
  @override
  String get userMessage => L.t('Le téléchargement est incomplet ou abîmé. Réessayez.');
}

/// Mise à jour de l'app mobile et Mac depuis les releases GitHub du projet.
///
/// Les releases `windows-N` et `tv-N` reprennent aussi les fichiers mobiles : seules les
/// `build-N` donnent le vrai numéro de version (1.0.N) de l'APK, de l'IPA et de l'appli Mac.
class AppUpdater {
  AppUpdater(this._dio);

  static const releases = 'https://api.github.com/repos/AL1X0/OptiFin/releases?per_page=100';
  static final downloadPage = Uri.parse('https://github.com/AL1X0/OptiFin/releases/latest');

  final Dio _dio;

  /// Fichier à chercher : image disque sur Mac, IPA sur iPhone et iPad, APK de l'architecture sur Android.
  static List<String> assetNames({required bool ios, bool mac = false, required List<String> abis}) => mac
      ? const ['OptiFin-macos.dmg']
      : ios
      ? const ['OptiFin.ipa']
      : [for (final abi in abis) 'OptiFin-android-$abi.apk'];

  /// Mise à jour disponible, ou null si l'app est à jour. Lève une [ApiFailure] si GitHub est
  /// injoignable : « à jour » ne doit jamais vouloir dire « je n'ai pas pu vérifier ».
  Future<AppUpdate?> check({required String current, required List<String> assets}) async {
    try {
      final r = await _dio.get<List<dynamic>>(
        releases,
        options: Options(headers: {'Accept': 'application/vnd.github+json'}),
      );
      return latest(r.data ?? const [], current: current, assets: assets);
    } catch (e) {
      throw ApiFailure.from(e);
    }
  }

  static AppUpdate? latest(List<dynamic> releases, {required String current, required List<String> assets}) {
    AppUpdate? best;
    for (final r in releases.whereType<Map<String, dynamic>>()) {
      if (r['draft'] == true || r['prerelease'] == true) continue;
      final build = RegExp(r'^build-(\d+)$').firstMatch('${r['tag_name']}')?.group(1);
      if (build == null) continue;
      final version = RegExp(r'\d+\.\d+\.\d+').firstMatch('${r['name'] ?? ''}')?.group(0) ?? '1.0.$build';
      if (compareVersions(version, best?.version ?? current) <= 0) continue;
      final files = [...?(r['assets'] as List<dynamic>?)?.whereType<Map<String, dynamic>>()];
      for (final name in assets) {
        final file = files.where((f) => f['name'] == name).firstOrNull;
        final url = Uri.tryParse('${file?['browser_download_url'] ?? ''}');
        if (file == null || url == null || !url.isScheme('https')) continue;
        final digest = '${file['digest'] ?? ''}';
        best = AppUpdate(
          version: version,
          url: url,
          size: (file['size'] as num?)?.toInt() ?? 0,
          sha256: digest.startsWith('sha256:') ? digest.substring(7).toLowerCase() : null,
          notes: cleanNotes('${r['body'] ?? ''}'),
        );
        break;
      }
    }
    return best;
  }

  /// Texte de la release sans les signatures de commit ni la mise en forme Markdown.
  static String cleanNotes(String body) => body
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => !RegExp(r'^[A-Z][A-Za-z]*(-[A-Za-z]+)+: ').hasMatch(l))
      .map((l) => l.replaceFirst(RegExp(r'^#+ '), '').replaceFirst(RegExp(r'^\s*[-*] '), '• ').replaceAll('**', ''))
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  static int compareVersions(String a, String b) {
    List<int> parts(String v) => [for (final p in v.split(RegExp(r'[.+-]'))) int.tryParse(p) ?? 0];
    final x = parts(a), y = parts(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0).compareTo(i < y.length ? y[i] : 0);
      if (d != 0) return d;
    }
    return 0;
  }

  /// Télécharge le fichier dans [directory]`/updates` et vérifie son empreinte.
  Future<File> download(
    AppUpdate update, {
    required Directory directory,
    void Function(double progress)? onProgress,
    CancelToken? cancel,
  }) async {
    final folder = Directory('${directory.path}/updates');
    final file = File('${folder.path}/OptiFin-${update.version}.${update.url.path.split('.').last}');
    try {
      // Une seule mise à jour à la fois : les anciennes ne s'accumulent pas dans le cache.
      if (folder.existsSync()) await folder.delete(recursive: true);
      await folder.create(recursive: true);
      await _dio.downloadUri(
        update.url,
        file.path,
        cancelToken: cancel,
        onReceiveProgress: (done, total) {
          final size = total > 0 ? total : update.size;
          if (size > 0) onProgress?.call((done / size).clamp(0.0, 1.0));
        },
      );
    } catch (e) {
      throw ApiFailure.from(e);
    }
    final expected = update.sha256;
    if (expected != null && '${await sha256.bind(file.openRead()).first}' != expected) {
      AppLog.w('update', 'Empreinte inattendue pour la version ${update.version}');
      await file.delete();
      throw const CorruptedUpdateFailure();
    }
    AppLog.i('update', 'Version ${update.version} téléchargée');
    return file;
  }
}
