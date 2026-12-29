import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:optifin_native_player/optifin_native_player.dart';

import '../../../core/logging/app_log.dart';
import '../../../core/providers.dart';
import '../data/app_updater.dart';

/// Client sans lien avec le serveur Jellyfin : aucun jeton n'est envoyé à GitHub.
final appUpdaterProvider = Provider<AppUpdater>((ref) {
  final dio = Dio(
    BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 60)),
  );
  ref.onDispose(dio.close);
  return AppUpdater(dio);
});

/// Version plus récente que celle installée, ou null. Cherchée toute seule au démarrage puis au
/// retour dans l'appli, sans jamais rien télécharger ni interrompre.
final availableUpdateProvider = NotifierProvider<AvailableUpdate, AppUpdate?>(AvailableUpdate.new);

class AvailableUpdate extends Notifier<AppUpdate?> {
  /// Allumée au démarrage de l'appli (pas dans les tests : elle interroge GitHub).
  static bool automatic = false;

  /// Laisse d'abord l'accueil se charger.
  static const _afterLaunch = Duration(seconds: 5);
  static const _between = Duration(hours: 6);

  DateTime? _checkedAt;

  @override
  AppUpdate? build() {
    if (!automatic) return null;
    final timer = Timer(_afterLaunch, () => unawaited(_quietly()));
    final lifecycle = AppLifecycleListener(onResume: () => unawaited(_quietly()));
    ref.onDispose(() {
      timer.cancel();
      lifecycle.dispose();
    });
    return null;
  }

  Future<void> _quietly() async {
    final last = _checkedAt;
    if (last != null && DateTime.now().difference(last) < _between) return;
    try {
      await check();
    } catch (e) {
      AppLog.d('update', 'Recherche automatique impossible : $e');
    }
  }

  /// Demande à GitHub ; lève une `ApiFailure` s'il ne répond pas.
  Future<AppUpdate?> check() async {
    final update = await ref
        .read(appUpdaterProvider)
        .check(
          current: ref.read(clientIdentityProvider).version,
          assets: AppUpdater.assetNames(
            ios: Platform.isIOS,
            mac: Platform.isMacOS,
            abis: Platform.isAndroid ? await AppUpdateInstaller.abis() : const [],
          ),
        );
    if (!ref.mounted) return update;
    _checkedAt = DateTime.now();
    if (update != null && update.version != state?.version) AppLog.i('update', 'Version ${update.version} disponible');
    state = update;
    return update;
  }
}
