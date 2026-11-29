using System.Text.Json.Nodes;
using OptiFin.Core.Api;
using OptiFin.Core.Logging;
using OptiFin.Core.Media;
using OptiFin.Core.Localization;

namespace OptiFin.Core.Playback;

/// <summary>
/// Préparation des lectures (PlaybackInfo), compléments (chapitres, segments, épisode suivant)
/// et rapports de progression au serveur.
///
/// Sur Windows, libmpv lit pratiquement tout tel quel (HEVC, AV1, Dolby Vision, DTS, TrueHD,
/// ASS, PGS…) avec le décodage matériel de la carte graphique : la lecture directe est la règle.
/// Le serveur ne transcode que si le débit dépasse la limite réglée, ou en repli si la lecture
/// directe échoue.
/// </summary>
public sealed class PlaybackService(JellyfinClient api, string userId)
{
    public const long DefaultMaxBitrate = 200_000_000;

    public async Task<PlaybackPlan> PrepareAsync(string itemId, TimeSpan start, int? audioIndex = null, int? subtitleIndex = null,
        bool forceTranscode = false, long maxBitrate = DefaultMaxBitrate, string? mediaSourceId = null, CancellationToken ct = default)
    {
        var body = new JsonObject
        {
            ["UserId"] = userId,
            ["MaxStreamingBitrate"] = maxBitrate,
            ["StartTimeTicks"] = start.Ticks,
            ["DeviceProfile"] = MpvDeviceProfile(maxBitrate),
            ["EnableDirectPlay"] = !forceTranscode,
            ["EnableDirectStream"] = !forceTranscode,
            ["EnableTranscoding"] = true,
            ["AllowVideoStreamCopy"] = true,
            ["AllowAudioStreamCopy"] = true,
            ["AutoOpenLiveStream"] = true,
        };
        if (audioIndex is { } a) body["AudioStreamIndex"] = a;
        // -1 explicite : sans cela, le serveur pourrait incruster un sous-titre par défaut.
        body["SubtitleStreamIndex"] = subtitleIndex ?? -1;
        if (mediaSourceId != null) body["MediaSourceId"] = mediaSourceId;
        var response = await api.PostAsync($"Items/{itemId}/PlaybackInfo", JellyfinClient.Json(body),
            JellyfinJson.Default.PlaybackInfoResponse, ct: ct);
        return PlanFromResponse(response, itemId, api.BaseUrl, start, audioIndex, subtitleIndex, mediaSourceId);
    }

    /// <summary>Réponse PlaybackInfo → plan de lecture (pur, testé).</summary>
    public static PlaybackPlan PlanFromResponse(PlaybackInfoResponse response, string itemId, Uri baseUrl, TimeSpan start,
        int? requestedAudio = null, int? requestedSubtitle = null, string? mediaSourceId = null)
    {
        if (!string.IsNullOrEmpty(response.ErrorCode) && response.ErrorCode != "Unknown")
            throw new ApiException(ApiErrorKind.PlaybackDenied, response.ErrorCode);
        var sources = response.MediaSources;
        var source = (mediaSourceId != null ? sources?.FirstOrDefault(s => s.Id == mediaSourceId) : null)
                     ?? sources?.FirstOrDefault()
                     ?? throw new ApiException(ApiErrorKind.PlaybackDenied, "NoCompatibleStream");

        PlayMethod method;
        Uri url;
        if (source.SupportsDirectPlay == true)
        {
            method = PlayMethod.DirectPlay;
            url = Urls.Resolve(baseUrl, $"Videos/{itemId}/stream",
            [
                new("static", "true"), new("mediaSourceId", source.Id ?? itemId), new("playSessionId", response.PlaySessionId),
                new("tag", source.ETag),
            ]);
        }
        else if (source.TranscodingUrl is { } transcoding)
        {
            method = source.SupportsDirectStream == true ? PlayMethod.DirectStream : PlayMethod.Transcode;
            url = Urls.Resolve(baseUrl, WithoutApiKey(transcoding));
        }
        else
        {
            throw new ApiException(ApiErrorKind.PlaybackDenied, "NoCompatibleStream");
        }

        var tracks = TracksOf(source, requestedAudio, requestedSubtitle);
        var video = source.MediaStreams?.OrderBy(s => s.Index ?? 0).FirstOrDefault(s => s.Type == "Video");
        return new PlaybackPlan
        {
            ItemId = itemId,
            MediaSourceId = source.Id ?? itemId,
            PlaySessionId = response.PlaySessionId,
            Method = method,
            StreamUrl = url,
            AudioTracks = tracks.Audio,
            SubtitleTracks = tracks.Subtitles,
            AudioIndex = tracks.AudioIndex,
            SubtitleIndex = tracks.SubtitleIndex,
            Container = source.Container,
            Bitrate = source.Bitrate,
            VideoCodec = video?.Codec,
            VideoRangeType = video?.VideoRangeType,
            Start = start,
            Runtime = source.RunTimeTicks is { } t ? TimeSpan.FromTicks(t) : null,
        };
    }

    /// <summary>
    /// L'URL de transcodage du serveur contient la clé d'API : retirée, l'authentification part
    /// dans l'en-tête (jamais de jeton dans une URL ni dans les journaux).
    /// </summary>
    public static string WithoutApiKey(string url)
    {
        var q = url.IndexOf('?');
        if (q < 0) return url;
        var kept = url[(q + 1)..].Split('&')
            .Where(p => !p.StartsWith("api_key=", StringComparison.OrdinalIgnoreCase) &&
                        !p.StartsWith("ApiKey=", StringComparison.OrdinalIgnoreCase));
        var query = string.Join('&', kept);
        return query.Length == 0 ? url[..q] : $"{url[..q]}?{query}";
    }

    /// <summary>Pistes d'une source (réponse PlaybackInfo ou fiche détaillée) et pistes par défaut.</summary>
    public static TrackSet TracksOf(MediaSourceInfo source, int? requestedAudio = null, int? requestedSubtitle = null)
    {
        var streams = (source.MediaStreams ?? []).OrderBy(s => s.Index ?? 0).ToList();
        var audio = streams.Where(s => s.Type == "Audio" && s.Index != null).Select(s => Track(s, TrackType.Audio)).ToList();
        var subtitles = streams.Where(s => s.Type == "Subtitle" && s.Index != null).Select(s => Track(s, TrackType.Subtitle)).ToList();
        var defaultSub = requestedSubtitle ?? source.DefaultSubtitleStreamIndex;
        return new TrackSet(audio, subtitles,
            requestedAudio ?? source.DefaultAudioStreamIndex ?? audio.FirstOrDefault()?.Index,
            defaultSub is null or < 0 || subtitles.All(t => t.Index != defaultSub) ? null : defaultSub);
    }

    private static MediaTrack Track(MediaStream s, TrackType type)
    {
        var language = s.Language;
        var codec = s.Codec?.ToLowerInvariant();
        var fallbackParts = new List<string>();
        if (!string.IsNullOrEmpty(language)) fallbackParts.Add(language.ToUpperInvariant());
        if (codec != null) fallbackParts.Add(codec.ToUpperInvariant());
        if (type == TrackType.Audio && s.Channels != null) fallbackParts.Add($"{s.Channels} can.");
        var fallback = string.Join(" · ", fallbackParts);
        return new MediaTrack(
            s.Index!.Value, type,
            !string.IsNullOrEmpty(s.DisplayTitle) ? s.DisplayTitle! : fallback.Length == 0 ? L.F("Piste {0}", s.Index) : fallback,
            language, codec, s.IsDefault ?? false, s.IsForced ?? false, s.IsExternal ?? false, s.IsTextSubtitleStream ?? true,
            s.DeliveryUrl, s.Channels);
    }

    /// <summary>
    /// Profil libmpv : lecture directe de pratiquement tout. Le transcodage (débit trop élevé, repli)
    /// se fait en HLS HEVC/H.264 ; sous-titres image incrustés par le serveur dans ce cas.
    /// </summary>
    public static JsonObject MpvDeviceProfile(long maxBitrate)
    {
        string[] text = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "ttml", "sub", "smi"];
        string[] bitmap = ["pgs", "pgssub", "dvdsub", "dvbsub", "vobsub", "xsub"];
        var subtitles = new JsonArray();
        foreach (var f in text.Concat(bitmap)) subtitles.Add((JsonNode)new JsonObject { ["Format"] = f, ["Method"] = "Embed" });
        foreach (var f in text) subtitles.Add((JsonNode)new JsonObject { ["Format"] = f, ["Method"] = "External" });
        foreach (var f in bitmap) subtitles.Add((JsonNode)new JsonObject { ["Format"] = f, ["Method"] = "Encode" });
        return new JsonObject
        {
            ["Name"] = "OptiFin (Windows, mpv)",
            ["MaxStreamingBitrate"] = maxBitrate,
            ["MaxStaticBitrate"] = 400_000_000,
            ["MusicStreamingTranscodingBitrate"] = 320_000,
            ["DirectPlayProfiles"] = new JsonArray(
                new JsonObject
                {
                    ["Type"] = "Video",
                    ["Container"] = "mkv,mp4,m4v,mov,webm,avi,ts,m2ts,mts,mpegts,wmv,asf,flv,3gp,ogv,ogm,vob,mpg,mpeg",
                },
                new JsonObject { ["Type"] = "Audio", ["Container"] = "mp3,aac,m4a,m4b,flac,alac,wav,ogg,oga,opus,wma,ape,wv,mka,webma" }),
            ["TranscodingProfiles"] = new JsonArray(
                new JsonObject
                {
                    ["Type"] = "Video", ["Container"] = "ts", ["Protocol"] = "hls", ["Context"] = "Streaming",
                    ["VideoCodec"] = "hevc,h264", ["AudioCodec"] = "aac,ac3,eac3,mp3,opus", ["MaxAudioChannels"] = "8",
                    ["MinSegments"] = 1, ["BreakOnNonKeyFrames"] = true,
                },
                new JsonObject
                {
                    ["Type"] = "Audio", ["Container"] = "mp3", ["Protocol"] = "http", ["Context"] = "Streaming", ["AudioCodec"] = "mp3",
                }),
            ["ContainerProfiles"] = new JsonArray(),
            ["CodecProfiles"] = new JsonArray(),
            ["SubtitleProfiles"] = subtitles,
        };
    }

    // ------------------------------------------------------------ Compléments

    /// <summary>Sous-titres proposés par les fournisseurs du serveur (langue ISO 639-2, ex. « fre »).</summary>
    public async Task<IReadOnlyList<RemoteSubtitle>> SearchSubtitlesAsync(string itemId, string language, CancellationToken ct = default)
    {
        var list = await api.GetAsync($"Items/{itemId}/RemoteSearch/Subtitles/{language}", JellyfinJson.Default.JsonElement, ct: ct);
        return RemoteSubtitle.FromJson(list);
    }

    /// <summary>Télécharge un sous-titre sur le serveur (il rejoint ensuite les pistes de l'élément).</summary>
    public Task DownloadSubtitleAsync(string itemId, string subtitleId, CancellationToken ct = default) =>
        api.PostAsync($"Items/{itemId}/RemoteSearch/Subtitles/{Uri.EscapeDataString(subtitleId)}", ct: ct);

    public Task<PlaybackExtras> ExtrasAsync(MediaItem item, MediaRepository media, CancellationToken ct = default) =>
        ExtrasAsync(item, media, null, ct);

    public async Task<PlaybackExtras> ExtrasAsync(MediaItem item, MediaRepository media, string? mediaSourceId, CancellationToken ct = default)
    {
        async Task<T?> Safe<T>(string what, Func<Task<T?>> call) where T : class
        {
            try
            {
                return await call();
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                AppLog.Warn("extras", $"{what} indisponible : {e.Message}");
                return null;
            }
        }

        var chapters = Safe<BaseItemDtoQueryResult>("chapitres", async () => await api.GetAsync($"Users/{userId}/Items", JellyfinJson.Default.BaseItemDtoQueryResult,
            [new("Ids", item.Id), new("Fields", "Chapters,Trickplay"), new("EnableImages", "false"), new("EnableTotalRecordCount", "false")], ct));
        var segments = Safe<MediaSegmentDtoQueryResult>("segments", async () => await api.GetAsync($"MediaSegments/{item.Id}", JellyfinJson.Default.MediaSegmentDtoQueryResult, ct: ct));
        var adjacent = item.Kind == MediaKind.Episode
            ? Safe<AdjacentEpisodes>("épisodes voisins", async () => await media.AdjacentEpisodesAsync(item, ct))
            : Task.FromResult<AdjacentEpisodes?>(null);
        await Task.WhenAll(chapters, segments, adjacent);
        var dto = chapters.Result?.Items?.FirstOrDefault();
        return new PlaybackExtras(
            ChaptersFrom(dto),
            SegmentsFrom(segments.Result?.Items ?? []),
            adjacent.Result?.Next,
            TrickplayFrom(dto, mediaSourceId ?? item.Id),
            adjacent.Result?.Previous);
    }

    /// <summary>Plan de lecture d'un fichier téléchargé : aucun appel au serveur.</summary>
    public static PlaybackPlan LocalPlan(MediaItem item, string path, TimeSpan start, string? mediaSourceId = null)
    {
        var tracks = item.TracksFor(mediaSourceId);
        return new()
        {
            ItemId = item.Id,
            MediaSourceId = mediaSourceId ?? item.Versions.FirstOrDefault()?.Id ?? item.Id,
            Method = PlayMethod.DirectPlay,
            StreamUrl = new Uri(path),
            AudioTracks = tracks?.Audio ?? [],
            SubtitleTracks = tracks?.Subtitles.Where(t => !t.IsExternal).ToList() ?? [],
            AudioIndex = tracks?.AudioIndex,
            SubtitleIndex = tracks?.SubtitleIndex,
            Start = start,
            Runtime = item.Runtime,
        };
    }

    /// <summary>Résolution de vignettes la plus proche de 320 px (lisible et légère), comme sur mobile.</summary>
    public static TrickplayManifest? TrickplayFrom(BaseItemDto? dto, string mediaSourceId)
    {
        var all = dto?.Trickplay;
        if (all is null || all.Count == 0) return null;
        var byWidth = all.TryGetValue(mediaSourceId, out var own) ? own : all.Values.FirstOrDefault();
        var info = byWidth?.Values
            .Where(i => i.Width > 0 && i.Interval > 0 && i.TileWidth is null or > 0 && i.TileHeight is null or > 0)
            .OrderBy(i => Math.Abs(i.Width!.Value - 320)).FirstOrDefault();
        return info is null ? null : new TrickplayManifest(info.Width!.Value, info.Height ?? info.Width.Value * 9 / 16,
            info.TileWidth ?? 10, info.TileHeight ?? 10, info.ThumbnailCount ?? 0, TimeSpan.FromMilliseconds(info.Interval!.Value));
    }

    /// <summary>Planche de vignettes (JPEG) ; le serveur exige l'authentification.</summary>
    public Task<byte[]> TrickplaySheetAsync(string itemId, string? mediaSourceId, int width, int sheet, CancellationToken ct = default) =>
        api.GetBytesAsync($"Videos/{itemId}/Trickplay/{width}/{sheet}.jpg", [new("mediaSourceId", mediaSourceId)], ct);

    public static IReadOnlyList<Chapter> ChaptersFrom(BaseItemDto? dto) =>
        [.. (dto?.Chapters ?? []).Select((c, i) => new Chapter(i, TimeSpan.FromTicks(c.StartPositionTicks ?? 0),
            string.IsNullOrWhiteSpace(c.Name) ? L.F("Chapitre {0}", i + 1) : c.Name.Trim(), c.ImageTag)).OrderBy(c => c.Start)];

    public static IReadOnlyList<MediaSegment> SegmentsFrom(IEnumerable<MediaSegmentDto> dtos)
    {
        var result = new List<MediaSegment>();
        foreach (var d in dtos)
        {
            SegmentType? type = d.Type switch
            {
                "Intro" => SegmentType.Intro,
                "Recap" => SegmentType.Recap,
                "Preview" => SegmentType.Preview,
                "Commercial" => SegmentType.Commercial,
                "Outro" => SegmentType.Outro,
                _ => null,
            };
            if (type is null || d.StartTicks is not { } s || d.EndTicks is not { } e || e <= s) continue;
            result.Add(new MediaSegment(type.Value, TimeSpan.FromTicks(s), TimeSpan.FromTicks(e)));
        }
        return [.. result.OrderBy(s => s.Start)];
    }

    // ------------------------------------------------------------ Rapports au serveur

    private PlaybackReportDto Report(PlaybackPlan plan, TimeSpan position, bool paused) => new()
    {
        ItemId = plan.ItemId,
        MediaSourceId = plan.MediaSourceId,
        PlaySessionId = plan.PlaySessionId,
        PositionTicks = position.Ticks,
        IsPaused = paused,
        IsMuted = false,
        CanSeek = true,
        PlayMethod = plan.Method.ApiName(),
        AudioStreamIndex = plan.AudioIndex,
        SubtitleStreamIndex = plan.SubtitleIndex ?? -1,
    };

    public Task ReportStartAsync(PlaybackPlan plan, TimeSpan position) =>
        SafeReport("début", () => api.PostAsync("Sessions/Playing",
            JellyfinClient.Json(Report(plan, position, false), JellyfinJson.Default.PlaybackReportDto)));

    public Task ReportProgressAsync(PlaybackPlan plan, TimeSpan position, bool paused) =>
        SafeReport("progression", () => api.PostAsync("Sessions/Playing/Progress",
            JellyfinClient.Json(Report(plan, position, paused), JellyfinJson.Default.PlaybackReportDto)));

    public Task ReportStoppedAsync(PlaybackPlan plan, TimeSpan position, bool failed = false)
    {
        var report = new PlaybackReportDto
        {
            ItemId = plan.ItemId,
            MediaSourceId = plan.MediaSourceId,
            PlaySessionId = plan.PlaySessionId,
            PositionTicks = position.Ticks,
            Failed = failed,
        };
        return Task.WhenAll(
            SafeReport("fin", () => api.PostAsync("Sessions/Playing/Stopped",
                JellyfinClient.Json(report, JellyfinJson.Default.PlaybackReportDto))),
            StopEncodingAsync(plan));
    }

    /// <summary>
    /// Arrête le transcodage d'une session sur le serveur (comme le client web de Jellyfin). Sans
    /// cela, un ffmpeg encore actif pour cet appareil pouvait servir ses segments au flux suivant
    /// (même titre : repli, changement de piste, reprise) : image décalée de plusieurs dizaines de
    /// secondes par rapport à la position demandée.
    /// </summary>
    public Task StopEncodingAsync(PlaybackPlan plan) =>
        plan.Method == PlayMethod.DirectPlay || string.IsNullOrEmpty(plan.PlaySessionId)
            ? Task.CompletedTask
            : SafeReport("arrêt du transcodage", () => api.DeleteAsync(
                $"Videos/ActiveEncodings?deviceId={Uri.EscapeDataString(api.Identity.DeviceId)}&playSessionId={Uri.EscapeDataString(plan.PlaySessionId!)}"));

    /// <summary>Rapports au mieux : une coupure réseau ne doit jamais interrompre la lecture.</summary>
    private static async Task SafeReport(string what, Func<Task> call)
    {
        try
        {
            await call();
        }
        catch (Exception e)
        {
            AppLog.Warn("report", $"Rapport « {what} » non envoyé : {e.Message}");
        }
    }
}
