import SwiftUI

@main
struct ReelApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var lib = Library()

    var body: some Scene {
        Window("Reel", id: "main") {
            ContentView()
                .environment(lib)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1000, minHeight: 640)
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
            Section {
                Text("Artwork and descriptions come from Cinemeta (free, no account). Only titles are looked up, never files. Playback opens in IINA.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 360)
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
