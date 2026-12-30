# Nouveautés d'OptiFin pour Windows

Texte montré aux utilisateurs : fenêtre de mise à jour, release GitHub et Microsoft Store (1 500 caractères au
plus). Écrire la section de la version à venir avant de publier : `publish.sh` refuse de publier sans elle.

## 1.1.30

- Images bien plus rapides : elles se chargent à plusieurs en même temps, en commençant par celles à l'écran, et restent gardées sur le PC pour s'afficher tout de suite la fois suivante
- Une image qui échoue (réseau coupé, serveur occupé) est redemandée au lieu de laisser une case vide
- L'onglet « Demande » apparaît tout seul en une minute environ quand le greffon AskFin est installé ou mis à jour, sans relancer l'appli

## 1.1.29

- Nouvel onglet « Demande », affiché quand votre serveur Jellyfin a le greffon AskFin : cherchez un film ou une série, demandez-le, suivez vos demandes et leur avancement, avec une annonce quand un titre devient disponible
- Mise à jour : un bouton bleu reste visible en haut tant qu'elle n'est pas installée, la fenêtre montre les nouveautés, et le téléchargement peut être annulé ou relancé. Elle ne s'ouvre plus pendant un film
- Barre du haut : les noms des rubriques restent affichés dès qu'il y a la place, et la recherche n'est plus coupée dans une petite fenêtre
- Bibliothèques : les filtres passent à la ligne au lieu d'être coupés
- Téléchargements : la page vide explique quoi faire, au lieu de rester noire
- Réglages : « Bibliothèques » n'est plus surlignée à tort

## 1.1.28

- Une coupure du réseau pendant un film n'est plus prise pour la fin : la lecture reprend toute seule au même endroit, et l'écran d'erreur propose « Réessayer »
- Téléchargements : un fichier complet mais interrompu au dernier moment se termine correctement, et la position lue hors connexion n'est plus perdue
- Accueil, recherche et filtres : une partie indisponible n'empêche plus d'afficher le reste
- Fiches de séries : plus d'épisodes d'une autre saison quand le chargement échoue
- Soirées : le rôle d'hôte est toujours juste, et changer de titre ferme proprement le précédent
- Rechercher une mise à jour dit clairement quand la vérification est impossible (sans connexion)
- Vos comptes sont protégés si leur fichier est endommagé

## 1.1.27

- Lecteur : nouveaux boutons « Épisode précédent » (Maj+P) et « Épisode suivant » (N) autour de Lecture/Pause pour passer d'un épisode à l'autre directement pendant la lecture, en ligne comme hors ligne (téléchargements)

## 1.1.26

- Démarrage et navigation plus rapides : chargement parallèle de l'accueil, mise à jour incrémentale des rangées sans redessiner toute la page, bascule grille/liste instantanée et cache des filtres par bibliothèque
- Lecteur plus fluide et moins gourmand en ressources : suivi allégé des propriétés mpv, réduction des rafraîchissements en arrière-plan, fermeture plus rapide et superposition fiable des boutons Passer l'intro / Épisode suivant
- Versions multiples plus cohérentes : les pistes locales, vignettes d'aperçu et téléchargements suivent toujours la version choisie
- Fiabilité renforcée : téléchargements hors ligne mieux synchronisés (pause, reprise, suppressions et ajouts rapides), soirées SyncPlay nettoyées au changement de titre, fin des boucles sur session expirée
- Interface et traductions anglaises complétées (connexion, fiches, réglages, soirées et statistiques de lecture)

## 1.1.25

- Films en plusieurs versions (4K, 1080p, version longue…) : choisissez la version sur la fiche ; la lecture, les badges, les pistes et le téléchargement suivent votre choix

## 1.1.24

- Correctif : OptiFin s'ouvre de nouveau (la version 1.1.23 se fermait aussitôt au lancement)

## 1.1.23

- Avancer ou reculer dans une vidéo convertie par le serveur fonctionne enfin : la lecture repart à l'endroit choisi
- Démarrage plus rapide : l'accueil apparaît dès qu'il est prêt
- Supprimer un téléchargement peut être annulé pendant quelques secondes
- Lecteurs d'écran (Narrateur, NVDA) : les boutons sont annoncés par leur nom
- La barre d'espace active le bouton sélectionné au lieu de mettre en pause
- Textes secondaires plus lisibles, et prise en compte du mode Contraste élevé de Windows
- Avertissement à la connexion quand le serveur n'est pas en HTTPS
- Sécurité : seules les bandes-annonces web s'ouvrent, et la mise à jour automatique est mieux protégée

## 1.1.22

- Correctif de sécurité : mise à jour de .NET (faille du décodage Brotli, CVE-2026-111497)

## 1.1.21

- Lire sur… : lancez un titre sur un autre appareil et pilotez-le depuis le PC, ou pilotez le PC depuis un autre appareil
- Surprends-moi : un film ou une série au hasard, avec un filtre par genre et par durée
- Fenêtre flottante : le film reste visible par-dessus vos autres applis (touche P)
- Passthrough audio : le son Dolby et DTS part tel quel vers l'ampli ou la barre de son (réglage à activer)
- Téléchargez une saison ou une série entière d'un coup
- Les logos des films retrouvent leur fond transparent au lieu d'un rectangle noir
- Sans connexion, votre position est gardée puis envoyée au serveur au retour du réseau, et l'épisode suivant téléchargé s'enchaîne

## 1.1.20

- Téléchargements : gardez un film ou un épisode sur le PC et regardez-le sans connexion
- OptiFin parle anglais si Windows n'est pas en français
- Aperçu de l'image en survolant la barre de lecture
- Nouveau bouton pour essayer OptiFin avec le serveur de démonstration, sans avoir son propre serveur
- Démarrage plus rapide sur les PC où Windows met du temps à vérifier le format d'image WebP
- La fenêtre de mise à jour affiche maintenant les nouveautés de la version
- Mise à jour automatique plus sûre : un installateur impossible à vérifier n'est plus lancé
- Lecteur moins gourmand en mémoire sur les PC modestes

## 1.1.19

- Première installation réparée : l'écran de démarrage pouvait rester bloqué sur certains PC
- Le lecteur fonctionne aussi sur les PC sans composant Vulkan
- Affiches et images de nouveau affichées sur les PC où le format WebP ne s'affiche pas
- Lecteur en fenêtre de nouveau déplaçable et redimensionnable, sans bande blanche
- Lecture plus fiable : épisode suivant, changement de piste, reprise après coupure réseau
