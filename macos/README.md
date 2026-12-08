# JustTalk for macOS

A menu bar app: **hold ⌃⌥Space, talk, release**, and the transcribed text is pasted where your cursor is.

## Features

- Two speech engines, switchable from the menu:
  - **Whisper** (default): local [whisper.cpp](https://github.com/ggml-org/whisper.cpp) on the GPU via Metal.
    Best with technical jargon and mixed French/English. The model downloads on first launch:
    `turbo` (~550 MB, accurate) or `base` (~150 MB, fast).
  - **Apple**: the built-in Speech framework, nothing to download.
- Microphone icon in the menu bar (turns red while listening).
- Menu:
  - **Change the shortcut** (click, press your combo, done)
  - Language: Français / English
  - Auto-submit with Return
  - Shortcut to Accessibility settings
- Your clipboard is restored after pasting.
- Diagnostic log: `~/Library/Logs/JustTalk.log`.

## Build

Requires macOS 14+ and the Xcode Command Line Tools (`swiftc`).

```bash
./build.sh
```

The first build downloads the official whisper.cpp framework (~65 MB, pinned and checksummed) into `vendor/`.
The app is written to `build/JustTalk.app`.

To test Whisper on an audio file without the UI:

```bash
build/JustTalk.app/Contents/MacOS/JustTalk --transcribe recording.wav
```

## Install

```bash
cp -R build/JustTalk.app /Applications/ && open /Applications/JustTalk.app
```

On first use, macOS asks for three permissions:

1. **Microphone**: to listen while you hold the shortcut.
2. **Speech Recognition**: only used by the Apple engine.
3. **Accessibility** (System Settings → Privacy & Security → Accessibility): to simulate ⌘V.
   Without it, the text is only copied to the clipboard (with a beep).
   **Restart the app after granting it**: macOS only picks it up at launch.

The app is ad-hoc signed, so macOS sees every rebuild as a new app. After rebuilding, remove the old
Accessibility entry, add the app again, then restart it.

To start JustTalk at login: System Settings → General → Login Items → add JustTalk.

## How it works

```
hold shortcut ──► microphone ──► speech engine ──► text ──► pasted at your cursor (⌘V)
                  (AVAudioEngine)   Whisper or Apple
```

1. **Shortcut held**: a global hotkey starts recording from the default microphone.
2. **Shortcut released**: recording stops and the audio goes to the selected engine.
3. **Transcription**: the menu bar icon turns into a blue waveform while Whisper works.
4. **Paste**: the text is put on the clipboard, ⌘V is simulated in the frontmost app,
   then your previous clipboard is restored. With *Envoyer automatiquement*, Return is pressed too.

### Speech engines

| | **Whisper** (default) | **Apple** |
|---|---|---|
| Engine | [whisper.cpp](https://github.com/ggml-org/whisper.cpp), on the GPU via Metal | Apple's Speech framework |
| Where audio goes | **Never leaves your Mac** | On-device when Apple's model is installed, otherwise Apple's servers |
| Technical jargon, mixed FR/EN | Very good | Average |
| Download | One model, once (see below) | None |
| Permission | Microphone | Microphone + Speech Recognition |

Switch engines from the menu: **Reconnaissance → Whisper / Apple**.

### Whisper models

| Model (menu label) | File | Size | Speed (Apple Silicon) | Accuracy |
|---|---|---|---|---|
| **Précis (turbo)**, default | `ggml-large-v3-turbo-q5_0.bin` | ~550 MB | ~1 s for a 5 s sentence | Best |
| **Rapide (base)** | `ggml-base.bin` | ~150 MB | Faster | Noticeably lower, especially in French |

- **Download**: the selected model is downloaded on first launch (or when you pick another one) from the
  official whisper.cpp repository on [Hugging Face](https://huggingface.co/ggerganov/whisper.cpp).
  Progress shows in the menu. Until it's done, JustTalk uses the Apple engine so dictation keeps working.
- **Storage**: `~/Library/Application Support/JustTalk/models/`. Delete a file there to free space;
  it is downloaded again if you select that model later.
- **Loading**: the model is loaded into memory at launch, so the first dictation is as fast as the others.
- **Language**: follows the menu (Français / English), passed to Whisper as `fr` or `en`.
- **Vocabulary hint**: Whisper gets a short prompt with common dev terms (Claude Code, GitHub,
  pull request, refactor…) to spell them correctly.
- **Silence filter**: when Whisper only hears silence it sometimes invents phrases ("Merci.",
  "Sous-titres réalisés par…"). JustTalk drops them and shows a *Je n'ai rien entendu* bubble instead.

### Test without the UI

```bash
build/JustTalk.app/Contents/MacOS/JustTalk --transcribe recording.wav               # selected model
build/JustTalk.app/Contents/MacOS/JustTalk --transcribe recording.wav base          # a specific model
```

It prints the transcription and the time it took. The model must already be downloaded.

## Customize

The shortcut is set from the menu bar: **Changer le raccourci…**. It needs ⌃, ⌥ or ⌘
(or an F1–F19 key). If another app already uses the combo, JustTalk tells you.

The rest lives in `Sources/main.swift`:

- **Technical vocabulary**: `WhisperEngine.prompt` (Whisper) and `contextualStrings` in
  `Dictation.start()` (Apple) help recognize terms such as project names or libraries.
- **Models**: `WhisperModel`. Any `ggml-*.bin` model from the whisper.cpp repository can be added.
- **Languages**: `Settings.languages`.

## Limitations

- Whisper only transcribes after you release the key: there is no live text while you speak.
- The Whisper model takes disk space (~550 MB for turbo) and some memory while JustTalk runs.
- With the Apple engine, macOS uses the on-device model when installed, otherwise Apple's servers.
- Keep the shortcut held for the whole sentence: a very short press gives "No speech detected".
- The app's menus and messages are in French for now.
