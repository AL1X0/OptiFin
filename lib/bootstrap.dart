import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'core/platform/device_identity.dart';
import 'core/logging/app_log.dart';
import 'core/network/retry_policy.dart';
import 'core/providers.dart';
import 'core/storage/app_database.dart';
import 'core/storage/token_vault.dart';
import 'features/settings/presentation/settings_providers.dart';
import 'features/settings/presentation/update_providers.dart';

/// Démarrage minimal : uniquement ce qui est local et rapide (DB, trousseau).
/// Aucun appel réseau, aucun moteur de lecture (libmpv est chargé à la demande).
Future<void> bootstrap() async {
  final launch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  // Journal sur disque : lisible au lancement suivant, même après un plantage.
  try {
    final dir = await getApplicationSupportDirectory();
    await AppLog.instance.persistTo(File('${dir.path}/optifin.log'));
  } catch (_) {
    // Pas de dossier de l'app (tests) : journal en mémoire seulement.
  }
  // Toute erreur non interceptée finit dans le journal (Paramètres › Journaux).
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    AppLog.e('flutter', details.exceptionAsString(), null, details.stack);
    previousOnError?.call(details);
  };
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    AppLog.e('app', 'Erreur non interceptée', error, stack);
    return true;
  };
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
    ),
  );

  final db = AppDatabase.open();
  final vault = SecureTokenVault();
  final identityFuture = loadClientIdentity();
  final container = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db), tokenVaultProvider.overrideWithValue(vault)],
  );
  final (session, settings, identity) = await (
    // Trousseau illisible (autorisation refusée sur Mac) : écran de connexion plutôt qu'une fenêtre vide.
    container.read(accountStoreProvider).restoreActiveSession().catchError((Object e) {
      AppLog.w('app', 'Session non restaurée : $e');
      return null;
    }, test: (e) => e is PlatformException),
    loadSettings(db),
    identityFuture,
  ).wait;
  container.dispose();
  AppLog.instance.verbose = settings.debugMode;
  AppLog.i('app', 'Démarrage OptiFin ${identity.version} — session ${session == null ? 'aucune' : 'restaurée'}');
  AppLog.timing('app', 'Services prêts', launch);

  AvailableUpdate.automatic = true;
  runApp(
    ProviderScope(
      retry: networkRetry,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        tokenVaultProvider.overrideWithValue(vault),
        clientIdentityProvider.overrideWithValue(identity),
        initialSessionProvider.overrideWithValue(session),
        initialSettingsProvider.overrideWithValue(settings),
      ],
      child: const OptiFinApp(),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) => AppLog.timing('app', 'Première image', launch));
}
