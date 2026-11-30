import Foundation

/// Fork (Live TV step 17g): a finished game's highlights, short summaries
/// from YouTube in the Apple TV's language (a German one gets ZDF, DAZN,
/// Sky… for every league). Found with YouTube's own search (no key), kept
/// only when a broadcaster or a verified channel uploaded it after kick-off,
/// both clubs are in the title, the score in it (if any) is the game's, and
/// it's 1 to 20 minutes long. Android's source (nuvio-data) is gone, so no
/// port.
/// Pure: the parsing and the choice, tested in Tests/LiveTVLogic.
enum SportsHighlights {
    /// A highlights video. `published`: about when (YouTube says "2 hours
    /// ago" only).
    struct Video: Codable, Hashable, Sendable, Identifiable {
        let id: String
        let title: String
        let channel: String
        let seconds: Int
        let published: Date
        /// 0 a broadcaster, 1 the league's or a club's channel, 2 another
        /// (re-uploads); nil from before it was kept (counts as 2).
        var rank: Int? = nil

        var thumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg") }

        /// "8:42".
        var length: String {
            seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
    }

    /// One search result as YouTube gives it.
    struct Found: Hashable, Sendable {
        var id: String
        var title: String
        var channel: String
        var verified: Bool
        var live: Bool
        var length: String?
        var age: String?
    }

    /// A team's names in titles: strong (club names, aliases, in your
    /// language too) and weak (the town).
    struct Names: Sendable {
        var strong: [String]
        var weak: [String]
    }

    /// Games that ended in the last week only.
    static let window: TimeInterval = 7 * 24 * 3600
    /// Found videos kept two weeks.
    static let keep: TimeInterval = 14 * 24 * 3600
    /// Uploaded within four days of kick-off.
    static let uploadWindow: TimeInterval = 4 * 24 * 3600
    static let maxShown = 8

    // MARK: Asking

    static let searchURL = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")!

    /// "Freiburg Leipzig Highlights".
    static func query(home: String, away: String) -> String { "\(home) \(away) Highlights" }

    /// The searches: the clubs, then with the league too (broadcasters name
    /// it, so their videos come up more surely).
    static func queries(home: String, away: String, league: String?) -> [String] {
        var out = [query(home: home, away: away)]
        if let league = league?.trimmingCharacters(in: .whitespaces), !league.isEmpty {
            out.append("\(home) \(away) \(league) Highlights")
        }
        return out
    }

    /// Several answers as one list: each video once, the first search's
    /// order first.
    static func merge(_ lists: [[Found]]) -> [Found] {
        var seen: Set<String> = []
        return lists.flatMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    /// The search's body: the web client in your language and country.
    static func body(query: String, language: String, region: String) -> Data {
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20250101.00.00",
                                   "hl": language, "gl": region]],
            "query": query,
        ]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    // MARK: Reading

    /// Every video in the answer (in YouTube's order).
    static func parse(_ data: Data) -> [Found] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var out: [Found] = []
        var seen: Set<String> = []
        func text(_ value: Any?) -> String? {
            guard let dict = value as? [String: Any] else { return nil }
            if let simple = dict["simpleText"] as? String { return simple }
            if let runs = dict["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
            return nil
        }
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                if let video = dict["videoRenderer"] as? [String: Any], let id = video["videoId"] as? String,
                   seen.insert(id).inserted {
                    let styles = (video["ownerBadges"] as? [[String: Any]] ?? []).compactMap {
                        ($0["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String
                    }
                    let badges = (video["badges"] as? [[String: Any]] ?? []).compactMap {
                        ($0["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String
                    }
                    out.append(Found(
                        id: id, title: text(video["title"]) ?? "", channel: text(video["ownerText"]) ?? "",
                        verified: styles.contains { $0.contains("VERIFIED") },
                        live: badges.contains { $0.contains("LIVE") } || video["lengthText"] == nil,
                        length: text(video["lengthText"]), age: text(video["publishedTimeText"])))
                }
                for item in dict.values { walk(item) }
            } else if let list = value as? [Any] {
                for item in list { walk(item) }
            }
        }
        walk(root)
        return out
    }

    /// "8:42" or "1:02:03" in seconds.
    static func seconds(_ length: String) -> Int? {
        let parts = length.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    /// Units of "2 hours ago" in the languages YouTube answers in (the
    /// word's start; "an" alone).
    private static let units: [(TimeInterval, [String])] = [
        (1, ["sec", "sek", "seg", "second", "s"]),
        (60, ["min"]),
        (3600, ["hour", "stunde", "std", "hora", "ora", "ore", "heure", "uur", "h"]),
        (86400, ["day", "tag", "dia", "giorn", "jour", "dag", "gun", "d"]),
        (7 * 86400, ["week", "woche", "semana", "settiman", "semaine"]),
        (30 * 86400, ["month", "monat", "mes", "mois", "maand", "ay"]),
        (365 * 86400, ["year", "jahr", "ano", "anno", "anni", "an", "ans", "jaar", "yil"]),
    ]

    /// "vor 2 Stunden", "2 hours ago", "hace 1 día": how long ago (at
    /// least) and the unit (it can be up to one more). Nil for a stream
    /// ("Streamed…") or what isn't understood.
    static func age(_ text: String) -> (ago: TimeInterval, unit: TimeInterval)? {
        let words = SportsGuideMatch.norm(text).split(separator: " ").map(String.init)
        guard !words.contains(where: { $0.contains("stream") || $0.contains("transmit") || $0.contains("diffus") }),
              let index = words.firstIndex(where: { Int($0) != nil }), let count = Int(words[index]) else { return nil }
        for word in words[(index + 1)...] {
            for (unit, starts) in units where starts.contains(where: { word == $0 || ($0.count >= 3 && word.hasPrefix($0)) }) {
                return (TimeInterval(count) * unit, unit)
            }
        }
        return nil
    }

    /// The scores in a title ("2-1", "2:1", "2 – 1"), as pairs.
    static func scores(in title: String) -> [(Int, Int)] {
        guard let regex = try? NSRegularExpression(pattern: "(?<![0-9.])([0-9]{1,2})\\s*[-:–]\\s*([0-9]{1,2})(?![0-9])") else { return [] }
        let range = NSRange(title.startIndex..., in: title)
        return regex.matches(in: title, range: range).compactMap { match in
            guard let a = Range(match.range(at: 1), in: title).flatMap({ Int(title[$0]) }),
                  let b = Range(match.range(at: 2), in: title).flatMap({ Int(title[$0]) }),
                  a <= 12, b <= 12 else { return nil }
            return (a, b)
        }
    }

    // MARK: Choosing

    /// Not highlights: live streams, watch-alongs, video games, previews,
    /// talk (whole words, any of the languages). "Live" alone is not one:
    /// "Highlights mit Live-Kommentar" are; a stream has YouTube's mark.
    static let notWanted = [
        "livestream", "live stream", "en vivo", "en direct", "in diretta", "watchalong", "watch along", "watchparty", "watch party", "efootball", "pes", "ea fc",
        "ea sports fc", "fc 25", "fc 26", "fc 27", "fifa 23", "fifa 24", "fifa 25", "gameplay", "simulation", "prediction",
        "prognose", "vorschau", "preview", "pressekonferenz", "press conference", "conferenza stampa", "rueda de prensa",
        "conference de presse", "pk", "interview", "interviews", "stimmen", "podcast", "reaction", "reaktion", "talk",
        "fan cam", "fancam", "stadium vlog", "vlog", "full match",
        "ganzes spiel", "partido completo", "partita completa",
    ]

    /// Another team than the men's first: women's, youth, reserves (unless
    /// one of the two is such a team: "Hoffenheim II").
    static let otherTeams = [
        "frauen", "women", "womens", "wsl", "femenino", "femminile", "feminine", "feminin", "damen", "ladies",
        "u17", "u18", "u19", "u20", "u21", "u23", "ii",
    ]

    /// Who shows the summaries in a language (the channel's name), first.
    static let broadcasters: [String: [String]] = [
        "de": ["sportstudio", "zdf", "dazn", "sky sport", "prime video sport", "sportschau", "rtl sport", "sat 1",
               "magentasport", "magenta sport", "sport1", "ran", "orf sport", "srf sport", "blue sport"],
        "en": ["sky sports", "tnt sports", "bbc sport", "cbs sports", "nbc sports", "espn", "dazn", "bein sports",
               "prime video sport", "peacock", "fox soccer", "tsn"],
        "es": ["dazn", "movistar", "gol", "espn", "laliga", "tudn", "bein sports"],
        "it": ["dazn", "sky sport", "mediaset", "rai sport", "prime video sport"],
        "fr": ["canal", "bein sports", "dazn", "rmc sport", "l equipe", "prime video sport", "ligue 1"],
        "nl": ["espn", "ziggo sport", "viaplay", "nos sport"],
        "pt": ["sport tv", "dazn", "espn", "tnt sports", "globo", "cazetv", "benfica tv"],
        "tr": ["bein sports", "trt spor", "s sport", "a spor"],
    ]

    /// The videos worth showing, best first: a broadcaster in your language
    /// (its channel may lack YouTube's badge: Sky, DAZN), then the league's
    /// and the clubs' own channels; other verified ones (mostly re-uploads)
    /// only when none of those has one. `score`: the game's (home, away),
    /// nil for none.
    static func pick(_ found: [Found], home: Names, away: Names, start: Date, score: (Int, Int)?, women: Bool,
                     leagueWords: [String], language: String, now: Date) -> [Video] {
        let ours = (broadcasters[language] ?? broadcasters["en"] ?? []).map { SportsGuideMatch.norm($0).trimmingCharacters(in: .whitespaces) }
        let league = leagueWords.map { SportsGuideMatch.norm($0).trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 3 }
        let ownNames = (home.strong + away.strong).map { " \($0) " }
        let excluded = otherTeams.filter { word in !ownNames.contains { SportsGuideMatch.has($0, word) } }
        var ranked: [(rank: Int, order: Int, video: Video)] = []
        for (order, item) in found.enumerated() {
            let channel = SportsGuideMatch.norm(item.channel)
            let broadcaster = ours.contains { SportsGuideMatch.has(channel, $0) }
            guard item.verified || broadcaster, !item.live, let lengthText = item.length, let seconds = seconds(lengthText),
                  (60...20 * 60).contains(seconds), let age = item.age.flatMap(Self.age) else { continue }
            // Uploaded after kick-off (as far as "2 days ago" tells) and
            // within a few days of it: not last season's meeting.
            let latest = now.addingTimeInterval(-age.ago), earliest = now.addingTimeInterval(-age.ago - age.unit)
            guard latest >= start, earliest <= start.addingTimeInterval(uploadWindow) else { continue }
            let title = SportsGuideMatch.norm(item.title)
            guard !notWanted.contains(where: { SportsGuideMatch.has(title, $0) }) else { continue }
            if !women, excluded.contains(where: { SportsGuideMatch.has(title, $0) || SportsGuideMatch.has(channel, $0) }) { continue }
            let a = home.strong.contains { SportsGuideMatch.has(title, $0) }, b = away.strong.contains { SportsGuideMatch.has(title, $0) }
            let weakA = home.weak.contains { SportsGuideMatch.has(title, $0) }, weakB = away.weak.contains { SportsGuideMatch.has(title, $0) }
            guard (a && b) || (a && weakB) || (weakA && b) else { continue }
            if let score {
                let said = scores(in: item.title)
                if !said.isEmpty, !said.contains(where: { ($0.0 == score.0 && $0.1 == score.1) || ($0.0 == score.1 && $0.1 == score.0) }) {
                    continue
                }
            }
            let rank: Int
            if broadcaster {
                rank = 0
            } else if league.contains(where: { SportsGuideMatch.has(channel, $0) })
                        || (home.strong + away.strong).contains(where: { SportsGuideMatch.has(channel, $0) }) {
                rank = 1
            } else {
                rank = 2
            }
            ranked.append((rank, order, Video(id: item.id, title: item.title, channel: item.channel, seconds: seconds,
                                              published: latest, rank: rank)))
        }
        return best(ranked.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map { $0.video })
    }

    /// Re-uploads only when no broadcaster, league or club has a video;
    /// at most `maxShown`.
    static func best(_ videos: [Video]) -> [Video] {
        let official = videos.contains { ($0.rank ?? 2) < 2 }
        return Array(videos.filter { !official || ($0.rank ?? 2) < 2 }.prefix(maxShown))
    }

    /// A team's names for titles: ESPN's (with the known aliases) and the
    /// ones in your language.
    static func names(fullName: String, name: String, location: String?, local: [String]) -> Names {
        var found = SportsGuideMatch.names(fullName: fullName, name: name, location: location, football: true)
        for value in local {
            let more = SportsGuideMatch.names(fullName: value, name: value, location: nil, football: true)
            for word in more.strong where !found.strong.contains(word) { found.strong.append(word) }
        }
        return Names(strong: found.strong, weak: found.weak.filter { !found.strong.contains($0) })
    }
}
