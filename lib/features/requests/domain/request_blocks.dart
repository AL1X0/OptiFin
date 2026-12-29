/// L'onglet « Demande » tel que le greffon AskFin le décrit : des blocs que l'appli dessine sans
/// savoir ce qu'ils contiennent. Une nouveauté du greffon n'a donc pas besoin d'une nouvelle version
/// d'OptiFin. Règle : ce qui est inconnu ou mal formé est ignoré, jamais fatal.
library;

typedef Json = Map<String, dynamic>;

Json? _map(Object? v) => v is Map ? v.cast<String, dynamic>() : null;
List<Json> _maps(Object? v) => v is List ? [for (final e in v) ?_map(e)] : const [];
String _text(Object? v) => v is String ? v : v is num ? '$v' : '';
bool _yes(Object? v) => v == true;
int _whole(Object? v) => v is num && v.isFinite ? v.toInt() : 0;

/// Adresse web affichable (jamais d'image ou de lien en clair).
Uri? _https(Object? v) {
  final uri = Uri.tryParse(_text(v));
  return uri != null && uri.isScheme('https') && uri.host.isNotEmpty ? uri : null;
}

enum RequestTone {
  neutral,
  info,
  success,
  warning,
  danger;

  static RequestTone of(Object? v) => values.asNameMap()[_text(v)] ?? neutral;
}

/// L'onglet lui-même (`GET AskFin/App`).
class RequestsTab {
  const RequestsTab({required this.name, required this.pages, this.search, this.newsSeconds = 30});

  /// Version du format que cette appli sait dessiner.
  static const schema = 1;

  final String name;
  final List<RequestsSection> pages;

  /// Page de recherche, avec `{q}` à remplacer.
  final String? search;
  final int newsSeconds;

  /// Null : l'onglet ne doit pas s'afficher.
  static RequestsTab? parse(Object? json) {
    final o = _map(json);
    if (o == null || !_yes(o['enabled']) || _whole(o['schema']) < 1 || _whole(o['schema']) > schema) return null;
    final pages = [
      for (final p in _maps(o['pages']))
        if (_text(p['page']).isNotEmpty) RequestsSection(_text(p['title']), _text(p['page']), news: _yes(p['news'])),
    ];
    if (pages.isEmpty) return null;
    final name = _text(o['name']).trim();
    final search = _text(o['search']);
    return RequestsTab(
      name: name.isEmpty ? 'Demande' : name,
      pages: pages,
      search: search.contains('{q}') ? search : null,
      newsSeconds: _whole(o['newsSeconds']).clamp(15, 3600),
    );
  }

  static String searchPage(String template, String query) => template.replaceAll('{q}', Uri.encodeQueryComponent(query));

  @override
  bool operator ==(Object other) =>
      other is RequestsTab &&
      other.name == name &&
      other.search == search &&
      other.newsSeconds == newsSeconds &&
      other.pages.length == pages.length &&
      [for (final (i, p) in pages.indexed) p == other.pages[i]].every((same) => same);

  @override
  int get hashCode => Object.hash(name, search, newsSeconds, Object.hashAll(pages));
}

class RequestsSection {
  const RequestsSection(this.title, this.page, {this.news = false});

  final String title;
  final String page;

  /// Porte le nombre de nouvelles.
  final bool news;

  @override
  bool operator ==(Object other) =>
      other is RequestsSection && other.title == title && other.page == page && other.news == news;

  @override
  int get hashCode => Object.hash(title, page, news);
}

/// Une page : ses blocs, et comment la tenir à jour.
class RequestsPageData {
  const RequestsPageData({required this.title, required this.blocks, this.refreshSeconds, this.onShow});

  final String title;
  final List<RequestBlock> blocks;
  final int? refreshSeconds;
  final RequestAction? onShow;

  static RequestsPageData parse(Object? json) {
    final o = _map(json) ?? const {};
    final refresh = _whole(o['refreshSeconds']);
    return RequestsPageData(
      title: _text(o['title']),
      blocks: RequestBlock.parseAll(o['blocks']),
      refreshSeconds: refresh > 0 ? refresh.clamp(3, 3600) : null,
      onShow: RequestAction.parse(o['onShow']),
    );
  }
}

sealed class RequestAction {
  const RequestAction();

  static RequestAction? parse(Object? json) {
    final o = _map(json);
    if (o == null) return null;
    String of(String key) => _text(o[key]);
    return switch (of('type')) {
      'open' when of('page').isNotEmpty => OpenPageAction(of('page')),
      'item' when of('id').isNotEmpty => OpenItemAction(of('id')),
      'do' when of('name').isNotEmpty => DoAction(of('name'), confirm: of('confirm').isEmpty ? null : of('confirm')),
      'web' when _https(o['url']) != null => OpenWebAction(_https(o['url'])!),
      _ => null,
    };
  }
}

class OpenPageAction extends RequestAction {
  const OpenPageAction(this.page);
  final String page;
}

class OpenItemAction extends RequestAction {
  const OpenItemAction(this.itemId);
  final String itemId;
}

class DoAction extends RequestAction {
  const DoAction(this.name, {this.confirm});
  final String name;
  final String? confirm;
}

class OpenWebAction extends RequestAction {
  const OpenWebAction(this.url);
  final Uri url;
}

class RequestButton {
  const RequestButton({
    required this.label,
    required this.action,
    this.icon,
    this.primary = false,
    this.disabled = false,
  });

  final String label;
  final String? icon;
  final bool primary;
  final bool disabled;
  final RequestAction action;

  static RequestButton? parse(Object? json) {
    final o = _map(json);
    final action = RequestAction.parse(o?['action']);
    if (o == null || action == null || _text(o['label']).isEmpty) return null;
    return RequestButton(
      label: _text(o['label']),
      action: action,
      icon: o['icon'] is String ? o['icon'] as String : null,
      primary: _yes(o['primary']),
      disabled: _yes(o['disabled']),
    );
  }

  static List<RequestButton> parseAll(Object? json) => [for (final b in _maps(json)) ?parse(b)];
}

class RequestBadge {
  const RequestBadge(this.text, this.tone);
  final String text;
  final RequestTone tone;

  static RequestBadge? parse(Object? json) {
    final o = _map(json);
    return o == null || _text(o['text']).isEmpty ? null : RequestBadge(_text(o['text']), RequestTone.of(o['tone']));
  }
}

/// Une affiche dans une rangée ou une grille.
class RequestCard {
  const RequestCard({required this.title, required this.subtitle, this.image, this.badge, this.action});

  final String title;
  final String subtitle;
  final Uri? image;
  final RequestBadge? badge;
  final RequestAction? action;

  static RequestCard parse(Json o) => RequestCard(
    title: _text(o['title']),
    subtitle: _text(o['subtitle']),
    image: _https(o['image']),
    badge: RequestBadge.parse(o['badge']),
    action: RequestAction.parse(o['action']),
  );

  /// Ce qui distingue une affiche d'une autre : la page qu'elle ouvre, sinon son titre.
  String get key => switch (action) {
    OpenPageAction(:final page) => page,
    OpenItemAction(:final itemId) => itemId,
    _ => '$title/$subtitle',
  };
}

sealed class RequestBlock {
  const RequestBlock();

  static List<RequestBlock> parseAll(Object? json) => [for (final o in _maps(json)) ..._parse(o)];

  static Iterable<RequestBlock> _parse(Json o) {
    String of(String key) => _text(o[key]);
    String? some(String key) => of(key).isEmpty ? null : of(key);
    final block = switch (o['type']) {
      'search' when of('page').contains('{q}') => SearchBlock(placeholder: of('placeholder'), page: of('page')),
      'hero' => HeroBlock(
        title: of('title'),
        subtitle: of('subtitle'),
        text: of('text'),
        image: _https(o['image']),
        buttons: RequestButton.parseAll(o['buttons']),
      ),
      'row' => CardsBlock(
        title: some('title'),
        cards: [for (final c in _maps(o['items'])) RequestCard.parse(c)],
        more: some('more'),
        grid: false,
      ),
      'grid' => CardsBlock(
        title: some('title'),
        cards: [for (final c in _maps(o['items'])) RequestCard.parse(c)],
        more: some('more'),
        grid: true,
      ),
      'header' => HeaderBlock(
        title: of('title'),
        subtitle: of('subtitle'),
        text: of('text'),
        image: _https(o['image']),
        backdrop: _https(o['backdrop']),
      ),
      'notice' => NoticeBlock(tone: RequestTone.of(o['tone']), icon: some('icon'), text: of('text')),
      'text' => TextBlock(title: some('title'), text: of('text')),
      'buttons' => ButtonsBlock(RequestButton.parseAll(o['buttons'])),
      'list' => ListBlock(title: some('title'), entries: [for (final e in _maps(o['items'])) RequestEntry.parse(e)]),
      'form' => FormBlock.parse(o),
      'empty' => MessageBlock(title: some('title'), text: of('text')),
      'error' => MessageBlock(title: some('title'), text: of('text'), error: true, retry: _yes(o['retry'])),
      _ => null,
    };
    return block != null ? [block] : parseAll(o['fallback']);
  }
}

class SearchBlock extends RequestBlock {
  const SearchBlock({required this.placeholder, required this.page});
  final String placeholder;
  final String page;
}

class HeroBlock extends RequestBlock {
  const HeroBlock({
    required this.title,
    required this.subtitle,
    required this.text,
    required this.image,
    required this.buttons,
  });
  final String title;
  final String subtitle;
  final String text;
  final Uri? image;
  final List<RequestButton> buttons;
}

/// Rangée ou grille d'affiches ; [more] : page où trouver la suite.
class CardsBlock extends RequestBlock {
  const CardsBlock({required this.title, required this.cards, required this.more, required this.grid});
  final String? title;
  final List<RequestCard> cards;
  final String? more;
  final bool grid;
}

class HeaderBlock extends RequestBlock {
  const HeaderBlock({
    required this.title,
    required this.subtitle,
    required this.text,
    required this.image,
    required this.backdrop,
  });
  final String title;
  final String subtitle;
  final String text;
  final Uri? image;
  final Uri? backdrop;
}

class NoticeBlock extends RequestBlock {
  const NoticeBlock({required this.tone, required this.icon, required this.text});
  final RequestTone tone;
  final String? icon;
  final String text;
}

class TextBlock extends RequestBlock {
  const TextBlock({required this.title, required this.text});
  final String? title;
  final String text;
}

class ButtonsBlock extends RequestBlock {
  const ButtonsBlock(this.buttons);
  final List<RequestButton> buttons;
}

class MessageBlock extends RequestBlock {
  const MessageBlock({required this.title, required this.text, this.error = false, this.retry = false});
  final String? title;
  final String text;
  final bool error;
  final bool retry;
}

class ListBlock extends RequestBlock {
  const ListBlock({required this.title, required this.entries});
  final String? title;
  final List<RequestEntry> entries;
}

/// Une demande, ou un suivi.
class RequestEntry {
  const RequestEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.text,
    this.image,
    this.badge,
    this.dimmed = false,
    this.steps = const [],
    this.currentStep = 0,
    this.percent,
    this.progressText = '',
    this.buttons = const [],
  });

  final String id;
  final String title;
  final String subtitle;
  final String text;
  final Uri? image;
  final RequestBadge? badge;
  final bool dimmed;
  final List<String> steps;
  final int currentStep;
  final int? percent;
  final String progressText;
  final List<RequestButton> buttons;

  static RequestEntry parse(Json o) {
    final steps = _map(o['steps']);
    final progress = _map(o['progress']);
    final labels = steps?['labels'];
    return RequestEntry(
      id: _text(o['id']),
      title: _text(o['title']),
      subtitle: _text(o['subtitle']),
      text: _text(o['text']),
      image: _https(o['image']),
      badge: RequestBadge.parse(o['badge']),
      dimmed: _yes(o['dimmed']),
      steps: labels is List ? [for (final l in labels) _text(l)] : const [],
      currentStep: _whole(steps?['current']),
      percent: progress == null ? null : _whole(progress['percent']).clamp(0, 100),
      progressText: _text(progress?['text']),
      buttons: RequestButton.parseAll(o['buttons']),
    );
  }
}

class FormBlock extends RequestBlock {
  const FormBlock({
    required this.title,
    required this.text,
    required this.help,
    required this.fields,
    required this.submit,
    required this.collapsed,
  });

  final String? title;
  final String? text;
  final String? help;
  final List<RequestField> fields;
  final RequestButton submit;

  /// Nom du bouton qui déplie le formulaire (null : déjà déplié).
  final String? collapsed;

  static FormBlock? parse(Json o) {
    final submit = RequestButton.parse(o['submit']);
    if (submit == null) return null;
    String? some(String key) => _text(o[key]).isEmpty ? null : _text(o[key]);
    return FormBlock(
      title: some('title'),
      text: some('text'),
      help: some('help'),
      fields: [for (final f in _maps(o['fields'])) ?RequestField.parse(f)],
      submit: submit,
      collapsed: some('collapsed'),
    );
  }
}

enum RequestFieldKind { choice, multi, text }

class RequestField {
  const RequestField({
    required this.kind,
    required this.id,
    required this.label,
    required this.initial,
    this.options = const [],
    this.menu = false,
    this.whenField,
    this.whenValue,
    this.source,
    this.dependsOn = const [],
    this.loading,
    this.max,
    this.lines = 1,
  });

  final RequestFieldKind kind;
  final String id;
  final String label;

  /// Texte, ou liste de textes pour [RequestFieldKind.multi].
  final Object initial;
  final List<RequestOption> options;
  final bool menu;

  /// Montré seulement si ce champ-là vaut [whenValue].
  final String? whenField;
  final String? whenValue;

  /// Où demander ses options, et les champs dont elles dépendent.
  final String? source;
  final List<String> dependsOn;
  final String? loading;
  final int? max;
  final int lines;

  bool visible(Map<String, Object> values) {
    if (whenField == null) return true;
    final value = values[whenField];
    return value is List ? value.contains(whenValue) : value == whenValue;
  }

  static RequestField? parse(Json o) {
    final kind = RequestFieldKind.values.asNameMap()[_text(o['type'])];
    final id = _text(o['id']);
    if (kind == null || id.isEmpty) return null;
    final when = _map(o['when']);
    final depends = o['dependsOn'];
    final value = o['value'];
    return RequestField(
      kind: kind,
      id: id,
      label: _text(o['label']),
      initial: kind == RequestFieldKind.multi ? [if (value is List) ...value.map(_text)] : _text(value),
      options: RequestOption.parseAll(o['options']),
      menu: _text(o['display']) == 'menu',
      whenField: when == null ? null : _text(when['field']),
      whenValue: when == null ? null : _text(when['is']),
      source: _text(o['source']).isEmpty ? null : _text(o['source']),
      dependsOn: depends is List ? [for (final d in depends) _text(d)] : const [],
      loading: _text(o['loading']).isEmpty ? null : _text(o['loading']),
      max: _whole(o['max']) > 0 ? _whole(o['max']) : null,
      lines: _whole(o['lines']).clamp(1, 8),
    );
  }
}

class RequestOption {
  const RequestOption({required this.value, required this.label, this.hint, this.help, this.disabled = false});

  final String value;
  final String label;
  final String? hint;
  final String? help;
  final bool disabled;

  static List<RequestOption> parseAll(Object? json) => [
    for (final o in _maps(json))
      RequestOption(
        value: _text(o['value']),
        label: _text(o['label']),
        hint: _text(o['hint']).isEmpty ? null : _text(o['hint']),
        help: _text(o['help']).isEmpty ? null : _text(o['help']),
        disabled: _yes(o['disabled']),
      ),
  ];
}

/// Réponse à une action (`POST AskFin/App/Do/…`).
class RequestOutcome {
  const RequestOutcome({required this.ok, required this.message, required this.close});

  final bool ok;
  final String message;

  /// La page a fini son travail : on revient à la précédente.
  final bool close;

  static RequestOutcome parse(Object? json) {
    final o = _map(json) ?? const {};
    return RequestOutcome(ok: _yes(o['ok']), message: _text(o['message']), close: _text(o['then']) == 'close');
  }
}

class RequestNews {
  const RequestNews({required this.count, required this.items});

  final int count;
  final List<RequestNewsItem> items;

  static RequestNews parse(Object? json) {
    final o = _map(json) ?? const {};
    return RequestNews(
      count: _whole(o['count']).clamp(0, 999),
      items: [
        for (final n in _maps(o['items']))
          RequestNewsItem(
            when: _text(n['when']),
            title: _text(n['title']),
            subtitle: _text(n['subtitle']),
            icon: _text(n['icon']),
            action: RequestAction.parse(n['action']),
          ),
      ],
    );
  }
}

class RequestNewsItem {
  const RequestNewsItem({
    required this.when,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.action,
  });

  final String when;
  final String title;
  final String subtitle;
  final String icon;
  final RequestAction? action;
}
