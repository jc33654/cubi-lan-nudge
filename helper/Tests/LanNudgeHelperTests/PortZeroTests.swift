import Foundation
import Network
import Security
import Testing
@testable import LanNudgeHelper

// Moved out of KnownPeersTests.swift as it was (that file was over 300 lines).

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
