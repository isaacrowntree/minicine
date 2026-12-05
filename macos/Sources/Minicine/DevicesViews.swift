import SwiftUI

// Your other devices: pairing, sending a title to one, bringing one back, and the progress of both.

/// "Send to iPhone…" in a title's or episode's right-click menu (one entry per paired device).
struct SendToDeviceMenu: View {
    let items: [Item]
    let title: String
    private var devices: Devices { .shared }
    var body: some View {
        ForEach(devices.peers) { p in
            Button(devices.isNearby(p) ? "Send to \(p.name)…" : "Send to \(p.name) (not nearby)") {
                devices.ask(sending: items, title: title, to: p)
            }
            .disabled(!devices.isNearby(p))
        }
    }
}

/// One transfer, in the stack at the bottom of the window.
struct TransferBar: View {
    let job: TransferJob
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.state == .finished ? "checkmark.circle.fill" : job.incoming ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(job.state == .finished ? Color.green : job.state == .running ? Color.accent : Color.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(job.summary).font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(2)
                if job.state == .running { ProgressView(value: job.fraction).tint(Color.accent).frame(width: 340) }
            }
            Button { Devices.shared.dismiss(job) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(Color.dim) }
                .buttonStyle(.plain).help(job.state == .running ? "Stop (it carries on from here next time)" : "Dismiss")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minWidth: 420, alignment: .leading)
        .glass(in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
    }
}

/// Settings → Your devices.
struct DevicesSettings: View {
    @Environment(Library.self) private var lib
    @AppStorage("receiveRoot") private var receiveRoot = ""
    @State private var pairing = false
    @State private var browsing: Peer?
    private var devices: Devices { .shared }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { devices.enabled }, set: { devices.enabled = $0 })) {
                Text("Share videos with my devices")
                Text("Copy or move films and shows between this Mac and Minicine on your phone, directly over Wi-Fi. It works with no internet, and only devices you've paired can connect.")
            }
            ForEach(devices.peers) { p in
                HStack {
                    Label(p.name, systemImage: p.symbol)
                    Spacer()
                    Text(devices.isNearby(p) ? "Nearby" : "Not nearby").font(.caption).foregroundStyle(devices.isNearby(p) ? Color.green : .secondary)
                    Button("Browse…") { browsing = p }.disabled(!devices.isNearby(p))
                    Button { devices.forget(p) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless).help("Forget this device")
                }
            }
            HStack {
                Button("Pair a Device…", systemImage: "plus") { pairing = true }
                Spacer()
                if let p = devices.problem { Text(p).font(.callout).foregroundStyle(.red) }
            }
            if lib.roots.count > 1 && !devices.peers.isEmpty {
                Picker("Save received videos in", selection: Binding(get: { lib.receiveRoot?.path ?? "" }, set: { receiveRoot = $0 })) {
                    ForEach(lib.roots, id: \.path) { Text($0.lastPathComponent).tag($0.path) }
                }
            }
        } header: {
            Text("Your devices")
        } footer: {
            if !devices.peers.isEmpty { Text("To send something, right-click it and choose Send. Keep Minicine open on the phone while it transfers.") }
        }
        .sheet(isPresented: $pairing) { PairingSheet().preferredColorScheme(.dark) }
        .sheet(item: $browsing) { p in RemoteLibrarySheet(peer: p).preferredColorScheme(.dark) }
    }
}

/// Shows a code for the phone to scan, or takes one the phone is showing.
struct PairingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var joining = false
    @State private var error: String?
    @State private var known = Devices.shared.peers.count
    private var devices: Devices { .shared }

    var body: some View {
        VStack(spacing: 16) {
            Text("Pair a Device").font(.title2.weight(.semibold))
            Text("Open Minicine on your phone, go to Devices, tap Pair, and scan this code. Both devices need Wi-Fi turned on; they don't need to be on a network.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = devices.pairingCode {
                if let cg = QR.image("minicine-pair:" + code) {
                    Image(decorative: cg, scale: 1).interpolation(.none).resizable().frame(width: 200, height: 200)
                        .padding(10).background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                }
                Text(Wire.pretty(code)).font(.system(size: 20, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("Or type it on the phone. The code works once, for five minutes.").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                TextField("Code", text: $typed, prompt: Text("Or enter the code your phone is showing")).textFieldStyle(.roundedBorder).onSubmit(join)
                Button("Pair", action: join).disabled(joining || Wire.normalize(typed) == nil)
                if joining { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { devices.startPairing() }
        .onDisappear { devices.stopPairing() }
        .onChange(of: devices.peers.count) { _, n in if n > known { dismiss() } }
    }

    private func join() {
        guard !joining else { return }
        joining = true; error = nil
        Task {
            do { _ = try await devices.join(code: typed); dismiss() }
            catch let e { error = e.localizedDescription }
            joining = false
        }
    }
}

/// What's on a paired device, to copy or move here.
struct RemoteLibrarySheet: View {
    let peer: Peer
    @Environment(\.dismiss) private var dismiss
    @State private var titles: [RemoteTitle]?
    @State private var error: String?
    private var devices: Devices { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("On \(peer.name)", systemImage: peer.symbol).font(.title2.weight(.semibold))
                Spacer()
                if let f = devices.free[peer.id] { Text("\(Bytes.text(f)) free").foregroundStyle(.secondary) }
            }
            if let error { Text(error).foregroundStyle(.red) }
            else if let titles {
                if titles.isEmpty { Text("Nothing on it yet. Right-click a title on this Mac and choose Send.").foregroundStyle(.secondary) }
                List(titles) { t in
                    if let eps = t.episodes, eps.count > 1 {
                        DisclosureGroup {
                            ForEach(eps) { e in
                                row(e.name.map { "\(e.label) · \($0)" } ?? e.label, e.size, watched: e.watched) {
                                    devices.ask(fetching: [e.id], title: "\(t.title) \(e.label)", size: e.size, from: peer); dismiss()
                                }
                            }
                        } label: { row("\(t.title) (\(eps.count) episodes)", t.size, watched: t.watched) { get(t) } }
                    } else {
                        row(t.year.map { "\(t.title) (\($0))" } ?? t.title, t.size, watched: t.watched) { get(t) }
                    }
                }
                .scrollContentBackground(.hidden)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .task {
            do { titles = try await devices.library(of: peer) } catch let e { error = e.localizedDescription }
        }
    }

    private func get(_ t: RemoteTitle) {
        devices.ask(fetching: t.ids, title: t.title, size: t.size, from: peer)
        dismiss()
    }

    private func row(_ name: String, _ size: Int64, watched: Bool, get: @escaping () -> Void) -> some View {
        HStack {
            Text(name).lineLimit(1)
            if watched { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).help("Watched") }
            Spacer()
            Text(Bytes.text(size)).foregroundStyle(.secondary).monospacedDigit()
            Button("Bring Here…", action: get)
        }
    }
}
