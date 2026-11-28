import Foundation
import Testing
@testable import LanNudgeHelper

// 點確認才消失 and 超～醒目 in the service (75c), on NudgeServiceTests' Rig and its throwaway
// keychain identity (same suite, so never beside its other tests). Rules from the app's AppModel
// (v0.5.1): sticky only with a message, a line of 10 and three each, the screen away counts as busy.
// The Cubi is one with face and sticky (ServiceProtocol's features).
extension NudgeServiceTests {
    private static let features: Set<String> = ["face", "sticky"]

    @Test func aStickyOneHoldsTheScreenUntilItsOwnConfirmed() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), features: Self.features)
        defer { withExtendedLifetime(rig) {} }
        rig.service.setSticky(true)
        rig.service.setLoud(true)

        // With a message: sticky and loud, and no timer lets the next one in.
        #expect(rig.ask("s1", 0, message: "開會") == .displayed)
        #expect(rig.asked.count == 1 && rig.asked[0].sticky && rig.asked[0].loud)
        #expect(rig.timers.isEmpty)
        #expect(rig.ask("s2", 0.5) == .queued)
        // Another id is not this one's: nothing moves.
        rig.service.confirmed(99)
        #expect(rig.timers.isEmpty && rig.asked.count == 1)
        // Its own: the app's gap, then the next, which has no message, so is not sticky.
        rig.service.confirmed(1)
        #expect(rig.fire() == NudgeService.queueGap)
        #expect(rig.asked.count == 2 && !rig.asked[1].sticky && rig.asked[1].loud)
        // That one goes by its time as before; a second confirmed for the first changes nothing.
        rig.service.confirmed(1)
        #expect(rig.fire() == NudgeService.overlaySeconds + NudgeService.queueGap)

        // Off: as before 75c.
        rig.service.setSticky(false)
        rig.service.setLoud(false)
        #expect(rig.ask("s3", 10, message: "開會") == .displayed)
        #expect(!rig.asked[2].sticky && !rig.asked[2].loud && rig.timers.count == 1)
    }

    @Test func withStickyTheLineIsTenThreeEachAndWaitsForTheScreen() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), features: Self.features)
        defer { withExtendedLifetime(rig) {} }
        rig.service.setSticky(true)
        #expect(rig.ask("s0", 0, message: "開會") == .displayed)
        // Three from one sender (the app's 5 s between them), then no more from it.
        #expect(rig.ask("a", 0.1) == .queued && rig.ask("a", 6) == .queued && rig.ask("a", 12) == .queued)
        #expect(rig.ask("a", 18) == .rateLimited)
        // Ten in all.
        for i in 0..<7 { #expect(rig.ask("b\(i)", 18 + Double(i) * 0.1) == .queued) }
        #expect(rig.service.waiting == 10 && rig.ask("c", 19) == .rateLimited)
        // Without sticky the app's line: what is in it stays, nothing more gets in.
        rig.service.setSticky(false)
        #expect(rig.ask("d", 20) == .rateLimited && rig.service.waiting == 10)
    }

    @Test func withStickyTheScreenAwayKeepsTheLine() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), features: Self.features)
        defer { withExtendedLifetime(rig) {} }
        rig.service.setSticky(true)

        // Locked: it waits, Cubi not asked; looked at again every awayRetry until the screen is back.
        rig.away = true
        #expect(rig.ask("s1", 0, message: "開會") == .queued)
        #expect(rig.asked.isEmpty && rig.service.waiting == 1)
        #expect(rig.fire() == NudgeService.awayRetry)
        #expect(rig.asked.isEmpty && rig.service.waiting == 1)
        rig.away = false
        #expect(rig.fire() == NudgeService.awayRetry)
        #expect(rig.asked.count == 1 && rig.asked[0].sticky && rig.service.waiting == 0)
        rig.service.confirmed(1)
        _ = rig.fire()

        // Cubi says unavailable all the same (it saw the lock first): the line is kept, not dropped.
        rig.answer = .unavailable
        #expect(rig.ask("s2", 10, message: "開會") == .unavailable)
        #expect(rig.ask("s3", 10.5) == .queued)
        #expect(rig.fire() == NudgeService.awayRetry)
        #expect(rig.service.waiting == 1)
        rig.answer = .shown
        #expect(rig.fire() == NudgeService.awayRetry)
        #expect(rig.asked.last?.from.contains("s3") == true && rig.service.waiting == 0)
        // Without sticky, unavailable ends the line as in the app: queueMuteAndRefusalFollowTheApp.
    }

    @Test func aStickyPreviewWaitsForConfirmedAndTellsNobody() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), features: Self.features)
        defer { withExtendedLifetime(rig) {} }
        rig.service.setSticky(true)
        #expect(rig.service.preview(.funnyFace, from: "alpha", message: "看這裡") == .shown)
        #expect(rig.asked[0].sticky && rig.asked[0].effect == "face" && rig.asked[0].seconds == NudgeService.faceMinSeconds)
        #expect(rig.timers.isEmpty)
        rig.service.confirmed(1)
        #expect(rig.fire() == NudgeService.queueGap)
    }

    @Test func withReadReceiptsOffConfirmedStillLetsTheNextIn() throws {
        defer { Self.labels.forEach(Self.deleteIdentity) }
        Self.labels.forEach(Self.deleteIdentity)
        let rig = Rig(identity: try LocalIdentity.loadOrCreate(label: Self.labels[1]), features: Self.features)
        defer { withExtendedLifetime(rig) {} }
        #expect(rig.service.readReceipts)
        rig.service.setSticky(true)
        rig.service.setReadReceipts(false)
        #expect(rig.ask("s1", 0, message: "開會") == .displayed && rig.ask("s2", 0.5) == .queued)
        rig.service.confirmed(1)
        #expect(rig.fire() == NudgeService.queueGap)
        #expect(rig.asked.count == 2 && rig.service.waiting == 0)
    }
}
