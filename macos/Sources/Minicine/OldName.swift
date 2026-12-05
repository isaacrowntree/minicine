import Foundation

/// Minicine was called Reel until December 2026. The first start after the rename moves Reel's data folder
/// (`~/Library/Application Support/Reel`: cache, state, artwork, paired devices) to Minicine's and copies Reel's
/// settings (folders, TVs, switches) into Minicine's defaults. Never with MINICINE_DATA (tests use scratch data).
enum OldName {
    static let migrate: Void = {
        guard ProcessInfo.processInfo.environment["MINICINE_DATA"] == nil else { return }
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let old = support.appending(path: "Reel"), new = support.appending(path: "Minicine")
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            do {
                try fm.moveItem(at: old, to: new)
                // a socket's path inside the folder is stale after the move
                for s in ["mpv.sock", "reel-control.sock"] { try? fm.removeItem(at: new.appending(path: s)) }
            } catch { NSLog("Minicine: couldn't move Reel's data: \(error)") }
        }
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "migratedFromReel") == nil else { return }
        let mine = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        for (k, v) in defaults.persistentDomain(forName: "com.isaacrowntree.reel") ?? [:] where mine[k] == nil {
            defaults.set(v, forKey: k)
        }
        defaults.set(true, forKey: "migratedFromReel")
    }()
}
