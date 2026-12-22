import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../player/presentation/playback_providers.dart';
import '../data/home_repository.dart';
import '../domain/home_data.dart';

final homeRepositoryProvider = Provider<HomeRepository>((ref) {
  final session = ref.watch(sessionControllerProvider);
  if (session == null) throw StateError('Aucune session active');
  return HomeRepository(ref.watch(mediaRepositoryProvider), ref.watch(responseCacheProvider), session.account.id);
});

/// Accueil : cache instantané puis réseau. Gardé en vie tant que la session dure
/// (retour sur l'onglet sans rechargement).
final homeProvider = StreamProvider<HomeData>((ref) {
  final repository = ref.watch(homeRepositoryProvider);
  // Titres lus hors connexion : envoyés au serveur, puis « Reprendre » est recalculé.
  unawaited(
    Future(() => ref.read(offlineProgressFlushProvider)())
        .then((sent) {
          if (sent > 0 && ref.mounted) ref.invalidateSelf();
        })
        .catchError((Object _) {}),
  );
  return repository.watch();
});
