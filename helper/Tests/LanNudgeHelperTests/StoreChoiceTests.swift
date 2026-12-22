import Foundation
import Testing
@testable import LanNudgeHelper

// Where the name is kept (StoreChoice) and how a read receipt reaches the panel. Inputs: the
// environment variable names and defaults keys from the code (CUBI_RENDER, StoreChoice.suiteVariable,
// DefaultsNameStore.key and .mutedKey), the helper's bundle identifier from helper/Info.plist, and
// made-up names ("Ming", "test.suite"). Nothing here reads or writes real defaults: `domain` and
// `user` are stand-ins that record whether they were asked.

private let ownDomain = "cc.dotdot.cubi-lan-nudge"

private final class Names: NameStore {
    var name: String?
    var muted: Bool
    var loud = false
    var sticky = false
    var readReceipts = true
    var petShown = false
    var petColor = CubiChannel.defaultColor
    init(name: String?, muted: Bool) { self.name = name; self.muted = muted }
}

private final class Asked {
    var user = 0
    var domains: [String] = []
}

private func choose(_ environment: [String: String], domain: [String: Any]? = nil, asked: Asked,
                    user: Names = Names(name: "Ming", muted: true)) throws(StoreChoice.BadSuite) -> (store: NameStore, dryRun: Bool) {
    try StoreChoice.store(environment: environment, ownDomain: ownDomain,
                          domain: { asked.domains.append($0); return domain },
                          user: { asked.user += 1; return user })
}

@Test func runByCubiTheUsersDefaultsAndTheTestVariableIgnored() throws {
    let asked = Asked(), user = Names(name: "Ming", muted: false)
    let chosen = try choose([StoreChoice.suiteVariable: "test.suite"], asked: asked, user: user)
    #expect(chosen.dryRun == false)
    #expect(chosen.store === user)
    #expect(asked.domains == [])
    let other = try choose(["CUBI_RENDER": "0", StoreChoice.suiteVariable: "test.suite"], asked: asked, user: user)
    #expect(other.dryRun == false && other.store === user)
}

@Test func aDryRunCopiesTheUsersNameIntoMemoryWhenNoTestDomainIsNamed() throws {
    let asked = Asked(), user = Names(name: "Ming", muted: true)
    let chosen = try choose(["CUBI_RENDER": "1"], asked: asked, user: user)
    #expect(chosen.dryRun)
    #expect(chosen.store !== user)
    #expect(chosen.store.name == "Ming" && chosen.store.muted)
    chosen.store.name = "改過"
    #expect(user.name == "Ming")
    #expect(asked.domains == [])
}

@Test func aDryRunWithATestDomainReadsThatOneAloneNeverTheUsers() throws {
    let asked = Asked()
    let values: [String: Any] = [DefaultsNameStore.key: "測試名", DefaultsNameStore.mutedKey: true]
    let chosen = try choose(["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], domain: values, asked: asked)
    #expect(chosen.dryRun)
    #expect(chosen.store.name == "測試名" && chosen.store.muted)
    #expect(asked.domains == ["test.suite"])
    #expect(asked.user == 0)
    // A domain that does not exist yet: no name (the panel asks for one), not paused.
    let empty = try choose(["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"], domain: nil, asked: asked)
    #expect(empty.store.name == nil && !empty.store.muted)
    // A value of the wrong kind counts as none.
    let odd = try choose(["CUBI_RENDER": "1", StoreChoice.suiteVariable: "test.suite"],
                         domain: [DefaultsNameStore.key: 3, DefaultsNameStore.mutedKey: "yes"], asked: asked)
    #expect(odd.store.name == nil && !odd.store.muted)
    #expect(asked.user == 0)
}

@Test func aTestDomainMayNotBeEmptyOrTheUsersOwn() {
    for suite in ["", ownDomain] {
        let asked = Asked()
        #expect(throws: StoreChoice.BadSuite.self) {
            try choose(["CUBI_RENDER": "1", StoreChoice.suiteVariable: suite], asked: asked)
        }
        #expect(asked.user == 0 && asked.domains == [])
    }
}

@Test func theOwnDomainIsTheHelpersBundleIdentifier() throws {
    let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Info.plist").standardized
    let info = try #require(NSDictionary(contentsOf: plist))
    #expect(info["CFBundleIdentifier"] as? String == ownDomain)
}

@MainActor
@Test func aReadReceiptGoesToTheIslandWithItsReadKeptAndToThePanel() throws {
    var written = Data()
    let channel = CubiChannel(output: { written.append($0) })
    let app = HelperApp(channel: channel, store: Names(name: "Ming", muted: false), dryRun: true,
                        accessibility: AccessibilityPermission(isTrusted: { true }, request: {}, shake: { false }),
                        makeNetwork: { _ in throw CocoaError(.featureUnsupported) })
    // The longest label: a 40-character name and a "・ABCD" for a twin (NudgeService.labels).
    let longest = String(repeating: "名", count: CubiChannel.nameLimit) + "・ABCD"
    app.read(by: longest)
    let lines = written.split(separator: 0x0a).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    let notice = try #require(lines.first { $0["type"] as? String == "notice" })
    let title = try #require(notice["title"] as? String)
    #expect(title.hasSuffix(" 已讀") && title.count == CubiChannel.nameLimit)
    #expect(HelperApp.readTitle("小林") == "小林 已讀")
    let state = try #require(lines.last { $0["type"] as? String == "state" }?["data"] as? [String: Any])
    #expect(state["lastRead"] as? String == longest)
}

@MainActor
@Test func aReadReceiptIsInTheStateForThePanel() {
    #expect(HelperApp.stateData(name: "Ming", peers: [], lastRead: "小林")["lastRead"] as? String == "小林")
    #expect(HelperApp.stateData(name: "Ming", peers: [])["lastRead"] == nil)
}

@Test func aNoticeIsOneLineWithAPlainTitleWithinCubisLimit() throws {
    var written = Data()
    let channel = CubiChannel(output: { written.append($0) })
    channel.notice(title: "小林\n已讀" + String(repeating: "長", count: CubiChannel.nameLimit))
    let object = try #require(try JSONSerialization.jsonObject(with: written.dropLast()) as? [String: Any])
    #expect(written.last == 0x0a)
    #expect(object["type"] as? String == "notice")
    let title = try #require(object["title"] as? String)
    // Control characters (the newline) are dropped, as plain() drops them everywhere.
    #expect(title.count == CubiChannel.nameLimit && title.hasPrefix("小林已讀"))
}
