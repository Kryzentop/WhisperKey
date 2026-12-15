import Foundation
import Observation

enum DictationLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case english = "en-US"
    case french = "fr-FR"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto (System)"
        case .english: return "English (US)"
        case .french: return "Français (FR)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .english: return "EN"
        case .french: return "FR"
        }
    }

    var locale: Locale {
        switch self {
        case .auto:
            return Locale.autoupdatingCurrent
        case .english:
            return Locale(identifier: "en-US")
        case .french:
            return Locale(identifier: "fr-FR")
        }
    }

    var whisperLanguageCode: String {
        switch self {
        case .auto: return "auto"
        case .english: return "en"
        case .french: return "fr"
        }
    }
}

enum ActivationMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case toggle = "toggle"
    case pushToTalk = "push_to_talk"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .toggle: return "Toggle"
        case .pushToTalk: return "Push-to-Talk"
        }
    }

    var descriptionText: String {
        switch self {
        case .toggle: return "Press once to start, press again to stop"
        case .pushToTalk: return "Hold hotkey while speaking, release to paste"
        }
    }
}

enum TranscriptionBackend: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleOnDevice = "apple_on_device"
    case whisperCpp = "whisper_cpp"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOnDevice: return "Apple On-Device"
        case .whisperCpp: return "whisper.cpp CLI"
        }
    }

    var badgeLabel: String {
        switch self {
        case .appleOnDevice: return "On-Device"
        case .whisperCpp: return "whisper.cpp"
        }
    }
}

enum HotkeyPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case optionSpace = "option_space"
    case controlSpace = "control_space"
    case optionReturn = "option_return"
    case commandShiftSpace = "cmd_shift_space"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .controlSpace: return "⌃ Space"
        case .optionReturn: return "⌥ Return"
        case .commandShiftSpace: return "⌘⇧ Space"
        }
    }
}

struct TranscriptEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let text: String
    let timestamp: Date
    let duration: TimeInterval
    let backend: TranscriptionBackend
    let languageLabel: String

    init(
        id: UUID = UUID(),
        text: String,
        timestamp: Date = Date(),
        duration: TimeInterval,
        backend: TranscriptionBackend,
        languageLabel: String
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.duration = duration
        self.backend = backend
        self.languageLabel = languageLabel
    }
}

@MainActor
@Observable
final class SettingsStore {
    static let maxHistoryCount = 25

    private enum Keys {
        static let language = "wk.language"
        static let activationMode = "wk.activationMode"
        static let backend = "wk.backend"
        static let hotkeyPreset = "wk.hotkeyPreset"
        static let autoPaste = "wk.autoPaste"
        static let restoreClipboard = "wk.restoreClipboard"
        static let soundEffects = "wk.soundEffects"
        static let whisperBinaryPath = "wk.whisperBinaryPath"
        static let whisperModelPath = "wk.whisperModelPath"
        static let history = "wk.history"
    }

    private let defaults: UserDefaults

    var language: DictationLanguage {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }

    var activationMode: ActivationMode {
        didSet { defaults.set(activationMode.rawValue, forKey: Keys.activationMode) }
    }

    var backend: TranscriptionBackend {
        didSet { defaults.set(backend.rawValue, forKey: Keys.backend) }
    }

    var hotkeyPreset: HotkeyPreset {
        didSet { defaults.set(hotkeyPreset.rawValue, forKey: Keys.hotkeyPreset) }
    }

    var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: Keys.autoPaste) }
    }

    var restoreClipboard: Bool {
        didSet { defaults.set(restoreClipboard, forKey: Keys.restoreClipboard) }
    }

    var soundEffects: Bool {
        didSet { defaults.set(soundEffects, forKey: Keys.soundEffects) }
    }

    var whisperBinaryPath: String {
        didSet { defaults.set(whisperBinaryPath, forKey: Keys.whisperBinaryPath) }
    }

    var whisperModelPath: String {
        didSet { defaults.set(whisperModelPath, forKey: Keys.whisperModelPath) }
    }

    private(set) var history: [TranscriptEntry] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let raw = defaults.string(forKey: Keys.language),
           let value = DictationLanguage(rawValue: raw) {
            self.language = value
        } else {
            self.language = .auto
        }

        if let raw = defaults.string(forKey: Keys.activationMode),
           let value = ActivationMode(rawValue: raw) {
            self.activationMode = value
        } else {
            self.activationMode = .toggle
        }

        if let raw = defaults.string(forKey: Keys.backend),
           let value = TranscriptionBackend(rawValue: raw) {
            self.backend = value
        } else {
            self.backend = .appleOnDevice
        }

        if let raw = defaults.string(forKey: Keys.hotkeyPreset),
           let value = HotkeyPreset(rawValue: raw) {
            self.hotkeyPreset = value
        } else {
            self.hotkeyPreset = .optionSpace
        }

        if defaults.object(forKey: Keys.autoPaste) != nil {
            self.autoPaste = defaults.bool(forKey: Keys.autoPaste)
        } else {
            self.autoPaste = true
        }

        if defaults.object(forKey: Keys.restoreClipboard) != nil {
            self.restoreClipboard = defaults.bool(forKey: Keys.restoreClipboard)
        } else {
            self.restoreClipboard = true
        }

        if defaults.object(forKey: Keys.soundEffects) != nil {
            self.soundEffects = defaults.bool(forKey: Keys.soundEffects)
        } else {
            self.soundEffects = true
        }

        self.whisperBinaryPath = defaults.string(forKey: Keys.whisperBinaryPath)
            ?? Self.defaultWhisperBinaryPath()

        self.whisperModelPath = defaults.string(forKey: Keys.whisperModelPath)
            ?? Self.defaultWhisperModelPath()

        self.history = Self.loadHistory(from: defaults)
    }

    var isWhisperBinaryAvailable: Bool {
        let path = expandedPath(whisperBinaryPath)
        return FileManager.default.isExecutableFile(atPath: path)
    }

    var isWhisperModelAvailable: Bool {
        let path = expandedPath(whisperModelPath)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    func expandedPath(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    func addEntry(text: String, duration: TimeInterval, backend: TranscriptionBackend, language: DictationLanguage) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let entry = TranscriptEntry(
            text: trimmed,
            timestamp: Date(),
            duration: max(0.1, duration),
            backend: backend,
            languageLabel: language.shortLabel
        )

        history.insert(entry, at: 0)
        if history.count > Self.maxHistoryCount {
            history = Array(history.prefix(Self.maxHistoryCount))
        }
        saveHistory()
    }

    func deleteEntry(id: UUID) {
        history.removeAll { $0.id == id }
        saveHistory()
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
    }

    @discardableResult
    func detectWhisperBinary() -> Bool {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp",
            "/usr/local/bin/whisper-cpp",
            "\(NSHomeDirectory())/.local/bin/whisper-cli"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            whisperBinaryPath = path
            return true
        }
        return false
    }

    private func saveHistory() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Keys.history)
    }

    private static func loadHistory(from defaults: UserDefaults) -> [TranscriptEntry] {
        guard let data = defaults.data(forKey: Keys.history),
              let decoded = try? JSONDecoder().decode([TranscriptEntry].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(maxHistoryCount))
    }

    private static func defaultWhisperBinaryPath() -> String {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/opt/homebrew/bin/whisper-cli"
    }

    private static func defaultWhisperModelPath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let fallback = "\(NSHomeDirectory())/Library/Application Support/WhisperKey/models/ggml-base.bin"
        guard let dir = appSupport else { return fallback }
        return dir.appendingPathComponent("WhisperKey/models/ggml-base.bin").path
    }
}
