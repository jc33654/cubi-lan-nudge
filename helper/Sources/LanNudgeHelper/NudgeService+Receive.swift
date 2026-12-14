import Foundation

// NudgeService's receiving side, moved out of NudgeService.swift as is (that file was over 300 lines):
// what a request does, the queue, and putting a nudge up through Cubi.
extension NudgeService {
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
}
