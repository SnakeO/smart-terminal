import AppKit
import SmartTerminalCore

/// Watches local keyboard events for the double-Control-hold push-to-talk gesture and drives the
/// pure `PushToTalkGesture` state machine, calling back when listening should start/stop/cancel.
///
/// A LOCAL monitor (fires only while Smart Terminal is active) — no Accessibility permission. It
/// never swallows events, so ordinary Control shortcuts (⌃C, ⌃Tab, …) keep working; the gesture
/// only arms on a deliberate double-tap-then-hold of the same Control key while a terminal view is
/// first responder.
@MainActor
final class PushToTalkMonitor {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Gate: the feature is enabled in Settings.
    var isEnabled: () -> Bool = { false }

    private var monitor: Any?
    private var gesture = PushToTalkGesture()
    private var controlKeyCode: UInt16?
    private var holdTimer: Timer?

    private static let leftControl: UInt16 = 59
    private static let rightControl: UInt16 = 62

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            // NSEvent isn't Sendable: pull out the primitives before hopping onto the main actor.
            let type = event.type, keyCode = event.keyCode, ts = event.timestamp
            let hasControl = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.control)
            MainActor.assumeIsolated {
                self?.process(type: type, keyCode: keyCode, hasControl: hasControl, timestamp: ts)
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

    private func process(type: NSEvent.EventType, keyCode: UInt16, hasControl: Bool, timestamp: Double) {
        guard isEnabled(), eligibleContext() else { feed(.focusLost); return }
        switch type {
        case .flagsChanged:
            if keyCode == Self.leftControl || keyCode == Self.rightControl {
                if hasControl {
                    if let prev = controlKeyCode, prev != keyCode { feed(.focusLost) }  // switched hands: reset
                    controlKeyCode = keyCode
                    feed(.controlDown(timestamp))
                } else {
                    controlKeyCode = nil
                    feed(.controlUp(timestamp))
                }
            } else {
                feed(.otherInput)   // another modifier mid-gesture
            }
        default:
            feed(.otherInput)       // any key or click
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
