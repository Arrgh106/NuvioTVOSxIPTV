import Foundation

/// Fork (Live TV step 17h): API-Football (api-sports.io) with your own
/// free key, for what ESPN doesn't carry (the 3. Liga): a game's events
/// (goals with assists, cards, substitutions), its line-ups with the
/// players' places, its stats, its referee and venue, and the players'
/// photos. Every answer optional; the key is yours (Keychain), never in
/// the app.
///
/// The free plan answers nothing that names the current season (checked
/// November 2026: "try from 2022 to 2024"), but a day's games, one game by
/// its id, a club found by name and its squad do: so only those are asked
/// (top scorers stay OpenLigaDB's).
enum SportsAPIFootball {
    private typealias JSON = [String: Any]

    static let base = "https://v3.football.api-sports.io"

    /// Our competitions and theirs.
    static let leagueIDs: [String: Int] = [
        "openligadb/bl3": 80, "soccer/ger.1": 78, "soccer/ger.2": 79,
    ]

    /// Every game of a day (UTC), all competitions in one answer (the free
    /// plan's way: no season named).
    static func fixturesURL(day: String) -> URL? {
        URL(string: "\(base)/fixtures?date=\(day)&timezone=UTC")
    }

    /// Clubs by name.
    static func teamSearchURL(_ name: String) -> URL? {
        var parts = URLComponents(string: base + "/teams")
        parts?.queryItems = [URLQueryItem(name: "search", value: name)]
        return parts?.url
    }

    /// A club's players (names, numbers, photos).
    static func squadURL(team: Int) -> URL? { URL(string: "\(base)/players/squads?team=\(team)") }

    /// One game with its events, line-ups, stats and players (one request).
    static func fixtureURL(id: Int) -> URL? { URL(string: "\(base)/fixtures?id=\(id)") }

    /// A competition's top scorers ("topscorers") or assists ("topassists").
    static func topURL(_ kind: String, league: Int, season: Int) -> URL? {
        URL(string: "\(base)/players/\(kind)?league=\(league)&season=\(season)")
    }

    static var statusURL: URL? { URL(string: "\(base)/status") }

    static func photo(player id: Int) -> String { "https://media.api-sports.io/football/players/\(id).png" }

    // MARK: Reading

    private static func object(_ any: Any?) -> JSON? { any as? JSON }
    private static func list(_ any: Any?) -> [JSON] { any as? [JSON] ?? [] }
    private static func int(_ any: Any?) -> Int? {
        if let value = any as? Int { return value }
        if let value = any as? NSNumber { return value.intValue }
        if let text = any as? String { return Int(text) }
        return nil
    }

    private static func root(_ data: Data) -> JSON? { (try? JSONSerialization.jsonObject(with: data)) as? JSON }

    /// The service's complaint, if any ("Your key is wrong", "Free plans
    /// don't cover this season", "Too many requests").
    static func error(_ data: Data) -> String? {
        guard let root = root(data) else { return "Unreadable answer" }
        if let errors = root["errors"] as? JSON, let first = errors.values.first { return "\(first)" }
        if let errors = root["errors"] as? [Any], let first = errors.first { return "\(first)" }
        return nil
    }

    /// The account's plan and today's requests (`/status`).
    static func status(_ data: Data) -> (plan: String?, used: Int?, limit: Int?)? {
        guard let response = root(data)?["response"] as? JSON else { return nil }
        let requests = object(response["requests"])
        return ((object(response["subscription"])?["plan"] as? String), int(requests?["current"]), int(requests?["limit_day"]))
    }

    struct Fixture: Hashable, Sendable {
        let id: Int
        var leagueID: Int = 0
        let homeID: Int
        let awayID: Int
        let home: String
        let away: String
        let kickoff: Date
    }

    /// The games of a day; only one competition's when `league` is given.
    static func parseFixtures(_ data: Data, league: Int? = nil) -> [Fixture] {
        list(root(data)?["response"]).compactMap { item in
            let leagueID = int(object(item["league"])?["id"]) ?? 0
            if let league, leagueID != league { return nil }
            let fixture = object(item["fixture"]), teams = object(item["teams"])
            let home = object(teams?["home"]), away = object(teams?["away"])
            guard let id = int(fixture?["id"]), let homeID = int(home?["id"]), let awayID = int(away?["id"]),
                  let homeName = home?["name"] as? String, let awayName = away?["name"] as? String,
                  let date = (fixture?["date"] as? String).flatMap(parseDate) else { return nil }
            return Fixture(id: id, leagueID: leagueID, homeID: homeID, awayID: awayID, home: homeName, away: awayName, kickoff: date)
        }
    }

    /// The club among the ones found whose name fits best (a second team
    /// never for the first).
    static func team(_ data: Data, named name: String) -> Int? {
        var best: (id: Int, score: Double)?
        for item in list(root(data)?["response"]) {
            let team = object(item["team"])
            guard let id = int(team?["id"]), let found = team?["name"] as? String else { continue }
            let score = nameScore(found, name)
            if score >= 0.6, score > (best?.score ?? 0) { best = (id, score) }
        }
        return best?.id
    }

    /// A squad's photos by player (his surname and first initial, as
    /// `SportsTeams.scorerKey` reads names).
    static func squadPhotos(_ data: Data) -> [String: String] {
        var out: [String: String] = [:]
        for team in list(root(data)?["response"]) {
            for player in list(team["players"]) {
                guard let name = player["name"] as? String, let photo = player["photo"] as? String,
                      let key = SportsTeams.scorerKey(name) else { continue }
                out[key] = photo
            }
        }
        return out
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text) ?? formatter.date(from: text.replacingOccurrences(of: "+00:00", with: "Z"))
    }

    // MARK: Matching our game to theirs

    /// Words that don't tell clubs apart ("FC", "SV", "1.", a year).
    private static let filler: Set<String> = ["fc", "sv", "sc", "tsv", "vfl", "vfb", "sg", "fsv", "ssv", "tsg", "1", "ev", "ac", "bv", "spvgg", "sportfreunde", "afc"]

    static func words(_ name: String) -> Set<String> {
        Set(SportsVenues.normalized(name).split(separator: " ").map(String.init)
            .filter { !filler.contains($0) && !($0.count == 4 && Int($0) != nil) })
    }

    /// A second or youth team's mark ("II", "U23").
    private static let reserveMarks: Set<String> = ["ii", "2", "b", "u23", "u21", "u19"]

    /// How alike two club names are (0…1): the words they share; a second
    /// team never matches the first.
    static func nameScore(_ a: String, _ b: String) -> Double {
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty, x.intersection(reserveMarks) == y.intersection(reserveMarks) else { return 0 }
        return Double(x.intersection(y).count) / Double(min(x.count, y.count))
    }

    /// Their game for ours: kick-off within two hours, both clubs alike
    /// (either way round); nil unless one clearly fits.
    static func match(home: String, away: String, kickoff: Date, in fixtures: [Fixture]) -> (fixture: Fixture, swapped: Bool)? {
        var best: (fixture: Fixture, swapped: Bool, score: Double)?
        for fixture in fixtures where abs(fixture.kickoff.timeIntervalSince(kickoff)) <= 2 * 3600 {
            let straight = min(nameScore(home, fixture.home), nameScore(away, fixture.away))
            let crossed = min(nameScore(home, fixture.away), nameScore(away, fixture.home))
            let score = max(straight, crossed)
            if score >= 0.5, score > (best?.score ?? 0) { best = (fixture, crossed > straight, score) }
        }
        return best.map { ($0.fixture, $0.swapped) }
    }

    // MARK: A game

    struct Detail: Sendable {
        var moments: [SportsMoment] = []
        /// Ours: the home team's line-up and the away team's.
        var home: SportsLineup?
        var away: SportsLineup?
        var stats: [SportsStatLine] = []
        var referee: String?
        var venue: String?
        var city: String?
    }

    /// A game's events, line-ups and stats, as ours: `swapped` when their
    /// home team is our away team.
    static func parseDetail(_ data: Data, swapped: Bool, ourHome: SportsSide?, ourAway: SportsSide?) -> Detail? {
        guard let item = list(root(data)?["response"]).first else { return nil }
        let fixture = object(item["fixture"]), teams = object(item["teams"])
        guard let theirHome = int(object(teams?["home"])?["id"]) else { return nil }
        func isOurHome(_ teamID: Int?) -> Bool? { teamID.map { ($0 == theirHome) != swapped } }
        var detail = Detail()
        detail.referee = (fixture?["referee"] as? String)?.components(separatedBy: ",").first?.nilIfBlank
        detail.venue = (object(fixture?["venue"])?["name"] as? String)?.nilIfBlank
        detail.city = (object(fixture?["venue"])?["city"] as? String)?.nilIfBlank

        // Line-ups first: they tell who started (for the substitutions).
        var starters: Set<Int> = []
        var lineups: [Bool: (team: JSON, formation: String?, xi: [JSON], bench: [JSON])] = [:]
        for lineup in list(item["lineups"]) {
            guard let ours = isOurHome(int(object(lineup["team"])?["id"])) else { continue }
            let xi = list(lineup["startXI"]).compactMap { object($0["player"]) }
            let bench = list(lineup["substitutes"]).compactMap { object($0["player"]) }
            for player in xi { if let id = int(player["id"]) { starters.insert(id) } }
            lineups[ours] = (object(lineup["team"]) ?? [:], lineup["formation"] as? String, xi, bench)
        }

        // Events: goals (with the assist), cards, substitutions.
        var onPitch = starters
        var goals: [Int: Int] = [:], yellow: Set<Int> = [], red: Set<Int> = [], off: [Int: String] = [:], on: [Int: String] = [:]
        for event in list(item["events"]) {
            let time = object(event["time"])
            let elapsed = int(time?["elapsed"]) ?? 0
            let extra = int(time?["extra"])
            let clock = "\(elapsed)'" + (extra.map { "+\($0)'" } ?? "")
            // 45+2 is still the first half, 90+3 the second.
            let period = elapsed > 120 ? 5 : (elapsed > 90 ? 3 : (elapsed > 45 ? 2 : 1))
            let type = (event["type"] as? String ?? "").lowercased()
            let kind = (event["detail"] as? String ?? "").lowercased()
            let player = object(event["player"]), assist = object(event["assist"])
            let playerID = int(player?["id"]), assistID = int(assist?["id"])
            let side = isOurHome(int(object(event["team"])?["id"]))
            var moment: SportsMoment?
            switch type {
            case "goal":
                let what: SportsMoment.Kind = kind.contains("own") ? .ownGoal
                    : (kind.contains("missed") ? .penaltyMiss : (kind.contains("penalty") ? .penaltyGoal : .goal))
                // An own goal counts for the other team.
                let scoringSide = what == .ownGoal ? side.map { !$0 } : side
                moment = SportsMoment(kind: what, clock: clock, period: period, home: scoringSide,
                                      player: player?["name"] as? String,
                                      detail: what == .goal || what == .penaltyGoal ? assist?["name"] as? String : nil)
                if let playerID, what == .goal || what == .penaltyGoal { goals[playerID, default: 0] += 1 }
            case "card":
                let what: SportsMoment.Kind = kind.contains("second") ? .yellowRed : (kind.contains("red") ? .red : .yellow)
                moment = SportsMoment(kind: what, clock: clock, period: period, home: side,
                                      player: player?["name"] as? String, detail: nil)
                if let playerID { if what == .yellow { yellow.insert(playerID) } else { red.insert(playerID) } }
            case "subst":
                // Whoever was on the pitch went off: the fields' order isn't
                // the same everywhere.
                var outID = playerID, outName = player?["name"] as? String
                var inID = assistID, inName = assist?["name"] as? String
                if let playerID, !onPitch.contains(playerID), let assistID, onPitch.contains(assistID) {
                    swap(&outID, &inID)
                    swap(&outName, &inName)
                }
                if let outID { onPitch.remove(outID); off[outID] = clock }
                if let inID { onPitch.insert(inID); on[inID] = clock }
                moment = SportsMoment(kind: .sub, clock: clock, period: period, home: side, player: inName, detail: outName)
            default:
                break
            }
            if let moment { detail.moments.append(moment) }
        }
        let goalsObject = object(item["goals"])
        let finalHome = int(goalsObject?[swapped ? "away" : "home"]).map(String.init)
        let finalAway = int(goalsObject?[swapped ? "home" : "away"]).map(String.init)
        SportsMoments.countGoals(&detail.moments, finalHome: finalHome, finalAway: finalAway)

        // Line-ups with each player's place ("row:column" from the goal)
        // and what he did.
        for (ours, lineup) in lineups {
            func player(_ p: JSON, starter: Bool) -> SportsLineupPlayer? {
                guard let name = p["name"] as? String else { return nil }
                let id = int(p["id"])
                let grid = (p["grid"] as? String)?.split(separator: ":").compactMap { Int($0) } ?? []
                var result = SportsLineupPlayer(
                    name: name, shortName: name, jersey: int(p["number"]).map(String.init),
                    position: p["pos"] as? String, formationPlace: grid.count == 2 ? grid[0] * 10 + grid[1] : 0,
                    starter: starter, photo: id.map(photo))
                if let id {
                    result.goals = goals[id] ?? 0
                    result.yellow = yellow.contains(id)
                    result.red = red.contains(id)
                    result.subbedOff = off[id]
                    result.subbedOn = on[id]
                }
                return result
            }
            let xi = lineup.xi.compactMap { player($0, starter: true) }
            let bench = lineup.bench.compactMap { player($0, starter: false) }
            guard !xi.isEmpty else { continue }
            let side = ours ? ourHome : ourAway
            var built = SportsLineup(team: side?.team.name ?? (lineup.team["name"] as? String ?? ""), teamId: side?.team.id,
                                     formation: lineup.formation,
                                     players: xi.map { [$0.jersey, $0.shortName].compactMap { $0 }.joined(separator: " ") },
                                     starters: xi, bench: bench)
            let colors = object(lineup.team["colors"])
            built.kit = SportsMoments.hexColor(object(colors?["player"])?["primary"] as? String)
            built.kitNumber = SportsMoments.hexColor(object(colors?["player"])?["number"] as? String)
            built.keeperKit = SportsMoments.hexColor(object(colors?["goalkeeper"])?["primary"] as? String)
            built.keeperNumber = SportsMoments.hexColor(object(colors?["goalkeeper"])?["number"] as? String)
            if ours { detail.home = built } else { detail.away = built }
        }

        // Stats side by side.
        var byTeam: [Bool: [String: String]] = [:]
        for team in list(item["statistics"]) {
            guard let ours = isOurHome(int(object(team["team"])?["id"])) else { continue }
            var values: [String: String] = [:]
            for stat in list(team["statistics"]) {
                guard let type = stat["type"] as? String, let value = stat["value"], !(value is NSNull) else { continue }
                values[type] = "\(value)"
            }
            byTeam[ours] = values
        }
        if let home = byTeam[true], let away = byTeam[false] {
            for type in ["Ball Possession", "Total Shots", "Shots on Goal", "Corner Kicks", "Fouls", "Goalkeeper Saves"] {
                guard let h = home[type], let a = away[type] else { continue }
                detail.stats.append(SportsStatLine(label: type.uppercased(), away: a, home: h,
                                                   awayValue: SportsSummary.number(a), homeValue: SportsSummary.number(h)))
            }
        }
        return detail
    }

    // MARK: Top players

    /// A team's best in a competition's list (top scorers or assists), its
    /// club found by name.
    static func leader(_ data: Data, team: String, category: String) -> SportsTeamLeader? {
        for item in list(root(data)?["response"]) {
            let player = object(item["player"])
            guard let stats = list(item["statistics"]).first,
                  let club = object(stats["team"])?["name"] as? String, nameScore(club, team) >= 0.6,
                  let name = player?["name"] as? String else { continue }
            let goals = object(stats["goals"])
            let value = category == "Assists" ? int(goals?["assists"]) : int(goals?["total"])
            guard let value, value > 0 else { continue }
            return SportsTeamLeader(category: category, name: name, value: String(value),
                                    headshot: player?["photo"] as? String)
        }
        return nil
    }
}
