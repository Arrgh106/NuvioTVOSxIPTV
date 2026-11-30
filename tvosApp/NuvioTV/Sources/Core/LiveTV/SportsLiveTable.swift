import Foundation

/// Fork (Live TV round 17j): a football table with the games on now
/// counted at their score, as kicker's live table. ESPN and OpenLigaDB
/// count a game only after the final whistle (and a little later), so the
/// games on now (and those just ended the table doesn't count yet, see
/// `SportsStore.liveTable`) are added here: a game played, a win, draw or
/// loss, the goals, 3/1/0 points; then sorted by points, goal difference,
/// goals scored (head-to-head, where a league uses it, can't be told live).
/// The zones stay with the places. Pure, tested in Tests/LiveTVLogic.
enum SportsLiveTable {
    /// A game to count: the teams' table ids and the score now.
    struct Game: Hashable, Sendable {
        let id: String
        let home: String
        let away: String
        let homeGoals: Int
        let awayGoals: Int
        var homeLogo: String? = nil
        var awayLogo: String? = nil
        /// Still on (else just ended).
        var live = true
    }

    /// A team's game beside its line: both logos and the score, and how
    /// it goes for the team (1 winning, 0 level, -1 losing).
    struct Chip: Hashable, Sendable {
        let homeLogo: String?
        let awayLogo: String?
        let homeGoals: Int
        let awayGoals: Int
        let outcome: Int
        let live: Bool
    }

    struct Result: Sendable {
        let standings: SportsStandings
        /// Places up (+) or down (−) from the table without the games.
        let moves: [String: Int]
        let chips: [String: Chip]
    }

    /// The table with the games counted; nil when none is in it.
    static func apply(_ table: SportsStandings, games: [Game]) -> Result? {
        guard table.kind == .table, !games.isEmpty else { return nil }
        var chips: [String: Chip] = [:]
        var moves: [String: Int] = [:]
        var counted = false
        let groups = table.groups.map { group -> SportsStandingsGroup in
            var lines = group.rows.map(Line.init)
            var touched = false
            for game in games {
                guard game.home != game.away,
                      let h = lines.firstIndex(where: { $0.row.id == game.home }),
                      let a = lines.firstIndex(where: { $0.row.id == game.away }) else { continue }
                lines[h].add(for: game.homeGoals, against: game.awayGoals)
                lines[a].add(for: game.awayGoals, against: game.homeGoals)
                let outcome = game.homeGoals > game.awayGoals ? 1 : (game.homeGoals < game.awayGoals ? -1 : 0)
                chips[game.home] = Chip(homeLogo: game.homeLogo, awayLogo: game.awayLogo, homeGoals: game.homeGoals,
                                        awayGoals: game.awayGoals, outcome: outcome, live: game.live)
                chips[game.away] = Chip(homeLogo: game.homeLogo, awayLogo: game.awayLogo, homeGoals: game.homeGoals,
                                        awayGoals: game.awayGoals, outcome: -outcome, live: game.live)
                touched = true
            }
            guard touched else { return group }
            counted = true
            let places = group.rows.map(\.pos).sorted()
            let zones = Dictionary(group.rows.map { ($0.pos, $0.zone) }, uniquingKeysWith: { first, _ in first })
            let sorted = lines.enumerated().sorted { left, right in
                let a = left.element, b = right.element
                if a.points != b.points { return a.points > b.points }
                if a.difference != b.difference { return a.difference > b.difference }
                if a.goalsFor != b.goalsFor { return a.goalsFor > b.goalsFor }
                return left.offset < right.offset
            }.map(\.element)
            let rows = sorted.enumerated().map { index, line -> SportsStandingsRow in
                let pos = index < places.count ? places[index] : index + 1
                moves[line.row.id] = line.row.pos - pos
                return SportsStandingsRow(id: line.row.id, name: line.row.name, shortName: line.row.shortName,
                                          logo: line.row.logo, pos: pos, values: line.values, zone: zones[pos] ?? nil)
            }
            return SportsStandingsGroup(name: group.name, rows: rows)
        }
        guard counted else { return nil }
        return Result(standings: SportsStandings(leagueId: table.leagueId, kind: table.kind, columns: table.columns, groups: groups),
                      moves: moves, chips: chips)
    }

    /// A line's numbers, read from what the table shows.
    private struct Line {
        let row: SportsStandingsRow
        var values: [String: String]
        var points: Int
        var goalsFor: Int
        var goalsAgainst: Int
        var difference: Int

        init(_ row: SportsStandingsRow) {
            self.row = row
            values = row.values
            points = Self.int(row.values["points"])
            let goals = (row.values["goals"] ?? "").split(separator: ":").map { Self.int(String($0)) }
            let scored = goals.count == 2 ? goals[0] : Self.int(row.values["pointsFor"])
            let conceded = goals.count == 2 ? goals[1] : Self.int(row.values["pointsAgainst"])
            goalsFor = scored
            goalsAgainst = conceded
            difference = row.values["pointDifferential"].map { Self.int($0) } ?? (scored - conceded)
        }

        mutating func add(for scored: Int, against conceded: Int) {
            points += scored > conceded ? 3 : (scored == conceded ? 1 : 0)
            goalsFor += scored
            goalsAgainst += conceded
            difference += scored - conceded
            bump("gamesPlayed", by: 1)
            bump(scored > conceded ? "wins" : (scored == conceded ? "ties" : "losses"), by: 1)
            if values["points"] != nil { values["points"] = String(points) }
            if values["goals"] != nil { values["goals"] = "\(goalsFor):\(goalsAgainst)" }
            if values["pointDifferential"] != nil { values["pointDifferential"] = difference > 0 ? "+\(difference)" : String(difference) }
        }

        private mutating func bump(_ key: String, by step: Int) {
            guard let value = values[key] else { return }
            values[key] = String(Self.int(value) + step)
        }

        /// "+10", "−3", "24": the number.
        static func int(_ text: String?) -> Int {
            guard let text else { return 0 }
            let clean = text.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "−", with: "-")
                .trimmingCharacters(in: .whitespaces)
            return Int(clean) ?? 0
        }
    }
}
