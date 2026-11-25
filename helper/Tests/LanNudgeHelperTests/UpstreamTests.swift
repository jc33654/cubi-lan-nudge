import Foundation
import Testing

// Inputs: the files themselves. upstream/ is the LAN Nudge submodule at the pinned tag; the shim
// and Info.plist are this package's. Nothing here is copied from either side.

private let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../..").standardized
private let upstream = helper.appendingPathComponent("../upstream/LANNudge").standardized

private func source(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

/// `static func shakeOffset` from its name to the brace that closes it, with every space removed;
/// nil when it is not there or never closes.
private func shakeOffset(in text: String) -> String? {
    guard let start = text.range(of: "static func shakeOffset(") else { return nil }
    var body = "", depth = 0
    for character in text[start.lowerBound...] {
        body.append(character)
        if character == "{" { depth += 1 }
        if character == "}" {
            depth -= 1
            if depth == 0 { return body.filter { !$0.isWhitespace } }
        }
    }
    return nil
}

// The shim repeats the app's numbers; a change upstream would still compile and shake differently.
@Test func theShimShakesAsTheAppDoes() throws {
    let app = try #require(shakeOffset(in: source(upstream.appendingPathComponent("NudgeView.swift"))))
    let shim = try #require(shakeOffset(in: source(helper.appendingPathComponent("Sources/LanNudgeHelper/NudgeViewShim.swift"))))
    #expect(shim == app)
}

// The shim supplies one member of NudgeView; WindowShaker must need no other.
@Test func theWindowShakerNeedsOnlyTheShakeFromNudgeView() throws {
    let text = try source(upstream.appendingPathComponent("WindowShaker.swift"))
    let used = Set(text.matches(of: /NudgeView\.(\w+)/).map { String($0.1) })
    #expect(used == ["shakeOffset"])
}

// The helper is this repo's, not the app's (dev.lannudge.*): its defaults domain and its signature.
@Test func theHelperCarriesOurBundleIdentifier() throws {
    let data = try Data(contentsOf: helper.appendingPathComponent("Info.plist"))
    let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(plist["CFBundleIdentifier"] as? String == "cc.dotdot.cubi-lan-nudge")
}
