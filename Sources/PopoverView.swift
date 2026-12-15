import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum PopoverTab: String, CaseIterable, Identifiable {
    case dictate = "Dictate"
    case settings = "Settings"

    var id: String { rawValue }
}

struct PopoverView: View {
    let controller: AppController
    @State private var selectedTab: PopoverTab = .dictate
    @State private var copiedEntryID: UUID?

    private var settings: SettingsStore { controller.settings }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if hasMissingEssentialPermission {
                permissionBanner
                Divider()
            }

            Group {
                switch selectedTab {
                case .dictate:
                    dictateTab
                case .settings:
                    settingsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 364, height: 472)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            controller.refreshPermissions()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.cyan.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 26, height: 26)
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("WhisperKey")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(statusSubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: $selectedTab) {
                ForEach(PopoverTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 134)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusSubtitle: String {
        switch controller.state {
        case .idle:
            return "\(settings.backend.badgeLabel) · \(settings.hotkeyPreset.displayName)"
        case .listening:
            return "Listening…"
        case .processing:
            return "Transcribing locally…"
        }
    }

    // MARK: - Permissions Banner

    private var hasMissingEssentialPermission: Bool {
        if !controller.micGranted { return true }
        if settings.backend == .appleOnDevice && !controller.speechGranted { return true }
        if settings.autoPaste && !controller.accessibilityGranted { return true }
        return false
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)

            Text(missingPermissionSummary)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Spacer(minLength: 4)

            Button("Fix") {
                if !controller.micGranted || (settings.backend == .appleOnDevice && !controller.speechGranted) {
                    Task { await controller.requestMissingPermissions() }
                } else if settings.autoPaste && !controller.accessibilityGranted {
                    TextInjector.requestAccessibilityPrompt()
                    TextInjector.openAccessibilitySettings()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    private var missingPermissionSummary: String {
        if !controller.micGranted {
            return "Microphone access is needed for voice dictation."
        }
        if settings.backend == .appleOnDevice && !controller.speechGranted {
            return "Speech Recognition permission is required for Apple On-Device."
        }
        return "Enable Accessibility permission for automatic ⌘V pasting."
    }

    // MARK: - Dictate Tab

    private var dictateTab: some View {
        VStack(spacing: 0) {
            controlCard
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)

            if let error = controller.lastError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        controller.lastError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            HStack {
                Text("RECENT TRANSCRIPTS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.6)

                Spacer()

                if !settings.history.isEmpty {
                    Text("\(settings.history.count)/\(SettingsStore.maxHistoryCount)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)

                    Button("Clear") {
                        settings.clearHistory()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            if settings.history.isEmpty {
                emptyHistoryView
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(settings.history) { entry in
                            historyRow(entry)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var controlCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    controller.toggleDictation()
                } label: {
                    HStack(spacing: 8) {
                        Group {
                            switch controller.state {
                            case .idle:
                                Image(systemName: "mic.fill")
                            case .listening:
                                Image(systemName: "stop.fill")
                            case .processing:
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))

                        Text(primaryButtonTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(primaryButtonColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(controller.state == .processing)

                if controller.state == .listening {
                    Button {
                        controller.cancelDictation()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel dictation (Esc)")
                }
            }

            if controller.state == .listening {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [.cyan, .accentColor],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(8, geo.size.width * controller.liveLevel))
                                .animation(.easeOut(duration: 0.08), value: controller.liveLevel)
                        }
                    }
                    .frame(height: 5)

                    if !controller.partialTranscript.isEmpty {
                        Text(controller.partialTranscript)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.head)
                    }
                }
            }

            HStack(spacing: 8) {
                Picker("Mode", selection: Bindable(settings).activationMode) {
                    ForEach(ActivationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: settings.activationMode) { _, _ in
                    controller.applyHotkeyConfiguration()
                }

                Picker("Language", selection: Bindable(settings).language) {
                    ForEach(DictationLanguage.allCases) { lang in
                        Text(lang.shortLabel).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 74)
            }
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var primaryButtonTitle: String {
        switch controller.state {
        case .idle:
            return "Start Dictation  (\(settings.hotkeyPreset.displayName))"
        case .listening:
            return "Stop & Transcribe"
        case .processing:
            return "Transcribing…"
        }
    }

    private var primaryButtonColor: Color {
        switch controller.state {
        case .idle:
            return .accentColor
        case .listening:
            return .red
        case .processing:
            return .secondary
        }
    }

    private var emptyHistoryView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "text.bubble")
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text("No transcriptions yet")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Press \(settings.hotkeyPreset.displayName) anywhere to dictate locally.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func historyRow(_ entry: TranscriptEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Text(entry.timestamp, style: .relative)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                Text("·")
                    .foregroundStyle(.tertiary)

                Text(String(format: "%.1fs", entry.duration))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)

                Text(entry.languageLabel)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                Spacer()

                Button {
                    controller.copyEntry(entry)
                    copiedEntryID = entry.id
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1200))
                        if copiedEntryID == entry.id {
                            copiedEntryID = nil
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                        Text(copiedEntryID == entry.id ? "Copied" : "Copy")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(copiedEntryID == entry.id ? Color.green : Color.accentColor)
                }
                .buttonStyle(.plain)

                Button {
                    settings.deleteEntry(id: entry.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Delete entry")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: - Settings Tab

    private var settingsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                settingsSection("SHORTCUT & INPUT") {
                    settingsRow("Global Hotkey") {
                        Picker("", selection: Bindable(settings).hotkeyPreset) {
                            ForEach(HotkeyPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 132)
                        .onChange(of: settings.hotkeyPreset) { _, _ in
                            controller.applyHotkeyConfiguration()
                        }
                    }

                    settingsRow("Activation") {
                        Picker("", selection: Bindable(settings).activationMode) {
                            ForEach(ActivationMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 132)
                        .onChange(of: settings.activationMode) { _, _ in
                            controller.applyHotkeyConfiguration()
                        }
                    }

                    settingsRow("Language") {
                        Picker("", selection: Bindable(settings).language) {
                            ForEach(DictationLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 132)
                    }

                    Toggle("Subtle sound feedback", isOn: Bindable(settings).soundEffects)
                        .font(.system(size: 12))
                }

                settingsSection("OUTPUT & CLIPBOARD") {
                    Toggle("Auto-paste into active app (⌘V)", isOn: Bindable(settings).autoPaste)
                        .font(.system(size: 12))

                    Toggle("Restore previous clipboard after paste", isOn: Bindable(settings).restoreClipboard)
                        .font(.system(size: 12))
                        .disabled(!settings.autoPaste)
                        .opacity(settings.autoPaste ? 1 : 0.5)
                }

                settingsSection("TRANSCRIPTION ENGINE") {
                    Picker("Backend", selection: Bindable(settings).backend) {
                        ForEach(TranscriptionBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if settings.backend == .appleOnDevice {
                        Text("Uses macOS on-device speech recognition (`requiresOnDeviceRecognition = true`). Audio never leaves your Mac.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("whisper-cli binary")
                                        .font(.system(size: 11, weight: .medium))
                                    Spacer()
                                    statusDot(ok: settings.isWhisperBinaryAvailable)
                                    Button("Auto-Detect") {
                                        settings.detectWhisperBinary()
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10.5))
                                }
                                TextField("/opt/homebrew/bin/whisper-cli", text: Bindable(settings).whisperBinaryPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("GGML model (.bin)")
                                        .font(.system(size: 11, weight: .medium))
                                    Spacer()
                                    statusDot(ok: settings.isWhisperModelAvailable)
                                    Button("Browse…") {
                                        browseForWhisperModel()
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10.5))
                                }
                                TextField("~/Library/Application Support/WhisperKey/models/ggml-base.bin", text: Bindable(settings).whisperModelPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                            }
                        }
                    }
                }

                settingsSection("PERMISSIONS") {
                    permissionRow(
                        title: "Microphone",
                        granted: controller.micGranted,
                        actionTitle: controller.micGranted ? "Granted" : "Open"
                    ) {
                        Task {
                            let ok = await AudioTranscriber.requestMicrophoneAccess()
                            controller.refreshPermissions()
                            if !ok { AudioTranscriber.openMicrophoneSettings() }
                        }
                    }

                    permissionRow(
                        title: "Speech Recognition",
                        granted: controller.speechGranted,
                        actionTitle: controller.speechGranted ? "Granted" : "Open"
                    ) {
                        Task {
                            let ok = await AudioTranscriber.requestSpeechAccess()
                            controller.refreshPermissions()
                            if !ok { AudioTranscriber.openSpeechSettings() }
                        }
                    }

                    permissionRow(
                        title: "Accessibility (Auto-Paste)",
                        granted: controller.accessibilityGranted,
                        actionTitle: controller.accessibilityGranted ? "Granted" : "Open"
                    ) {
                        TextInjector.requestAccessibilityPrompt()
                        TextInjector.openAccessibilitySettings()
                        controller.refreshPermissions()
                    }
                }
            }
            .padding(12)
        }
    }

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.6)

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
        }
    }

    private func settingsRow<Control: View>(
        _ title: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            control()
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            statusDot(ok: granted)
            Text(title)
                .font(.system(size: 12))
            Spacer()
            if granted {
                Text("Granted")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
    }

    private func statusDot(ok: Bool) -> some View {
        Circle()
            .fill(ok ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
    }

    private func browseForWhisperModel() {
        let panel = NSOpenPanel()
        panel.title = "Select whisper.cpp GGML Model"
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            settings.whisperModelPath = url.path
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
                Text("100% Local · No Cloud")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Quit") {
                controller.quitApp()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
