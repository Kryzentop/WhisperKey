import AppKit
import Carbon.HIToolbox

@MainActor
final class HotkeyManager {
    private static let hotkeySignature: OSType = 0x574B4559 // 'WKEY'
    private static let hotkeyIDValue: UInt32 = 1

    var onToggle: (@MainActor () -> Void)?
    var onPushStart: (@MainActor () -> Void)?
    var onPushEnd: (@MainActor () -> Void)?
    var onEscapePressed: (@MainActor () -> Void)?

    private(set) var currentPreset: HotkeyPreset = .optionSpace
    private(set) var currentMode: ActivationMode = .toggle
    private(set) var isHotkeyHeld = false
    private(set) var isRegistered = false

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalEscapeMonitor: Any?
    private var localEscapeMonitor: Any?

    func configure(preset: HotkeyPreset, mode: ActivationMode) {
        let presetChanged = (preset != currentPreset) || !isRegistered
        currentPreset = preset
        currentMode = mode

        if isHotkeyHeld && mode == .toggle {
            isHotkeyHeld = false
        }

        if presetChanged {
            register(preset: preset)
        }
    }

    func setEscapeMonitoringEnabled(_ enabled: Bool) {
        if enabled {
            installEscapeMonitors()
        } else {
            removeEscapeMonitors()
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        removeFlagsMonitors()
        removeEscapeMonitors()
        isHotkeyHeld = false
        isRegistered = false
    }

    private func register(preset: HotkeyPreset) {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        isRegistered = false

        installCarbonHandlerIfNeeded()
        installFlagsMonitorsIfNeeded()

        let spec = carbonSpec(for: preset)
        let hotKeyID = EventHotKeyID(signature: Self.hotkeySignature, id: Self.hotkeyIDValue)
        var newRef: EventHotKeyRef?

        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )

        if status == noErr, let newRef {
            hotKeyRef = newRef
            isRegistered = true
        }
    }

    private func installCarbonHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?

        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else { return noErr }
            let kind = GetEventKind(eventRef)
            var receivedID = EventHotKeyID()
            let size = MemoryLayout<EventHotKeyID>.size
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                size,
                nil,
                &receivedID
            )
            guard status == noErr,
                  receivedID.signature == HotkeyManager.hotkeySignature,
                  receivedID.id == HotkeyManager.hotkeyIDValue else {
                return noErr
            }

            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let isPressed = (kind == UInt32(kEventHotKeyPressed))
            Task { @MainActor in
                if isPressed {
                    manager.handleHotKeyPressed()
                } else {
                    manager.handleHotKeyReleased()
                }
            }
            return noErr
        }

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            eventTypes.count,
            &eventTypes,
            userData,
            &handlerRef
        )

        if status == noErr {
            eventHandlerRef = handlerRef
        }
    }

    private func installFlagsMonitorsIfNeeded() {
        guard globalFlagsMonitor == nil, localFlagsMonitor == nil else { return }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            Task { @MainActor [weak self] in
                self?.handleModifierFlagsChanged(flags)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            Task { @MainActor [weak self] in
                self?.handleModifierFlagsChanged(flags)
            }
            return event
        }
    }

    private func removeFlagsMonitors() {
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
    }

    private func installEscapeMonitors() {
        guard globalEscapeMonitor == nil, localEscapeMonitor == nil else { return }

        globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            Task { @MainActor [weak self] in
                self?.onEscapePressed?()
            }
        }

        localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == UInt16(kVK_Escape) {
                Task { @MainActor [weak self] in
                    self?.onEscapePressed?()
                }
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitors() {
        if let globalEscapeMonitor {
            NSEvent.removeMonitor(globalEscapeMonitor)
            self.globalEscapeMonitor = nil
        }
        if let localEscapeMonitor {
            NSEvent.removeMonitor(localEscapeMonitor)
            self.localEscapeMonitor = nil
        }
    }

    private func handleHotKeyPressed() {
        switch currentMode {
        case .toggle:
            onToggle?()
        case .pushToTalk:
            guard !isHotkeyHeld else { return }
            isHotkeyHeld = true
            onPushStart?()
        }
    }

    private func handleHotKeyReleased() {
        guard currentMode == .pushToTalk, isHotkeyHeld else { return }
        isHotkeyHeld = false
        onPushEnd?()
    }

    private func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard currentMode == .pushToTalk, isHotkeyHeld else { return }
        let required = requiredModifierFlags(for: currentPreset)
        if !flags.intersection(.deviceIndependentFlagsMask).contains(required) {
            isHotkeyHeld = false
            onPushEnd?()
        }
    }

    private func carbonSpec(for preset: HotkeyPreset) -> (keyCode: UInt32, modifiers: UInt32) {
        switch preset {
        case .optionSpace:
            return (UInt32(kVK_Space), UInt32(optionKey))
        case .controlSpace:
            return (UInt32(kVK_Space), UInt32(controlKey))
        case .optionReturn:
            return (UInt32(kVK_Return), UInt32(optionKey))
        case .commandShiftSpace:
            return (UInt32(kVK_Space), UInt32(cmdKey | shiftKey))
        }
    }

    private func requiredModifierFlags(for preset: HotkeyPreset) -> NSEvent.ModifierFlags {
        switch preset {
        case .optionSpace, .optionReturn:
            return [.option]
        case .controlSpace:
            return [.control]
        case .commandShiftSpace:
            return [.command, .shift]
        }
    }
}
