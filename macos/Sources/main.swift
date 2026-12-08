// JustTalk — dictée vocale « push-to-talk » pour macOS, dans n'importe quelle appli.
// Maintiens le raccourci (⌃⌥Espace par défaut), parle, relâche :
// le texte transcrit est collé dans le champ actif (éditeur, chat, agent IA…).

import AppKit
import AVFoundation
import Speech
import Carbon.HIToolbox
import ApplicationServices

// MARK: - Journal (~/Library/Logs/JustTalk.log)

func log(_ message: String) {
    NSLog("JustTalk: \(message)")
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/JustTalk.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.data(using: .utf8)!.write(to: url)
    }
}

// MARK: - Réglages

enum Settings {
    static let languages: [(id: String, label: String)] = [
        ("fr-FR", "Français"),
        ("en-US", "English (US)"),
    ]
    static var language: String {
        get { UserDefaults.standard.string(forKey: "language") ?? "fr-FR" }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }
    /// Envoie aussi Entrée après le collage (soumet le message à l'agent).
    static var autoSubmit: Bool {
        get { UserDefaults.standard.bool(forKey: "autoSubmit") }
        set { UserDefaults.standard.set(newValue, forKey: "autoSubmit") }
    }
}

// MARK: - Raccourci global (Carbon : pas besoin de permission pour l'écouter)

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}

    init(keyCode: UInt32, modifiers: UInt32) {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.onPress() } else { hk.onRelease() }
            return noErr
        }, 2, &types, me, &handler)

        let id = EventHotKeyID(signature: OSType(0x4A544C4B) /* 'JTLK' */, id: 1)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("JustTalk: impossible d'enregistrer le raccourci (\(status))") }
    }
}

// MARK: - Reconnaissance vocale (Apple Speech, sur l'appareil)

final class Dictation {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText = ""
    private var finish: ((String) -> Void)?
    private(set) var isRecording = false

    func start() throws {
        guard !isRecording else { return }
        let speechAuth = SFSpeechRecognizer.authorizationStatus()
        let micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
        log("start: langue=\(Settings.language) speechAuth=\(speechAuth.rawValue) micAuth=\(micAuth.rawValue) (3 = autorisé) accessibilité=\(AXIsProcessTrusted())")
        guard speechAuth == .authorized else {
            SFSpeechRecognizer.requestAuthorization { s in log("autorisation reconnaissance vocale -> \(s.rawValue)") }
            throw NSError(domain: "JustTalk", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Reconnaissance vocale non autorisée"])
        }
        guard micAuth == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { ok in log("autorisation micro -> \(ok)") }
            throw NSError(domain: "JustTalk", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Micro non autorisé"])
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Settings.language)),
              recognizer.isAvailable else {
            throw NSError(domain: "JustTalk", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Reconnaissance indisponible pour \(Settings.language)"])
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        // On laisse macOS choisir (local si le modèle est installé), sinon l'écoute
        // échoue en silence quand le modèle local de la langue manque.
        log("reconnaissance locale disponible : \(recognizer.supportsOnDeviceRecognition)")
        req.contextualStrings = ["Zed", "Claude", "Claude Code", "TypeScript", "Rust", "README",
                                 "commit", "pull request", "refactor", "API", "JSON", "endpoint"]
        request = req
        latestText = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        log("format micro : \(format)")
        input.removeTap(onBus: 0)
        var peak: Float = 0
        var buffers = 0
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
            buffers += 1
            if let ch = buffer.floatChannelData?[0] {
                for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(ch[i])) }
            }
            if buffers % 50 == 0 { log("audio : \(buffers) buffers, niveau max \(peak)") }
        }
        engine.prepare()
        try engine.start()
        isRecording = true

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result { self.latestText = result.bestTranscription.formattedString }
            if let error { log("erreur reconnaissance : \(error)") }
            if error != nil || (result?.isFinal ?? false) { self.complete() }
        }
    }

    /// Arrête l'écoute et renvoie le texte final (ou le dernier partiel après un délai).
    func stop(_ done: @escaping (String) -> Void) {
        guard isRecording else { done(""); return }
        isRecording = false
        finish = done
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in self?.complete() }
    }

    private func complete() {
        DispatchQueue.main.async {
            guard let done = self.finish else { return }
            self.finish = nil
            self.task?.cancel()
            self.task = nil
            self.request = nil
            done(self.latestText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

// MARK: - Collage dans l'appli active

enum Paster {
    static func paste(_ text: String, submit: Bool) {
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        } ?? []

        pb.clearContents()
        pb.setString(text, forType: .string)
        key(UInt16(kVK_ANSI_V), flags: .maskCommand)
        if submit {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { key(UInt16(kVK_Return), flags: []) }
        }
        // Restaure le presse-papiers d'origine.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
    }

    private static func key(_ code: UInt16, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags; up?.flags = flags
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
    }
}

// MARK: - Appli barre de menus

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey!
    private let dictation = Dictation()

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(recording: false)
        rebuildMenu()

        // ⌃⌥Espace
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
        hotKey.onPress = { [weak self] in self?.startRecording() }
        hotKey.onRelease = { [weak self] in self?.stopRecording() }

        requestPermissions()
    }

    private func requestPermissions() {
        SFSpeechRecognizer.requestAuthorization { _ in }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    private func setIcon(recording: Bool) {
        let name = recording ? "mic.fill" : "mic"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "JustTalk")
        img?.isTemplate = !recording
        statusItem.button?.image = img
        statusItem.button?.contentTintColor = recording ? .systemRed : nil
    }

    private func startRecording() {
        do {
            try dictation.start()
            setIcon(recording: true)
        } catch {
            NSSound.beep()
            log("échec démarrage : \(error.localizedDescription)")
        }
    }

    private func stopRecording() {
        guard dictation.isRecording else { return }
        setIcon(recording: false)
        dictation.stop { text in
            log("texte final : « \(text) »")
            guard !text.isEmpty else { NSSound.beep(); return }
            if !AXIsProcessTrusted() {
                log("permission Accessibilité manquante, texte copié seulement")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                NSSound.beep()
                return
            }
            Paster.paste(text, submit: Settings.autoSubmit)
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let info = NSMenuItem(title: "Maintenir ⌃⌥Espace pour dicter", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        for lang in Settings.languages {
            let item = NSMenuItem(title: lang.label, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            item.representedObject = lang.id
            item.state = lang.id == Settings.language ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let submit = NSMenuItem(title: "Envoyer automatiquement (Entrée)", action: #selector(toggleSubmit), keyEquivalent: "")
        submit.state = Settings.autoSubmit ? .on : .off
        submit.target = self
        menu.addItem(submit)

        let perms = NSMenuItem(title: "Ouvrir les réglages Accessibilité…", action: #selector(openAccessibility), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quitter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { Settings.language = id }
        rebuildMenu()
    }

    @objc private func toggleSubmit() {
        Settings.autoSubmit.toggle()
        rebuildMenu()
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
