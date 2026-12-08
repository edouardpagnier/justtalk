// JustTalk pour Windows — dictée vocale « push-to-talk » dans n'importe quelle appli.
// Maintiens le raccourci (Ctrl + Alt + Espace par défaut), parle, relâche :
// le texte transcrit par Whisper est collé dans le champ actif.

using System.Drawing.Drawing2D;

namespace JustTalk;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        using var single = new Mutex(true, "JustTalk.SingleInstance", out bool first);
        if (!first) return; // déjà lancé

        ApplicationConfiguration.Initialize();
        Application.Run(new TrayApp());
    }
}

internal sealed class TrayApp : ApplicationContext
{
    private readonly AppSettings _settings = AppSettings.Load();
    private readonly NotifyIcon _tray;
    private readonly KeyboardHook _hook = new();
    private readonly Recorder _recorder = new();
    private readonly Transcriber _transcriber = new();
    private readonly Control _ui = new();          // sert à revenir sur le thread de l'interface
    private readonly Icon _idleIcon = MakeIcon(Color.FromArgb(90, 90, 90));
    private readonly Icon _recIcon = MakeIcon(Color.FromArgb(220, 40, 40));
    private ShortcutForm? _shortcutForm;
    private bool _downloading;

    public TrayApp()
    {
        _ui.CreateControl();
        _tray = new NotifyIcon { Icon = _idleIcon, Visible = true, Text = "JustTalk" };
        _hook.Shortcut = _settings.Shortcut;
        _hook.Pressed += () => _ui.BeginInvoke(StartRecording);
        _hook.Released += () => _ui.BeginInvoke(StopRecording);
        RebuildMenu();
        Log.Write($"démarrage, raccourci {_settings.Shortcut.Label}, modèle {_settings.Model}");
        _ = EnsureModelAsync();
    }

    // --- Modèle Whisper -------------------------------------------------------------

    private async Task EnsureModelAsync()
    {
        if (Transcriber.IsModelReady(_settings.Model) || _downloading) return;
        _downloading = true;
        _tray.ShowBalloonTip(5000, "JustTalk",
            $"Premier lancement : téléchargement du modèle de reconnaissance « {_settings.Model} »…", ToolTipIcon.Info);
        try
        {
            var progress = new Progress<int>(p => _tray.Text = $"JustTalk — téléchargement du modèle {p} %");
            await Transcriber.DownloadModelAsync(_settings.Model, progress);
            _tray.Text = "JustTalk";
            _tray.ShowBalloonTip(4000, "JustTalk",
                $"Prêt ! Maintiens {_settings.Shortcut.Label} pour dicter.", ToolTipIcon.Info);
        }
        catch (Exception e)
        {
            Log.Write($"échec du téléchargement : {e.Message}");
            _tray.Text = "JustTalk — modèle manquant";
            _tray.ShowBalloonTip(6000, "JustTalk", "Le téléchargement du modèle a échoué. Réessaie via le menu.", ToolTipIcon.Error);
        }
        finally { _downloading = false; RebuildMenu(); }
    }

    // --- Dictée ---------------------------------------------------------------------

    private void StartRecording()
    {
        if (_recorder.IsRecording) return;
        if (!Transcriber.IsModelReady(_settings.Model))
        {
            System.Media.SystemSounds.Beep.Play();
            _ = EnsureModelAsync();
            return;
        }
        try
        {
            _recorder.Start();
            _tray.Icon = _recIcon;
        }
        catch (Exception e)
        {
            Log.Write($"échec démarrage micro : {e.Message}");
            System.Media.SystemSounds.Beep.Play();
        }
    }

    private async void StopRecording()
    {
        if (!_recorder.IsRecording) return;
        _tray.Icon = _idleIcon;
        try
        {
            using var wav = await _recorder.StopAsync();
            Log.Write($"audio : {wav.Length} octets");
            if (wav.Length < 16000) { System.Media.SystemSounds.Beep.Play(); return; } // < 0,5 s

            var text = await Task.Run(() => _transcriber.TranscribeAsync(wav, _settings.Model, _settings.Language));
            Log.Write($"texte final : « {text} »");
            if (string.IsNullOrWhiteSpace(text) || IsSilenceArtifact(text))
            {
                System.Media.SystemSounds.Beep.Play();
                return;
            }
            await PasteAsync(text);
        }
        catch (Exception e)
        {
            Log.Write($"erreur de transcription : {e}");
            System.Media.SystemSounds.Beep.Play();
        }
    }

    // Whisper « invente » parfois ces textes quand il n'entend que du silence.
    private static bool IsSilenceArtifact(string text)
    {
        var t = text.Trim('.', ' ', '!', '?');
        return t is "" or "[BLANK_AUDIO]" or "(silence)"
            || t.Contains("Amara.org", StringComparison.OrdinalIgnoreCase);
    }

    private async Task PasteAsync(string text)
    {
        // Attend que l'utilisateur ait relâché Ctrl / Alt / Win, sinon Ctrl+V deviendrait Ctrl+Alt+V.
        for (int i = 0; i < 40 && (KeyboardHook.IsDown(Keys.ControlKey) || KeyboardHook.IsDown(Keys.Menu)
                                   || KeyboardHook.IsDown(Keys.LWin) || KeyboardHook.IsDown(Keys.RWin)); i++)
            await Task.Delay(25);

        string? previous = null;
        try { if (Clipboard.ContainsText()) previous = Clipboard.GetText(); } catch { }

        Clipboard.SetText(text);
        Input.Paste();
        if (_settings.AutoSubmit)
        {
            await Task.Delay(150);
            Input.Enter();
        }

        // Restaure le presse-papiers d'origine (texte uniquement).
        await Task.Delay(600);
        try
        {
            if (previous != null) Clipboard.SetText(previous); else Clipboard.Clear();
        }
        catch (Exception e) { Log.Write($"presse-papiers non restauré : {e.Message}"); }
    }

    // --- Menu -----------------------------------------------------------------------

    private void RebuildMenu()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add(new ToolStripMenuItem($"Maintenir {_settings.Shortcut.Label} pour dicter") { Enabled = false });
        menu.Items.Add("Changer le raccourci…", null, (_, _) => ShowShortcutForm());
        menu.Items.Add(new ToolStripSeparator());

        foreach (var (code, label) in new[] { ("fr", "Français"), ("en", "English"), ("auto", "Détection automatique") })
        {
            var item = new ToolStripMenuItem(label) { Checked = _settings.Language == code };
            item.Click += (_, _) => { _settings.Language = code; _settings.Save(); RebuildMenu(); };
            menu.Items.Add(item);
        }
        menu.Items.Add(new ToolStripSeparator());

        foreach (var (model, label) in new[] { ("base", "Modèle rapide (base, ~150 Mo)"), ("small", "Modèle précis (small, ~490 Mo)") })
        {
            var ready = Transcriber.IsModelReady(model) ? "" : " — à télécharger";
            var item = new ToolStripMenuItem(label + ready) { Checked = _settings.Model == model };
            item.Click += (_, _) => { _settings.Model = model; _settings.Save(); RebuildMenu(); _ = EnsureModelAsync(); };
            menu.Items.Add(item);
        }
        menu.Items.Add(new ToolStripSeparator());

        var submit = new ToolStripMenuItem("Envoyer automatiquement (Entrée)") { Checked = _settings.AutoSubmit };
        submit.Click += (_, _) => { _settings.AutoSubmit = !_settings.AutoSubmit; _settings.Save(); RebuildMenu(); };
        menu.Items.Add(submit);
        menu.Items.Add("Ouvrir le dossier de JustTalk", null, (_, _) =>
            System.Diagnostics.Process.Start("explorer.exe", AppSettings.Folder));
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Quitter", null, (_, _) => ExitThread());

        var old = _tray.ContextMenuStrip;
        _tray.ContextMenuStrip = menu;
        old?.Dispose();
    }

    private void ShowShortcutForm()
    {
        if (_shortcutForm is { IsDisposed: false }) { _shortcutForm.Activate(); return; }
        _shortcutForm = new ShortcutForm(_hook, _settings.Shortcut, shortcut =>
        {
            _settings.Shortcut = shortcut;
            _settings.Save();
            _hook.Shortcut = shortcut;
            RebuildMenu();
        });
        _shortcutForm.Show();
        _shortcutForm.Activate();
    }

    protected override void ExitThreadCore()
    {
        _tray.Visible = false;
        _tray.Dispose();
        _hook.Dispose();
        _transcriber.Dispose();
        base.ExitThreadCore();
    }

    /// <summary>Dessine une petite icône de micro (grise au repos, rouge pendant l'écoute).</summary>
    private static Icon MakeIcon(Color color)
    {
        using var bmp = new Bitmap(32, 32);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using var brush = new SolidBrush(color);
            using var pen = new Pen(color, 3);
            using var capsule = new GraphicsPath();
            capsule.AddArc(10, 2, 12, 12, 180, 180);
            capsule.AddArc(10, 9, 12, 12, 0, 180);
            capsule.CloseFigure();
            g.FillPath(brush, capsule);
            g.DrawArc(pen, 6, 8, 20, 18, 0, 180);
            g.DrawLine(pen, 16, 26, 16, 30);
            g.DrawLine(pen, 10, 30, 22, 30);
        }
        return Icon.FromHandle(bmp.GetHicon());
    }
}

/// <summary>Petite fenêtre pour choisir la combinaison de touches.</summary>
internal sealed class ShortcutForm : Form
{
    private readonly KeyboardHook _hook;
    private readonly Action<Shortcut> _onSaved;
    private readonly Button _button;
    private readonly Label _hint;
    private Shortcut _current;

    public ShortcutForm(KeyboardHook hook, Shortcut current, Action<Shortcut> onSaved)
    {
        _hook = hook; _current = current; _onSaved = onSaved;

        Text = "Réglages JustTalk";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        Padding = new Padding(16);

        var layout = new FlowLayoutPanel
        {
            FlowDirection = FlowDirection.TopDown, AutoSize = true, WrapContents = false, Dock = DockStyle.Fill,
        };
        layout.Controls.Add(new Label { Text = "Raccourci pour dicter (maintenir pour parler) :", AutoSize = true });
        _button = new Button { Text = current.Label, AutoSize = true, MinimumSize = new Size(240, 36),
                               Font = new Font(Font.FontFamily, 11, FontStyle.Bold) };
        _button.Click += (_, _) => StartCapture();
        layout.Controls.Add(_button);
        _hint = new Label { AutoSize = true, MaximumSize = new Size(360, 0), ForeColor = SystemColors.GrayText,
                            Text = "Clique sur le bouton puis appuie sur la combinaison voulue. Il faut Ctrl, Alt ou Win (ou une touche F1–F24)." };
        layout.Controls.Add(_hint);
        var reset = new Button { Text = $"Rétablir {Shortcut.Default.Label}", AutoSize = true };
        reset.Click += (_, _) => Save(Shortcut.Default);
        layout.Controls.Add(reset);
        Controls.Add(layout);

        FormClosed += (_, _) => _hook.CancelCapture();
    }

    private void StartCapture()
    {
        _button.Text = "Appuie sur une combinaison…";
        _hint.Text = "La prochaine combinaison tapée sera utilisée.";
        _hook.BeginCapture(shortcut => BeginInvoke(() => Captured(shortcut)));
    }

    private void Captured(Shortcut shortcut)
    {
        if (shortcut.Key == (int)Keys.Escape && !shortcut.IsUsable)
        {
            _button.Text = _current.Label;
            _hint.Text = "Annulé.";
            return;
        }
        if (!shortcut.IsUsable)
        {
            System.Media.SystemSounds.Beep.Play();
            _hint.Text = "Combinaison refusée : ajoute Ctrl, Alt ou Win. Clique pour réessayer.";
            _button.Text = _current.Label;
            return;
        }
        Save(shortcut);
    }

    private void Save(Shortcut shortcut)
    {
        _hook.CancelCapture();
        _current = shortcut;
        _onSaved(shortcut);
        _button.Text = shortcut.Label;
        _hint.Text = $"Raccourci enregistré : {shortcut.Label}";
    }
}
