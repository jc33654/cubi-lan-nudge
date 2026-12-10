import Foundation

// 記住的人 and 掃描 VPN, as the app's AppModel does them since 0.6.0: Bonjour doesn't cross a VPN, so
// peers met before are greeted at their remembered addresses, and a scan greets the VPN's /24.
// PeerNetwork's hello, scanVPN and KnownPeers are the app's own (upstream, unchanged).
extension NudgeService {
    /// When a probe's hello is refused by the system's local network privacy (the connection's own
    /// unsatisfiedReason, not a guess): what the panel says until a hello is answered or Bonjour shows
    /// someone. The entry is named for the helper's executable (seen in System Settings on macOS 26).
    static let localNetworkText = "未允許區域網路存取：請到「系統設定 → 隱私權與安全性 → 區域網路」打開 lan-nudge-helper。"
    /// How often remembered peers are greeted (the app's), and how long after a network change.
    static let probeInterval: TimeInterval = 300
    static let settleAfterNetworkChange: TimeInterval = 3
    /// The app's id prefix and name suffix for a remembered peer (KnownPeers.peer).
    static let rememberedPrefix = "remembered-"
    static let vpnSuffix = "（VPN）"

    /// The app's 300-second round, for as long as the service lives.
    func startRemembering() {
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(Self.probeInterval))
                guard let self else { return }
                await probeRemembered()
            }
        }
    }

    /// A hello from `host` (the connection's own address, never the payload's): remembered, listed
    /// while Bonjour can't see it, answered displayed; a stranger that gives no name is answered
    /// invalid (the app's AppModel.receive).
    func heardHello(from sender: String, host: String?, port: UInt16, name: String?, now: Date) -> AckStatus {
        let hint = Fingerprint.hint(sender)
        guard let host, known.heard(from: hint, host: host, port: port, name: name, now: now) else { return .invalid }
        saveKnown()
        if !bonjourPeers.contains(where: { $0.hint == hint }) { remembered[hint] = known.peer(hint) }
        updatePeers()
        return .displayed
    }

    /// Greets every remembered peer Bonjour can't see, all at once. An answer lists it (and tells it
    /// this Mac's current address); silence drops it until the next round (the app's).
    func probeRemembered() async {
        known.prune(now: .now)
        let visible = Set(bonjourPeers.map(\.hint))
        let due = known.entries.keys.sorted().filter { !visible.contains($0) && !probing.contains($0) }.compactMap { known.peer($0) }
        guard !due.isEmpty else { return }
        probing.formUnion(due.map(\.hint))
        // All at once, as the app's one Task each: a silent one takes the whole 5-second deadline.
        let tasks = due.map { peer in
            Task { @MainActor [self] () -> SendOutcome? in
                let outcome = await hello(peer)
                probing.remove(peer.hint)
                answered(outcome, by: peer)
                return outcome
            }
        }
        var outcomes: [SendOutcome?] = []
        for task in tasks { outcomes.append(await task.value) }
        logRound(outcomes)
    }

    /// One probe's outcome. nil: the listener isn't up yet, nothing learned.
    func answered(_ outcome: SendOutcome?, by peer: Peer) {
        guard let outcome else { return }
        if outcome == .localNetworkDenied { setLocalNetworkDenied(true) }
        if case .ack = outcome { setLocalNetworkDenied(false) }
        guard !bonjourPeers.contains(where: { $0.hint == peer.hint }) else { return }
        if case .ack = outcome {
            known.touch(peer.hint, now: .now)
            saveKnown()
            remembered[peer.hint] = peer
        } else {
            remembered[peer.hint] = nil
        }
        updatePeers()
    }

    func setLocalNetworkDenied(_ on: Bool) {
        guard localNetworkDenied != on else { return }
        localNetworkDenied = on
        log(on ? "記住的人：區域網路存取被系統拒絕" : "記住的人：區域網路存取恢復")
        peersChanged()
    }

    /// A round in Cubi's log as counts only (no names, no addresses), when it differs from the last.
    private func logRound(_ outcomes: [SendOutcome?]) {
        let answered = outcomes.filter { if case .ack = $0 { true } else { false } }.count
        let denied = outcomes.filter { $0 == .localNetworkDenied }.count
        let summary = "記住的人：\(answered) 台連得上、\(outcomes.count - answered - denied) 台沒回應" + (denied > 0 ? "、\(denied) 台被區域網路權限擋住" : "")
        guard summary != lastProbeSummary else { return }
        lastProbeSummary = summary
        log(summary)
    }

    /// The 掃描 VPN button (the app's AppModel.scanVPN): nil while one runs. `scanning` is set before
    /// this returns, so a second press is refused; the result stays in `scanResult` for the panel.
    func scanVPN() -> Task<Void, Never>? {
        guard !scanning else { return nil }
        scanning = true
        peersChanged()
        return Task { @MainActor [self] in
            var result = "沒有連上 VPN，無法掃描"
            defer {
                scanning = false
                scanResult = result
                log("掃描 VPN：\(result)")
                peersChanged()
            }
            guard let found = await scan() else { return }
            for answer in found {
                let hint = Fingerprint.hint(answer.fingerprint)
                guard known.heard(from: hint, host: answer.host, port: Wire.preferredPort, name: answer.name, now: .now) else { continue }
                if !bonjourPeers.contains(where: { $0.hint == hint }) { remembered[hint] = known.peer(hint) }
            }
            saveKnown()
            updatePeers()
            result = found.isEmpty ? "VPN 上沒有找到其他 LAN Nudge" : "VPN 上找到 \(found.count) 台"
        }
    }

    func saveKnown() {
        do { try knownStore.save(known) } catch { log("記住的人存不進去：\(error.localizedDescription)") }
    }
}
