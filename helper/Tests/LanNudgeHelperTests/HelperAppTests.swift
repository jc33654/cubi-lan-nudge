import Foundation
import Testing
@testable import LanNudgeHelper

// The helper before and after the user sets a name. `makeNetwork` only records the name it was
// asked for and throws: nothing here touches the keychain or the network. Lines are what the
// channel writes; `set-name`, `send` and their args are the calls the plugin's panel will make.

private final class MemoryNames: NameStore {
    var name: String?
    var muted = false
    var loud = false
    var sticky = false
    var readReceipts = true
    var petShown = false
    var petColor = CubiChannel.defaultColor
}

private struct NoNetwork: Error {}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func write(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var objects: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return data.split(separator: 0x0a).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }
    var states: [[String: Any]] { objects.filter { $0["type"] as? String == "state" }.compactMap { $0["data"] as? [String: Any] } }
}

// The system's Accessibility permission is never asked here: asking lists the test runner in
// System Settings › Accessibility (real-machine 2: swiftpm-testing-helper had asked 41 times).
@MainActor private var granted: AccessibilityPermission { Permission(trusted: true).permission }

/// Answers as told and counts what it was asked.
@MainActor private final class Permission {
    let trusted: Bool
    var checks = 0, requests = 0, shakes = 0
    init(trusted: Bool) { self.trusted = trusted }
    var permission: AccessibilityPermission {
        AccessibilityPermission(isTrusted: { self.checks += 1; return self.trusted }, request: { self.requests += 1 },
                                shake: { self.shakes += 1; return false })
    }
}

@MainActor
@Test func withoutANameNothingStartsAndTheStateSaysSo() async throws {
    let lines = Lines(), names = MemoryNames()
    var asked: [String] = []
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: names, accessibility: granted) { name in
        asked.append(name); throw NoNetwork()
    }
    app.start()
    #expect(asked.isEmpty)
    #expect(app.service == nil)
    #expect(lines.states.last?["needsName"] as? Bool == true)
    #expect(lines.states.last?["name"] == nil)

    // Sending before a name: refused, still nothing started.
    let send = await app.handle(CubiChannel.Call(id: 1, action: "send", args: ["peer": "LANNudge-0", "effect": "zap"]))
    #expect(!send.ok && asked.isEmpty)

    // A name with nothing visible in it is no name.
    let blank = await app.handle(CubiChannel.Call(id: 2, action: "set-name", args: ["name": "\n\u{202E} "]))
    #expect(!blank.ok && names.name == nil && asked.isEmpty)

    // A name: kept (made plain), and only now is the network asked for, with it.
    let set = await app.handle(CubiChannel.Call(id: 3, action: "set-name", args: ["name": " alpha\u{2028} "]))
    #expect(set.ok && set.out["name"] as? String == "alpha")
    #expect(names.name == "alpha")
    #expect(asked == ["alpha"])
    // The network could not be made (here it always throws, as a refused keychain would): the
    // state says why, for the panel, instead of an empty neighbourhood (F-P2-6).
    #expect((app.problem ?? "").hasPrefix("鑰匙圈："))

    // The state follows, at most once per interval, the last change included: waited for (up to a
    // deadline far past the interval) rather than slept a fixed time, as the main actor's timer runs
    // late while suites beside this one keep it busy.
    let deadline = ContinuousClock.now + .seconds(5)
    while lines.states.last?["needsName"] as? Bool != false, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(lines.states.last?["needsName"] as? Bool == false)
    #expect(lines.states.last?["name"] as? String == "alpha")
    #expect((lines.states.last?["problem"] as? String ?? "").hasPrefix("鑰匙圈："))
    #expect(lines.states.count <= 2)

    // 暫停接收: kept, and in the state; anything but "true"/"false" refused.
    #expect(await app.handle(CubiChannel.Call(id: 5, action: "set-muted", args: ["muted": "yes"])).ok == false)
    let mute = await app.handle(CubiChannel.Call(id: 6, action: "set-muted", args: ["muted": "true"]))
    #expect(mute.ok && names.muted)
    try await Task.sleep(for: HelperApp.stateInterval + .milliseconds(300))
    #expect(lines.states.last?["muted"] as? Bool == true)

    // Unknown actions are refused, their name made plain for the answer.
    let other = await app.handle(CubiChannel.Call(id: 4, action: "rm\n-rf", args: [:]))
    #expect(!other.ok && (other.out["error"] as? String)?.contains("\n") == false)
}

@MainActor
@Test func aNameAlreadySetStartsTheNetworkRightAway() {
    let names = MemoryNames()
    names.name = "alpha"
    var asked: [String] = []
    let app = HelperApp(channel: CubiChannel(output: { _ in }), store: names, accessibility: granted) { name in
        asked.append(name); throw NoNetwork()
    }
    app.start()
    #expect(asked == ["alpha"])
}

@MainActor
@Test func manyChangesMakeFewStatesAndTheLastOneGoesOut() async throws {
    let lines = Lines(), names = MemoryNames()
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: names, accessibility: granted) { _ in throw NoNetwork() }
    let first = ContinuousClock.now
    for _ in 0..<20 { app.stateChanged() }
    #expect(lines.states.count == 1)
    names.name = "alpha"
    app.stateChanged()
    // Waited for rather than slept a fixed time: the timer is on the main actor, which suites running
    // beside this one keep busy (keychain identities, TLS callbacks). Never before stateInterval
    // after the first went out (the throttle); at all within the deadline (the last change goes out).
    while lines.states.count < 2, ContinuousClock.now - first < .seconds(5) { try await Task.sleep(for: .milliseconds(10)) }
    let arrived = ContinuousClock.now
    #expect(lines.states.count == 2)
    #expect(arrived - first >= HelperApp.stateInterval)
    #expect(lines.states.last?["name"] as? String == "alpha")
}

// F-P2-5 (review of P2 v2): a suite named after the helper's own bundle identifier is nil, so the
// name was never kept. The store now uses the standard defaults, the helper's own domain; that
// standard defaults keep a value across runs is Foundation's (the reviewer's probe: set, read back
// in the next run, seen by `defaults read`). Here: the default is .standard, and the store reads
// back what it wrote, through an in-memory stand-in so the test writes nothing to disk.
private final class MemoryDefaults: StringDefaults {
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@Test func theNameIsKeptInTheHelpersOwnDefaults() {
    #expect(DefaultsNameStore().defaults === UserDefaults.standard)
    let memory = MemoryDefaults()
    let store = DefaultsNameStore(memory)
    #expect(store.name == nil)
    store.name = "alpha"
    #expect(memory.values[DefaultsNameStore.key] as? String == "alpha")
    #expect(DefaultsNameStore(memory).name == "alpha")
}

@MainActor
@Test func theStateCarriesAProblemOnlyWhenThereIsOne() {
    #expect(HelperApp.stateData(name: "alpha", peers: [])["problem"] == nil)
    #expect(HelperApp.stateData(name: "alpha", peers: [], problem: "x")["problem"] as? String == "x")
}

// Cubi's offline panel picture (`--render-panel --with-service`, CUBI_RENDER=1): the name as the
// user's store has it, nothing written back to that store, never the network or the keychain.
@MainActor
@Test func aDryRunReadsTheNameButNeverStartsTheNetworkOrWrites() async {
    let lines = Lines(), names = MemoryNames()
    names.name = "alpha"
    var asked: [String] = []
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: MemoryNameStore(copying: names), dryRun: true, accessibility: granted) { name in
        asked.append(name); throw NoNetwork()
    }
    app.start()
    #expect(asked.isEmpty && app.service == nil)
    #expect(lines.states.last?["name"] as? String == "alpha")
    #expect((app.problem ?? "").hasPrefix("預覽"))
    // Calls from the panel behave, and change only the copy.
    #expect(await app.handle(CubiChannel.Call(id: 1, action: "set-name", args: ["name": "beta"])).ok)
    #expect(await app.handle(CubiChannel.Call(id: 2, action: "set-muted", args: ["muted": "true"])).ok)
    #expect(names.name == "alpha" && !names.muted && asked.isEmpty)
}

// P4: the panel's `status` (the state, asked for) and `preview` (the app's 預覽動畫, on this Mac
// only). Cubi's answers to `present` are its `presented` lines: ok, busy, unavailable
// (ServiceProtocol.presentFailures).
@MainActor
@Test func statusIsTheStateAndPreviewAsksCubiOnly() async {
    let lines = Lines(), names = MemoryNames()
    names.name = "alpha"
    var asked: [String] = []
    let channel = CubiChannel(output: lines.write)
    let app = HelperApp(channel: channel, store: names, accessibility: granted) { name in asked.append(name); throw NoNetwork() }
    app.start()

    let status = await app.handle(CubiChannel.Call(id: 1, action: "status", args: [:]))
    #expect(status.ok && status.out["name"] as? String == "alpha" && status.out["needsName"] as? Bool == false)

    // Each preview is one `present` from "alpha", answered by Cubi; nothing else is sent.
    // Answered at once: a preview holds the main actor until Cubi answers, and tests running beside
    // this one time their own main-actor work.
    for (answer, ok) in [(#""ok":true"#, true), (#""ok":false,"reason":"busy""#, false), (#""ok":false,"reason":"unavailable""#, false)] {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
            let id = lines.objects.last { $0["type"] as? String == "present" }?["id"] as? Int ?? -1
            _ = channel.take(Data(#"{"id":\#(id),\#(answer),"type":"presented"}"#.utf8))
        }
        let r = await app.handle(CubiChannel.Call(id: 2, action: "preview", args: ["effect": "zap"]))
        #expect(r.ok == ok)
        #expect((r.out["result"] ?? r.out["error"]) as? String != nil)
        let present = lines.objects.last { $0["type"] as? String == "present" }
        #expect(present?["effect"] as? String == "zap" && present?["from"] as? String == "alpha")
    }
    #expect(lines.objects.filter { $0["type"] as? String == "present" }.count == 3)
    // An effect Cubi has no name for: refused before Cubi is asked.
    let bad = await app.handle(CubiChannel.Call(id: 3, action: "preview", args: ["effect": "cartoonShock"]))
    #expect(!bad.ok && lines.objects.filter { $0["type"] as? String == "present" }.count == 3)
}

@MainActor
@Test func aDryRunSaysItSendsNothing() async {
    let names = MemoryNames()
    names.name = "alpha"
    let app = HelperApp(channel: CubiChannel(output: { _ in }), store: MemoryNameStore(copying: names), dryRun: true, accessibility: granted) { _ in throw NoNetwork() }
    app.start()
    let r = await app.handle(CubiChannel.Call(id: 1, action: "send", args: ["peer": "LANNudge-0", "effect": "zap"]))
    #expect(!r.ok && (r.out["error"] as? String ?? "").hasPrefix("預覽"))
}

// Real-machine 1, step 2: the panel called "setName", which Cubi refuses before the helper sees it
// (its service.call takes a command's name rule). Every call the panel makes must pass that rule
// and be one the helper knows. The rule is copied from Cubi's PluginManifest.isValidActionName.
private func cubiAcceptsAction(_ s: String) -> Bool {
    let alnum = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("0"..."9").contains(c) }
    guard (1...64).contains(s.count), let first = s.unicodeScalars.first, alnum(first) else { return false }
    return s.unicodeScalars.allSatisfy { alnum($0) || "._-".unicodeScalars.contains($0) }
}

@MainActor
@Test func everyCallThePanelMakesPassesCubiAndIsKnown() async throws {
    let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../lan-nudge/index.html").standardized
    let html = try String(contentsOf: page, encoding: .utf8)
    let names = Set(html.matches(of: /call\("([^"]+)"/).map { String($0.output.1) })
    // What the panel does today: name, pause, send, status, preview.
    #expect(names.count >= 5)
    let app = HelperApp(channel: CubiChannel(output: { _ in }), store: MemoryNames(), accessibility: granted) { _ in throw NoNetwork() }
    for name in names.sorted() {
        #expect(cubiAcceptsAction(name), "Cubi refuses \(name)")
        let r = await app.handle(CubiChannel.Call(id: 1, action: name, args: [:]))
        #expect((r.out["error"] as? String)?.hasPrefix("不認得的動作") != true, "the helper does not know \(name)")
    }
    // The rule itself, against what made step 2 fail.
    #expect(!cubiAcceptsAction("setName") && cubiAcceptsAction("set-name"))
}

// P3: the state says whether the helper has the Accessibility permission (the panel's hint).
@MainActor
@Test func withoutAccessibilityTheStateSaysSoAndThePanelCanAsk() async {
    #expect(HelperApp.stateData(name: "alpha", peers: [], accessibility: false)["accessibility"] as? Bool == false)
    #expect(HelperApp.stateData(name: "alpha", peers: [])["accessibility"] as? Bool == true)
    let lines = Lines(), denied = Permission(trusted: false)
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: MemoryNames(), accessibility: denied.permission) { _ in throw NoNetwork() }
    app.start()
    #expect(lines.states.last?["accessibility"] as? Bool == false)
    let r = await app.handle(CubiChannel.Call(id: 1, action: "request-accessibility", args: [:]))
    #expect(r.ok && r.out["accessibility"] as? Bool == false && denied.requests == 1)
}

// 72i (real-machine 2): a dry run asks the system nothing about Accessibility, not even whether it
// is granted, so the copies Cubi's offline pictures run never appear in System Settings. It shows
// the permission granted: no hint in the picture.
@MainActor
@Test func aDryRunNeverAsksAboutAccessibility() async {
    let lines = Lines(), names = MemoryNames(), asked = Permission(trusted: false)
    names.name = "alpha"
    let app = HelperApp(channel: CubiChannel(output: lines.write), store: MemoryNameStore(copying: names), dryRun: true,
                        accessibility: asked.permission) { _ in throw NoNetwork() }
    app.start()
    let r = await app.handle(CubiChannel.Call(id: 1, action: "request-accessibility", args: [:]))
    #expect(!r.ok && (r.out["error"] as? String ?? "").hasPrefix("預覽"))
    _ = await app.handle(CubiChannel.Call(id: 2, action: "status", args: [:]))
    #expect(lines.states.last?["accessibility"] as? Bool == true)
    #expect(asked.checks == 0 && asked.requests == 0 && asked.shakes == 0)
}

// Real-machine 1: the preview can carry a message, cleaned as a sent one is (NudgeMessage.sanitize),
// and shown for as long as one that arrived with it.
@MainActor
@Test func aPreviewCarriesItsMessageCleanedAsASentOne() async {
    let lines = Lines(), names = MemoryNames()
    names.name = "alpha"
    let channel = CubiChannel(output: lines.write)
    let app = HelperApp(channel: channel, store: names, accessibility: granted) { _ in throw NoNetwork() }
    app.start()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
        let id = lines.objects.last { $0["type"] as? String == "present" }?["id"] as? Int ?? -1
        _ = channel.take(Data(#"{"id":\#(id),"ok":true,"type":"presented"}"#.utf8))
    }
    let r = await app.handle(CubiChannel.Call(id: 1, action: "preview", args: ["effect": "knock", "message": " 三點\n開會 "]))
    #expect(r.ok)
    let present = lines.objects.last { $0["type"] as? String == "present" }
    let cleaned = NudgeMessage.sanitize(" 三點\n開會 ")
    #expect(present?["message"] as? String == cleaned && cleaned != nil)
    #expect(present?["seconds"] as? Double == NudgeService.displaySeconds(message: cleaned))
}
