import Foundation

/// Fork (Live TV step 17d): the clubs' names shown, in the Apple TV's
/// language where known (see `SportsTeamNaming`), else as ESPN gives them.
/// Each club is looked up once, in the background, one at a time, and kept
/// on the Apple TV (one with none found is asked again after two weeks);
/// Wikimedia asking to slow down pauses it for ten minutes. Settings →
/// Sports → Team Names in English turns it off.
@MainActor
final class SportsTeamNames: ObservableObject {
    static let shared = SportsTeamNames()

    /// Goes up when names arrive (views showing names redraw).
    @Published private(set) var revision = 0

    /// The Apple TV's language ("de").
    let language: String
    private var names: [String: SportsTeamNaming.Name]
    private var misses: [String: Date]
    private var requested: Set<String> = []
    private var queue: [TeamInfo] = []
    private var worker: Task<Void, Never>?
    private var pausedUntil = Date.distantPast
    /// The 1., 2. and 3. Liga's clubs (German), once a launch.
    private var germanClubs: [SportsTeamNaming.Name]?

    private var namesKey: String { "livetv.sports.teamNames." + language }
    private var missesKey: String { "livetv.sports.teamNameMisses." + language }
    private static let retryAfter: TimeInterval = 14 * 24 * 3600

    private init() {
        language = String((Locale.preferredLanguages.first ?? "en").prefix(2)).lowercased()
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: "livetv.sports.teamNames." + language)
        names = saved.flatMap { try? JSONDecoder().decode([String: SportsTeamNaming.Name].self, from: $0) } ?? [:]
        let missed = defaults.dictionary(forKey: "livetv.sports.teamNameMisses." + language) as? [String: Double] ?? [:]
        misses = missed.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Names in another language than ESPN's are on.
    var active: Bool { language != "en" && !SportsSettings.shared.englishTeamNames }

    // MARK: Shown names

    /// A club's full name ("1. FC Köln").
    func full(_ team: TeamInfo) -> String {
        let espn = team.fullName.isEmpty ? team.name : team.fullName
        guard let found = lookup(team) else { return espn }
        return found.full
    }

    /// A club's short name ("Köln").
    func short(_ team: TeamInfo) -> String {
        guard let found = lookup(team) else { return team.name }
        return SportsTeamNaming.short(found: found, espnFull: team.fullName.isEmpty ? team.name : team.fullName,
                                      espnShort: team.name)
    }

    /// A table's line's name, full.
    func full(_ row: SportsStandingsRow, league: League) -> String {
        guard active, Self.renamable(league) else { return row.name }
        return full(row.team(in: league))
    }

    /// The name found, else nil (and asked for).
    private func lookup(_ team: TeamInfo) -> SportsTeamNaming.Name? {
        guard active, let league = SportsCatalog.league(team.leagueId), Self.renamable(league) else { return nil }
        let key = Self.key(team, sport: league.sport)
        if let found = names[key] { return found }
        want(team, key: key)
        return nil
    }

    /// Clubs of team sports from ESPN (OpenLigaDB's are German already;
    /// national teams, colleges and women's teams aren't asked).
    private static func renamable(_ league: League) -> Bool {
        !league.onOpenLiga && league.kind == .teams && !league.national && !league.schoolNames && !league.women
    }

    /// ESPN's ids are a sport's (the same club in every competition).
    private static func key(_ team: TeamInfo, sport: Sport) -> String { sport.rawValue + ":" + team.id }

    // MARK: Looking up

    private func want(_ team: TeamInfo, key: String) {
        guard !requested.contains(key) else { return }
        if let missed = misses[key], Date().timeIntervalSince(missed) < Self.retryAfter { return }
        requested.insert(key)
        queue.append(team)
        guard worker == nil else { return }
        worker = Task { await work() }
    }

    private func work() async {
        var unsaved = 0
        defer {
            worker = nil
            if unsaved > 0 { save() }
        }
        while !queue.isEmpty {
            guard Date() >= pausedUntil else {
                // Asked to slow down: the rest later.
                requested.subtract(queue.compactMap { team in SportsCatalog.league(team.leagueId).map { Self.key(team, sport: $0.sport) } })
                queue.removeAll()
                return
            }
            let team = queue.removeFirst()
            guard let league = SportsCatalog.league(team.leagueId) else { continue }
            let key = Self.key(team, sport: league.sport)
            let espn = team.fullName.isEmpty ? team.name : team.fullName
            var name: SportsTeamNaming.Name?
            if language == "de", league.sport == .football {
                if germanClubs == nil { germanClubs = await Self.loadGermanClubs() }
                name = SportsTeamNaming.germanName(fullName: espn, name: team.name, in: germanClubs ?? [])
            }
            if name == nil {
                switch await Self.wikidataName(espn, language: language) {
                case .found(let value): name = value
                case .none: break
                case .busy:
                    pausedUntil = Date().addingTimeInterval(600)
                    requested.remove(key)
                    continue
                }
            }
            if let name {
                names[key] = name
                unsaved += 1
                // Shown in batches: one redraw for a table's worth.
                if unsaved >= 6 || queue.isEmpty {
                    save()
                    unsaved = 0
                }
            } else {
                misses[key] = Date()
                UserDefaults.standard.set(misses.mapValues(\.timeIntervalSince1970), forKey: missesKey)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(names) { UserDefaults.standard.set(data, forKey: namesKey) }
        revision += 1
    }

    /// The 1., 2. and 3. Liga's clubs this season (OpenLigaDB, three
    /// requests, kept a week).
    nonisolated private static func loadGermanClubs() async -> [SportsTeamNaming.Name] {
        let season = SportsOpenLiga.season(Date())
        let cacheKey = "livetv.sports.germanClubs.\(season)"
        if let saved = UserDefaults.standard.data(forKey: cacheKey),
           let kept = try? JSONDecoder().decode(KeptClubs.self, from: saved),
           Date().timeIntervalSince(kept.at) < 7 * 24 * 3600, !kept.clubs.isEmpty {
            return kept.clubs
        }
        var clubs: [SportsTeamNaming.Name] = []
        for shortcut in ["bl1", "bl2", "bl3"] {
            guard let url = SportsTeamNaming.openLigaTeamsURL(shortcut, season: season),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            clubs += SportsTeamNaming.parseOpenLigaTeams(data)
        }
        if !clubs.isEmpty, let data = try? JSONEncoder().encode(KeptClubs(at: Date(), clubs: clubs)) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        return clubs
    }

    private struct KeptClubs: Codable {
        let at: Date
        let clubs: [SportsTeamNaming.Name]
    }

    private enum Outcome { case found(SportsTeamNaming.Name), none, busy }

    private struct Busy: Error {}

    /// Wikidata's name: the club's English article's item, else the items
    /// Wikidata finds by the name; the first that is a sports club.
    nonisolated private static func wikidataName(_ espn: String, language: String) async -> Outcome {
        do {
            if let url = SportsTeamNaming.articleURL(espn), let data = try await fetch(url),
               let page = SportsVenues.parsePage(data), !page.disambiguation, let item = page.item,
               let labelsURL = SportsTeamNaming.labelsURL([item], language: language), let labels = try await fetch(labelsURL),
               let name = SportsTeamNaming.clubName(labels, ids: [item], language: language) {
                return .found(name)
            }
            guard let url = SportsTeamNaming.searchURL(espn), let data = try await fetch(url) else { return .none }
            let ids = Array(SportsVenues.searchIDs(data).prefix(5))
            guard !ids.isEmpty, let labelsURL = SportsTeamNaming.labelsURL(ids, language: language),
                  let labels = try await fetch(labelsURL),
                  let name = SportsTeamNaming.clubName(labels, ids: ids, language: language) else { return .none }
            return .found(name)
        } catch {
            return error is Busy ? .busy : .none
        }
    }

    /// Wikimedia asks for a name in the User-Agent (no personal details).
    nonisolated private static func fetch(_ url: URL) async throws -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("NuvioTV/1.0 (Apple TV app; club names)", forHTTPHeaderField: "User-Agent")
        guard let answer = try? await URLSession.shared.data(for: request),
              let http = answer.1 as? HTTPURLResponse else { return nil }
        if http.statusCode == 429 || http.statusCode == 503 { throw Busy() }
        return http.statusCode == 200 ? answer.0 : nil
    }
}
