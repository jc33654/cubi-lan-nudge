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
    private let present: (CubiChannel.Ask) -> (answer: CubiChannel.Presented, id: Int)
    /// The app's WindowShaker on the front window, unless Reduce Motion is on, as the app's overlay
    /// does; true when it started shaking. Tests put their own in.
    private let shakeWindow: () -> Bool
    let peersChanged: () -> Void
    /// Runs the closure after the delay; tests run it at will.
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var gate = ReceiveGate()
    private var queue = NudgeQueue<Pending>()
    /// Ours that were taken, so a read receipt is believed only from where it went, once (the app's).
    private var sent = SentLog()
    /// What this Cubi can do besides knock, zap and shake (hello's `features`).
    private let cubiFeatures: Set<String>
    /// A read receipt for one of ours, with the receiver's name (not while receiving is paused).
    private let readReceived: (String) -> Void
    /// The screen locked or the main display asleep; tests put their own in.
    private let screenAway: () -> Bool
    let log: (String) -> Void
    /// One of ours on screen; cleared by its timer, which then shows the next (the app's flag), or,
    /// a sticky one, by its `confirmed`.
    private var showing = false
    /// The sticky one on screen: its `present` id, and whom to tell it was read.
    private var onScreen: (present: Int, request: UUID?, sender: String?)?
    /// Waiting for the screen to come back (點確認才消失 only); cleared by the `awayRetry` timer.
    private var awayWait = false
    /// Cubi answered busy; cleared by the retry timer.
    private var cubiBusy = false
    private var busyTries = 0
    /// The head of the line, taken out and waiting for Cubi to be free.
    private var retrying: Pending?
    private var refusedAt: Date?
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

    private func dropLine() {
        queue.removeAll()
        retrying = nil
        busyTries = 0
    }

    // MARK: - Receiving

    /// `host`: the address the request came from (the connection's own), for a hello.
    func receive(from sender: String, host: String? = nil, _ check: RequestCheck, now: Date = .now) -> AckStatus? {
        switch check {
        case .unreadable:
            return nil
        case .invalid:
            return .invalid
        case .hello(_, let port, let name):
            return heardHello(from: sender, host: host, port: port, name: name, now: now)
        case .read(let id):
            // Only from the device ours went to, and only once (the app's AppModel).
            guard let name = sent.claim(id, from: sender) else { return .invalid }
            if !muted { readReceived(name) }
            return .displayed
        case .valid(let id, let effect, let message, let acceptsQueued):
            // The name comes from the sender's own Bonjour record and can be spoofed, as in the app.
            // Not listed but remembered (the app's 0.6.0): the name it last gave.
            let name = peers.first { sender.hasPrefix($0.hint) }.flatMap { Self.labels(for: peers)[$0.id] }
                ?? known.entries[Fingerprint.hint(sender)].map { CubiChannel.plain($0.name, limit: CubiChannel.nameLimit, fallback: "未知裝置") }
                ?? "未知裝置（\(CubiChannel.plain(String(sender.prefix(4)), limit: 4, fallback: "?"))）"
            let item = Pending(effect: effect, from: name, message: message, request: id, sender: sender)
            let refused = refusedAt.map { now.timeIntervalSince($0) < Self.overlaySeconds } ?? false
            // 點確認才消失: the screen away counts as busy (the app's), so what arrives waits for it.
            if sticky, !showing, !cubiBusy, screenAway() { waitForScreen() }
            let waitable = showing || cubiBusy || awayWait
            return gate.decide(sender: sender, id: id, now: now, muted: muted, busy: waitable || refused,
                               acceptsQueued: acceptsQueued,
                               // Only behind something that will end; after a refusal there is nothing to wait for.
                               enqueue: { waitable && queue.add(item, from: sender) }) {
                // Cubi busy with another plugin's overlay: this one is answered not shown, and the
                // ones after it wait for the retry.
                show(item, now: now) == .shown
            }
        }
    }

    /// The app's 預覽動畫 from the panel: shown as one received is, so what arrives meanwhile waits
    /// behind it as it would behind any other.
    func preview(_ effect: Effect, from name: String, message: String? = nil, now: Date = .now) -> CubiChannel.Presented {
        // Not the real window: the front one is most likely the panel the preview was pressed in.
        show(Pending(effect: effect, from: name, message: message, windowTried: true), now: now)
    }

    /// Asks Cubi to show it for its display time. Shown: the next follows when that time and the
    /// gap are up, or a sticky one's `confirmed` and the gap. Busy: tried again later. Unavailable:
    /// others are turned away for a while; with 點確認才消失 they wait for the screen instead.
    private func show(_ item: Pending, now: Date) -> CubiChannel.Presented {
        // The app's WindowShaker checks and starts in one call, so the window goes first; Cubi is
        // told whether it did, and shakes its own Cubi when not.
        let shaken = item.effect == .shake && !item.windowTried && shakeWindow()
        let ask = Self.ask(item.effect, from: item.from, message: item.message, windowShaken: shaken,
                           features: cubiFeatures, loud: loud, sticky: sticky)
        let (answer, id) = present(ask)
        switch answer {
        case .shown:
            showing = true
            busyTries = 0
            if ask.sticky {
                onScreen = (id, item.request, item.sender)
            } else {
                after(ask.seconds + Self.queueGap) { [weak self] in
                    self?.showing = false
                    self?.showNext()
                }
            }
        case .busy:
            cubiBusy = true
            after(Self.busyRetry) { [weak self] in
                self?.cubiBusy = false
                self?.showNext()
            }
        case .unavailable:
            refusedAt = now
            if sticky { waitForScreen() }
        }
        return answer
    }

    /// 點確認才消失: the line waits for the screen, looked at again every `awayRetry`.
    private func waitForScreen() {
        guard !awayWait else { return }
        awayWait = true
        after(Self.awayRetry) { [weak self] in
            self?.awayWait = false
            self?.showNext()
        }
    }

    /// As the app: the next in line, unless receiving is paused. Cubi busy keeps the line, up to
    /// `busyRetries` tries; one Cubi cannot show (the screen went to sleep or locked) ends it,
    /// stale by the time the user is back, unless 點確認才消失 is on: then the line waits for the screen.
    func showNext(now: Date = .now) {
        guard !muted, !showing, !cubiBusy, !awayWait, let next = retrying ?? queue.next() else { return }
        retrying = nil
        if sticky, screenAway() {
            retrying = next
            return waitForScreen()
        }
        switch show(next, now: now) {
        case .shown:
            break
        case .busy:
            busyTries += 1
            var again = next
            again.windowTried = true
            if busyTries < Self.busyRetries { retrying = again } else { dropLine() }
        case .unavailable:
            // show() started waiting for the screen when 點確認才消失 is on.
            if sticky { retrying = next } else { dropLine() }
        }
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
