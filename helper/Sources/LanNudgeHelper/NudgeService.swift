import AppKit
import Foundation

/// LAN Nudge over the app's own PeerNetwork, with Cubi drawing what the app's overlay drew: a
/// request that passes the app's ReceiveGate becomes a `present`, and Cubi's answer decides the ack.
/// While one is on screen, others wait in the app's NudgeQueue and follow it, as in the app; while
/// Cubi shows another plugin's overlay, the line waits and is tried again.
@MainActor
final class NudgeService {
    /// How long one stays up without a message (Cubi's overlay). After Cubi refused one (screen
    /// locked, say), others in this time are answered rate-limited without asking, so `present`
    /// lines never come faster than Cubi takes them.
    nonisolated static let overlaySeconds: TimeInterval = 2
    /// The app's gap before the next queued one.
    static let queueGap: TimeInterval = 0.3
    /// Cubi busy with another overlay: try the line again this much later, this many times.
    static let busyRetry: TimeInterval = 2
    static let busyRetries = 5
    /// 點確認才消失 on: the screen locked or asleep counts as busy (the app's), and the line is tried
    /// again this often until it is back.
    static let awayRetry: TimeInterval = 5
    /// The app's line: 5, one each; with 點確認才消失 10, three each (AppModel's queueLimit, perSenderLimit).
    static let queueLimits = (capacity: 5, perSender: 1)
    static let stickyQueueLimits = (capacity: 10, perSender: 3)
    /// At most this many peers are listed, and none whose id (a Bonjour service name) is longer.
    static let peerLimit = 50
    static let idLimit = 64

    struct Pending {
        let effect: Effect
        let from: String
        let message: String?
        /// The real window was tried for this one already (or is not to be): never again, however
        /// often Cubi is busy; Cubi shakes its own Cubi instead.
        var windowTried = false
        /// The request's id and its sender's fingerprint, for the read receipt; nil for a preview.
        var request: UUID? = nil
        var sender: String? = nil
    }

    private let network: PeerNetwork
    let present: (CubiChannel.Ask) -> (answer: CubiChannel.Presented, id: Int)
    /// The app's WindowShaker on the front window, unless Reduce Motion is on, as the app's overlay
    /// does; true when it started shaking. Tests put their own in.
    let shakeWindow: () -> Bool
    let peersChanged: () -> Void
    /// Runs the closure after the delay; tests run it at will.
    let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    var gate = ReceiveGate()
    var queue = NudgeQueue<Pending>()
    /// Ours that were taken, so a read receipt is believed only from where it went, once (the app's).
    var sent = SentLog()
    /// What this Cubi can do besides knock, zap and shake (hello's `features`).
    let cubiFeatures: Set<String>
    /// A read receipt for one of ours, with the receiver's name (not while receiving is paused).
    let readReceived: (String) -> Void
    /// The screen locked or the main display asleep; tests put their own in.
    let screenAway: () -> Bool
    let log: (String) -> Void
    /// One of ours on screen; cleared by its timer, which then shows the next (the app's flag), or,
    /// a sticky one, by its `confirmed`.
    var showing = false
    /// The sticky one on screen: its `present` id, and whom to tell it was read.
    var onScreen: (present: Int, request: UUID?, sender: String?)?
    /// Waiting for the screen to come back (點確認才消失 only); cleared by the `awayRetry` timer.
    var awayWait = false
    /// Cubi answered busy; cleared by the retry timer.
    var cubiBusy = false
    var busyTries = 0
    /// The head of the line, taken out and waiting for Cubi to be free.
    var retrying: Pending?
    var refusedAt: Date?
    private(set) var muted = false
    /// 超～醒目, 點確認才消失 and 點確認時通知對方已讀, as set in the panel.
    private(set) var loud = false
    private(set) var sticky = false
    private(set) var readReceipts = true
    /// What the panel lists: Bonjour's, and remembered ones that answered while Bonjour can't see them.
    private(set) var peers: [Peer] = []

    // 記住的人 and 掃描 VPN (NudgeService+Known.swift), the app's since 0.6.0.
    let knownStore: KnownPeerStore
    var known = KnownPeers()
    var bonjourPeers: [Peer] = []
    /// Remembered peers that answered a hello, by hint; listed while Bonjour can't see them.
    var remembered: [String: Peer] = [:]
    var probing: Set<String> = []
    /// PeerNetwork's hello and scanVPN; tests put their own in.
    let hello: @MainActor (Peer) async -> SendOutcome?
    let scan: @MainActor () async -> [(fingerprint: String, name: String, host: String)]?
    /// A probe's hello was refused by local network privacy (Self.localNetworkText).
    var localNetworkDenied = false
    var scanning = false
    /// The last scan's result, kept for the panel.
    var scanResult: String?
    var lastProbeSummary: String?

    init(network: PeerNetwork, present: @escaping (CubiChannel.Ask) -> (answer: CubiChannel.Presented, id: Int),
         peersChanged: @escaping () -> Void,
         shakeWindow: @escaping () -> Bool,
         cubiFeatures: Set<String> = [],
         readReceived: @escaping (String) -> Void = { _ in },
         screenAway: @escaping () -> Bool = NudgeService.isScreenAway,
         log: @escaping (String) -> Void = { _ in },
         known: KnownPeerStore = MemoryKnownPeerStore(),
         hello: (@MainActor (Peer) async -> SendOutcome?)? = nil,
         scan: (@MainActor () async -> [(fingerprint: String, name: String, host: String)]?)? = nil,
         after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = NudgeService.sleepThen) {
        self.network = network
        self.present = present
        self.shakeWindow = shakeWindow
        self.peersChanged = peersChanged
        self.cubiFeatures = cubiFeatures
        self.readReceived = readReceived
        self.screenAway = screenAway
        self.log = log
        self.knownStore = known
        self.hello = hello ?? { [network] peer in await Self.whenListening(network.listeningPort) { await network.hello(peer) } }
        self.scan = scan ?? { [network] in await Self.whenListening(network.listeningPort) { await network.scanVPN() } }
        self.after = after
        do {
            self.known = try known.load()
        } catch {
            log("記住的人讀不出來，從空的開始：\(error.localizedDescription)")
        }
        network.onRequest = { [weak self] in self?.receive(from: $0, host: $1, $2) }
        network.onPeersChanged = { [weak self] in self?.setPeers($0) }
        // Addresses need a moment to settle after a VPN connects (the app's).
        network.onNetworkChanged = { [weak self] in
            self?.after(Self.settleAfterNetworkChange) { [weak self] in
                guard let self else { return }
                Task { await self.probeRemembered() }
            }
        }
    }

    /// What Bonjour sees (the app's bonjourChanged): remembered, and in place of a remembered entry for
    /// the same peer; someone who just left the Wi-Fi may still be on the VPN, so they are greeted.
    func setPeers(_ found: [Peer]) {
        let lost = Set(bonjourPeers.map(\.hint)).subtracting(found.map(\.hint))
        bonjourPeers = found
        found.forEach { known.met($0, now: .now) }
        saveKnown()
        found.forEach { remembered[$0.hint] = nil }
        if !found.isEmpty { setLocalNetworkDenied(false) }
        updatePeers()
        if !lost.isEmpty { Task { await probeRemembered() } }
    }

    func updatePeers() {
        let visible = Set(bonjourPeers.map(\.hint))
        peers = (bonjourPeers + remembered.values.filter { !visible.contains($0.hint) }).sorted { $0.name < $1.name }
        peersChanged()
    }

    func setDisplayName(_ name: String) { network.setDisplayName(name) }

    /// As the app's 暫停接收: every request is answered muted, and the queue is dropped.
    func setMuted(_ on: Bool) {
        muted = on
        if on { dropLine() }
    }

    func setLoud(_ on: Bool) { loud = on }
    func setReadReceipts(_ on: Bool) { readReceipts = on }

    /// As the app's 點確認才消失: a longer line, and the screen away keeps it waiting.
    func setSticky(_ on: Bool) {
        sticky = on
        let limits = on ? Self.stickyQueueLimits : Self.queueLimits
        queue.capacity = limits.capacity
        queue.perSender = limits.perSender
    }

    /// 確認 on the sticky one this `present` id asked for: its sender is told it was read (unless
    /// 點確認時通知對方已讀 is off; a preview has none), and after the app's gap the next follows.
    /// Any other id is not ours to act on.
    func confirmed(_ id: Int) {
        guard let shown = onScreen, shown.present == id else { return }
        onScreen = nil
        if readReceipts, let request = shown.request, let sender = shown.sender { sendRead(request, to: sender) }
        after(Self.queueGap) { [weak self] in
            self?.showing = false
            self?.showNext()
        }
    }

    /// The app's read receipt, to the device the nudge came from if it is still listed.
    private func sendRead(_ request: UUID, to sender: String) {
        guard let peer = peers.first(where: { sender.hasPrefix($0.hint) }) else {
            return log("已讀沒有送出：對方不在附近的清單上")
        }
        Task { [network, log] in
            let outcome = await network.sendReadReceipt(for: request, to: peer)
            if outcome != .ack(.displayed) { log("已讀沒有送出：\(outcome.message)") }
        }
    }

    var waiting: Int { queue.count + (retrying == nil ? 0 : 1) }

    func dropLine() {
        queue.removeAll()
        retrying = nil
        busyTries = 0
    }

    // MARK: - Sending

    /// `call` action `send`, args `peer` (an id from the last `state`), `effect` (knock, zap, shake,
    /// face) and an optional `message`, cleaned as the app cleans it. One the receiver took is
    /// remembered, as the app does, for its read receipt. `id` is the request's own; tests pass theirs.
    func send(peerID: String, effect name: String, message: String? = nil, id: UUID = UUID()) async -> (ok: Bool, out: [String: Any]) {
        guard let effect = Self.effect(cubi: name) else { return (false, ["error": "effect 只能是 knock、zap、shake、face"]) }
        guard let peer = peers.first(where: { $0.id == peerID }) else { return (false, ["error": "附近沒有這台裝置"]) }
        let outcome = await network.send(effect, message: NudgeMessage.sanitize(message), id: id, to: peer)
        let taken = outcome == .ack(.displayed) || outcome == .ack(.queued)
        if taken { sent.remember(id, hint: peer.hint, name: Self.labels(for: peers)[peer.id] ?? "未知裝置") }
        // Copies before 0.5.0 do not know the funny face and answer it invalid.
        if effect == .funnyFace, outcome == .ack(.invalid) { return (false, ["result": Self.faceTooOld]) }
        return (taken, ["result": outcome.message])
    }

    static let faceTooOld = "對方的 LAN Nudge 版本太舊，收不到做鬼臉"
}
