import AppKit
import Observation
import SwiftUI

enum HUDPhase: Equatable {
    case hidden
    case listening
    case processing
    case toast(message: String, isError: Bool)
}

@MainActor
@Observable
final class HUDViewModel {
    static let barCount = 24

    var phase: HUDPhase = .hidden
    var levels: [CGFloat] = Array(repeating: 0.06, count: HUDViewModel.barCount)
    var partialTranscript: String = ""
    var elapsedSeconds: TimeInterval = 0
    var backendLabel: String = "On-Device"
    var shortcutHint: String = "⌥ Space"
    var onCancel: (@MainActor () -> Void)?
    var onStop: (@MainActor () -> Void)?

    func pushAudioLevel(_ normalizedLevel: Float) {
        let clamped = CGFloat(max(0.05, min(1.0, normalizedLevel)))
        if levels.count >= Self.barCount {
            levels.removeFirst()
        }
        levels.append(clamped)
    }

    func resetLevels() {
        levels = Array(repeating: 0.06, count: Self.barCount)
    }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class HUDPanelController {
    let viewModel = HUDViewModel()

    private var panel: NonActivatingHUDPanel?
    private var hostingView: NSHostingView<HUDContentView>?
    private var dismissTask: Task<Void, Never>?

    private let panelWidth: CGFloat = 416
    private let panelHeight: CGFloat = 112

    func showListening(backendLabel: String, shortcutHint: String) {
        dismissTask?.cancel()
        dismissTask = nil

        viewModel.backendLabel = backendLabel
        viewModel.shortcutHint = shortcutHint
        viewModel.partialTranscript = ""
        viewModel.elapsedSeconds = 0
        viewModel.resetLevels()
        viewModel.phase = .listening

        presentPanel()
    }

    func showProcessing() {
        dismissTask?.cancel()
        dismissTask = nil
        viewModel.phase = .processing
        presentPanel()
    }

    func showToast(message: String, isError: Bool = false, duration: TimeInterval? = nil) {
        dismissTask?.cancel()
        viewModel.phase = .toast(message: message, isError: isError)
        presentPanel()

        let delay = duration ?? (isError ? 2.8 : 1.35)
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        dismissTask?.cancel()
        dismissTask = nil

        guard let panel, panel.isVisible else {
            viewModel.phase = .hidden
            return
        }

        let targetFrame = panel.frame.offsetBy(dx: 0, dy: 6)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(targetFrame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.viewModel.phase == .hidden || panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                    self.viewModel.phase = .hidden
                }
            }
        }
    }

    private func ensurePanel() -> NonActivatingHUDPanel {
        if let panel {
            return panel
        }

        let rect = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        let newPanel = NonActivatingHUDPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.hidesOnDeactivate = false
        newPanel.isMovableByWindowBackground = false
        newPanel.animationBehavior = .none

        let host = NSHostingView(rootView: HUDContentView(viewModel: viewModel))
        host.frame = rect
        newPanel.contentView = host

        self.panel = newPanel
        self.hostingView = host
        return newPanel
    }

    private func presentPanel() {
        let panel = ensurePanel()
        let finalFrame = computeTargetFrame()

        if panel.isVisible && panel.alphaValue > 0.9 {
            panel.setFrame(finalFrame, display: true)
            return
        }

        let startFrame = finalFrame.offsetBy(dx: 0, dy: 8)
        panel.setFrame(startFrame, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(finalFrame, display: true)
        }
    }

    private func computeTargetFrame() -> NSRect {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen = activeScreen else {
            return NSRect(x: 400, y: 700, width: panelWidth, height: panelHeight)
        }

        // visibleFrame.maxY automatically sits below both the menu bar and any MacBook notch.
        let visible = screen.visibleFrame
        let x = visible.midX - (panelWidth / 2)
        let y = visible.maxY - panelHeight - 10
        return NSRect(x: round(x), y: round(y), width: panelWidth, height: panelHeight)
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

private struct HUDContentView: View {
    let viewModel: HUDViewModel

    var body: some View {
        VStack(spacing: 0) {
            contentCard
                .frame(maxWidth: 388)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .frame(width: 416, height: 112, alignment: .top)
        .background(Color.clear)
    }

    @ViewBuilder
    private var contentCard: some View {
        switch viewModel.phase {
        case .hidden:
            EmptyView()

        case .listening:
            listeningCard

        case .processing:
            processingCard

        case .toast(let message, let isError):
            toastCard(message: message, isError: isError)
        }
    }

    private var listeningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RecordingPulseDot()

                WaveformBarsView(levels: viewModel.levels)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)

                Text(viewModel.formattedElapsed)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                    .monospacedDigit()

                Button {
                    viewModel.onStop?()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.red.opacity(0.82), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Finish dictation (\(viewModel.shortcutHint))")

                Button {
                    viewModel.onCancel?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
            }

            if !viewModel.partialTranscript.isEmpty {
                Text(viewModel.partialTranscript)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                HStack(spacing: 6) {
                    Text("Listening")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Text("·")
                        .foregroundStyle(.white.opacity(0.32))
                    Text(viewModel.backendLabel)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.cyan.opacity(0.85))
                    Spacer()
                    Text("Esc to cancel")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(glassBackground(cornerRadius: 18))
        .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
    }

    private var processingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(.cyan)
                .colorScheme(.dark)

            Text("Transcribing locally…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))

            Spacer()

            Text(viewModel.backendLabel)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.cyan.opacity(0.85))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.cyan.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(glassBackground(cornerRadius: 22))
        .shadow(color: .black.opacity(0.38), radius: 16, x: 0, y: 6)
    }

    private func toastCard(message: String, isError: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isError ? Color.orange : Color.green)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(glassBackground(cornerRadius: 20))
        .shadow(color: .black.opacity(0.36), radius: 14, x: 0, y: 6)
    }

    private func glassBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.76),
                    Color(red: 0.05, green: 0.06, blue: 0.09).opacity(0.84)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.28),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
    }
}

private struct RecordingPulseDot: View {
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.red.opacity(0.32))
                .frame(width: 18, height: 18)
                .scaleEffect(pulsing ? 1.3 : 0.85)
                .opacity(pulsing ? 0.15 : 0.55)

            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .shadow(color: .red.opacity(0.75), radius: 4)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}

private struct WaveformBarsView: View {
    let levels: [CGFloat]

    var body: some View {
        GeometryReader { geometry in
            let count = max(levels.count, 1)
            let spacing: CGFloat = 3
            let barWidth = max(2.2, (geometry.size.width - CGFloat(count - 1) * spacing) / CGFloat(count))
            let maxHeight = geometry.size.height

            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                    let normalizedIndex = Double(index) / Double(max(count - 1, 1))
                    // Gentle arch envelope so edges taper naturally like a hardware meter.
                    let envelope = 0.55 + 0.45 * sin(normalizedIndex * .pi)
                    let height = max(3.5, maxHeight * level * CGFloat(envelope))

                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.95),
                                    Color.cyan.opacity(0.75)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: barWidth, height: height)
                        .animation(.easeOut(duration: 0.075), value: level)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}
