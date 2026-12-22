import Foundation
import Security
import Testing
@testable import LanNudgeHelper

// The 接收設定 (75c): 超～醒目, 點確認才消失 and 點確認時通知對方已讀, as calls from the panel, in
// the state and the defaults, in the service the helper starts, and in what Cubi is asked. Inputs:
// the call and key names from the code (set-loud, set-sticky, set-receipts, DefaultsNameStore's
// keys), Cubi's feature names (ServiceProtocol: face, sticky), its face minimum
// (ServiceProtocol.faceMinSeconds, 4) and made-up names and messages.

private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func write(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var states: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return data.split(separator: 0x0a).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
            .filter { $0["type"] as? String == "state" }.compactMap { $0["data"] as? [String: Any] }
    }
}

private final class Defaults: StringDefaults {
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

private struct NoNetwork: Error {}
private let granted = AccessibilityPermission(isTrusted: { true }, request: {}, shake: { false })

// The settings kept from last time reach the service the helper starts with, each of them the
// opposite of its default, so leaving any one out fails here. The service's network is made but
// never started (no listener, no Bonjour browsing); its identity is a throwaway one in the login
// keychain under a label of this test's own, deleted before and after.
@MainActor
@Test func whatWasKeptReachesTheServiceItStartsWith() throws {
    let label = "Cubi LAN Nudge Test E"
    func delete() {
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrLabel: label] as CFDictionary)
    }
    defer { delete() }
    delete()
    let store = MemoryNameStore(name: "Ming", muted: true, loud: true, sticky: true, readReceipts: false)
    var started = 0
    let app = HelperApp(channel: CubiChannel(output: { _ in }), store: store, accessibility: granted, runNetwork: { _ in started += 1 }) { name in
        PeerNetwork(identity: try LocalIdentity.loadOrCreate(label: label), displayName: name, advertise: false)
    }
    app.start()
    let service = try #require(app.service)
    #expect(started == 1)
    #expect(service.muted && service.loud && service.sticky && !service.readReceipts)
}

@MainActor
@Test func whatCubiIsAskedFollowsTheSettings() {
    let all: Set<String> = ["face", "sticky"]
    func ask(_ effect: Effect = .knock, message: String? = "開會", features: Set<String> = all, loud: Bool = false, sticky: Bool = false) -> CubiChannel.Ask {
        NudgeService.ask(effect, from: "alpha", message: message, windowShaken: false, features: features, loud: loud, sticky: sticky)
    }
    // Neither: as before.
    #expect(!ask().loud && !ask().sticky)
    // 超～醒目 alone, message or not.
    #expect(ask(loud: true).loud && ask(message: nil, loud: true).loud && !ask(loud: true).sticky)
    // 點確認才消失: only with a message (the app's), and only where this Cubi has it.
    #expect(ask(sticky: true).sticky)
    #expect(!ask(message: nil, sticky: true).sticky && !ask(message: "", sticky: true).sticky)
    #expect(!ask(features: ["face"], sticky: true).sticky)
    // A face plays as long as Cubi plays it, longer only for a long message; as a knock it does not.
    #expect(NudgeService.faceMinSeconds == 4)
    #expect(ask(.funnyFace, message: nil).seconds == 4 && ask(.funnyFace).seconds == 4)
    let long = String(repeating: "字", count: 60)
    #expect(ask(.funnyFace, message: long).seconds == NudgeService.displaySeconds(message: long) && ask(.funnyFace, message: long).seconds > 4)
    let old = ask(.funnyFace, message: nil, features: [])
    #expect(old.effect == "knock" && old.seconds == NudgeService.displaySeconds(message: old.message))
    #expect(ask(.knock, message: nil).seconds == NudgeService.overlaySeconds)
}

@MainActor
@Test func theReceivingSettingsAreCallsKeptInTheStateAndTheDefaults() async {
    let output = Output()
    let store = MemoryNameStore(name: "alpha", muted: false)
    let app = HelperApp(channel: CubiChannel(output: output.write), store: store, dryRun: true, accessibility: granted) { _ in throw NoNetwork() }
    app.start()
    #expect(output.states.last?["loud"] as? Bool == false && output.states.last?["sticky"] as? Bool == false)
    for (action, key) in [("set-loud", "loud"), ("set-sticky", "sticky")] {
        #expect(await app.handle(CubiChannel.Call(id: 1, action: action, args: [key: "yes"])).ok == false)
        let r = await app.handle(CubiChannel.Call(id: 2, action: action, args: [key: "true"]))
        #expect(r.ok && r.out[key] as? Bool == true)
        let status = await app.handle(CubiChannel.Call(id: 3, action: "status", args: [:]))
        #expect(status.out[key] as? Bool == true)
    }
    #expect(store.loud && store.sticky && !store.muted)

    // 點確認時通知對方已讀: on until turned off, as the app's.
    #expect(output.states.first?["receipts"] as? Bool == true && store.readReceipts)
    #expect(await app.handle(CubiChannel.Call(id: 4, action: "set-receipts", args: ["receipts": "no"])).ok == false)
    let off = await app.handle(CubiChannel.Call(id: 5, action: "set-receipts", args: ["receipts": "false"]))
    #expect(off.ok && off.out["receipts"] as? Bool == false && !store.readReceipts)
    #expect(await app.handle(CubiChannel.Call(id: 6, action: "status", args: [:])).out["receipts"] as? Bool == false)

    // Kept as the app keeps its own: stickyNudges is the app's key.
    let defaults = Defaults()
    let kept = DefaultsNameStore(defaults)
    kept.loud = true
    kept.sticky = true
    #expect(defaults.values["loudNudges"] as? Bool == true && defaults.values["stickyNudges"] as? Bool == true)
    #expect(DefaultsNameStore(defaults).loud && DefaultsNameStore(defaults).sticky)
    #expect(!DefaultsNameStore(Defaults()).loud && !DefaultsNameStore(Defaults()).sticky)
    // sendReadReceipts, the app's key: never set is on, a kept false is off (not bool(forKey:)'s false).
    #expect(DefaultsNameStore(Defaults()).readReceipts)
    kept.readReceipts = false
    #expect(defaults.values["sendReadReceipts"] as? Bool == false && !DefaultsNameStore(defaults).readReceipts)
    kept.readReceipts = true
    #expect(DefaultsNameStore(defaults).readReceipts)
}

@Test func aDryRunReadsTheSettingsFromItsTestDomain() throws {
    let values: [String: Any] = [DefaultsNameStore.key: "測試名", DefaultsNameStore.loudKey: true, DefaultsNameStore.stickyKey: true]
    let chosen = try StoreChoice.store(environment: ["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], ownDomain: "cc.dotdot.cubi-lan-nudge",
                                       domain: { _ in values }, user: { MemoryNameStore(name: nil, muted: false) })
    #expect(chosen.dryRun && chosen.store.loud && chosen.store.sticky && !chosen.store.muted)
    // Read receipts: not in the domain is on, as in the user's defaults.
    #expect(chosen.store.readReceipts)
    let odd = try StoreChoice.store(environment: ["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], ownDomain: "cc.dotdot.cubi-lan-nudge",
                                    domain: { _ in [DefaultsNameStore.loudKey: "yes", DefaultsNameStore.readReceiptsKey: "no"] },
                                    user: { MemoryNameStore(name: nil, muted: false) })
    #expect(!odd.store.loud && !odd.store.sticky && odd.store.readReceipts)
    let off = try StoreChoice.store(environment: ["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], ownDomain: "cc.dotdot.cubi-lan-nudge",
                                    domain: { _ in [DefaultsNameStore.readReceiptsKey: false] }, user: { MemoryNameStore(name: nil, muted: false) })
    #expect(!off.store.readReceipts)
}

// The 桌寵 (Cubi 0.4 `companion`): off and yellow (7, the colour Cubi draws one in without a
// `color`) until set; a kept colour that is not one of Cubi's 0–9 reads as yellow.
@Test func thePetIsKeptOffAndYellowUntilSet() throws {
    let defaults = Defaults()
    let kept = DefaultsNameStore(defaults)
    #expect(!kept.petShown && kept.petColor == 7)
    kept.petShown = true
    kept.petColor = 2
    #expect(defaults.values["petShown"] as? Bool == true && defaults.values["petColor"] as? Int == 2)
    #expect(DefaultsNameStore(defaults).petShown && DefaultsNameStore(defaults).petColor == 2)
    for odd: Any in [10, -1, "3", true, 2.5] {
        defaults.values["petColor"] = odd
        #expect(DefaultsNameStore(defaults).petColor == 7, "\(odd)")
    }
    // A dry run reads them from its test domain, as the other settings.
    let chosen = try StoreChoice.store(environment: ["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], ownDomain: "cc.dotdot.cubi-lan-nudge",
                                       domain: { _ in [DefaultsNameStore.petShownKey: true, DefaultsNameStore.petColorKey: 4] },
                                       user: { MemoryNameStore(name: nil, muted: false) })
    #expect(chosen.store.petShown && chosen.store.petColor == 4)
    let none = try StoreChoice.store(environment: ["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], ownDomain: "cc.dotdot.cubi-lan-nudge",
                                     domain: { _ in [DefaultsNameStore.petColorKey: 12] }, user: { MemoryNameStore(name: nil, muted: false) })
    #expect(!none.store.petShown && none.store.petColor == 7)
    // A dry run's copy of the user's store keeps them too.
    let copy = MemoryNameStore(copying: MemoryNameStore(name: nil, muted: false, petShown: true, petColor: 8))
    #expect(copy.petShown && copy.petColor == 8)
}
