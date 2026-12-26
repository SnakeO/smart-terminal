import AppKit
import SwiftUI
import SmartTerminalCore

/// Small key-cap pills, matching the look used across the Keyboard pane.
struct KeyCaps: View {
    let caps: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, k in
                Text(k).font(.system(size: 12))
                    .frame(minWidth: 20).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.14)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.2)))
            }
        }
    }
}

/// Captures the next ⌘-including keystroke via a local event monitor and stores it as the
/// combo for one action. Esc cancels; a keystroke without ⌘ is rejected (a menu shortcut needs
/// it). One recorder records at a time.
@MainActor @Observable final class ShortcutRecorderController {
    var recordingAction: ShortcutAction?
    private var monitor: Any?

    func start(_ action: ShortcutAction) {
        stop()
        recordingAction = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Pull out only Sendable values; NSEvent itself can't cross onto the main actor.
            let keyCode = event.keyCode
            let mods = event.modifierFlags.rawValue & KeyCombo.mask
            let chars = event.charactersIgnoringModifiers
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.recordingAction == action else { return false }
                if keyCode == 53 { self.stop(); return true } // Esc cancels
                guard mods & KeyCombo.command != 0, let chars, !chars.isEmpty else {
                    NSSound.beep(); return true // swallow invalid attempts while recording
                }
                ShortcutStore.shared.set(KeyCombo(key: chars.lowercased(), modifiers: mods), for: action)
                self.stop()
                return true
            }
            return swallow ? nil : event
        }
    }

    func stop() {
        recordingAction = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
}

/// One rebindable shortcut: its name, the current combo (click to re-record), and a reset.
struct ShortcutRecorderRow: View {
    let action: ShortcutAction
    @Bindable var recorder: ShortcutRecorderController
    // Observing the store keeps the caps in step after a change.
    private var store: ShortcutStore { ShortcutStore.shared }

    private var isRecording: Bool { recorder.recordingAction == action }

    var body: some View {
        HStack(spacing: 8) {
            Text(action.title).font(.system(size: 13))
            Spacer(minLength: 8)
            if store.isCustom(action) && !isRecording {
                Button { store.reset(action) } label: { Image(systemName: "arrow.uturn.backward").font(.caption) }
                    .buttonStyle(.borderless).help("Reset to default")
            }
            Button { recorder.start(action) } label: {
                if isRecording {
                    Text("Press keys… (⎋ to cancel)").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(minWidth: 120)
                } else {
                    KeyCaps(caps: store.combo(action).displayCaps)
                }
            }
            .buttonStyle(.plain)
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5).padding(-3))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}
