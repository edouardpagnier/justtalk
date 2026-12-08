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

| Platform | Status | Folder |
|----------|--------|--------|
| macOS 14+ | ✅ Available | [`macos/`](macos/) |
| Windows | 🗓️ Planned | — |

## Quick start (macOS)

```bash
git clone https://github.com/edouardpagnier/justtalk.git
cd justtalk/macos
./build.sh
cp -R build/JustTalk.app /Applications/ && open /Applications/JustTalk.app
```

Then hold **⌃⌥Space** (Control + Option + Space) and talk.
See [`macos/README.md`](macos/README.md) for permissions and customization.

## License

[MIT](LICENSE)
