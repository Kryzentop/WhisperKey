import AppKit
@preconcurrency import AVFoundation
import Foundation
import os
@preconcurrency import Speech

enum TranscriberError: LocalizedError, Sendable {
    case microphoneDenied
    case speechRecognitionDenied
    case recognizerUnavailable(String)
    case onDeviceUnavailable(String)
    case noAudioInput
    case audioEngineFailed(String)
    case whisperBinaryNotFound(String)
    case whisperModelNotFound(String)
    case whisperProcessFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Microphone permission is required. Enable it in System Settings → Privacy & Security → Microphone."
        case .speechRecognitionDenied:
            return "Speech Recognition permission is required. Enable it in System Settings → Privacy & Security → Speech Recognition."
        case .recognizerUnavailable(let locale):
            return "Speech recognizer is currently unavailable for \(locale)."
        case .onDeviceUnavailable(let locale):
            return "On-device speech model for \(locale) is not available on this Mac. Enable Dictation for this language in System Settings → Keyboard, or use the whisper.cpp backend."
        case .noAudioInput:
            return "No active microphone input device detected."
        case .audioEngineFailed(let detail):
            return "Audio capture failed: \(detail)"
        case .whisperBinaryNotFound(let path):
            return "whisper.cpp CLI binary not found or not executable at: \(path)"
        case .whisperModelNotFound(let path):
            return "whisper.cpp GGML model not found at: \(path)"
        case .whisperProcessFailed(let detail):
            return "whisper.cpp failed: \(detail)"
        }
    }
}

private final class AudioTapSink: @unchecked Sendable {
    private struct State {
        var speechRequest: SFSpeechAudioBufferRecognitionRequest?
        var wavFile: AVAudioFile?
        var converter: AVAudioConverter?
        var targetFormat: AVAudioFormat?
        var lastLevelEmit: CFAbsoluteTime = 0
        var active: Bool = true
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    private let onLevel: @Sendable (Float) -> Void

    init(
        speechRequest: SFSpeechAudioBufferRecognitionRequest?,
        wavFile: AVAudioFile?,
        converter: AVAudioConverter?,
        targetFormat: AVAudioFormat?,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.onLevel = onLevel
        lock.withLock { state in
            state.speechRequest = speechRequest
            state.wavFile = wavFile
            state.converter = converter
            state.targetFormat = targetFormat
        }
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let level = Self.computeNormalizedRMS(buffer)
        let now = CFAbsoluteTimeGetCurrent()

        let shouldEmit: Bool = lock.withLock { state in
            guard state.active else { return false }

            var emit = false
            if now - state.lastLevelEmit >= 0.032 {
                state.lastLevelEmit = now
                emit = true
            }

            if let request = state.speechRequest {
                request.append(buffer)
            }

            if let wavFile = state.wavFile,
               let converter = state.converter,
               let targetFormat = state.targetFormat {
                Self.writeConvertedBuffer(
                    buffer,
                    converter: converter,
                    targetFormat: targetFormat,
                    to: wavFile
                )
            }

            return emit
        }

        if shouldEmit {
            onLevel(level)
        }
    }

    func close() {
        lock.withLock { state in
            state.active = false
            state.speechRequest = nil
            state.wavFile = nil
            state.converter = nil
            state.targetFormat = nil
        }
    }

    private static func computeNormalizedRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }

        var sumSquares: Float = 0
        if let floatData = buffer.floatChannelData {
            let channel = floatData[0]
            for i in 0..<frameCount {
                let sample = channel[i]
                sumSquares += sample * sample
            }
        } else if let int16Data = buffer.int16ChannelData {
            let channel = int16Data[0]
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<frameCount {
                let sample = Float(channel[i]) * scale
                sumSquares += sample * sample
            }
        } else {
            return 0
        }

        let rms = sqrt(sumSquares / Float(frameCount))
        let db = 20.0 * log10(max(rms, 1e-6))
        // Map -54 dB .. -8 dB into 0 .. 1 with a smooth perceptual curve.
        let minDb: Float = -54.0
        let maxDb: Float = -8.0
        let linear = max(0, min(1, (db - minDb) / (maxDb - minDb)))
        return pow(linear, 1.35)
    }

    private static func writeConvertedBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        to wavFile: AVAudioFile
    ) {
        let ratio = targetFormat.sampleRate / inputBuffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(outputCapacity, 64)
        ) else {
            return
        }

        var error: NSError?
        var inputConsumed = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if inputConsumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputConsumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status != .error, error == nil, outputBuffer.frameLength > 0 {
            try? wavFile.write(from: outputBuffer)
        }
    }
}

@MainActor
final class AudioTranscriber {
    var onAudioLevel: (@MainActor (Float) -> Void)?
    var onPartialTranscript: (@MainActor (String) -> Void)?

    private(set) var isRecording = false

    private var audioEngine: AVAudioEngine?
    private var tapSink: AudioTapSink?
    private var activeBackend: TranscriptionBackend = .appleOnDevice
    private var activeLanguage: DictationLanguage = .auto

    // Apple Speech state
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestAppleTranscript: String = ""
    private var appleFinalContinuation: CheckedContinuation<String, Never>?
    private var sessionToken: UUID = UUID()

    // whisper.cpp state
    private var pendingWavURL: URL?
    private var whisperBinaryPath: String = ""
    private var whisperModelPath: String = ""

    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static var speechStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static func requestMicrophoneAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    static func requestSpeechAccess() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { newStatus in
                    continuation.resume(returning: newStatus == .authorized)
                }
            }
        default:
            return false
        }
    }

    static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openSpeechSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
            NSWorkspace.shared.open(url)
        }
    }

    func startRecording(
        backend: TranscriptionBackend,
        language: DictationLanguage,
        whisperBinaryPath: String,
        whisperModelPath: String
    ) async throws {
        if isRecording {
            cancelRecording()
        }

        guard await Self.requestMicrophoneAccess() else {
            throw TranscriberError.microphoneDenied
        }

        activeBackend = backend
        activeLanguage = language
        latestAppleTranscript = ""
        sessionToken = UUID()
        let currentToken = sessionToken

        switch backend {
        case .appleOnDevice:
            guard await Self.requestSpeechAccess() else {
                throw TranscriberError.speechRecognitionDenied
            }
            try startAppleOnDeviceSession(language: language, token: currentToken)

        case .whisperCpp:
            let expandedBinary = (whisperBinaryPath as NSString).expandingTildeInPath
            let expandedModel = (whisperModelPath as NSString).expandingTildeInPath
            guard FileManager.default.isExecutableFile(atPath: expandedBinary) else {
                throw TranscriberError.whisperBinaryNotFound(whisperBinaryPath)
            }
            guard FileManager.default.fileExists(atPath: expandedModel) else {
                throw TranscriberError.whisperModelNotFound(whisperModelPath)
            }
            self.whisperBinaryPath = expandedBinary
            self.whisperModelPath = expandedModel
            try startWhisperCppSession()
        }

        isRecording = true
    }

    func stopAndTranscribe() async throws -> String {
        guard isRecording else { return "" }
        isRecording = false

        stopAudioEngineAndCloseSink()

        switch activeBackend {
        case .appleOnDevice:
            recognitionRequest?.endAudio()
            let finalText = await awaitAppleFinalTranscript()
            cleanupAppleRecognition()
            return finalText.trimmingCharacters(in: .whitespacesAndNewlines)

        case .whisperCpp:
            guard let wavURL = pendingWavURL else { return "" }
            pendingWavURL = nil
            let binaryPath = whisperBinaryPath
            let modelPath = whisperModelPath
            let langCode = activeLanguage.whisperLanguageCode

            defer {
                try? FileManager.default.removeItem(at: wavURL)
            }

            let output = try await Self.runWhisperCLI(
                binaryPath: binaryPath,
                modelPath: modelPath,
                wavURL: wavURL,
                languageCode: langCode
            )
            return output
        }
    }

    func cancelRecording() {
        isRecording = false
        sessionToken = UUID()
        stopAudioEngineAndCloseSink()
        cleanupAppleRecognition()
        if let wavURL = pendingWavURL {
            pendingWavURL = nil
            try? FileManager.default.removeItem(at: wavURL)
        }
    }

    // MARK: - Apple On-Device Session

    private func startAppleOnDeviceSession(language: DictationLanguage, token: UUID) throws {
        let locale = language.locale
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw TranscriberError.recognizerUnavailable(locale.identifier)
        }
        guard recognizer.isAvailable else {
            throw TranscriberError.recognizerUnavailable(locale.identifier)
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw TranscriberError.onDeviceUnavailable(locale.identifier)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw TranscriberError.noAudioInput
        }

        let sink = AudioTapSink(
            speechRequest: request,
            wavFile: nil,
            converter: nil,
            targetFormat: nil
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.onAudioLevel?(level)
            }
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            sink.process(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            sink.close()
            throw TranscriberError.audioEngineFailed(error.localizedDescription)
        }

        self.speechRecognizer = recognizer
        self.recognitionRequest = request
        self.audioEngine = engine
        self.tapSink = sink

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)

            Task { @MainActor [weak self] in
                guard let self, self.sessionToken == token else { return }
                if let text, !text.isEmpty {
                    self.latestAppleTranscript = text
                    self.onPartialTranscript?(text)
                }
                if isFinal || hasError {
                    self.resumeAppleFinalContinuationIfWaiting()
                }
            }
        }
    }

    private func awaitAppleFinalTranscript() async -> String {
        guard recognitionTask != nil else { return latestAppleTranscript }

        return await withCheckedContinuation { continuation in
            self.appleFinalContinuation = continuation
            let currentToken = self.sessionToken

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard let self, self.sessionToken == currentToken else { return }
                self.resumeAppleFinalContinuationIfWaiting()
            }
        }
    }

    private func resumeAppleFinalContinuationIfWaiting() {
        if let continuation = appleFinalContinuation {
            appleFinalContinuation = nil
            continuation.resume(returning: latestAppleTranscript)
        }
    }

    private func cleanupAppleRecognition() {
        resumeAppleFinalContinuationIfWaiting()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        speechRecognizer = nil
    }

    // MARK: - whisper.cpp Session

    private func startWhisperCppSession() throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw TranscriberError.noAudioInput
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw TranscriberError.audioEngineFailed("Could not initialize 16kHz PCM format.")
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw TranscriberError.audioEngineFailed("Could not create audio sample rate converter.")
        }

        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisperkey-\(UUID().uuidString).wav")

        let wavFile: AVAudioFile
        do {
            wavFile = try AVAudioFile(
                forWriting: wavURL,
                settings: targetFormat.settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
        } catch {
            throw TranscriberError.audioEngineFailed("Could not create temporary WAV file: \(error.localizedDescription)")
        }

        let sink = AudioTapSink(
            speechRequest: nil,
            wavFile: wavFile,
            converter: converter,
            targetFormat: targetFormat
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.onAudioLevel?(level)
            }
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            sink.process(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            sink.close()
            try? FileManager.default.removeItem(at: wavURL)
            throw TranscriberError.audioEngineFailed(error.localizedDescription)
        }

        self.pendingWavURL = wavURL
        self.audioEngine = engine
        self.tapSink = sink
    }

    private func stopAudioEngineAndCloseSink() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        tapSink?.close()
        tapSink = nil
    }

    private nonisolated static func runWhisperCLI(
        binaryPath: String,
        modelPath: String,
        wavURL: URL,
        languageCode: String
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = try executeWhisperProcessSync(
                        binaryPath: binaryPath,
                        modelPath: modelPath,
                        wavURL: wavURL,
                        languageCode: languageCode
                    )
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func executeWhisperProcessSync(
        binaryPath: String,
        modelPath: String,
        wavURL: URL,
        languageCode: String
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)

        var args = [
            "-m", modelPath,
            "-f", wavURL.path,
            "-nt",
            "-np"
        ]
        if !languageCode.isEmpty {
            args.append(contentsOf: ["-l", languageCode])
        }
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw TranscriberError.whisperProcessFailed(error.localizedDescription)
        }

        let group = DispatchGroup()
        let stdoutBox = OSAllocatedUnfairLock<Data>(initialState: Data())
        let stderrBox = OSAllocatedUnfairLock<Data>(initialState: Data())

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            stdoutBox.withLock { $0 = data }
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.withLock { $0 = data }
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        let stdoutData = stdoutBox.withLock { $0 }
        let stderrData = stderrBox.withLock { $0 }

        let stdoutText = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            let reason = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TranscriberError.whisperProcessFailed(
                reason.isEmpty ? "Exit code \(process.terminationStatus)" : reason
            )
        }

        let cleaned = stdoutText
            .replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return cleaned
    }
}
