import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/route_titles.dart';
import '../../../core/design_system/design_system.dart';
import '../../../core/l10n/l.dart';
import '../domain/request_blocks.dart';
import 'request_page_view.dart';
import 'requests_providers.dart';

/// Nom de l'onglet, choisi dans le greffon (traduit s'il a gardé celui d'origine).
String requestsTabName(RequestsTab? tab) =>
    tab == null || tab.name == 'Demande' ? L.t('Demande') : tab.name;

/// Onglet « Demande » : demander un film ou une série au serveur, et suivre ses demandes.
class RequestsScreen extends ConsumerWidget {
  const RequestsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(requestsTabProvider);
    final news = ref.watch(requestsNewsProvider);
    final gutter = OFSpacing.gutterOf(context);
    final sections = tab?.pages ?? const <RequestsSection>[];
    final wanted = ref.watch(requestsSectionProvider);
    final current = sections.where((s) => s.page == wanted).firstOrNull ?? sections.firstOrNull;
    return ScrollToTopListener(
      child: Scaffold(
        body: RefreshIndicator(
          edgeOffset: MediaQuery.paddingOf(context).top + 60,
          onRefresh: () async {
            if (current == null) return;
            ref.invalidate(requestsPageProvider(current.page));
            // L'erreur éventuelle s'affiche dans la page.
            await ref.read(requestsPageProvider(current.page).future).then((_) {}, onError: (_) {});
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              OFLargeTitleSliver(title: requestsTabName(tab)),
              if (sections.length > 1)
                SliverToBoxAdapter(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.fromLTRB(gutter, OFSpacing.sm, gutter, OFSpacing.lg),
                    child: Row(
                      children: [
                        for (final (i, s) in sections.indexed) ...[
                          if (i > 0) const SizedBox(width: OFSpacing.sm),
                          _SectionPill(
                            label: s.title,
                            count: s.news ? news : 0,
                            selected: s == current,
                            onTap: () => ref.read(requestsSectionProvider.notifier).show(s.page),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              if (current != null) RequestPageView(key: ValueKey(current.page), page: current.page),
              SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 96)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionPill extends StatelessWidget {
  const _SectionPill({required this.label, required this.count, required this.selected, required this.onTap});

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final motion = OFMotion.of(context);
    void tap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    return Semantics(
      button: true,
      selected: selected,
      child: OFFocusable(
        onSelect: tap,
        child: GestureDetector(
          onTap: tap,
          child: AnimatedContainer(
            duration: motion.standard,
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: OFSpacing.lg),
            decoration: BoxDecoration(
              color: selected ? OFColors.textPrimary : OFColors.surfaceRaised,
              borderRadius: const BorderRadius.all(Radius.circular(OFRadius.pill)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: OFTypography.callout.copyWith(
                    fontWeight: FontWeight.w600,
                    color: selected ? OFColors.background : OFColors.textPrimary,
                  ),
                ),
                if (count > 0) ...[const SizedBox(width: OFSpacing.sm), NewsDot(count)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Une page ouverte depuis l'onglet : un titre, une liste complète.
class RequestsPageScreen extends ConsumerWidget {
  const RequestsPageScreen({super.key, required this.page});

  final String page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(requestsPageProvider(page)).value;
    final title = data?.title ?? '';
    // Un en-tête illustré porte déjà le titre et passe sous la barre d'état.
    final illustrated = data?.blocks.firstOrNull is HeaderBlock;
    final top = MediaQuery.paddingOf(context).top;
    return OFRouteTitle(
      title: title,
      child: ScrollToTopListener(
        child: Scaffold(
          body: Stack(
            children: [
              CustomScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (!illustrated) ...[
                    SliverToBoxAdapter(child: SizedBox(height: top + 60)),
                    if (title.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            OFSpacing.gutterOf(context),
                            0,
                            OFSpacing.gutterOf(context),
                            OFSpacing.lg,
                          ),
                          child: Semantics(header: true, child: Text(title, style: OFTypography.title1)),
                        ),
                      ),
                  ],
                  RequestPageView(page: page),
                  SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 96)),
                ],
              ),
              Positioned(
                top: top + OFSpacing.xs,
                left: OFSpacing.gutterOf(context) - OFSpacing.sm,
                child: OFBackButton(
                  previousTitle: OFRouteTitles.previousOf(context),
                  onPressed: () => context.canPop() ? context.pop() : context.go('/requests'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
