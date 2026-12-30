using System.Collections.Concurrent;
using System.Net;
using OptiFin.Core.Media;

namespace OptiFin.Core.Tests;

public sealed class ImageStoreTests : IDisposable
{
    private readonly string _folder = Path.Combine(Path.GetTempPath(), "optifin-images-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(_folder)) Directory.Delete(_folder, true);
    }

    private sealed class Fake(Func<string, int, Task<HttpResponseMessage>> answer) : HttpMessageHandler
    {
        public readonly ConcurrentQueue<string> Seen = new();
        private int _now;
        public int Peak;

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Assert.Null(request.Headers.Authorization);
            var path = request.RequestUri!.AbsolutePath;
            Seen.Enqueue(path);
            var now = Interlocked.Increment(ref _now);
            lock (Seen) Peak = Math.Max(Peak, now);
            try
            {
                return await answer(path, Seen.Count(p => p == path));
            }
            finally
            {
                Interlocked.Decrement(ref _now);
            }
        }
    }

    private static HttpResponseMessage Ok(string type = "image/webp", int size = 100)
    {
        var content = new ByteArrayContent(new byte[size]);
        content.Headers.ContentType = new(type);
        return new HttpResponseMessage(HttpStatusCode.OK) { Content = content };
    }

    private static Uri Url(string name) => new($"https://h.fr/{name}?tag=t");

    private ImageStore Store(Fake fake, int parallel = 10, long max = 1 << 20) =>
        new(_folder, new HttpClient(fake), parallel, max) { RetryDelays = [TimeSpan.Zero, TimeSpan.Zero] };

    [Fact]
    public async Task UneSeuleRequete_puisLeDisque()
    {
        var fake = new Fake(async (_, _) => { await Task.Delay(30); return Ok(); });
        var store = Store(fake);
        Assert.Null(store.Cached(Url("a")));
        await Task.WhenAll(store.GetAsync(Url("a")), store.GetAsync(Url("a")), store.GetAsync(Url("a"), ahead: true));
        Assert.Single(fake.Seen);
        Assert.Equal(100, new FileInfo(store.Cached(Url("a"))!).Length);
        // Autre lancement de l'appli : toujours là, sans réseau.
        Assert.NotNull(Store(fake).Cached(Url("a")));
        store.Forget(Url("a"));
        Assert.Null(store.Cached(Url("a")));
    }

    [Fact]
    public async Task CoupureOuServeurDeborde_nouvelEssai()
    {
        var fake = new Fake((_, n) => n switch
        {
            1 => throw new HttpRequestException("coupure"),
            2 => Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable)),
            _ => Task.FromResult(Ok()),
        });
        await Store(fake).GetAsync(Url("a"));
        Assert.Equal(3, fake.Seen.Count);
    }

    [Fact]
    public async Task ImageAbsente_unSeulEssai_etRedemandable()
    {
        var fake = new Fake((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound)));
        var store = Store(fake);
        await Assert.ThrowsAsync<HttpRequestException>(() => store.GetAsync(Url("a")));
        Assert.Single(fake.Seen);
        await Assert.ThrowsAsync<HttpRequestException>(() => store.GetAsync(Url("a")));
        Assert.Equal(2, fake.Seen.Count);
    }

    [Fact]
    public async Task PageWebOuImageVide_jamaisGardee()
    {
        var store = Store(new Fake((path, _) => Task.FromResult(path == "/vide" ? Ok(size: 0) : Ok("text/html"))));
        await Assert.ThrowsAsync<InvalidDataException>(() => store.GetAsync(Url("page")));
        await Assert.ThrowsAsync<InvalidDataException>(() => store.GetAsync(Url("vide")));
        Assert.Empty(Directory.Exists(_folder) ? Directory.GetFiles(_folder) : []);
    }

    [Fact]
    public async Task PlusieursALaFois_sansDepasserLaLimite()
    {
        var fake = new Fake(async (_, _) => { await Task.Delay(20); return Ok(); });
        var store = Store(fake, parallel: 4);
        await Task.WhenAll(Enumerable.Range(0, 24).Select(i => store.GetAsync(Url($"i{i}"))));
        Assert.Equal(24, fake.Seen.Count);
        Assert.Equal(4, fake.Peak);
    }

    [Fact]
    public async Task CelleQuiEstALEcranPasseDevant()
    {
        var gate = new TaskCompletionSource();
        var fake = new Fake(async (path, _) => { if (path == "/bloque") await gate.Task; return Ok(); });
        var store = Store(fake, parallel: 1);
        var all = new List<Task> { store.GetAsync(Url("bloque")) };
        while (fake.Seen.IsEmpty) await Task.Delay(5);
        all.Add(store.GetAsync(Url("avance"), ahead: true));
        all.Add(store.GetAsync(Url("ancienne")));
        all.Add(store.GetAsync(Url("sortie")));
        all.Add(store.GetAsync(Url("ecran")));
        store.Postpone(Url("sortie"));
        gate.SetResult();
        await Task.WhenAll(all);
        Assert.Equal(["/bloque", "/ecran", "/ancienne", "/avance", "/sortie"], fake.Seen);
    }

    [Fact]
    public async Task Nettoyage_lesPlusAnciennesDabord()
    {
        var store = Store(new Fake((_, _) => Task.FromResult(Ok(size: 400))), max: 1000);
        foreach (var (name, days) in new[] { ("vieille", 9), ("recente", 0), ("moyenne", 4) })
            File.SetLastWriteTimeUtc(await store.GetAsync(Url(name)), DateTime.UtcNow.AddDays(-days));
        store.Trim();
        Assert.Null(store.Cached(Url("vieille")));
        Assert.NotNull(store.Cached(Url("moyenne")));
        Assert.NotNull(store.Cached(Url("recente")));
    }
}
