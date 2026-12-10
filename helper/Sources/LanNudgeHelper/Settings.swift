import Foundation

/// Where the user's display name lives: set from the plugin's panel through Cubi (`call set-name`),
/// never taken from the Mac (its name often is the owner's real name).
protocol NameStore: AnyObject {
    var name: String? { get set }
    /// 暫停接收, kept as the app keeps it.
    var muted: Bool { get set }
    /// 超～醒目: what arrives is shown large in the middle of the screen (Cubi's `emphasis: loud`).
    var loud: Bool { get set }
    /// 點確認才消失 (the app's stickyNudges): one with a message waits for 確認.
    var sticky: Bool { get set }
    /// 點確認時通知對方已讀 (the app's sendReadReceipts, on unless turned off): 確認 tells the sender.
    var readReceipts: Bool { get set }
}

/// What DefaultsNameStore needs of UserDefaults.
protocol StringDefaults: AnyObject {
    func string(forKey: String) -> String?
    func bool(forKey: String) -> Bool
    /// What is kept under the key, nil when nothing is: a setting on by default needs to tell.
    func object(forKey: String) -> Any?
    func set(_ value: Any?, forKey: String)
}

extension UserDefaults: StringDefaults {}

/// In defaults, as the app keeps its name in its own. `.standard` is the helper's own domain: its
/// embedded Info.plist names it (cc.dotdot.cubi-lan-nudge). Opening that as a suite does not work:
/// Foundation refuses a suite named after the process's own bundle identifier.
final class DefaultsNameStore: NameStore {
    static let key = "displayName"
    static let mutedKey = "muted"
    static let loudKey = "loudNudges"
    /// The app's own keys for the same settings.
    static let stickyKey = "stickyNudges"
    static let readReceiptsKey = "sendReadReceipts"
    let defaults: StringDefaults
    init(_ defaults: StringDefaults = UserDefaults.standard) { self.defaults = defaults }
    var name: String? {
        get { defaults.string(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
    var muted: Bool {
        get { defaults.bool(forKey: Self.mutedKey) }
        set { defaults.set(newValue, forKey: Self.mutedKey) }
    }
    var loud: Bool {
        get { defaults.bool(forKey: Self.loudKey) }
        set { defaults.set(newValue, forKey: Self.loudKey) }
    }
    var sticky: Bool {
        get { defaults.bool(forKey: Self.stickyKey) }
        set { defaults.set(newValue, forKey: Self.stickyKey) }
    }
    /// On when never set, as the app's: only a kept false turns it off.
    var readReceipts: Bool {
        get { defaults.object(forKey: Self.readReceiptsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.readReceiptsKey) }
    }
}

/// For a dry run: what the user's store held, read once, then kept in memory only.
final class MemoryNameStore: NameStore {
    var name: String?
    var muted: Bool
    var loud: Bool
    var sticky: Bool
    var readReceipts: Bool
    init(copying store: NameStore) {
        name = store.name
        muted = store.muted
        loud = store.loud
        sticky = store.sticky
        readReceipts = store.readReceipts
    }
    init(name: String?, muted: Bool, loud: Bool = false, sticky: Bool = false, readReceipts: Bool = true) {
        self.name = name
        self.muted = muted
        self.loud = loud
        self.sticky = sticky
        self.readReceipts = readReceipts
    }
}

/// Where the helper keeps its name. Run by Cubi: the user's defaults. In a dry run (`CUBI_RENDER=1`,
/// Cubi's offline panel picture): a copy in memory, nothing written, of the user's defaults, or of
/// a test's own domain named by LAN_NUDGE_DEFAULTS_SUITE, read as that one domain alone so that the
/// user's are not read at all. That name counts only in a dry run.
enum StoreChoice {
    static let suiteVariable = "LAN_NUDGE_DEFAULTS_SUITE"

    struct BadSuite: Error, Equatable { let why: String }

    /// `ownDomain`: the helper's bundle identifier (the user's defaults), which a test may not name.
    /// `domain`: one persistent domain as a dictionary, nil when there is none.
    static func store(environment: [String: String], ownDomain: String?, domain: (String) -> [String: Any]?,
                      user: () -> NameStore) throws(BadSuite) -> (store: NameStore, dryRun: Bool) {
        guard environment["CUBI_RENDER"] == "1" else { return (user(), false) }
        guard let suite = environment[suiteVariable] else { return (MemoryNameStore(copying: user()), true) }
        guard !suite.isEmpty else { throw BadSuite(why: "\(suiteVariable) 是空的") }
        guard suite != ownDomain else { throw BadSuite(why: "\(suiteVariable) 不能是使用者自己的設定（\(suite)）") }
        let values = domain(suite) ?? [:]
        return (MemoryNameStore(name: values[DefaultsNameStore.key] as? String, muted: values[DefaultsNameStore.mutedKey] as? Bool ?? false,
                                loud: values[DefaultsNameStore.loudKey] as? Bool ?? false,
                                sticky: values[DefaultsNameStore.stickyKey] as? Bool ?? false,
                                readReceipts: values[DefaultsNameStore.readReceiptsKey] as? Bool ?? true), true)
    }
}

/// 記住的人 (the app's knownPeers, 0.6.0): colleagues met over Bonjour, a VPN scan or a hello, so
/// they can still be reached where Bonjour can't see them. Their names and addresses stay on this Mac.
protocol KnownPeerStore: AnyObject {
    /// What was kept; empty when nothing was. Throws when something was kept but cannot be read.
    func load() throws -> KnownPeers
    func save(_ known: KnownPeers) throws
}

/// In the helper's own defaults (`.standard`, cc.dotdot.cubi-lan-nudge, as its name), under the app's
/// key and in the app's JSON, apart from the app's own domain. Tests pass a suite of their own.
final class DefaultsKnownPeerStore: KnownPeerStore {
    static let key = "knownPeers"
    let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() throws -> KnownPeers {
        guard let data = defaults.data(forKey: Self.key) else { return KnownPeers() }
        return try JSONDecoder().decode(KnownPeers.self, from: data)
    }
    func save(_ known: KnownPeers) throws {
        defaults.set(try JSONEncoder().encode(known), forKey: Self.key)
    }
}

/// For a dry run and tests: kept in memory only, nothing written.
final class MemoryKnownPeerStore: KnownPeerStore {
    private(set) var known: KnownPeers
    init(_ known: KnownPeers = KnownPeers()) { self.known = known }
    func load() throws -> KnownPeers { known }
    func save(_ known: KnownPeers) throws { self.known = known }
}
