import SwiftUI
import SmartTerminalCore

/// Per-provider accent color, so the four agents read as distinct in the sidebar and
/// status bar. Claude keeps its established orange; the others get their own hues.
enum AgentBranding {
    static func color(_ id: AgentProviderID) -> Color {
        switch id {
        case .claude: ClaudeGlyph.claudeOrange
        case .codex: Color(red: 0.40, green: 0.78, blue: 0.62)   // OpenAI green
        case .omp: Color(red: 0.45, green: 0.60, blue: 0.95)     // oh-my-pi blue
        case .agy: Color(red: 0.78, green: 0.55, blue: 0.95)     // Antigravity violet
        default: ClaudeGlyph.claudeOrange
        }
    }
}
