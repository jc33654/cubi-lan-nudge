import Foundation
import Network
import Security
import Testing
@testable import LanNudgeHelper

// What v0.5.1 of the app added, as the helper takes it: the funny face, and read receipts for ours.
// Over loopback with real keychain identities, as NudgeServiceTests: two throwaway identities in the
// login keychain, deleted before and after, under labels of their own. Inputs: the effect names and
// limits from the code (Effect, CubiChannel.messageLimit, NudgeService.faceTooOld), the app's
// SentLog capacity, Cubi 0.3.0's feature names `face` and `sticky`, and made-up text.

@MainActor
@Suite(.serialized)
struct ReadReceiptTests {
    private static let labels = ["Cubi LAN Nudge Test C", "Cubi LAN Nudge Test D"]

    private static func deleteIdentity(_ label: String) {
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrLabel: label] as CFDictionary)
    }

    @Test func aFunnyFaceIsCubisFaceOrAKnockSayingSo() {
        #expect(NudgeService.cubiEffect(.funnyFace) == "face")
        #expect(NudgeService.effect(cubi: "face") == .funnyFace)
        #expect(NudgeService.effect(cubi: "funnyFace") == nil)
        #expect(NudgeService.shown(.funnyFace, message: nil, features: ["face"]) == ("face", nil))
        #expect(NudgeService.shown(.funnyFace, message: "嗨", features: ["face"]) == ("face", "嗨"))
        // A Cubi without the face: a knock, and the bubble says what it was.
        #expect(NudgeService.shown(.funnyFace, message: nil, features: []) == ("knock", "做鬼臉"))
        #expect(NudgeService.shown(.funnyFace, message: "嗨", features: []) == ("knock", "做鬼臉：嗨"))
        // The others are never changed.
        for effect in [Effect.cartoonShock, .shake, .knock] {
            #expect(NudgeService.shown(effect, message: "嗨", features: []) == (NudgeService.cubiEffect(effect), "嗨"))
        }
    }

    @Test func theFaceMessageStaysWithinCubisLimitCountedInCharacters() throws {
        // "做鬼臉：" is 4 characters. 55 more plus one emoji with a skin tone (one character, two
        // scalars) make exactly 60; one character more and the end is cut, never inside the emoji.
        let emoji = "👍🏽"
        let exact = String(repeating: "中", count: CubiChannel.messageLimit - 5) + emoji
        let fits = try #require(NudgeService.shown(.funnyFace, message: exact, features: []).message)
        #expect(fits.count == CubiChannel.messageLimit && fits.hasSuffix(emoji))
        let over = try #require(NudgeService.shown(.funnyFace, message: exact + "中", features: []).message)
        #expect(over.count == CubiChannel.messageLimit && over.hasSuffix(emoji))
        let past = try #require(NudgeService.shown(.funnyFace, message: "中" + exact, features: []).message)
        #expect(past.count == CubiChannel.messageLimit && !past.hasSuffix(emoji) && past.hasSuffix("中"))
        #expect(past.unicodeScalars.count <= CubiChannel.messageLimit * 4)
    }

    @Test func theAppsSentLogForgetsTheOldestPastItsCapacity() {
        var log = SentLog()
        let ids = (0...log.capacity).map { _ in UUID() }
        for id in ids { log.remember(id, hint: "AB", name: "B") }
        #expect(log.claim(ids[0], from: "ABCD") == nil)
        #expect(log.claim(ids[log.capacity], from: "ABCD") == "B")
    }

    @Test func aReadReceiptIsBelievedFromWhereOursWentOnceAndNotWhilePaused() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let b = try LocalIdentity.loadOrCreate(label: Self.labels[1])

        // B takes whatever comes; A, the sender, hears its read receipts.
        let receiverNetwork = PeerNetwork(identity: b, displayName: "B", advertise: false)
        let receiver = NudgeService(network: receiverNetwork, present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false })
        defer { withExtendedLifetime(receiver) {} }
        receiverNetwork.startListener(port: nil)
        let senderNetwork = PeerNetwork(identity: a, displayName: "A", advertise: false)
        var reads: [String] = []
        let sender = NudgeService(network: senderNetwork, present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false },
                                  readReceived: { reads.append($0) })
        senderNetwork.startListener(port: nil)
        let toB = try await endpoint(receiverNetwork), toA = try await endpoint(senderNetwork)
        sender.setPeers([Peer(id: "LANNudge-B", name: "B", hint: Fingerprint.hint(b.fingerprint), candidates: [toB])])

        // Taken by B: remembered. B's receipt over the network is believed once, by B's name.
        let first = UUID()
        #expect(await sender.send(peerID: "LANNudge-B", effect: "knock", id: first).ok)
        let peerA = Peer(id: "LANNudge-A", name: "A", hint: Fingerprint.hint(a.fingerprint), candidates: [toA])
        #expect(await receiverNetwork.sendReadReceipt(for: first, to: peerA) == .ack(.displayed))
        #expect(reads == ["B"])
        #expect(await receiverNetwork.sendReadReceipt(for: first, to: peerA) == .ack(.invalid))
        #expect(reads == ["B"])

        // One never sent, or a receipt from a device ours did not go to, is not believed.
        #expect(sender.receive(from: b.fingerprint, .read(id: UUID())) == .invalid)
        try await Task.sleep(for: .seconds(6))   // past the app's 5 s per sender
        let second = UUID()
        #expect(await sender.send(peerID: "LANNudge-B", effect: "zap", id: second).ok)
        #expect(sender.receive(from: a.fingerprint, .read(id: second)) == .invalid)
        // While paused it is still answered as taken, and not shown.
        sender.setMuted(true)
        #expect(sender.receive(from: b.fingerprint, .read(id: second)) == .displayed)
        #expect(reads == ["B"])
        sender.setMuted(false)

        // Not taken (nobody listening there): nothing remembered.
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        sender.setPeers([Peer(id: "LANNudge-X", name: "X", hint: Fingerprint.hint(b.fingerprint), candidates: [nowhere])])
        let lost = UUID()
        #expect(await sender.send(peerID: "LANNudge-X", effect: "knock", id: lost).ok == false)
        #expect(sender.receive(from: b.fingerprint, .read(id: lost)) == .invalid)
    }

    // 75c, 點確認才消失: B shows A's nudge (it has a message) waiting for 確認, and only Cubi's
    // `confirmed` for that `present` has B send the read receipt, which A shows as "B"; with
    // 點確認時通知對方已讀 off (the app's sendReadReceipts), nothing is sent.
    @Test(arguments: [true, false])
    func confirmingAStickyOneTellsItsSenderUnlessTurnedOff(receipts: Bool) async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let b = try LocalIdentity.loadOrCreate(label: Self.labels[1])

        let receiverNetwork = PeerNetwork(identity: b, displayName: "B", advertise: false)
        var shown: [CubiChannel.Ask] = []
        let receiver = NudgeService(network: receiverNetwork, present: { shown.append($0); return (.shown, shown.count) }, peersChanged: {},
                                    shakeWindow: { false }, cubiFeatures: ["face", "sticky"],
                                    // Not this Mac's own screen: locked or asleep, B would queue it (the rule under test elsewhere).
                                    screenAway: { false })
        defer { withExtendedLifetime(receiver) {} }
        receiver.setSticky(true)
        receiver.setReadReceipts(receipts)
        receiverNetwork.startListener(port: nil)
        let senderNetwork = PeerNetwork(identity: a, displayName: "A", advertise: false)
        var reads: [String] = []
        let sender = NudgeService(network: senderNetwork, present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false },
                                  readReceived: { reads.append($0) })
        defer { withExtendedLifetime(sender) {} }
        senderNetwork.startListener(port: nil)
        let toB = try await endpoint(receiverNetwork), toA = try await endpoint(senderNetwork)
        sender.setPeers([Peer(id: "LANNudge-B", name: "B", hint: Fingerprint.hint(b.fingerprint), candidates: [toB])])
        receiver.setPeers([Peer(id: "LANNudge-A", name: "A", hint: Fingerprint.hint(a.fingerprint), candidates: [toA])])

        #expect(await sender.send(peerID: "LANNudge-B", effect: "knock", message: "開會").ok)
        try #require(shown.count == 1)
        #expect(shown[0].sticky)
        // Nothing before 確認, nor for another present's id.
        receiver.confirmed(2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reads.isEmpty)
        receiver.confirmed(1)
        if receipts {
            for _ in 0..<100 where reads.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
            #expect(reads == ["B"])
        } else {
            // Longer than it took when on (loopback, well under a second).
            try await Task.sleep(for: .seconds(1))
            #expect(reads.isEmpty)
        }
    }

    @Test func aFaceToACopyThatDoesNotKnowItSaysSo() async throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let a = try LocalIdentity.loadOrCreate(label: Self.labels[0])
        let b = try LocalIdentity.loadOrCreate(label: Self.labels[1])
        // B answers as a copy before 0.5.0 answers a funny face: invalid.
        let receiverNetwork = PeerNetwork(identity: b, displayName: "B", advertise: false)
        receiverNetwork.onRequest = { _, _, _ in .invalid }
        receiverNetwork.startListener(port: nil)
        let sender = NudgeService(network: PeerNetwork(identity: a, displayName: "A", advertise: false),
                                  present: { _ in (.shown, 1) }, peersChanged: {}, shakeWindow: { false })
        sender.setPeers([Peer(id: "LANNudge-B", name: "B", hint: Fingerprint.hint(b.fingerprint), candidates: [try await endpoint(receiverNetwork)])])
        let result = await sender.send(peerID: "LANNudge-B", effect: "face")
        #expect(!result.ok && result.out["result"] as? String == NudgeService.faceTooOld)
        withExtendedLifetime(receiverNetwork) {}
    }

    private func endpoint(_ network: PeerNetwork) async throws -> NWEndpoint {
        var port: UInt16?
        for _ in 0..<50 where port == nil {
            try await Task.sleep(for: .milliseconds(20))
            port = network.listeningPort
        }
        return NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: try #require(port))!)
    }
}
