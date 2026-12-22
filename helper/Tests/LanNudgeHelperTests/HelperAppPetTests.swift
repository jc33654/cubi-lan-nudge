import Foundation
import Testing
@testable import LanNudgeHelper

// The 桌寵: Cubi 0.4's desktop cat for this plugin, asked for with a `companion` line. Inputs:
// Cubi's feature names in its hello (Cubi 338a792 ServiceProtocol.swift:29: face, sticky,
// companion; 0.3 had only the first two), the `companion` line as Cubi takes it (Cubi
// docs/plugins/reference.md:203: `show` true/false, `color` 0–9 optional), the colour Cubi draws
// one in when none is given (Companions.swift:90, 7), and the call names from the code
// (set-pet, set-pet-color, status). No name is set, so no network and no keychain.

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func write(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    private var objects: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return data.split(separator: 0x0a).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }
    /// The `companion` lines, as (show, color).
    var pets: [(show: Bool, color: Int?)] {
        objects.filter { $0["type"] as? String == "companion" }.map { ($0["show"] as? Bool ?? false, $0["color"] as? Int) }
    }
    var lastState: [String: Any]? { objects.last { $0["type"] as? String == "state" }?["data"] as? [String: Any] }
}

private struct NoNetwork: Error {}
private let granted = AccessibilityPermission(isTrusted: { true }, request: {}, shake: { false })
private let cubi04: Set<String> = ["face", "sticky", "companion"]
private let cubi03: Set<String> = ["face", "sticky"]

@MainActor
private func helper(_ store: NameStore, features: Set<String> = cubi04, dryRun: Bool = false) -> (HelperApp, Lines) {
    let lines = Lines()
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: store, dryRun: dryRun, accessibility: granted,
                        cubiFeatures: features) { _ in throw NoNetwork() }
    return (app, lines)
}

private func set(_ action: String, _ args: [String: String]) -> CubiChannel.Call {
    CubiChannel.Call(id: 1, action: action, args: args)
}

/// The state as it is now: `state` lines go out at most once a second (HelperApp.stateInterval).
@MainActor
private func status(_ app: HelperApp) async -> [String: Any] {
    await app.handle(set("status", [:])).out
}

@MainActor
@Test func onHelloTheCatIsAskedForOnlyWhenKeptOnAndThisCubiHasIt() {
    for (shown, features, expected) in [(true, cubi04, 1), (false, cubi04, 0), (true, cubi03, 0), (false, cubi03, 0)] {
        let (app, lines) = helper(MemoryNameStore(name: nil, muted: false, petShown: shown, petColor: 3), features: features)
        app.start()
        #expect(lines.pets.count == expected, "shown \(shown), features \(features.sorted())")
        if expected == 1 { #expect(lines.pets.first?.show == true && lines.pets.first?.color == 3) }
        #expect(lines.lastState?["pet"] as? Bool == shown)
        #expect(lines.lastState?["petColor"] as? Int == 3)
        #expect(lines.lastState?["petSupported"] as? Bool == features.contains("companion"))
    }
}

// Cubi starts a new helper whenever the service restarts (Cubi relaunched, the switch turned off
// and on): each one says hello again, and the cat comes back as it was kept.
@MainActor
@Test func aRestartedServiceAsksForTheCatAgainAsKept() {
    let on = MemoryNameStore(name: nil, muted: false, petShown: true, petColor: 5)
    for _ in 0..<2 {
        let (app, lines) = helper(on)
        app.start()
        #expect(lines.pets.count == 1 && lines.pets.first?.show == true && lines.pets.first?.color == 5)
    }
    let off = MemoryNameStore(name: nil, muted: false)
    for _ in 0..<2 {
        let (app, lines) = helper(off)
        app.start()
        #expect(lines.pets.isEmpty)
    }
}

@MainActor
@Test func theSwitchIsKeptAndToldToCubi() async {
    let store = MemoryNameStore(name: nil, muted: false)
    let (app, lines) = helper(store)
    app.start()
    // Off by default: no cat, yellow.
    #expect(lines.pets.isEmpty && !store.petShown && store.petColor == 7)
    #expect(await app.handle(set("set-pet", ["pet": "yes"])).ok == false)
    #expect(await app.handle(set("set-pet", [:])).ok == false)
    #expect(lines.pets.isEmpty && !store.petShown)

    let on = await app.handle(set("set-pet", ["pet": "true"]))
    #expect(on.ok && on.out["pet"] as? Bool == true && store.petShown)
    #expect(lines.pets.count == 1 && lines.pets.last?.show == true && lines.pets.last?.color == 7)
    #expect(await status(app)["pet"] as? Bool == true)

    let off = await app.handle(set("set-pet", ["pet": "false"]))
    #expect(off.ok && !store.petShown)
    #expect(lines.pets.count == 2 && lines.pets.last?.show == false && lines.pets.last?.color == nil)
}

@MainActor
@Test func aColourOutsideCubisIsRefusedAndAChangeReachesAShownCat() async {
    let store = MemoryNameStore(name: nil, muted: false)
    let (app, lines) = helper(store)
    app.start()
    for bad in ["10", "-1", "a", "", "07", "+7", "3.0"] {
        #expect(await app.handle(set("set-pet-color", ["color": bad])).ok == false, "\(bad)")
    }
    #expect(await app.handle(set("set-pet-color", [:])).ok == false)
    #expect(store.petColor == 7)

    // Off: kept, Cubi not asked.
    let kept = await app.handle(set("set-pet-color", ["color": "0"]))
    #expect(kept.ok && kept.out["petColor"] as? Int == 0 && store.petColor == 0)
    #expect(lines.pets.isEmpty)
    #expect(await status(app)["petColor"] as? Int == 0)

    // On: the cat comes in the kept colour, and a change goes out at once.
    _ = await app.handle(set("set-pet", ["pet": "true"]))
    #expect(lines.pets.last?.color == 0)
    _ = await app.handle(set("set-pet-color", ["color": "9"]))
    #expect(lines.pets.count == 2 && lines.pets.last?.show == true && lines.pets.last?.color == 9)
}

// A 0.3 Cubi drops a `companion` line: nothing is sent, the switch is still kept (it takes effect
// once Cubi is 0.4), and the state says so for the panel to grey it out.
@MainActor
@Test func withACubiWithoutTheCatTheSwitchIsKeptButNothingIsSent() async {
    let store = MemoryNameStore(name: nil, muted: false)
    let (app, lines) = helper(store, features: cubi03)
    app.start()
    #expect(await app.handle(set("set-pet", ["pet": "true"])).ok)
    #expect(await app.handle(set("set-pet-color", ["color": "2"])).ok)
    #expect(store.petShown && store.petColor == 2)
    #expect(lines.pets.isEmpty)
    let now = await status(app)
    #expect(now["petSupported"] as? Bool == false && now["pet"] as? Bool == true && now["petColor"] as? Int == 2)
}

// Cubi's offline panel picture: the state as kept, never a cat.
@MainActor
@Test func aDryRunNeverAsksForTheCat() async {
    let store = MemoryNameStore(name: nil, muted: false, petShown: true, petColor: 4)
    let (app, lines) = helper(store, dryRun: true)
    app.start()
    _ = await app.handle(set("set-pet", ["pet": "true"]))
    _ = await app.handle(set("set-pet-color", ["color": "6"]))
    #expect(lines.pets.isEmpty)
    let now = await status(app)
    #expect(now["pet"] as? Bool == true && now["petColor"] as? Int == 6 && now["petSupported"] as? Bool == true)
}
