Copie de `media_kit_video` 2.0.1 (licence MIT, voir `LICENSE`), sans `example`, `windows` ni `linux`.

Seul changement, dans `macos/Classes/plugin` : `VideoOutputManager.Dispose` ne répond qu'une fois le rendu de mpv
libéré (`mpv_render_context_free`). La version d'origine laisse Flutter le libérer « plus tard » ; media_kit détruit mpv
5 s après la fermeture et, si le rendu existe encore (Mac chargé, passage en plein écran), mpv ferme l'appli
(`abort` dans `mp_clients_destroy`).

À retirer quand une version officielle corrige ce point.
