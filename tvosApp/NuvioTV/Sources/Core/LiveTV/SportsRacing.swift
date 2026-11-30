import Foundation

// Fork (Live TV round 18, motorsport): a race weekend's sessions and
// results for Formula 1 (OpenF1: every session with teams and their
// colours; Jolpica, Ergast's successor: the championships) and MotoGP
// (its own results API, the one motogp.com uses: MotoGP, Moto2, Moto3,
// their sessions, results and championships). No keys. Pure, tested in
// Tests/LiveTVLogic.

/// One line of a session's result.
struct SportsRaceResult: Hashable, Sendable {
    /// nil: not classified (out, not started, disqualified).
    let position: Int?
    let name: String
    var number: String? = nil
    var team: String? = nil
    /// The team's colour (0xAARRGGBB), when the source gives one.
    var teamColor: UInt32? = nil
    /// The country's flag (an emoji), when known.
    var flag: String? = nil
    /// The winner's time or best lap; the others' gap ("+31.476", "+1 Lap").
    var value: String? = nil
    var laps: Int? = nil
    var points: String? = nil
    /// "DNF", "DNS", "DSQ" when not classified.
    var status: String? = nil
}

/// A session of a weekend: practice, qualifying, sprint, race.
struct SportsRaceSession: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable { case practice, qualifying, sprint, race, warmup }

    let id: String
    let kind: Kind
    /// "FP1", "Q2", "Sprint", "Race".
    let name: String
    let start: Date?
    var results: [SportsRaceResult] = []
}

/// A class of the weekend (MotoGP, Moto2, Moto3; Formula 1 has one).
struct SportsRaceClass: Hashable, Sendable, Identifiable {
    let name: String
    var sessions: [SportsRaceSession]
    var id: String { name }
}

struct SportsRaceWeekend: Hashable, Sendable {
    var classes: [SportsRaceClass]
}

enum SportsRacing {
    private typealias JSON = [String: Any]

    // MARK: Formula 1: OpenF1 (sessions, results, drivers)

    static func openF1SessionsURL(year: Int) -> URL? {
        URL(string: "https://api.openf1.org/v1/sessions?year=\(year)")
    }

    static func openF1ResultsURL(session: Int) -> URL? {
        URL(string: "https://api.openf1.org/v1/session_result?session_key=\(session)")
    }

    static func openF1DriversURL(session: Int) -> URL? {
        URL(string: "https://api.openf1.org/v1/drivers?session_key=\(session)")
    }

    /// The weekend's sessions (those between its first and last day), by
    /// start: key, kind, name.
    static func openF1Sessions(_ data: Data, from: Date, to: Date) -> [(key: Int, session: SportsRaceSession)] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return [] }
        let lower = from.addingTimeInterval(-36 * 3600), upper = to.addingTimeInterval(36 * 3600)
        return list.compactMap { item -> (Int, SportsRaceSession)? in
            guard let key = (item["session_key"] as? NSNumber)?.intValue,
                  let start = date(item["date_start"] as? String), start >= lower, start <= upper,
                  (item["is_cancelled"] as? Bool) != true else { return nil }
            let name = item["session_name"] as? String ?? ""
            let n = name.lowercased()
            let kind: SportsRaceSession.Kind
            if n.contains("sprint") && n.contains("qualifying") || n.contains("shootout") { kind = .qualifying }
            else if n.contains("sprint") { kind = .sprint }
            else if n.contains("qualifying") { kind = .qualifying }
            else if n.contains("race") { kind = .race }
            else { kind = .practice }
            return (key, SportsRaceSession(id: "f1:\(key)", kind: kind, name: shortName(name), start: start))
        }
        .sorted { ($0.1.start ?? .distantPast) < ($1.1.start ?? .distantPast) }
        .map { (key: $0.0, session: $0.1) }
    }

    /// "Practice 1" -> "FP1", "Sprint Qualifying" -> "Sprint Quali".
    static func shortName(_ name: String) -> String {
        switch name.lowercased() {
        case "practice 1": return "FP1"
        case "practice 2": return "FP2"
        case "practice 3": return "FP3"
        case "sprint qualifying", "sprint shootout": return "Sprint Quali"
        default: return name
        }
    }

    /// A session's result with its drivers (names, teams, colours).
    static func openF1Results(_ data: Data, drivers: Data?, kind: SportsRaceSession.Kind) -> [SportsRaceResult] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return [] }
        var people: [Int: JSON] = [:]
        if let drivers, let all = (try? JSONSerialization.jsonObject(with: drivers)) as? [JSON] {
            for driver in all { if let n = (driver["driver_number"] as? NSNumber)?.intValue { people[n] = driver } }
        }
        let rows: [SportsRaceResult] = list.compactMap { item in
            guard let number = (item["driver_number"] as? NSNumber)?.intValue else { return nil }
            let who = people[number]
            let name = who.flatMap { d -> String? in
                guard let first = d["first_name"] as? String, let last = d["last_name"] as? String else { return d["full_name"] as? String }
                return first + " " + last
            } ?? "#\(number)"
            let position = (item["position"] as? NSNumber)?.intValue
            let status: String? = (item["dsq"] as? Bool) == true ? "DSQ"
                : ((item["dns"] as? Bool) == true ? "DNS" : ((item["dnf"] as? Bool) == true ? "DNF" : nil))
            let duration = last(item["duration"])
            let gap = item["gap_to_leader"]
            var value: String?
            if status == nil {
                if position == 1 {
                    value = duration.map { kind == .race || kind == .sprint ? raceTime($0) : lapTime($0) }
                } else if let text = gap as? String {
                    value = text.capitalized
                } else if let seconds = last(gap) {
                    value = "+" + String(format: "%.3f", seconds)
                }
            }
            let points = (item["points"] as? NSNumber).flatMap { $0.doubleValue > 0 ? String(format: "%g", $0.doubleValue) : nil }
            return SportsRaceResult(
                position: position, name: name, number: String(number), team: who?["team_name"] as? String,
                teamColor: (who?["team_colour"] as? String).flatMap(hexColor), flag: nil, value: value,
                laps: (item["number_of_laps"] as? NSNumber)?.intValue, points: points, status: status)
        }
        return sortResults(rows)
    }

    // MARK: Formula 1: Jolpica (the championships)

    static func jolpicaDriversURL(year: Int) -> URL? { URL(string: "https://api.jolpi.ca/ergast/f1/\(year)/driverStandings.json") }
    static func jolpicaTeamsURL(year: Int) -> URL? { URL(string: "https://api.jolpi.ca/ergast/f1/\(year)/constructorStandings.json") }

    /// Drivers' and constructors' championships as a table (two groups).
    static func jolpicaStandings(leagueId: String, drivers: Data, teams: Data?) -> SportsStandings? {
        func lists(_ data: Data?) -> JSON? {
            guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return nil }
            return (((root["MRData"] as? JSON)?["StandingsTable"] as? JSON)?["StandingsLists"] as? [JSON])?.first
        }
        guard let driverList = lists(drivers)?["DriverStandings"] as? [JSON], !driverList.isEmpty else { return nil }
        let driverRows: [SportsStandingsRow] = driverList.enumerated().compactMap { index, item in
            guard let driver = item["Driver"] as? JSON, let id = driver["driverId"] as? String else { return nil }
            let name = [driver["givenName"] as? String, driver["familyName"] as? String].compactMap { $0 }.joined(separator: " ")
            let team = ((item["Constructors"] as? [JSON])?.first?["name"] as? String)
            return SportsStandingsRow(id: "driver:" + id, name: name, shortName: team.map { name + " · " + $0 } ?? name, logo: nil,
                                      pos: Int(item["position"] as? String ?? "") ?? index + 1,
                                      values: ["wins": item["wins"] as? String ?? "0", "points": item["points"] as? String ?? "0"])
        }
        var groups = [SportsStandingsGroup(name: "Drivers", rows: driverRows)]
        if let teamList = lists(teams)?["ConstructorStandings"] as? [JSON], !teamList.isEmpty {
            let teamRows: [SportsStandingsRow] = teamList.enumerated().compactMap { index, item in
                guard let team = item["Constructor"] as? JSON, let id = team["constructorId"] as? String,
                      let name = team["name"] as? String else { return nil }
                return SportsStandingsRow(id: "team:" + id, name: name, shortName: name, logo: nil,
                                          pos: Int(item["position"] as? String ?? "") ?? index + 1,
                                          values: ["wins": item["wins"] as? String ?? "0", "points": item["points"] as? String ?? "0"])
            }
            groups.append(SportsStandingsGroup(name: "Constructors", rows: teamRows))
        }
        return SportsStandings(leagueId: leagueId, kind: .racing, columns: racingColumns, groups: groups)
    }

    static let racingColumns = [SportsStandingsColumn(key: "wins", label: "W"), SportsStandingsColumn(key: "points", label: "PTS")]

    // MARK: MotoGP (its results API)

    static let motoGPBase = "https://api.motogp.pulselive.com/motogp/v1/results"

    static func motoGPSeasonsURL() -> URL? { URL(string: motoGPBase + "/seasons") }
    static func motoGPEventsURL(season: String) -> URL? { URL(string: motoGPBase + "/events?seasonUuid=\(season)") }
    static func motoGPCategoriesURL(season: String) -> URL? { URL(string: motoGPBase + "/categories?seasonUuid=\(season)") }
    static func motoGPSessionsURL(event: String, category: String) -> URL? {
        URL(string: motoGPBase + "/sessions?eventUuid=\(event)&categoryUuid=\(category)")
    }
    static func motoGPClassificationURL(session: String) -> URL? {
        URL(string: motoGPBase + "/session/\(session)/classification?test=false")
    }
    static func motoGPStandingsURL(season: String, category: String) -> URL? {
        URL(string: motoGPBase + "/standings?seasonUuid=\(season)&categoryUuid=\(category)")
    }

    /// The season's id for a year.
    static func motoGPSeason(_ data: Data, year: Int) -> String? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return nil }
        return list.first { ($0["year"] as? NSNumber)?.intValue == year }?["id"] as? String
    }

    /// The classes, MotoGP first: (id, "MotoGP").
    static func motoGPCategories(_ data: Data) -> [(id: String, name: String)] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return [] }
        return list.compactMap { item -> (id: String, name: String)? in
            guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
            return (id, name.replacingOccurrences(of: "™", with: ""))
        }
    }

    /// The season's race weekends (tests left out) as events: several days,
    /// no time; on while between its first and last day.
    static func motoGPEvents(_ data: Data, leagueId: String, now: Date = Date()) -> [SportsEvent] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return [] }
        return list.compactMap { item in
            guard (item["test"] as? Bool) != true, let id = item["id"] as? String,
                  let start = day(item["date_start"] as? String) else { return nil }
            let lastDay = day(item["date_end"] as? String) ?? start
            let end = lastDay.addingTimeInterval(24 * 3600 - 60)
            let finished = (item["status"] as? String)?.uppercased() == "FINISHED"
            let state: GameState = finished ? .post : (now >= start && now <= end ? .live : (now > end ? .post : .pre))
            let circuit = item["circuit"] as? JSON
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
            let title = titleCase((item["sponsored_name"] as? String)?.nilIfBlank ?? (item["name"] as? String) ?? "MotoGP")
            return SportsEvent(
                id: "motogp:\(id)", leagueId: leagueId, start: start, hasTime: false, state: state,
                title: title, subtitle: circuit?["name"] as? String,
                status: finished ? "Final" : nil, away: nil, home: nil, espnId: id,
                note: "Until " + formatter.string(from: lastDay), end: end,
                venue: circuit?["name"] as? String, city: circuit?["place"] as? String)
        }
    }

    /// A class's sessions of the weekend (warm-up and pre-qualifying left
    /// out): id, kind, name ("FP1", "Q2", "Sprint", "Race").
    static func motoGPSessions(_ data: Data) -> [SportsRaceSession] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [JSON] else { return [] }
        return list.compactMap { item -> SportsRaceSession? in
            guard let id = item["id"] as? String, let type = (item["type"] as? String)?.uppercased() else { return nil }
            let number = (item["number"] as? NSNumber)?.intValue
            let kind: SportsRaceSession.Kind
            let name: String
            switch type {
            case "FP": kind = .practice; name = "FP\(number ?? 1)"
            case "PR": kind = .practice; name = "Practice"
            case "Q": kind = .qualifying; name = "Q\(number ?? 1)"
            case "SPR": kind = .sprint; name = "Sprint"
            case "RAC": kind = .race; name = "Race"
            default: return nil
            }
            return SportsRaceSession(id: id, kind: kind, name: name, start: date(item["date"] as? String))
        }
        .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    /// A session's classification.
    static func motoGPClassification(_ data: Data, kind: SportsRaceSession.Kind) -> [SportsRaceResult] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
              let list = root["classification"] as? [JSON] else { return [] }
        let rows: [SportsRaceResult] = list.compactMap { item in
            guard let rider = item["rider"] as? JSON, let name = rider["full_name"] as? String else { return nil }
            let position = (item["position"] as? NSNumber)?.intValue
            let iso = (rider["country"] as? JSON)?["iso"] as? String
            let first = ((item["gap"] as? JSON)?["first"] as? String) ?? ""
            let raw = (item["status"] as? String)?.uppercased() ?? ""
            let status: String? = raw == "INSTND" || raw.isEmpty ? (position == nil ? "DNF" : nil)
                : (raw.contains("DNS") || raw == "NOTSTARTED" ? "DNS" : (raw.contains("DSQ") ? "DSQ" : (position == nil ? "DNF" : nil)))
            var value: String?
            if status == nil {
                if position == 1 {
                    value = kind == .race || kind == .sprint ? item["time"] as? String
                        : ((item["best_lap"] as? JSON)?["time"] as? String)
                } else if let seconds = Double(first), seconds > 0 {
                    value = "+" + String(format: "%.3f", seconds)
                } else if let laps = Int(((item["gap"] as? JSON)?["lap"] as? String) ?? ""), laps > 0 {
                    value = laps == 1 ? "+1 Lap" : "+\(laps) Laps"
                }
            }
            let points = (item["points"] as? NSNumber).flatMap { $0.doubleValue > 0 ? String(format: "%g", $0.doubleValue) : nil }
            return SportsRaceResult(
                position: position, name: name, number: (rider["number"] as? NSNumber).map { "\($0.intValue)" },
                team: (item["team"] as? JSON)?["name"] as? String, teamColor: nil, flag: iso.flatMap(flag),
                value: value, laps: (item["total_laps"] as? NSNumber)?.intValue, points: points, status: status)
        }
        return sortResults(rows)
    }

    /// A class's championship as a table group.
    static func motoGPStandings(_ data: Data, className: String) -> SportsStandingsGroup? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
              let list = root["classification"] as? [JSON], !list.isEmpty else { return nil }
        let rows: [SportsStandingsRow] = list.enumerated().compactMap { index, item in
            guard let rider = item["rider"] as? JSON, let name = rider["full_name"] as? String,
                  let id = rider["id"] as? String else { return nil }
            let team = (item["team"] as? JSON)?["name"] as? String
            let wins = (item["race_wins"] as? NSNumber)?.intValue
            return SportsStandingsRow(id: "rider:" + id, name: name, shortName: team.map { name + " · " + $0 } ?? name, logo: nil,
                                      pos: (item["position"] as? NSNumber)?.intValue ?? index + 1,
                                      values: ["wins": wins.map(String.init) ?? "–",
                                               "points": (item["points"] as? NSNumber).map { String(format: "%g", $0.doubleValue) } ?? "0"])
        }
        return SportsStandingsGroup(name: className, rows: rows)
    }

    // MARK: Helpers

    /// Classified first by place, then the rest (as they came).
    static func sortResults(_ rows: [SportsRaceResult]) -> [SportsRaceResult] {
        rows.enumerated().sorted { a, b in
            switch (a.element.position, b.element.position) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// 81.695 -> "1:21.695".
    static func lapTime(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let rest = seconds - Double(minutes * 60)
        return minutes > 0 ? String(format: "%d:%06.3f", minutes, rest) : String(format: "%.3f", rest)
    }

    /// 5038.209 -> "1:23:58.209".
    static func raceTime(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        let rest = seconds - Double(hours * 3600 + minutes * 60)
        return hours > 0 ? String(format: "%d:%02d:%06.3f", hours, minutes, rest) : String(format: "%d:%06.3f", minutes, rest)
    }

    /// The last number of a value that may be a list (qualifying: Q1–Q3).
    private static func last(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let list = value as? [Any] { return list.compactMap { ($0 as? NSNumber)?.doubleValue }.last }
        return nil
    }

    /// "F47600" -> 0xFFF47600.
    static func hexColor(_ text: String) -> UInt32? {
        let clean = text.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard clean.count == 6, let value = UInt32(clean, radix: 16) else { return nil }
        return 0xFF000000 | value
    }

    /// "ES" -> "🇪🇸".
    static func flag(_ iso: String) -> String? {
        let code = iso.uppercased()
        guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return nil }
        return String(code.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(Character.init))
    }

    /// "QATAR AIRWAYS GRAND PRIX OF QATAR" -> "Qatar Airways Grand Prix of Qatar".
    static func titleCase(_ text: String) -> String {
        let small: Set<String> = ["of", "the", "de", "del", "la", "di", "and"]
        return text.lowercased().split(separator: " ").enumerated().map { index, word in
            let w = String(word)
            if index > 0, small.contains(w) { return w }
            if w == "gp" || w == "motogp" { return w == "gp" ? "GP" : "MotoGP" }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        full.formatOptions = [.withInternetDateTime]
        return full.date(from: text)
    }

    /// "2026-11-27" as the Apple TV's day.
    static func day(_ text: String?) -> Date? {
        guard let text, text.count >= 10 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.date(from: String(text.prefix(10)))
    }
}
