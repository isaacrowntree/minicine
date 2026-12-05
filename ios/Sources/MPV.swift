import AVFoundation
import Libmpv
import SwiftUI
import UIKit

// Playback is mpv itself (libmpv, from MPVKit), the same player IINA wraps on the Mac: MKV, HEVC, 10-bit, HDR
// and styled subtitles all play, and audio/subtitle tracks have the same numbers as everywhere else in Minicine.

final class MetalLayer: CAMetalLayer {
    // MoltenVK briefly sets a 1x1 drawable to finish a presentation; ignoring it avoids a flicker
    // (https://github.com/mpv-player/mpv/pull/13651).
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue } }
    }
}

final class MPVCore: @unchecked Sendable {
    enum Event { case fileLoaded, ended(eof: Bool), double(String, Double?), flag(String, Bool), string(String, String?) }
    let layer = MetalLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "minicine.mpv", qos: .userInitiated)
    var onEvent: ((Event) -> Void)?     // called on the main thread

    init?() {
        guard let m = mpv_create() else { return nil }
        mpv = m
        layer.framebufferOnly = true
        layer.backgroundColor = UIColor.black.cgColor
        layer.contentsScale = UIScreen.main.nativeScale
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(m, "wid", MPV_FORMAT_INT64, &wid)
        for (k, v) in [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox"),
                       ("video-rotate", "no"), ("keep-open", "yes"), ("subs-fallback", "yes"), ("config", "no"),
                       ("sub-scale-with-window", "yes"), ("audio-display", "no"),
                       // For a video played from a computer: a modest read-ahead (a phone's memory), and pick the
                       // stream back up if the connection blips.
                       ("demuxer-max-bytes", "64MiB"), ("demuxer-max-back-bytes", "24MiB"),
                       ("stream-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_delay_max=4")] {
            mpv_set_option_string(m, k, v)
        }
        mpv_request_log_messages(m, "no")
        guard mpv_initialize(m) >= 0 else { mpv_terminate_destroy(m); return nil }
        mpv_observe_property(m, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(m, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(m, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(m, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(m, 0, "aid", MPV_FORMAT_STRING)
        mpv_observe_property(m, 0, "sid", MPV_FORMAT_STRING)
        mpv_set_wakeup_callback(m, { ctx in
            Unmanaged<MPVCore>.fromOpaque(ctx!).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func command(_ args: [String]) {
        guard let mpv else { return }
        var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        mpv_command(mpv, &c)
        for p in c { free(UnsafeMutablePointer(mutating: p)) }
    }

    func set(_ name: String, _ value: String) { if let mpv { mpv_set_property_string(mpv, name, value) } }

    func double(_ name: String) -> Double? {
        guard let mpv else { return nil }
        var d = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &d) >= 0 ? d : nil
    }

    private func readEvents() {
        queue.async { [weak self] in
            while let self, let mpv = self.mpv, let e = mpv_wait_event(mpv, 0)?.pointee, e.event_id != MPV_EVENT_NONE {
                var out: Event?
                switch e.event_id {
                case MPV_EVENT_FILE_LOADED: out = .fileLoaded
                case MPV_EVENT_END_FILE:
                    let end = e.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    out = .ended(eof: end.reason == MPV_END_FILE_REASON_EOF)
                case MPV_EVENT_PROPERTY_CHANGE:
                    let p = e.data.assumingMemoryBound(to: mpv_event_property.self).pointee
                    let name = String(cString: p.name)
                    switch p.format {
                    case MPV_FORMAT_DOUBLE: out = .double(name, p.data?.assumingMemoryBound(to: Double.self).pointee)
                    case MPV_FORMAT_FLAG: out = .flag(name, (p.data?.assumingMemoryBound(to: Int32.self).pointee ?? 0) != 0)
                    case MPV_FORMAT_STRING:
                        out = .string(name, p.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee.map { String(cString: $0) })
                    default: if name == "time-pos" || name == "duration" { out = .double(name, nil) }
                    }
                default: break
                }
                if let out { DispatchQueue.main.async { self.onEvent?(out) } }
            }
        }
    }

    /// Stops playback and frees the player (off the main thread: it waits for mpv to wind down).
    func destroy() {
        onEvent = nil
        queue.async { [self] in
            guard let m = mpv else { return }
            mpv_set_wakeup_callback(m, nil, nil)
            mpv = nil
            mpv_terminate_destroy(m)
        }
    }
}

/// What's playing, for the player screen.
@MainActor @Observable
final class PlayerModel {
    private(set) var item: Item?
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var paused = false
    private(set) var loading = false
    private(set) var aid: Int?
    private(set) var sid: Int?
    private(set) var upNext: Item?
    private(set) var failed = false
    @ObservationIgnored weak var lib: Library?
    @ObservationIgnored private(set) var core: MPVCore?
    @ObservationIgnored private var finishedID: String?
    @ObservationIgnored private var lastSaved = 0.0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    var isActive: Bool { item != nil }

    func play(_ it: Item, fromStart: Bool) {
        if core == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            guard let c = MPVCore() else { lib?.showToast("Couldn’t start the player"); return }
            core = c
            c.onEvent = { [weak self] e in self?.handle(e) }
            let nc = NotificationCenter.default
            // Leaving the app: pause and drop the video output, or it comes back black.
            observers = [
                nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.core?.set("pause", "yes"); self?.core?.set("vid", "no"); self?.save(final: true) }
                },
                nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.core?.set("vid", "auto") }
                },
            ]
        } else {
            save(final: true)
        }
        item = it
        finishedID = nil
        upNext = nil
        failed = false
        loading = true
        position = fromStart ? 0 : (it.progress < 0.92 ? it.resume : 0)
        duration = it.probe.duration
        lastSaved = position
        core?.set("start", position > 1 ? String(format: "%.2f", position) : "none")
        core?.set("pause", "no")
        guard let source = it.away == nil ? it.url.path : StreamProxy.shared.address(for: it) else { loading = false; failed = true; return }
        core?.command(["loadfile", source, "replace"])
    }

    func togglePause() { core?.set("pause", paused ? "no" : "yes") }

    func seek(to t: Double) {
        position = max(0, min(duration, t))
        core?.command(["seek", String(format: "%.2f", position), "absolute"])
    }

    func seek(by s: Double) { seek(to: position + s) }

    /// The viewer's own pick: plays it now and remembers it for every file with the same track layout.
    func choose(audio: Track?, sub: Track?, subOff: Bool) {
        guard let item, let lib else { return }
        lib.setTrackRule(item, audio: audio, sub: sub, subOff: subOff)
        apply(lib.trackChoice(item), for: item)
    }

    private func apply(_ c: TrackChoice, for item: Item) {
        let r = c.resolved(for: item)
        core?.set("aid", r.audio.map { String($0.n) } ?? "auto")
        core?.set("sid", r.sub.map { String($0.n) } ?? "no")
    }

    private func handle(_ e: MPVCore.Event) {
        switch e {
        case .fileLoaded:
            loading = false
            core?.set("start", "none")
            if let item, let lib { apply(lib.trackChoice(item), for: item) }
        case .ended(let eof):
            if eof { finished() } else if loading { loading = false; failed = true }
        case .double("time-pos", let t?):
            guard !loading, let item else { return }
            position = t
            if abs(t - lastSaved) >= 5 { save(final: false) }
            if duration > 0, t / duration >= 0.92, lib?.item(item.id)?.watched == false { lib?.setWatched([item], true) }
            if item.kind == .episode, duration > 0, duration - t < 20 { upNext = lib?.episode(after: item) } else { upNext = nil }
        case .double("duration", let d?): if d > 0 { duration = d }
        case .flag("pause", let p): paused = p
        case .flag("eof-reached", true): finished()
        case .string("aid", let v): aid = v.flatMap(Int.init)
        case .string("sid", let v): sid = v.flatMap(Int.init)
        default: break
        }
    }

    private func save(final: Bool) {
        guard let item, !loading else { return }
        lastSaved = position
        lib?.setResume(item.id, duration > 0 && position / duration >= 0.92 ? 0 : position, final: final)
    }

    private func finished() {
        guard let cur = item, finishedID != cur.id else { return }
        finishedID = cur.id
        lib?.setWatched([cur], true)
        lib?.setResume(cur.id, 0, final: true)
        let auto = UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true
        if auto, cur.kind == .episode, let next = lib?.episode(after: cur) { lib?.play(next) } else { close(saving: false) }
    }

    func close(saving: Bool = true) {
        if saving { save(final: true) }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        core?.destroy()
        core = nil
        item = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// The video itself.
struct MPVSurface: UIViewRepresentable {
    let core: MPVCore

    final class Surface: UIView {
        var video: CALayer? { didSet { oldValue?.removeFromSuperlayer(); if let video { layer.addSublayer(video) } } }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        v.backgroundColor = .black
        v.video = core.layer
        return v
    }

    func updateUIView(_ v: Surface, context: Context) { if v.video !== core.layer { v.video = core.layer } }
}

/// Reads a video's length, picture and tracks with a windowless mpv (for files that didn't come from another Minicine).
enum MPVProbe {
    private static let queue = DispatchQueue(label: "minicine.probe", qos: .utility)

    static func probe(_ url: URL) async -> Probe? {
        await withCheckedContinuation { c in queue.async { c.resume(returning: run(url)) } }
    }

    private static func string(_ m: OpaquePointer, _ name: String) -> String? {
        guard let c = mpv_get_property_string(m, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private static func run(_ url: URL) -> Probe? {
        guard let m = mpv_create() else { return nil }
        defer { mpv_terminate_destroy(m) }
        for (k, v) in [("vo", "null"), ("ao", "null"), ("pause", "yes"), ("aid", "no"), ("sid", "no"), ("hwdec", "no"),
                       ("config", "no"), ("audio-display", "no")] { mpv_set_option_string(m, k, v) }
        mpv_request_log_messages(m, "no")
        guard mpv_initialize(m) >= 0 else { return nil }
        var args: [UnsafePointer<CChar>?] = ["loadfile", url.path].map { UnsafePointer(strdup($0)) } + [nil]
        mpv_command(m, &args)
        for p in args { free(UnsafeMutablePointer(mutating: p)) }
        var loaded: Date?
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            let id = mpv_wait_event(m, 0.2)?.pointee.event_id
            if id == MPV_EVENT_FILE_LOADED { loaded = Date() }
            if id == MPV_EVENT_END_FILE || id == MPV_EVENT_SHUTDOWN { break }
            // The pixel format (bit depth, HDR) is known once the first frame is decoded: wait briefly for it.
            if let l = loaded, string(m, "video-params/pixelformat") != nil || Date().timeIntervalSince(l) > 1.5 { break }
        }
        guard loaded != nil, let json = string(m, "track-list"),
              let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        func s(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "" }
        guard let v = list.first(where: { s($0, "type") == "video" && $0["albumart"] as? Bool != true && $0["image"] as? Bool != true }) else { return nil }
        var tracks: [Track] = []
        for (type, name) in [("audio", "audio"), ("sub", "sub")] {
            for (i, t) in list.filter({ s($0, "type") == type }).enumerated() {
                tracks.append(Track(type: name, n: t["id"] as? Int ?? i + 1, lang: s(t, "lang"), title: s(t, "title").trimmed, codec: s(t, "codec"),
                                    channels: t["demux-channel-count"] as? Int ?? 0, isDefault: t["default"] as? Bool ?? false,
                                    forced: t["forced"] as? Bool ?? false))
            }
        }
        let audio = tracks.filter { $0.type == "audio" }
        var langs: [String] = []
        for a in audio where !a.lang.isEmpty && !langs.contains(a.lang) { langs.append(a.lang) }
        let pix = string(m, "video-params/pixelformat") ?? ""
        let gamma = string(m, "video-params/gamma") ?? ""
        var duration = 0.0
        mpv_get_property(m, "duration", MPV_FORMAT_DOUBLE, &duration)
        return Probe(duration: duration, width: v["demux-w"] as? Int ?? 0, height: v["demux-h"] as? Int ?? 0, codec: s(v, "codec"),
                     bitDepth: pix.contains("12") ? 12 : pix.contains("10") ? 10 : 8,
                     hdr: v["dolby-vision-profile"] != nil ? "DV" : gamma == "pq" ? "HDR10" : gamma == "hlg" ? "HLG" : "",
                     channels: audio.map(\.channels).max() ?? 0, audioLangs: langs, subs: tracks.count - audio.count, tracks: tracks)
    }
}
