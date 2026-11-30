import Foundation

/// Fork (Live TV step 17d): clubs' names in the Apple TV's language, where
/// known (ESPN names them in English: "FC Cologne", "Bayern Munich"):
/// - German: the clubs of the 1., 2. and 3. Liga as OpenLigaDB names them
///   ("1. FC Köln" / "Köln"), matched to ESPN's once by their names (and the
///   names guides use, "Köln" for "Cologne");
/// - every other club and language: Wikidata's name in that language, found
///   from the club's English Wikipedia article (or Wikidata's search) and
///   only when Wikidata knows it as a sports club;
/// - else ESPN's.
enum SportsTeamNaming {
    struct Name: Codable, Hashable, Sendable {
        let full: String
        let short: String?
    }

    // MARK: OpenLigaDB (German clubs)

    /// A league's clubs this season (getavailableteams).
    static func openLigaTeamsURL(_ shortcut: String, season: Int) -> URL? {
        URL(string: "https://api.openligadb.de/getavailableteams/\(shortcut)/\(season)")
    }

    static func parseOpenLigaTeams(_ data: Data) -> [Name] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list.compactMap { team in
            guard let full = (team["teamName"] as? String)?.trimmingCharacters(in: .whitespaces), !full.isEmpty else { return nil }
            let short = (team["shortName"] as? String)?.trimmingCharacters(in: .whitespaces)
            // "S04" isn't a name ("HSV", "BVB" are).
            return Name(full: full, short: short.flatMap { $0.isEmpty || (isCode($0) && $0.contains(where: \.isNumber)) ? nil : $0 })
        }
    }

    /// "S04", "BVB", "TSG": capitals and digits only.
    static func isCode(_ text: String) -> Bool {
        text.count <= 4 && text.allSatisfy { $0.isUppercase || $0.isNumber }
    }

    /// The OpenLigaDB club that is ESPN's: all of one name's words in the
    /// other (theirs, the club's other names), a second team never the
    /// first; nil unless one clearly fits.
    static func germanName(fullName: String, name: String, in clubs: [Name]) -> Name? {
        var ours = [fullName, name]
        for key in [fullName, name] {
            ours += SportsGuideMatch.aliases[SportsGuideMatch.norm(key).trimmingCharacters(in: .whitespaces)] ?? []
        }
        // How well: every word of one name in the other, then the most
        // words shared, then the fewest of theirs left over ("1. FC Köln"
        // before "Viktoria Köln" for "Köln").
        var best: (club: Name, rank: [Int])?
        var tied = false
        for club in clubs {
            let theirs = SportsAPIFootball.words(club.full)
            var rank: [Int]?
            for name in ours where SportsAPIFootball.nameScore(name, club.full) >= 0.99 {
                let mine = SportsAPIFootball.words(name)
                let candidate = [mine.intersection(theirs).count, -theirs.subtracting(mine).count]
                if rank == nil || candidate.lexicographicallyPrecedes(rank!) == false { rank = candidate }
            }
            guard let rank else { continue }
            if let current = best, current.rank == rank {
                tied = true
            } else if best == nil || best!.rank.lexicographicallyPrecedes(rank) {
                best = (club, rank)
                tied = false
            }
        }
        return tied ? nil : best?.club
    }

    // MARK: Wikidata (other clubs and languages)

    /// The club's English article: its Wikidata item.
    static func articleURL(_ title: String) -> URL? { SportsVenues.pageURL(title) }

    /// Items named so (for a club without an article under that name).
    static func searchURL(_ name: String) -> URL? { SportsVenues.searchURL(name) }

    /// Items' kinds and their names in a language (and English).
    static func labelsURL(_ ids: [String], language: String) -> URL? {
        var parts = URLComponents(string: "https://www.wikidata.org/w/api.php")
        parts?.queryItems = [
            .init(name: "action", value: "wbgetentities"), .init(name: "ids", value: ids.prefix(10).joined(separator: "|")),
            .init(name: "props", value: "labels|claims"), .init(name: "languages", value: language),
            .init(name: "format", value: "json"),
        ]
        return parts?.url
    }

    /// Kinds of sports club (Wikidata): football clubs and teams of the
    /// other sports.
    static let clubKinds: Set<String> = [
        "Q476028", "Q847017", "Q12973014", "Q13393265", "Q4498974", "Q17156793", "Q13027888", "Q28140340",
        "Q103229495", "Q15944511", "Q1194951",
    ]

    /// The first item (in the order given) that is a sports club, its name
    /// in the language and its short name there (P1813), when it has one.
    static func clubName(_ data: Data, ids: [String], language: String) -> Name? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entities = root["entities"] as? [String: Any] else { return nil }
        for id in ids {
            guard let item = entities[id] as? [String: Any], let claims = item["claims"] as? [String: Any] else { continue }
            let kinds = (claims["P31"] as? [[String: Any]] ?? []).compactMap {
                ((($0["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any])?["id"] as? String
            }
            guard !Set(kinds).isDisjoint(with: clubKinds) else { continue }
            guard let label = ((item["labels"] as? [String: Any])?[language] as? [String: Any])?["value"] as? String,
                  !label.isEmpty else { return nil }
            let short = (claims["P1813"] as? [[String: Any]] ?? []).compactMap { statement -> String? in
                guard let value = (((statement["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any]),
                      value["language"] as? String == language else { return nil }
                return value["text"] as? String
            }.first
            return Name(full: label, short: short.flatMap { isCode($0) ? nil : $0 })
        }
        return nil
    }

    /// The short name to show: the found one; else ESPN's when it's not an
    /// English word of ESPN's full name the language renames ("Cologne"
    /// of "FC Cologne"); else the found full name's last words.
    static func short(found: Name, espnFull: String, espnShort: String) -> String {
        if let short = found.short, !short.isEmpty { return short }
        let english = SportsAPIFootball.words(espnFull), shortWords = SportsAPIFootball.words(espnShort)
        let renamed = SportsAPIFootball.words(found.full)
        // ESPN's short name still in the new full name ("Bayern"): keep it.
        if !shortWords.isEmpty, shortWords.isSubset(of: renamed) { return espnShort }
        // An English word the language changed: the new name without the
        // club's words ("1. FC Köln" -> "Köln").
        if !shortWords.isEmpty, shortWords.isSubset(of: english) {
            let stripped = SportsGuideMatch.norm(found.full).split(separator: " ").map(String.init)
            let kept = found.full.split(separator: " ").map(String.init).filter { word in
                let n = SportsGuideMatch.norm(word).trimmingCharacters(in: .whitespaces)
                return !n.isEmpty && !clubWords.contains(n) && !(Int(n) != nil)
            }
            if !kept.isEmpty, kept.count < stripped.count { return kept.joined(separator: " ") }
            return found.full
        }
        return espnShort
    }

    /// A club's own words, not its name ("FC", "SV", "1.").
    static let clubWords: Set<String> = [
        "fc", "afc", "cf", "sc", "ac", "ss", "ssc", "as", "rc", "cd", "ca", "sv", "vfb", "vfl", "tsg", "fsv", "bv", "ssv",
        "spvgg", "sg", "tsv", "fk", "sk", "if", "bk", "ff", "kv", "rsc", "sl", "sd", "ud", "club", "de", "e", "v",
    ]
}
