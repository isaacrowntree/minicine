import AppIntents
import SwiftUI

/// The one library the window, Siri/Shortcuts and minicine:// links all share.
@MainActor enum Shared {
    static let library: Library = { OldName.migrate; return Library() }()

    /// Waits for the first scan (an intent can launch the app cold).
    static func ready() async -> Library {
        for _ in 0..<100 where !library.loaded { try? await Task.sleep(for: .milliseconds(100)) }
        return library
    }
}

func normalizeTitle(_ s: String) -> String { Item.normalize(s) }

/// Things outside the window (Siri, links) ask the window to do.
enum AppCommand {
    static let note = Notification.Name("minicine.command")
    case search(String)
    case open(String)   // title id

    @MainActor func send() { NotificationCenter.default.post(name: AppCommand.note, object: self) }
}

extension Library {
    /// Best match for a spoken or typed title: exact, then starts-with, then contains, then most shared words.
    func findTitle(_ text: String) -> Title? {
        let q = Item.normalize(text)
        guard !q.isEmpty else { return nil }
        func names(_ t: Title) -> [String] { [t.displayTitle, t.title].map(Item.normalize) }
        if let t = titles.first(where: { names($0).contains(q) }) { return t }
        if let t = titles.first(where: { names($0).contains { $0.hasPrefix(q) } }) { return t }
        if let t = titles.first(where: { names($0).contains { $0.contains(q) } }) { return t }
        let words = Set(q.split(separator: " "))
        func shared(_ t: Title) -> Int { names(t).map { Set($0.split(separator: " ")).intersection(words).count }.max() ?? 0 }
        let scored: [(Title, Int)] = titles.map { ($0, shared($0)) }
        // At least half the words said must match: "no such film" isn't "English Film".
        return scored.filter { $0.1 > 0 && $0.1 * 2 >= words.count }.max { $0.1 < $1.1 }?.0
    }

    /// What "continue watching" means: the most recently played thing that isn't finished.
    var continueTitle: Title? {
        titles.filter { $0.item.inProgress || ($0.type == .show && $0.played != nil && !$0.item.watched) }
            .max { ($0.played ?? .distantPast) < ($1.played ?? .distantPast) }
    }
}

// MARK: - Entities

struct TitleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Title"
    static let defaultQuery = TitleQuery()
    let id: String
    let name: String
    let detail: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(detail)") }

    @MainActor init(_ t: Title) {
        id = t.id
        name = t.displayTitle
        detail = t.type == .show ? "\(t.episodes.count) episodes" : [t.displayYear.map(String.init), formatDuration(t.item.probe.duration)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct TitleQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [TitleEntity] {
        await MainActor.run { Shared.library.titles.filter { identifiers.contains($0.id) }.map(TitleEntity.init) }
    }
    func entities(matching string: String) async throws -> [TitleEntity] {
        let lib = await Shared.ready()
        return await MainActor.run {
            let q = normalizeTitle(string)
            let hits = lib.titles.filter { normalizeTitle($0.displayTitle + " " + $0.title).contains(q) }
            return (hits.isEmpty ? lib.findTitle(string).map { [$0] } ?? [] : hits).map(TitleEntity.init)
        }
    }
    func suggestedEntities() async throws -> [TitleEntity] {
        let lib = await Shared.ready()
        return await MainActor.run {
            lib.titles.sorted { ($0.played ?? $0.added) > ($1.played ?? $1.added) }.prefix(30).map(TitleEntity.init)
        }
    }
}

// MARK: - Intents

struct PlayTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Play"
    static let description = IntentDescription("Plays a film, or a show's next episode, in IINA.")
    @Parameter(title: "Title") var title: TitleEntity

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let lib = await Shared.ready()
        guard let t = lib.titles.first(where: { $0.id == title.id }) else { return .result(dialog: "I couldn’t find that in Minicine.") }
        lib.play(t.item)
        return .result(dialog: "Playing \(t.type == .show ? "\(t.displayTitle), \(t.item.epLabel)" : t.displayTitle).")
    }
}

struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Resumes whatever you were watching last.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let lib = await Shared.ready()
        guard let t = lib.continueTitle else { return .result(dialog: "There’s nothing to continue.") }
        lib.play(t.item)
        return .result(dialog: "Resuming \(t.displayTitle).")
    }
}

struct OpenTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Title"
    static let description = IntentDescription("Opens a title's page in Minicine.")
    static let openAppWhenRun = true
    @Parameter(title: "Title") var title: TitleEntity

    @MainActor func perform() async throws -> some IntentResult {
        _ = await Shared.ready()
        AppCommand.open(title.id).send()
        return .result()
    }
}

struct SearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Minicine"
    static let description = IntentDescription("Searches your library in Minicine.")
    static let openAppWhenRun = true
    @Parameter(title: "Search for", requestValueDialog: "What would you like to find?") var query: String

    @MainActor func perform() async throws -> some IntentResult {
        _ = await Shared.ready()
        AppCommand.search(query).send()
        return .result()
    }
}

struct TogglePauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Playback"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let p = Shared.library.player
        guard p.isActive else { return .result(dialog: "Nothing is playing.") }
        p.togglePause()
        return .result(dialog: p.paused ? "Resumed." : "Paused.")
    }
}

struct NextEpisodeIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Episode"
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let lib = Shared.library
        guard let cur = lib.player.current, let next = lib.episode(after: cur) else { return .result(dialog: "There’s no next episode.") }
        lib.play(next)
        return .result(dialog: "Playing \(next.epLabel).")
    }
}

struct StopPlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Playback"
    @MainActor func perform() async throws -> some IntentResult {
        Shared.library.player.stop()
        return .result()
    }
}

// MARK: - Siri phrases

struct MinicineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayTitleIntent(), phrases: [
            "Play \(\.$title) in \(.applicationName)", "Watch \(\.$title) in \(.applicationName)", "Put on \(\.$title) in \(.applicationName)",
        ], shortTitle: "Play", systemImageName: "play.fill")
        AppShortcut(intent: ContinueWatchingIntent(), phrases: [
            "Continue watching in \(.applicationName)", "Resume \(.applicationName)", "Keep watching in \(.applicationName)",
        ], shortTitle: "Continue Watching", systemImageName: "play.circle")
        AppShortcut(intent: OpenTitleIntent(), phrases: [
            "Show \(\.$title) in \(.applicationName)", "Open \(\.$title) in \(.applicationName)",
        ], shortTitle: "Show Title", systemImageName: "info.circle")
        AppShortcut(intent: SearchIntent(), phrases: [
            "Search \(.applicationName)", "Find something in \(.applicationName)",
        ], shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: TogglePauseIntent(), phrases: [
            "Pause \(.applicationName)", "Unpause \(.applicationName)",
        ], shortTitle: "Pause or Resume", systemImageName: "playpause.fill")
        AppShortcut(intent: NextEpisodeIntent(), phrases: [
            "Next episode in \(.applicationName)", "Skip to the next episode in \(.applicationName)",
        ], shortTitle: "Next Episode", systemImageName: "forward.end.fill")
    }
}

// MARK: - minicine:// links

/// minicine://play?title=…, minicine://open?title=…, minicine://search?q=…, minicine://continue, minicine://pause, minicine://next, minicine://stop
@MainActor enum Links {
    static func handle(_ url: URL) {
        guard url.scheme == "minicine" else { return }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let arg = q.first { ["title", "q", "query"].contains($0.name) }?.value ?? ""
        Task {
            let lib = await Shared.ready()
            switch url.host() {
            case "play": if let t = lib.findTitle(arg) { lib.play(t.item) } else { lib.showToast("Nothing called “\(arg)” in Minicine") }
            case "open": if let t = lib.findTitle(arg) { AppCommand.open(t.id).send() }
            case "search": AppCommand.search(arg).send()
            case "continue": if let t = lib.continueTitle { lib.play(t.item) }
            case "pause": lib.player.togglePause()
            case "next": if let c = lib.player.current, let n = lib.episode(after: c) { lib.play(n) }
            case "stop": lib.player.stop()
            default: break
            }
        }
    }
}
