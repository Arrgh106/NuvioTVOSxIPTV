import Foundation

/// Fork (Live TV step 17g): the highlights found for finished games (see
/// `SportsHighlights`). Asked only when a game's page opens, never in the
/// background; again a little later while the game is fresh (videos come
/// one to three hours after the final whistle); kept two weeks.
@MainActor
final class SportsHighlightsStore: ObservableObject {
    static let shared = SportsHighlightsStore()

    struct Entry: Codable {
        var videos: [SportsHighlights.Video]
        var asked: Date
        var start: Date
        /// The choice's version: an older one is asked again.
        var version: Int?
    }

    /// 2: broadcasters without YouTube's badge, reserve teams, re-uploads
    /// only as a last resort. 3: clubs without their founding year
    /// ("TSG 1899 Hoffenheim II").
    private static let version = 3

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var searching: Set<String> = []
    /// Videos that wouldn't play here (blocked in your country, removed).
    @Published private(set) var unplayable: Set<String> = []

    private static let key = "livetv.sports.highlights"

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let now = Date()
        entries = saved.filter { now.timeIntervalSince($0.value.start) < SportsHighlights.keep }
    }

    /// A finished game of the last week, its score shown: the tab is there.
    func wants(_ event: SportsEvent, hidden: Bool, now: Date = Date()) -> Bool {
        event.state == .post && !hidden && event.sides.count == 2
            && now.timeIntervalSince(event.start) < SportsHighlights.window
    }

    func videos(_ event: SportsEvent) -> [SportsHighlights.Video] { entries[event.id]?.videos ?? [] }

    func isSearching(_ event: SportsEvent) -> Bool { searching.contains(event.id) }

    /// Asked already (found or not).
    func asked(_ event: SportsEvent) -> Bool { entries[event.id] != nil }

    /// Looks when due: never asked; nothing found yet (every half hour, the
    /// first three days); found within the first hours (more may come).
    func load(_ event: SportsEvent, now: Date = Date()) async {
        guard event.state == .post, now.timeIntervalSince(event.start) < SportsHighlights.window,
              !searching.contains(event.id), let home = event.home?.team, let away = event.away?.team else { return }
        if let entry = entries[event.id], entry.version == Self.version {
            let since = now.timeIntervalSince(entry.asked)
            let due = entry.videos.isEmpty
                ? since > 30 * 60 && now.timeIntervalSince(event.start) < 3 * 24 * 3600
                : since > 30 * 60 && entry.asked.timeIntervalSince(event.start) < 8 * 3600
            guard due else { return }
        }
        searching.insert(event.id)
        defer { searching.remove(event.id) }

        let names = SportsTeamNames.shared
        let language = names.language
        let region = Locale.current.region?.identifier ?? (language == "en" ? "US" : language.uppercased())
        let league = SportsCatalog.league(event.leagueId)
        let queries = SportsHighlights.queries(home: names.short(home), away: names.short(away), league: league?.name)
        let homeNames = SportsHighlights.names(fullName: home.fullName, name: home.name, location: home.location,
                                               local: [names.full(home), names.short(home)])
        let awayNames = SportsHighlights.names(fullName: away.fullName, name: away.name, location: away.location,
                                               local: [names.full(away), names.short(away)])
        let score: (Int, Int)? = {
            guard let a = event.home?.score.flatMap({ Int($0) }), let b = event.away?.score.flatMap({ Int($0) }) else { return nil }
            return (a, b)
        }()

        // Both searches at once.
        let answers = await withTaskGroup(of: (Int, [SportsHighlights.Found]?).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask { (index, await Self.search(query, language: language, region: region)) }
            }
            var out: [(Int, [SportsHighlights.Found]?)] = []
            for await answer in group { out.append(answer) }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        guard answers.contains(where: { $0 != nil }) else {
            // Not reachable now: what was found stays, asked again later.
            remember(event, videos: entries[event.id]?.videos ?? [], now: now)
            return
        }
        let found = SportsHighlights.merge(answers.compactMap { $0 })
        let picked = SportsHighlights.pick(found, home: homeNames, away: awayNames, start: event.start, score: score,
                                           women: league?.women ?? false,
                                           leagueWords: [league?.name].compactMap { $0 } + (league?.guideWords ?? []),
                                           language: language, now: now)
        // What was found before stays (a later search may rank differently),
        // re-uploads only while nothing better is there.
        let before = entries[event.id]?.videos ?? []
        let videos = picked + before.filter { old in !picked.contains { $0.id == old.id } }
        let ordered = videos.enumerated().sorted { ($0.element.rank ?? 2, $0.offset) < ($1.element.rank ?? 2, $1.offset) }
        remember(event, videos: SportsHighlights.best(ordered.map(\.element)), now: now)
    }

    /// One search; nil when YouTube can't be reached.
    nonisolated private static func search(_ query: String, language: String, region: String) async -> [SportsHighlights.Found]? {
        var request = URLRequest(url: SportsHighlights.searchURL, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = SportsHighlights.body(query: query, language: language, region: region)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return SportsHighlights.parse(data)
    }

    func markUnplayable(_ id: String) { unplayable.insert(id) }

    private func remember(_ event: SportsEvent, videos: [SportsHighlights.Video], now: Date) {
        entries[event.id] = Entry(videos: videos, asked: now, start: event.start, version: Self.version)
        entries = entries.filter { now.timeIntervalSince($0.value.start) < SportsHighlights.keep }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
