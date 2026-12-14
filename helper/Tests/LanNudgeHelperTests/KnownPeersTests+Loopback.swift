import Foundation
import Network
import Security
import Testing
@testable import LanNudgeHelper

// The loopback halves of KnownPeersTests (real PeerNetworks, mutual TLS on 127.0.0.1), moved out of
// KnownPeersTests.swift as they were (that file was over 300 lines). Same suite: its identities, its
// serialized runs.
extension KnownPeersTests {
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
}
