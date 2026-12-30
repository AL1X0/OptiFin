using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using OptiFin.Core.Api;
using OptiFin.Core.Logging;
using OptiFin.Core.Media;

namespace OptiFin.App.Services;

/// <summary>Images du serveur affichées par l'appli : cache sur le disque d'abord, réseau ensuite (<see cref="ImageStore"/>).</summary>
public static class Pictures
{
    public static readonly ImageStore Store = new(Path.Combine(AppLog.Directory, "images"), JellyfinClient.SharedHttp);

    private sealed class Ticket(Uri url)
    {
        public Uri Url { get; } = url;
    }

    /// <summary>Dernière image demandée pour chaque contrôle : une réponse tardive ne remplace pas la suivante.</summary>
    private static readonly ConditionalWeakTable<Image, Ticket> Current = [];

    /// <summary>
    /// Affiche <paramref name="url"/>, décodée à <paramref name="width"/> pixels réels. Depuis le fil
    /// d'interface ; l'image déjà sur le disque est posée tout de suite.
    /// </summary>
    public static void Show(Image image, Uri url, int width)
    {
        var ticket = new Ticket(url);
        Current.AddOrUpdate(image, ticket);
        if (Store.Cached(url) is { } path) Display(image, ticket, path, width);
        else _ = LoadAsync(image, ticket, width);
    }

    /// <summary>Contrôle prêt à être posé dans la page, son image déjà demandée.</summary>
    public static Image Shown(this Image image, Uri url, int width)
    {
        Show(image, url, width);
        return image;
    }

    /// <summary>Vide le contrôle : l'image encore attendue passe après celles qui sont à l'écran.</summary>
    public static void Clear(Image image)
    {
        if (Current.TryGetValue(image, out var ticket))
        {
            Current.Remove(image);
            if (image.Source is null) Store.Postpone(ticket.Url);
        }
        image.Source = null;
    }

    /// <summary>Télécharge une image bientôt affichée, sans gêner celles qui sont à l'écran.</summary>
    public static void Prepare(Uri url) => _ = Store.GetAsync(url, ahead: true);

    private static bool IsCurrent(Image image, Ticket ticket) => Current.TryGetValue(image, out var last) && ReferenceEquals(last, ticket);

    private static async Task LoadAsync(Image image, Ticket ticket, int width)
    {
        string? path = null;
        try
        {
            path = await Store.GetAsync(ticket.Url);
        }
        catch (Exception)
        {
            // Déjà noté par ImageStore : dernier essai par Windows (disque plein, dossier interdit).
        }
        if (!IsCurrent(image, ticket)) return;
        if (path != null) Display(image, ticket, path, width);
        else image.Source = Bitmap(ticket.Url, width);
    }

    private static void Display(Image image, Ticket ticket, string path, int width)
    {
        var bitmap = Bitmap(new Uri(path), width);
        bitmap.ImageFailed += (_, _) =>
        {
            // Fichier abîmé : oublié, et l'image est redemandée directement au serveur.
            Store.Forget(ticket.Url);
            if (IsCurrent(image, ticket)) image.Source = Bitmap(ticket.Url, width);
        };
        image.Source = bitmap;
    }

    private static BitmapImage Bitmap(Uri source, int width) =>
        new(source) { DecodePixelWidth = width, DecodePixelType = DecodePixelType.Physical };
}
