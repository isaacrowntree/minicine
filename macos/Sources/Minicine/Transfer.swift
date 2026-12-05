import CoreImage
import CryptoKit
import Foundation
import Network
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Moving videos between your own devices (Mac and iPhone today), directly, with no server and no internet.
//
// Wire protocol v1 (the Android / Windows / Linux ports implement the same thing):
//   Discovery  Bonjour `_minicine._tcp`, service name = the device's id. Apple devices also advertise over
//              peer-to-peer Wi-Fi, so two of them find each other with no network at all (a plane).
//   Framing    Every frame is a 4-byte big-endian length, then that many bytes.
//   Handshake  Two plain JSON frames: client {v, from, mode: "peer" | "pair", nonce}, server {v, from, mode, nonce}
//              (nonces: 16 random bytes, base64). The key is the one saved for that peer, or (mode "pair")
//              HKDF-SHA256(code bytes, salt "minicine pair v1"). Session keys: HKDF-SHA256(key, salt = client nonce +
//              server nonce, info "minicine v1 c2s" / "minicine v1 s2c"). From then on every frame is AES-256-GCM
//              (nonce = 4 zero bytes + 8-byte big-endian frame counter per direction; frame = ciphertext + tag).
//              A device without the key can't produce a single valid frame, which is the authentication.
//              After pairing, both keep HKDF-SHA256(pair key, same salt, info "minicine v1 peer") as the peer's key.
//   Frames     First plaintext byte: 1 = a JSON `Msg`, 2 = file bytes.
//   Flow       Both send `hello`. Then the client asks for one thing: `list`, `send` (it pushes files),
//              `fetch` (the server pushes the files named, as a `send`) or `bye`.
//              A push: `send` {items, metas, move}; per item the receiver answers `want` {offset, aux} or
//              `skip` {reason}; the sender sends each wanted `aux` (artwork) then the file's bytes from the offset,
//              then `end`; the receiver answers `ok` once the file is in its library. A move deletes the
//              sender's copy only after that `ok`. A dropped transfer resumes from the bytes already received.
//   Playing    A phone can also play what's on a computer without copying it. The client asks for:
//              `catalog`  every video as a `Record` with its `Meta`: `catalog` {items, metas, more} frames until
//                         `more` is false.
//              `art`      {aux: ["art/<file>"], ids: [videos whose frame is wanted]}: for each, `aux` {key, id, size}
//                         then that many bytes (size 0: not there); then `end`.
//              `read`     {id, offset}: `file` {id, offset, size}, then the file's bytes from the offset, then `end`.
//                         The client closes the connection when it has enough (a seek is a new `read`).
//              `mark`     {id, resume, watched}: where the viewer got to; answered with `ok`.
//              A device that can't serve these just closes the connection.

enum Wire {
    static let service = "_minicine._tcp"
    static let version = 1
    static let chunk = 1 << 20
    static let maxFrame = (1 << 20) + 4096
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")   // Crockford base 32: no I, L, O or U

    static func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }

    /// A pairing code: 80 random bits as 16 letters and digits.
    static func newCode() -> String {
        let bytes = random(10)
        var out = "", acc = 0, bits = 0
        for b in bytes {
            acc = (acc << 8) | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[(acc >> bits) & 31]) }
        }
        return out
    }

    static func pretty(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { i in String(Array(code)[i..<min(i + 4, code.count)]) }.joined(separator: "-")
    }

    /// What someone typed or scanned, back to the bare code (nil if it can't be one).
    static func normalize(_ typed: String) -> String? {
        var s = typed.uppercased()
        if let r = s.range(of: "MINICINE-PAIR:") { s = String(s[r.upperBound...]) }
        s = String(s.filter { $0.isLetter || $0.isNumber }.map { $0 == "O" ? "0" : $0 == "I" || $0 == "L" ? "1" : $0 })
        return s.count == 16 && s.allSatisfy(alphabet.contains) ? s : nil
    }

    static func pairKey(_ code: String) -> Data { derive(Data(code.utf8), salt: Data("minicine pair v1".utf8), info: "minicine v1 pair") }

    static func derive(_ key: Data, salt: Data, info: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt, info: Data(info.utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    /// A file or folder name from another device, or nil if it could reach outside the folder it's meant for.
    static func safe(_ name: String?) -> String? {
        guard let name, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"), name.count < 250 else { return nil }
        return name
    }
}

struct Peer: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var platform: String
    var key: Data
    var symbol: String { platform == "mac" ? "laptopcomputer" : platform == "ipad" ? "ipad" : "iphone" }
}

/// One video and everything that travels with it, so it arrives looking and resuming the same.
struct Record: Codable, Sendable {
    var id: String             // the sender's id for it
    var folder: String?        // its release folder, recreated on the other side (nil: straight in the library folder)
    var name: String
    var size: Int64
    var mtime: Double
    var probe: Probe
    var resume: Double
    var watched: Bool
    var played: Double?        // ms since 1970
    var metaKey: String
    var signature: String
    var showKey: String?
    var patternRule: TrackRule?
    var showRule: TrackRule?
    var aux: [String]          // "art/<file>" (in the art folder on both sides) or "thumb" (this video's frame)
}

struct RemoteEpisode: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var name: String?
    var size: Int64
    var watched: Bool
}

struct RemoteTitle: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var type: String
    var title: String
    var year: Int?
    var size: Int64
    var ids: [String]
    var episodes: [RemoteEpisode]?
    var art: String?
    var watched: Bool
    var progress: Double
}

struct Msg: Codable, Sendable {
    var t: String
    var name: String? = nil
    var platform: String? = nil
    var free: Int64? = nil
    var titles: [RemoteTitle]? = nil
    var items: [Record]? = nil
    var metas: [String: Meta]? = nil
    var move: Bool? = nil
    var ids: [String]? = nil
    var id: String? = nil
    var offset: Int64? = nil
    var aux: [String]? = nil
    var reason: String? = nil
    var key: String? = nil
    var size: Int64? = nil
    var resume: Double? = nil
    var watched: Bool? = nil
    var more: Bool? = nil
}

struct TransferError: LocalizedError {
    var message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// What the transfer layer needs from the library on each platform.
@MainActor protocol TransferHost: AnyObject {
    var items: [Item] { get }
    var titles: [Title] { get }
    /// Where received videos go (nil: no library folder yet).
    var receiveRoot: URL? { get }
    /// `light`: for a catalog of the whole library, so nothing slow (cutting a frame) is done per video.
    func record(for item: Item, light: Bool) async -> Record
    /// Another device played this video from here: take where it got to.
    func mark(_ id: String, resume: Double?, watched: Bool?)
    func meta(for item: Item) -> Meta?
    func thumbFile(forVideoAt url: URL) -> URL
    /// A received file is in place (or was already here): take its details, resume point and artwork data.
    func ingest(_ r: Record, meta: Meta?, at url: URL, fresh: Bool)
    func removeMoved(_ items: [Item])
    func transferNote(_ s: String)
    func scan() async
}

// MARK: - Encrypted channel

final class Channel: @unchecked Sendable {
    enum Frame { case msg(Msg), data(Data) }
    let conn: NWConnection
    private var sendKey: SymmetricKey?
    private var recvKey: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(_ c: NWConnection) { conn = c }

    func start(timeout: Double = 10) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { cont.resume() }
                case .failed(let e): if once.first() { cont.resume(throwing: e) }
                case .cancelled: if once.first() { cont.resume(throwing: TransferError("Couldn’t connect")) }
                default: break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [conn] in
                if once.first() { conn.cancel(); cont.resume(throwing: TransferError("The other device didn’t answer")) }
            }
        }
    }

    func close() { conn.cancel() }

    private func read(_ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                if let data, data.count == n { cont.resume(returning: data) }
                else { cont.resume(throwing: error ?? TransferError("The connection closed")) }
            }
        }
    }

    private func write(_ d: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: d, completion: .contentProcessed { e in
                if let e { cont.resume(throwing: e) } else { cont.resume() }
            })
        }
    }

    private func readFrame() async throws -> Data {
        let h = try await read(4)
        let n = h.reduce(0) { ($0 << 8) | Int($1) }
        guard n <= Wire.maxFrame else { throw TransferError("Bad data from the other device") }
        return try await read(n)
    }

    private func writeFrame(_ d: Data) async throws {
        var out = Data(capacity: d.count + 4)
        let n = UInt32(d.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)])
        out.append(d)
        try await write(out)
    }

    func sendPlain<T: Encodable>(_ v: T) async throws { try await writeFrame(JSONEncoder().encode(v)) }
    func receivePlain<T: Decodable>(_ t: T.Type) async throws -> T { try JSONDecoder().decode(t, from: try await readFrame()) }

    func secure(key: Data, salt: Data, client: Bool) {
        let c2s = SymmetricKey(data: Wire.derive(key, salt: salt, info: "minicine v1 c2s"))
        let s2c = SymmetricKey(data: Wire.derive(key, salt: salt, info: "minicine v1 s2c"))
        sendKey = client ? c2s : s2c
        recvKey = client ? s2c : c2s
    }

    private static func nonce(_ n: UInt64) -> AES.GCM.Nonce {
        var d = Data(count: 4)
        withUnsafeBytes(of: n.bigEndian) { d.append(contentsOf: $0) }
        return try! AES.GCM.Nonce(data: d)
    }

    private func seal(_ type: UInt8, _ body: Data) async throws {
        guard let sendKey else { throw TransferError("Not connected") }
        var plain = Data(capacity: body.count + 1)
        plain.append(type)
        plain.append(body)
        let box = try AES.GCM.seal(plain, using: sendKey, nonce: Channel.nonce(sent))
        sent += 1
        try await writeFrame(box.ciphertext + box.tag)
    }

    func send(_ m: Msg) async throws { try await seal(1, JSONEncoder().encode(m)) }
    func send(data: Data) async throws { try await seal(2, data) }

    func receive() async throws -> Frame {
        guard let recvKey else { throw TransferError("Not connected") }
        let f = try await readFrame()
        guard f.count > 16 else { throw TransferError("Bad data from the other device") }
        let box = try AES.GCM.SealedBox(nonce: Channel.nonce(received), ciphertext: f.dropLast(16), tag: f.suffix(16))
        guard let plain = try? AES.GCM.open(box, using: recvKey) else { throw TransferError("The devices’ keys don’t match") }
        received += 1
        let body = plain.dropFirst()
        if plain.first == 2 { return .data(Data(body)) }
        return .msg(try JSONDecoder().decode(Msg.self, from: body))
    }

    func expect(_ t: String? = nil) async throws -> Msg {
        guard case .msg(let m) = try await receive(), t == nil || m.t == t else { throw TransferError("The other device sent something unexpected") }
        return m
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

// MARK: - Jobs

@MainActor @Observable
final class TransferJob: Identifiable {
    enum State: Equatable { case running, finished, failed(String) }
    let id = UUID()
    let title: String
    let peer: String
    let incoming: Bool
    let move: Bool
    var total: Int64 = 0
    var done: Int64 = 0
    var rate: Double = 0       // bytes a second
    var state: State = .running
    var notes: [String] = []
    @ObservationIgnored var cancel: (() -> Void)?

    init(title: String, peer: String, incoming: Bool, move: Bool) {
        self.title = title; self.peer = peer; self.incoming = incoming; self.move = move
    }

    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    var summary: String {
        let verb = incoming ? (move ? "Moving from" : "Copying from") : (move ? "Moving to" : "Copying to")
        switch state {
        case .running:
            let left = rate > 0 && total > done ? " · \(formatDuration(max(60, Double(total - done) / rate))) left" : ""
            return "\(verb) \(peer) · \(Bytes.text(done)) of \(Bytes.text(total))\(left)"
        case .finished: return notes.first ?? (incoming ? "Now on this device" : "Now on \(peer)")
        case .failed(let why): return why
        }
    }
}

enum Bytes {
    static func text(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static func free(at url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

/// Counts bytes off the main thread and reports to the job a few times a second.
private final class Meter: @unchecked Sendable {
    private let job: TransferJob
    private let lock = NSLock()
    private var pending: Int64 = 0
    private var last = Date()
    private var windowBytes: Int64 = 0
    private var windowStart = Date()
    init(_ j: TransferJob) { job = j }

    func add(_ n: Int, force: Bool = false) {
        lock.lock()
        pending += Int64(n); windowBytes += Int64(n)
        let now = Date()
        guard force || now.timeIntervalSince(last) > 0.25 else { lock.unlock(); return }
        let p = pending; pending = 0; last = now
        var rate: Double?
        if now.timeIntervalSince(windowStart) > 1.5 {
            rate = Double(windowBytes) / now.timeIntervalSince(windowStart)
            windowBytes = 0; windowStart = now
        }
        lock.unlock()
        Task { @MainActor [job] in
            job.done += p
            if let rate { job.rate = job.rate == 0 ? rate : job.rate * 0.6 + rate * 0.4 }
        }
    }
}

// MARK: - Devices

private struct Plain: Codable { var v: Int; var from: String; var mode: String; var nonce: Data }

@MainActor @Observable
final class Devices {
    static let shared = Devices()

    private struct Saved: Codable { var id: String; var enabled: Bool; var peers: [Peer] }
    private static var file: URL { Paths.data.appending(path: "devices.json") }

    private(set) var id: String
    private(set) var peers: [Peer]
    /// Whether this device can be found and reached by its paired devices.
    var enabled: Bool { didSet { if enabled != oldValue { save(); apply() } } }
    private(set) var nearby: [String: NWEndpoint] = [:]
    private(set) var pairingCode: String?
    private(set) var jobs: [TransferJob] = []
    private(set) var problem: String?
    /// Free space each peer last reported.
    private(set) var free: [String: Int64] = [:]
    /// A copy or move waiting for the "Copy or Move?" question (any screen can ask; the root view shows it).
    var request: TransferRequest?
    @ObservationIgnored weak var host: (any TransferHost)?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var pairingEnds: Task<Void, Never>?
    @ObservationIgnored private var looking = false     // joining with a code: browse even with no peers yet

    var busy: Bool { jobs.contains { $0.state == .running } }

    static var platform: String {
        #if os(macOS)
        "mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #endif
    }
    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    private init() {
        if let d = try? Data(contentsOf: Devices.file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            id = s.id; enabled = s.enabled; peers = s.peers
        } else {
            id = Wire.random(6).map { String(format: "%02x", $0) }.joined()
            enabled = Devices.platform != "mac"   // a phone is only reachable while Minicine is open; a Mac asks first
            peers = []
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Paths.data, withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(Saved(id: id, enabled: enabled, peers: peers)) else { return }
        try? d.write(to: Devices.file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Devices.file.path)
    }

    func isNearby(_ p: Peer) -> Bool { nearby[p.id] != nil }
    /// The TCP port this device is listening on (tests connect to it directly).
    var port: UInt16? { listener?.port?.rawValue }

    // MARK: Finding each other

    private static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let p = NWParameters(tls: nil, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }

    /// Starts or stops listening and looking, to match `enabled` (and whether there's anyone to talk to).
    func apply() {
        let wanted = enabled && (!peers.isEmpty || pairingCode != nil || looking)
        if !wanted {
            listener?.cancel(); listener = nil
            browser?.cancel(); browser = nil
            nearby = [:]
            return
        }
        if listener == nil, let l = try? NWListener(using: Devices.parameters) {
            l.service = NWListener.Service(name: id, type: Wire.service)
            l.newConnectionHandler = { conn in Task { @MainActor in await Devices.shared.serve(conn) } }
            l.stateUpdateHandler = { state in
                Task { @MainActor in
                    if case .failed = state { Devices.shared.listener = nil; Devices.shared.problem = "Couldn’t listen for your devices." }
                    if case .ready = state { Devices.shared.problem = nil }
                }
            }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        }
        if browser == nil {
            let b = NWBrowser(for: .bonjour(type: Wire.service, domain: nil), using: Devices.parameters)
            b.browseResultsChangedHandler = { results, _ in
                var found: [String: NWEndpoint] = [:]
                for r in results { if case .service(let name, _, _, _) = r.endpoint { found[name] = r.endpoint } }
                Task { @MainActor in
                    found[Devices.shared.id] = nil
                    Devices.shared.nearby = found
                }
            }
            b.stateUpdateHandler = { state in
                Task { @MainActor in if case .failed = state { Devices.shared.browser = nil } }
            }
            b.start(queue: .global(qos: .userInitiated))
            browser = b
        }
    }

    /// iOS stops network listeners in the background: start again when the app returns.
    func restart() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        apply()
    }

    // MARK: Pairing

    /// Shows a code for another device to scan or type. Valid for five minutes.
    @discardableResult func startPairing() -> String {
        let code = Wire.newCode()
        pairingCode = code
        if !enabled { enabled = true } else { apply() }
        pairingEnds?.cancel()
        pairingEnds = Task { try? await Task.sleep(for: .seconds(300)); if !Task.isCancelled { stopPairing() } }
        return code
    }

    func stopPairing() {
        pairingEnds?.cancel()
        guard pairingCode != nil else { return }
        pairingCode = nil
        apply()
    }

    /// Pairs with the nearby device showing this code.
    func join(code typed: String) async throws -> Peer {
        guard let code = Wire.normalize(typed) else { throw TransferError("That doesn’t look like a Minicine code. It’s 16 letters and digits.") }
        let key = Wire.pairKey(code)
        if !enabled { enabled = true }
        looking = true
        apply()
        defer { looking = false; apply() }
        for attempt in 0..<8 {
            for (name, endpoint) in nearby {
                guard let (ch, hello, salt) = try? await dial(endpoint, mode: "pair", key: key) else { continue }
                try? await ch.send(Msg(t: "bye"))
                ch.close()
                let peer = Peer(id: name, name: hello.name ?? "Device", platform: hello.platform ?? "mac",
                                key: Wire.derive(key, salt: salt, info: "minicine v1 peer"))
                add(peer)
                free[peer.id] = hello.free
                return peer
            }
            if attempt < 7 { try? await Task.sleep(for: .seconds(1)) }
        }
        throw TransferError(nearby.isEmpty
            ? "No device found nearby. Open Minicine on the other device, keep it on the pairing screen, and have Wi-Fi on for both."
            : "No nearby device is showing that code. Check it and try again.")
    }

    private func add(_ p: Peer) {
        peers.removeAll { $0.id == p.id }
        peers.append(p)
        save()
        apply()
    }

    func forget(_ p: Peer) {
        peers.removeAll { $0.id == p.id }
        save()
        apply()
    }

    // MARK: Connecting

    private func hello() -> Msg {
        Msg(t: "hello", name: Devices.deviceName, platform: Devices.platform, free: host?.receiveRoot.map(Bytes.free(at:)))
    }

    private func dial(_ endpoint: NWEndpoint, mode: String, key: Data) async throws -> (Channel, Msg, Data) {
        let ch = Channel(NWConnection(to: endpoint, using: Devices.parameters))
        do {
            try await ch.start()
            let nonce = Wire.random(16)
            try await ch.sendPlain(Plain(v: Wire.version, from: id, mode: mode, nonce: nonce))
            let reply = try await ch.receivePlain(Plain.self)
            guard reply.v == Wire.version else { throw TransferError("The other device has a different version of Minicine. Update both.") }
            let salt = nonce + reply.nonce
            ch.secure(key: key, salt: salt, client: true)
            try await ch.send(hello())
            return (ch, try await ch.expect("hello"), salt)
        } catch {
            ch.close()
            throw error
        }
    }

    private func connect(_ peer: Peer) async throws -> Channel {
        guard let endpoint = nearby[peer.id] else {
            throw TransferError("\(peer.name) isn’t nearby. Open Minicine on it and keep it on screen.")
        }
        do {
            let (ch, hello, _) = try await dial(endpoint, mode: "peer", key: peer.key)
            free[peer.id] = hello.free
            if let n = hello.name, n != peer.name, let i = peers.firstIndex(where: { $0.id == peer.id }) { peers[i].name = n; save() }
            return ch
        } catch let e as TransferError {
            throw e
        } catch {
            throw TransferError("Couldn’t reach \(peer.name). Open Minicine on it and keep it on screen.")
        }
    }

    private func serve(_ conn: NWConnection) async {
        let ch = Channel(conn)
        defer { ch.close() }
        do {
            try await ch.start()
            let first = try await ch.receivePlain(Plain.self)
            guard first.v == Wire.version else { return }
            let pairing = first.mode == "pair"
            let key: Data
            if pairing {
                guard let code = pairingCode else { return }
                key = Wire.pairKey(code)
            } else {
                guard let p = peers.first(where: { $0.id == first.from }) else { return }
                key = p.key
            }
            let nonce = Wire.random(16)
            try await ch.sendPlain(Plain(v: Wire.version, from: id, mode: first.mode, nonce: nonce))
            let salt = first.nonce + nonce
            ch.secure(key: key, salt: salt, client: false)
            let theirs = try await ch.expect("hello")     // only a device with the key gets this far
            try await ch.send(hello())
            var peer: Peer
            if pairing {
                peer = Peer(id: first.from, name: theirs.name ?? "Device", platform: theirs.platform ?? "iphone",
                            key: Wire.derive(key, salt: salt, info: "minicine v1 peer"))
                add(peer)
                stopPairing()
                host?.transferNote("Paired with \(peer.name)")
            } else {
                peer = peers.first { $0.id == first.from }!
                if let n = theirs.name, n != peer.name, let i = peers.firstIndex(where: { $0.id == peer.id }) { peers[i].name = n; peer.name = n; save() }
            }
            free[peer.id] = theirs.free
            let ask = try await ch.expect()
            guard let host else { return }
            switch ask.t {
            case "list":
                try await ch.send(Msg(t: "list", free: host.receiveRoot.map(Bytes.free(at:)), titles: Devices.listing(host)))
            case "send":
                let job = begin(title: Devices.title(of: ask.items ?? []), peer: peer.name, incoming: true, move: ask.move ?? false, channel: ch)
                await run(job) { try await Engine.receive(ch, ask, host: host, job: job) }
            case "fetch":
                let wanted = Set(ask.ids ?? [])
                let list = host.items.filter { wanted.contains($0.id) }
                guard !list.isEmpty else { try await ch.send(Msg(t: "skip", reason: "gone")); return }
                let job = begin(title: Devices.title(of: list, host: host), peer: peer.name, incoming: false, move: ask.move ?? false, channel: ch)
                await run(job) { try await Engine.send(ch, list, move: ask.move ?? false, host: host, job: job) }
            case "catalog":
                var batch: [Record] = [], metas: [String: Meta] = [:], known = Set<String>(), bytes = 0
                for it in host.items where it.url.isFileURL {
                    let r = await host.record(for: it, light: true)
                    batch.append(r)
                    bytes += (try? JSONEncoder().encode(r).count) ?? 2000
                    if known.insert(r.metaKey).inserted, let m = host.meta(for: it) {
                        metas[r.metaKey] = m
                        bytes += (try? JSONEncoder().encode(m).count) ?? 2000
                    }
                    if bytes > 250_000 {
                        try await ch.send(Msg(t: "catalog", items: batch, metas: metas, more: true))
                        batch = []; metas = [:]; bytes = 0
                    }
                }
                try await ch.send(Msg(t: "catalog", items: batch, metas: metas, more: false))
                _ = try? await ch.expect("bye")
            case "art":
                for key in ask.aux ?? [] {
                    let file = key.hasPrefix("art/") ? Wire.safe(String(key.dropFirst(4))).map { Paths.art.appending(path: $0) } : nil
                    try await Engine.push(ch, key: key, id: nil, file: file)
                }
                for id in ask.ids ?? [] {
                    let file = host.items.first { $0.id == id }.map { host.thumbFile(forVideoAt: $0.url) }
                    try await Engine.push(ch, key: "thumb", id: id, file: file)
                }
                try await ch.send(Msg(t: "end"))
                _ = try? await ch.expect("bye")
            case "read":
                guard let it = host.items.first(where: { $0.id == ask.id && $0.url.isFileURL }) else {
                    try await ch.send(Msg(t: "skip", reason: "gone")); return
                }
                Awake.begin()
                defer { Awake.end() }
                try await Engine.stream(ch, it.url, id: it.id, from: ask.offset ?? 0)
            case "mark":
                if let id = ask.id { host.mark(id, resume: ask.resume, watched: ask.watched) }
                try await ch.send(Msg(t: "ok", id: ask.id))
                _ = try? await ch.expect("bye")
            default: break
            }
        } catch {}
    }

    // MARK: What the apps call

    /// The other device's library (and its free space, in `free`).
    func library(of peer: Peer) async throws -> [RemoteTitle] {
        let ch = try await connect(peer)
        defer { ch.close() }
        try await ch.send(Msg(t: "list"))
        let m = try await ch.expect("list")
        free[peer.id] = m.free
        return m.titles ?? []
    }

    /// Connects to a paired device and asks it for one thing; the caller reads the answer and closes the channel.
    func open(_ peer: Peer, _ ask: Msg) async throws -> Channel {
        let ch = try await connect(peer)
        do { try await ch.send(ask) } catch { ch.close(); throw error }
        return ch
    }

    /// Every video on the other device, with what's known about each (to show its library here and play from it).
    func catalog(of peer: Peer) async throws -> (items: [Record], metas: [String: Meta]) {
        let ch = try await open(peer, Msg(t: "catalog"))
        defer { ch.close() }
        var items: [Record] = [], metas: [String: Meta] = [:]
        while true {
            let m = try await ch.expect("catalog")
            items += m.items ?? []
            metas.merge(m.metas ?? [:]) { a, _ in a }
            if m.more != true { break }
        }
        try? await ch.send(Msg(t: "bye"))
        return (items, metas)
    }

    /// Fetches artwork files (`keys`: "art/<file>") and videos' frames (`ids`) from the other device.
    func art(from peer: Peer, keys: [String], ids: [String], save: @escaping @Sendable (_ key: String, _ id: String?, _ data: Data) -> Void) async throws {
        let ch = try await open(peer, Msg(t: "art", ids: ids, aux: keys))
        defer { ch.close() }
        while true {
            let head = try await ch.expect()
            if head.t == "end" { break }
            guard head.t == "aux", let key = head.key, let size = head.size, size >= 0, size < 64 << 20 else { throw TransferError("The other device sent something unexpected") }
            var data = Data()
            while data.count < size {
                guard case .data(let d) = try await ch.receive() else { throw TransferError("The other device sent something unexpected") }
                data.append(d)
            }
            if !data.isEmpty { save(key, head.id, data) }
        }
        try? await ch.send(Msg(t: "bye"))
    }

    /// Tells the device a video was played from where it got to.
    func mark(_ id: String, on peer: Peer, resume: Double?, watched: Bool?) async {
        guard let ch = try? await open(peer, Msg(t: "mark", id: id, resume: resume, watched: watched)) else { return }
        _ = try? await ch.expect("ok")
        try? await ch.send(Msg(t: "bye"))
        ch.close()
    }

    /// Asks how much room the other device has (for the "this is 40 GB" question before sending).
    func refreshFree(_ peer: Peer) async {
        guard let ch = try? await connect(peer) else { return }
        try? await ch.send(Msg(t: "bye"))
        ch.close()
    }

    /// Copies or moves videos from here to a paired device.
    func send(_ list: [Item], title: String, to peer: Peer, move: Bool) {
        guard let host else { return }
        let job = begin(title: title, peer: peer.name, incoming: false, move: move, channel: nil)
        Task {
            await run(job) {
                let ch = try await self.connect(peer)
                job.cancel = { ch.close() }
                defer { ch.close() }
                try await Engine.send(ch, list, move: move, host: host, job: job)
            }
        }
    }

    /// Copies or moves videos from a paired device to here.
    func fetch(_ ids: [String], title: String, from peer: Peer, move: Bool) {
        guard let host else { return }
        let job = begin(title: title, peer: peer.name, incoming: true, move: move, channel: nil)
        Task {
            await run(job) {
                let ch = try await self.connect(peer)
                job.cancel = { ch.close() }
                defer { ch.close() }
                try await ch.send(Msg(t: "fetch", move: move, ids: ids))
                let m = try await ch.expect()
                guard m.t == "send" else { throw TransferError("Those videos aren’t on \(peer.name) any more.") }
                try await Engine.receive(ch, m, host: host, job: job)
            }
        }
    }

    /// Asks before sending videos from here. Checks the other device's free space first.
    func ask(sending list: [Item], title: String, to peer: Peer) {
        request = TransferRequest(title: title, size: list.map(\.size).reduce(0, +), peer: peer, items: list, remoteIDs: nil)
        Task { await refreshFree(peer) }
    }

    /// Asks before bringing videos here from another device.
    func ask(fetching ids: [String], title: String, size: Int64, from peer: Peer) {
        request = TransferRequest(title: title, size: size, peer: peer, items: nil, remoteIDs: ids)
    }

    func start(_ r: TransferRequest, move: Bool) {
        if let items = r.items { send(items, title: r.title, to: r.peer, move: move) }
        else if let ids = r.remoteIDs { fetch(ids, title: r.title, from: r.peer, move: move) }
    }

    /// Room for a request on the device that would receive it (nil: not known yet).
    func room(for r: TransferRequest) -> Int64? {
        r.incoming ? host?.receiveRoot.map(Bytes.free(at:)) : free[r.peer.id]
    }

    func dismiss(_ job: TransferJob) {
        if job.state == .running { job.cancel?() }
        jobs.removeAll { $0.id == job.id }
    }

    private func begin(title: String, peer: String, incoming: Bool, move: Bool, channel: Channel?) -> TransferJob {
        let job = TransferJob(title: title, peer: peer, incoming: incoming, move: move)
        if let channel { job.cancel = { channel.close() } }
        jobs.append(job)
        return job
    }

    private func run(_ job: TransferJob, _ work: @escaping () async throws -> Void) async {
        do {
            try await work()
            job.done = job.total
            job.state = .finished
            let id = job.id
            Task { try? await Task.sleep(for: .seconds(job.notes.isEmpty ? 5 : 12)); jobs.removeAll { $0.id == id } }
        } catch {
            guard jobs.contains(where: { $0.id == job.id }) else { return }   // cancelled and dismissed
            let why = (error as? TransferError)?.message ?? "The connection dropped."
            job.state = .failed(job.done > 0 ? "\(why) Start it again to carry on from \(Int(job.fraction * 100))%." : why)
        }
    }

    private static func title(of records: [Record]) -> String {
        guard let f = records.first else { return "Videos" }
        let name = Parser.parseName((f.name as NSString).deletingPathExtension).title
        return records.count == 1 ? name : "\(name) and \(records.count - 1) more"
    }

    private static func title(of list: [Item], host: any TransferHost) -> String {
        guard let f = list.first else { return "Videos" }
        return list.count == 1 ? f.title : Set(list.map(\.title)).count == 1 ? "\(f.title) (\(list.count) episodes)" : "\(f.title) and \(list.count - 1) more"
    }

    private static func listing(_ host: any TransferHost) -> [RemoteTitle] {
        host.titles.compactMap { t -> RemoteTitle? in
            // Only what's really on this device (a phone also shows what it can play from a computer).
            let list = (t.type == .show ? t.episodes : [t.item]).filter(\.url.isFileURL)
            guard !list.isEmpty else { return nil }
            return RemoteTitle(
                id: t.id, type: t.type.rawValue, title: t.displayTitle, year: t.displayYear, size: list.map(\.size).reduce(0, +),
                ids: list.map(\.id),
                episodes: t.type == .show ? list.map { e in
                    RemoteEpisode(id: e.id, label: e.epLabel, name: t.meta?.episode(e.season, e.episode)?.name, size: e.size, watched: e.watched)
                } : nil,
                art: t.meta?.poster ?? t.meta?.backdrop, watched: list.allSatisfy(\.watched), progress: t.item.progress)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

// MARK: - Sending and receiving

enum Engine {
    /// The artwork that should travel with a video: its title's art, its episode still, and its frame if one exists.
    @MainActor static func auxKeys(_ item: Item, meta: Meta?, thumb: URL) -> [String] {
        var keys = [meta?.backdrop, meta?.poster, meta?.logo].compactMap { $0 }
        if let still = meta?.episode(item.season, item.episode)?.still.flatMap(URL.init(string:)) { keys.append(Stills.file(for: still).lastPathComponent) }
        keys = keys.filter { FileManager.default.fileExists(atPath: Paths.art.appending(path: $0).path) }.map { "art/" + $0 }
        if FileManager.default.fileExists(atPath: thumb.path) { keys.append("thumb") }
        return keys
    }

    private static func auxFile(_ key: String, video: URL, host: any TransferHost) async -> URL? {
        if key == "thumb" { return await host.thumbFile(forVideoAt: video) }
        guard key.hasPrefix("art/"), let name = Wire.safe(String(key.dropFirst(4))) else { return nil }
        return Paths.art.appending(path: name)
    }

    static func send(_ ch: Channel, _ list: [Item], move: Bool, host: any TransferHost, job: TransferJob) async throws {
        var records: [Record] = []
        var metas: [String: Meta] = [:]
        for it in list {
            let r = await host.record(for: it, light: false)
            records.append(r)
            if metas[r.metaKey] == nil, let m = await host.meta(for: it) { metas[r.metaKey] = m }
        }
        let total = records.map(\.size).reduce(0, +)
        await MainActor.run { job.total = total }
        let meter = Meter(job)
        try await ch.send(Msg(t: "send", items: records, metas: metas, move: move))
        var delivered: [Item] = []
        for (it, r) in zip(list, records) {
            let m = try await ch.expect()
            if m.t == "skip" {
                if m.reason == "exists" { delivered.append(it) }
                meter.add(Int(r.size), force: true)
                continue
            }
            guard m.t == "want" else { throw TransferError("The other device sent something unexpected") }
            for key in m.aux ?? [] {
                let data = await auxFile(key, video: it.url, host: host).flatMap { try? Data(contentsOf: $0) } ?? Data()
                try await ch.send(Msg(t: "aux", key: key, size: Int64(data.count)))
                var at = 0
                while at < data.count {
                    let end = min(data.count, at + Wire.chunk)
                    try await ch.send(data: data.subdata(in: at..<end))
                    at = end
                }
            }
            let offset = max(0, min(m.offset ?? 0, r.size))
            guard let fh = try? FileHandle(forReadingFrom: it.url),
                  (try? it.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) == r.size else {
                throw TransferError("“\(r.name)” changed or can’t be read.")
            }
            defer { try? fh.close() }
            try fh.seek(toOffset: UInt64(offset))
            meter.add(Int(offset), force: true)
            var left = r.size - offset
            while left > 0 {
                try Task.checkCancellation()
                guard let d = try fh.read(upToCount: Int(min(Int64(Wire.chunk), left))), !d.isEmpty else {
                    throw TransferError("“\(r.name)” changed while it was being sent.")
                }
                try await ch.send(data: d)
                left -= Int64(d.count)
                meter.add(d.count)
            }
            try await ch.send(Msg(t: "end", id: r.id))
            _ = try await ch.expect("ok")
            delivered.append(it)
        }
        try? await ch.send(Msg(t: "bye"))
        let skipped = list.count - delivered.count
        if delivered.isEmpty && skipped > 0 { throw TransferError("Not enough room on \(await job.peer).") }
        let gone = delivered
        await MainActor.run {
            if skipped > 0 { job.notes.append("\(skipped) didn’t fit on \(job.peer)") }
            if move, !gone.isEmpty { host.removeMoved(gone) }
        }
    }

    /// One artwork file, as an `aux` header and its bytes (size 0 when it isn't there).
    static func push(_ ch: Channel, key: String, id: String?, file: URL?) async throws {
        let data = file.flatMap { try? Data(contentsOf: $0) } ?? Data()
        try await ch.send(Msg(t: "aux", id: id, key: key, size: Int64(data.count)))
        var at = 0
        while at < data.count {
            let end = min(data.count, at + Wire.chunk)
            try await ch.send(data: data.subdata(in: at..<end))
            at = end
        }
    }

    /// A video's bytes from an offset, for a device that's playing it from here. Ends when the other side closes.
    static func stream(_ ch: Channel, _ url: URL, id: String, from: Int64) async throws {
        guard let fh = try? FileHandle(forReadingFrom: url),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) else {
            try await ch.send(Msg(t: "skip", reason: "gone")); return
        }
        defer { try? fh.close() }
        let offset = max(0, min(from, size))
        try await ch.send(Msg(t: "file", id: id, offset: offset, size: size))
        try fh.seek(toOffset: UInt64(offset))
        var left = size - offset
        while left > 0 {
            guard let d = try fh.read(upToCount: Int(min(Int64(256 << 10), left))), !d.isEmpty else { break }
            try await ch.send(data: d)
            left -= Int64(d.count)
        }
        try await ch.send(Msg(t: "end", id: id))
        _ = try? await ch.expect("bye")
    }

    static func receive(_ ch: Channel, _ ask: Msg, host: any TransferHost, job: TransferJob) async throws {
        let records = ask.items ?? []
        guard let root = await host.receiveRoot else {
            throw TransferError("Choose a folder for Minicine on this device first.")
        }
        let total = records.map(\.size).reduce(0, +)
        await MainActor.run { job.total = total }
        let meter = Meter(job)
        let fm = FileManager.default
        var noRoom = 0
        for r in records {
            guard let name = Wire.safe(r.name), Library.videoExt.contains((name as NSString).pathExtension.lowercased()) else {
                try await ch.send(Msg(t: "skip", id: r.id, reason: "name")); continue
            }
            let dir = Wire.safe(r.folder).map { root.appending(path: $0) } ?? root
            var final = dir.appending(path: name)
            if let have = (try? final.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                if Int64(have) == r.size {
                    await host.ingest(r, meta: ask.metas?[r.metaKey], at: final, fresh: false)
                    try await ch.send(Msg(t: "skip", id: r.id, reason: "exists"))
                    meter.add(Int(r.size), force: true)
                    continue
                }
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                final = dir.appending(path: "\(base) (2).\(ext)")
            }
            let part = dir.appending(path: ".\(name).\(r.size)-\(Int(r.mtime)).minicinepart")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var offset = (try? part.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
            if offset > r.size { try? fm.removeItem(at: part); offset = 0 }
            if Bytes.free(at: dir) < r.size - offset + 200_000_000 {
                noRoom += 1
                try await ch.send(Msg(t: "skip", id: r.id, reason: "space"))
                meter.add(Int(r.size), force: true)
                continue
            }
            var need: [(String, URL)] = []
            for key in r.aux {
                if let f = await auxFile(key, video: final, host: host), !fm.fileExists(atPath: f.path) { need.append((key, f)) }
            }
            try await ch.send(Msg(t: "want", id: r.id, offset: offset, aux: need.map(\.0)))
            for (key, file) in need {
                let head = try await ch.expect("aux")
                guard head.key == key, let size = head.size, size >= 0, size < 64 << 20 else { throw TransferError("The other device sent something unexpected") }
                var data = Data()
                while data.count < size {
                    guard case .data(let d) = try await ch.receive() else { throw TransferError("The other device sent something unexpected") }
                    data.append(d)
                }
                if !data.isEmpty {
                    try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: file, options: .atomic)
                }
            }
            if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
            let fh = try FileHandle(forWritingTo: part)
            var closed = false
            defer { if !closed { try? fh.close() } }
            try fh.seek(toOffset: UInt64(offset))
            meter.add(Int(offset), force: true)
            var got = offset
            receiving: while true {
                switch try await ch.receive() {
                case .data(let d):
                    guard got + Int64(d.count) <= r.size else { throw TransferError("The other device sent too much") }
                    try fh.write(contentsOf: d)
                    got += Int64(d.count)
                    meter.add(d.count)
                case .msg(let m):
                    guard m.t == "end" else { throw TransferError("The other device sent something unexpected") }
                    break receiving
                }
            }
            guard got == r.size else { throw TransferError("“\(name)” arrived incomplete.") }
            try fh.synchronize()
            try fh.close()
            closed = true
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: r.mtime)], ofItemAtPath: part.path)
            try fm.moveItem(at: part, to: final)
            await host.ingest(r, meta: ask.metas?[r.metaKey], at: final, fresh: true)
            try await ch.send(Msg(t: "ok", id: r.id))
        }
        _ = try? await ch.expect("bye")
        let short = noRoom
        await MainActor.run {
            if short > 0 { job.notes.append(short == records.count ? "Not enough room on this device" : "\(short) didn’t fit on this device") }
        }
        await host.scan()
        if short == records.count { throw TransferError("Not enough room on this device.") }
    }
}

// MARK: - Staying awake

/// A computer doesn't fall asleep while a phone is playing from it (what `caffeinate -i` does), and for a couple of
/// minutes after, so the next episode or a short pause doesn't lose it. Closing the lid still sleeps it.
@MainActor enum Awake {
    private static var streams = 0
    private static var token: NSObjectProtocol?
    private static var release: Task<Void, Never>?

    static var active: Bool { token != nil }

    static func begin() {
        streams += 1
        release?.cancel()
        #if os(macOS)
        if token == nil { token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "A paired device is playing a video from this Mac") }
        #endif
    }

    static func end() {
        streams = max(0, streams - 1)
        guard streams == 0 else { return }
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, streams == 0, let t = token else { return }
            ProcessInfo.processInfo.endActivity(t)
            token = nil
        }
    }
}

// MARK: - Asking first

/// "Copy or Move?", with the size and the room on the receiving device.
@MainActor struct TransferRequest: Identifiable {
    let id = UUID()
    var title: String
    var size: Int64
    var peer: Peer
    var items: [Item]?           // from here to the peer
    var remoteIDs: [String]?     // from the peer to here
    var incoming: Bool { items == nil }

    static var thisDevice: String { Devices.platform == "mac" ? "this Mac" : Devices.platform == "ipad" ? "this iPad" : "this iPhone" }
    var heading: String { incoming ? "Bring “\(title)” to \(TransferRequest.thisDevice)?" : "Send “\(title)” to \(peer.name)?" }

    func fits(_ room: Int64?) -> Bool { room.map { $0 > size + 200_000_000 } ?? true }

    func message(room: Int64?) -> String {
        let target = incoming ? TransferRequest.thisDevice.prefix(1).uppercased() + TransferRequest.thisDevice.dropFirst() : peer.name
        let source = incoming ? peer.name : TransferRequest.thisDevice
        guard let room else { return "It’s \(Bytes.text(size)). Move takes it off \(source) once it has arrived safely. Where you left off goes with it." }
        if !fits(room) { return "It’s \(Bytes.text(size)), but \(target) only has \(Bytes.text(room)) free." }
        return "It’s \(Bytes.text(size)); \(target) has \(Bytes.text(room)) free. Move takes it off \(source) once it has arrived safely. Where you left off goes with it."
    }
}

/// The "Copy or Move?" question, with the size and the room on the other side. Attach once, at the root.
struct TransferQuestion: ViewModifier {
    private var devices: Devices { .shared }
    func body(content: Content) -> some View {
        let r = devices.request
        let room = r.flatMap { devices.room(for: $0) }
        content.alert(r?.heading ?? "", isPresented: Binding(get: { devices.request != nil }, set: { if !$0 { devices.request = nil } }), presenting: r) { r in
            if r.fits(room) {
                Button("Copy") { devices.start(r, move: false) }
                Button("Move") { devices.start(r, move: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { r in Text(r.message(room: room)) }
    }
}

enum QR {
    /// A QR code for the text, as crisp black-on-white pixels.
    static func image(_ text: String, scale: CGFloat = 12) -> CGImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }
}
