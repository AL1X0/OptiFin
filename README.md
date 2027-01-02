<div align="center">

<img src="assets/branding/icon_1024.png" width="104" alt="Logo OptiFin" />

# OptiFin

**Votre Jellyfin, en version cinéma.**

Client [Jellyfin](https://jellyfin.org) pour iPhone, iPad, Android, Android TV, Mac et Windows.

[![CI](https://github.com/AL1X0/OptiFin/actions/workflows/ci.yml/badge.svg)](https://github.com/AL1X0/OptiFin/actions/workflows/ci.yml)
[![Dernière build](https://img.shields.io/github/v/release/AL1X0/OptiFin?label=build&color=4DA3FF)](https://github.com/AL1X0/OptiFin/releases/latest)
![Plateformes](https://img.shields.io/badge/iOS%2015%2B%20·%20Android%207%2B%20·%20Windows%2010%2B-111)

<a href="https://github.com/AL1X0/OptiFin/blob/main/docs/media/optifin-demo.mp4">
  <img src="docs/media/optifin-demo.jpg" width="820" alt="Vidéo de présentation d'OptiFin" />
</a>

▶ [**Regarder la vidéo**](https://github.com/AL1X0/OptiFin/blob/main/docs/media/optifin-demo.mp4) · 30 s, avec le son

<img src="docs/media/appstore.jpg" width="900" alt="Accueil, fiche, séries, lecteur et téléchargements" />

<img src="docs/media/windows.jpg" width="900" alt="OptiFin sur Windows : accueil, fiche, série et bibliothèque" />

</div>

## En bref

- **Une interface immersive** : carrousel à la une, fiches avec logos et badges 4K · Dolby Vision · Atmos, verre « Liquid Glass ».
- **Un lecteur hybride** : AVPlayer, Media3 ou mpv choisi automatiquement pour chaque fichier, sans transcodage inutile.
- **Pensé pour les séries** : reprise synchronisée, « Passer l'intro », épisode suivant préparé pendant le générique.
- **Hors connexion** : films et saisons téléchargés en arrière-plan, lus sans réseau.
- **iPhone, iPad et Android**, mode sombre soigné, Picture-in-Picture, AirPlay.
- **Android TV** : appli native dédiée (Kotlin, Compose for TV), pensée pour la télécommande, lecteurs Media3 + FFmpeg et mpv.
- **Windows** : appli native (C# / WinUI 3, compilée en NativeAOT), lecteur mpv avec HDR, souris et clavier, mises à jour automatiques.
- **Mac** : appli native Swift, verre Liquid Glass du système, lecteur de base AVPlayer, mpv seulement si le fichier ne passe pas, mises à jour depuis la release.

## Installer

**iPhone / iPad (SideStore)** : ajoutez cette source dans SideStore (Sources › +) ; chaque nouvelle version y est proposée.

```
https://raw.githubusercontent.com/AL1X0/OptiFin/sidestore/source.json
```

**Android (téléphones et tablettes)** : `OptiFin-android-arm64-v8a.apk` (ou `armeabi-v7a` pour les appareils plus anciens) dans la [dernière Release](https://github.com/AL1X0/OptiFin/releases/latest).

**Android TV / Google TV** : `OptiFin-androidtv.apk` dans la [dernière Release](https://github.com/AL1X0/OptiFin/releases/latest) — appli native dédiée à la télécommande (Kotlin, Compose for TV, lecteurs Media3 et mpv), qui se met ensuite à jour toute seule. Si l'ancienne appli OptiFin (version Flutter) est installée sur la TV, désinstallez-la une fois avant : la signature a changé.

**Mac (macOS 12 ou plus récent, Apple Silicon et Intel)** : ouvrez `OptiFin-macos.dmg` de la [dernière Release](https://github.com/AL1X0/OptiFin/releases/latest) et glissez OptiFin dans Applications. L'appli n'est pas signée par un compte développeur Apple : au premier lancement, macOS la bloque ; allez dans Réglages Système › Confidentialité et sécurité, puis « Ouvrir quand même ». Ensuite, Paramètres › Rechercher une mise à jour installe les nouvelles versions.

**Windows 10 / 11** : `OptiFin-windows-setup.exe` dans la [dernière Release](https://github.com/AL1X0/OptiFin/releases/latest) (installation sans droits administrateur) ; l'appli se met ensuite à jour toute seule.

Serveur Jellyfin 10.9 ou plus récent.

## Développement

```bash
flutter pub get && flutter analyze && flutter test
```

Mac (dossier [`macos-native`](macos-native), Swift) :

```bash
macos-native/scripts/build-app.sh
swift test --package-path macos-native
```

Windows (dossier [`windows-native`](windows-native), .NET 10) :

```bash
cd windows-native && dotnet test --project tests/OptiFin.Core.Tests
dotnet publish src/OptiFin.App/OptiFin.App.csproj -c Release -r win-x64 -p:Platform=x64 -o out/x64
```

Vidéo et captures App Store (`docs/appstore/`, 1320 × 2868) : `bash demo/make_demo.sh`.
Documentation : [architecture](docs/ARCHITECTURE.md) · [décisions](docs/DECISIONS.md) · [matrice des moteurs](docs/TEST_MATRIX.md).
