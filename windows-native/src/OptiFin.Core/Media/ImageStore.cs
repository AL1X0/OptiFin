using System.Net;
using System.Security.Cryptography;
using System.Text;
using OptiFin.Core.Logging;

namespace OptiFin.Core.Media;

/// <summary>
/// Images gardées sur le disque. Le chargeur de Windows n'ouvre que quelques connexions à la fois et
/// n'essaie qu'une fois : ici, les images passent par les connexions de l'appli (HTTP/2, déjà
/// ouvertes), plusieurs en parallèle, avec de nouvelles tentatives. La dernière demandée passe
/// devant : c'est celle qui est à l'écran. Les images sont publiques, aucun jeton n'est envoyé.
/// </summary>
public sealed class ImageStore(string folder, HttpClient http, int parallel = 10, long maxBytes = 400L * 1024 * 1024)
{
    private static readonly TimeSpan AttemptTimeout = TimeSpan.FromSeconds(30);

    private sealed class Job(Uri url, string path)
    {
        public Uri Url { get; } = url;
        public string Path { get; } = path;
        public TaskCompletionSource<string> Done { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public LinkedListNode<Job>? Node { get; set; }
    }

    private readonly Lock _lock = new();
    private readonly Dictionary<string, Job> _jobs = [];
    private readonly LinkedList<Job> _queue = [];
    private int _running;

    /// <summary>Attente avant chaque nouvelle tentative.</summary>
    public TimeSpan[] RetryDelays { get; init; } = [TimeSpan.FromMilliseconds(400), TimeSpan.FromMilliseconds(1500)];

    /// <summary>
    /// Fichier d'une image. Avec « tag », l'adresse change avec l'image : gardée sans limite de durée.
    /// Sans « tag », l'image peut changer derrière la même adresse : gardée la journée.
    /// </summary>
    private string PathOf(Uri url)
    {
        var key = url.AbsoluteUri;
        if (!url.Query.Contains("tag=", StringComparison.OrdinalIgnoreCase)) key += "|" + DateTime.UtcNow.ToString("yyyyMMdd");
        return Path.Combine(folder, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key)), 0, 16) + ".img");
    }

    /// <summary>Image déjà sur le disque, sinon null.</summary>
    public string? Cached(Uri url)
    {
        var file = new FileInfo(PathOf(url));
        if (!file.Exists) return null;
        try
        {
            // Date d'usage, pour ne supprimer que les images oubliées (une écriture par jour au plus).
            if (file.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-1)) file.LastWriteTimeUtc = DateTime.UtcNow;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
        return file.FullName;
    }

    /// <summary>
    /// Fichier de l'image, téléchargée si besoin (une seule fois, même demandée à plusieurs endroits).
    /// <paramref name="ahead"/> : préparée d'avance, elle passe après celles qui sont à l'écran.
    /// </summary>
    public Task<string> GetAsync(Uri url, bool ahead = false)
    {
        if (Cached(url) is { } cached) return Task.FromResult(cached);
        var path = PathOf(url);
        lock (_lock)
        {
            if (_jobs.TryGetValue(path, out var known))
            {
                if (!ahead && known.Node is { } waiting)
                {
                    _queue.Remove(waiting);
                    _queue.AddFirst(waiting);
                }
                return known.Done.Task;
            }
            var job = new Job(url, path);
            _jobs[path] = job;
            job.Node = ahead ? _queue.AddLast(job) : _queue.AddFirst(job);
            if (_running < parallel)
            {
                _running++;
                _ = Task.Run(WorkAsync);
            }
            return job.Done.Task;
        }
    }

    /// <summary>Image plus demandée (carte sortie de l'écran) : elle passe après les autres.</summary>
    public void Postpone(Uri url)
    {
        lock (_lock)
        {
            if (!_jobs.TryGetValue(PathOf(url), out var job) || job.Node is not { } node) return;
            _queue.Remove(node);
            _queue.AddLast(node);
        }
    }

    /// <summary>Fichier illisible : oublié, pour être téléchargé à nouveau.</summary>
    public void Forget(Uri url) => TryDelete(PathOf(url));

    private async Task WorkAsync()
    {
        while (true)
        {
            Job job;
            lock (_lock)
            {
                if (_queue.First is not { } first)
                {
                    _running--;
                    return;
                }
                _queue.RemoveFirst();
                job = first.Value;
                job.Node = null;
            }
            try
            {
                await DownloadAsync(job).ConfigureAwait(false);
                Finish(job);
                job.Done.SetResult(job.Path);
            }
            catch (Exception e)
            {
                AppLog.Debug("image", $"Image non téléchargée ({job.Url.GetLeftPart(UriPartial.Path)}) : {e.Message}");
                Finish(job);
                job.Done.SetException(e);
                // Demande d'avance que personne n'attend : pas d'erreur « non observée ».
                _ = job.Done.Task.Exception;
            }
        }
    }

    private void Finish(Job job)
    {
        lock (_lock) _jobs.Remove(job.Path);
    }

    private async Task DownloadAsync(Job job)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                await FetchAsync(job).ConfigureAwait(false);
                return;
            }
            catch (Exception e) when (attempt < RetryDelays.Length && MayPass(e))
            {
                await Task.Delay(RetryDelays[attempt]).ConfigureAwait(false);
            }
        }
    }

    /// <summary>Coupure, attente trop longue ou serveur débordé : un nouvel essai peut réussir. Image absente (404) : non.</summary>
    private static bool MayPass(Exception e) => e switch
    {
        HttpRequestException { StatusCode: { } code } => (int)code >= 500 || code is HttpStatusCode.RequestTimeout or HttpStatusCode.TooManyRequests,
        HttpRequestException or HttpIOException or OperationCanceledException => true,
        _ => false,
    };

    private async Task FetchAsync(Job job)
    {
        using var timeout = new CancellationTokenSource(AttemptTimeout);
        using var response = await http.GetAsync(job.Url, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        // Page d'un portail ou d'un proxy à la place de l'image : surtout ne pas la garder.
        if (response.Content.Headers.ContentType?.MediaType is { } type && type.StartsWith("text/", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"réponse de type {type}");
        Directory.CreateDirectory(folder);
        // Écrite à côté puis renommée : une image à moitié reçue n'est jamais affichée.
        var part = job.Path + ".part";
        try
        {
            long length;
            await using (var file = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                await response.Content.CopyToAsync(file, timeout.Token).ConfigureAwait(false);
                length = file.Length;
            }
            if (length == 0) throw new InvalidDataException("image vide");
            File.Move(part, job.Path, overwrite: true);
        }
        catch
        {
            TryDelete(part);
            throw;
        }
    }

    /// <summary>Au-delà de la taille prévue, supprime les images les moins récemment affichées.</summary>
    public void Trim()
    {
        try
        {
            var root = new DirectoryInfo(folder);
            if (!root.Exists) return;
            // Restes d'une fermeture en plein téléchargement.
            foreach (var part in root.EnumerateFiles("*.part"))
                if (part.LastWriteTimeUtc < DateTime.UtcNow.AddHours(-1)) TryDelete(part.FullName);
            var files = root.GetFiles("*.img");
            var total = files.Sum(f => f.Length);
            if (total <= maxBytes) return;
            foreach (var file in files.OrderBy(f => f.LastWriteTimeUtc))
            {
                if (total <= maxBytes * 8 / 10) break;
                TryDelete(file.FullName);
                total -= file.Length;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            AppLog.Debug("image", $"Nettoyage des images impossible : {e.Message}");
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }
}
