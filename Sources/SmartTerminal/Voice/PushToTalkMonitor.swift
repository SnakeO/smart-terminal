import AppKit
import SmartTerminalCore

/// Watches local keyboard events for the double-tap-and-hold push-to-talk gesture and drives the
/// pure `PushToTalkGesture` state machine, calling back when listening should start/stop/cancel.
/// The modifier to double-tap (Control by default) is configurable in Settings.
///
/// A LOCAL monitor (fires only while Smart Terminal is active) — no Accessibility permission. It
/// never swallows events, so ordinary shortcuts (⌃C, ⌘T, …) keep working; the gesture only arms on
/// a deliberate double-tap-then-hold of the same key while a terminal view is first responder.
@MainActor
final class PushToTalkMonitor {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Gate: the feature is enabled in Settings.
    var isEnabled: () -> Bool = { false }
    /// Which modifier's double-tap-and-hold triggers listening.
    var activeModifier: () -> PushToTalkModifier = { .control }

    private var monitor: Any?
    private var gesture = PushToTalkGesture()
    private var pressedKeyCode: UInt16?
    private var holdTimer: Timer?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            // NSEvent isn't Sendable: pull out the primitives before hopping onto the main actor.
            let type = event.type, keyCode = event.keyCode, ts = event.timestamp
            let flagsRaw = event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
            MainActor.assumeIsolated {
                self?.process(type: type, keyCode: keyCode, flagsRaw: flagsRaw, timestamp: ts)
            }
            return event   // never consume
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        cancelHold()
        gesture.reset()
    }

    private func process(type: NSEvent.EventType, keyCode: UInt16, flagsRaw: UInt, timestamp: Double) {
        guard isEnabled(), eligibleContext() else { feed(.focusLost); return }
        let modifier = activeModifier()
        switch type {
        case .flagsChanged:
            if modifier.keyCodes.contains(keyCode) {
                let isDown = (flagsRaw & Self.flagMask(modifier)) != 0
                if isDown {
                    if let prev = pressedKeyCode, prev != keyCode { feed(.focusLost) }  // switched hands: reset
                    pressedKeyCode = keyCode
                    feed(.controlDown(timestamp))
                } else {
                    pressedKeyCode = nil
                    feed(.controlUp(timestamp))
                }
            } else {
                feed(.otherInput)   // a different modifier changed mid-gesture
            }
        default:
            feed(.otherInput)       // any key or click
        }
    }

    private static func flagMask(_ modifier: PushToTalkModifier) -> UInt {
        switch modifier {
        case .control: return NSEvent.ModifierFlags.control.rawValue
        case .option: return NSEvent.ModifierFlags.option.rawValue
        case .command: return NSEvent.ModifierFlags.command.rawValue
        case .shift: return NSEvent.ModifierFlags.shift.rawValue
        }
    }

    private func feed(_ event: PushToTalkGesture.Event) {
        switch gesture.handle(event) {
        case .none: break
        case .armHold: armHold()
        case .startListening: onStart?()
        case .stopListening: cancelHold(); onStop?()
        case .cancel: cancelHold(); onCancel?()
        }
    }

    private func armHold() {
        cancelHold()
        holdTimer = Timer.scheduledTimer(withTimeInterval: PushToTalkGesture.minHold, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.feed(.holdElapsed) }
        }
    }

    private func cancelHold() { holdTimer?.invalidate(); holdTimer = nil }

    private func eligibleContext() -> Bool {
        guard !AppLock.shared.locked, let win = NSApp.keyWindow as? TerminalWindow else { return false }
        return win.firstResponder is SmartTerminalView
    }
}
