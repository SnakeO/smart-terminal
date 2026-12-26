/// When the lock asks for Touch ID on its own, without a click: where a login would,
/// at launch and once the Mac's screen is unlocked, and only while the app is in
/// front, so the system's dialog never lands on top of another app. Once each time:
/// closing that dialog makes the app active again, and must not bring it back.
public struct LockPrompt: Sendable {
    private var armed = false

    public init() {}

    /// The app launched, or the Mac's screen was unlocked.
    public mutating func arm() { armed = true }

    /// The app was locked, by hand or with the screen.
    public mutating func disarm() { armed = false }

    /// Whether to ask now. Call it when armed and whenever the app becomes active.
    public mutating func shouldAsk(locked: Bool, active: Bool) -> Bool {
        guard locked else { armed = false; return false }
        guard armed, active else { return false }
        armed = false
        return true
    }
}
