// JustTalk — dictée vocale « push-to-talk » pour macOS, dans n'importe quelle appli.
// Maintiens le raccourci (⌃⌥Espace par défaut), parle, relâche :
// le texte transcrit est collé dans le champ actif (éditeur, chat, agent IA…).

import AppKit
import AVFoundation
import Speech
import Carbon.HIToolbox
import ApplicationServices
import whisper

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
    /// Code langue Whisper : « fr-FR » → « fr ».
    static var whisperLanguage: String { String(language.prefix(2)) }

    /// Moteur de reconnaissance choisi.
    static var engine: Engine {
        get { Engine(rawValue: UserDefaults.standard.string(forKey: "engine") ?? "") ?? .whisper }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "engine") }
    }
    static var whisperModel: WhisperModel {
        get { WhisperModel(rawValue: UserDefaults.standard.string(forKey: "whisperModel") ?? "") ?? .turbo }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "whisperModel") }
    }
    /// Envoie aussi Entrée après le collage (soumet le message à l'agent).
    static var autoSubmit: Bool {
        get { UserDefaults.standard.bool(forKey: "autoSubmit") }
        set { UserDefaults.standard.set(newValue, forKey: "autoSubmit") }
    }
    static var shortcut: Shortcut {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: "shortcutKeyCode") != nil,
                  let label = d.string(forKey: "shortcutLabel") else { return .default }
            return Shortcut(keyCode: UInt32(d.integer(forKey: "shortcutKeyCode")),
                            modifiers: UInt32(d.integer(forKey: "shortcutModifiers")),
                            label: label)
        }
        set {
            let d = UserDefaults.standard
            d.set(Int(newValue.keyCode), forKey: "shortcutKeyCode")
            d.set(Int(newValue.modifiers), forKey: "shortcutModifiers")
            d.set(newValue.label, forKey: "shortcutLabel")
        }
    }
}

enum Engine: String {
    case whisper, apple
    var label: String { self == .whisper ? "Whisper (précis, sur le Mac)" : "Apple (intégré)" }
}

// MARK: - Whisper (whisper.cpp, local, accéléré par Metal)

enum WhisperModel: String, CaseIterable {
    case base = "base"
    case turbo = "large-v3-turbo-q5_0"

    var label: String { self == .base ? "Modèle rapide (base, ~150 Mo)" : "Modèle précis (turbo, ~550 Mo)" }
    var url: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-\(rawValue).bin")! }
    var file: URL { WhisperEngine.modelsDir.appendingPathComponent("ggml-\(rawValue).bin") }
    var isReady: Bool { FileManager.default.fileExists(atPath: file.path) }
}

final class WhisperEngine: NSObject, URLSessionDownloadDelegate {
    static let modelsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("JustTalk/models")

    // Aide Whisper à reconnaître le vocabulaire technique.
    private static let prompt = "Zed, Claude, Claude Code, GitHub, TypeScript, Rust, Swift, React, hook, README, commit, pull request, refactor, API, JSON, endpoint."

    private let queue = DispatchQueue(label: "justtalk.whisper", qos: .userInitiated)
    private var ctx: OpaquePointer?
    private var loadedModel: WhisperModel?
    private var session: URLSession!
    private var downloadError: Error?
    private(set) var downloading: WhisperModel?
    private(set) var progress = 0
    var onProgress: (Int) -> Void = { _ in }
    var onDownloadFinished: (WhisperModel, Error?) -> Void = { _, _ in }

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    }

    // Téléchargement du modèle (une seule fois).

    func download(_ model: WhisperModel) {
        guard downloading == nil, !model.isReady else { return }
        downloading = model
        progress = 0
        downloadError = nil
        log("téléchargement du modèle : \(model.url.absoluteString)")
        session.downloadTask(with: model.url).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)
        if p != progress { progress = p; onProgress(p) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let model = downloading else { return }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            downloadError = NSError(domain: "JustTalk", code: http.statusCode,
                                    userInfo: [NSLocalizedDescriptionKey: "Le serveur a répondu \(http.statusCode)."])
            return
        }
        do {
            try FileManager.default.createDirectory(at: Self.modelsDir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: model.file)
            try FileManager.default.moveItem(at: location, to: model.file)
        } catch { downloadError = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let model = downloading else { return }
        downloading = nil
        let failure = error ?? downloadError
        log(failure == nil ? "modèle \(model.rawValue) prêt" : "échec du téléchargement : \(failure!.localizedDescription)")
        onDownloadFinished(model, failure)
    }

    // Transcription.

    /// Charge le modèle à l'avance pour que la première dictée soit rapide.
    func preload(_ model: WhisperModel) {
        guard model.isReady else { return }
        queue.async { _ = self.context(for: model) }
    }

    private func context(for model: WhisperModel) -> OpaquePointer? {
        if loadedModel == model, let ctx { return ctx }
        if let ctx { whisper_free(ctx); self.ctx = nil; loadedModel = nil }
        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = true
        let t0 = Date()
        ctx = whisper_init_from_file_with_params(model.file.path, params)
        if ctx != nil {
            loadedModel = model
            log(String(format: "modèle Whisper %@ chargé en %.1f s", model.rawValue, Date().timeIntervalSince(t0)))
        } else {
            log("impossible de charger le modèle \(model.file.path)")
        }
        return ctx
    }

    /// Transcrit de l'audio 16 kHz mono. Appelle `completion` sur le fil principal.
    func transcribe(_ samples: [Float], model: WhisperModel, language: String,
                    completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            let result = self.transcribeNow(samples, model: model, language: language)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Version synchrone (utilisée aussi par le mode test en ligne de commande).
    func transcribeNow(_ samples: [Float], model: WhisperModel, language: String) -> Result<String, Error> {
        guard let ctx = context(for: model) else {
            return .failure(NSError(domain: "JustTalk", code: 10,
                                    userInfo: [NSLocalizedDescriptionKey: "Le modèle Whisper n'a pas pu être chargé."]))
        }
        // Whisper veut au moins une seconde d'audio : on complète avec du silence.
        var audio = samples
        let minimum = 17_600
        if audio.count < minimum { audio += [Float](repeating: 0, count: minimum - audio.count) }

        var p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        p.print_progress = false
        p.print_realtime = false
        p.print_special = false
        p.print_timestamps = false
        p.no_timestamps = true
        p.suppress_blank = true
        p.suppress_nst = true
        p.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))

        let t0 = Date()
        let rc: Int32 = language.withCString { lang in
            Self.prompt.withCString { prompt in
                p.language = lang
                p.initial_prompt = prompt
                return audio.withUnsafeBufferPointer { whisper_full(ctx, p, $0.baseAddress, Int32($0.count)) }
            }
        }
        guard rc == 0 else {
            return .failure(NSError(domain: "JustTalk", code: Int(rc),
                                    userInfo: [NSLocalizedDescriptionKey: "Whisper a échoué (code \(rc))."]))
        }
        var text = ""
        for i in 0..<whisper_full_n_segments(ctx) {
            if let s = whisper_full_get_segment_text(ctx, i) { text += String(cString: s) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        log(String(format: "Whisper : %.1f s d'audio transcrites en %.2f s", Double(samples.count) / 16000,
                   Date().timeIntervalSince(t0)))
        return .success(Self.isSilenceArtifact(text) ? "" : text)
    }

    /// Whisper « invente » parfois ces phrases quand il n'entend que du silence.
    static func isSilenceArtifact(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?… ")).lowercased()
        let known = ["", "[blank_audio]", "(silence)", "[silence]", "merci", "merci d'avoir regardé",
                     "thank you", "thanks for watching", "sous-titrage st' 501"]
        return known.contains(t) || t.contains("amara.org") || t.hasPrefix("sous-titres")
    }
}

/// Convertit un flux audio quelconque en 16 kHz mono Float32 (le format de Whisper).
final class Resampler {
    static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    private let ratio: Double

    init?(from format: AVAudioFormat) {
        guard let c = AVAudioConverter(from: format, to: Self.target) else { return nil }
        converter = c
        ratio = Self.target.sampleRate / format.sampleRate
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let ch = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
    }
}

// MARK: - Raccourci choisi par l'utilisateur

struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // modificateurs Carbon (controlKey, optionKey, shiftKey, cmdKey)
    var label: String       // ex. « ⌃⌥Espace »

    static let `default` = Shortcut(keyCode: UInt32(kVK_Space),
                                    modifiers: UInt32(controlKey | optionKey),
                                    label: "⌃⌥Espace")

    private static let keyNames: [Int: String] = [
        kVK_Space: "Espace", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19",
    ]
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19,
    ]

    /// Construit un raccourci à partir d'une frappe. Renvoie nil si la combinaison
    /// n'est pas utilisable (il faut ⌃, ⌥ ou ⌘, sauf pour les touches F1–F19).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon = 0
        var symbols = ""
        if flags.contains(.control) { carbon |= controlKey; symbols += "⌃" }
        if flags.contains(.option)  { carbon |= optionKey;  symbols += "⌥" }
        if flags.contains(.shift)   { carbon |= shiftKey;   symbols += "⇧" }
        if flags.contains(.command) { carbon |= cmdKey;     symbols += "⌘" }

        let code = Int(event.keyCode)
        let hasRealModifier = flags.contains(.control) || flags.contains(.option) || flags.contains(.command)
        guard hasRealModifier || Shortcut.functionKeys.contains(code) else { return nil }

        let name = Shortcut.keyNames[code]
            ?? event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        guard !name.isEmpty else { return nil }
        self.init(keyCode: UInt32(code), modifiers: UInt32(carbon), label: symbols + name)
    }

    init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.label = label
    }
}

// MARK: - Raccourci global (Carbon : pas besoin de permission pour l'écouter)

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}

    init() {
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
    }

    /// Enregistre le raccourci (en remplaçant le précédent). Renvoie false s'il est déjà pris.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        unregister()
        let id = EventHotKeyID(signature: OSType(0x4A544C4B) /* 'JTLK' */, id: 1)
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            log("impossible d'enregistrer le raccourci \(shortcut.label) (\(status))")
            ref = nil
            return false
        }
        log("raccourci actif : \(shortcut.label)")
        return true
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

// MARK: - Fenêtre de réglage du raccourci

final class ShortcutWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var button: NSButton!
    private var hint: NSTextField!
    private var monitor: Any?

    /// Appelé avec le nouveau raccourci ; doit renvoyer false s'il n'a pas pu être activé.
    var apply: (Shortcut) -> Bool = { _ in true }
    var onCaptureStart: () -> Void = {}
    var onCaptureCancel: () -> Void = {}

    func show() {
        if window == nil { build() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 170),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Réglages JustTalk"
        w.isReleasedWhenClosed = false
        w.delegate = self

        let title = NSTextField(labelWithString: "Raccourci pour dicter (maintenir pour parler) :")
        button = NSButton(title: "", target: self, action: #selector(startCapture))
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 15, weight: .medium)
        hint = NSTextField(wrappingLabelWithString: "")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        let reset = NSButton(title: "Rétablir ⌃⌥Espace", target: self, action: #selector(resetDefault))
        reset.bezelStyle = .rounded

        let stack = NSStackView(views: [title, button, hint, reset])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        w.contentView = NSView()
        w.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: w.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: w.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: w.contentView!.topAnchor),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            hint.widthAnchor.constraint(equalToConstant: 360),
        ])
        window = w
    }

    private func refresh(_ message: String? = nil) {
        button.title = Settings.shortcut.label
        hint.stringValue = message ?? "Clique sur le bouton puis appuie sur la combinaison voulue. Il faut ⌃, ⌥ ou ⌘ (ou une touche F1–F19)."
    }

    @objc private func startCapture() {
        guard monitor == nil else { return }
        onCaptureStart()
        button.title = "Appuie sur une combinaison…"
        hint.stringValue = "Échap pour annuler."
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil   // on avale la frappe
        }
    }

    private func handle(_ event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape && event.modifierFlags.intersection([.control, .option, .command]).isEmpty {
            stopCapture(); onCaptureCancel(); refresh(); return
        }
        guard let shortcut = Shortcut(event: event) else {
            hint.stringValue = "Combinaison refusée : ajoute ⌃, ⌥ ou ⌘. Échap pour annuler."
            NSSound.beep()
            return
        }
        stopCapture()
        if apply(shortcut) {
            Settings.shortcut = shortcut
            refresh("Raccourci enregistré : \(shortcut.label)")
        } else {
            onCaptureCancel()
            refresh("\(shortcut.label) est déjà utilisé par macOS ou une autre appli. Essaie une autre combinaison.")
            NSSound.beep()
        }
    }

    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    @objc private func resetDefault() {
        stopCapture()
        if apply(.default) {
            Settings.shortcut = .default
            refresh("Raccourci par défaut rétabli.")
        }
    }

    func windowWillClose(_ notification: Notification) {
        if monitor != nil { stopCapture(); onCaptureCancel() }
    }
}


// MARK: - Problèmes affichés à l'utilisateur

enum Problem: Equatable {
    case micDenied
    case speechDenied
    case accessibilityMissing
    case copiedOnly                 // texte reconnu mais pas collé (Accessibilité manquante)
    case dictationDisabled          // Siri / Dictée désactivés dans Réglages Système
    case recognizerUnavailable(String)
    case noSpeech
    case silentMic
    case hotkeyTaken(String)
    case failed(String)
    // Informations (pas des erreurs).
    case modelDownloading(String)
    case modelReady(String)
    case modelDownloadFailed(String)

    /// Icône et couleur de la bulle.
    var symbol: (name: String, color: NSColor) {
        switch self {
        case .modelDownloading: return ("arrow.down.circle.fill", .systemBlue)
        case .modelReady: return ("checkmark.circle.fill", .systemGreen)
        default: return ("exclamationmark.triangle.fill", .systemOrange)
        }
    }

    /// Un problème persistant garde l'icône en alerte jusqu'à ce qu'il soit réglé.
    var isPersistent: Bool {
        switch self {
        case .micDenied, .speechDenied, .accessibilityMissing, .hotkeyTaken: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .micDenied: return "Micro non autorisé"
        case .speechDenied: return "Reconnaissance vocale non autorisée"
        case .accessibilityMissing: return "Collage automatique impossible"
        case .copiedOnly: return "Texte copié, mais pas collé"
        case .dictationDisabled: return "Dictée désactivée sur ce Mac"
        case .recognizerUnavailable: return "Reconnaissance indisponible"
        case .noSpeech: return "Je n'ai rien entendu"
        case .silentMic: return "Le micro ne capte aucun son"
        case .hotkeyTaken: return "Raccourci indisponible"
        case .failed: return "La dictée a échoué"
        case .modelDownloading: return "Téléchargement du modèle Whisper"
        case .modelReady: return "Whisper est prêt"
        case .modelDownloadFailed: return "Téléchargement du modèle impossible"
        }
    }

    var detail: String {
        switch self {
        case .micDenied:
            return "JustTalk n'a pas accès au micro. Autorise-le dans Réglages Système → Confidentialité et sécurité → Micro."
        case .speechDenied:
            return "Autorise JustTalk dans Réglages Système → Confidentialité et sécurité → Reconnaissance vocale."
        case .accessibilityMissing:
            return "JustTalk a besoin de l'autorisation Accessibilité pour coller le texte. Si tu viens de l'accorder, relance JustTalk."
        case .copiedOnly:
            return "Colle-le avec ⌘V. Pour le collage automatique, autorise JustTalk dans Accessibilité, puis relance-le."
        case .dictationDisabled:
            return "Active la dictée dans Réglages Système → Clavier → Dictée, puis réessaie."
        case .recognizerUnavailable(let lang):
            return "La reconnaissance pour « \(lang) » n'est pas disponible pour le moment (réseau ou modèle manquant)."
        case .noSpeech:
            return "Garde le raccourci enfoncé pendant toute ta phrase, et ne relâche qu'à la fin."
        case .silentMic:
            return "Le son reçu est vide. Vérifie l'entrée choisie dans Réglages Système → Son → Entrée."
        case .hotkeyTaken(let label):
            return "\(label) est déjà utilisé par macOS ou une autre appli. Choisis une autre combinaison."
        case .failed(let message):
            return message
        case .modelDownloading(let label):
            return "\(label). En attendant, JustTalk utilise la reconnaissance d'Apple. Tu peux suivre la progression dans le menu."
        case .modelReady(let label):
            return "\(label) est installé : tes prochaines dictées passent par Whisper."
        case .modelDownloadFailed(let message):
            return "\(message) JustTalk continue avec la reconnaissance d'Apple. Réessaie depuis le menu."
        }
    }
}

// MARK: - Bulle d'alerte sous l'icône du micro

/// Panneau qui ne vole pas le focus : l'appli où tu tapes reste active.
final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class Bubble {
    struct Action { let title: String; let handler: () -> Void }

    private var panel: BubblePanel?
    private var hideTimer: Timer?

    func show(_ problem: Problem, actions: [Action], under button: NSStatusBarButton?, autoHide: TimeInterval?) {
        hide()
        let width: CGFloat = 320

        let icon = NSImageView(image: NSImage(systemSymbolName: problem.symbol.name,
                                              accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = problem.symbol.color
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)

        let title = NSTextField(labelWithString: problem.title)
        title.font = .boldSystemFont(ofSize: 13)
        let detail = NSTextField(wrappingLabelWithString: problem.detail)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = width - 72

        let texts = NSStackView(views: [title, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 4

        let top = NSStackView(views: [icon, texts])
        top.alignment = .top
        top.spacing = 10

        var buttons: [NSView] = [NSView()] // espace flexible à gauche
        for (i, action) in actions.enumerated() {
            let b = ClosureButton(title: action.title) { [weak self] in self?.hide(); action.handler() }
            if i == 0 { b.keyEquivalent = "\r" }
            buttons.append(b)
        }
        buttons.append(ClosureButton(title: "OK") { [weak self] in self?.hide() })
        let row = NSStackView(views: buttons)
        row.spacing = 8

        let stack = NSStackView(views: [top, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
        ])
        let size = background.fittingSize

        let p = BubblePanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = background

        // Juste sous l'icône du micro, sans déborder de l'écran.
        if let win = button?.window, let screen = win.screen ?? NSScreen.main {
            let anchor = win.frame
            var x = anchor.midX - size.width / 2
            x = min(max(x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
            p.setFrameOrigin(NSPoint(x: x, y: anchor.minY - size.height - 6))
        } else {
            p.center()
        }
        p.orderFrontRegardless()
        panel = p

        if let autoHide {
            hideTimer = Timer.scheduledTimer(withTimeInterval: autoHide, repeats: false) { [weak self] _ in self?.hide() }
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// NSButton avec une closure (plus simple que target/action pour la bulle).
final class ClosureButton: NSButton {
    private var handler: () -> Void = {}
    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.bezelStyle = .rounded
        self.handler = handler
        self.target = self
        self.action = #selector(fire)
    }
    @objc private func fire() { handler() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Reconnaissance vocale (Apple Speech)

final class Dictation {
    struct Outcome {
        let engine: Engine
        let text: String          // texte reconnu (moteur Apple)
        let samples: [Float]      // audio 16 kHz mono à transcrire (moteur Whisper)
        let error: Error?
        let peak: Float
        let buffers: Int
    }

    enum StartError: Error {
        case micDenied, speechDenied, recognizerUnavailable(String), engine(String)
    }

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText = ""
    private var lastError: Error?
    private var peak: Float = 0
    private var buffers = 0
    private var finish: ((Outcome) -> Void)?
    private var mode: Engine = .apple
    private var samples: [Float] = []
    private let samplesLock = NSLock()
    private(set) var isRecording = false

    func start(engine mode: Engine) throws {
        guard !isRecording else { return }
        let speechAuth = SFSpeechRecognizer.authorizationStatus()
        let micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
        log("start: moteur=\(mode.rawValue) langue=\(Settings.language) speechAuth=\(speechAuth.rawValue) micAuth=\(micAuth.rawValue) (3 = autorisé) accessibilité=\(AXIsProcessTrusted())")
        guard micAuth == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { ok in log("autorisation micro -> \(ok)") }
            throw StartError.micDenied
        }

        var recognizer: SFSpeechRecognizer?
        var req: SFSpeechAudioBufferRecognitionRequest?
        if mode == .apple {
            guard speechAuth == .authorized else {
                SFSpeechRecognizer.requestAuthorization { s in log("autorisation reconnaissance vocale -> \(s.rawValue)") }
                throw StartError.speechDenied
            }
            guard let r = SFSpeechRecognizer(locale: Locale(identifier: Settings.language)), r.isAvailable else {
                throw StartError.recognizerUnavailable(Settings.language)
            }
            let rq = SFSpeechAudioBufferRecognitionRequest()
            rq.shouldReportPartialResults = true
            rq.addsPunctuation = true
            // On laisse macOS choisir (local si le modèle est installé), sinon l'écoute
            // échoue en silence quand le modèle local de la langue manque.
            log("reconnaissance locale disponible : \(r.supportsOnDeviceRecognition)")
            rq.contextualStrings = ["Zed", "Claude", "Claude Code", "TypeScript", "Rust", "README",
                                    "commit", "pull request", "refactor", "API", "JSON", "endpoint"]
            recognizer = r
            req = rq
        }
        self.mode = mode
        request = req
        latestText = ""
        lastError = nil
        peak = 0
        buffers = 0
        samplesLock.lock(); samples = []; samplesLock.unlock()

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        log("format micro : \(format)")
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw StartError.engine("Aucune entrée audio disponible. Branche ou choisis un micro dans Réglages Système → Son.")
        }
        let resampler = mode == .whisper ? Resampler(from: format) : nil
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            req?.append(buffer)
            if let resampler {
                let converted = resampler.convert(buffer)
                self.samplesLock.lock(); self.samples += converted; self.samplesLock.unlock()
            }
            self.buffers += 1
            if let ch = buffer.floatChannelData?[0] {
                var p = self.peak
                for i in 0..<Int(buffer.frameLength) { p = max(p, abs(ch[i])) }
                self.peak = p
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw StartError.engine("Impossible de démarrer le micro : \(error.localizedDescription)")
        }
        isRecording = true

        if let recognizer, let req {
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                guard let self else { return }
                if let result { self.latestText = result.bestTranscription.formattedString }
                if let error { log("erreur reconnaissance : \(error)"); self.lastError = error }
                if error != nil || (result?.isFinal ?? false) { self.complete() }
            }
        }
    }

    /// Arrête l'écoute et renvoie le résultat final (ou le dernier partiel après un délai).
    func stop(_ done: @escaping (Outcome) -> Void) {
        guard isRecording else { return }
        isRecording = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        log("audio : \(buffers) buffers, niveau max \(peak)")
        if mode == .whisper {
            // L'audio est prêt : la transcription se fait ensuite, hors du fil principal.
            samplesLock.lock(); let audio = samples; samples = []; samplesLock.unlock()
            done(Outcome(engine: .whisper, text: "", samples: audio, error: nil, peak: peak, buffers: buffers))
            return
        }
        finish = done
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
            done(Outcome(engine: .apple, text: self.latestText.trimmingCharacters(in: .whitespacesAndNewlines),
                         samples: [], error: self.lastError, peak: self.peak, buffers: self.buffers))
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
    private let shortcutWindow = ShortcutWindowController()
    private let bubble = Bubble()
    private var hotkeyProblem: Problem?
    private var persistentProblems: [Problem] = []
    private var healthTimer: Timer?
    private let whisper = WhisperEngine()
    private var transcribing = false
    private weak var downloadItem: NSMenuItem?

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(recording: false)

        hotKey = HotKey()
        hotKey.onPress = { [weak self] in self?.startRecording() }
        hotKey.onRelease = { [weak self] in self?.stopRecording() }
        if !hotKey.register(Settings.shortcut) {
            let wanted = Settings.shortcut
            if wanted != .default && hotKey.register(.default) {
                // Le raccourci enregistré n'est plus disponible : on revient au défaut.
                Settings.shortcut = .default
            } else {
                hotkeyProblem = .hotkeyTaken(wanted.label)
            }
        }

        // Whisper : téléchargement du modèle au premier lancement, puis chargement à l'avance.
        whisper.onProgress = { [weak self] p in
            self?.downloadItem?.title = "Téléchargement du modèle… \(p) %"
        }
        whisper.onDownloadFinished = { [weak self] model, error in
            guard let self else { return }
            self.rebuildMenu()
            if let error {
                self.showProblem(.modelDownloadFailed(error.localizedDescription))
            } else {
                self.whisper.preload(model)
                if Settings.whisperModel == model { self.showProblem(.modelReady(model.label)) }
            }
        }
        prepareWhisper(announce: true)

        shortcutWindow.onCaptureStart = { [weak self] in self?.hotKey.unregister() }
        shortcutWindow.onCaptureCancel = { [weak self] in self?.hotKey.register(Settings.shortcut) }
        shortcutWindow.apply = { [weak self] shortcut in
            guard let self else { return false }
            guard self.hotKey.register(shortcut) else { return false }
            self.hotkeyProblem = nil
            self.refreshHealth()
            self.rebuildMenu(for: shortcut)
            return true
        }

        rebuildMenu()
        requestPermissions()

        // Vérifie régulièrement les autorisations, et prévient une fois au lancement si besoin.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.refreshHealth()
            if let first = self.persistentProblems.first { self.showProblem(first) }
        }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refreshHealth()
        }

        if CommandLine.arguments.contains("--demo-bubble") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showProblem(.noSpeech) }
        }
    }

    /// Télécharge le modèle si besoin (Whisper choisi), sinon le charge en mémoire.
    private func prepareWhisper(announce: Bool) {
        guard Settings.engine == .whisper else { return }
        let model = Settings.whisperModel
        if model.isReady {
            whisper.preload(model)
        } else if whisper.downloading == nil {
            whisper.download(model)
            rebuildMenu()
            if announce { showProblem(.modelDownloading(model.label)) }
        }
    }

    /// Moteur réellement utilisé : Whisper seulement si son modèle est prêt.
    private var effectiveEngine: Engine {
        Settings.engine == .whisper && Settings.whisperModel.isReady ? .whisper : .apple
    }

    private func requestPermissions() {
        SFSpeechRecognizer.requestAuthorization { _ in }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    // MARK: État de santé

    /// Recalcule les problèmes persistants (autorisations, raccourci) et met l'icône à jour.
    private func refreshHealth() {
        var problems: [Problem] = []
        if let hotkeyProblem { problems.append(hotkeyProblem) }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .denied || mic == .restricted { problems.append(.micDenied) }
        let speech = SFSpeechRecognizer.authorizationStatus()
        if effectiveEngine == .apple && (speech == .denied || speech == .restricted) { problems.append(.speechDenied) }
        if !AXIsProcessTrusted() { problems.append(.accessibilityMissing) }

        if problems != persistentProblems {
            log("état : \(problems.isEmpty ? "tout va bien" : problems.map(\.title).joined(separator: ", "))")
            persistentProblems = problems
            setIcon(recording: dictation.isRecording)
            rebuildMenu()
        }
    }

    private func setIcon(recording: Bool) {
        let button = statusItem.button
        if recording {
            button?.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "JustTalk")
            button?.image?.isTemplate = false
            button?.contentTintColor = .systemRed
        } else if transcribing {
            button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "JustTalk : transcription")
            button?.image?.isTemplate = false
            button?.contentTintColor = .systemBlue
        } else if !persistentProblems.isEmpty {
            let img = NSImage(systemSymbolName: "mic.badge.xmark", accessibilityDescription: "JustTalk : problème")
                ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "JustTalk : problème")
            button?.image = img
            button?.image?.isTemplate = false
            button?.contentTintColor = .systemOrange
        } else {
            button?.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "JustTalk")
            button?.image?.isTemplate = true
            button?.contentTintColor = nil
        }
    }

    // MARK: Affichage des problèmes

    private func showProblem(_ problem: Problem) {
        log("alerte : \(problem.title) — \(problem.detail)")
        var actions: [Bubble.Action] = []
        switch problem {
        case .micDenied:
            actions.append(.init(title: "Ouvrir les réglages") { Self.openSettings("Privacy_Microphone") })
        case .speechDenied:
            actions.append(.init(title: "Ouvrir les réglages") { Self.openSettings("Privacy_SpeechRecognition") })
        case .accessibilityMissing, .copiedOnly:
            actions.append(.init(title: "Ouvrir les réglages") { Self.openSettings("Privacy_Accessibility") })
            actions.append(.init(title: "Relancer") { Self.relaunch() })
        case .dictationDisabled:
            actions.append(.init(title: "Ouvrir les réglages") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
            })
        case .silentMic:
            actions.append(.init(title: "Réglages Son") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
            })
        case .hotkeyTaken:
            actions.append(.init(title: "Changer le raccourci") { [weak self] in self?.shortcutWindow.show() })
        case .modelDownloadFailed:
            actions.append(.init(title: "Réessayer") { [weak self] in self?.prepareWhisper(announce: true) })
        case .noSpeech, .recognizerUnavailable, .failed, .modelDownloading, .modelReady:
            break
        }
        let autoHide: TimeInterval? = actions.isEmpty ? 6 : (problem.isPersistent ? nil : 12)
        bubble.show(problem, actions: actions, under: statusItem.button, autoHide: autoHide)
    }

    private static func openSettings(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }

    /// Relance l'appli (macOS ne prend en compte l'autorisation Accessibilité qu'au lancement).
    private static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Dictée

    private func startRecording() {
        bubble.hide()
        do {
            if transcribing { NSSound.beep(); return }   // la phrase précédente est encore en cours
            try dictation.start(engine: effectiveEngine)
            setIcon(recording: true)
        } catch let error as Dictation.StartError {
            NSSound.beep()
            log("échec démarrage : \(error)")
            switch error {
            case .micDenied: showProblem(.micDenied)
            case .speechDenied: showProblem(.speechDenied)
            case .recognizerUnavailable(let lang): showProblem(.recognizerUnavailable(lang))
            case .engine(let message): showProblem(.failed(message))
            }
            refreshHealth()
        } catch {
            NSSound.beep()
            showProblem(.failed(error.localizedDescription))
        }
    }

    private func stopRecording() {
        guard dictation.isRecording else { return }
        setIcon(recording: false)
        dictation.stop { [weak self] outcome in
            guard let self else { return }
            guard outcome.engine == .whisper else { self.deliver(outcome.text, outcome); return }

            if outcome.buffers > 0 && outcome.peak < 0.0005 {
                NSSound.beep(); self.showProblem(.silentMic); return
            }
            self.transcribing = true
            self.setIcon(recording: false)
            self.whisper.transcribe(outcome.samples, model: Settings.whisperModel,
                                    language: Settings.whisperLanguage) { result in
                self.transcribing = false
                self.setIcon(recording: false)
                switch result {
                case .success(let text): self.deliver(text, outcome)
                case .failure(let error):
                    NSSound.beep()
                    self.showProblem(.failed(error.localizedDescription))
                }
            }
        }
    }

    /// Colle le texte reconnu (ou explique pourquoi il n'y en a pas).
    private func deliver(_ text: String, _ outcome: Dictation.Outcome) {
        log("texte final : « \(text) »")
        guard !text.isEmpty else {
            NSSound.beep()
            self.showProblem(self.diagnose(outcome))
            return
        }
        if !AXIsProcessTrusted() {
            log("permission Accessibilité manquante, texte copié seulement")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            NSSound.beep()
            self.showProblem(.copiedOnly)
            self.refreshHealth()
            return
        }
        Paster.paste(text, submit: Settings.autoSubmit)
    }

    /// Explique pourquoi aucun texte n'est sorti.
    private func diagnose(_ outcome: Dictation.Outcome) -> Problem {
        if outcome.buffers > 0 && outcome.peak < 0.0005 { return .silentMic }
        if let error = outcome.error as NSError? {
            if error.domain == "kLSRErrorDomain" && error.code == 201 { return .dictationDisabled }
            if error.domain == "kAFAssistantErrorDomain" && error.code == 1110 { return .noSpeech }
            if error.domain == "kAFAssistantErrorDomain" && (error.code == 1700 || error.code == 1101) {
                return .recognizerUnavailable(Settings.language)
            }
            return .failed("Erreur de reconnaissance : \(error.localizedDescription)")
        }
        return .noSpeech
    }

    // MARK: Menu

    private func rebuildMenu(for shortcut: Shortcut = Settings.shortcut) {
        let menu = NSMenu()
        for problem in persistentProblems {
            let item = NSMenuItem(title: "⚠️ \(problem.title)…", action: #selector(showProblemFromMenu(_:)), keyEquivalent: "")
            item.representedObject = problem.title
            item.target = self
            menu.addItem(item)
        }
        if !persistentProblems.isEmpty { menu.addItem(.separator()) }

        let info = NSMenuItem(title: "Maintenir \(shortcut.label) pour dicter", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        let change = NSMenuItem(title: "Changer le raccourci…", action: #selector(openShortcutSettings), keyEquivalent: ",")
        change.target = self
        menu.addItem(change)
        menu.addItem(.separator())

        for lang in Settings.languages {
            let item = NSMenuItem(title: lang.label, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            item.representedObject = lang.id
            item.state = lang.id == Settings.language ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let engineHeader = NSMenuItem(title: "Reconnaissance", action: nil, keyEquivalent: "")
        engineHeader.isEnabled = false
        menu.addItem(engineHeader)
        for engine in [Engine.whisper, .apple] {
            let item = NSMenuItem(title: engine.label, action: #selector(pickEngine(_:)), keyEquivalent: "")
            item.representedObject = engine.rawValue
            item.state = Settings.engine == engine ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        if Settings.engine == .whisper {
            for model in WhisperModel.allCases {
                let suffix = model.isReady || whisper.downloading == model ? "" : " — à télécharger"
                let item = NSMenuItem(title: "    " + model.label + suffix, action: #selector(pickModel(_:)), keyEquivalent: "")
                item.representedObject = model.rawValue
                item.state = Settings.whisperModel == model ? .on : .off
                item.target = self
                menu.addItem(item)
            }
            if whisper.downloading != nil {
                let item = NSMenuItem(title: "Téléchargement du modèle… \(whisper.progress) %", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
                downloadItem = item
            }
        }
        menu.addItem(.separator())

        let submit = NSMenuItem(title: "Envoyer automatiquement (Entrée)", action: #selector(toggleSubmit), keyEquivalent: "")
        submit.state = Settings.autoSubmit ? .on : .off
        submit.target = self
        menu.addItem(submit)

        let perms = NSMenuItem(title: "Ouvrir les réglages Accessibilité…", action: #selector(openAccessibility), keyEquivalent: "")
        perms.target = self
        menu.addItem(perms)
        let logItem = NSMenuItem(title: "Afficher le journal…", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Relancer JustTalk", action: #selector(relaunchFromMenu), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(NSMenuItem(title: "Quitter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func showProblemFromMenu(_ sender: NSMenuItem) {
        guard let title = sender.representedObject as? String,
              let problem = persistentProblems.first(where: { $0.title == title }) else { return }
        // Laisse le menu se fermer avant d'afficher la bulle.
        DispatchQueue.main.async { self.showProblem(problem) }
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { Settings.language = id }
        rebuildMenu()
    }

    @objc private func pickEngine(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let engine = Engine(rawValue: id) else { return }
        Settings.engine = engine
        rebuildMenu()
        refreshHealth()
        prepareWhisper(announce: true)
    }

    @objc private func pickModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let model = WhisperModel(rawValue: id) else { return }
        Settings.whisperModel = model
        rebuildMenu()
        prepareWhisper(announce: true)
    }

    @objc private func toggleSubmit() {
        Settings.autoSubmit.toggle()
        rebuildMenu()
    }

    @objc private func openShortcutSettings() {
        shortcutWindow.show()
    }

    @objc private func openAccessibility() {
        Self.openSettings("Privacy_Accessibility")
    }

    @objc private func openLog() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/JustTalk.log")
        NSWorkspace.shared.open(url)
    }

    @objc private func relaunchFromMenu() {
        Self.relaunch()
    }
}

// Mode test : JustTalk --transcribe fichier.wav [base|large-v3-turbo-q5_0]
// Transcrit un fichier audio avec Whisper et affiche le texte, sans lancer l'interface.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
    let path = CommandLine.arguments[i + 1]
    let model = (i + 2 < CommandLine.arguments.count ? WhisperModel(rawValue: CommandLine.arguments[i + 2]) : nil)
        ?? Settings.whisperModel
    guard model.isReady else { print("Modèle absent : \(model.file.path)"); exit(1) }
    do {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let resampler = Resampler(from: file.processingFormat) else { print("Audio illisible"); exit(1) }
        try file.read(into: buffer)
        let samples = resampler.convert(buffer)
        let t0 = Date()
        switch WhisperEngine().transcribeNow(samples, model: model, language: Settings.whisperLanguage) {
        case .success(let text):
            print(String(format: "[%@, %.1f s d'audio, %.2f s au total]", model.rawValue,
                         Double(samples.count) / 16000, Date().timeIntervalSince(t0)))
            print(text)
            fflush(stdout); _exit(0)   // _exit : évite le nettoyage de Metal à la sortie
        case .failure(let error):
            print("Erreur : \(error.localizedDescription)"); exit(1)
        }
    } catch {
        print("Erreur : \(error.localizedDescription)"); exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
