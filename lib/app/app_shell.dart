import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:optifin_native_player/optifin_native_player.dart' show NativeGlassView;

import '../core/design_system/design_system.dart';
import '../core/l10n/l.dart';
import '../features/requests/domain/request_blocks.dart';
import '../features/requests/presentation/request_actions.dart';
import '../features/requests/presentation/request_page_view.dart' show NewsDot;
import '../features/requests/presentation/requests_providers.dart';
import '../features/requests/presentation/requests_screen.dart';

class _Tab {
  const _Tab(this.branch, this.label, this.icon, this.selectedIcon, {this.count = 0});

  /// Rang de la branche dans le routeur : un onglet masqué ne décale pas les autres.
  final int branch;
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  /// Nouvelles à signaler.
  final int count;
}

/// Branche de l'onglet « Demande », présent seulement si le serveur a le greffon AskFin.
const requestsBranch = 2;

List<_Tab> _tabsFor(RequestsTab? requests, int news) => [
  _Tab(0, L.t('Accueil'), Icons.home_outlined, Icons.home_rounded),
  _Tab(1, L.t('Bibliothèques'), Icons.video_library_outlined, Icons.video_library_rounded),
  if (requests != null)
    _Tab(
      requestsBranch,
      requestsTabName(requests),
      Icons.playlist_add_rounded,
      Icons.playlist_add_check_rounded,
      count: news,
    ),
  _Tab(3, L.t('Recherche'), Icons.search_rounded, Icons.search_rounded),
  _Tab(4, L.t('Téléchargements'), Icons.download_for_offline_outlined, Icons.download_for_offline_rounded),
];

/// Coquille de navigation : barre d'onglets flottante en pilule de verre, centrée en bas,
/// sur tous les appareils (sur iOS, vrai verre natif). Le contenu défile dessous (extendBody).
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  StreamSubscription<RequestNewsItem>? _news;

  StatefulNavigationShell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    _news = ref.read(requestsNewsProvider.notifier).announcements.listen(_announce);
  }

  @override
  void dispose() {
    unawaited(_news?.cancel());
    super.dispose();
  }

  /// « Une demande est disponible » : un message discret, jamais par-dessus un film.
  void _announce(RequestNewsItem news) {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final action = news.action;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
        persist: false,
        content: Row(
          children: [
            Icon(requestIcon(news.icon) ?? Icons.playlist_add_check_rounded, size: 20),
            const SizedBox(width: OFSpacing.md),
            Expanded(child: Text([news.title, news.subtitle].where((t) => t.isNotEmpty).join(' : '))),
          ],
        ),
        action: action is OpenPageAction
            ? SnackBarAction(label: L.t('Voir'), onPressed: () => _openRequests(action.page))
            : null,
      ),
    );
  }

  void _openRequests(String page) {
    if (!mounted) return;
    shell.goBranch(requestsBranch);
    ref.read(requestsSectionProvider.notifier).show(page);
  }

  void _select(int index) {
    HapticFeedback.selectionClick();
    // Re-taper l'onglet courant revient à sa racine, puis, déjà à la racine, remonte en haut.
    final reselect = index == shell.currentIndex;
    final atRoot = !(shell.route.branches[index].navigatorKey.currentState?.canPop() ?? false);
    if (reselect && atRoot) {
      OFScrollToTop.request();
      return;
    }
    shell.goBranch(index, initialLocation: reselect);
  }

  @override
  Widget build(BuildContext context) {
    final requests = ref.watch(requestsTabProvider);
    final tabs = _tabsFor(requests, ref.watch(requestsNewsProvider));
    final current = tabs.indexWhere((t) => t.branch == shell.currentIndex);
    if (current < 0) {
      // Autre compte, ou greffon retiré du serveur : l'onglet ouvert n'existe plus.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && shell.currentIndex == requestsBranch && ref.read(requestsTabProvider) == null) {
          shell.goBranch(0);
        }
      });
    }
    return Scaffold(
      extendBody: true,
      body: shell,
      bottomNavigationBar: _FloatingTabBar(
        tabs: tabs,
        current: current < 0 ? 0 : current,
        onSelect: (i) => _select(tabs[i].branch),
      ),
    );
  }
}

/// Pilule flottante façon iOS 26 : l'onglet actif est une « lentille » de verre qui glisse
/// d'un onglet à l'autre avec un ressort, s'étire avec la vitesse et grossit ce qu'elle
/// survole. On peut aussi la faire glisser du doigt : relâchée, elle se pose sur l'onglet
/// le plus proche. Icône au-dessus du libellé sur téléphone, côte à côte sur tablette.
class _FloatingTabBar extends StatefulWidget {
  const _FloatingTabBar({required this.tabs, required this.current, required this.onSelect});

  final List<_Tab> tabs;
  final int current;
  final ValueChanged<int> onSelect;

  @override
  State<_FloatingTabBar> createState() => _FloatingTabBarState();
}

class _FloatingTabBarState extends State<_FloatingTabBar> with SingleTickerProviderStateMixin {
  /// Position de la lentille, en onglets (0 = premier onglet).
  late final _lens = AnimationController.unbounded(vsync: this, value: widget.current.toDouble());
  bool _dragging = false;

  List<_Tab> get _tabs => widget.tabs;

  /// Ressort peu amorti : léger dépassement, comme une goutte qui se pose.
  static const _spring = SpringDescription(mass: 1, stiffness: 320, damping: 21);
  static const _pad = 5.0;

  @override
  void didUpdateWidget(_FloatingTabBar old) {
    super.didUpdateWidget(old);
    if (old.tabs.length != widget.tabs.length) {
      // Un onglet vient d'apparaître ou de partir : la lentille reste sous le même, sans trajet.
      _lens.value = widget.current.toDouble();
    } else if (old.current != widget.current && !_dragging) {
      _moveTo(widget.current.toDouble());
    }
  }

  @override
  void dispose() {
    _lens.dispose();
    super.dispose();
  }

  void _moveTo(double target, {double? velocity}) {
    if (!OFMotion.of(context).enabled) {
      _lens.value = target;
      return;
    }
    _lens.animateWith(SpringSimulation(_spring, _lens.value, target, velocity ?? _lens.velocity));
  }

  void _dragStart(DragStartDetails _) {
    _lens.stop();
    setState(() => _dragging = true);
    HapticFeedback.selectionClick();
  }

  void _dragUpdate(DragUpdateDetails d, double tabWidth) {
    final last = _tabs.length - 1;
    final next = (_lens.value + d.delta.dx / tabWidth).clamp(-0.2, last + 0.2);
    // Petit « clic » à chaque onglet franchi.
    if (next.round() != _lens.value.round()) HapticFeedback.selectionClick();
    _lens.value = next;
  }

  void _dragEnd(DragEndDetails d, double tabWidth) {
    final velocity = d.velocity.pixelsPerSecond.dx / tabWidth;
    // L'élan prolonge un peu le geste, comme sur iOS.
    final target = (_lens.value + velocity * 0.12).round().clamp(0, _tabs.length - 1);
    setState(() => _dragging = false);
    _moveTo(target.toDouble(), velocity: velocity);
    if (target != widget.current) widget.onSelect(target);
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final accent = Theme.of(context).colorScheme.primary;
    final tablet = OFDevice.large(context);
    final available = MediaQuery.sizeOf(context).width - OFSpacing.lg * 2 - _pad * 2;
    final tabWidth = math.min(tablet ? 168.0 : 90.0, available / _tabs.length);
    final height = tablet ? 46.0 : 54.0;
    final nativeGlass = NativeGlassView.supported;

    final bar = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _dragStart,
      onHorizontalDragUpdate: (d) => _dragUpdate(d, tabWidth),
      onHorizontalDragEnd: (d) => _dragEnd(d, tabWidth),
      onHorizontalDragCancel: () => _dragEnd(DragEndDetails(), tabWidth),
      child: Padding(
        padding: const EdgeInsets.all(_pad),
        child: SizedBox(
          width: tabWidth * _tabs.length,
          height: height,
          child: AnimatedBuilder(
            animation: _lens,
            builder: (context, _) {
              final x = _lens.value;
              final moving = _lens.isAnimating ? _lens.velocity.abs() : 0.0;
              // Soulevée pendant le glissé ou le trajet : plus grande, plus claire.
              final lift = _dragging ? 1.0 : ((x - x.roundToDouble()).abs() * 3).clamp(0.0, 1.0);
              // Étirement « liquide » proportionnel à la vitesse.
              final stretch = (moving * 0.05).clamp(0.0, 0.32);
              final lensWidth = tabWidth * (1 + stretch) * (1 + 0.06 * lift);
              final lensHeight = height * (1 - stretch * 0.22) * (1 + 0.08 * lift);
              final nearest = x.round().clamp(0, _tabs.length - 1);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: x * tabWidth + (tabWidth - lensWidth) / 2,
                    top: (height - lensHeight) / 2,
                    width: lensWidth,
                    height: lensHeight,
                    child: _Lens(lift: lift),
                  ),
                  Row(
                    children: [
                      for (final (i, tab) in _tabs.indexed)
                        Semantics(
                          selected: i == widget.current,
                          button: true,
                          label: tab.count > 0 ? '${tab.label}, ${tab.count}' : tab.label,
                          excludeSemantics: true,
                          onTap: () => widget.onSelect(i),
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.onSelect(i),
                            child: SizedBox(
                              width: tabWidth,
                              height: height,
                              child: Center(
                                // Effet loupe : ce que la lentille survole grossit.
                                child: Transform.scale(
                                  scale: 1 + 0.14 * lift * (1 - (i - x).abs()).clamp(0.0, 1.0),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 3),
                                    child: _TabContent(
                                      tab: tab,
                                      selected: i == nearest,
                                      accent: accent,
                                      stacked: !tablet,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    // Rétrécit plutôt que de déborder (petits écrans, grandes polices).
    final row = FittedBox(fit: BoxFit.scaleDown, child: bar);

    return Padding(
      padding: EdgeInsets.only(bottom: bottom > 0 ? bottom - OFSpacing.xs : OFSpacing.md, top: OFSpacing.sm),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - OFSpacing.lg * 2),
          child: nativeGlass
              // iOS : vrai Liquid Glass natif sous les icônes (vue UIKit), liseré compris.
              ? Stack(
                  children: [
                    const Positioned.fill(child: NativeGlassView()),
                    row,
                  ],
                )
              : LiquidGlass(shade: 0.45, child: row),
        ),
      ),
    );
  }
}

/// Lentille de l'onglet actif : verre plus dense que la barre, liseré spéculaire ;
/// plus claire quand elle est soulevée (glissé, trajet).
class _Lens extends StatelessWidget {
  const _Lens({required this.lift});

  final double lift;

  static const _radius = BorderRadius.all(Radius.circular(OFRadius.pill));

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: GlassRimPainter(_radius, strength: 0.55 + 0.45 * lift),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: _radius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.fromRGBO(255, 255, 255, 0.16 + 0.10 * lift),
              Color.fromRGBO(255, 255, 255, 0.07 + 0.06 * lift),
            ],
          ),
          boxShadow: [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.18 + 0.12 * lift), blurRadius: 10 + 8 * lift)],
        ),
      ),
    );
  }
}

class _TabContent extends StatelessWidget {
  const _TabContent({required this.tab, required this.selected, required this.accent, required this.stacked});

  final _Tab tab;
  final bool selected;
  final Color accent;

  /// Icône au-dessus du libellé (téléphone) plutôt qu'à côté (tablette).
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final motion = OFMotion.of(context);
    final glyph = AnimatedStateIcon(
      icon: selected ? tab.selectedIcon : tab.icon,
      color: selected ? accent : OFColors.textSecondary,
      size: stacked ? 23 : 24,
    );
    final icon = tab.count == 0
        ? glyph
        : Stack(
            clipBehavior: Clip.none,
            children: [glyph, Positioned(left: 14, top: -4, child: NewsDot(tab.count))],
          );
    final label = AnimatedDefaultTextStyle(
      duration: motion.standard,
      style: DefaultTextStyle.of(context).style.merge(
        (stacked ? OFTypography.caption.copyWith(fontSize: 10.5) : OFTypography.callout).copyWith(
          color: selected ? accent : OFColors.textSecondary,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
      child: Text(tab.label, maxLines: 1, softWrap: false, overflow: TextOverflow.visible),
    );
    return stacked
        ? Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            // Écran étroit ou grande police : le libellé rétrécit, jamais l'icône.
            children: [icon, const SizedBox(height: 2), Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: label))],
          )
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                SizedBox(width: tab.count > 0 ? OFSpacing.lg : OFSpacing.sm),
                label,
              ],
            ),
          );
  }
}

/// Conteneur des onglets : garde chaque onglet en vie (état, défilement) et passe
/// de l'un à l'autre en fondu enchaîné rapide.
class FadingBranches extends StatefulWidget {
  const FadingBranches({super.key, required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  State<FadingBranches> createState() => _FadingBranchesState();
}

class _FadingBranchesState extends State<FadingBranches> {
  int? _previous;
  Timer? _timer;

  @override
  void didUpdateWidget(FadingBranches old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      _previous = old.index;
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 260), () {
        if (mounted) setState(() => _previous = null);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duration = OFMotion.of(context).standard;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final (i, child) in widget.children.indexed)
          Offstage(
            // Onglets inactifs hors écran (aucun rendu), sauf celui qui s'efface.
            offstage: i != widget.index && i != _previous,
            child: TickerMode(
              enabled: i == widget.index,
              // Onglets inactifs hors d’atteinte du clavier (sinon le focus pouvait
              // sauter dans une page cachée, comme le champ de la recherche).
              child: ExcludeFocus(
                excluding: i != widget.index,
                child: IgnorePointer(
                  ignoring: i != widget.index,
                  child: AnimatedOpacity(
                    opacity: i == widget.index ? 1 : 0,
                    duration: duration,
                    curve: OFMotion.standardCurve,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
