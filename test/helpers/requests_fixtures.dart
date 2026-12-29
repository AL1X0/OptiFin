/// Réponses du greffon AskFin (docs/APPS.md du greffon), telles que l'appli les reçoit.
Map<String, dynamic> _open(String page) => {'type': 'open', 'page': page};

Map<String, dynamic> _card(String title, String page, {Map<String, dynamic>? badge}) => {
  'title': title,
  'subtitle': '2024 · Film',
  'image': 'https://images.test/$page.jpg',
  'badge': ?badge,
  'action': _open(page),
};

const requestsDescription = {
  'schema': 1,
  'enabled': true,
  'name': 'Demande',
  'icon': 'playlist_add',
  'pages': [
    {'title': 'Découvrir', 'page': 'discover'},
    {'title': 'Mes demandes', 'page': 'requests', 'news': true},
  ],
  'search': 'search?q={q}',
  'newsSeconds': 30,
};

final requestsDiscover = {
  'title': '',
  'blocks': [
    {'type': 'search', 'placeholder': 'Un film, une série, un anime…', 'page': 'search?q={q}'},
    {
      'type': 'hero',
      'title': 'Horizon perdu',
      'subtitle': 'Film du moment · 2025 · ★ 7,9',
      'text': 'Échouée sur une planète désertique après un saut raté, une pilote cartographe cherche son vaisseau.',
      'image': 'https://images.test/hero.jpg',
      'buttons': [
        {'label': 'Demander', 'icon': 'add', 'primary': true, 'action': _open('title/movie/1')},
      ],
    },
    {
      'type': 'bloc-du-futur',
      'fallback': [
        {'type': 'notice', 'tone': 'info', 'icon': 'schedule', 'text': 'Bloc de remplacement'},
      ],
    },
    {'type': 'bloc-inconnu'},
    {
      'type': 'row',
      'title': 'Films du moment',
      'more': 'trending/movies?page=2',
      'items': [
        _card('Avis de tempête', 'title/movie/2', badge: {'text': 'Disponible', 'tone': 'success'}),
        for (var i = 3; i < 12; i++) _card('Film $i', 'title/movie/$i'),
      ],
    },
  ],
};

final requestsSearch = {
  'title': 'brume',
  'blocks': [
    {
      'type': 'grid',
      'items': [_card('Brume', 'title/tv/9')],
    },
  ],
};

const requestsTitle = {
  'title': 'Les Veilleurs',
  'blocks': [
    {
      'type': 'header',
      'title': 'Les Veilleurs',
      'subtitle': '2023 · Série · ★ 8,2 · Drame',
      'text': 'Dans une base polaire, une équipe surveille un signal venu des étoiles. Chaque nuit, il change.',
      'image': 'https://images.test/poster.jpg',
      'backdrop': 'https://images.test/backdrop.jpg',
    },
    {'type': 'notice', 'tone': 'success', 'icon': 'check_circle', 'text': 'Dans Jellyfin.'},
    {
      'type': 'buttons',
      'buttons': [
        {'label': 'Regarder', 'icon': 'play_arrow', 'action': {'type': 'item', 'id': 'm1'}},
        {'label': 'Suivre la série', 'icon': 'notifications', 'action': {'type': 'do', 'name': 'follow/tv/9'}},
      ],
    },
    {
      'type': 'form',
      'title': 'Demander',
      'text': 'Prochain épisode : S2E5 le 4 janvier',
      'help': 'Il te reste 40 Go sur 100 ce mois-ci.',
      'fields': [
        {
          'type': 'choice',
          'id': 'scope',
          'label': 'Que demander ?',
          'value': 'all',
          'options': [
            {'value': 'all', 'label': 'Tout ce qui manque', 'hint': '6 épisodes'},
            {'value': 'pick', 'label': 'Choisir les saisons'},
          ],
        },
        {
          'type': 'multi',
          'id': 'seasons',
          'label': 'Saisons',
          'value': <String>[],
          'when': {'field': 'scope', 'is': 'pick'},
          'options': [
            {'value': '1', 'label': 'Saison 1', 'hint': 'déjà là', 'disabled': true},
            {'value': '2', 'label': 'Saison 2', 'hint': '6 épisodes'},
          ],
        },
        {
          'type': 'choice',
          'id': 'quality',
          'label': 'Qualité',
          'value': '',
          'display': 'menu',
          'options': [
            {'value': '', 'label': 'Automatique'},
          ],
          'source': 'quality/tv/9',
          'loading': 'Recherche des sources…',
          'dependsOn': ['scope', 'seasons'],
        },
        {'type': 'text', 'id': 'note', 'label': 'Un mot pour l’administrateur (facultatif)', 'value': '', 'max': 500, 'lines': 2},
      ],
      'submit': {
        'label': 'Envoyer la demande',
        'icon': 'check',
        'primary': true,
        'action': {'type': 'do', 'name': 'request/tv/9'},
      },
    },
  ],
};

const requestsQualities = {
  'value': '',
  'options': [
    {'value': '', 'label': 'Automatique (conseillé)', 'hint': 'environ 12 Go', 'help': 'Taille totale : environ 12 Go.'},
    {'value': '1080p', 'label': '1080p', 'hint': '12 Go'},
    {'value': '2160p', 'label': '2160p', 'hint': '45 Go'},
  ],
};

const requestsMine = {
  'title': 'Mes demandes',
  'onShow': {'type': 'do', 'name': 'seen'},
  'blocks': [
    {
      'type': 'list',
      'items': [
        {
          'id': 'r1',
          'title': 'Station Kepler',
          'subtitle': '2023 · Saisons 1, 2 · 1080p · 24 Go',
          'text': 'Copie vers le serveur',
          'badge': {'text': 'En cours', 'tone': 'info'},
          'steps': {'labels': ['Demandée', 'Recherche', 'Téléchargement', 'Disponible'], 'current': 2},
          'progress': {'percent': 42, 'text': '10 Go sur 24 Go · 80 Mb/s · 12 min'},
          'buttons': [
            {'label': 'Relancer', 'icon': 'refresh', 'action': {'type': 'do', 'name': 'requests/1/retry'}},
          ],
        },
        {
          'id': 'r2',
          'title': 'Nébuleuse',
          'subtitle': '2025 · Film',
          'text': 'En attente : un administrateur doit l’accepter.',
          'badge': {'text': 'En attente', 'tone': 'warning'},
          'buttons': [
            {'label': 'Annuler', 'action': {'type': 'do', 'name': 'requests/2/cancel', 'confirm': 'Annuler la demande de « Nébuleuse » ?'}},
          ],
        },
        {'id': 'r3', 'title': 'Brume', 'subtitle': '2024 · Film', 'dimmed': true, 'badge': {'text': 'Annulée', 'tone': 'neutral'}},
      ],
    },
  ],
};
