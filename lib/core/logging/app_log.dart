import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

enum LogLevel {
  debug('D'),
  info('I'),
  warning('W'),
  error('E');

  const LogLevel(this.letter);
  final String letter;
}

class LogEntry {
  const LogEntry(this.time, this.level, this.tag, this.message, {this.raw});

  /// Ligne relue du fichier de la session précédente, affichée telle quelle.
  final String? raw;

  final DateTime time;
  final LogLevel level;
  final String tag;
  final String message;

  String format() {
    if (raw != null) return raw!;
    final t = time.toIso8601String().substring(11, 23);
    return '$t ${level.letter}/$tag: $message';
  }
}

/// Journal de l'application, en mémoire (tampon circulaire) et dans un fichier.
///
/// Le fichier survit à un plantage : au lancement suivant, les dernières lignes de la
/// session précédente sont en tête du journal (on voit ce qui s'est passé juste avant).
///
/// Affiché et copiable depuis Paramètres › Journaux (mode debug). Les secrets
/// (tokens, clés d'API, mots de passe) sont masqués **à l'écriture** : rien de
/// sensible ne peut être copié-collé par erreur.
class AppLog extends ChangeNotifier {
  AppLog._();

  static final instance = AppLog._();

  static const capacity = 3000;

  final _entries = <LogEntry>[];

  /// Mode debug : journalise aussi les niveaux `debug` (requêtes réussies, logs mpv).
  bool verbose = false;

  List<LogEntry> get entries => List.unmodifiable(_entries);

  RandomAccessFile? _file;
  int _written = 0;
  final _pending = StringBuffer();
  Timer? _flushTimer;
  static const _maxFileBytes = 2 * 1024 * 1024;
  static const _flushDelay = Duration(milliseconds: 500);

  /// Journal sur disque : relit la session précédente puis repart d'un fichier vide.
  /// Les lignes sont écrites par lot (~500 ms) et immédiatement en cas d'erreur.
  Future<void> persistTo(File file) async {
    stopPersistence();
    try {
      if (file.existsSync()) {
        final lines = file.readAsLinesSync();
        final tail = lines.length > 400 ? lines.sublist(lines.length - 400) : lines;
        if (tail.isNotEmpty) {
          final now = DateTime.now();
          _entries.add(LogEntry(now, LogLevel.info, 'log', '', raw: '──── Session précédente ────'));
          for (final line in tail) {
            final level = switch (line.length > 13 ? line[13] : '') {
              'E' => LogLevel.error,
              'W' => LogLevel.warning,
              'D' => LogLevel.debug,
              _ => LogLevel.info,
            };
            _entries.add(LogEntry(now, level, 'log', '', raw: line));
          }
          _entries.add(LogEntry(now, LogLevel.info, 'log', '', raw: '──── Session actuelle ────'));
        }
      }
      _file = file.openSync(mode: FileMode.write);
    } catch (_) {
      // Journal sur disque indisponible : le journal en mémoire suffit.
      _file = null;
    }
  }

  /// Force l'écriture des lignes en attente et ferme le fichier (tests / réouverture).
  @visibleForTesting
  void stopPersistence() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _flush();
    _pending.clear();
    try {
      _file?.closeSync();
    } catch (_) {}
    _file = null;
    _written = 0;
  }

  void _persist(LogEntry entry) {
    if (_file == null) return;
    _pending.writeln(entry.format());
    if (entry.level == LogLevel.error) {
      _flush();
    } else {
      _flushTimer ??= Timer(_flushDelay, _flush);
    }
  }

  void _flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    final file = _file;
    if (file == null || _pending.isEmpty) return;
    final batch = _pending.toString();
    _pending.clear();
    try {
      if (_written > _maxFileBytes) {
        file.setPositionSync(0);
        file.truncateSync(0);
        _written = 0;
      }
      file.writeStringSync(batch);
      file.flushSync();
      _written += utf8.encode(batch).length;
    } catch (_) {
      _file = null;
    }
  }

  static void d(String tag, String message) => instance.add(LogLevel.debug, tag, message);
  static void i(String tag, String message) => instance.add(LogLevel.info, tag, message);

  /// Durée d'une étape (temps de chargement) mesurée par [watch].
  static void timing(String tag, String step, Stopwatch watch) => i(tag, '⏱ $step : ${watch.elapsedMilliseconds} ms');
  static void w(String tag, String message) => instance.add(LogLevel.warning, tag, message);
  static void e(String tag, String message, [Object? error, StackTrace? stack]) => instance.add(
    LogLevel.error,
    tag,
    [message, if (error != null) '$error', if (stack != null) _shortStack(stack)].join('\n'),
  );

  void add(LogLevel level, String tag, String message) {
    if (level == LogLevel.debug && !verbose) return;
    _entries.add(LogEntry(DateTime.now(), level, tag, redact(message)));
    _persist(_entries.last);
    if (_entries.length > capacity) _entries.removeRange(0, _entries.length - capacity);
    if (kDebugMode) debugPrint('[$tag] ${_entries.last.message}');
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }

  /// Texte complet à copier (niveau minimal optionnel).
  String export({LogLevel minLevel = LogLevel.debug}) =>
      _entries.where((e) => e.level.index >= minLevel.index).map((e) => e.format()).join('\n');

  static final _patterns = <(RegExp, String)>[
    (RegExp(r'Token="[^"]*"'), 'Token="***"'),
    (RegExp(r'(api_key|ApiKey|apikey|api-key)=([^&\s"]+)', caseSensitive: false), r'$1=***'),
    // Secret Quick Connect : passe dans l'adresse de la requête et vaut un mot de passe.
    (RegExp(r'([?&]secret)=([^&\s"]+)', caseSensitive: false), r'$1=***'),
    (RegExp(r'(X-Emby-Token|X-MediaBrowser-Token)["\s:=]+[^\s",}]+', caseSensitive: false), r'$1: ***'),
    (RegExp(r'"(AccessToken|Pw|Password|Secret)"\s*:\s*"[^"]*"', caseSensitive: false), r'"$1":"***"'),
  ];

  /// Masque les secrets connus dans un texte.
  static String redact(String input) {
    var out = input;
    for (final (pattern, replacement) in _patterns) {
      out = out.replaceAllMapped(pattern, (m) {
        var r = replacement;
        for (var g = 1; g <= m.groupCount; g++) {
          r = r.replaceAll('\$$g', m.group(g) ?? '');
        }
        return r;
      });
    }
    return out;
  }

  static String _shortStack(StackTrace stack) => stack.toString().split('\n').take(8).join('\n');
}
