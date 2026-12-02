import SwiftUI

@main
struct ReelApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var lib = Shared.library

    init() {
        Diagnostics.dumpTracksIfAsked()
        DetailRenderer.runIfAsked()
        DetailRenderer.renderHomeIfAsked()
        Demo.startIfAsked()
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
            CommandGroup(after: .newItem) {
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
}

struct SettingsView: View {
    @Environment(Library.self) private var lib
    @State private var selection: URL?
    @AppStorage("autoplayNext") private var autoplayNext = true

    var body: some View {
        Form {
            Section("Folders Reel watches") {
                List(lib.roots, id: \.self, selection: $selection) { url in
                    Label(url.path.replacingOccurrences(of: Paths.home.path, with: "~"), systemImage: "folder")
                }
                .frame(minHeight: 120)
                HStack {
                    Button("Add Folder…") { addFolder() }
                    Button("Remove") { if let s = selection { lib.roots.removeAll { $0 == s }; selection = nil } }
                        .disabled(selection == nil || lib.roots.count <= 1)
                }
            }
            Section("Playback") {
                Toggle("Play the next episode automatically", isOn: $autoplayNext)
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
        .frame(width: 520, height: 500)
    }

    private func addFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        if p.runModal() == .OK {
            for u in p.urls where !lib.roots.contains(u) { lib.roots.append(u) }
        }
    }
}
