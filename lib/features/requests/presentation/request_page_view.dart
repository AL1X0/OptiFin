import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/design_system/design_system.dart';
import '../../../core/l10n/l.dart';
import '../../../core/network/api_failure.dart';
import '../../common/presentation/media_cards.dart';
import '../../home/domain/home_data.dart' show CardStyle;
import '../domain/request_blocks.dart';
import 'request_actions.dart';
import 'request_form.dart';
import 'requests_providers.dart';

/// Pastille rouge avec un nombre.
class NewsDot extends StatelessWidget {
  const NewsDot(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
    padding: const EdgeInsets.symmetric(horizontal: 5),
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      color: OFColors.danger,
      borderRadius: BorderRadius.all(Radius.circular(OFRadius.pill)),
    ),
    child: Text(
      count > 99 ? '99+' : '$count',
      style: const TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w700, color: Colors.white),
    ),
  );
}

/// Les blocs d'une page du greffon, à placer dans un `CustomScrollView`.
class RequestPageView extends ConsumerStatefulWidget {
  const RequestPageView({super.key, required this.page, this.nested = false});

  final String page;

  /// Résultats affichés sous un champ de recherche : pas de second champ.
  final bool nested;

  @override
  ConsumerState<RequestPageView> createState() => _RequestPageViewState();
}

class _RequestPageViewState extends ConsumerState<RequestPageView> {
  Timer? _refresh;
  RequestsPageData? _shown;
  String _search = '';
  String _searchTemplate = '';

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  /// Une nouvelle lecture de la page vient d'arriver.
  void _received(RequestsPageData data) {
    if (identical(data, _shown)) return;
    _shown = data;
    _schedule(data);
    final onShow = data.onShow;
    if (onShow is DoAction) {
      // Seulement quand la personne voit vraiment la page (« tout est lu »).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _visible) unawaited(_shownAction(onShow));
      });
    }
  }

  Future<void> _shownAction(DoAction action) async {
    if (ref.read(requestsNewsProvider) == 0) return;
    try {
      final outcome = await ref.read(requestsRepositoryProvider).act(action.name);
      if (mounted && outcome.ok) ref.read(requestsNewsProvider.notifier).clear();
    } catch (_) {
      // Sans gravité : la pastille reste, on réessaiera à la prochaine ouverture.
    }
  }

  bool get _visible {
    final state = WidgetsBinding.instance.lifecycleState;
    return TickerMode.getValuesNotifier(context).value.enabled &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        (state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive);
  }

  void _schedule(RequestsPageData data) {
    _refresh?.cancel();
    final seconds = data.refreshSeconds;
    if (seconds == null) return;
    _refresh = Timer.periodic(Duration(seconds: seconds), (_) {
      if (mounted && _visible && !ref.read(requestsPageProvider(widget.page)).isLoading) {
        ref.invalidate(requestsPageProvider(widget.page));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(requestsPageProvider(widget.page));
    final data = async.value;
    if (data == null) {
      return SliverToBoxAdapter(
        child: async.hasError && !async.isLoading
            ? StatusMessage(
                icon: Icons.cloud_off_rounded,
                text: ApiFailure.from(async.error!).userMessage,
                onRetry: () => ref.invalidate(requestsPageProvider(widget.page)),
              )
            : const Column(
                children: [
                  SkeletonRow(style: CardStyle.poster),
                  SizedBox(height: OFSpacing.xxl),
                  SkeletonRow(style: CardStyle.poster),
                ],
              ),
      );
    }
    _received(data);

    final slivers = <Widget>[];
    for (final (i, block) in data.blocks.indexed) {
      if (block is SearchBlock) {
        if (widget.nested) continue;
        slivers.add(
          SliverToBoxAdapter(
            key: const ValueKey('search'),
            child: _SearchField(
              block: block,
              onSearch: (q) => setState(() {
                _search = q;
                _searchTemplate = block.page;
              }),
            ),
          ),
        );
        if (_search.length >= 2) {
          // Les résultats prennent la place du reste de la page.
          final page = RequestsTab.searchPage(_searchTemplate, _search);
          slivers.add(RequestPageView(key: ValueKey(page), page: page, nested: true));
          break;
        }
        continue;
      }
      slivers.add(
        SliverPadding(
          key: ValueKey('${block.runtimeType}-$i'),
          padding: const EdgeInsets.only(bottom: OFSpacing.xl),
          sliver: switch (block) {
            CardsBlock(grid: true) => _CardGrid(block: block),
            ListBlock() => _Entries(block: block),
            _ => SliverToBoxAdapter(
              child: _Block(block: block, onRetry: () => ref.invalidate(requestsPageProvider(widget.page))),
            ),
          },
        ),
      );
    }
    return SliverMainAxisGroup(slivers: slivers);
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.block, required this.onRetry});

  final RequestBlock block;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final gutter = EdgeInsets.symmetric(horizontal: OFSpacing.gutterOf(context));
    return switch (block) {
      final HeroBlock b => _Hero(block: b),
      final HeaderBlock b => _Header(block: b),
      final CardsBlock b => _CardRow(block: b),
      final NoticeBlock b => Padding(padding: gutter, child: _Readable(child: _Notice(block: b))),
      final TextBlock b => Padding(
        padding: gutter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (b.title != null) ...[
              Text(b.title!, style: OFTypography.title2),
              const SizedBox(height: OFSpacing.sm),
            ],
            Text(b.text, style: OFTypography.body.copyWith(color: OFColors.textSecondary)),
          ],
        ),
      ),
      final ButtonsBlock b => Padding(padding: gutter, child: RequestButtons(buttons: b.buttons)),
      final FormBlock b => Padding(padding: gutter, child: _Readable(child: RequestForm(block: b))),
      final MessageBlock b => _Message(block: b, onRetry: onRetry),
      ListBlock() || SearchBlock() => const SizedBox.shrink(),
    };
  }
}

/// Sur tablette et Mac, les textes et formulaires ne s'étirent pas sur tout l'écran.
class _Readable extends StatelessWidget {
  const _Readable({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );
}

/// Boutons décrits par le greffon ; chacun montre son attente et ne part qu'une fois.
class RequestButtons extends StatelessWidget {
  const RequestButtons({super.key, required this.buttons, this.compact = false});

  final List<RequestButton> buttons;
  final bool compact;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: OFSpacing.sm,
    runSpacing: OFSpacing.sm,
    children: [for (final b in buttons) RequestActionButton(key: ValueKey(b.label), button: b, compact: compact)],
  );
}

class RequestActionButton extends ConsumerStatefulWidget {
  const RequestActionButton({super.key, required this.button, this.compact = false, this.values, this.expand = false});

  final RequestButton button;
  final bool compact;
  final bool expand;

  /// Valeurs du formulaire à envoyer, lues au moment de l'appui.
  final Map<String, Object> Function()? values;

  @override
  ConsumerState<RequestActionButton> createState() => _RequestActionButtonState();
}

class _RequestActionButtonState extends ConsumerState<RequestActionButton> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    final waits = widget.button.action is DoAction;
    if (waits) setState(() => _busy = true);
    await runRequestAction(context, ref, widget.button.action, values: widget.values?.call() ?? const {});
    if (mounted && waits) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.button;
    final tap = b.disabled ? null : () => unawaited(_run());
    if (widget.compact) {
      final color = b.primary ? OFColors.background : OFColors.textPrimary;
      return FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: b.primary ? OFColors.textPrimary : OFColors.surfaceGlass,
          foregroundColor: color,
          disabledBackgroundColor: OFColors.surfaceGlass,
          disabledForegroundColor: OFColors.textTertiary,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: OFSpacing.lg),
          textStyle: OFTypography.callout,
          shape: const StadiumBorder(),
        ),
        onPressed: _busy ? null : tap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_busy) ...[
              const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: OFSpacing.sm),
            ] else if (requestIcon(b.icon) != null) ...[
              Icon(requestIcon(b.icon), size: 18),
              const SizedBox(width: OFSpacing.xs),
            ],
            Flexible(
              child: Text(
                b.label,
                overflow: TextOverflow.ellipsis,
                style: OFTypography.callout.copyWith(color: b.disabled ? OFColors.textTertiary : color),
              ),
            ),
          ],
        ),
      );
    }
    return b.primary
        ? OFButton(
            label: b.label,
            icon: requestIcon(b.icon),
            loading: _busy,
            expand: widget.expand,
            onPressed: tap,
          )
        : OFButton.secondary(
            label: b.label,
            icon: requestIcon(b.icon),
            loading: _busy,
            expand: widget.expand,
            onPressed: tap,
          );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({required this.block, required this.onSearch});

  final SearchBlock block;
  final ValueChanged<String> onSearch;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  final _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _changed(String value, {Duration wait = const Duration(milliseconds: 450)}) {
    _debounce?.cancel();
    _debounce = Timer(wait, () => widget.onSearch(value.trim()));
    setState(() {}); // bouton « effacer »
  }

  @override
  Widget build(BuildContext context) {
    final gutter = OFSpacing.gutterOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, OFSpacing.xl),
      child: TextField(
        controller: _controller,
        onChanged: _changed,
        onSubmitted: (v) => _changed(v, wait: Duration.zero),
        textInputAction: TextInputAction.search,
        autocorrect: false,
        style: OFTypography.body,
        cursorColor: Theme.of(context).colorScheme.primary,
        decoration: InputDecoration(
          hintText: widget.block.placeholder,
          hintStyle: OFTypography.body.copyWith(color: OFColors.textTertiary),
          prefixIcon: const Icon(Icons.search_rounded, color: OFColors.textSecondary),
          suffixIcon: _controller.text.isEmpty
              ? null
              : IconButton(
                  tooltip: L.t('Effacer'),
                  icon: const Icon(Icons.close_rounded, color: OFColors.textSecondary),
                  onPressed: () {
                    _controller.clear();
                    _changed('', wait: Duration.zero);
                  },
                ),
          filled: true,
          fillColor: OFColors.surface,
          contentPadding: const EdgeInsets.symmetric(vertical: OFSpacing.md),
          border: const OutlineInputBorder(borderRadius: OFRadius.mdAll, borderSide: BorderSide.none),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.badge, {this.onImage = false});

  final RequestBadge badge;
  final bool onImage;

  @override
  Widget build(BuildContext context) {
    final color = requestToneColor(badge.tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        // Sur une affiche : fond opaque, lisible quelle que soit l'image.
        color: onImage ? Color.alphaBlend(color.withValues(alpha: 0.28), const Color(0xF0101012)) : color.withValues(alpha: 0.18),
        borderRadius: const BorderRadius.all(Radius.circular(OFRadius.pill)),
      ),
      child: Text(
        badge.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: OFTypography.caption.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: badge.tone == RequestTone.neutral ? OFColors.textPrimary : color,
        ),
      ),
    );
  }
}

class _Poster extends ConsumerWidget {
  const _Poster({required this.card, required this.width});

  final RequestCard card;
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = card.action;
    return Stack(
      children: [
        PosterCard(
          data: MediaCardData(id: card.key, title: card.title, subtitle: card.subtitle, imageUrl: card.image),
          width: width,
          onTap: action == null ? null : () => unawaited(runRequestAction(context, ref, action)),
        ),
        if (card.badge != null)
          Positioned(
            top: 6,
            left: 6,
            child: IgnorePointer(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: width - 12),
                child: _Badge(card.badge!, onImage: true),
              ),
            ),
          ),
      ],
    );
  }
}

class _CardRow extends ConsumerWidget {
  const _CardRow({required this.block});

  final CardsBlock block;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = cardWidthFor(CardStyle.poster, MediaQuery.sizeOf(context).width);
    final more = block.more;
    return MediaRow(
      title: block.title ?? '',
      itemCount: block.cards.length,
      itemExtent: width + OFSpacing.md,
      height: cardHeightFor(CardStyle.poster, width),
      onSeeAll: more == null ? null : () => unawaited(runRequestAction(context, ref, OpenPageAction(more))),
      itemBuilder: (_, i) => _Poster(card: block.cards[i], width: width),
    );
  }
}

/// Grille d'affiches ; la suite se charge en approchant du bas.
class _CardGrid extends ConsumerStatefulWidget {
  const _CardGrid({required this.block});

  final CardsBlock block;

  @override
  ConsumerState<_CardGrid> createState() => _CardGridState();
}

class _CardGridState extends ConsumerState<_CardGrid> {
  final List<RequestCard> _extra = [];
  late String? _more = widget.block.more;
  bool _loading = false;
  bool _failed = false;

  @override
  void didUpdateWidget(_CardGrid old) {
    super.didUpdateWidget(old);
    // Page relue : la suite déjà chargée reste, sauf si la page n'est plus la même.
    if (old.block.more != widget.block.more) {
      _extra.clear();
      _more = widget.block.more;
      _failed = false;
    }
  }

  Future<void> _loadMore() async {
    final page = _more;
    if (page == null || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final data = await ref.read(requestsRepositoryProvider).page(page);
      if (!mounted || _more != page) return;
      final grid = data.blocks.whereType<CardsBlock>().where((b) => b.grid).firstOrNull;
      _failed = grid == null && data.blocks.any((b) => b is MessageBlock && b.error);
      if (!_failed) {
        _extra.addAll(grid?.cards ?? const []);
        _more = grid?.more == page ? null : grid?.more;
      }
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = OFSpacing.gutterOf(context);
    final available = MediaQuery.sizeOf(context).width - gutter * 2;
    final wanted = cardWidthFor(CardStyle.poster, MediaQuery.sizeOf(context).width);
    final columns = ((available + OFSpacing.md) / (wanted + OFSpacing.md)).round().clamp(2, 12);
    final width = (available - OFSpacing.md * (columns - 1)) / columns;
    // Deux pages voisines peuvent contenir le même titre : le classement bouge.
    final seen = <String>{};
    final cards = [
      for (final c in [...widget.block.cards, ..._extra])
        if (seen.add(c.key)) c,
    ];
    return SliverMainAxisGroup(
      slivers: [
        if (widget.block.title != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, OFSpacing.md),
              child: Text(widget.block.title!, style: OFTypography.title2),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: OFSpacing.md,
              mainAxisSpacing: OFSpacing.lg,
              mainAxisExtent: cardHeightFor(CardStyle.poster, width),
            ),
            itemCount: cards.length,
            itemBuilder: (_, i) {
              // Avant-dernière rangée construite : on va chercher la suite.
              if (_more != null && !_failed && !_loading && i >= cards.length - columns * 2) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_failed) unawaited(_loadMore());
                });
              }
              return _Poster(card: cards[i], width: width);
            },
          ),
        ),
        if (_loading || _failed)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(OFSpacing.xl),
              child: Center(
                child: _failed
                    ? OFButton.secondary(label: L.t('Réessayer'), onPressed: () => unawaited(_loadMore()))
                    : const OFLoader(),
              ),
            ),
          ),
      ],
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.block});

  final HeroBlock block;

  @override
  Widget build(BuildContext context) {
    final gutter = OFSpacing.gutterOf(context);
    final width = MediaQuery.sizeOf(context).width - gutter * 2;
    final large = width >= 600;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: ClipRRect(
        borderRadius: OFRadius.lgAll,
        child: Stack(
          children: [
            Positioned.fill(
              child: OFImage(
                url: block.image,
                decodeWidth: (width * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(1, 1920),
              ),
            ),
            const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: OFColors.scrim))),
            Container(
              constraints: BoxConstraints(minHeight: large ? 340 : 260),
              alignment: Alignment.bottomLeft,
              padding: EdgeInsets.all(large ? OFSpacing.xxl : OFSpacing.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(block.title, style: large ? OFTypography.display : OFTypography.title1),
                    if (block.subtitle.isNotEmpty) ...[
                      const SizedBox(height: OFSpacing.xs),
                      MetadataLine(
                        block.subtitle.split(' · '),
                        style: OFTypography.callout.copyWith(color: OFColors.textSecondary),
                      ),
                    ],
                    if (block.text.isNotEmpty) ...[
                      const SizedBox(height: OFSpacing.sm),
                      Text(block.text, style: OFTypography.body, maxLines: 3, overflow: TextOverflow.ellipsis),
                    ],
                    if (block.buttons.isNotEmpty) ...[
                      const SizedBox(height: OFSpacing.lg),
                      RequestButtons(buttons: block.buttons),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.block});

  final HeaderBlock block;

  @override
  Widget build(BuildContext context) {
    final gutter = OFSpacing.gutterOf(context);
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final large = size.width >= 600;
    final posterWidth = large ? 180.0 : 108.0;
    final backdropHeight = math.max(220.0, math.min(size.width * 9 / 16, size.height * 0.5));
    return Stack(
      children: [
        if (block.backdrop != null)
          SizedBox(
            width: double.infinity,
            height: backdropHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                OFImage(url: block.backdrop, decodeWidth: (size.width * dpr).ceil().clamp(1, 1920)),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x66000000), Color(0x4D000000), OFColors.background],
                      stops: [0, 0.35, 1],
                    ),
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            block.backdrop != null
                ? backdropHeight - (large ? 150 : 90)
                : MediaQuery.paddingOf(context).top + 64,
            gutter,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (block.image != null) ...[
                    ClipRRect(
                      borderRadius: OFRadius.mdAll,
                      child: SizedBox(
                        width: posterWidth,
                        height: posterWidth * 1.5,
                        child: OFImage(url: block.image, decodeWidth: (posterWidth * dpr).ceil()),
                      ),
                    ),
                    const SizedBox(width: OFSpacing.lg),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(block.title, style: large ? OFTypography.display : OFTypography.title1),
                        ),
                        if (block.subtitle.isNotEmpty) ...[
                          const SizedBox(height: OFSpacing.sm),
                          MetadataLine(
                            block.subtitle.split(' · '),
                            style: OFTypography.callout.copyWith(color: OFColors.textSecondary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (block.text.isNotEmpty) ...[
                const SizedBox(height: OFSpacing.lg),
                _Readable(
                  child: Text(block.text, style: OFTypography.body.copyWith(color: OFColors.textSecondary)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.block});

  final NoticeBlock block;

  @override
  Widget build(BuildContext context) {
    final color = requestToneColor(block.tone);
    final icon = requestIcon(block.icon);
    return Container(
      padding: const EdgeInsets.all(OFSpacing.lg),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: OFRadius.mdAll),
      child: Row(
        children: [
          if (icon != null) ...[Icon(icon, color: color, size: 22), const SizedBox(width: OFSpacing.md)],
          Expanded(child: Text(block.text, style: OFTypography.body)),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.block, required this.onRetry});

  final MessageBlock block;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Padding(
        padding: const EdgeInsets.all(OFSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              block.error ? Icons.cloud_off_rounded : Icons.movie_outlined,
              size: 44,
              color: OFColors.textTertiary,
            ),
            const SizedBox(height: OFSpacing.lg),
            if (block.title != null) ...[
              Text(block.title!, style: OFTypography.title2, textAlign: TextAlign.center),
              const SizedBox(height: OFSpacing.sm),
            ],
            if (block.text.isNotEmpty)
              Text(
                block.text,
                textAlign: TextAlign.center,
                style: OFTypography.body.copyWith(color: OFColors.textSecondary),
              ),
            if (block.retry) ...[
              const SizedBox(height: OFSpacing.lg),
              OFButton.secondary(label: L.t('Réessayer'), onPressed: onRetry),
            ],
          ],
        ),
      ),
    ),
  );
}

/// Les demandes et les suivis : une colonne sur téléphone, deux sur grand écran.
class _Entries extends StatelessWidget {
  const _Entries({required this.block});

  final ListBlock block;

  @override
  Widget build(BuildContext context) {
    final gutter = OFSpacing.gutterOf(context);
    final columns = MediaQuery.sizeOf(context).width >= 1000 ? 2 : 1;
    final rows = (block.entries.length / columns).ceil();
    return SliverMainAxisGroup(
      slivers: [
        if (block.title != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, OFSpacing.md),
              child: Text(block.title!, style: OFTypography.title2),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverList.separated(
            itemCount: rows,
            separatorBuilder: (_, _) => const SizedBox(height: OFSpacing.md),
            itemBuilder: (_, r) => columns == 1
                ? _Entry(key: ValueKey(block.entries[r].id), entry: block.entries[r])
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var c = 0; c < columns; c++) ...[
                        if (c > 0) const SizedBox(width: OFSpacing.md),
                        Expanded(
                          child: r * columns + c < block.entries.length
                              ? _Entry(
                                  key: ValueKey(block.entries[r * columns + c].id),
                                  entry: block.entries[r * columns + c],
                                )
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({super.key, required this.entry});

  final RequestEntry entry;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final accent = Theme.of(context).colorScheme.primary;
    const poster = 72.0;
    return Opacity(
      opacity: e.dimmed ? 0.55 : 1,
      child: Container(
        padding: const EdgeInsets.all(OFSpacing.md),
        decoration: const BoxDecoration(color: OFColors.surface, borderRadius: OFRadius.lgAll),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: OFRadius.mdAll,
              child: SizedBox(
                width: poster,
                height: poster * 1.5,
                child: OFImage(
                  url: e.image,
                  decodeWidth: (poster * MediaQuery.devicePixelRatioOf(context)).ceil(),
                  fallback: const ColoredBox(
                    color: OFColors.surfaceRaised,
                    child: Icon(Icons.movie_outlined, color: OFColors.textTertiary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: OFSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(e.title, style: OFTypography.headline, maxLines: 2, overflow: TextOverflow.ellipsis),
                      ),
                      if (e.badge != null) ...[
                        const SizedBox(width: OFSpacing.sm),
                        ConstrainedBox(constraints: const BoxConstraints(maxWidth: 140), child: _Badge(e.badge!)),
                      ],
                    ],
                  ),
                  if (e.subtitle.isNotEmpty) ...[
                    const SizedBox(height: OFSpacing.xxs),
                    Text(e.subtitle, style: OFTypography.caption.copyWith(color: OFColors.textSecondary)),
                  ],
                  if (e.steps.length > 1) ...[
                    const SizedBox(height: OFSpacing.md),
                    _Steps(labels: e.steps, current: e.currentStep, color: accent),
                  ],
                  if (e.percent != null) ...[
                    const SizedBox(height: OFSpacing.md),
                    ClipRRect(
                      borderRadius: OFRadius.smAll,
                      child: LinearProgressIndicator(
                        value: e.percent! / 100,
                        minHeight: 5,
                        backgroundColor: OFColors.surfaceRaised,
                      ),
                    ),
                    const SizedBox(height: OFSpacing.xs),
                    Text(
                      [L.f('{0} %', [e.percent]), if (e.progressText.isNotEmpty) e.progressText].join(' · '),
                      style: OFTypography.caption.copyWith(color: OFColors.textSecondary),
                    ),
                  ],
                  if (e.text.isNotEmpty) ...[
                    const SizedBox(height: OFSpacing.sm),
                    Text(e.text, style: OFTypography.callout.copyWith(color: OFColors.textSecondary)),
                  ],
                  if (e.buttons.isNotEmpty) ...[
                    const SizedBox(height: OFSpacing.md),
                    RequestButtons(buttons: e.buttons, compact: true),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Avancement : un trait par étape, et le nom de celle en cours.
class _Steps extends StatelessWidget {
  const _Steps({required this.labels, required this.current, required this.color});

  final List<String> labels;
  final int current;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final now = current.clamp(0, labels.length - 1);
    return Semantics(
      label: L.f('Étape {0} sur {1} : {2}', [now + 1, labels.length, labels[now]]),
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, label) in labels.indexed) ...[
            if (i > 0) const SizedBox(width: OFSpacing.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: i <= now ? color : OFColors.surfaceRaised,
                      borderRadius: OFRadius.smAll,
                    ),
                  ),
                  const SizedBox(height: OFSpacing.xs),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      label,
                      style: OFTypography.caption.copyWith(
                        fontSize: 10,
                        color: i == now ? OFColors.textPrimary : OFColors.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
