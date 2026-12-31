import Foundation

/// Spots a `/rename` in Claude Code, so the tab can take the name. Compares each look at
/// the session files with the one before: a name that was already there at the first
/// look, or came back with `--resume` or `/resume`, is not a rename, so it never
/// overwrites a name given to the tab.
public struct RenameTracker: Sendable {
    private struct Seen { var sessionID: String; var name: String?; var since: Double?; var missed = 0 }
    private var seen: [String: Seen]?

    public init() {}

    /// Takes every session as it is now, by whatever names its tab, and returns the new
    /// name of those renamed since the last call.
    public mutating func observe(_ records: [String: ClaudeSessionRecord]) -> [String: String] {
        let before = seen
        seen = records.mapValues {
            let name = $0.userGivenName
            return Seen(sessionID: $0.sessionId, name: name, since: name == nil ? nil : $0.nameSince)
        }
        guard let before else { return [:] }
        // One missing from a listing or two (its file was being written) is not new when it's back.
        for (key, old) in before where records[key] == nil && old.missed < 3 {
            seen?[key] = Seen(sessionID: old.sessionID, name: old.name, since: old.since, missed: old.missed + 1)
        }
        var renamed: [String: String] = [:]
        for (key, record) in records {
            guard let name = record.userGivenName, !record.nameCameWithStart else { continue }
            if let old = before[key] {
                guard old.sessionID == record.sessionId, old.name != name else { continue }
                // Two Claudes in one tmux session: the older name showing again is no rename.
                if let was = old.since, let since = record.nameSince, since <= was { continue }
            }
            renamed[key] = name
        }
        return renamed
    }
}

extension ClaudeSessionRecord {
    /// The name given with `/rename` (or `--name`), not one Claude made up.
    ///
    /// Branching a session gives the branch an auto-derived "… (Branch)" name and records it with
    /// nameSource "user", which it isn't: no one typed it. Treating it as a rename would overwrite
    /// a name the tab already has (the real bug this guards). So a "… (Branch)" name is never taken
    /// as user-given — a deliberate `/rename` to that exact suffix is not worth the clobber.
    var userGivenName: String? {
        guard nameSource == "user", let name = meaningfulName, !name.isEmpty else { return nil }
        if name.hasSuffix(" (Branch)") { return nil }
        return name
    }

    /// A resumed session gets its old name back within milliseconds of starting.
    var nameCameWithStart: Bool {
        guard let nameSince, let startedAt else { return false }
        return nameSince - startedAt < 2000
    }
}

extension HostSessions {
    /// Marks the lines after the session list: "\u{1e}<tmux session>\t<session file>".
    static let recordMark: Character = "\u{1e}"

    /// Shell for the host that prints the file of each Claude there with a user-given
    /// name, with the tmux session it runs in (from TMUX_PANE in its environment).
    static let namedClaudes = """
        grep -rlE '"nameSource": *"user"' --include='*.json' ~/.claude/sessions 2>/dev/null | while read -r f; do \
        p=${f##*/}; p=${p%.json}; [ -r "/proc/$p/environ" ] || continue; \
        t=$(tr '\\0' '\\n' < "/proc/$p/environ" | sed -n 's/^TMUX_PANE=//p'); [ -n "$t" ] || continue; \
        s=$(tmux display-message -p -t "$t" '#{session_name}' 2>/dev/null) && [ -n "$s" ] || continue; \
        printf '\\036%s\\t' "$s"; tr -d '\\n' < "$f"; echo; done
        """

    /// The Claude in each tmux session, from what `listArguments` printed. With more
    /// than one in a session, the one named last.
    public static func claudes(in output: String) -> [String: ClaudeSessionRecord] {
        var found: [String: ClaudeSessionRecord] = [:]
        for line in output.split(separator: "\n") where line.first == recordMark {
            let f = line.dropFirst().split(separator: "\t", maxSplits: 1)
            guard f.count == 2,
                  let r = try? JSONDecoder().decode(ClaudeSessionRecord.self, from: Data(f[1].utf8)) else { continue }
            let name = String(f[0])
            if let other = found[name], (other.nameSince ?? 0) >= (r.nameSince ?? 0) { continue }
            found[name] = r
        }
        return found
    }
}
