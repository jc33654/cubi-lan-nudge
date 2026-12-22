import Foundation

/// The Accessibility permission as the helper sees it. Asking the system (even only whether it is
/// granted) lists the asking binary in System Settings › Accessibility by its path, so only the
/// real helper uses `.system`: a dry run asks nothing and tests pass their own. `shake` moves the
/// front window through the same API, so it lives here too.
struct AccessibilityPermission {
    let isTrusted: @MainActor () -> Bool
    let request: @MainActor () -> Void
    let shake: @MainActor () -> Bool
    static var system: AccessibilityPermission {
        AccessibilityPermission(isTrusted: { WindowShaker.isTrusted }, request: { WindowShaker.requestPermission() },
                                shake: { NudgeService.mayShakeWindow() && WindowShaker.shakeFrontWindow() })
    }
}

/// The helper once Cubi said hello. Until the user has set a name nothing touches the network or
/// the keychain, as the app waits for its first-run setup; `state` says `needsName` meanwhile.
/// In a dry run (Cubi's offline panel picture, `CUBI_RENDER=1`) it never does, nor asks about
/// Accessibility.
@MainActor
final class HelperApp {
    /// `state` at most this often; the last change always goes out.
    static let stateInterval: Duration = .seconds(1)

    private let channel: CubiChannel
    private let store: NameStore
    /// 記住的人: the helper's own defaults when real, memory in a dry run and tests.
    private let known: KnownPeerStore
    private let makeNetwork: (String) throws -> PeerNetwork
    private let runNetwork: (PeerNetwork) -> Void
    private let dryRun: Bool
    private let permission: AccessibilityPermission
    /// What Cubi said it can do in its hello (`features`).
    private let cubiFeatures: Set<String>
    private(set) var service: NudgeService?
    /// The last read receipt, as the panel shows it: whose.
    private(set) var lastRead: String?
    /// What stops it from working, for the panel to show (the keychain, local network access).
    private(set) var problem: String?
    private var stateDue = false
    private var stateScheduled = false

    /// `makeNetwork`: the identity and PeerNetwork for a name; started only once a name is set, by
    /// `runNetwork` (a test that must not browse the real network passes its own).
    /// `accessibility` has no default so that no test can reach the system's by leaving it out.
    init(channel: CubiChannel, store: NameStore, known: KnownPeerStore = MemoryKnownPeerStore(), dryRun: Bool = false,
         accessibility permission: AccessibilityPermission, cubiFeatures: Set<String> = [], runNetwork: @escaping (PeerNetwork) -> Void = { $0.start() },
         makeNetwork: @escaping (String) throws -> PeerNetwork) {
        self.channel = channel
        self.store = store
        self.known = known
        self.dryRun = dryRun
        self.permission = permission
        self.cubiFeatures = cubiFeatures
        self.runNetwork = runNetwork
        self.makeNetwork = makeNetwork
        accessibility = dryRun ? true : permission.isTrusted()
    }

    func start() {
        if let name = store.name { startNetwork(name) }
        if store.petShown { sendPet() }
        stateChanged()
        watchAccessibility()
    }

    /// The Accessibility permission is granted in System Settings, outside the helper: looked at
    /// every few seconds, and a change goes out in the state (the panel's hint).
    static let accessibilityCheck: Duration = .seconds(5)
    /// A dry run shows it granted: no hint in the picture, and nothing asked.
    private var accessibility: Bool

    private func watchAccessibility() {
        guard !dryRun else { return }
        Task { @MainActor [weak self] in
            while let self {
                try? await Task.sleep(for: Self.accessibilityCheck)
                let now = self.permission.isTrusted()
                if now != self.accessibility {
                    self.accessibility = now
                    self.stateChanged()
                }
            }
        }
    }

    private func startNetwork(_ name: String) {
        guard !dryRun else { return setProblem("預覽：不上網路、不碰鑰匙圈") }
        if let service {
            service.setDisplayName(name)
            return
        }
        do {
            let network = try makeNetwork(name)
            let service = NudgeService(network: network,
                                       present: { [channel] in channel.present($0) },
                                       peersChanged: { [weak self] in self?.stateChanged() },
                                       shakeWindow: permission.shake, cubiFeatures: cubiFeatures,
                                       readReceived: { [weak self] in self?.read(by: $0) },
                                       log: { [channel] in channel.log($0) }, known: known)
            service.setMuted(store.muted)
            service.setLoud(store.loud)
            service.setSticky(store.sticky)
            service.setReadReceipts(store.readReceipts)
            self.service = service
            network.onProblem = { [weak self, channel] problem in
                if let problem { channel.log(problem) }
                self?.setProblem(problem)
            }
            runNetwork(network)
            service.startRemembering()
            channel.log("lan-nudge helper ready")
        } catch {
            channel.log("鑰匙圈：\(error.localizedDescription)")
            setProblem("鑰匙圈：\(error.localizedDescription)")
        }
    }

    /// Whether this Cubi draws a desktop cat (its hello's `features`): 0.3 does not.
    private var petSupported: Bool { cubiFeatures.contains("companion") }

    /// The 桌寵 as kept, to Cubi: never in a dry run, nor to a Cubi without it.
    private func sendPet() {
        guard !dryRun, petSupported else { return }
        channel.companion(show: store.petShown, color: store.petShown ? store.petColor : nil)
    }

    /// Cubi's `confirmed`: 確認 on a sticky one.
    func confirmed(_ id: Int) { service?.confirmed(id) }

    /// A read receipt for one of ours: a few seconds on the island, and the panel's last line.
    func read(by name: String) {
        lastRead = name
        channel.notice(title: Self.readTitle(name))
        stateChanged()
    }

    /// "X 已讀" within Cubi's title limit: a long name (a label may be 45 characters) is cut, never
    /// the 已讀.
    static func readTitle(_ name: String) -> String {
        let said = " 已讀"
        return CubiChannel.plain(name, limit: CubiChannel.nameLimit - said.count, fallback: "?") + said
    }

    private func setProblem(_ text: String?) {
        problem = text.map { CubiChannel.plain($0, limit: CubiChannel.logLimit, fallback: "-") }
        stateChanged()
    }

    // MARK: - State

    /// What Cubi keeps for the panel: whether a name is needed, the name, the 接收設定, what is wrong
    /// if anything, and the peers, kept under Cubi's line limit by leaving peers off the end.
    /// Also 掃描 VPN: whether one runs, and the last one's result (text only, no addresses).
    static func stateData(name: String?, peers: [Peer], problem: String? = nil, muted: Bool = false, loud: Bool = false,
                          sticky: Bool = false, receipts: Bool = true, accessibility: Bool = true, lastRead: String? = nil,
                          scanning: Bool = false, scanResult: String? = nil, pet: Bool = false, petColor: Int = CubiChannel.defaultColor,
                          petSupported: Bool = false) -> [String: Any] {
        var list = NudgeService.list(peers)
        var data: [String: Any] = ["needsName": name == nil, "muted": muted, "loud": loud, "sticky": sticky, "receipts": receipts,
                                   "accessibility": accessibility, "peers": list, "scanning": scanning,
                                   "pet": pet, "petColor": petColor, "petSupported": petSupported]
        if let name { data["name"] = name }
        if let problem { data["problem"] = problem }
        if let lastRead { data["lastRead"] = lastRead }
        if let scanResult { data["scanResult"] = scanResult }
        while CubiChannel.stateSize(data) > CubiChannel.lineLimit, !list.isEmpty {
            list.removeLast()
            data["peers"] = list
        }
        return data
    }

    /// One problem for the panel: the network's or keychain's own first, so a refused probe never hides
    /// a listener that failed; local network privacy refusing a probe's hello only when there is none.
    static func shownProblem(_ problem: String?, localNetworkDenied: Bool) -> String? {
        problem ?? (localNetworkDenied ? NudgeService.localNetworkText : nil)
    }

    private var currentState: [String: Any] {
        Self.stateData(name: store.name, peers: service?.peers ?? [], problem: Self.shownProblem(problem, localNetworkDenied: service?.localNetworkDenied ?? false), muted: store.muted, loud: store.loud,
                       sticky: store.sticky, receipts: store.readReceipts, accessibility: accessibility, lastRead: lastRead,
                       scanning: service?.scanning ?? false, scanResult: service?.scanResult, pet: store.petShown,
                       petColor: store.petColor, petSupported: petSupported)
    }

    func stateChanged() {
        stateDue = true
        guard !stateScheduled else { return }
        stateScheduled = true
        sendState()
    }

    private func sendState() {
        guard stateDue else { stateScheduled = false; return }
        stateDue = false
        channel.state(currentState)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.stateInterval)
            self?.sendState()
        }
    }

    // MARK: - Calls from the panel

    func handle(_ call: CubiChannel.Call) async -> (ok: Bool, out: [String: Any]) {
        switch call.action {
        case "set-name":
            let name = CubiChannel.plain(call.args["name"] ?? "", limit: CubiChannel.nameLimit, fallback: "")
            guard !name.isEmpty else { return (false, ["error": "名稱要有字，最多 \(CubiChannel.nameLimit) 字"]) }
            store.name = name
            startNetwork(name)
            stateChanged()
            return (true, ["name": name])
        case "set-muted", "set-loud", "set-sticky", "set-receipts", "set-pet":
            // The 接收設定 and the 桌寵, each "true" or "false": a call's args are strings.
            let key = String(call.action.dropFirst("set-".count))
            guard let raw = call.args[key], ["true", "false"].contains(raw) else { return (false, ["error": "\(key) 要是 true 或 false"]) }
            let on = raw == "true"
            switch key {
            case "muted":
                store.muted = on
                service?.setMuted(on)
            case "loud":
                store.loud = on
                service?.setLoud(on)
            case "sticky":
                store.sticky = on
                service?.setSticky(on)
            case "pet":
                store.petShown = on
                sendPet()
            default:
                store.readReceipts = on
                service?.setReadReceipts(on)
            }
            stateChanged()
            return (true, [key: on])
        case "set-pet-color":
            guard let raw = call.args["color"], let color = CubiChannel.colors.first(where: { String($0) == raw }) else {
                return (false, ["error": "color 要是 0 到 9"])
            }
            store.petColor = color
            if store.petShown { sendPet() }
            stateChanged()
            return (true, ["petColor": color])
        case "status":
            // What the last `state` said, asked for: Cubi has none until the first is sent.
            return (true, currentState)
        case "preview":
            // The app's 預覽動畫: on this Mac only, nothing over the network.
            guard let name = call.args["effect"], let effect = NudgeService.effect(cubi: name) else {
                return (false, ["error": "effect 只能是 knock、zap、shake、face"])
            }
            // An optional message, cleaned as a sent one is, so it looks as it would arrive.
            let message = NudgeMessage.sanitize(call.args["message"])
            // With the network up, through the service: nudges arriving meanwhile queue behind it.
            // Either way as the 接收設定 say, so it looks as one would arrive.
            let answer = service?.preview(effect, from: store.name ?? "預覽", message: message)
                ?? channel.present(NudgeService.ask(effect, from: store.name ?? "預覽", message: message, windowShaken: false,
                                                   features: cubiFeatures, loud: store.loud, sticky: store.sticky)).answer
            switch answer {
            case .shown: return (true, ["result": "預覽中"])
            case .busy: return (false, ["error": "上一則還在畫面上"])
            case .unavailable: return (false, ["error": "現在無法顯示"])
            }
        case "request-accessibility":
            // The app's 開啟輔助使用權限…: the system's own prompt, for the helper (its responsible process).
            guard !dryRun else { return (false, ["error": "預覽：不要求權限"]) }
            permission.request()
            return (true, ["accessibility": permission.isTrusted()])
        case "scan-vpn":
            // The app's 掃描 VPN: answered at once (a /24 takes up to about 16 s, Cubi waits 10), the
            // result in the state.
            guard !dryRun else { return (false, ["error": "預覽：不掃描"]) }
            guard let service else { return (false, ["error": "請先設定名稱"]) }
            guard service.scanVPN() != nil else { return (false, ["error": "正在掃描"]) }
            return (true, ["result": "掃描中…"])
        case "send":
            guard !dryRun else { return (false, ["error": "預覽：不送出"]) }
            guard let service else { return (false, ["error": "請先設定名稱"]) }
            return await service.send(peerID: call.args["peer"] ?? "", effect: call.args["effect"] ?? "", message: call.args["message"])
        default:
            return (false, ["error": "不認得的動作 \(CubiChannel.plain(call.action, limit: CubiChannel.nameLimit, fallback: "?"))"])
        }
    }
}
