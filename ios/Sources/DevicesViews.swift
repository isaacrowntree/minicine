import SwiftUI
import VisionKit

/// Your other devices: pair one, see what's on it, bring something over.
struct DevicesView: View {
    @Environment(Library.self) private var lib
    @State private var pairing = false
    private var devices: Devices { .shared }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if devices.peers.isEmpty {
                        Text("Pair this phone with Minicine on your computer to copy or move films and shows between them. It’s direct, over Wi-Fi, and works with no internet: on a plane, the two just need Wi-Fi switched on.")
                            .font(.callout).foregroundStyle(Color.dim)
                    }
                    ForEach(devices.peers) { p in
                        NavigationLink { RemoteLibraryView(peer: p) } label: {
                            HStack {
                                Label(p.name, systemImage: p.symbol)
                                Spacer()
                                Text(devices.isNearby(p) ? "Nearby" : "Not nearby").font(.caption).foregroundStyle(devices.isNearby(p) ? Color.green : Color.dim)
                            }
                        }
                        .swipeActions { Button("Forget", role: .destructive) { devices.forget(p) } }
                    }
                    Button("Pair a Device", systemImage: "plus") { pairing = true }
                } header: { Text("Paired devices") } footer: {
                    if !devices.peers.isEmpty { Text("Keep Minicine open on both while something transfers. If it’s interrupted, start it again and it carries on from where it stopped.") }
                }
                if devices.peers.contains(where: { $0.platform == "mac" }) {
                    Section {
                        Toggle("Show My Mac’s Library", isOn: Binding(get: { Remote.shared.enabled }, set: { Remote.shared.enabled = $0 }))
                    } footer: {
                        Text(Remote.shared.showing.isEmpty
                             ? "When your Mac is nearby with Minicine open, everything on it appears in your library here and plays over Wi-Fi, without copying. Keep anything for later with Keep."
                             : "Showing \(Remote.shared.showing.map(\.name).joined(separator: " and ")). It plays over Wi-Fi without copying, and your Mac stays awake while you watch.")
                    }
                }
                Section("This \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")") {
                    LabeledContent("Videos", value: "\(lib.items.count) · \(Bytes.text(lib.usedSpace))")
                    LabeledContent("Free space", value: Bytes.text(Bytes.free(at: Paths.documents)))
                }
            }
            .navigationTitle("Devices")
            .sheet(isPresented: $pairing) { PairingView() }
        }
    }
}

/// Scan (or type) the code the computer shows; or show one for another device.
struct PairingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var joining = false
    @State private var error: String?
    @State private var showing = false
    @State private var known = Devices.shared.peers.count
    private var devices: Devices { .shared }
    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if showing, let code = devices.pairingCode {
                        Text("On the other device, choose Pair and scan or type this code.").multilineTextAlignment(.center).foregroundStyle(Color.dim)
                        if let cg = QR.image("minicine-pair:" + code) {
                            Image(decorative: cg, scale: 1).interpolation(.none).resizable().frame(width: 220, height: 220)
                                .padding(10).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        }
                        Text(Wire.pretty(code)).font(.system(.title3, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    } else {
                        Text("On your Mac, open Minicine → Settings → Your devices → Pair a Device. Then scan the code it shows.")
                            .multilineTextAlignment(.center).foregroundStyle(Color.dim)
                        if canScan && !joining {
                            CodeScanner { text in if Wire.normalize(text) != nil { typed = text; join() } }
                                .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        TextField("Or type the code", text: $typed)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.system(.body, design: .monospaced))
                            .padding(12).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10)).onSubmit(join)
                        Button(action: join) {
                            HStack { if joining { ProgressView().tint(.black) }; Text(joining ? "Looking for it…" : "Pair") }.frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(joining || Wire.normalize(typed) == nil)
                    }
                    if let error { Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center) }
                    Button(showing ? "Scan a Code Instead" : "Show a Code Instead") {
                        showing.toggle()
                        if showing { devices.startPairing() } else { devices.stopPairing() }
                    }
                    .font(.subheadline)
                }
                .padding(20)
            }
            .navigationTitle("Pair a Device").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .onDisappear { devices.stopPairing() }
            .onChange(of: devices.peers.count) { _, n in if n > known { dismiss() } }
        }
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

/// The camera, reading QR codes.
struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(_ f: @escaping (String) -> Void) { found = f }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in addedItems { if let s = b.payloadStringValue { found(s) } }
        }
    }
}

/// What's on a paired device, to copy or move here.
struct RemoteLibraryView: View {
    let peer: Peer
    @State private var titles: [RemoteTitle]?
    @State private var error: String?
    private var devices: Devices { .shared }

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(Color.dim); Button("Try Again") { Task { await load() } } }
            } else if let titles {
                if titles.isEmpty { Text("Nothing in its library yet.").foregroundStyle(Color.dim) }
                ForEach(titles) { t in
                    if let eps = t.episodes, eps.count > 1 {
                        DisclosureGroup {
                            ForEach(eps) { e in
                                row(e.name.map { "\(e.label) · \($0)" } ?? e.label, e.size, e.watched) {
                                    devices.ask(fetching: [e.id], title: "\(t.title) \(e.label)", size: e.size, from: peer)
                                }
                            }
                        } label: { row(t.title, t.size, t.watched, detail: "\(eps.count) episodes") { devices.ask(fetching: t.ids, title: t.title, size: t.size, from: peer) } }
                    } else {
                        row(t.title, t.size, t.watched, detail: t.year.map(String.init)) { devices.ask(fetching: t.ids, title: t.title, size: t.size, from: peer) }
                    }
                }
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle(peer.name).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            Text("This device has \(Bytes.text(Bytes.free(at: Paths.documents))) free").font(.caption).foregroundStyle(Color.dim).padding(.vertical, 4)
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do { titles = try await devices.library(of: peer) } catch let e { error = e.localizedDescription }
    }

    private func row(_ name: String, _ size: Int64, _ watched: Bool, detail: String? = nil, get: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(2)
                Text([detail, Bytes.text(size), watched ? "Watched" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.dim)
            }
            Spacer()
            Button("Get", action: get).buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}
