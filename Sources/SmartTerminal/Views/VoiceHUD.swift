import SwiftUI

/// A small floating status panel near the top of the originating window while a voice request runs.
struct VoiceHUD: View {
    let windowID: UUID
    @Bindable var model: AppModel

    var body: some View {
        let voice = model.voice
        if voice.originWindowID == windowID, voice.state != .idle {
            row(for: voice.state)
                .font(.system(size: 13))
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 5)
                .padding(.top, 54)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.snappy(duration: 0.2), value: voice.state)
        }
    }

    @ViewBuilder private func row(for state: VoiceCoordinator.State) -> some View {
        switch state {
        case .idle:
            EmptyView()
        case .listening(let partial):
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(partial.isEmpty ? "Listening…" : partial)
                        .foregroundStyle(partial.isEmpty ? .primary : .secondary)
                        .lineLimit(2).frame(maxWidth: 360, alignment: .leading)
                    Text("Release \(VoiceSettingsStore.shared.settings.pushToTalkModifier.symbol) to send")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
        case .transcribing:
            label("Transcribing…", systemImage: "waveform")
        case .interpreting:
            label("Finding the agent…", systemImage: "sparkles")
        case .sent(let name):
            label("Sent to \(name)", systemImage: "checkmark.circle.fill", tint: .green)
        case .failed(let reason):
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(reason).lineLimit(2).frame(maxWidth: 340, alignment: .leading)
            }
        }
    }

    private func label(_ text: String, systemImage: String, tint: Color = .secondary) -> some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(text)
        }
    }
}
