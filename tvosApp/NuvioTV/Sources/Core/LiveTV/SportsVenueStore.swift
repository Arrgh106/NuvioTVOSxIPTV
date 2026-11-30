import Foundation

/// Fork (Live TV step 17d): the stadium pictures behind a game's page and
/// the players' photos ESPN has none for (see `SportsVenues`). Each venue is looked up once and kept on the
/// Apple TV (one with none found is tried again after a week); up to four
/// lookups at once (round 17j: one at a time took 10–20 s for a game's top
/// players), the one asked for last first, and they stop for a while when
/// Wikimedia asks to slow down. A team's Wikidata item is kept, so each
/// player costs two requests, not three; players' photos come 500 pixels
/// wide (a disc), stadiums' 1920 (the backdrop).
@MainActor
final class SportsVenueStore: ObservableObject {
    static let shared = SportsVenueStore()

    /// Picture links by venue key.
    @Published private(set) var images: [String: String]
    private var misses: [String: Date]
    private var queue: [SportsVenueQuery] = []
    /// Lookups running now (by key).
    private var running: Set<String> = []
    private var pausedUntil = Date.distantPast
    private static let workers = 4

    /// "2": links found before logos were turned away are asked again; "3":
    /// race tracks' maps instead of their photos.
    private static let imagesKey = "livetv.sports.venueImages3"
    private static let missesKey = "livetv.sports.venueMisses"
    private static let retryAfter: TimeInterval = 7 * 24 * 3600

    private init() {
        images = UserDefaults.standard.dictionary(forKey: Self.imagesKey) as? [String: String] ?? [:]
        let saved = UserDefaults.standard.dictionary(forKey: Self.missesKey) as? [String: Double] ?? [:]
        misses = saved.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// The picture for a game or team, when found.
    func image(_ query: SportsVenueQuery?) -> URL? {
        guard let key = query?.key, let link = images[key] else { return nil }
        // A player's photo found before: asked small now.
        if query?.player != nil { return URL(string: SportsVenues.playerSized(link)) }
        return URL(string: link)
    }

    /// Look it up (unless known).
    func want(_ query: SportsVenueQuery?) {
        guard let query, let key = query.key, images[key] == nil, !running.contains(key) else { return }
        if let missed = misses[key], Date().timeIntervalSince(missed) < Self.retryAfter { return }
        queue.removeAll { $0.key == key }
        queue.insert(query, at: 0)
        if queue.count > 30 { queue.removeLast(queue.count - 30) }
        pump()
    }

    /// Starts lookups while fewer than four run.
    private func pump() {
        while running.count < Self.workers, Date() >= pausedUntil, !queue.isEmpty {
            let query = queue.removeFirst()
            guard let key = query.key, !running.contains(key), images[key] == nil else { continue }
            running.insert(key)
            Task {
                let outcome = await Self.lookup(query, teams: Self.teamItems)
                self.finish(query, key: key, outcome: outcome)
            }
        }
    }

    private func finish(_ query: SportsVenueQuery, key: String, outcome: Outcome) {
        running.remove(key)
        switch outcome {
        case .found(let link, let team):
            images[key] = link
            UserDefaults.standard.set(images, forKey: Self.imagesKey)
            if let team { Self.rememberTeam(team.name, item: team.item) }
        case .none(let team):
            misses[key] = Date()
            UserDefaults.standard.set(misses.mapValues(\.timeIntervalSince1970), forKey: Self.missesKey)
            if let team { Self.rememberTeam(team.name, item: team.item) }
        case .busy:
            // Asked to slow down: this one again later (want or the next
            // lookup after the pause starts it).
            pausedUntil = Date().addingTimeInterval(600)
            queue.insert(query, at: 0)
        }
        pump()
    }

    // MARK: Teams' items

    private static let teamItemsKey = "livetv.sports.teamItems"
    /// A team's Wikidata item, by its name: asked once.
    @MainActor private static var teamItems: [String: String] =
        UserDefaults.standard.dictionary(forKey: teamItemsKey) as? [String: String] ?? [:]

    @MainActor private static func rememberTeam(_ name: String, item: String) {
        guard teamItems[name] != item else { return }
        if teamItems.count > 400 { teamItems.removeAll() }
        teamItems[name] = item
        UserDefaults.standard.set(teamItems, forKey: teamItemsKey)
    }

    /// A found or missed lookup, with the team's item learnt on the way.
    private enum Outcome {
        case found(String, team: (name: String, item: String)?)
        case none(team: (name: String, item: String)?)
        case busy
    }

    private struct Busy: Error {}

    nonisolated private static func lookup(_ query: SportsVenueQuery, teams: [String: String]) async -> Outcome {
        do {
            if let player = query.player?.nilIfBlank {
                guard let team = query.team?.nilIfBlank,
                      let item = try await teamItem(team, known: teams[team]) else { return .none(team: nil) }
                let learnt = (name: team, item: item)
                guard let link = try await playerPhoto(player, teamItem: item) else { return .none(team: learnt) }
                return .found(link, team: learnt)
            }
            if let venue = query.venue?.nilIfBlank, let link = try await venueImage(venue, city: query.city) {
                return .found(link, team: nil)
            }
            if let team = query.team?.nilIfBlank, let link = try await teamGround(team) {
                return .found(link, team: nil)
            }
            return .none(team: nil)
        } catch {
            return error is Busy ? .busy : .none(team: nil)
        }
    }

    /// The team's Wikidata item (its article's), unless known.
    nonisolated private static func teamItem(_ team: String, known: String?) async throws -> String? {
        if let known { return known }
        guard let url = SportsVenues.pageURL(team), let data = try await fetch(url),
              let page = SportsVenues.parsePage(data), !page.disambiguation else { return nil }
        return page.item
    }

    /// The venue's own article, when it checks out.
    nonisolated private static func venueImage(_ name: String, city: String?) async throws -> String? {
        guard let url = SportsVenues.pageURL(name), let data = try await fetch(url),
              let page = SportsVenues.parsePage(data), let item = page.item,
              let itemURL = SportsVenues.itemURL(item), let itemData = try await fetch(itemURL),
              SportsVenues.isVenue(page, item: itemData, city: city) else { return nil }
        // A race track: its map or nothing (the series' colours).
        if SportsVenues.isTrack(itemData, item: item) { return SportsVenues.trackMap(page.image) }
        // Wikidata's photo of it first; the article's picture only when it's
        // a photo (not the stadium's logo).
        return SportsVenues.groundImage(itemData, item: item) ?? page.image.flatMap { SportsVenues.isPhoto($0) ? $0 : nil }
    }

    /// The team's current home ground's picture.
    nonisolated private static func teamGround(_ team: String) async throws -> String? {
        guard let url = SportsVenues.pageURL(team), let data = try await fetch(url),
              let page = SportsVenues.parsePage(data), !page.disambiguation, let item = page.item,
              let itemURL = SportsVenues.itemURL(item), let itemData = try await fetch(itemURL),
              let ground = SportsVenues.homeGround(team: itemData, item: item),
              let groundURL = SportsVenues.itemURL(ground), let groundData = try await fetch(groundURL) else { return nil }
        return SportsVenues.groundImage(groundData, item: ground)
    }

    /// A player's photo: his team's item (its article), the items named
    /// like him, the one playing for that team now.
    nonisolated private static func playerPhoto(_ name: String, teamItem: String) async throws -> String? {
        guard let searchURL = SportsVenues.searchURL(name), let found = try await fetch(searchURL) else { return nil }
        let ids = SportsVenues.searchIDs(found)
        guard !ids.isEmpty, let itemsURL = SportsVenues.itemsURL(ids), let items = try await fetch(itemsURL) else { return nil }
        return SportsVenues.playerImage(items, ids: ids, team: teamItem).map(SportsVenues.playerSized)
    }

    /// Wikimedia asks for a name in the User-Agent (no personal details).
    nonisolated private static func fetch(_ url: URL) async throws -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("NuvioTV/1.0 (Apple TV app; stadium pictures)", forHTTPHeaderField: "User-Agent")
        guard let answer = try? await URLSession.shared.data(for: request),
              let http = answer.1 as? HTTPURLResponse else { return nil }
        if http.statusCode == 429 || http.statusCode == 503 { throw Busy() }
        return http.statusCode == 200 ? answer.0 : nil
    }
}
