import Foundation
import Network
import Security
import Testing
@testable import LanNudgeHelper

// 記住的人 and 掃描 VPN (the app's 0.6.0) in the helper. Inputs: the app's own test values
// (KnownPeersTests: 10.8.0.40, 阿華, 小明, 192.168.1.10, 10.8.0.20; MutualTLSTests: 127.0.0.1), its
// constants (Wire.preferredPort, NudgeMessage.maxLength, the SendOutcome cases) and fingerprints of
// real throwaway keychain identities. Nothing binds 47123 and nothing writes the real defaults: the
// store is in memory or a suite of the test's own, removed after.

@MainActor
@Suite(.serialized)
struct KnownPeersTests {
    /// Its own: suites run side by side and each deletes its identities before and after, so a label
    /// shared with another suite (A and B, C and D, E are taken) pulls the identity from under it.
    static let labels = ["Cubi LAN Nudge Test Known A", "Cubi LAN Nudge Test Known B"]

    static func deleteIdentity(_ label: String) {
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrLabel: label] as CFDictionary)
    }

    /// A service off the network (its listener never started), the store, hello and scan as given.
    @MainActor
    final class Rig {
        let store: KnownPeerStore
        var asked: [CubiChannel.Ask] = []
        var logged: [String] = []
        var changes = 0
        var helloAnswer: SendOutcome? = .noAck
        var greeted: [String] = []
        var scanAnswer: [(fingerprint: String, name: String, host: String)]? = []
        var service: NudgeService!

        init(identity: LocalIdentity, store: KnownPeerStore = MemoryKnownPeerStore(), scanPause: Duration = .zero) {
            self.store = store
            service = NudgeService(network: PeerNetwork(identity: identity, displayName: "B", advertise: false),
                                   // Weak: a probe a test started may still run after the test (and its rig) ended.
                                   present: { [weak self] ask in
                                       guard let self else { return (.unavailable, 0) }
                                       asked.append(ask)
                                       return (.shown, asked.count)
                                   },
                                   peersChanged: { [weak self] in self?.changes += 1 }, shakeWindow: { false },
                                   screenAway: { false }, log: { [weak self] in self?.logged.append($0) }, known: store,
                                   hello: { [weak self] peer in
                                       self?.greeted.append(peer.hint)
                                       return self?.helloAnswer ?? nil
                                   },
                                   scan: { [weak self] in
                                       if scanPause > .zero { try? await Task.sleep(for: scanPause) }
                                       return self?.scanAnswer ?? nil
                                   },
                                   after: { _, _ in })
        }

        var listed: [[String: String]] { NudgeService.list(service.peers) }
    }

    /// The app's KnownPeersTests.bonjourPeer, with a real fingerprint's hint.
    static func bonjourPeer(_ hint: String, name: String = "小明", addrs: [String]) -> Peer {
        let port = NWEndpoint.Port(rawValue: Wire.preferredPort)!
        return Peer(id: "LANNudge-\(hint)", name: name, hint: hint,
                    candidates: [.service(name: "LANNudge-\(hint)", type: Wire.bonjourType, domain: "local.", interface: nil)]
                        + addrs.map { .hostPort(host: NWEndpoint.Host($0), port: port) })
    }

    @Test func aHelloIsRememberedListedAndAnsweredAStrangerWithoutANameIsNot() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]))
        let hint = Fingerprint.hint(a.fingerprint)

        // No name, or no address to remember it by: answered invalid, nothing kept.
        #expect(rig.service.receive(from: a.fingerprint, host: "10.8.0.40", .hello(id: UUID(), port: Wire.preferredPort, name: nil)) == .invalid)
        #expect(rig.service.receive(from: a.fingerprint, host: nil, .hello(id: UUID(), port: Wire.preferredPort, name: "阿華")) == .invalid)
        #expect(try rig.store.load().entries.isEmpty && rig.service.peers.isEmpty)

        // Named, from the connection's address: kept, listed as the app lists it, answered displayed.
        #expect(rig.service.receive(from: a.fingerprint, host: "10.8.0.40", .hello(id: UUID(), port: Wire.preferredPort, name: "阿華")) == .displayed)
        let entry = try #require(try rig.store.load().entries[hint])
        #expect(entry.name == "阿華" && entry.addresses == ["10.8.0.40"] && entry.port == Wire.preferredPort)
        #expect(rig.listed == [["id": "remembered-\(hint)", "name": "阿華（VPN）"]])

        // Bonjour sees it again: its own row takes the remembered one's place.
        rig.service.setPeers([Self.bonjourPeer(hint, addrs: ["192.168.1.10", "10.8.0.20"])])
        #expect(rig.listed == [["id": "LANNudge-\(hint)", "name": "小明"]])

        // Bonjour loses it again: no stale 「（VPN）」 row from before, until a hello is answered.
        rig.service.setPeers([])
        #expect(rig.service.peers.isEmpty)
    }

    @Test func aRememberedPeerThatStopsAnsweringLeavesTheListButKeepsItsNameForANudge() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]))
        let hint = Fingerprint.hint(a.fingerprint)
        rig.service.setPeers([Self.bonjourPeer(hint, addrs: ["192.168.1.10", "10.8.0.20"])])

        // It leaves the Wi-Fi: greeted at once at its remembered addresses; it answers, it is listed.
        rig.helloAnswer = .ack(.displayed)
        rig.service.setPeers([])
        await rig.service.probeRemembered()
        #expect(rig.greeted.contains(hint))
        #expect(rig.listed == [["id": "remembered-\(hint)", "name": "小明（VPN）"]])

        // Silent the next round: off the list until it answers again, still remembered.
        rig.helloAnswer = .noAck
        await rig.service.probeRemembered()
        #expect(rig.service.peers.isEmpty)
        #expect(try rig.store.load().entries[hint] != nil)

        // A nudge from it meanwhile is named as it last named itself, not 未知裝置.
        _ = rig.service.receive(from: a.fingerprint, .valid(id: UUID(), effect: .knock, message: nil, acceptsQueued: true))
        #expect(rig.asked.last?.from == "小明")
        #expect(rig.logged.contains("記住的人：0 台連得上、1 台沒回應"))
    }

    @Test func localNetworkRefusalShowsUntilAnAnswerOrBonjourAndNeverHidesTheListenersOwnProblem() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]))
        let hint = Fingerprint.hint(a.fingerprint)
        _ = rig.service.receive(from: a.fingerprint, host: "10.8.0.40", .hello(id: UUID(), port: Wire.preferredPort, name: "阿華"))

        rig.helloAnswer = .localNetworkDenied
        await rig.service.probeRemembered()
        #expect(rig.service.localNetworkDenied)
        #expect(HelperApp.shownProblem(nil, localNetworkDenied: true) == NudgeService.localNetworkText)
        // The listener's or keychain's own problem comes first.
        #expect(HelperApp.shownProblem("區網連線異常（x）", localNetworkDenied: true) == "區網連線異常（x）")
        #expect(HelperApp.shownProblem(nil, localNetworkDenied: false) == nil)

        // Any answer clears it.
        rig.helloAnswer = .ack(.displayed)
        await rig.service.probeRemembered()
        #expect(!rig.service.localNetworkDenied)

        // So does Bonjour showing someone.
        rig.helloAnswer = .localNetworkDenied
        rig.service.setPeers([])
        await rig.service.probeRemembered()
        #expect(rig.service.localNetworkDenied)
        rig.service.setPeers([Self.bonjourPeer(hint, addrs: ["192.168.1.10"])])
        #expect(!rig.service.localNetworkDenied)
        #expect(rig.logged.contains("記住的人：區域網路存取被系統拒絕") && rig.logged.contains("記住的人：區域網路存取恢復"))

        // The listener not up yet (no hello sent): nothing learned either way.
        rig.service.setPeers([])
        rig.helloAnswer = nil
        await rig.service.probeRemembered()
        #expect(!rig.service.localNetworkDenied)
    }

    @Test func aLongRememberedNameKeepsItsVPNSuffixABonjourNameIsLeftAlone() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let hint = Fingerprint.hint(a.fingerprint)
        var known = KnownPeers()
        let long = String(repeating: "名", count: NudgeMessage.maxLength)
        let added = known.heard(from: hint, host: "10.8.0.40", port: Wire.preferredPort, name: long, now: .now)
        #expect(added)
        let peer = try #require(known.peer(hint))
        let label = try #require(NudgeService.labels(for: [peer])[peer.id])
        #expect(label.count == CubiChannel.nameLimit && label.hasSuffix(NudgeService.vpnSuffix))
        #expect(label == String(repeating: "名", count: CubiChannel.nameLimit - NudgeService.vpnSuffix.count) + NudgeService.vpnSuffix)

        let bonjour = Self.bonjourPeer(hint, name: "小明（VPN）", addrs: [])
        #expect(NudgeService.labels(for: [bonjour])[bonjour.id] == "小明（VPN）")
    }

    @Test func scanningListsWhoAnsweredRefusesASecondPressAndKeepsItsResult() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), scanPause: .milliseconds(50))
        let hint = Fingerprint.hint(a.fingerprint)

        rig.scanAnswer = [(a.fingerprint, "阿華", "10.8.0.40")]
        let scan = try #require(rig.service.scanVPN())
        #expect(rig.service.scanning)
        #expect(rig.service.scanVPN() == nil)
        await scan.value
        #expect(!rig.service.scanning && rig.service.scanResult == "VPN 上找到 1 台")
        #expect(rig.listed == [["id": "remembered-\(hint)", "name": "阿華（VPN）"]])
        #expect(try rig.store.load().entries[hint]?.port == Wire.preferredPort)

        rig.scanAnswer = []
        await rig.service.scanVPN()?.value
        #expect(rig.service.scanResult == "VPN 上沒有找到其他 LAN Nudge")
        rig.scanAnswer = nil
        await rig.service.scanVPN()?.value
        #expect(rig.service.scanResult == "沒有連上 VPN，無法掃描" && !rig.service.scanning)
    }

    @Test func theDefaultsStoreKeepsWhatWasMetAndSaysWhenItCannotRead() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        // Fixed, not one per run: the suite's plist stays in the real ~/Library/Preferences after
        // removePersistentDomain (UserDefaults does not follow HOME). The suite runs serialized.
        let suite = "cc.dotdot.cubi-lan-nudge.test"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DefaultsKnownPeerStore(defaults)
        #expect(try store.load().entries.isEmpty)

        var known = KnownPeers()
        _ = known.heard(from: Fingerprint.hint(a.fingerprint), host: "10.8.0.40", port: Wire.preferredPort, name: "阿華", now: .now)
        try store.save(known)
        #expect(try DefaultsKnownPeerStore(defaults).load() == known)

        // Something kept that is not the app's JSON: the service says so and starts empty.
        defaults.set(Data("not json".utf8), forKey: DefaultsKnownPeerStore.key)
        #expect(throws: (any Error).self) { try store.load() }
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), store: store)
        #expect(rig.service.known.entries.isEmpty)
        let said = rig.logged.contains { $0.hasPrefix("記住的人讀不出來") }
        #expect(said)
    }

    /// The real hello over loopback with mutual TLS (the app's MutualTLSTests way), both listeners on
    /// ports of the system's choosing: the receiving helper remembers the sender at 127.0.0.1.
    @Test func aRealHelloOverLoopbackIsRememberedByTheReceivingHelper() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let b = try LocalIdentity.loadOrCreate(label: Self.labels[1])
        let receiverNetwork = PeerNetwork(identity: b, displayName: "B", advertise: false)
        let store = MemoryKnownPeerStore()
        let receiver = NudgeService(network: receiverNetwork, present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false },
                                    known: store)
        defer { withExtendedLifetime(receiver) {} }
        receiverNetwork.startListener(port: nil)
        let senderNetwork = PeerNetwork(identity: a, displayName: "A", advertise: false)
        senderNetwork.startListener(port: nil)
        let port = try await readyPort(receiverNetwork)
        let senderPort = try await readyPort(senderNetwork)
        #expect(port != Wire.preferredPort && senderPort != Wire.preferredPort)
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let peer = Peer(id: "LANNudge-B", name: "B", hint: Fingerprint.hint(b.fingerprint), candidates: [endpoint])

        #expect(await senderNetwork.hello(peer) == .ack(.displayed))
        let hint = Fingerprint.hint(a.fingerprint)
        #expect(try store.load().entries[hint]?.addresses == ["127.0.0.1"])
        #expect(try store.load().entries[hint]?.port == senderPort)
        #expect(NudgeService.list(receiver.peers) == [["id": "remembered-\(hint)", "name": "A（VPN）"]])
    }

    /// The panel's 掃描 VPN through the helper: answered at once, a second press refused, the result
    /// in the state. The network is made but never run, so PeerNetwork.scanVPN finds no listener and
    /// answers nil without sending anything (its guard on listeningPort).
    @Test func scanVPNIsAnsweredAtOnceAndItsResultStaysInTheState() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let lines = StateLines(), names = MemoryNameStore(name: "alpha", muted: false)
        let app = HelperApp(channel: CubiChannel(output: lines.write), store: names, accessibility: Self.granted, runNetwork: { _ in }) { name in
            PeerNetwork(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), displayName: name, advertise: false)
        }
        app.start()
        let first = await app.handle(CubiChannel.Call(id: 1, action: "scan-vpn", args: [:]))
        #expect(first.ok && first.out["result"] as? String == "掃描中…")
        let second = await app.handle(CubiChannel.Call(id: 2, action: "scan-vpn", args: [:]))
        #expect(!second.ok && second.out["error"] as? String == "正在掃描")
        for _ in 0..<100 where app.service?.scanning != false { try await Task.sleep(for: .milliseconds(20)) }
        let status = await app.handle(CubiChannel.Call(id: 3, action: "status", args: [:]))
        #expect(status.out["scanning"] as? Bool == false && status.out["scanResult"] as? String == "沒有連上 VPN，無法掃描")
    }

    @Test func aDryRunDoesNotScan() async {
        let app = HelperApp(channel: CubiChannel(output: { _ in }), store: MemoryNameStore(name: "alpha", muted: false), dryRun: true,
                            accessibility: Self.granted) { _ in throw CocoaError(.featureUnsupported) }
        app.start()
        let r = await app.handle(CubiChannel.Call(id: 1, action: "scan-vpn", args: [:]))
        #expect(!r.ok && r.out["error"] as? String == "預覽：不掃描")
    }

    /// The whole remembered path with the real network code over loopback (no VPN): A met B on
    /// "Bonjour" (its record's address and port), B leaves, A greets B at the remembered address, lists
    /// it 「B（VPN）」, and a nudge sent to that row reaches B, which remembered A at 127.0.0.1. Every
    /// listener on a port of the system's choosing.
    @Test func aRememberedPeerIsGreetedListedAndNudgedOverLoopback() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let b = try LocalIdentity.loadOrCreate(label: Self.labels[1])
        var shown: [CubiChannel.Ask] = []
        let bNetwork = PeerNetwork(identity: b, displayName: "B", advertise: false)
        let bStore = MemoryKnownPeerStore()
        let bService = NudgeService(network: bNetwork, present: { shown.append($0); return (.shown, shown.count) }, peersChanged: {},
                                    shakeWindow: { false }, screenAway: { false }, known: bStore)
        let aNetwork = PeerNetwork(identity: a, displayName: "A", advertise: false)
        let aService = NudgeService(network: aNetwork, present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false },
                                    screenAway: { false })
        defer { withExtendedLifetime((aService, bService)) {} }
        bNetwork.startListener(port: nil)
        aNetwork.startListener(port: nil)
        let bPort = try await readyPort(bNetwork)
        let aPort = try await readyPort(aNetwork)
        #expect(bPort != Wire.preferredPort && aPort != Wire.preferredPort)
        let bHint = Fingerprint.hint(b.fingerprint)

        aService.setPeers([Peer(id: "LANNudge-B", name: "B", hint: bHint,
                                candidates: [.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: bPort)!)])])
        // B leaves: setPeers greets it on its own (a Task); waited for up to past the 5-second deadline.
        aService.setPeers([])
        for _ in 0..<300 where aService.peers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(NudgeService.list(aService.peers) == [["id": "remembered-\(bHint)", "name": "B（VPN）"]])
        #expect(try bStore.load().entries[Fingerprint.hint(a.fingerprint)]?.addresses == ["127.0.0.1"])

        let result = await aService.send(peerID: "remembered-\(bHint)", effect: "knock")
        #expect(result.ok && result.out["result"] as? String == SendOutcome.ack(.displayed).message)
        #expect(shown.last?.effect == "knock" && shown.last?.from == "A（VPN）")
    }

    /// Never the system's Accessibility permission (asking lists the test runner in System Settings).
    static var granted: AccessibilityPermission {
        AccessibilityPermission(isTrusted: { true }, request: {}, shake: { false })
    }
}

/// Port 0 in a hello: what upstream's hello sends when its listener has no real port yet (PeerNetwork
/// reads `listener?.port`, which is 0, not nil, for a moment after start).
@MainActor
@Suite(.serialized)
struct PortZeroTests {
    /// Its own: suites run side by side and delete their identities before and after.
    static let labels = ["Cubi LAN Nudge Test Port A", "Cubi LAN Nudge Test Port B"]

    /// Received: a peer remembered already keeps the port it had (its address and name still update);
    /// one met for the first time is not kept, since there is no port to reach it at.
    @Test func aHelloWithPortZeroDoesNotReplaceTheRememberedPort() throws {
        defer { Self.labels.forEach(KnownPeersTests.deleteIdentity) }
        Self.labels.forEach(KnownPeersTests.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let rig = KnownPeersTests.Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]))
        let hint = Fingerprint.hint(a.fingerprint)

        #expect(rig.service.receive(from: a.fingerprint, host: "10.8.0.40", .hello(id: UUID(), port: 0, name: "阿華")) == .invalid)
        #expect(try rig.store.load().entries.isEmpty)

        #expect(rig.service.receive(from: a.fingerprint, host: "10.8.0.40", .hello(id: UUID(), port: 50123, name: "阿華")) == .displayed)
        #expect(rig.service.receive(from: a.fingerprint, host: "10.8.0.41", .hello(id: UUID(), port: 0, name: "阿華二")) == .displayed)
        let entry = try #require(try rig.store.load().entries[hint])
        #expect(entry.port == 50123 && entry.addresses.first == "10.8.0.41" && entry.name == "阿華二")

        // A 0 remembered before this check (upstream's KnownPeers.heard keeps whatever came) is no port
        // either: another 0 is not kept on top of it.
        var old = KnownPeers()
        _ = old.heard(from: hint, host: "10.8.0.40", port: 0, name: "阿華", now: .now)
        let seeded = KnownPeersTests.Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), store: MemoryKnownPeerStore(old))
        #expect(seeded.service.receive(from: a.fingerprint, host: "10.8.0.42", .hello(id: UUID(), port: 0, name: "阿華")) == .invalid)
        #expect(try seeded.store.load().entries[hint]?.addresses == ["10.8.0.40"])
    }

    /// Sent: hello and scan wait for a real port; with none (nil) or 0 they send nothing.
    @Test func helloAndScanSendNothingWithoutARealPort() async {
        var ran = 0
        #expect(await NudgeService.whenListening(nil) { ran += 1; return 1 } == nil)
        #expect(await NudgeService.whenListening(0) { ran += 1; return 1 } == nil)
        #expect(await NudgeService.whenListening(50123) { ran += 1; return 1 } == 1)
        #expect(ran == 1)
    }
}

private final class StateLines: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func write(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
}
