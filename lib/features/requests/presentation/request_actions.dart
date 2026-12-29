import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/navigation.dart';
import '../../../core/design_system/design_system.dart';
import '../../../core/l10n/l.dart';
import '../../../core/network/api_failure.dart';
import '../domain/request_blocks.dart';
import 'requests_providers.dart';

/// Icônes Material nommées par le greffon ; une icône inconnue ne montre rien.
IconData? requestIcon(String? name) => switch (name) {
  'add' => Icons.add_rounded,
  'check' => Icons.check_rounded,
  'check_circle' => Icons.check_circle_rounded,
  'schedule' => Icons.schedule_rounded,
  'play_arrow' => Icons.play_arrow_rounded,
  'play_circle' => Icons.play_circle_rounded,
  'notifications' => Icons.notifications_rounded,
  'refresh' => Icons.refresh_rounded,
  'playlist_add' => Icons.playlist_add_rounded,
  'block' => Icons.block_rounded,
  'download' => Icons.download_rounded,
  'error' => Icons.error_outline_rounded,
  _ => null,
};

Color requestToneColor(RequestTone tone) => switch (tone) {
  RequestTone.neutral => OFColors.textSecondary,
  RequestTone.info => OFColors.accentFallback,
  RequestTone.success => OFColors.success,
  RequestTone.warning => OFColors.warning,
  RequestTone.danger => OFColors.danger,
};

/// Adresse, dans l'appli, d'une page décrite par le greffon.
String requestsPageLocation(String page) =>
    Uri(path: '/requests/page', queryParameters: {'p': page}).toString();

/// Lance une action décrite par le greffon. [values] : le formulaire qui l'envoie.
Future<void> runRequestAction(
  BuildContext context,
  WidgetRef ref,
  RequestAction action, {
  Map<String, Object> values = const {},
}) async {
  switch (action) {
    case OpenPageAction(:final page):
      unawaited(context.push(requestsPageLocation(page)));
    case OpenItemAction(:final itemId):
      context.openItemId(itemId);
    case OpenWebAction(:final url):
      try {
        await launchUrl(url, mode: LaunchMode.externalApplication);
      } catch (_) {
        if (context.mounted) _say(context, L.t('Impossible d’ouvrir cette adresse.'));
      }
    case DoAction(:final name, :final confirm):
      if (confirm != null && !await _confirm(context, confirm)) return;
      if (!context.mounted) return;
      // Pris maintenant : l'écran peut être fermé avant la réponse.
      final messenger = ScaffoldMessenger.of(context);
      final revision = ref.read(requestsRevisionProvider.notifier);
      RequestOutcome outcome;
      try {
        outcome = await ref.read(requestsRepositoryProvider).act(name, values);
      } catch (e) {
        outcome = RequestOutcome(ok: false, message: ApiFailure.from(e).userMessage, close: false);
      }
      final text = outcome.message.isNotEmpty ? outcome.message : (outcome.ok ? '' : L.t('L’action a échoué.'));
      if (text.isNotEmpty) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
      }
      if (!outcome.ok) return;
      if (outcome.close && context.mounted && (ModalRoute.of(context)?.isCurrent ?? false) && context.canPop()) {
        context.pop();
      }
      revision.bump();
  }
}

void _say(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));

Future<bool> _confirm(BuildContext context, String question) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(question, style: OFTypography.body),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(L.t('Non'))),
          TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(L.t('Oui'))),
        ],
      ),
    ) ??
    false;
