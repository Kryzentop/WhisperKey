import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum InjectionResult: Equatable, Sendable {
    case pasted
    case copiedOnly
    case copiedMissingAccessibility
}

@MainActor
final class TextInjector {
    private struct ClipboardSnapshot {
        let items: [[(NSPasteboard.PasteboardType, Data)]]
    }

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func inject(
        _ text: String,
        autoPaste: Bool,
        restoreClipboard: Bool
    ) async -> InjectionResult {
        let pasteboard = NSPasteboard.general
        let snapshot: ClipboardSnapshot? = (autoPaste && restoreClipboard)
            ? captureSnapshot(from: pasteboard)
            : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let writtenChangeCount = pasteboard.changeCount

        guard autoPaste else {
            return .copiedOnly
        }

        guard Self.isAccessibilityGranted else {
            return .copiedMissingAccessibility
        }

        // Allow the pasteboard and focused app to settle before dispatching Cmd+V.
        try? await Task.sleep(for: .milliseconds(45))

        let posted = postCommandV()
        guard posted else {
            return .copiedOnly
        }

        if let snapshot {
            try? await Task.sleep(for: .milliseconds(260))
            // Only restore if nothing else touched the clipboard in the meantime.
            if pasteboard.changeCount == writtenChangeCount {
                restore(snapshot: snapshot, to: pasteboard)
            }
        }

        return .pasted
    }

    private func postCommandV() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            return false
        }

        let vKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func captureSnapshot(from pasteboard: NSPasteboard) -> ClipboardSnapshot {
        guard let existingItems = pasteboard.pasteboardItems, !existingItems.isEmpty else {
            return ClipboardSnapshot(items: [])
        }

        let serialized: [[(NSPasteboard.PasteboardType, Data)]] = existingItems.map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }.filter { !$0.isEmpty }

        return ClipboardSnapshot(items: serialized)
    }

    private func restore(snapshot: ClipboardSnapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.items.isEmpty else { return }

        let restoredItems: [NSPasteboardItem] = snapshot.items.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restoredItems)
    }
}
