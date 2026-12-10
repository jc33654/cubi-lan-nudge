import Foundation

// What Cubi is shown for a nudge: the effect's name, how long, how, and the peers' labels.
extension NudgeService {
    /// The app's own wording for the effect names Cubi knows.
    static func cubiEffect(_ effect: Effect) -> String {
        switch effect {
        case .cartoonShock: "zap"
        case .shake: "shake"
        case .knock: "knock"
        case .funnyFace: "face"
        }
    }

    /// What Cubi is asked to show: the effect's own name, but a funny face as a knock saying so where
    /// this Cubi has no `face` yet. The message stays within Cubi's limit, counted as Cubi counts it
    /// (characters, CubiChannel.plain).
    static func shown(_ effect: Effect, message: String?, features: Set<String>) -> (effect: String, message: String?) {
        guard effect == .funnyFace, !features.contains("face") else { return (cubiEffect(effect), message) }
        let said = message.map { "做鬼臉：\($0)" } ?? "做鬼臉"
        return ("knock", CubiChannel.plain(said, limit: CubiChannel.messageLimit, fallback: "做鬼臉"))
    }

    static func effect(cubi name: String) -> Effect? {
        Effect.allCases.first { cubiEffect($0) == name }
    }

    /// Cubi shows a face at least this long (its ServiceProtocol.faceMinSeconds), so the rainbow is seen.
    nonisolated static let faceMinSeconds: TimeInterval = 4

    /// The `present` for one nudge: the effect as this Cubi knows it; its time, a face as long as
    /// Cubi plays it (so the next is not asked for while it still does); 超～醒目 as set; 點確認才消失
    /// as set, for one with a message (the app's), and only where this Cubi has `sticky`.
    static func ask(_ effect: Effect, from: String, message: String?, windowShaken: Bool, features: Set<String>,
                    loud: Bool, sticky: Bool) -> CubiChannel.Ask {
        let shown = shown(effect, message: message, features: features)
        let seconds = displaySeconds(message: shown.message)
        return CubiChannel.Ask(effect: shown.effect, from: from, message: shown.message,
                               seconds: shown.effect == "face" ? max(faceMinSeconds, seconds) : seconds,
                               windowShaken: windowShaken, loud: loud,
                               sticky: sticky && message?.isEmpty == false && features.contains("sticky"))
    }

    /// The app's automatic display time: the animation alone, or with a message 3 s and 1 s per
    /// 10 characters, at most 8 s, so it can be read (AppModel.durations, the same in v0.4.0 and v0.5.1).
    nonisolated static func displaySeconds(message: String?) -> TimeInterval {
        guard let message else { return overlaySeconds }
        return max(overlaySeconds, min(3 + Double(message.count / 10), 8))
    }

    /// The app's list labels, by peer id: the name made plain, and when two plain names are the
    /// same, the first four hex digits of the advertised fingerprint hint ("?" if it has none).
    /// Every part comes from the peer's own Bonjour record, so the whole label is made plain again.
    /// A remembered peer's name ends in the app's 「（VPN）」, which a long name must not lose: the name is
    /// cut to make room and the suffix put back (only on the app's remembered ids, so a Bonjour name
    /// that happens to end so is left alone).
    static func labels(for peers: [Peer]) -> [String: String] {
        let names = peers.map { peer in
            guard peer.id.hasPrefix(rememberedPrefix), peer.name.hasSuffix(vpnSuffix) else {
                return CubiChannel.plain(peer.name, limit: CubiChannel.nameLimit, fallback: "未知裝置")
            }
            return CubiChannel.plain(String(peer.name.dropLast(vpnSuffix.count)), limit: CubiChannel.nameLimit - vpnSuffix.count,
                                     fallback: "未知裝置") + vpnSuffix
        }
        var labels: [String: String] = [:]
        for (peer, name) in zip(peers, names) {
            var label = name
            if names.filter({ $0 == name }).count > 1 {
                let hex = String(peer.hint.unicodeScalars.filter { ("0"..."9").contains($0) || ("A"..."F").contains($0) || ("a"..."f").contains($0) }.prefix(4))
                label += "・" + (hex.isEmpty ? "?" : hex)
            }
            labels[peer.id] = CubiChannel.plain(label, limit: CubiChannel.nameLimit + 5, fallback: "未知裝置")
        }
        return labels
    }

    /// The list for Cubi: `peerLimit` at most, ids no longer than `idLimit` bytes.
    static func list(_ peers: [Peer]) -> [[String: String]] {
        let labels = labels(for: peers)
        return peers.filter { $0.id.utf8.count <= idLimit }.prefix(peerLimit).map { ["id": $0.id, "name": labels[$0.id] ?? "未知裝置"] }
    }
}
