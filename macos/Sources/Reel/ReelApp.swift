import SwiftUI

@main
struct ReelApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var lib = Shared.library

    init() {
        Diagnostics.dumpTracksIfAsked()
        DetailRenderer.runIfAsked()
        DetailRenderer.renderHomeIfAsked()
        DetailRenderer.renderOnboardingIfAsked()
        Demo.startIfAsked()
        CastTest.runIfAsked()
        Driver.runIfAsked()
    }

    var body: some Scene {
        Window("Reel", id: "main") {
            ContentView()
                .environment(lib)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1000, minHeight: 640)
                .onOpenURL { Links.handle($0) }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1500, height: 940)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Reel") { About.show() }
            }
            CommandGroup(after: .newItem) {
                Button("Add Folders…") { lib.addFolders(FolderPanel.pick()) }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Rescan Library") { Task { await lib.scan() } }.keyboardShortcut("r")
            }
        }

        Settings {
            SettingsView().environment(lib).preferredColorScheme(.dark)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { MainActor.assumeIsolated { Casting.shared.stopForQuit() } }
}

struct SettingsView: View {
    @Environment(Library.self) private var lib
    @AppStorage("autoplayNext") private var autoplayNext = true
    @AppStorage(TrailerSettings.bannerKey) private var bannerTrailers = true

    var body: some View {
        Form {
            Section {
                if lib.roots.isEmpty {
                    Text("No folders yet. Add the folders where your films and shows are.").foregroundStyle(.secondary)
                }
                ForEach(lib.roots, id: \.self) { url in FolderRow(url: url) }
                Button("Add Folders…", systemImage: "plus") { lib.addFolders(FolderPanel.pick()) }
            } header: {
                Text("Folders Reel watches")
            } footer: {
                Text("Reel looks inside subfolders too. Removing a folder from Reel doesn't delete anything.")
            }
            TVSettings()
            Section("Playback") {
                Toggle("Play the next episode automatically", isOn: $autoplayNext)
                Toggle(isOn: $bannerTrailers) {
                    Text("Play trailers automatically")
                    Text("Muted, after a few seconds on the banner or a title's page. Trailers stream from YouTube when shown.")
                }
                LabeledContent("Remembered track patterns") {
                    HStack {
                        Text("\(lib.rulesByPattern.count)")
                        Button("Forget All") { lib.forgetTrackRules() }.disabled(lib.rulesByPattern.isEmpty && lib.rulesByShow.isEmpty)
                    }
                }
            }
            Section {
                Text("Anime defaults to Japanese audio with full English subtitles. Change the tracks on any title (or in IINA while it plays) and Reel uses that choice for every file with the same track pattern. Artwork comes from Cinemeta (titles only are looked up).")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 720)
    }
}

/// One watched folder: name, path, how many videos it holds, and change / show / remove.
struct FolderRow: View {
    let url: URL
    @Environment(Library.self) private var lib
    var body: some View {
        let exists = FileManager.default.fileExists(atPath: url.path)
        HStack(spacing: 10) {
            Image(systemName: exists ? "folder.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(exists ? Color.accent : Color.yellow)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).fontWeight(.medium)
                Text(url.path.replacingOccurrences(of: Paths.home.path, with: "~")).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(exists ? "\(lib.videoCount(in: url)) videos" : "Not found").font(.caption).foregroundStyle(.secondary)
            Menu {
                Button("Change…") { if let new = FolderPanel.pick(multiple: false).first { lib.replaceFolder(url, with: new) } }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(!exists)
                Divider()
                Button("Remove from Reel", role: .destructive) { lib.removeFolder(url) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More")
            Button { lib.removeFolder(url) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless).help("Remove from Reel")
        }
    }
}

@MainActor enum FolderPanel {
    static func pick(multiple: Bool = true) -> [URL] {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = multiple
        p.prompt = "Choose"
        p.message = multiple ? "Choose the folders where your videos are. Reel looks inside subfolders too." : "Choose a folder"
        return p.runModal() == .OK ? p.urls : []
    }
}

/// About panel: author, Zack Design and the source.
enum About {
    static func show() {
        let credits = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        func text(_ s: String) { credits.append(NSAttributedString(string: s, attributes: body)) }
        func link(_ s: String, _ url: String) {
            var a = body; a[.link] = URL(string: url); a[.foregroundColor] = NSColor.linkColor
            credits.append(NSAttributedString(string: s, attributes: a))
        }
        text("By Isaac Rowntree at ")
        link("Zack Design", "https://zackdesign.biz")
        text("\n")
        link("Source on GitHub", "https://github.com/isaacrowntree/reel")
        text("  ·  ")
        link("Report a problem", "https://github.com/isaacrowntree/reel/issues")
        let centred = NSMutableParagraphStyle(); centred.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }
}

/// TVs for Play on TV: the ones found, plus addresses added by hand (for networks or VPNs that block discovery).
struct TVSettings: View {
    @State private var entry = ""
    private var casting: Casting { .shared }
    var body: some View {
        Section {
            if casting.devices.isEmpty {
                Text(casting.searching ? "Looking for TVs…" : "No TVs found yet.").foregroundStyle(.secondary)
            }
            ForEach(casting.devices) { tv in
                LabeledContent {
                    Text(URL(string: tv.location)?.host() ?? "").foregroundStyle(.secondary)
                } label: { Label(tv.name, systemImage: "tv") }
            }
            ForEach(casting.addresses, id: \.self) { a in
                HStack {
                    Label(a, systemImage: "network").foregroundStyle(.secondary)
                    Spacer()
                    Button { casting.addresses.removeAll { $0 == a } } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless).help("Forget this address")
                }
            }
            HStack {
                TextField("TV address", text: $entry, prompt: Text("TV address, e.g. 192.168.1.20"))
                    .labelsHidden().textFieldStyle(.roundedBorder).onSubmit(add)
                Button("Add", action: add).disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Look Again") { casting.search(force: true) }
            }
        } header: {
            Text("TVs")
        } footer: {
            Text(Casting.go2tv == nil
                 ? "Play on TV uses go2tv, a free app: brew install --cask go2tv"
                 : "Play on TV sends videos with go2tv over DLNA. If a TV isn't found (some VPNs block it), add its address.")
        }
        .onAppear { casting.search() }
    }

    private func add() {
        let a = entry.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !casting.addresses.contains(a) else { return }
        casting.addresses.append(a)
        entry = ""
    }
}
