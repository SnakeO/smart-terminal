import Foundation

/// The type-safe contract between Smart Terminal and a voice "interpreter" CLI. The app sends a
/// `VoiceRoutingRequest` as JSON on the CLI's stdin; the CLI returns a `VoiceRoutingResponse` as
/// JSON on stdout — one destination tab and a drafted message, or a declined route.

public struct VoiceRoutingRequest: Codable, Sendable, Equatable {
    public var version: Int = 1
    public let transcript: String
    public let activeTabID: String?
    public let tabs: [Tab]

    public struct Tab: Codable, Sendable, Equatable {
        public let id: String          // the tab's UUID string
        public let name: String        // its display title
        public let group: String?
        public let provider: String?   // claude / codex / omp / agy / nil
        public let status: String?     // working / waiting / idle / shell
        public let isActive: Bool
        public let canReceive: Bool    // a live agent tab, not a bare shell or closed session
        public let recent: [Message]

        public init(id: String, name: String, group: String?, provider: String?, status: String?,
                    isActive: Bool, canReceive: Bool, recent: [Message]) {
            self.id = id; self.name = name; self.group = group; self.provider = provider
            self.status = status; self.isActive = isActive; self.canReceive = canReceive; self.recent = recent
        }
    }

    public struct Message: Codable, Sendable, Equatable {
        public let role: String   // user / assistant
        public let text: String
        public init(role: String, text: String) { self.role = role; self.text = text }
    }

    public init(transcript: String, activeTabID: String?, tabs: [Tab]) {
        self.transcript = transcript; self.activeTabID = activeTabID; self.tabs = tabs
    }
}

public struct VoiceRoutingResponse: Codable, Sendable, Equatable {
    public let tabID: String?
    public let message: String?
    public let reason: String?
    public init(tabID: String?, message: String?, reason: String? = nil) {
        self.tabID = tabID; self.message = message; self.reason = reason
    }

    /// Pulls the routing object out of CLI stdout that may carry extra prose around it.
    public static func parse(_ stdout: String) -> VoiceRoutingResponse? {
        if let direct = try? JSONDecoder().decode(self, from: Data(stdout.utf8)) { return direct }
        // Find the last balanced {...} and try that (models often wrap JSON in text).
        guard let start = stdout.lastIndex(of: "{"), let end = stdout.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(stdout[start...end])
        return try? JSONDecoder().decode(self, from: Data(slice.utf8))
    }
}

public enum VoiceName {
    /// Lower-cased, punctuation/whitespace collapsed to single spaces: "Monitor-Room" == "monitor room".
    public static func normalize(_ s: String) -> String {
        let scalars = s.lowercased().unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }
}

/// Decides whether the interpreter's proposed route is safe to deliver. The CLI only proposes; the
/// app owns the decision.
public enum VoiceRouteValidator {
    public enum Outcome: Equatable {
        case deliver(tabID: UUID, message: String)
        case declined(String)
    }

    public static func validate(_ response: VoiceRoutingResponse,
                                roster: [VoiceRoutingRequest.Tab],
                                maxLength: Int = 4000) -> Outcome {
        guard let idString = response.tabID, let tabID = UUID(uuidString: idString) else {
            return .declined(response.reason ?? "Couldn't tell which session you meant")
        }
        guard let tab = roster.first(where: { $0.id == idString }) else {
            return .declined("That session isn't open")
        }
        guard tab.canReceive else {
            return .declined("\(tab.name) can't take a message right now")
        }
        let message = (response.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .declined("The interpreter returned an empty message") }
        // Single line, printable: a control char, newline or tab is rejected — safer for auto-submit.
        guard !message.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return .declined("The interpreter returned an unsafe message")
        }
        guard message.count <= maxLength else { return .declined("The interpreter's message was too long") }
        guard !(message.hasPrefix("/") || message.hasPrefix("!")) else {
            return .declined("The message looked like a command, not a request")
        }
        return .deliver(tabID: tabID, message: message)
    }
}
