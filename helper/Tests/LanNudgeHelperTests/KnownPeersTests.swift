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
    static let labels = ["Cubi LAN Nudge Test C", "Cubi LAN Nudge Test D"]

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
                                   present: { [unowned self] in asked.append($0); return (.shown, asked.count) },
                                   peersChanged: { [unowned self] in changes += 1 }, shakeWindow: { false },
                                   screenAway: { false }, log: { [unowned self] in logged.append($0) }, known: store,
                                   hello: { [unowned self] peer in greeted.append(peer.hint); return helloAnswer },
                                   scan: { [unowned self] in
                                       if scanPause > .zero { try? await Task.sleep(for: scanPause) }
                                       return scanAnswer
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
        let suite = "cc.dotdot.cubi-lan-nudge.test-\(UUID().uuidString)"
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
        var ports: (UInt16?, UInt16?) = (nil, nil)
        for _ in 0..<50 where ports.0 == nil || ports.1 == nil {
            try await Task.sleep(for: .milliseconds(20))
            ports = (receiverNetwork.listeningPort, senderNetwork.listeningPort)
        }
        let port = try #require(ports.0)
        #expect(port != Wire.preferredPort && ports.1 != Wire.preferredPort)
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let peer = Peer(id: "LANNudge-B", name: "B", hint: Fingerprint.hint(b.fingerprint), candidates: [endpoint])

        #expect(await senderNetwork.hello(peer) == .ack(.displayed))
        let hint = Fingerprint.hint(a.fingerprint)
        #expect(try store.load().entries[hint]?.addresses == ["127.0.0.1"])
        #expect(try store.load().entries[hint]?.port == ports.1)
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

    /// Never the system's Accessibility permission (asking lists the test runner in System Settings).
    static var granted: AccessibilityPermission {
        AccessibilityPermission(isTrusted: { true }, request: {}, shake: { false })
    }
}

private final class StateLines: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func write(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
}
