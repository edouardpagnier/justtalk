<p align="center"><img src="macos/Resources/AppIcon.png" width="128" alt="JustTalk icon"></p>

# JustTalk

**Hold a key, talk, and your words are typed anywhere.**

JustTalk is a tiny push-to-talk dictation tool. Hold the shortcut, speak, release:
your speech is transcribed and pasted wherever your cursor is. It works in your code editor,
your AI agent panel (Zed, Cursor…), chat apps, email or the terminal.

## Why

It started with a gap: Zed's agent panel has no voice input, and Zed extensions can't access
the microphone or add UI. Instead of waiting for every app to add voice support, JustTalk works
at the system level, so every text field gets it.

## Platforms

| Platform | Status | Speech engine | Default shortcut | Folder |
|----------|--------|---------------|------------------|--------|
| macOS 14+ (Apple Silicon & Intel) | ✅ Available | Whisper (local) or Apple Speech | ⌃⌥Space | [`macos/`](macos/) |
| Windows 10/11 | 🧪 Early (untested) | Whisper (local) | Ctrl + Alt + Space | [`windows/`](windows/) |

On both platforms you can pick your own shortcut from the app's menu.

Speech recognition runs **locally** with [Whisper](https://github.com/ggml-org/whisper.cpp) on both platforms:
your voice never leaves your computer. The speech model (~150–550 MB) is downloaded once, on first launch.
See *How it works* in [`macos/README.md`](macos/README.md#how-it-works) and [`windows/README.md`](windows/README.md#how-it-works).

## Quick start (macOS)

```bash
git clone https://github.com/edouardpagnier/justtalk.git
cd justtalk/macos
./build.sh
cp -R build/JustTalk.app /Applications/ && open /Applications/JustTalk.app
```

Then hold **⌃⌥Space** (Control + Option + Space) and talk.
See [`macos/README.md`](macos/README.md) for permissions and customization.

## Quick start (Windows)

With the [.NET 10 SDK](https://dotnet.microsoft.com/download) installed:

```powershell
git clone https://github.com/edouardpagnier/justtalk.git
cd justtalk\windows
dotnet publish -c Release -r win-x64 --self-contained true -o ..\build\windows
..\build\windows\JustTalk.exe
```

Then hold **Ctrl + Alt + Space** and talk. See [`windows/README.md`](windows/README.md) for details.

## License

[MIT](LICENSE)
