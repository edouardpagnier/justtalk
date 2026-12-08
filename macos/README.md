# JustTalk for macOS

A menu bar app: **hold ⌃⌥Space, talk, release**, and the transcribed text is pasted where your cursor is.

## Features

- Transcription with Apple's Speech framework: no API key, nothing to download.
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

The app is written to `build/JustTalk.app`.

## Install

```bash
cp -R build/JustTalk.app /Applications/ && open /Applications/JustTalk.app
```

On first use, macOS asks for three permissions:

1. **Microphone**: to listen while you hold the shortcut.
2. **Speech Recognition**: to transcribe.
3. **Accessibility** (System Settings → Privacy & Security → Accessibility): to simulate ⌘V.
   Without it, the text is only copied to the clipboard (with a beep).
   **Restart the app after granting it**: macOS only picks it up at launch.

The app is ad-hoc signed, so macOS sees every rebuild as a new app. After rebuilding, remove the old
Accessibility entry, add the app again, then restart it.

To start JustTalk at login: System Settings → General → Login Items → add JustTalk.

## Customize

The shortcut is set from the menu bar: **Changer le raccourci…**. It needs ⌃, ⌥ or ⌘
(or an F1–F19 key). If another app already uses the combo, JustTalk tells you.

The rest lives in `Sources/main.swift`:

- **Technical vocabulary**: `contextualStrings` in `Dictation.start()` helps recognize terms
  (project names, libraries…).
- **Languages**: `Settings.languages`.

## Limitations

- Apple's recognizer is good but less accurate than Whisper on technical jargon.
- macOS uses the on-device model when installed, otherwise Apple's servers.
- Keep the shortcut held for the whole sentence: a very short press gives "No speech detected".
- The app's menus and messages are in French for now.
