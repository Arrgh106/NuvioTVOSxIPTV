import Foundation

/// Fork (Live TV step 17e): which of your channels shows a game, from your
/// own guide (EPG) and channel names, as Android's SportsMatcher: a
/// programme whose title names both teams around the kick-off, not a
/// replay or highlights show; a channel named after the game. Nothing is
/// asked anywhere: only your guide and playlist.
enum SportsGuideMatch {
    /// A game to find: its id, teams' names, league words and start.
    struct Game: Sendable {
        let id: String
        let strongA: [String]
        let weakA: [String]
        let strongB: [String]
        let weakB: [String]
        let leagueWords: [String]
        let start: Date
    }

    /// A channel that shows it: how sure (100 both teams named…), and the
    /// programme found.
    struct Hit: Hashable, Sendable {
        let channelID: Int
        let score: Int
        let title: String?
        let start: Date?
        let end: Date?
    }

    // MARK: Words

    /// " man utd " from "Man. Utd": lower case, no accents, "&" as "and",
    /// only letters and digits, one space between words and at both ends.
    static func norm(_ text: String) -> String {
        let folded = text.replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "&", with: " and ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split { !($0.isLetter || $0.isNumber) }
        return " " + words.joined(separator: " ") + " "
    }

    /// The whole word or phrase in a normalised text.
    static func has(_ text: String, _ term: String) -> Bool {
        let t = term.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2 else { return false }
        return text.contains(" " + t + " ")
    }

    /// A club's own words removed ("FC", "SV", "1. FC"…): "Köln", "Bremen".
    private static let clubBits: Set<String> = ["fc", "afc", "cf", "sc", "ac", "ss", "ssc", "as", "rc", "cd", "ca", "sv", "vfb", "vfl", "tsg", "1", "fsv", "bv", "ssv", "spvgg", "sg"]

    /// Other names the guides use (German and English), by the feed's name.
    static let aliases: [String: [String]] = [
        "manchester united": ["man utd", "man united"], "manchester city": ["man city"],
        "tottenham hotspur": ["tottenham", "spurs"], "wolverhampton wanderers": ["wolves"],
        "brighton and hove albion": ["brighton"], "newcastle united": ["newcastle"], "west ham united": ["west ham"],
        "paris saint germain": ["psg", "paris sg"], "inter milan": ["inter", "internazionale"], "ac milan": ["milan"],
        "atletico madrid": ["atletico"], "fc barcelona": ["barcelona", "barca"],
        "bayern munich": ["bayern", "fc bayern", "bayern munchen", "fc bayern munchen"],
        "borussia dortmund": ["dortmund", "bvb"], "borussia monchengladbach": ["gladbach", "monchengladbach", "bmg"],
        "bayer leverkusen": ["leverkusen", "bayer 04"], "eintracht frankfurt": ["frankfurt", "sge"],
        "fc cologne": ["koln", "1 fc koln", "fc koln", "cologne"], "hamburg sv": ["hsv", "hamburger sv", "hamburg"],
        "werder bremen": ["bremen", "werder"], "vfb stuttgart": ["stuttgart"], "rb leipzig": ["leipzig", "rasenballsport leipzig"],
        "union berlin": ["union berlin", "1 fc union berlin"], "tsg hoffenheim": ["hoffenheim"], "sc freiburg": ["freiburg"],
        "fc augsburg": ["augsburg"], "mainz": ["mainz 05", "fsv mainz"], "vfl wolfsburg": ["wolfsburg"],
        "st pauli": ["fc st pauli"], "fc heidenheim": ["heidenheim"], "hertha berlin": ["hertha", "hertha bsc"],
        "schalke 04": ["schalke"], "fortuna dusseldorf": ["dusseldorf", "fortuna"], "hannover 96": ["hannover"],
        "1 fc nurnberg": ["nurnberg", "nuremberg"], "karlsruher sc": ["karlsruhe", "ksc"],
        "1 fc kaiserslautern": ["kaiserslautern"], "sv darmstadt 98": ["darmstadt"],
    ]

    /// "1899", "1904": a year in a club's name.
    static func isYear(_ word: String) -> Bool {
        word.count == 4 && word.allSatisfy(\.isNumber) && (1850...2030).contains(Int(word) ?? 0)
    }

    /// A team's names: strong (the full name, its name without the club's
    /// words, the nick, other known names) and weak (its town).
    static func names(fullName: String, name: String, location: String?, football: Bool) -> (strong: [String], weak: [String]) {
        var strong: [String] = []
        func add(_ value: String) {
            let n = norm(value).trimmingCharacters(in: .whitespaces)
            if n.count >= 3, !strong.contains(n) { strong.append(n) }
        }
        add(fullName)
        add(name)
        if football {
            for value in [fullName, name] {
                let words = norm(value).split(separator: " ").map(String.init).filter { !clubBits.contains($0) }
                add(words.joined(separator: " "))
            }
            // Without the founding year: OpenLigaDB's "TSG 1899 Hoffenheim
            // II" is "TSG Hoffenheim II" in titles (two digits stay:
            // "Schalke 04", "Hannover 96").
            for value in [fullName, name] {
                let words = norm(value).split(separator: " ").map(String.init)
                let kept = words.filter { !isYear($0) }
                guard kept.count < words.count, !kept.isEmpty else { continue }
                add(kept.joined(separator: " "))
                add(kept.filter { !clubBits.contains($0) }.joined(separator: " "))
            }
        }
        for key in [fullName, name] {
            for alias in aliases[norm(key).trimmingCharacters(in: .whitespaces)] ?? [] { add(alias) }
        }
        var weak: [String] = []
        if let location {
            let n = norm(location).trimmingCharacters(in: .whitespaces)
            if n.count >= 3, !strong.contains(n) { weak.append(n) }
        }
        return (strong, weak)
    }

    /// Not the game live: replays, highlights, magazines (English and German).
    static let notLiveWords = [
        "highlights", "highlight", "replay", "classic", "classics", "rewind", "recap", "review", "reaction", "condensed",
        "extended", "best of", "encore", "re air", "reair", "magazine", "preview show", "match of the day", "motd",
        "repeat", "rerun", "re run", "as live", "wiederholung", "zusammenfassung", "die tore", "alle tore", "alle spiele alle tore",
        "magazin", "klassiker", "relive", "re live", "nachbericht", "spieltag analyse", "in voller lange",
    ]

    // MARK: Scoring

    /// How surely a programme shows the game (0: not): both teams named
    /// 100, one surely and the other's town 90, one team with the league 58;
    /// it must start within an hour after kick-off (and not end in its first
    /// quarter of an hour); 10 off when it starts far from the kick-off; a
    /// replay, highlights or a magazine never.
    static func score(_ game: Game, title rawTitle: String, start: Date, end: Date) -> Int {
        guard start <= game.start.addingTimeInterval(60 * 60), end >= game.start.addingTimeInterval(15 * 60),
              end.timeIntervalSince(start) < 6 * 3600 else { return 0 }
        let title = norm(rawTitle)
        if notLiveWords.contains(where: { has(title, $0) }) { return 0 }
        let strongA = game.strongA.contains { has(title, $0) }, strongB = game.strongB.contains { has(title, $0) }
        let weakA = game.weakA.contains { has(title, $0) }, weakB = game.weakB.contains { has(title, $0) }
        var score: Int
        if strongA && strongB {
            score = 100
        } else if (strongA && weakB) || (weakA && strongB) {
            score = 90
        } else if (strongA || strongB) && game.leagueWords.contains(where: { has(title, $0) }) {
            score = 58
        } else {
            return 0
        }
        if start < game.start.addingTimeInterval(-80 * 60) || start > game.start.addingTimeInterval(25 * 60) { score -= 10 }
        return score
    }

    /// A channel named after the game ("Bundesliga 03: Dortmund v
    /// Leverkusen"): 95.
    static func nameScore(_ game: Game, channel: String) -> Int {
        let name = norm(channel.replacingOccurrences(of: "+", with: " plus "))
        let a = game.strongA.contains { has(name, $0) }, b = game.strongB.contains { has(name, $0) }
        return a && b ? 95 : 0
    }

    /// "4K", "FHD", "HD", "SD" from a channel's name (best first: 4, 3, 2, 1;
    /// unknown 2).
    static func quality(_ channel: String) -> Int {
        let n = norm(channel)
        if has(n, "4k") || has(n, "uhd") || has(n, "2160") { return 4 }
        if has(n, "fhd") || has(n, "1080") { return 3 }
        if has(n, "sd") || has(n, "480") || has(n, "576") { return 1 }
        return 2
    }

    /// The channels for a game, best first: how sure, your favourites, the
    /// better picture, the shorter name; 24 at most (your region's are
    /// put first after, see `SportsChannelMatcher.channels(for:)`).
    static func ranked(_ hits: [Hit], names: [Int: String], favorites: Set<Int>) -> [Hit] {
        var best: [Int: Hit] = [:]
        for hit in hits where hit.score > (best[hit.channelID]?.score ?? 0) { best[hit.channelID] = hit }
        func band(_ score: Int) -> Int { score >= 80 ? 2 : (score >= 55 ? 1 : 0) }
        return best.values.sorted { a, b in
            let fa = favorites.contains(a.channelID) ? 1 : 0, fb = favorites.contains(b.channelID) ? 1 : 0
            let qa = quality(names[a.channelID] ?? ""), qb = quality(names[b.channelID] ?? "")
            let la = (names[a.channelID] ?? "").count, lb = (names[b.channelID] ?? "").count
            return (band(a.score), fa, a.score, qa, -la) > (band(b.score), fb, b.score, qb, -lb)
        }.prefix(24).map { $0 }
    }
}
