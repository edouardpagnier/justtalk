using NAudio.Utils;
using NAudio.Wave;
using Whisper.net;

namespace JustTalk;

/// <summary>Enregistre le micro en WAV 16 kHz mono (le format attendu par Whisper).</summary>
public sealed class Recorder
{
    private WaveInEvent? _waveIn;
    private WaveFileWriter? _writer;
    private MemoryStream? _buffer;
    private TaskCompletionSource<MemoryStream>? _stopped;

    public bool IsRecording => _waveIn != null;

    public void Start()
    {
        if (_waveIn != null) return;
        _buffer = new MemoryStream();
        _waveIn = new WaveInEvent { WaveFormat = new WaveFormat(16000, 16, 1), BufferMilliseconds = 50 };
        _writer = new WaveFileWriter(new IgnoreDisposeStream(_buffer), _waveIn.WaveFormat);
        _stopped = new TaskCompletionSource<MemoryStream>();
        _waveIn.DataAvailable += (_, e) => _writer?.Write(e.Buffer, 0, e.BytesRecorded);
        _waveIn.RecordingStopped += (_, e) =>
        {
            if (e.Exception != null) Log.Write($"erreur micro : {e.Exception.Message}");
            _writer?.Dispose();          // écrit l'en-tête WAV final
            _writer = null;
            _waveIn?.Dispose();
            _waveIn = null;
            var buffer = _buffer!;
            buffer.Position = 0;
            _stopped?.TrySetResult(buffer);
        };
        _waveIn.StartRecording();
    }

    /// <summary>Arrête et renvoie l'audio enregistré (WAV complet).</summary>
    public Task<MemoryStream> StopAsync()
    {
        if (_waveIn == null || _stopped == null) return Task.FromResult(new MemoryStream());
        _waveIn.StopRecording();
        return _stopped.Task;
    }
}

/// <summary>Transcription locale avec Whisper (whisper.cpp), sans clé API.</summary>
public sealed class Transcriber : IDisposable
{
    private WhisperFactory? _factory;
    private string? _loadedModel;

    // Aide Whisper à reconnaître le vocabulaire technique.
    private const string Prompt = "Zed, Claude, Claude Code, TypeScript, Rust, README, commit, pull request, refactor, API, JSON.";

    public static string ModelPath(string model) =>
        Path.Combine(AppSettings.Folder, "models", $"ggml-{model}.bin");

    public static bool IsModelReady(string model) => File.Exists(ModelPath(model));

    /// <summary>Télécharge le modèle Whisper (une seule fois) depuis le dépôt officiel de whisper.cpp.</summary>
    public static async Task DownloadModelAsync(string model, IProgress<int>? progress = null)
    {
        var path = ModelPath(model);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var url = $"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-{model}.bin";
        Log.Write($"téléchargement du modèle : {url}");

        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        using var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
        response.EnsureSuccessStatusCode();
        var total = response.Content.Headers.ContentLength ?? 0;

        var tmp = path + ".part";
        await using (var input = await response.Content.ReadAsStreamAsync())
        await using (var output = File.Create(tmp))
        {
            var buffer = new byte[1 << 16];
            long read = 0;
            int n, lastPercent = -1;
            while ((n = await input.ReadAsync(buffer)) > 0)
            {
                await output.WriteAsync(buffer.AsMemory(0, n));
                read += n;
                if (total > 0)
                {
                    int percent = (int)(read * 100 / total);
                    if (percent != lastPercent) { lastPercent = percent; progress?.Report(percent); }
                }
            }
        }
        File.Move(tmp, path, overwrite: true);
        Log.Write("modèle prêt");
    }

    public async Task<string> TranscribeAsync(Stream wav, string model, string language)
    {
        if (_factory == null || _loadedModel != model)
        {
            _factory?.Dispose();
            _factory = WhisperFactory.FromPath(ModelPath(model));
            _loadedModel = model;
        }

        using var processor = _factory.CreateBuilder()
            .WithLanguage(language)
            .WithPrompt(Prompt)
            .Build();

        var text = new System.Text.StringBuilder();
        await foreach (var segment in processor.ProcessAsync(wav))
            text.Append(segment.Text);
        return text.ToString().Trim();
    }

    public void Dispose() => _factory?.Dispose();
}
