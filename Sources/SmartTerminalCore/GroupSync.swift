import Foundation

/// A small set of strings every device of the same person sees: iCloud's key-value
/// store in the apps, a file or a dictionary in tests.
@MainActor
public protocol KeyValueCloud: AnyObject {
    var values: [String: String] { get }
    func set(_ value: String, forKey key: String)
    func remove(_ key: String)
    /// Asks for the latest, and sends what was set.
    func synchronize()
    /// Called when another device changed something.
    var onChange: (() -> Void)? { get set }
}

/// Where the Mac's own tmux sessions can be reached over ssh. The Mac puts it in the
/// cloud, so the iPhone and iPad find it without being set up.
public struct MacAddress: Codable, Equatable, Sendable {
    static let key = "mac.address"
    public var host: String
    public var user: String
    public init(host: String, user: String) { self.host = host; self.user = user }

    /// This Mac's name on the tailnet, from `tailscale status --json`.
    public static func tailnetName(_ status: String) -> String? {
        struct Status: Decodable {
            struct Node: Decodable { var DNSName: String? }
            var `Self`: Node?
        }
        let s = try? JSONDecoder().decode(Status.self, from: Data(status.utf8))
        let name = s?.`Self`?.DNSName?.trimmingCharacters(in: ["."]) ?? ""
        return name.isEmpty ? nil : name
    }
}

/// How a snapshot is laid out in the cloud: a key per group and per session, so two
/// devices changing different ones at once don't overwrite each other.
enum GroupRecords {
    /// Set once anything was ever stored. Without it the store says nothing: it is new,
    /// hasn't been downloaded yet, or belongs to another iCloud account.
    static let marker = "groups.v"
    static let order = "groups.order"
    /// The rows' order, all in one value: it only makes sense whole.
    static let arranged = "groups.arranged"
    private static let group = "groups.g."
    private static let session = "groups.s."

    private struct Membership: Codable { var session: String; var group: UUID }

    static func encode(_ s: GroupSnapshot) -> [String: String] {
        var out = [marker: "1", order: s.order.map(\.uuidString).joined(separator: ",")]
        if !s.arranged.isEmpty { out[arranged] = json(s.arranged) }
        for (id, g) in s.groups { out[group + id.uuidString] = json(g) }
        for (name, id) in s.sessions { out[session + key(name)] = json(Membership(session: name, group: id)) }
        return out
    }

    /// Nil when nothing was ever stored.
    static func decode(_ values: [String: String]) -> GroupSnapshot? {
        guard values[marker] != nil else { return nil }
        var groups: [UUID: GroupSnapshot.Group] = [:], sessions: [String: UUID] = [:]
        for (k, v) in values {
            if k.hasPrefix(group), let id = UUID(uuidString: String(k.dropFirst(group.count))),
               let g = try? JSONDecoder().decode(GroupSnapshot.Group.self, from: Data(v.utf8)) {
                groups[id] = g
            } else if k.hasPrefix(session), let m = try? JSONDecoder().decode(Membership.self, from: Data(v.utf8)) {
                sessions[m.session] = m.group
            }
        }
        return GroupSnapshot(groups: groups, order: (values[order] ?? "").split(separator: ",").compactMap { UUID(uuidString: String($0)) },
                             sessions: sessions,
                             arranged: values[arranged].flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [])
    }

    static func isOurs(_ key: String) -> Bool { key.hasPrefix("groups.") }

    /// iCloud's keys are at most 64 bytes; a longer name is cut and told apart by a hash
    /// (FNV-1a: the same on every device, unlike `hashValue`).
    private static func key(_ name: String) -> String {
        guard name.utf8.count > 48 || !name.allSatisfy(\.isASCII) else { return name }
        let hash = name.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return "#" + String(hash, radix: 16)
    }

    private static func json(_ v: some Encodable) -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// Keeps a device's groups and the cloud's the same. The app calls `sync` with its own
/// groups after changing them, and when the cloud says something changed, and takes on
/// whatever comes back.
@MainActor
public final class GroupSync {
    private let cloud: KeyValueCloud
    private let baseURL: URL
    private let preferLocal: Bool
    /// What this device and the cloud last agreed on.
    private var base: GroupSnapshot?

    /// `preferLocal`: on this device's first sync, whether its groups win over the cloud's.
    public init(cloud: KeyValueCloud, baseURL: URL, preferLocal: Bool, onChange: @escaping () -> Void) {
        self.cloud = cloud; self.baseURL = baseURL; self.preferLocal = preferLocal
        base = (try? Data(contentsOf: baseURL)).flatMap { try? JSONDecoder().decode(GroupSnapshot.self, from: $0) }
        cloud.onChange = onChange
    }

    /// Asks iCloud for the latest; `onChange` follows if there is anything new.
    public func refresh() { cloud.synchronize() }

    /// The Mac's address, as it last shared it.
    public var macAddress: MacAddress? {
        get { cloud.values[MacAddress.key].flatMap { try? JSONDecoder().decode(MacAddress.self, from: Data($0.utf8)) } }
        set {
            guard let newValue, newValue != macAddress, let d = try? JSONEncoder().encode(newValue) else { return }
            cloud.set(String(decoding: d, as: UTF8.self), forKey: MacAddress.key)
            cloud.synchronize()
        }
    }

    public func sync(_ local: GroupSnapshot) -> GroupMerge.Result {
        let values = cloud.values.filter { GroupRecords.isOurs($0.key) }
        let remote = GroupRecords.decode(values)
        // Nothing stored: never read that as "everything was deleted".
        let result = GroupMerge.merge(base: remote == nil ? nil : base, local: local,
                                      remote: remote ?? GroupSnapshot(), preferLocal: preferLocal)
        let wanted = GroupRecords.encode(result.snapshot)
        var sent = false
        for (k, v) in wanted where values[k] != v { cloud.set(v, forKey: k); sent = true }
        for k in values.keys where wanted[k] == nil { cloud.remove(k); sent = true }
        if sent { cloud.synchronize() }
        if base != result.snapshot {
            base = result.snapshot
            try? FileManager.default.createDirectory(at: baseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(result.snapshot).write(to: baseURL, options: .atomic)
        }
        return result
    }
}

/// iCloud's key-value store. Needs the ubiquity-kvstore-identifier entitlement, the
/// same one in the Mac app and the iPhone/iPad app.
@MainActor
public final class ICloudKeyValues: KeyValueCloud {
    private let store = NSUbiquitousKeyValueStore.default
    public var onChange: (() -> Void)?
    private var observer: (any NSObjectProtocol)?

    public init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        store.synchronize()
    }

    public var values: [String: String] { store.dictionaryRepresentation.compactMapValues { $0 as? String } }
    public func set(_ value: String, forKey key: String) { store.set(value, forKey: key) }
    public func remove(_ key: String) { store.removeObject(forKey: key) }
    public func synchronize() { store.synchronize() }
}

#if DEBUG
/// Stands in for iCloud in debug builds, to try syncing without it: a JSON file that
/// `SMART_TERMINAL_CLOUD_FILE` names, read every second. A simulator can use the Mac's.
@MainActor
public final class FileKeyValues: KeyValueCloud {
    private let url: URL
    private var last: [String: String]
    private var timer: Timer?
    public var onChange: (() -> Void)?

    public static func fromEnvironment() -> FileKeyValues? {
        ProcessInfo.processInfo.environment["SMART_TERMINAL_CLOUD_FILE"].flatMap { $0.isEmpty ? nil : $0 }.map { FileKeyValues(url: URL(fileURLWithPath: $0)) }
    }

    public init(url: URL) {
        self.url = url
        last = Self.read(url)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Self.read(self.url)
                if now != self.last { self.last = now; self.onChange?() }
            }
        }
    }

    private static func read(_ url: URL) -> [String: String] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    public var values: [String: String] { Self.read(url) }
    public func set(_ value: String, forKey key: String) { change { $0[key] = value } }
    public func remove(_ key: String) { change { $0[key] = nil } }
    public func synchronize() {}

    private func change(_ edit: (inout [String: String]) -> Void) {
        var v = Self.read(url)
        edit(&v)
        last = v
        try? JSONEncoder().encode(v).write(to: url, options: .atomic)
    }
}
#endif
