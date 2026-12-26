import AppKit
import Observation
import SmartTerminalCore

/// Holds the chosen status-icon theme (persisted in UserDefaults) and loads + caches the
/// raster icons from the app bundle. Observed by ClaudeGlyph, so changing the theme in
/// Settings updates every tab's indicator at once.
@MainActor @Observable
final class StatusThemeStore {
    static let shared = StatusThemeStore()
    private static let key = "statusIconTheme"

    var theme: StatusIconTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.key) }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.key) ?? ""
        theme = StatusIconTheme(rawValue: raw) ?? .claudeStar
    }

    @ObservationIgnored private var cache: [String: NSImage] = [:]

    /// The icon for a theme + state. `animated` returns the looping working clip where there
    /// is one. Returns nil for the native glyph (`claudeStar`) or a missing asset, so callers
    /// fall back to the drawn glyph.
    func image(_ theme: StatusIconTheme, _ state: StatusIconState, animated: Bool = false) -> NSImage? {
        guard let folder = theme.assetFolder else { return nil }
        let base = (animated && state == .working) ? "working-anim" : state.rawValue
        let key = folder + "/" + base
        if let cached = cache[key] { return cached }
        guard let url = Bundle.main.url(forResource: base, withExtension: "png",
                                        subdirectory: "StatusThemes/" + folder),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[key] = image
        return image
    }
}
