import Foundation

// LAN Nudge as a Cubi plugin service. Cubi starts it, writes `hello` on stdin, and reads one JSON
// event per line on stdout. Without Cubi's hello it exits before touching anything; without a
// display name set from the panel it waits, off the network and out of the keychain.

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("lan-nudge helper: \(message)\n".utf8))
    exit(code)
}

let hello = CubiHello.readFirstLine()
switch hello.map(CubiHello.greeting) ?? .notHello {
case .accepted:
    break
case .otherProtocol(let n):
    fail("Cubi 說的是 protocol \(n)，這個輔助程式只會 \(CubiHello.protocolVersion)；請更新套件或 Cubi", code: 0)
case .notHello:
    fail("沒有收到 Cubi 的 hello（protocol \(CubiHello.protocolVersion)），結束", code: 64)
}

/// Its own identity in the login keychain, apart from the app's ("LAN Nudge Identity"): the
/// plugin and the app are two devices to their peers. The label is also the certificate's CN, which
/// peers see: never a person's or a machine's name. Only the signature that made the key may use it,
/// so a new bundle identifier or certificate takes a new label: helpers signed as
/// dev.lannudge.cubi-helper kept theirs under "Cubi LAN Nudge Identity", which this one cannot use.
let identityLabel = "Cubi LAN Nudge Helper Identity"

// Cubi's offline panel picture (a dry run): the name as stored, nothing written, off the network and
// keychain; a test of it names its own defaults so the user's are not even read (StoreChoice).
let chosen: (store: NameStore, dryRun: Bool)
do {
    chosen = try StoreChoice.store(environment: ProcessInfo.processInfo.environment, ownDomain: Bundle.main.bundleIdentifier,
                                   domain: { UserDefaults.standard.persistentDomain(forName: $0) }, user: { DefaultsNameStore() })
} catch {
    fail(error.why, code: 64)
}
let channel = CubiChannel()
// 記住的人 (names and addresses of colleagues): the helper's own defaults; in a dry run memory only.
let known: KnownPeerStore = chosen.dryRun ? MemoryKnownPeerStore() : DefaultsKnownPeerStore()
let app = HelperApp(channel: channel, store: chosen.store, known: known, dryRun: chosen.dryRun, accessibility: .system,
                    cubiFeatures: hello.map(CubiHello.features) ?? []) { name in
    PeerNetwork(identity: try LocalIdentity.loadOrCreate(label: identityLabel), displayName: name)
}
app.start()

// stdin after hello: `presented` answers wake the waiting request; `call`s and `confirmed`s run on
// the main actor. Its end (Cubi quit, the plugin turned off) ends the helper.
Thread.detachNewThread {
    var buffer = Data()
    while true {
        let chunk = FileHandle.standardInput.availableData
        if chunk.isEmpty { exit(0) }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0a) {
            let line = Data(buffer[buffer.startIndex..<nl])
            buffer = Data(buffer[buffer.index(after: nl)...])
            switch channel.take(line) {
            case .call(let call):
                Task { @MainActor in
                    let result = await app.handle(call)
                    channel.reply(id: call.id, ok: result.ok, out: result.out)
                }
            case .confirmed(let id):
                Task { @MainActor in app.confirmed(id) }
            case nil:
                continue
            }
        }
        // A line past Cubi's own limit is not one of Cubi's.
        if buffer.count > CubiChannel.lineLimit { buffer.removeAll() }
    }
}

RunLoop.main.run()
