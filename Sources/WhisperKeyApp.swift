import AppKit
import Observation
import SwiftUI

enum AppDictationState: Equatable, Sendable {
    case idle
    case listening
    case processing
}

@MainActor
@Observable
final class AppController {
    let settings = SettingsStore()
    let hud = HUDPanelController()

    private let transcriber = AudioTranscriber()
    private let hotkeyManager = HotkeyManager()
    private let textInjector = TextInjector()

    private(set) var state: AppDictationState = .idle {
        didSet { onStateChanged?(state) }
    }

    var partialTranscript: String = ""
    var lastError: String?
    var liveLevel: CGFloat = 0

    var micGranted: Bool = false
    var speechGranted: Bool = false
    var accessibilityGranted: Bool = false
    var hotkeyRegistered: Bool = false

    var onStateChanged: (@MainActor (AppDictationState) -> Void)?
    var onClosePopoverRequested: (@MainActor () -> Void)?

    private var recordingStartTime: Date?
    private var elapsedTimerTask: Task<Void, Never>?

    func start() {
        transcriber.onAudioLevel = { [weak self] level in
            guard let self, self.state == .listening else { return }
            self.liveLevel = CGFloat(level)
            self.hud.viewModel.pushAudioLevel(level)
        }

        transcriber.onPartialTranscript = { [weak self] partial in
            guard let self, self.state == .listening else { return }
            self.partialTranscript = partial
            self.hud.viewModel.partialTranscript = partial
        }

        hud.viewModel.onCancel = { [weak self] in
            self?.cancelDictation()
        }

        hud.viewModel.onStop = { [weak self] in
            self?.stopDictation()
        }

        hotkeyManager.onToggle = { [weak self] in
            self?.toggleDictation()
        }

        hotkeyManager.onPushStart = { [weak self] in
            self?.startDictation()
        }

        hotkeyManager.onPushEnd = { [weak self] in
            self?.stopDictation()
        }

        hotkeyManager.onEscapePressed = { [weak self] in
            self?.cancelDictation()
        }

        refreshPermissions()
        applyHotkeyConfiguration()
    }

    func shutdown() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
        transcriber.cancelRecording()
        hotkeyManager.unregister()
        hud.hide()
    }

    func refreshPermissions() {
        micGranted = (AudioTranscriber.microphoneStatus == .authorized)
        speechGranted = (AudioTranscriber.speechStatus == .authorized)
        accessibilityGranted = TextInjector.isAccessibilityGranted
    }

    func requestMissingPermissions() async {
        if !micGranted {
            _ = await AudioTranscriber.requestMicrophoneAccess()
        }
        if settings.backend == .appleOnDevice && !speechGranted {
            _ = await AudioTranscriber.requestSpeechAccess()
        }
        refreshPermissions()
    }

    func applyHotkeyConfiguration() {
        hotkeyManager.configure(preset: settings.hotkeyPreset, mode: settings.activationMode)
        hotkeyRegistered = hotkeyManager.isRegistered
    }

    func toggleDictation() {
        switch state {
        case .idle:
            startDictation()
        case .listening:
            stopDictation()
        case .processing:
            break
        }
    }

    func startDictation() {
        guard state == .idle else { return }

        lastError = nil
        partialTranscript = ""
        liveLevel = 0

        let backend = settings.backend
        let language = settings.language
        let binaryPath = settings.whisperBinaryPath
        let modelPath = settings.whisperModelPath
        let shortcutHint = settings.hotkeyPreset.displayName

        Task { @MainActor in
            do {
                try await transcriber.startRecording(
                    backend: backend,
                    language: language,
                    whisperBinaryPath: binaryPath,
                    whisperModelPath: modelPath
                )

                refreshPermissions()
                state = .listening
                recordingStartTime = Date()
                hotkeyManager.setEscapeMonitoringEnabled(true)
                hud.showListening(backendLabel: backend.badgeLabel, shortcutHint: shortcutHint)
                playSound("Tink")
                startElapsedTimer()
            } catch {
                refreshPermissions()
                state = .idle
                let message = error.localizedDescription
                lastError = message
                playSound("Basso")
                hud.showToast(message: message, isError: true)
            }
        }
    }

    func stopDictation() {
        guard state == .listening else { return }

        stopElapsedTimer()
        hotkeyManager.setEscapeMonitoringEnabled(false)
        state = .processing
        hud.showProcessing()

        let duration = recordingStartTime.map { Date().timeIntervalSince($0) } ?? 0.5
        recordingStartTime = nil

        let backend = settings.backend
        let language = settings.language
        let autoPaste = settings.autoPaste
        let restoreClipboard = settings.restoreClipboard

        Task { @MainActor in
            do {
                let transcript = try await transcriber.stopAndTranscribe()
                state = .idle
                partialTranscript = ""
                liveLevel = 0

                guard !transcript.isEmpty else {
                    hud.showToast(message: "No speech detected", isError: false, duration: 1.0)
                    return
                }

                settings.addEntry(
                    text: transcript,
                    duration: duration,
                    backend: backend,
                    language: language
                )

                // If the popover is currently open and auto-paste is enabled, close it so focus returns to the previous app.
                if autoPaste {
                    onClosePopoverRequested?()
                }

                let result = await textInjector.inject(
                    transcript,
                    autoPaste: autoPaste,
                    restoreClipboard: restoreClipboard
                )

                playSound("Pop")
                switch result {
                case .pasted:
                    hud.showToast(message: "Pasted", isError: false)
                case .copiedOnly:
                    hud.showToast(message: "Copied to clipboard", isError: false)
                case .copiedMissingAccessibility:
                    refreshPermissions()
                    hud.showToast(message: "Copied (enable Accessibility for auto-paste)", isError: true, duration: 2.4)
                }
            } catch {
                state = .idle
                partialTranscript = ""
                liveLevel = 0
                let message = error.localizedDescription
                lastError = message
                playSound("Basso")
                hud.showToast(message: message, isError: true)
            }
        }
    }

    func cancelDictation() {
        guard state == .listening else { return }
        stopElapsedTimer()
        hotkeyManager.setEscapeMonitoringEnabled(false)
        transcriber.cancelRecording()
        recordingStartTime = nil
        partialTranscript = ""
        liveLevel = 0
        state = .idle
        playSound("Basso")
        hud.hide()
    }

    func copyEntry(_ entry: TranscriptEntry) {
        textInjector.copyToClipboard(entry.text)
    }

    func copyLastTranscript() {
        guard let latest = settings.history.first else { return }
        textInjector.copyToClipboard(latest.text)
        hud.showToast(message: "Copied last transcript", isError: false)
    }

    func quitApp() {
        shutdown()
        NSApp.terminate(nil)
    }

    private func startElapsedTimer() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .listening, let start = self.recordingStartTime else {
                    break
                }
                self.hud.viewModel.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
    }

    private func playSound(_ name: String) {
        guard settings.soundEffects else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let controller = AppController()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        setupPopover()

        controller.onStateChanged = { [weak self] state in
            self?.updateStatusIcon(for: state)
        }
        controller.onClosePopoverRequested = { [weak self] in
            if self?.popover.isShown == true {
                self?.popover.performClose(nil)
            }
        }

        controller.start()
        updateStatusIcon(for: controller.state)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "WhisperKey — Local Voice Dictation"
        }
        statusItem = item
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 364, height: 472)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: PopoverView(controller: controller)
        )
    }

    private func updateStatusIcon(for state: AppDictationState) {
        guard let button = statusItem?.button else { return }

        switch state {
        case .idle:
            let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "WhisperKey")
            image?.isTemplate = true
            button.image = image
            button.contentTintColor = nil

        case .listening:
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed, .labelColor])
            let image = NSImage(systemSymbolName: "waveform.badge.mic", accessibilityDescription: "Listening")?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
            button.image = image

        case .processing:
            let image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Transcribing")
            image?.isTemplate = true
            button.image = image
            button.contentTintColor = nil
        }
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            controller.refreshPermissions()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu() {
        if popover.isShown {
            popover.performClose(nil)
        }

        let menu = NSMenu()

        let toggleTitle = controller.state == .listening
            ? "Stop Dictation"
            : "Start Dictation (\(controller.settings.hotkeyPreset.displayName))"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleDictation), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        if !controller.settings.history.isEmpty {
            let copyItem = NSMenuItem(title: "Copy Last Transcript", action: #selector(menuCopyLast), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open WhisperKey", action: #selector(menuOpenPopover), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit WhisperKey", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuToggleDictation() {
        controller.toggleDictation()
    }

    @objc private func menuCopyLast() {
        controller.copyLastTranscript()
    }

    @objc private func menuOpenPopover() {
        togglePopover()
    }

    @objc private func menuQuit() {
        controller.quitApp()
    }

    func popoverWillShow(_ notification: Notification) {
        controller.refreshPermissions()
    }
}

@main
struct WhisperKeyApplication {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
