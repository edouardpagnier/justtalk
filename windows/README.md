# JustTalk for Windows

A system tray app: **hold Ctrl + Alt + Space, talk, release**, and the transcribed text is pasted where your cursor is.

> ⚠️ Early version: it compiles, but it hasn't been tested on a real Windows PC yet.
> Feedback and issues are welcome.

## Features

- Local transcription with [Whisper](https://github.com/ggerganov/whisper.cpp) via
  [Whisper.net](https://github.com/sandrohanea/whisper.net): no API key, works offline.
- Microphone icon in the tray (turns red while listening).
- Right-click menu:
  - **Change the shortcut** (click, press your combo, done)
  - Language: Français / English / auto-detect
  - Model: `base` (~150 MB, fast) or `small` (~490 MB, more accurate)
  - Auto-submit with Enter
- Your clipboard text is restored after pasting.
- Settings, models and the log live in `%APPDATA%\JustTalk\`.

## Build

Requires the [.NET 10 SDK](https://dotnet.microsoft.com/download).

```powershell
cd windows
dotnet publish -c Release -r win-x64 --self-contained true -o ..\build\windows
```

Then run `build\windows\JustTalk.exe`. Use `-r win-arm64` for ARM PCs.

You can also cross-compile from macOS or Linux with the same command.

## First run

On first launch, JustTalk downloads the Whisper `base` model (~150 MB) from the
official whisper.cpp repository on Hugging Face. A notification tells you when it's ready.

Windows may ask for microphone access: Settings → Privacy & security → Microphone →
allow desktop apps.

To start JustTalk at login: press Win + R, type `shell:startup`, and put a shortcut to `JustTalk.exe` there.

## How it works

- A low-level keyboard hook (`WH_KEYBOARD_LL`) detects when the shortcut is held and released.
  `RegisterHotKey` can't see key releases, which push-to-talk needs.
- NAudio records the microphone as 16 kHz mono WAV.
- Whisper transcribes it locally.
- The text is put on the clipboard and pasted with a simulated Ctrl+V.

## Limitations

- Transcription runs on the CPU: expect a short delay after releasing the key (longer with `small`).
- Apps running as administrator don't receive input from a non-admin JustTalk (Windows security rule).
- Only clipboard **text** is restored; images or files on the clipboard are lost.
- The app's menus are in French for now.
