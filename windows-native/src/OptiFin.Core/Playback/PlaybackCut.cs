namespace OptiFin.Core.Playback;

/// <summary>Lecture coupée en cours de route : flux terminé trop tôt (réseau, serveur) ou vraie fin ?</summary>
public static class PlaybackCut
{
    private static readonly TimeSpan Progress = TimeSpan.FromSeconds(5);

    /// <summary>Faux si la reprise précédente n'a pas avancé : fichier tronqué ou panne, inutile de recommencer.</summary>
    public static bool CanRecover(TimeSpan position, TimeSpan? recoveredAt) =>
        recoveredAt is not { } at || (position - at).Duration() > Progress;

    /// <summary>Fin loin de la durée annoncée ; marge de 2 % (10 s à 1 min) pour les durées approximatives.</summary>
    public static bool IsCut(TimeSpan position, TimeSpan duration)
    {
        if (duration <= TimeSpan.Zero) return false;
        var margin = TimeSpan.FromSeconds(Math.Clamp(duration.TotalSeconds * 0.02, 10, 60));
        return position < duration - margin;
    }
}
