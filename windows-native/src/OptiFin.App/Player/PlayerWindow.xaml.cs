using System.Globalization;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using OptiFin.App.Controls;
using OptiFin.App.Services;
using OptiFin.Core.Api;
using OptiFin.Core.Logging;
using OptiFin.Core.Media;
using OptiFin.Core.Playback;
using OptiFin.Core.Settings;
using OptiFin.Core.SyncPlay;
using OptiFin.Mpv;
using Windows.System;
using WinRT.Interop;
using DispatcherQueue = Microsoft.UI.Dispatching.DispatcherQueue;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;
using OptiFin.Core.Localization;

namespace OptiFin.App.Player;

/// <summary>
/// Lecteur : fenêtre vidéo mpv (HDR possible) + cette fenêtre de commandes transparente, toujours
/// au-dessus. Démarrage : plan du serveur → pistes préférées → mpv ; si la lecture directe échoue
/// avant la première image, bascule automatique sur le transcodage du serveur.
/// </summary>
public sealed partial class PlayerWindow : Window
{
    private readonly VideoHost _video = new();
    private MpvPlayer? _mpv;
    private MediaItem _item;
    private PlaybackPlan? _plan;
    private PlaybackExtras _extras = PlaybackExtras.Empty;
    private readonly DispatcherQueueTimer _hideTimer;
    private readonly DispatcherQueueTimer _reportTimer;
    private readonly DispatcherQueueTimer _startupTimer;
    private readonly DispatcherQueueTimer _levelTimer;
    private readonly DispatcherQueueTimer _seekTimer;
    private readonly DispatcherQueueTimer _volumeSaveTimer;
    private readonly HashSet<MediaSegment> _autoSkipped = [];
    private TimeSpan _position;
    private TimeSpan? _pendingSeek;
    private bool _seekWaiting;
    private int _reloadingCount;
    private TimeSpan _duration;
    private TimeSpan _buffered;
    private bool _paused;
    private bool _started;
    private bool _volumeDirty;
    private long _lastSmtcSecond = -1;
    private long _lastClockPosRem = -1;
    private long _lastEndsMinute = -1;
    private string _lastChapter = "";
    /// <summary>Début du lancement de la lecture (chrono jusqu'à la première image).</summary>
    private long _startTicks;
    private bool _transcodeTried;
    private bool _closing;
    private bool _reported;
    private bool _upNextDismissed;
    private bool _scrubbing;
    private TimeSpan _startPosition;
    /// <summary>
    /// Numéro du dernier lancement (titre, repli, piste, épisode suivant) : un lancement plus ancien
    /// qui finit après lui (réseau lent) s'arrête sans rien charger.
    /// </summary>
    private int _loadGeneration;
    /// <summary>Numéro du flux ouvert dans mpv (les pistes ajoutées n'appartiennent qu'à lui).</summary>
    private int _streamGeneration;
    /// <summary>Reprises automatiques après une coupure en cours de lecture (limitées par titre).</summary>
    /// <summary>Position de la dernière reprise après coupure (une seconde au même endroit est une vraie fin).</summary>
    private TimeSpan? _recoveredAt;
    /// <summary>Essais de la reprise en cours ; remis à zéro à la première image.</summary>
    private int _recoverAttempts;
    private const int MaxRecoverAttempts = 4;
    /// <summary>Sous-titres déjà ajoutés à mpv pour le flux en cours : adresse → piste mpv.</summary>
    private readonly Dictionary<string, string> _addedSubtitles = [];
    private readonly IntPtr _hwnd;
    private string? _mediaSourceId;

    private bool HasFloatingOverlay =>
        _stats
        || Preparing.Visibility == Visibility.Visible
        || ErrorPanel.Visibility == Visibility.Visible
        || SkipButton.Visibility == Visibility.Visible
        || UpNext.Visibility == Visibility.Visible
        || Buffering.IsActive
        || Level.Opacity > 0;

    public PlayerWindow(MediaItem item, bool fromStart, PartyStart? party = null, string? mediaSourceId = null)
    {
        InitializeComponent();
        OptiFin.App.Controls.Ui.Translate(Root);
        _item = item;
        _mediaSourceId = mediaSourceId;
        _hwnd = WindowNative.GetWindowHandle(this);
        SystemBackdrop = new TransparentBackdrop();
        // Barre de titre intégrée (déplacer, redimensionner, boutons de Windows). Pas de
        // SetBorderAndTitleBar(false, false) : bande blanche en haut et fenêtre ni déplaçable ni redimensionnable.
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragArea);
        var bar = AppWindow.TitleBar;
        bar.PreferredHeightOption = TitleBarHeightOption.Tall;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = Colors.White;
        bar.ButtonInactiveForegroundColor = Colors.White;
        bar.ButtonHoverBackgroundColor = Windows.UI.Color.FromArgb(0x33, 0xFF, 0xFF, 0xFF);
        bar.ButtonHoverForegroundColor = Colors.White;
        bar.ButtonPressedBackgroundColor = Windows.UI.Color.FromArgb(0x55, 0xFF, 0xFF, 0xFF);
        bar.ButtonPressedForegroundColor = Colors.White;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "OptiFin.ico"));
        Title = item.Name;
        _video.Own(_hwnd);
        EnsureTaskbarButton();
        // Commandes posées sur la vidéo : la fenêtre doit être réellement transparente pour Windows
        // (sinon écran noir, son seul). Et par sécurité, commandes masquées, elle est « voilée » (DWM) :
        // la vidéo est alors visible quoi qu'il arrive ; elle garde le focus et reçoit le clavier.
        var hr = Win32.EnableTransparency(_hwnd);
        AppLog.Info("player", $"Commandes superposées : transparence DWM {(hr >= 0 ? "active" : $"refusée (0x{hr:X8})")}");
        AppWindow.Changed += (_, e) =>
        {
            if (e.DidPositionChange || e.DidSizeChange || e.DidVisibilityChange) SyncVideo();
            if (e.DidSizeChange || e.DidPresenterChange) UpdateTitleInset();
        };
        Root.Loaded += (_, _) => UpdateTitleInset();

        var dispatcher = DispatcherQueue.GetForCurrentThread();
        _hideTimer = Timer(dispatcher, TimeSpan.FromSeconds(2.5), HideControls);
        _reportTimer = Timer(dispatcher, TimeSpan.FromSeconds(10), () =>
        {
            if (_plan != null && _started) _ = AppServices.Playback!.ReportProgressAsync(_plan, _position, _paused);
            SaveLocalPosition();
        }, repeating: true);
        _startupTimer = Timer(dispatcher, TimeSpan.FromSeconds(30), () => _ = OnStartupFailureAsync("aucune image après 30 s"));
        _overlayTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(300), () =>
        {
            if (_active && Controls.Opacity == 0 && !HasFloatingOverlay && !Win32.SystemKeyHeld())
                SetOverlayVisible(false);
        });
        _cursorTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(100), () =>
        {
            if (Win32.GetCursorPos(out var p) && (Math.Abs(p.X - _cursorWhenCloaked.X) > 2 || Math.Abs(p.Y - _cursorWhenCloaked.Y) > 2))
                ShowControls(autoHide: true);
        }, repeating: true);
        _levelTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(900), () =>
        {
            Level.Opacity = 0;
            SyncFloatingOverlayVisibility();
        });
        _seekTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(400), () => _ = ReloadAtPendingSeekAsync());
        _volumeSaveTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(500), () =>
        {
            if (!_volumeDirty) return;
            _volumeDirty = false;
            AppServices.SaveSettings();
        });

        _statsTimer = Timer(dispatcher, TimeSpan.FromSeconds(1), UpdateStats, repeating: true);
        WireControls();
        if (AppServices.Settings.DebugMode) ToggleStats(true);
        MediaSession.Attach(_hwnd);
        MediaSession.ButtonPressed += OnMediaButton;
        // Fenêtre voilée = absente d'Alt+Tab et de la barre des tâches : jamais voilée quand elle
        // n'est pas active (sinon, après Alt+Tab, plus moyen de la retrouver).
        Activated += (_, e) =>
        {
            _active = e.WindowActivationState != WindowActivationState.Deactivated;
            if (!_active) SetOverlayVisible(true);
            else Root.Focus(FocusState.Programmatic);
        };
        // Même raison : Alt (Alt+Tab) ou Windows (barre des tâches, plein écran compris) lèvent le
        // voile tout de suite, avant que Windows ne dresse la liste des fenêtres.
        if (!Win32.WatchSystemKeys(() => SetOverlayVisible(true)))
            AppLog.Warn("player", $"Touches Alt / Windows non surveillées (hook refusé : {System.Runtime.InteropServices.Marshal.GetLastPInvokeError()})");
        else AppLog.Info("player", "Touches Alt / Windows surveillées (barre des tâches, Alt+Tab)");
        Closed += (_, _) => Shutdown();
        _startPosition = party?.Start ?? (fromStart ? TimeSpan.Zero : item.ResumePosition);
        _syncTimer = Timer(dispatcher, TimeSpan.FromMilliseconds(250), () => _sync?.Tick(), repeating: true);
        WatchParty.CommandReceived += OnPartyCommand;
        WatchParty.StateReceived += OnPartyState;
        WatchParty.Changed += UpdatePartyBadge;
        if (party != null) SetupParty(party);
        PreparingTitle.Text = item.Kind == MediaKind.Episode ? $"{item.SeriesName} · {item.EpisodeLabel}" : item.Name;
        SetTitles(item);
        Win32.SetThreadExecutionState(Win32.ES_CONTINUOUS | Win32.ES_DISPLAY_REQUIRED | Win32.ES_SYSTEM_REQUIRED);
        _ = StartAsync(item, _startPosition);
    }

    /// <summary>
    /// Fenêtre « possédée » par la fenêtre vidéo (pour rester au-dessus d'elle) : sans le style
    /// « fenêtre d'appli », Windows ne lui donne ni bouton dans la barre des tâches ni place dans
    /// Alt+Tab. Revérifié à chaque bascule plein écran.
    /// </summary>
    private void EnsureTaskbarButton()
    {
        var ex = Win32.GetWindowLongPtr(_hwnd, Win32.GWL_EXSTYLE);
        if ((ex & Win32.WS_EX_APPWINDOW) != 0) return;
        Win32.SetWindowLongPtr(_hwnd, Win32.GWL_EXSTYLE, ex | Win32.WS_EX_APPWINDOW);
    }

    private static DispatcherQueueTimer Timer(DispatcherQueue d, TimeSpan interval, Action tick, bool repeating = false)
    {
        var t = d.CreateTimer();
        t.Interval = interval;
        t.IsRepeating = repeating;
        t.Tick += (_, _) => tick();
        return t;
    }

    /// <summary>Ouvre le lecteur sur la zone de la fenêtre principale (ou en plein écran).</summary>
    public void ShowOver(AppWindow main)
    {
        var area = DisplayArea.GetFromWindowId(main.Id, DisplayAreaFallback.Primary);
        var mainMaximized = OptiFin.App.Controls.Ui.Overlapped(main) is { State: OverlappedPresenterState.Maximized };
        AppWindow.MoveAndResize(mainMaximized
            ? area.WorkArea
            : new Windows.Graphics.RectInt32(main.Position.X, main.Position.Y, main.Size.Width, main.Size.Height));
        // Fenêtre principale agrandie : le lecteur l'est aussi (et le redevient en sortie de plein écran).
        if (mainMaximized && OptiFin.App.Controls.Ui.Overlapped(AppWindow) is { } overlapped) overlapped.Maximize();
        // Entrée en fondu (le rideau « Préparation » noir apparaît sur la fenêtre principale), puis
        // la fenêtre vidéo une fois le fondu fini.
        Root.Opacity = 0;
        Root.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(260) };
        Activate();
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => Root.Opacity = 1);
        OptiFin.App.Controls.Ui.After(TimeSpan.FromMilliseconds(280), () =>
        {
            if (_closing) return;
            _videoShown = true;
            SyncVideo();
        });
    }

    private bool _videoShown;
    private DispatcherQueueTimer? _closeFade;

    private void SyncVideo()
    {
        if (!AppWindow.IsVisible)
        {
            _video.Show(false);
            return;
        }
        var pos = AppWindow.Position;
        var size = AppWindow.Size;
        _video.Place(pos.X, pos.Y, size.Width, size.Height, visible: _videoShown);
    }

    // ------------------------------------------------------------ Démarrage

    private async Task StartAsync(MediaItem item, TimeSpan start, bool forceTranscode = false)
    {
        var playback = AppServices.Playback!;
        var media = AppServices.Media!;
        var generation = ++_loadGeneration;
        // Lecteur fermé ou lancement plus récent pendant une attente réseau : on abandonne celui-ci
        // (sinon un mpv pouvait être recréé après la fermeture, le son continuant sans fenêtre).
        bool Stale() => generation != _loadGeneration || _closing;
        _startTicks = Environment.TickCount64;
        _startPosition = start;
        _started = false;
        _lastSmtcSecond = -1;
        _lastClockPosRem = -1;
        _lastEndsMinute = -1;
        _lastChapter = "";
        _startupTimer.Stop();
        _seekWaiting = false;
        _seekTimer.Stop();
        _pendingSeek = null;
        try
        {
            ShowPreparing(forceTranscode ? L.T("Le serveur prépare une version compatible…") : null);
            // Fichier téléchargé : lu directement, sans passer par le serveur (qui peut être injoignable).
            var downloaded = forceTranscode ? null : AppServices.Downloads.CompletedFile(item.Id, _mediaSourceId);
            if (downloaded != null)
            {
                var record = AppServices.Downloads.Find(item.Id)!;
                var stored = OptiFin.Core.Downloads.DownloadManager.ItemOf(record);
                _item = stored;
                SetTitles(stored);
                var localPlan = PlaybackService.LocalPlan(stored, downloaded, start, record.MediaSourceId);
                var (localAudio, localSubtitle) = TrackPreferences.Preferred(localPlan, AppServices.Settings);
                _plan = localPlan with { AudioIndex = localAudio, SubtitleIndex = localSubtitle };
                AppLog.Info("player", $"« {stored.Name} » → fichier téléchargé");
                _ = LoadExtrasAsync(stored, localPlan.MediaSourceId, generation);
                _mpv ??= CreatePlayer();
                _position = start;
                _duration = TimeSpan.Zero;
                _buffered = TimeSpan.Zero;
                UpdateTimes(force: true);
                LoadStream(_plan, start, stored.Name);
                if (_sync != null) _mpv.Pause();
                ApplySubtitleStyle();
                return;
            }
            var full = string.IsNullOrEmpty(item.Name) || (item.Kind == MediaKind.Episode && item.SeriesId is null)
                ? await media.ItemAsync(item.Id)
                : item;
            if (Stale()) return;
            _item = full;
            SetTitles(full);
            var settings = AppServices.Settings;
            // Pistes connues par la fiche : préférences demandées d'emblée (pas de 2e requête en transcodage).
            var (hintAudio, hintSubtitle) = full.TracksFor(_mediaSourceId) is { } tracks
                ? TrackPreferences.Preferred(tracks, settings)
                : (null, null);
            var plan = await playback.PrepareAsync(full.Id, start, hintAudio, hintSubtitle, forceTranscode, settings.EffectiveMaxBitrate, _mediaSourceId);
            if (Stale()) return;
            var (audio, subtitle) = TrackPreferences.Preferred(plan, settings);
            // Transcodage : les pistes sont choisies par le serveur ; si elles changent, nouvelle demande.
            if (plan.Method != PlayMethod.DirectPlay && (audio != plan.AudioIndex || subtitle != plan.SubtitleIndex))
                plan = await playback.PrepareAsync(full.Id, start, audio, subtitle, forceTranscode, settings.EffectiveMaxBitrate, plan.MediaSourceId);
            else
                plan = plan with { AudioIndex = audio, SubtitleIndex = subtitle };
            if (Stale()) return;
            _plan = plan;
            AppLog.Timing("player", "Plan de lecture prêt", _startTicks);
            AppLog.Info("player", $"« {full.Name} » → {plan.Method.Label()} : conteneur {plan.Container}, vidéo {plan.VideoCodec} " +
                                  $"{plan.VideoRangeType}, {plan.Bitrate / 1_000_000.0:0.#} Mb/s");
            _ = LoadExtrasAsync(full, plan.MediaSourceId, generation);

            _mpv ??= CreatePlayer();
            _position = start;
            _duration = TimeSpan.Zero;
            _buffered = TimeSpan.Zero;
            UpdateTimes(force: true);
            LoadStream(plan, start, full.Name);
            // En soirée : chargé en pause, le groupe donne le départ.
            if (_sync != null) _mpv.Pause();
            ApplySubtitleStyle();
        }
        catch (Exception e) when (Stale())
        {
            AppLog.Info("player", $"Lancement abandonné (remplacé ou lecteur fermé) : {e.Message}");
        }
        catch (ApiException e)
        {
            ShowError(e.UserMessage, e.Detail);
        }
        catch (Exception e)
        {
            AppLog.Error("player", "Démarrage impossible", e);
            ShowError(L.T("La lecture n’a pas pu démarrer."), e.Message);
        }
    }

    /// <summary>Fichier téléchargé : position gardée sur ce PC, le serveur est peut-être injoignable.</summary>
    private void SaveLocalPosition()
    {
        if (_started && _plan is { StreamUrl.IsFile: true } plan) AppServices.Downloads.SavePosition(plan.ItemId, _position);
    }

    /// <summary>Ouvre un flux dans mpv (jamais de première image d'avant : _started remis à zéro).</summary>
    private void LoadStream(PlaybackPlan plan, TimeSpan start, string? title = null)
    {
        if (_mpv is null) return;
        _started = false;
        _startPosition = start;
        _lastSmtcSecond = -1;
        _lastClockPosRem = -1;
        _lastEndsMinute = -1;
        _lastChapter = "";
        _streamGeneration++;
        _addedSubtitles.Clear();
        _startupTimer.Stop();
        _startupTimer.Start();
        var headers = new Dictionary<string, string> { ["Authorization"] = AppServices.Client!.AuthorizationHeader };
        _mpv.Load(plan.StreamUrl, headers, start, title ?? _item.Name);
    }

    /// <summary>
    /// La session de lecture en cours est remplacée (piste, transcodage) : le serveur la clôt, ce qui
    /// arrête aussi son transcodage (sinon ffmpeg continue pour rien sur le serveur).
    /// </summary>
    private void EndServerSession(PlaybackPlan? plan, TimeSpan position)
    {
        if (plan != null && _reported) _ = AppServices.Playback!.ReportStoppedAsync(plan, position);
        // Pas encore signalée (remplacée avant la première image) : son transcodage est arrêté quand même.
        else if (plan != null) _ = AppServices.Playback!.StopEncodingAsync(plan);
        _reported = false;
    }

    private MpvPlayer CreatePlayer()
    {
        var mpv = MpvPlayer.Create(_video.Hwnd, AppServices.Settings.DebugMode, AppServices.Settings.AudioPassthrough);
        mpv.SetVolume(AppServices.Settings.Volume);
        mpv.PositionChanged += p => Ui(() => OnPosition(p));
        mpv.DurationChanged += d => Ui(() =>
        {
            _duration = d;
            UpdateTimes();
        });
        mpv.PauseChanged += paused => Ui(() =>
        {
            _paused = paused;
            PlayIcon.Glyph = paused ? "" : "";
            if (paused) ShowControls(autoHide: false);
            else ScheduleHide();
            if (_plan != null && _started) _ = AppServices.Playback!.ReportProgressAsync(_plan, _position, paused);
            MediaSession.UpdateTimeline(!paused, _position, _duration);
        });
        mpv.BufferingChanged += b => Ui(() =>
        {
            var active = b && _started;
            if (Buffering.IsActive == active) return;
            Buffering.IsActive = active;
            SyncFloatingOverlayVisibility();
        });
        mpv.CacheStallChanged += stalled => Ui(() =>
        {
            if (_started) _sync?.OnBuffering(stalled);
        });
        mpv.PlaybackRestarted += () => Ui(() => _sync?.OnSeekCompleted());
        mpv.BufferedChanged += b => Ui(() =>
        {
            _buffered = b;
            UpdateTimes();
        });
        mpv.FileLoaded += () => Ui(SelectInitialTracks);
        mpv.FirstFrame += () => Ui(OnFirstFrame);
        mpv.Ended += (reason, error) => Ui(() => OnEnded(reason, error));
        mpv.Log += (level, prefix, text) =>
            AppLog.Add(level is "error" or "fatal" ? LogLevel.Error : level == "warn" ? LogLevel.Warning : LogLevel.Debug, "mpv", $"[{prefix}] {text}");
        return mpv;
    }

    private void Ui(Action action) => DispatcherQueue.TryEnqueue(() =>
    {
        if (!_closing) action();
    });

    private void OnFirstFrame()
    {
        if (_started) return;
        _started = true;
        _recoverAttempts = 0;
        _startupTimer.Stop();
        if (_startTicks != 0) AppLog.Timing("player", "Première image", _startTicks);
        _startTicks = 0;
        if (!_seekWaiting && _reloadingCount == 0)
        {
            if (_pendingSeek != null && _mpv != null)
            {
                _position = _mpv.Position;
                UpdateTimes(force: true);
            }
            _pendingSeek = null;
            Preparing.Visibility = Visibility.Collapsed;
            ScheduleHide();
            SyncFloatingOverlayVisibility();
        }
        _reportTimer.Start();
        if (_plan != null)
        {
            if (!_reported)
            {
                _reported = true;
                _ = AppServices.Playback!.ReportStartAsync(_plan, _position);
            }
            if (_mpv != null) AppLog.Info("player", $"Première image — {MpvInfo.Describe(_mpv)}");
        }
        MediaSession.Update(_item, true, _position, _duration);
        if (_sync != null && _party != null)
        {
            _mpv?.Pause();
            _ = _sync.LoadedAsync(_party.IsPlaying);
            _syncTimer.Start();
        }
    }

    private void SelectInitialTracks()
    {
        if (_mpv is null || _plan is not { } plan) return;
        if (plan.Method == PlayMethod.DirectPlay && plan.CurrentAudio is { } audio && plan.MpvId(audio) is { } aid) _mpv.SelectAudio(aid);
        // Transcodage : le son est déjà celui choisi ; un sous-titre texte arrive à part (adresse de
        // livraison), y compris un sous-titre intégré au fichier, que le flux HLS ne transporte pas.
        if (plan.Method == PlayMethod.DirectPlay || plan.CurrentSubtitle is not null) _ = SelectSubtitleAsync(plan.CurrentSubtitle);
    }

    private async Task SelectSubtitleAsync(MediaTrack? track)
    {
        if (_mpv is not { } mpv || _plan is not { } plan) return;
        if (track is null)
        {
            mpv.SelectSubtitle(null);
            return;
        }
        if (plan.Method == PlayMethod.DirectPlay && plan.MpvId(track) is { } sid)
        {
            mpv.SelectSubtitle(sid);
            return;
        }
        if (track.DeliveryUrl is { } delivery)
        {
            // Clé d'API retirée de l'adresse : l'en-tête Authorization part déjà avec chaque requête de mpv.
            var url = AppServices.Client!.Resolve(PlaybackService.WithoutApiKey(delivery));
            // Déjà ajouté à ce flux : simple sélection (pas une nouvelle piste à chaque choix dans le menu).
            if (_addedSubtitles.TryGetValue(url.ToString(), out var known) && int.TryParse(known, out var knownId))
            {
                mpv.SelectSubtitle(knownId);
                return;
            }
            // mpv télécharge le fichier pendant la commande : hors du fil d'interface (serveur lent = pas de gel).
            var stream = _streamGeneration;
            try
            {
                var added = await Task.Run(() =>
                {
                    mpv.AddSubtitle(url, track.Label, track.Language);
                    return mpv.Get("sid");
                });
                if (stream == _streamGeneration && added is { } id && id != "no") _addedSubtitles[url.ToString()] = id;
            }
            catch (InvalidOperationException e)
            {
                AppLog.Warn("player", $"Sous-titre « {track.Label} » non chargé : {e.Message}");
            }
            return;
        }
        // Sous-titre incrusté par le serveur dans l'image (ou introuvable) : aucune piste à afficher en plus.
        mpv.SelectSubtitle(null);
    }

    private void OnEnded(EndReason reason, string? error)
    {
        if (reason == EndReason.Error)
        {
            AppLog.Warn("player", $"mpv : {error}");
            if (!_started)
            {
                _ = OnStartupFailureAsync(error ?? "erreur");
                return;
            }
            // Coupure en pleine lecture (réseau, serveur redémarré) : reprise là où l'on était.
            if (CanRecover())
            {
                _ = RecoverAsync(_position);
                return;
            }
            ShowError(L.T("La lecture s’est interrompue."), error);
            return;
        }
        if (reason != EndReason.Eof) return;
        // Fin avant la moindre image, loin de la fin connue : flux illisible (réponse vide, coupée…),
        // pas un titre terminé. Repli comme pour une erreur.
        if (!_started && _plan?.Runtime is { } runtime && _startPosition < runtime - TimeSpan.FromSeconds(30))
        {
            _ = OnStartupFailureAsync("fin du flux avant la première image");
            return;
        }
        // Flux terminé bien avant la fin : coupure réseau, pas la fin du film.
        if (_started && _plan is { StreamUrl.IsFile: false } && CanRecover()
            && PlaybackCut.IsCut(_position, _duration > TimeSpan.Zero ? _duration : _plan.Runtime ?? TimeSpan.Zero))
        {
            AppLog.Warn("player", "Flux terminé trop tôt");
            _ = RecoverAsync(_position);
            return;
        }
        if (_sync != null)
        {
            RequestClose();
            return;
        }
        if (_extras.NextEpisode is { } next && AppServices.Settings.AutoPlayNext && !_upNextDismissed)
        {
            _ = SwitchEpisodeAsync(next);
            return;
        }
        RequestClose();
    }

    private async Task OnStartupFailureAsync(string reason)
    {
        if (_started || _closing) return;
        _startupTimer.Stop();
        // Serveur pas encore revenu après une coupure : on insiste avant de changer de méthode.
        if (_recoverAttempts is > 0 and < MaxRecoverAttempts)
        {
            await RecoverAsync(_startPosition);
            return;
        }
        AppLog.Warn("player", $"Échec au démarrage ({_plan?.Method.Label()}) : {reason}");
        if (_transcodeTried || _plan?.Method == PlayMethod.Transcode)
        {
            ShowError(L.T("Le lecteur n’a pas pu lire ce fichier."), reason);
            return;
        }
        _transcodeTried = true;
        if (_plan != null) _ = AppServices.Playback!.ReportStoppedAsync(_plan, _startPosition, failed: true);
        _reported = false;
        await StartAsync(_item, _startPosition, forceTranscode: true);
    }

    private bool CanRecover() => _plan != null && PlaybackCut.CanRecover(_position, _recoveredAt);

    /// <summary>Rouvre le flux à <paramref name="position"/> après une coupure, en insistant un peu.</summary>
    private async Task RecoverAsync(TimeSpan position)
    {
        var generation = _loadGeneration;
        _recoveredAt = position;
        while (++_recoverAttempts <= MaxRecoverAttempts)
        {
            AppLog.Warn("player", $"Reprise automatique à {MediaFormat.Clock(position)} (essai {_recoverAttempts})");
            ShowPreparing(L.T("Reconnexion…"));
            if (_recoverAttempts > 1) await Task.Delay(TimeSpan.FromSeconds(_recoverAttempts));
            if (generation != _loadGeneration || _closing || _plan is not { } plan) return;
            if (plan.Method == PlayMethod.DirectPlay)
            {
                LoadStream(plan, position);
                return;
            }
            // Flux préparé par le serveur : l'ancien ne repart pas du bon endroit, il en faut un nouveau.
            try
            {
                var next = await AppServices.Playback!.PrepareAsync(plan.ItemId, position, plan.AudioIndex, plan.SubtitleIndex,
                    plan.Method == PlayMethod.Transcode, AppServices.Settings.EffectiveMaxBitrate, plan.MediaSourceId);
                if (generation != _loadGeneration || _closing) return;
                EndServerSession(plan, position);
                _plan = next;
                LoadStream(next, position);
                return;
            }
            catch (Exception e)
            {
                AppLog.Warn("player", $"Reprise impossible : {e.Message}");
            }
        }
        if (generation == _loadGeneration && !_closing) ShowError(L.T("La lecture s’est interrompue."), null);
    }

    /// <summary>« Réessayer » : tout repart de zéro, à la position atteinte.</summary>
    private void Retry()
    {
        var position = _started ? _position : _startPosition;
        EndServerSession(_plan, position);
        _plan = null;
        _transcodeTried = false;
        _recoveredAt = null;
        _recoverAttempts = 0;
        SyncVideo();
        _ = StartAsync(_item, position);
    }

    private async Task LoadExtrasAsync(MediaItem item, string? mediaSourceId, int generation)
    {
        var extras = await AppServices.Playback!.ExtrasAsync(item, AppServices.Media!, mediaSourceId);
        // Titre changé entre-temps (épisode suivant/précédent) : chapitres et segments de l'ancien ignorés.
        if (generation != _loadGeneration || _closing) return;
        // Sans connexion, le serveur ne dit pas quels épisodes encadrent celui-ci : ceux téléchargés enchaînent.
        if (item.Kind == MediaKind.Episode && _plan is { StreamUrl.IsFile: true })
        {
            if (extras.NextEpisode is null)
                extras = extras with { NextEpisode = AppServices.Downloads.NextDownloaded(item) };
            if (extras.PreviousEpisode is null)
                extras = extras with { PreviousEpisode = AppServices.Downloads.PreviousDownloaded(item) };
        }
        _extras = extras;
        UpdateEpisodeButtons();
        AppLog.Info("extras", $"{_extras.Chapters.Count} chapitres, {_extras.Segments.Count} segments, vignettes {(_extras.Trickplay is { } t ? $"{t.Width} px" : "aucune")}" +
                              (_extras.PreviousEpisode is { } p ? $", précédent : « {p.Name} »" : "") +
                              (_extras.NextEpisode is { } n ? $", suivant : « {n.Name} »" : ""));
    }

    private static string EpisodeShortTitle(MediaItem episode) =>
        string.Join(" · ", new[] { episode.EpisodeLabel, episode.Name }.Where(s => !string.IsNullOrEmpty(s)));

    private void UpdateEpisodeButtons()
    {
        var show = !_floating && _sync is null && (_extras.PreviousEpisode != null || _extras.NextEpisode != null);
        PreviousEpisodeButton.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        NextEpisodeButton.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        PreviousEpisodeButton.IsEnabled = _extras.PreviousEpisode != null;
        NextEpisodeButton.IsEnabled = _extras.NextEpisode != null;
        var prevTip = _extras.PreviousEpisode is { } prev
            ? L.F("Épisode précédent · {0} (Maj+P)", EpisodeShortTitle(prev))
            : L.T("Épisode précédent (Maj+P)");
        var nextTip = _extras.NextEpisode is { } next
            ? L.F("Épisode suivant · {0} (N)", EpisodeShortTitle(next))
            : L.T("Épisode suivant (N)");
        ToolTipService.SetToolTip(PreviousEpisodeButton, prevTip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(PreviousEpisodeButton, prevTip);
        ToolTipService.SetToolTip(NextEpisodeButton, nextTip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(NextEpisodeButton, nextTip);
    }

    private async Task SwitchEpisodeAsync(MediaItem target)
    {
        if (_closing || _sync != null) return;
        SaveLocalPosition();
        // Fin de l'épisode signalée sans l'attendre (et une seule fois, même après deux clics).
        var previous = _plan;
        _plan = null;
        EndServerSession(previous, _position);
        _recoveredAt = null;
        _recoverAttempts = 0;
        _extras = PlaybackExtras.Empty;
        _autoSkipped.Clear();
        _upNextDismissed = false;
        _transcodeTried = false;
        UpNext.Visibility = Visibility.Collapsed;
        SkipButton.Visibility = Visibility.Collapsed;
        UpdateEpisodeButtons();
        SyncFloatingOverlayVisibility();
        PreparingTitle.Text = target.Kind == MediaKind.Episode ? $"{target.SeriesName} · {target.EpisodeLabel}" : target.Name;
        _startPosition = target.ResumePosition;
        _item = target;
        _mediaSourceId = null;
        await StartAsync(target, target.ResumePosition);
    }

    // ------------------------------------------------------------ Position, segments, épisode suivant

    private void OnPosition(TimeSpan position)
    {
        // Pendant un saut en attente de relance, on garde la position visée affichée dans la barre.
        if (_pendingSeek != null) return;
        _position = position;
        if (!_scrubbing) UpdateTimes();
        var prevSkip = SkipButton.Visibility;
        var prevUpNext = UpNext.Visibility;
        var segment = _extras.SkippableAt(position);
        if (segment != null && _sync is null && AppServices.Settings.AutoSkipSegments && _autoSkipped.Add(segment))
        {
            AppLog.Info("player", $"Segment passé automatiquement : {segment.Type}");
            SeekTo(segment.End);
            segment = null;
        }
        if (segment != null)
        {
            SkipButton.Content = segment.SkipLabel;
            SkipButton.Tag = segment;
            SkipButton.Visibility = Visibility.Visible;
        }
        else
        {
            SkipButton.Visibility = Visibility.Collapsed;
        }
        var upNextAt = _extras.UpNextAt(_duration);
        var showUpNext = upNextAt != null && position >= upNextAt && !_upNextDismissed && _extras.NextEpisode != null && !_floating;
        if (showUpNext && UpNext.Visibility != Visibility.Visible)
            UpNextTitle.Text = $"{_extras.NextEpisode!.EpisodeLabel} · {_extras.NextEpisode.Name}";
        UpNext.Visibility = showUpNext ? Visibility.Visible : Visibility.Collapsed;
        if (showUpNext) SkipButton.Visibility = Visibility.Collapsed;
        if (SkipButton.Visibility != prevSkip || UpNext.Visibility != prevUpNext) SyncFloatingOverlayVisibility();
        var chapter = _extras.ChapterAt(position)?.Name ?? "";
        if (chapter != _lastChapter)
        {
            _lastChapter = chapter;
            ChapterText.Text = chapter;
        }
    }

    private void UpdateTimes(bool force = false)
    {
        if (_started)
        {
            var sec = (long)_position.TotalSeconds;
            if (sec % 5 == 0 && sec != _lastSmtcSecond)
            {
                _lastSmtcSecond = sec;
                MediaSession.UpdateTimeline(!_paused, _position, _duration);
            }
        }
        if (!force && !_overlayVisible && Controls.Opacity == 0) return;
        var width = Scrubber.ActualWidth;
        var total = _duration.TotalSeconds;
        PlayedBar.Width = total > 0 ? Math.Clamp(_position.TotalSeconds / total, 0, 1) * width : 0;
        BufferedBar.Width = total > 0 ? Math.Clamp(_buffered.TotalSeconds / total, 0, 1) * width : 0;
        var remaining = _duration > _position ? _duration - _position : TimeSpan.Zero;
        var posAndRemKey = ((long)_position.TotalSeconds << 32) ^ (uint)(long)remaining.TotalSeconds;
        if (force || posAndRemKey != _lastClockPosRem)
        {
            _lastClockPosRem = posAndRemKey;
            PositionText.Text = MediaFormat.Clock(_position);
            RemainingText.Text = $"-{MediaFormat.Clock(remaining)}";
        }
        if (_duration > TimeSpan.Zero)
        {
            var endsAt = DateTime.Now.Add(remaining);
            var endsMinute = endsAt.Ticks / TimeSpan.TicksPerMinute;
            if (force || endsMinute != _lastEndsMinute)
            {
                _lastEndsMinute = endsMinute;
                EndsAtText.Text = L.F("Fin à {0:HH:mm}", endsAt);
            }
        }
        else if (_lastEndsMinute != -1 || force)
        {
            _lastEndsMinute = -1;
            EndsAtText.Text = "";
        }
    }

    // ------------------------------------------------------------ Commandes

    private void WireControls()
    {
        CloseButton.Click += (_, _) => RequestClose();
        ErrorRetry.Click += (_, _) => Retry();
        ErrorClose.Click += (_, _) => RequestClose();
        InfoButton.Click += (_, _) => ToggleStats(!_stats);
        PlayButton.Click += (_, _) => TogglePlay();
        BackButton.Click += (_, _) => SeekBy(-10);
        ForwardButton.Click += (_, _) => SeekBy(10);
        PreviousEpisodeButton.Click += (_, _) =>
        {
            if (_extras.PreviousEpisode is { } prev) _ = SwitchEpisodeAsync(prev);
        };
        NextEpisodeButton.Click += (_, _) =>
        {
            if (_extras.NextEpisode is { } next) _ = SwitchEpisodeAsync(next);
        };
        FullscreenButton.Click += (_, _) => ToggleFullscreen();
        FloatingButton.Click += (_, _) => ToggleFloating();
        SkipButton.Click += (_, _) =>
        {
            if (SkipButton.Tag is MediaSegment s) UserSeek(s.End);
        };
        UpNextPlay.Click += (_, _) =>
        {
            if (_extras.NextEpisode is { } next) _ = SwitchEpisodeAsync(next);
        };
        UpNextDismiss.Click += (_, _) =>
        {
            _upNextDismissed = true;
            UpNext.Visibility = Visibility.Collapsed;
            SyncFloatingOverlayVisibility();
        };
        VolumeButton.Click += (_, _) => ShowVolume();
        UpdateVolumeIcon();
        AudioButton.Click += (_, _) => ShowTrackMenu(AudioButton, TrackType.Audio);
        SubtitlesButton.Click += (_, _) => ShowTrackMenu(SubtitlesButton, TrackType.Subtitle);
        SettingsButton.Click += (_, _) => ShowSettingsMenu();

        // Surface : clic = lecture/pause, double-clic = plein écran, molette = volume.
        Surface.Tapped += (_, _) => TogglePlay();
        Surface.DoubleTapped += (_, _) => ToggleFullscreen();
        // Seul un vrai déplacement compte : WinUI signale aussi des « mouvements » immobiles
        // (changement d'élément sous le curseur, fondu des commandes) qui retardaient leur masquage.
        Root.PointerMoved += (_, e) =>
        {
            var p = e.GetCurrentPoint(Root).Position;
            if (Math.Abs(p.X - _lastPointer.X) < 3 && Math.Abs(p.Y - _lastPointer.Y) < 3) return;
            _lastPointer = p;
            ShowControls(autoHide: true);
        };
        Root.PointerWheelChanged += (_, e) =>
        {
            ChangeVolume(e.GetCurrentPoint(Root).Properties.MouseWheelDelta > 0 ? 0.05 : -0.05);
            e.Handled = true;
        };
        // Avant les boutons : Espace ne « clique » pas le bouton focalisé, les flèches ne passent pas d'un bouton à l'autre.
        Root.PreviewKeyDown += OnKey;
        Root.Loaded += (_, _) => Root.Focus(FocusState.Programmatic);
        Root.IsTabStop = true;

        // Barre de progression : clic ou glisser pour chercher, temps au survol.
        Scrubber.PointerPressed += (_, e) =>
        {
            _scrubbing = true;
            Scrubber.CapturePointer(e.Pointer);
            Scrub(e.GetCurrentPoint(Scrubber).Position.X);
        };
        Scrubber.PointerMoved += (_, e) =>
        {
            var x = e.GetCurrentPoint(Scrubber).Position.X;
            ShowHover(x);
            if (_scrubbing) Scrub(x);
        };
        Scrubber.PointerReleased += (_, e) =>
        {
            if (!_scrubbing) return;
            _scrubbing = false;
            Scrubber.ReleasePointerCapture(e.Pointer);
            UserSeek(At(e.GetCurrentPoint(Scrubber).Position.X));
        };
        Scrubber.PointerExited += (_, _) => HoverLabel.Visibility = Visibility.Collapsed;
        Scrubber.SizeChanged += (_, _) => UpdateTimes();
    }

    private TimeSpan At(double x) =>
        TimeSpan.FromSeconds(Math.Clamp(x / Math.Max(1, Scrubber.ActualWidth), 0, 1) * _duration.TotalSeconds);

    private void Scrub(double x)
    {
        var target = At(x);
        PlayedBar.Width = Math.Clamp(x, 0, Scrubber.ActualWidth);
        PositionText.Text = MediaFormat.Clock(target);
    }

    private readonly Microsoft.UI.Xaml.Media.TranslateTransform _hoverShift = new();
    private string? _lastHoverText;
    private bool _lastHoverPreviewVisible;
    private double _lastHoverDesiredWidth;

    private void ShowHover(double x)
    {
        HoverLabel.RenderTransform = _hoverShift;
        if (_duration <= TimeSpan.Zero) return;
        var at = At(x);
        var chapter = _extras.ChapterAt(at);
        var text = chapter is null ? MediaFormat.Clock(at) : $"{MediaFormat.Clock(at)} · {chapter.Name}";
        if (text != _lastHoverText)
        {
            _lastHoverText = text;
            HoverText.Text = text;
            _lastHoverDesiredWidth = 0;
        }
        ShowPreview(at);
        var previewVisible = HoverPreview.Visibility == Visibility.Visible;
        if (HoverLabel.Visibility != Visibility.Visible || previewVisible != _lastHoverPreviewVisible || _lastHoverDesiredWidth <= 0)
        {
            _lastHoverPreviewVisible = previewVisible;
            HoverLabel.Visibility = Visibility.Visible;
            HoverLabel.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            _lastHoverDesiredWidth = HoverLabel.DesiredSize.Width;
        }
        // Déplacement par translation : une marge gauche changeante faisait recalculer la mise en page de la
        // barre, et l'étiquette restait en retard sur le curseur dans la moitié droite.
        _hoverShift.X = Math.Clamp(x - _lastHoverDesiredWidth / 2, 0, Math.Max(0, Scrubber.ActualWidth - _lastHoverDesiredWidth));
    }

    private double PreviewWidth => _floating ? 150 : 240;

    /// <summary>Planches déjà chargées (trois au plus : chacune occupe plusieurs dizaines de Mo une fois décodée).</summary>
    private readonly Dictionary<(string MediaSourceId, int Sheet), Task<Microsoft.UI.Xaml.Media.Imaging.BitmapImage?>> _sheets = [];
    private readonly Microsoft.UI.Xaml.Media.TranslateTransform _previewShift = new();
    private readonly Microsoft.UI.Xaml.Media.RectangleGeometry _previewClip = new();
    private (string MediaSourceId, int Sheet) _previewSheet;
    private (int Sheet, int Column, int Row) _lastPreviewTile = (-1, -1, -1);
    private double _lastPreviewWidth;
    private TrickplayManifest? _lastPreviewManifest;

    private void ShowPreview(TimeSpan at)
    {
        if (_extras.Trickplay is not { } t || _plan is not { } plan)
        {
            HoverPreview.Visibility = Visibility.Collapsed;
            _lastPreviewTile = (-1, -1, -1);
            return;
        }
        var tile = t.TileAt(at);
        var pw = PreviewWidth;
        var height = pw * t.Height / t.Width;
        if (_lastPreviewManifest != t || Math.Abs(_lastPreviewWidth - pw) > 0.1)
        {
            _lastPreviewManifest = t;
            _lastPreviewWidth = pw;
            _lastHoverDesiredWidth = 0;
            HoverPreview.Width = pw;
            HoverPreview.Height = height;
            _previewClip.Rect = new Windows.Foundation.Rect(0, 0, pw, height);
            HoverPreview.Clip = _previewClip;
            HoverImage.Width = pw * t.TileWidth;
            HoverImage.Height = height * t.TileHeight;
            HoverImage.RenderTransform = _previewShift;
        }
        if (tile != _lastPreviewTile)
        {
            _lastPreviewTile = tile;
            _previewShift.X = -tile.Column * pw;
            _previewShift.Y = -tile.Row * height;
        }
        HoverPreview.Visibility = Visibility.Visible;
        var key = (plan.MediaSourceId, tile.Sheet);
        if (_previewSheet == key) return;
        _previewSheet = key;
        HoverImage.Source = null;
        _ = ShowSheetAsync(key, t, plan);
    }

    private async Task ShowSheetAsync((string MediaSourceId, int Sheet) key, TrickplayManifest t, PlaybackPlan plan)
    {
        if (!_sheets.TryGetValue(key, out var sheet))
        {
            if (_sheets.Count >= 3) _sheets.Clear();
            _sheets[key] = sheet = LoadSheetAsync(key, t, plan);
        }
        var image = await sheet;
        if (image is null) _sheets.Remove(key);
        // Le curseur a pu changer de planche entre-temps.
        if (_previewSheet != key) return;
        if (image is null) HoverPreview.Visibility = Visibility.Collapsed;
        else HoverImage.Source = image;
    }

    private static async Task<Microsoft.UI.Xaml.Media.Imaging.BitmapImage?> LoadSheetAsync((string MediaSourceId, int Sheet) key, TrickplayManifest t, PlaybackPlan plan)
    {
        try
        {
            var bytes = await AppServices.Playback!.TrickplaySheetAsync(plan.ItemId, key.MediaSourceId, t.Width, key.Sheet);
            using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            await stream.WriteAsync(System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(bytes));
            stream.Seek(0);
            var image = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage();
            await image.SetSourceAsync(stream);
            return image;
        }
        catch (Exception e)
        {
            AppLog.Debug("extras", $"Vignettes indisponibles (planche {key.Sheet}) : {e.Message}");
            return null;
        }
    }

    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        var ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (ctrl) return;
        // Espace / Entrée laissés aux contrôles interactifs focalisés (bouton, curseur, saisie, liste).
        if (e.Key is VirtualKey.Space or VirtualKey.Enter && Content?.XamlRoot is { } root &&
            FocusManager.GetFocusedElement(root) is ButtonBase or Slider or TextBox or SelectorItem or MenuFlyoutItemBase)
            return;
        switch (e.Key)
        {
            case VirtualKey.Space or VirtualKey.K:
                TogglePlay();
                break;
            case VirtualKey.Left or VirtualKey.J:
                SeekBy(Shift ? -60 : -10);
                break;
            case VirtualKey.Right or VirtualKey.L:
                SeekBy(Shift ? 60 : 10);
                break;
            case VirtualKey.PageUp:
                SeekBy(300);
                break;
            case VirtualKey.PageDown:
                SeekBy(-300);
                break;
            case VirtualKey.Home:
                UserSeek(TimeSpan.Zero);
                break;
            case >= VirtualKey.Number0 and <= VirtualKey.Number9 when _duration > TimeSpan.Zero:
                UserSeek(_duration * ((e.Key - VirtualKey.Number0) / 10.0));
                break;
            case >= VirtualKey.NumberPad0 and <= VirtualKey.NumberPad9 when _duration > TimeSpan.Zero:
                UserSeek(_duration * ((e.Key - VirtualKey.NumberPad0) / 10.0));
                break;
            case VirtualKey.N when _sync is null && _extras.NextEpisode is { } nextEpisode:
                _ = SwitchEpisodeAsync(nextEpisode);
                break;
            case VirtualKey.C:
                ShowTrackMenu(SubtitlesButton, TrackType.Subtitle);
                break;
            case VirtualKey.A:
                ShowTrackMenu(AudioButton, TrackType.Audio);
                break;
            case (VirtualKey)188: // « , » / « < » : plus lent
                SetSpeed(_speed - 0.25);
                break;
            case (VirtualKey)190: // « . » / « > » : plus rapide
                SetSpeed(_speed + 0.25);
                break;
            case VirtualKey.Back:
                SetSpeed(1);
                break;
            case VirtualKey.Up:
                ChangeVolume(0.05);
                break;
            case VirtualKey.Down:
                ChangeVolume(-0.05);
                break;
            case VirtualKey.M:
                ToggleMute();
                break;
            case VirtualKey.F or VirtualKey.F11:
                ToggleFullscreen();
                break;
            case VirtualKey.P when Shift && _sync is null && _extras.PreviousEpisode is { } previousEpisode:
                _ = SwitchEpisodeAsync(previousEpisode);
                break;
            case VirtualKey.P:
                ToggleFloating();
                break;
            case VirtualKey.Escape:
                if (_fullscreen) ToggleFullscreen();
                else if (_floating) ToggleFloating();
                else RequestClose();
                break;
            case VirtualKey.I:
                ToggleStats(!_stats);
                break;
            case VirtualKey.S when SkipButton.Visibility == Visibility.Visible && SkipButton.Tag is MediaSegment s:
                UserSeek(s.End);
                break;
            default:
                return;
        }
        e.Handled = true;
        ShowControls(autoHide: true);
    }

    private static bool Shift => InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    /// <summary>Vitesse de lecture (0,25× à 3×), affichée brièvement.</summary>
    private void SetSpeed(double speed)
    {
        _speed = Math.Clamp(Math.Round(speed * 4) / 4, 0.25, 3);
        _mpv?.SetSpeed(_speed);
        // Indicateur de niveau réutilisé : icône chronomètre, barre = vitesse (3× = pleine).
        LevelIcon.Glyph = "";
        LevelBar.Value = _speed / 3 * 100;
        Level.Opacity = 1;
        SetOverlayVisible(true);
        _levelTimer.Stop();
        _levelTimer.Start();
        AppLog.Info("player", $"Vitesse {_speed}×");
    }

    private void TogglePlay()
    {
        if (_mpv is null) return;
        if (_sync != null)
        {
            _ = _paused ? _sync.RequestUnpauseAsync() : _sync.RequestPauseAsync();
            return;
        }
        if (_paused) _mpv.Play();
        else _mpv.Pause();
    }

    private void SeekBy(int seconds)
    {
        if (_mpv is null) return;
        var target = (_pendingSeek ?? _position) + TimeSpan.FromSeconds(seconds);
        UserSeek(target < TimeSpan.Zero ? TimeSpan.Zero : target);
        ShowControls(autoHide: true);
    }

    /// <summary>Saut demandé par l'utilisateur : direct, ou demandé au groupe en soirée.</summary>
    private void UserSeek(TimeSpan target)
    {
        if (_sync != null) _ = _sync.RequestSeekAsync(target);
        else SeekTo(target);
    }

    /// <summary>
    /// Saut à <paramref name="target"/> : direct si le flux est navigable, sinon relance du flux
    /// serveur à cette position (regroupée après 400 ms en cas de sauts rapprochés).
    /// </summary>
    private void SeekTo(TimeSpan target)
    {
        if (_mpv is null) return;
        if (target < TimeSpan.Zero) target = TimeSpan.Zero;
        if (_plan is { Method: not PlayMethod.DirectPlay } && _mpv.Get("seekable") != "yes")
        {
            _pendingSeek = target;
            _position = target;
            UpdateTimes();
            // Annule une éventuelle relance réseau déjà en cours : seule la dernière position compte.
            _streamGeneration++;
            _seekWaiting = true;
            _seekTimer.Stop();
            _seekTimer.Start();
            return;
        }
        _seekWaiting = false;
        _seekTimer.Stop();
        _pendingSeek = null;
        _mpv.Seek(target);
    }

    // ------------------------------------------------------------ Soirée

    private SyncPlayPlayback? _sync;
    private PartyStart? _party;
    private readonly DispatcherQueueTimer _syncTimer;

    private void SetupParty(PartyStart party)
    {
        _party = party;
        if (WatchParty.Client is not { } client) return;
        if (_sync is null) _sync = new SyncPlayPlayback(new MpvTarget(this), new WatchParty.Requests(client), client.Time, party.PlaylistItemId);
        else _sync.ChangeItem(party.PlaylistItemId);
        UpdatePartyBadge();
        UpdateEpisodeButtons();
    }

    /// <summary>La soirée lance un autre titre alors que le lecteur est ouvert.</summary>
    public void JoinParty(MediaItem item, PartyStart party)
    {
        _syncTimer.Stop();
        // Lecture en cours close proprement : position enregistrée, transcodage arrêté.
        SaveLocalPosition();
        var previous = _plan;
        _plan = null;
        EndServerSession(previous, _position);
        _extras = PlaybackExtras.Empty;
        _recoveredAt = null;
        _recoverAttempts = 0;
        SetupParty(party);
        _startPosition = party.Start;
        _transcodeTried = false;
        _reported = false;
        _upNextDismissed = false;
        _autoSkipped.Clear();
        UpNext.Visibility = Visibility.Collapsed;
        SkipButton.Visibility = Visibility.Collapsed;
        PreparingTitle.Text = item.Kind == MediaKind.Episode ? $"{item.SeriesName} · {item.EpisodeLabel}" : item.Name;
        _mediaSourceId = null;
        _ = StartAsync(item, party.Start);
    }

    private bool _stoppedByParty;

    private void OnPartyCommand(SyncCommand command)
    {
        if (_sync is null || _closing) return;
        if (command.Kind == SyncCommandKind.Stop && command.PlaylistItemId is "" or "00000000000000000000000000000000") return;
        if (command.Kind == SyncCommandKind.Stop)
        {
            _stoppedByParty = true;
            RequestClose();
            return;
        }
        _sync.Apply(command);
        UpdatePartyBadge();
        if (command.Kind is SyncCommandKind.Pause or SyncCommandKind.Seek) ShowControls(autoHide: false);
    }

    private void OnPartyState(GroupState state)
    {
        _sync?.OnGroupState(state);
        UpdatePartyBadge();
    }

    private void UpdatePartyBadge()
    {
        if (_closing) return;
        var group = WatchParty.Group;
        if (_sync is null || group is null)
        {
            PartyBadge.Visibility = Visibility.Collapsed;
            return;
        }
        PartyBadge.Visibility = Visibility.Visible;
        PartyText.Text = _sync.Waiting && group.State == GroupState.Waiting
            ? L.F("{0} · en attente des autres…", group.Name)
            : L.F("{0} · {1}", group.Name, L.Count(group.Participants.Count, "{0} participant", "{0} participants"));
        ToolTipService.SetToolTip(PartyBadge, string.Join(", ", group.Participants));
    }

    /// <summary>mpv vu par la synchronisation de soirée.</summary>
    private sealed class MpvTarget(PlayerWindow w) : ISyncTarget
    {
        public TimeSpan Position => w._pendingSeek ?? w._mpv?.Position ?? w._position;
        public bool Paused => w._paused;
        public void Play() => w._mpv?.Play();
        public void Pause() => w._mpv?.Pause();
        public void Seek(TimeSpan position) => w.SeekTo(position);
        public void SetSpeed(double speed) => w._mpv?.SetSpeed(speed);
    }

    private bool _muted;

    private void ChangeVolume(double delta, bool flash = true)
    {
        var s = AppServices.Settings;
        s.Volume = Math.Clamp(s.Volume + delta, 0, 1);
        _mpv?.SetVolume(s.Volume);
        if (_muted && delta > 0) ToggleMute(flash);
        if (flash) FlashLevel(s.Volume);
        UpdateVolumeIcon();
        _volumeDirty = true;
        _volumeSaveTimer.Stop();
        _volumeSaveTimer.Start();
    }

    /// <summary>Icône du bouton volume : coupé, faible, moyen, fort.</summary>
    private void UpdateVolumeIcon()
    {
        var v = _muted ? 0 : AppServices.Settings.Volume;
        VolumeIcon.Glyph = v <= 0 ? "" : v < 0.34 ? "" : v < 0.67 ? "" : "";
    }

    /// <summary>Bouton volume : curseur 0–100 et coupure du son, dans une petite bulle.</summary>
    private void ShowVolume()
    {
        var slider = new Slider
        {
            Minimum = 0, Maximum = 100, StepFrequency = 1, Width = 200, VerticalAlignment = VerticalAlignment.Center,
            Value = Math.Round(AppServices.Settings.Volume * 100),
        };
        var mute = new Button
        {
            Style = OptiFin.App.Controls.Ui.StyleOf("OFIconButton"), Width = 36, Height = 36, Background = OptiFin.App.Controls.Ui.TransparentBrush,
            Content = new FontIcon { Glyph = _muted ? "" : "", FontSize = 15 },
        };
        var muteTip = L.T("Couper le son (M)");
        ToolTipService.SetToolTip(mute, muteTip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(mute, muteTip);
        var value = new TextBlock { Width = 34, TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center, FontSize = 13, Text = $"{slider.Value:0}" };
        slider.ValueChanged += (_, e) =>
        {
            value.Text = $"{e.NewValue:0}";
            ChangeVolume(e.NewValue / 100 - AppServices.Settings.Volume, flash: false);
        };
        mute.Click += (_, _) =>
        {
            ToggleMute(flash: false);
            ((FontIcon)mute.Content).Glyph = _muted ? "" : "";
        };
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(4, 0, 4, 0) };
        panel.Children.Add(mute);
        panel.Children.Add(slider);
        panel.Children.Add(value);
        var flyout = new Flyout { Content = panel, Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        flyout.Closed += (_, _) => ScheduleHide();
        ShowControls(autoHide: false);
        flyout.ShowAt(VolumeButton);
    }

    private void ToggleMute(bool flash = true)
    {
        _muted = !_muted;
        _mpv?.SetMute(_muted);
        if (flash) FlashLevel(_muted ? 0 : AppServices.Settings.Volume);
        UpdateVolumeIcon();
    }

    private void FlashLevel(double value)
    {
        LevelIcon.Glyph = value <= 0 ? "" : "";
        LevelBar.Value = value * 100;
        Level.Opacity = 1;
        SetOverlayVisible(true);
        _levelTimer.Stop();
        _levelTimer.Start();
    }

    /// <summary>État de la fenêtre avant le plein écran (agrandie ou non, et sa place), rétabli en sortie.</summary>
    private bool _maximizedBeforeFullscreen;
    private Windows.Graphics.RectInt32 _boundsBeforeFullscreen;
    private bool _fullscreen;
    private nint _styleBeforeFullscreen;

    /// <summary>Haut des commandes décalé des boutons de Windows (réduire, agrandir, fermer), absents en plein écran.</summary>
    private void UpdateTitleInset()
    {
        if (Root.XamlRoot is not { } root) return;
        var inset = _fullscreen ? 0 : AppWindow.TitleBar.RightInset / root.RasterizationScale;
        TopBar.Padding = new Thickness(20, 16, 20 + inset, 0);
    }

    /// <summary>Outil de développement : bascule plein écran.</summary>
    internal void DevToggleFullscreen() => ToggleFullscreen();

    /// <summary>
    /// Plein écran « à la main » : fenêtre sans bordure qui couvre tout l'écran (Windows masque alors
    /// la barre des tâches tant qu'elle est active). Pas le présentateur plein écran de WinUI : il
    /// interdit le style « fenêtre d'appli », et le lecteur disparaissait de la barre des tâches et
    /// d'Alt+Tab (touche Windows en plein film : aucun moyen d'y revenir).
    /// </summary>
    private void ToggleFullscreen()
    {
        if (_floating) ToggleFloating();
        if (OptiFin.App.Controls.Ui.Overlapped(AppWindow) is not { } p)
        {
            AppLog.Warn("player", $"Plein écran impossible : présentateur {AppWindow.Presenter?.Kind}");
            return;
        }
        var full = _fullscreen;
        if (!full)
        {
            _maximizedBeforeFullscreen = p.State == OverlappedPresenterState.Maximized;
            if (_maximizedBeforeFullscreen) p.Restore();
            _boundsBeforeFullscreen = new Windows.Graphics.RectInt32(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
            // Sans cadre ni barre de titre (styles Win32, rétablis à la sortie) : rien autour de l'image,
            // ni bord blanc ni bordure de redimensionnement ; boutons de Windows et zone de déplacement retirés.
            _styleBeforeFullscreen = Win32.GetWindowLongPtr(_hwnd, Win32.GWL_STYLE);
            Win32.SetWindowLongPtr(_hwnd, Win32.GWL_STYLE, _styleBeforeFullscreen & ~(nint)(Win32.WS_CAPTION | Win32.WS_THICKFRAME));
            AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Collapsed;
            DragArea.Visibility = Visibility.Collapsed;
            Win32.SetBorderColor(_hwnd, Win32.DWMWA_COLOR_NONE);
            var screen = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).OuterBounds;
            Win32.SetWindowPos(_hwnd, 0, screen.X, screen.Y, screen.Width, screen.Height, Win32.SWP_NOZORDER | Win32.SWP_FRAMECHANGED);
        }
        else
        {
            Win32.SetWindowLongPtr(_hwnd, Win32.GWL_STYLE, _styleBeforeFullscreen);
            AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
            DragArea.Visibility = Visibility.Visible;
            Win32.SetBorderColor(_hwnd, Win32.DWMWA_COLOR_DEFAULT);
            var b = _boundsBeforeFullscreen;
            Win32.SetWindowPos(_hwnd, 0, b.X, b.Y, b.Width, b.Height, Win32.SWP_NOZORDER | Win32.SWP_FRAMECHANGED);
            // Retour à l'état d'avant : agrandie si elle l'était (et non une petite fenêtre).
            if (_maximizedBeforeFullscreen) p.Maximize();
        }
        _fullscreen = !full;
        UpdateTitleInset();
        EnsureTaskbarButton();
        FullscreenIcon.Glyph = full ? "" : "";
        SyncVideo();
    }

    private const double FloatingWidth = 480;
    private bool _floating;
    private bool _maximizedBeforeFloating;
    private Windows.Graphics.RectInt32 _boundsBeforeFloating;

    /// <summary>Outil de développement : bascule fenêtre flottante, et état réel relevé dans les journaux.</summary>
    internal void DevToggleFloating()
    {
        ToggleFloating();
        AppLog.Info("dev", $"Flottante={_floating} : {AppWindow.Size.Width}×{AppWindow.Size.Height} en {AppWindow.Position.X},{AppWindow.Position.Y}, " +
                           $"commandes au premier plan={OptiFin.App.Controls.Ui.Overlapped(AppWindow)?.IsAlwaysOnTop}, vidéo au premier plan={_video.IsTopmost}");
    }

    /// <summary>
    /// Petite fenêtre en bas à droite, au-dessus des autres applis, pour regarder en faisant autre chose.
    /// La vidéo et les commandes sont deux fenêtres : toutes deux passent au premier plan.
    /// </summary>
    private void ToggleFloating()
    {
        if (OptiFin.App.Controls.Ui.Overlapped(AppWindow) is not { } p) return;
        if (_fullscreen) ToggleFullscreen();
        var floating = !_floating;
        if (floating)
        {
            _maximizedBeforeFloating = p.State == OverlappedPresenterState.Maximized;
            if (_maximizedBeforeFloating) p.Restore();
            _boundsBeforeFloating = new Windows.Graphics.RectInt32(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
            var scale = Root.XamlRoot?.RasterizationScale ?? 1;
            var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
            // Proportions de l'image quand elles sont connues : pas de bandes noires autour.
            var aspect = _mpv?.GetDouble("dwidth") is > 0 and var w && _mpv.GetDouble("dheight") is > 0 and var h ? Math.Clamp(w / h, 1.2, 2.4) : 16.0 / 9;
            var width = (int)(FloatingWidth * scale);
            var height = (int)(width / aspect);
            var margin = (int)(16 * scale);
            AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(work.X + work.Width - width - margin, work.Y + work.Height - height - margin, width, height));
        }
        else
        {
            AppWindow.MoveAndResize(_boundsBeforeFloating);
            if (_maximizedBeforeFloating) p.Maximize();
        }
        _floating = floating;
        p.IsAlwaysOnTop = floating;
        _video.SetTopmost(floating);
        // Peu de place : la barre de lecture et l'essentiel, le reste au retour à la taille normale.
        var extra = floating ? Visibility.Collapsed : Visibility.Visible;
        foreach (var element in new FrameworkElement[]
        {
            BackButton, ForwardButton, VolumeButton, AudioButton, SubtitlesButton, SettingsButton, InfoButton,
            PositionText, RemainingText, ChapterText, EndsAtText, SubtitleText,
        })
            element.Visibility = extra;
        PlayButton.Width = PlayButton.Height = floating ? 56 : 88;
        PlayIcon.FontSize = floating ? 30 : 48;
        SkipButton.Margin = floating ? new Thickness(0, 0, 12, 60) : new Thickness(0, 0, 32, 120);
        TitleText.FontSize = floating ? 13 : 17;
        var floatingTip = floating ? L.T("Taille normale (P)") : L.T("Fenêtre flottante (P)");
        ToolTipService.SetToolTip(FloatingButton, floatingTip);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(FloatingButton, floatingTip);
        UpNext.Visibility = floating ? Visibility.Collapsed : UpNext.Visibility;
        UpdateEpisodeButtons();
        if (_stats && floating) ToggleStats(false);
        UpdateTitleInset();
        EnsureTaskbarButton();
        SyncVideo();
        AppLog.Info("player", floating ? "Fenêtre flottante" : "Fin de la fenêtre flottante");
    }

    private bool _overlayVisible = true;
    private bool _active = true;
    private double _speed = 1;
    private readonly DispatcherQueueTimer _overlayTimer;
    private readonly DispatcherQueueTimer _cursorTimer;
    private readonly DispatcherQueueTimer _statsTimer;
    private bool _stats;
    private bool _leaving;
    private Windows.Foundation.Point _lastPointer = new(-100, -100);

    private Win32.Point _cursorWhenCloaked;

    private void SetOverlayVisible(bool visible)
    {
        if (_overlayVisible == visible) return;
        _overlayVisible = visible;
        Win32.Cloak(_hwnd, !visible);
        if (visible)
        {
            _cursorTimer.Stop();
        }
        else
        {
            // Voilée, la fenêtre ne voit plus la souris (elle passe sur la vidéo) : on surveille le curseur.
            Win32.GetCursorPos(out _cursorWhenCloaked);
            _cursorTimer.Start();
        }
    }

    private void SyncFloatingOverlayVisibility()
    {
        if (HasFloatingOverlay)
        {
            SetOverlayVisible(true);
            return;
        }
        if (_active && Controls.Opacity == 0)
        {
            _overlayTimer.Stop();
            _overlayTimer.Start();
        }
    }

    private void ShowControls(bool autoHide)
    {
        if (!_overlayVisible) SetOverlayVisible(true);
        Controls.Opacity = 1;
        Controls.IsHitTestVisible = true;
        UpdateTimes(force: true);
        Win32.SetCursorHidden(false);
        if (autoHide) ScheduleHide();
        else _hideTimer.Stop();
    }

    private void ScheduleHide()
    {
        _hideTimer.Stop();
        if (!_paused && _started) _hideTimer.Start();
    }

    private void HideControls()
    {
        if (_paused || !_started || _scrubbing) return;
        Controls.Opacity = 0;
        Controls.IsHitTestVisible = false;
        Win32.SetCursorHidden(true);
        // Après le fondu des commandes.
        if (!HasFloatingOverlay)
        {
            _overlayTimer.Stop();
            _overlayTimer.Start();
        }
    }

    // ------------------------------------------------------------ Menus

    private void ShowTrackMenu(FrameworkElement anchor, TrackType type)
    {
        if (_plan is not { } plan) return;
        var menu = new MenuFlyout();
        var tracks = type == TrackType.Audio ? plan.AudioTracks : plan.SubtitleTracks;
        var current = type == TrackType.Audio ? plan.AudioIndex : plan.SubtitleIndex;
        if (type == TrackType.Subtitle)
        {
            var none = new ToggleMenuFlyoutItem { Text = L.T("Désactivés"), IsChecked = current is null };
            none.Click += (_, _) => _ = SwitchTrackAsync(type, null);
            menu.Items.Add(none);
        }
        foreach (var t in tracks)
        {
            var label = t.IsForced ? L.F("{0} (forcés)", t.Label) : t.Label;
            var entry = new ToggleMenuFlyoutItem { Text = label, IsChecked = t.Index == current };
            entry.Click += (_, _) => _ = SwitchTrackAsync(type, t);
            menu.Items.Add(entry);
        }
        if (menu.Items.Count == 0) menu.Items.Add(new MenuFlyoutItem { Text = L.T("Aucune piste"), IsEnabled = false });
        menu.ShowAt(anchor);
        ShowControls(autoHide: false);
        menu.Closed += (_, _) => ScheduleHide();
    }

    /// <summary>Lecture directe : changement local par mpv. Transcodage : nouveau flux du serveur.</summary>
    private async Task SwitchTrackAsync(TrackType type, MediaTrack? track)
    {
        if (_plan is not { } plan || _mpv is null) return;
        var audio = type == TrackType.Audio ? track?.Index : plan.AudioIndex;
        var subtitle = type == TrackType.Subtitle ? track?.Index : plan.SubtitleIndex;
        var local = plan.Method == PlayMethod.DirectPlay
            ? track is null || !track.IsExternal || track.DeliveryUrl != null
            // Transcodage : un sous-titre texte livré à part se change sans relancer le transcodage,
            // sauf si l'actuel est incrusté dans l'image (il faut alors un flux sans lui).
            : type == TrackType.Subtitle && (track is null || track.DeliveryUrl != null) && plan.CurrentSubtitle is not { DeliveryUrl: null };
        if (local)
        {
            _plan = plan with { AudioIndex = audio, SubtitleIndex = subtitle };
            if (type == TrackType.Audio && track != null && plan.MpvId(track) is { } aid) _mpv.SelectAudio(aid);
            if (type == TrackType.Subtitle) await SelectSubtitleAsync(track);
            AppLog.Info("player", $"Piste {type} : {track?.Label ?? "aucune"}");
            return;
        }
        await ReloadStreamAsync(_position, audio, subtitle, L.T("Changement de piste…"), "Changement de piste impossible");
    }

    private Task ReloadAtPendingSeekAsync()
    {
        _seekWaiting = false;
        if (_pendingSeek is not { } target || _plan is not { } plan) return Task.CompletedTask;
        return ReloadStreamAsync(target, plan.AudioIndex, plan.SubtitleIndex,
            L.T("Le serveur prépare une version compatible…"), "Saut impossible");
    }

    /// <summary>
    /// Relance le flux du serveur à une position donnée (changement de piste en transcodage, ou
    /// saut quand le flux HLS n'est pas navigable par mpv).
    /// </summary>
    private async Task ReloadStreamAsync(TimeSpan position, int? audio, int? subtitle, string notice, string failureLabel)
    {
        if (_plan is not { } plan || _mpv is null) return;
        _seekWaiting = false;
        _seekTimer.Stop();
        _pendingSeek = position;
        var generation = _loadGeneration;
        var stream = ++_streamGeneration;
        ShowPreparing(notice);
        _reloadingCount++;
        try
        {
            var next = await AppServices.Playback!.PrepareAsync(plan.ItemId, position, audio, subtitle, plan.Method == PlayMethod.Transcode,
                AppServices.Settings.EffectiveMaxBitrate, plan.MediaSourceId);
            // Autre choix, autre saut ou autre titre entre-temps, ou lecteur fermé : celui-ci n'a plus lieu d'être.
            if (generation != _loadGeneration || stream != _streamGeneration || _closing) return;
            // L'ancienne session (et son transcodage) est close sur le serveur.
            EndServerSession(plan, position);
            _plan = next;
            LoadStream(next, position);
        }
        catch (Exception e)
        {
            if (generation != _loadGeneration || stream != _streamGeneration || _closing) return;
            // Le flux actuel continue : on le garde plutôt que d'interrompre la lecture.
            AppLog.Warn("player", $"{failureLabel} : {e.Message}");
            _pendingSeek = null;
            _position = _mpv.Position;
            UpdateTimes();
            Preparing.Visibility = Visibility.Collapsed;
        }
        finally
        {
            _reloadingCount--;
        }
    }

    /// <summary>
    /// Sortie en douceur : le son baisse, l'image s'assombrit jusqu'au noir, puis la fenêtre se
    /// ferme et la fenêtre principale réapparaît en fondu.
    /// </summary>
    private void RequestClose()
    {
        if (_leaving || _closing) return;
        _leaving = true;
        SetOverlayVisible(true);
        Controls.Opacity = 0;
        StatsPanel.Visibility = Visibility.Collapsed;
        Curtain.Opacity = 1;
        var volume = AppServices.Settings.Volume;
        var step = 0;
        // Dans un champ : retenu jusqu'à la fin du fondu (voir Ui.After).
        _closeFade = DispatcherQueue.GetForCurrentThread().CreateTimer();
        _closeFade.Interval = TimeSpan.FromMilliseconds(35);
        _closeFade.Tick += (_, _) =>
        {
            step++;
            _mpv?.SetVolume(volume * Math.Max(0, 1 - step / 8.0));
            if (step < 9) return;
            _closeFade.Stop();
            Close();
        };
        _closeFade.Start();
    }

    // ------------------------------------------------------------ Infos de lecture

    private void ToggleStats(bool on)
    {
        _stats = on;
        StatsPanel.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        InfoButton.Background = on ? OptiFin.App.Controls.Ui.Res("OFGlassBrush") : OptiFin.App.Controls.Ui.TransparentBrush;
        InfoIcon.Foreground = on ? OptiFin.App.Controls.Ui.Res("OFAccentBrush") : OptiFin.App.Controls.Ui.Res("OFTextPrimaryBrush");
        if (on)
        {
            SetOverlayVisible(true);
            UpdateStats();
            _statsTimer.Start();
        }
        else
        {
            _statsTimer.Stop();
            SyncFloatingOverlayVisibility();
            ScheduleHide();
        }
    }

    private readonly List<(string Label, TextBlock Value)> _statsRows = [];

    /// <summary>Tableau technique mis à jour chaque seconde : flux, décodage, HDR, débit, cache, images perdues.</summary>
    private void UpdateStats()
    {
        if (!_stats) return;
        var rows = new List<(string Label, string Value)>();
        var mpv = _mpv;
        var plan = _plan;
        if (plan != null)
            rows.Add((L.T("Lecture ").Trim(), $"{plan.Method.Label()}{(plan.Container is { } c ? $" · {c}" : "")}{(plan.Bitrate is { } b ? $" · {b / 1e6:0.#} Mb/s" : "")}"));
        if (mpv != null)
        {
            string? G(string name) => mpv.Get(name) is { Length: > 0 } v ? v : null;
            double? D(string name) => mpv.GetDouble(name);
            var culture = L.Culture;
            var w = G("video-params/w");
            var h = G("video-params/h");
            var fps = D("container-fps") ?? D("estimated-vf-fps");
            rows.Add((L.T("Vidéo"), string.Join(" · ", new[]
            {
                G("video-codec-name") ?? G("video-format"),
                w != null && h != null ? $"{w}×{h}" : null,
                fps is { } f ? L.F("{0} i/s", f.ToString("0.###", culture)) : null,
                G("video-params/pixelformat"),
            }.Where(x => x != null))));
            rows.Add((L.T("Couleurs"), $"{G("video-params/gamma") ?? "?"} · {G("video-params/primaries") ?? "?"}{(G("video-params/max-luma") is { } luma ? $" · {luma} nits" : "")}"));
            var hw = G("hwdec-current");
            rows.Add((L.T("Décodage"), hw is null or "no" ? L.T("logiciel (processeur)") : L.F("matériel ({0})", hw)));
            rows.Add((L.T("Sortie"), $"{G("current-vo") ?? "?"} · {G("video-target-params/gamma") ?? "?"} · {G("video-target-params/primaries") ?? "?"}"));
            var display = D("display-fps");
            rows.Add((L.T("Écran"), $"{G("osd-width")}×{G("osd-height")}{(display is { } d ? $" · {d.ToString("0.##", culture)} Hz" : "")}"));
            var channels = G("audio-params/channel-count");
            var rate = D("audio-params/samplerate");
            rows.Add(("Audio", string.Join(" · ", new[]
            {
                G("audio-codec-name"),
                channels != null ? L.F("{0} canaux", channels) : null,
                rate is { } r ? $"{r / 1000:0.#} kHz" : null,
                G("current-ao"),
                G("audio-params/format")?.StartsWith("spdif", StringComparison.Ordinal) == true ? "passthrough" : null,
            }.Where(x => x != null))));
            var vbr = D("video-bitrate");
            var abr = D("audio-bitrate");
            // Débit instantané souvent absent chez mpv : débit moyen du fichier (taille / durée), sinon celui du serveur.
            var average = D("file-size") is > 0 and var size && D("duration") is > 0 and var length ? size * 8 / length : (double?)plan?.Bitrate;
            var videoRate = vbr is { } v ? $"{v / 1e6:0.0} Mb/s" : average is { } avg ? L.F("{0:0.0} Mb/s en moyenne", avg / 1e6) : "?";
            rows.Add((L.T("Débit"), L.F("vidéo {0} · audio {1}", videoRate, abr is { } a ? $"{a / 1e3:0} kb/s" : "?")));
            var cache = D("demuxer-cache-duration");
            var speed = D("cache-speed");
            rows.Add(("Cache", $"{(cache is { } cd ? $"{cd:0} s" : "?")}{(speed is { } sp ? $" · {sp * 8 / 1e6:0.0} Mb/s" : "")}"));
            var avsync = D("avsync");
            rows.Add((L.T("Images perdues"), $"{mpv.DroppedFrames}{(D("vo-delayed-frame-count") is { } late ? $" · {L.F("{0} en retard", late.ToString("0", culture))}" : "")}{(avsync is { } av ? $" · {L.F("synchro A/V {0} ms", (av * 1000).ToString("0", culture))}" : "")}"));
        }
        var sameLabels = _statsRows.Count == rows.Count;
        for (var i = 0; sameLabels && i < rows.Count; i++)
            sameLabels = _statsRows[i].Label == rows[i].Label;
        if (!sameLabels)
        {
            _statsRows.Clear();
            StatsGrid.Children.Clear();
            StatsGrid.RowDefinitions.Clear();
            for (var i = 0; i < rows.Count; i++)
            {
                StatsGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                var label = new TextBlock { Text = rows[i].Label, FontSize = 12, Foreground = OptiFin.App.Controls.Ui.Res("OFTextTertiaryBrush") };
                var value = new TextBlock { FontSize = 12, FontFamily = new FontFamily("Cascadia Mono, Consolas"), TextWrapping = TextWrapping.Wrap, MaxWidth = 460 };
                Grid.SetRow(label, i);
                Grid.SetRow(value, i);
                Grid.SetColumn(value, 1);
                StatsGrid.Children.Add(label);
                StatsGrid.Children.Add(value);
                _statsRows.Add((rows[i].Label, value));
            }
        }
        for (var i = 0; i < rows.Count; i++)
            _statsRows[i].Value.Text = string.IsNullOrWhiteSpace(rows[i].Value) ? "—" : rows[i].Value;
    }

    private double _subtitleDelay;
    private double _audioDelay;

    private static string Seconds(double value) =>
        value == 0 ? L.T("aucun") : (value > 0 ? "+" : "−") + Math.Abs(value).ToString("0.0", L.Culture) + " s";

    private static MenuFlyoutSubItem DelayMenu(string title, string hint, Func<double> current, Action<double> set)
    {
        var menu = new MenuFlyoutSubItem { Text = $"{title} ({Seconds(current())})" };
        menu.Items.Add(new MenuFlyoutItem { Text = hint, IsEnabled = false });
        menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var step in new[] { -1.0, -0.5, -0.1, 0.1, 0.5, 1.0 })
        {
            var item = new MenuFlyoutItem { Text = (step > 0 ? "+" : "−") + Math.Abs(step).ToString("0.0", L.Culture) + " s" };
            item.Click += (_, _) => set(Math.Round(current() + step, 2));
            menu.Items.Add(item);
        }
        var reset = new MenuFlyoutItem { Text = L.T("Aucun décalage") };
        reset.Click += (_, _) => set(0);
        menu.Items.Add(reset);
        return menu;
    }

    /// <summary>Recherche de sous-titres par les fournisseurs du serveur, puis affichage immédiat.</summary>
    private async Task SearchSubtitlesAsync()
    {
        if (_plan is not { } plan || Content.XamlRoot is not { } root) return;
        ShowControls(autoHide: false);
        var languages = AppSettings.Languages;
        var language = new ComboBox { MinWidth = 180 };
        foreach (var (_, name) in languages) language.Items.Add(name);
        var preferred = languages.ToList().FindIndex(l => l.Code == (AppServices.Settings.SubtitleLanguage ?? "fre"));
        language.SelectedIndex = preferred < 0 ? 0 : preferred;
        var results = new StackPanel { Spacing = 6 };
        var status = new TextBlock { Style = OptiFin.App.Controls.Ui.StyleOf("OFCaption"), TextWrapping = TextWrapping.Wrap };
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Title = L.T("Rechercher des sous-titres"),
            CloseButtonText = L.T("Fermer"),
            RequestedTheme = ElementTheme.Dark,
            Content = new StackPanel
            {
                Width = 520,
                Spacing = 12,
                Children =
                {
                    language,
                    status,
                    new ScrollViewer { Content = results, MaxHeight = 360, VerticalScrollBarVisibility = ScrollBarVisibility.Auto },
                },
            },
        };

        var searchGen = 0;
        using var cts = new CancellationTokenSource();
        async Task SearchAsync()
        {
            var gen = ++searchGen;
            results.Children.Clear();
            status.Text = L.T("Recherche…");
            try
            {
                var found = await AppServices.Playback!.SearchSubtitlesAsync(plan.ItemId, languages[language.SelectedIndex].Code, cts.Token);
                if (gen != searchGen || cts.IsCancellationRequested) return;
                status.Text = found.Count == 0 ? L.T("Aucun sous-titre trouvé dans cette langue.") : L.Count(found.Count, "{0} résultat", "{0} résultats");
                foreach (var subtitle in found.Take(40))
                {
                    var row = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        CornerRadius = new CornerRadius(10),
                        Padding = new Thickness(12, 8, 12, 8),
                        Content = new StackPanel
                        {
                            Children =
                            {
                                new TextBlock { Text = subtitle.Name, TextWrapping = TextWrapping.Wrap, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold },
                                new TextBlock { Text = subtitle.Details, Style = OptiFin.App.Controls.Ui.StyleOf("OFCaption") },
                            },
                        },
                    };
                    row.Click += async (_, _) =>
                    {
                        status.Text = L.F("Téléchargement de « {0} »…", subtitle.Name);
                        results.IsHitTestVisible = false;
                        try
                        {
                            await DownloadSubtitleAsync(subtitle);
                            dialog.Hide();
                        }
                        catch (Exception e)
                        {
                            status.Text = e is ApiException api ? api.UserMessage : e.Message;
                            results.IsHitTestVisible = true;
                        }
                    };
                    results.Children.Add(row);
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (ApiException e)
            {
                if (gen == searchGen) status.Text = e.UserMessage;
            }
        }

        language.SelectionChanged += (_, _) => _ = SearchAsync();
        _ = SearchAsync();
        await dialog.ShowAsync();
        cts.Cancel();
        ScheduleHide();
    }

    private async Task DownloadSubtitleAsync(RemoteSubtitle subtitle)
    {
        if (_plan is not { } plan) return;
        await AppServices.Playback!.DownloadSubtitleAsync(plan.ItemId, subtitle.Id);
        var known = plan.SubtitleTracks.Select(t => t.Index).ToHashSet();
        MediaTrack? added = null;
        PlaybackPlan? refreshed = null;
        // Le serveur enregistre le fichier puis rafraîchit l'élément : quelques essais.
        for (var attempt = 0; attempt < 3 && added is null; attempt++)
        {
            if (attempt > 0) await Task.Delay(2000);
            refreshed = await AppServices.Playback!.PrepareAsync(plan.ItemId, _position, plan.AudioIndex, plan.SubtitleIndex,
                plan.Method == PlayMethod.Transcode, AppServices.Settings.EffectiveMaxBitrate, plan.MediaSourceId);
            added = refreshed.SubtitleTracks.FirstOrDefault(t => !known.Contains(t.Index));
        }
        if (added is null || refreshed is null) throw new InvalidOperationException(L.T("Le serveur n’a pas encore ajouté ce sous-titre. Réessayez."));
        AppLog.Info("player", $"Sous-titre téléchargé : {added.Label}");
        _plan = _plan! with { SubtitleTracks = refreshed.SubtitleTracks };
        await SwitchTrackAsync(TrackType.Subtitle, added);
    }

    /// <summary>Ordre d'un autre appareil (« Lire sur… ») ; en soirée, c'est le groupe qui décide.</summary>
    internal void ApplyRemote(string command, TimeSpan? seek)
    {
        if (_sync != null || _mpv is null) return;
        AppLog.Info("remote", $"Commande reçue : {command}");
        switch (command)
        {
            case "Pause":
                _mpv.Pause();
                break;
            case "Unpause":
                _mpv.Play();
                break;
            case "PlayPause":
                TogglePlay();
                break;
            case "Stop":
                RequestClose();
                break;
            case "Seek" when seek is { } position:
                SeekTo(position);
                // Position à jour tout de suite pour l'appareil qui pilote, sans attendre le rapport suivant.
                if (_plan != null && _started) _ = AppServices.Playback!.ReportProgressAsync(_plan, position, _paused);
                break;
            case "NextTrack" when _extras.NextEpisode is { } next:
                _ = SwitchEpisodeAsync(next);
                break;
            case "PreviousTrack" when _extras.PreviousEpisode is { } prev:
                _ = SwitchEpisodeAsync(prev);
                break;
        }
    }

    /// <summary>Outil de capture : saut et fermeture comme le ferait l'utilisateur.</summary>
    internal void DevSeek(TimeSpan position) => UserSeek(position);

    internal void DevClose() => RequestClose();

    internal void DevHover(double fraction)
    {
        ShowControls(autoHide: false);
        ShowHover(fraction * Scrubber.ActualWidth);
    }

    private void ShowSettingsMenu()
    {
        var menu = new MenuFlyout();
        var speed = new MenuFlyoutSubItem { Text = L.T("Vitesse") };
        foreach (var s in new[] { 0.5, 0.75, 1.0, 1.25, 1.5, 2.0 })
        {
            var item = new MenuFlyoutItem { Text = s == 1 ? L.T("Normale") : $"{s.ToString("0.##", L.Culture)}×" };
            item.Click += (_, _) => SetSpeed(s);
            speed.Items.Add(item);
        }
        menu.Items.Add(speed);
        if (_extras.Chapters.Count > 0)
        {
            var chapters = new MenuFlyoutSubItem { Text = L.T("Chapitres") };
            foreach (var c in _extras.Chapters)
            {
                var item = new MenuFlyoutItem { Text = $"{MediaFormat.Clock(c.Start)}  {c.Name}" };
                item.Click += (_, _) => UserSeek(c.Start);
                chapters.Items.Add(item);
            }
            menu.Items.Add(chapters);
        }
        var size = new MenuFlyoutSubItem { Text = L.T("Taille des sous-titres") };
        foreach (var scale in new[] { 0.8, 1.0, 1.2, 1.5 })
        {
            var item = new ToggleMenuFlyoutItem { Text = $"{scale * 100:0} %", IsChecked = Math.Abs(AppServices.Settings.SubtitleScale - scale) < 0.01 };
            item.Click += (_, _) =>
            {
                AppServices.Settings.SubtitleScale = scale;
                AppServices.SaveSettings();
                ApplySubtitleStyle();
            };
            size.Items.Add(item);
        }
        menu.Items.Add(size);
        var background = new MenuFlyoutSubItem { Text = L.T("Fond des sous-titres") };
        foreach (var (mode, label) in new[] { (SubtitleBackground.None, L.T("Contour")), (SubtitleBackground.Shadow, L.T("Ombre")), (SubtitleBackground.Box, L.T("Bandeau")) })
        {
            var item = new ToggleMenuFlyoutItem { Text = label, IsChecked = AppServices.Settings.SubtitleBackground == mode };
            item.Click += (_, _) =>
            {
                AppServices.Settings.SubtitleBackground = mode;
                AppServices.SaveSettings();
                ApplySubtitleStyle();
            };
            background.Items.Add(item);
        }
        menu.Items.Add(background);

        // Synchronisation : décalage des sous-titres et du son (comme sur mobile).
        var sync = new MenuFlyoutSubItem { Text = L.T("Synchronisation") };
        sync.Items.Add(DelayMenu(L.T("Décalage des sous-titres"), L.T("Positif : les sous-titres apparaissent plus tard."), () => _subtitleDelay, d =>
        {
            _subtitleDelay = d;
            _mpv?.TrySet("sub-delay", d.ToString("0.###", CultureInfo.InvariantCulture));
        }));
        sync.Items.Add(DelayMenu(L.T("Décalage du son"), L.T("Positif : le son est retardé."), () => _audioDelay, d =>
        {
            _audioDelay = d;
            _mpv?.TrySet("audio-delay", d.ToString("0.###", CultureInfo.InvariantCulture));
        }));
        menu.Items.Add(sync);
        var online = new MenuFlyoutItem { Text = L.T("Rechercher des sous-titres en ligne…"), IsEnabled = _plan != null };
        online.Click += (_, _) => _ = SearchSubtitlesAsync();
        menu.Items.Add(online);
        menu.Items.Add(new MenuFlyoutSeparator());
        var transcode = new MenuFlyoutItem { Text = L.T("Lire via le serveur (transcodage)"), IsEnabled = _plan?.Method == PlayMethod.DirectPlay };
        transcode.Click += (_, _) =>
        {
            _transcodeTried = true;
            EndServerSession(_plan, _position);
            _ = StartAsync(_item, _position, forceTranscode: true);
        };
        menu.Items.Add(transcode);
        var stats = new ToggleMenuFlyoutItem { Text = L.T("Infos de lecture"), IsChecked = _stats };
        stats.Click += (_, _) => ToggleStats(stats.IsChecked);
        menu.Items.Add(stats);
        menu.ShowAt(SettingsButton);
        ShowControls(autoHide: false);
        menu.Closed += (_, _) => ScheduleHide();
    }

    private void ApplySubtitleStyle()
    {
        if (_mpv is null) return;
        var s = AppServices.Settings;
        _mpv.TrySet("sub-scale", s.SubtitleScale.ToString("0.00", CultureInfo.InvariantCulture));
        switch (s.SubtitleBackground)
        {
            case SubtitleBackground.Box:
                _mpv.TrySet("sub-border-style", "opaque-box");
                _mpv.TrySet("sub-back-color", "#99000000");
                break;
            case SubtitleBackground.Shadow:
                _mpv.TrySet("sub-border-style", "outline-and-shadow");
                _mpv.TrySet("sub-border-size", "1.5");
                _mpv.TrySet("sub-shadow-offset", "2");
                break;
            default:
                _mpv.TrySet("sub-border-style", "outline-and-shadow");
                _mpv.TrySet("sub-border-size", "2.5");
                _mpv.TrySet("sub-shadow-offset", "0");
                break;
        }
    }

    // ------------------------------------------------------------ États

    private void SetTitles(MediaItem item)
    {
        if (item.Kind == MediaKind.Episode)
        {
            TitleText.Text = item.SeriesName ?? item.Name;
            SubtitleText.Text = string.Join(" · ", new[] { item.EpisodeLabel, item.Name }.Where(s => !string.IsNullOrEmpty(s)));
        }
        else
        {
            TitleText.Text = item.Name;
            SubtitleText.Text = item.Year?.ToString() ?? "";
        }
        Title = item.Name;
    }

    private void ShowPreparing(string? notice)
    {
        SetOverlayVisible(true);
        Preparing.Visibility = Visibility.Visible;
        ErrorPanel.Visibility = Visibility.Collapsed;
        Notice.Text = notice ?? "";
    }

    private void ShowError(string message, string? detail)
    {
        _startupTimer.Stop();
        _seekWaiting = false;
        _seekTimer.Stop();
        _pendingSeek = null;
        Preparing.Visibility = Visibility.Collapsed;
        SetOverlayVisible(true);
        ErrorText.Text = message;
        ErrorDetail.Text = AppServices.Settings.DebugMode ? detail ?? "" : "";
        ErrorPanel.Visibility = Visibility.Visible;
        Win32.SetCursorHidden(false);
        _video.Show(false);
        // Plus de son derrière le message (flux encore ouvert après un échec de changement de titre).
        _mpv?.Pause();
    }

    private void OnMediaButton(Windows.Media.SystemMediaTransportControlsButton button)
    {
        switch (button)
        {
            case Windows.Media.SystemMediaTransportControlsButton.Play: if (_paused) TogglePlay(); break;
            case Windows.Media.SystemMediaTransportControlsButton.Pause: if (!_paused) TogglePlay(); break;
            case Windows.Media.SystemMediaTransportControlsButton.Next when _sync is null && _extras.NextEpisode is { } next: _ = SwitchEpisodeAsync(next); break;
            case Windows.Media.SystemMediaTransportControlsButton.Previous when _sync is null && _extras.PreviousEpisode is { } prev: _ = SwitchEpisodeAsync(prev); break;
            case Windows.Media.SystemMediaTransportControlsButton.Previous: SeekBy(-10); break;
        }
    }

    private void Shutdown()
    {
        if (_closing) return;
        SaveLocalPosition();
        _closing = true;
        MediaSession.ButtonPressed -= OnMediaButton;
        WatchParty.CommandReceived -= OnPartyCommand;
        WatchParty.StateReceived -= OnPartyState;
        // L'hôte quitte : la lecture s'arrête chez tous les participants.
        if (_sync != null && !_stoppedByParty) _ = WatchParty.StopForAllAsync();
        WatchParty.Changed -= UpdatePartyBadge;
        _syncTimer.Stop();
        _seekWaiting = false;
        _seekTimer.Stop();
        _hideTimer.Stop();
        _cursorTimer.Stop();
        _overlayTimer.Stop();
        _statsTimer.Stop();
        _levelTimer.Stop();
        _closeFade?.Stop();
        _volumeSaveTimer.Stop();
        if (_volumeDirty)
        {
            _volumeDirty = false;
            AppServices.SaveSettings();
        }
        _sheets.Clear();
        HoverImage.Source = null;
        Win32.WatchSystemKeys(null);
        Win32.SetCursorHidden(false);
        _reportTimer.Stop();
        _startupTimer.Stop();
        Win32.SetThreadExecutionState(Win32.ES_CONTINUOUS);
        MediaSession.Clear();
        var plan = _plan;
        var position = _position;
        var mpv = _mpv;
        _mpv = null;
        mpv?.Pause();
        _video.Show(false);
        // La fenêtre principale revient tout de suite, quoi qu'il arrive ensuite.
        try
        {
            PlayerLauncher.OnClosed(this);
        }
        catch (Exception e)
        {
            AppLog.Error("player", "Retour à la fenêtre principale impossible", e);
        }
        // Rapport final et libération de mpv en parallèle (une coupure serveur ne retarde pas la libération GPU).
        var started = _started;
        _ = Task.Run(async () =>
        {
            try
            {
                if (plan != null && !plan.StreamUrl.IsFile)
                {
                    if (started) await AppServices.Playback!.ReportStoppedAsync(plan, position);
                    else await AppServices.Playback!.StopEncodingAsync(plan);
                }
                await AppServices.Downloads.SyncPositionsAsync();
                Nav.Ui(PlayerLauncher.OnProgressSaved);
            }
            catch (Exception e)
            {
                AppLog.Warn("player", $"Rapport de fin impossible : {e.Message}");
            }
        });
        _ = Task.Run(async () =>
        {
            try
            {
                // mpv peut tarder à se libérer (pilote vidéo) : on n'attend pas indéfiniment.
                if (mpv != null) await Task.Run(mpv.Dispose).WaitAsync(TimeSpan.FromSeconds(5));
            }
            catch (Exception e)
            {
                AppLog.Warn("player", $"Libération de mpv : {e.Message}");
            }
            Nav.Ui(() => _video.Dispose());
        });
    }
}
