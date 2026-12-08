using System.Text.Json;

namespace JustTalk;

/// <summary>Combinaison de touches : une touche principale + des modificateurs.</summary>
public record Shortcut(int Key, bool Ctrl, bool Alt, bool Shift, bool Win)
{
    public static readonly Shortcut Default = new((int)Keys.Space, Ctrl: true, Alt: true, Shift: false, Win: false);

    public string Label
    {
        get
        {
            var parts = new List<string>();
            if (Ctrl) parts.Add("Ctrl");
            if (Alt) parts.Add("Alt");
            if (Shift) parts.Add("Maj");
            if (Win) parts.Add("Win");
            parts.Add(KeyName(Key));
            return string.Join(" + ", parts);
        }
    }

    public static string KeyName(int vk)
    {
        var k = (Keys)vk;
        if (k >= Keys.D0 && k <= Keys.D9) return ((char)('0' + (k - Keys.D0))).ToString();
        return k switch
        {
            Keys.Space => "Espace",
            Keys.Return => "Entrée",
            Keys.Back => "Retour",
            Keys.Capital => "Verr. Maj",
            _ => k.ToString(),
        };
    }

    public static bool IsFunctionKey(int vk) => vk >= (int)Keys.F1 && vk <= (int)Keys.F24;

    /// <summary>Il faut Ctrl, Alt ou Win, sauf pour les touches F1–F24.</summary>
    public bool IsUsable => Ctrl || Alt || Win || IsFunctionKey(Key);
}

public class AppSettings
{
    public Shortcut Shortcut { get; set; } = Shortcut.Default;
    /// <summary>Code langue Whisper : "fr", "en" ou "auto".</summary>
    public string Language { get; set; } = "fr";
    /// <summary>Appuie sur Entrée après le collage (envoie le message).</summary>
    public bool AutoSubmit { get; set; }
    /// <summary>Modèle Whisper : "base" (~150 Mo, rapide) ou "small" (~490 Mo, plus précis).</summary>
    public string Model { get; set; } = "base";

    public static string Folder { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "JustTalk");

    private static string FilePath => Path.Combine(Folder, "settings.json");
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    public static AppSettings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath), Json) ?? new();
        }
        catch (Exception e) { Log.Write($"réglages illisibles, valeurs par défaut : {e.Message}"); }
        return new();
    }

    public void Save()
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Json));
    }
}

public static class Log
{
    private static readonly object Gate = new();

    public static void Write(string message)
    {
        lock (Gate)
        {
            try
            {
                Directory.CreateDirectory(AppSettings.Folder);
                File.AppendAllText(Path.Combine(AppSettings.Folder, "JustTalk.log"),
                    $"{DateTime.Now:O} {message}{Environment.NewLine}");
            }
            catch { /* le journal ne doit jamais faire planter l'appli */ }
        }
    }
}
