import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:optifin_native_player/optifin_native_player.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/design_system/design_system.dart';
import '../../../core/l10n/l.dart';
import '../../../core/logging/app_log.dart';
import '../../../core/network/api_failure.dart';
import '../../../core/providers.dart';
import '../data/app_updater.dart';
import 'update_providers.dart';
import '../data/mac_update_installer.dart';

Future<void> showUpdateSheet(BuildContext context) =>
    showOFSheet<void>(context, builder: (_) => const UpdateSheet());

enum _Step { checking, upToDate, available, downloading, installing, permission, manual, wrongSignature, handedOver, failed }

/// Paramètres › « Rechercher une mise à jour ».
class UpdateSheet extends ConsumerStatefulWidget {
  const UpdateSheet({super.key});

  @override
  ConsumerState<UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends ConsumerState<UpdateSheet> {
  _Step _step = _Step.checking;
  AppUpdate? _update;
  String? _error;
  double _progress = 0;
  CancelToken? _cancel;

  bool get _ios => Platform.isIOS;
  bool get _mac => Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    // Déjà trouvée par la recherche automatique : rien à attendre.
    _update = ref.read(availableUpdateProvider);
    if (_update != null) {
      _step = _Step.available;
    } else {
      unawaited(_check());
    }
  }

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  void _show(_Step step) {
    if (mounted) setState(() => _step = step);
  }

  void _fail(Object e) {
    AppLog.w('update', 'Mise à jour impossible : $e');
    _error = e is UnreachableFailure || e is TimeoutFailure
        ? L.t('Impossible de vérifier : connexion à GitHub indisponible.')
        : ApiFailure.from(e).userMessage;
    _show(_Step.failed);
  }

  Future<void> _check() async {
    _show(_Step.checking);
    try {
      _update = await ref.read(availableUpdateProvider.notifier).check();
      _show(_update == null ? _Step.upToDate : _Step.available);
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _install() async {
    final update = _update;
    if (update == null) return;
    try {
      if (_ios) return await _openSideStore(update);
      if (!_mac && !await AppUpdateInstaller.canInstall()) {
        _show(_Step.permission);
        return;
      }
      _progress = 0;
      _show(_Step.downloading);
      final file = await ref
          .read(appUpdaterProvider)
          .download(
            update,
            directory: await getTemporaryDirectory(),
            cancel: _cancel = CancelToken(),
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      if (!mounted) return;
      if (_mac) return await _installMac(file);
      if (await AppUpdateInstaller.sameSignature(file.path) == false) {
        AppLog.w('update', 'APK signé avec une autre clé : installation par-dessus impossible');
        _show(_Step.wrongSignature);
        return;
      }
      await AppUpdateInstaller.install(file.path);
      _show(_Step.handedOver);
    } catch (e) {
      if (!mounted) return;
      // Annulé par la personne : retour à la proposition, ce n'est pas une panne.
      if (_cancel?.isCancelled ?? false) return _show(_Step.available);
      _fail(e);
    }
  }

  /// Mac : l'appli est remplacée puis redémarre. Si macOS s'y oppose, l'image disque s'ouvre et
  /// l'utilisateur glisse l'appli lui-même.
  Future<void> _installMac(File dmg) async {
    _show(_Step.installing);
    final installer = MacUpdateInstaller();
    try {
      if (await installer.canReplace()) {
        await installer.replaceWith(dmg);
        await installer.relaunchAfter(pid);
        exit(0);
      }
    } catch (e) {
      AppLog.w('update', 'Remplacement automatique impossible : $e');
    }
    await Process.run('open', [dmg.path]);
    _show(_Step.manual);
  }

  /// iPhone et iPad : c'est SideStore qui signe et installe ; à défaut, la page de téléchargement.
  Future<void> _openSideStore(AppUpdate update) async {
    final link = Uri.parse('sidestore://install?url=${Uri.encodeComponent('${update.url}')}');
    var opened = false;
    try {
      opened = await launchUrl(link, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) await _openPage();
    _show(_Step.handedOver);
  }

  Future<void> _openPage() => launchUrl(AppUpdater.downloadPage, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final update = _update;
    final current = ref.watch(clientIdentityProvider).version;
    final (String text, String? action, VoidCallback? onAction) = switch (_step) {
      _Step.checking => (L.t('Recherche en cours…'), null, null),
      _Step.upToDate => (L.f('OptiFin est à jour (version {0}).', [current]), null, null),
      _Step.available => (
        L.f('La version {0} est disponible ({1} Mo). Vous avez la version {2}.', [
          update!.version,
          update.sizeMb,
          current,
        ]),
        _ios
            ? L.t('Ouvrir dans SideStore')
            : _mac
            ? L.t('Installer et redémarrer')
            : L.t('Télécharger et installer'),
        () => unawaited(_install()),
      ),
      _Step.downloading => (L.f('Téléchargement… {0} %', [(_progress * 100).round()]), null, null),
      _Step.installing => (L.t('Installation… OptiFin va redémarrer.'), null, null),
      _Step.manual => (
        L.t('Quittez OptiFin, puis glissez la nouvelle version dans Applications.'),
        L.t('Relancer l’installation'),
        () => unawaited(_install()),
      ),
      _Step.permission => (
        L.t('Autorisez OptiFin à installer des applis, puis revenez ici et relancez la mise à jour.'),
        L.t('Ouvrir le réglage'),
        () {
          unawaited(AppUpdateInstaller.openPermission());
          _show(_Step.available);
        },
      ),
      _Step.wrongSignature => (
        // Une seule chaîne : le test des traductions lit les phrases dans le code.
        L.t('Cette version est signée avec une autre clé : Android refuse de l’installer par-dessus. Désinstallez OptiFin, puis installez-la depuis la page de téléchargement. Vos téléchargements et vos comptes seront à remettre.'),
        L.t('Ouvrir la page de téléchargement'),
        () => unawaited(_openPage()),
      ),
      _Step.handedOver => (
        _ios ? L.t('Terminez l’installation dans SideStore.') : L.t('Confirmez l’installation à l’écran.'),
        _ios ? null : L.t('Relancer l’installation'),
        _ios ? null : () => unawaited(_install()),
      ),
      _Step.failed => (_error ?? '', L.t('Réessayer'), () => unawaited(update == null ? _check() : _install())),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(OFSpacing.xl, OFSpacing.sm, OFSpacing.xl, OFSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(L.t('Mise à jour'), style: OFTypography.title2),
          const SizedBox(height: OFSpacing.md),
          Semantics(
            liveRegion: true,
            child: Text(text, style: OFTypography.body.copyWith(color: OFColors.textSecondary)),
          ),
          if (_step == _Step.checking || _step == _Step.downloading || _step == _Step.installing) ...[
            const SizedBox(height: OFSpacing.lg),
            LinearProgressIndicator(value: _step == _Step.downloading ? _progress : null),
          ],
          if (_step == _Step.available && update!.notes.isNotEmpty) ...[
            const SizedBox(height: OFSpacing.lg),
            // Nouveautés : défilent si elles sont longues, le bouton reste visible.
            Flexible(
              child: Container(
                padding: const EdgeInsets.all(OFSpacing.lg),
                decoration: const BoxDecoration(color: OFColors.surfaceGlass, borderRadius: OFRadius.mdAll),
                child: SingleChildScrollView(
                  child: Text(update.notes, style: OFTypography.callout.copyWith(fontWeight: FontWeight.w400)),
                ),
              ),
            ),
          ],
          if (_step == _Step.downloading) ...[
            const SizedBox(height: OFSpacing.xl),
            OFButton.secondary(label: L.t('Annuler'), expand: true, onPressed: () => _cancel?.cancel()),
          ],
          if (action != null) ...[
            const SizedBox(height: OFSpacing.xl),
            OFButton(label: action, expand: true, onPressed: onAction),
          ],
        ],
      ),
    );
  }
}

/// Bouton « Mise à jour » des écrans principaux : visible seulement quand il y en a une.
class UpdateButton extends ConsumerWidget {
  const UpdateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(availableUpdateProvider) == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: OFSpacing.md),
      child: OFGlassButton(
        icon: Icons.arrow_circle_down_rounded,
        label: L.t('Mise à jour'),
        size: 36,
        iconSize: 20,
        // Téléphone étroit : l'icône seule, le titre et le compte gardent leur place.
        showLabel: MediaQuery.sizeOf(context).width >= 380,
        onPressed: () => unawaited(showUpdateSheet(context)),
      ),
    );
  }
}
