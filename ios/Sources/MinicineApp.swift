import SwiftUI

extension Color {
    static let bg = Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255)
    static let panel = Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255)
    static let accent = Color(red: 232 / 255, green: 180 / 255, blue: 76 / 255)
    static let dim = Color(red: 154 / 255, green: 154 / 255, blue: 163 / 255)
}

@main
struct MinicineApp: App {
    @State private var lib = Library()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(lib)
                .preferredColorScheme(.dark)
                .tint(.accent)
                .task { await debugHooks() }
                .onChange(of: phase) { _, p in
                    guard p == .active, Paths.scratch == nil else { return }
                    Devices.shared.restart()            // listeners don't survive the background
                    StreamProxy.shared.start()
                    Task { await lib.scan() }           // pick up anything added with the Files app
                }
        }
    }
}

extension MinicineApp {
    /// Simulator testing (debug builds only): MINICINE_PAIR=<code> pairs at launch, MINICINE_PLAY=<part of a title> plays it.
    func debugHooks() async {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let port = env["MINICINE_DRIVER"].flatMap(UInt16.init) { Driver.start(port: port, lib: lib) }
        if let code = env["MINICINE_PAIR"] { _ = try? await Devices.shared.join(code: code) }
        if let want = env["MINICINE_PLAY"]?.lowercased() {
            for _ in 0..<40 where !lib.loaded { try? await Task.sleep(for: .milliseconds(250)) }
            if let t = lib.titles.first(where: { $0.title.lowercased().contains(want) }) { lib.play(t.item) }
        }
        #endif
    }
}

struct RootView: View {
    @Environment(Library.self) private var lib
    private var devices: Devices { .shared }

    var body: some View {
        @Bindable var nav = Nav.shared
        TabView(selection: $nav.tab) {
            Tab("Library", systemImage: "film.stack", value: 0) { HomeView(showDevices: { nav.tab = 1 }) }
            Tab("Devices", systemImage: "laptopcomputer.and.iphone", value: 1) { DevicesView() }
                .badge(devices.jobs.filter { $0.state == .running }.count)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let t = lib.toast {
                    Text(t).font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
                        .glass(in: Capsule()).transition(.move(edge: .bottom).combined(with: .opacity))
                }
                ForEach(devices.jobs) { TransferBar(job: $0).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(.horizontal, 12).padding(.bottom, 58)
            .animation(.spring(duration: 0.35), value: devices.jobs.count)
            .animation(.spring(duration: 0.35), value: lib.toast)
        }
        .modifier(TransferQuestion())
        .sensoryFeedback(.success, trigger: devices.jobs.filter { $0.state == .finished }.count)
        .sensoryFeedback(.error, trigger: devices.jobs.filter { $0.state != .running && $0.state != .finished }.count)
        .fullScreenCover(isPresented: Binding(get: { lib.player.isActive }, set: { if !$0 { lib.player.close() } })) {
            PlayerScreen().environment(lib)
        }
        // The screen stays on while something is playing or transferring (a locked phone stops both).
        .onChange(of: devices.busy || lib.player.isActive, initial: true) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
    }
}

/// One transfer, above the tab bar.
struct TransferBar: View {
    let job: TransferJob
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.state == .finished ? "checkmark.circle.fill" : job.incoming ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.title2)
                .foregroundStyle(job.state == .finished ? Color.green : job.state == .running ? Color.accent : Color.yellow)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(job.summary).font(.caption).foregroundStyle(Color.dim).lineLimit(3)
                if job.state == .running { ProgressView(value: job.fraction).tint(.accent) }
            }
            Spacer(minLength: 0)
            Button { Devices.shared.dismiss(job) } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Color.dim) }
                .accessibilityLabel(job.state == .running ? "Stop" : "Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glass(in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.1)))
    }
}
