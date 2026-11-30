import Foundation

/// Fork (Live TV step 17e): where a channel is from, by what its name and
/// group say ("DE: DAZN 1", "PT| SPORT TV", "[UK] Sky Sports", group
/// "DE| SKY GO SPORT VIP"), as Android's ChannelRegions: a game's channels
/// from your region or language first, the others one press away.
enum SportsChannelRegions {
    /// Languages, by the words that mark them at the start of a name, in a
    /// tag or a group.
    static let languageWords: [(code: String, words: [String])] = [
        ("de", ["de", "ger", "germany", "german", "deutsch", "deutschland", "at", "austria", "osterreich", "ch", "swiss", "schweiz"]),
        ("es", ["es", "esp", "spain", "spanish", "espanol", "latino", "latin", "latam", "mx", "mexico", "argentina", "deportes"]),
        ("fr", ["fr", "fra", "france", "french", "francais"]),
        ("it", ["it", "ita", "italy", "italia", "italian", "italiano"]),
        ("pt", ["pt", "por", "portugal", "portuguese", "br", "brasil", "brazil"]),
        ("nl", ["nl", "netherlands", "dutch", "nederland"]),
        ("pl", ["pl", "poland", "polish", "polska"]),
        ("tr", ["tr", "turkey", "turkish", "turkiye"]),
        ("ar", ["arabic", "arab", "mena"]),
        ("ru", ["ru", "russia", "russian"]),
        ("rs", ["rs", "srb", "serbia", "exyu", "ex yu", "balkan"]),
    ]

    /// English-speaking regions.
    static let regionWords: [(code: String, words: [String])] = [
        ("UK", ["uk", "gb", "united kingdom", "britain", "england", "scotland"]),
        ("IE", ["ie", "ireland", "irish", "irl"]),
        ("US", ["us", "usa", "united states"]),
        ("CA", ["ca", "canada"]),
        ("AU", ["au", "aus", "australia", "nz", "new zealand"]),
    ]

    static let english = "EN"

    /// The choices (Settings → Sports): "" all, a region, "lang:xx".
    static let choices: [(code: String, name: String)] = [
        ("", "All Regions"), (english, "English (UK, US, Ireland, Canada, Australia)"),
        ("UK", "United Kingdom"), ("US", "United States"), ("IE", "Ireland"), ("CA", "Canada"), ("AU", "Australia & New Zealand"),
        ("lang:de", "German"), ("lang:es", "Spanish"), ("lang:fr", "French"), ("lang:it", "Italian"), ("lang:pt", "Portuguese"),
        ("lang:nl", "Dutch"), ("lang:pl", "Polish"), ("lang:tr", "Turkish"), ("lang:ar", "Arabic"), ("lang:ru", "Russian"),
        ("lang:rs", "Serbian & Balkan"),
    ]

    static func name(_ code: String) -> String { choices.first { $0.code == code }?.name ?? code }

    /// The Apple TV's language as a choice (English: the English regions).
    static var deviceChoice: String { choice(language: Locale.preferredLanguages.first ?? "en") }

    static func choice(language: String) -> String {
        let code = String(language.prefix(2)).lowercased()
        if code == "en" { return english }
        return languageWords.contains { $0.code == code } ? "lang:" + code : ""
    }

    /// The start of a name before ":" or "|" ("DE: DAZN 1" -> " de "), or
    /// a blank when there's none.
    private static func prefix(_ name: String) -> String {
        guard let mark = name.firstIndex(where: { $0 == ":" || $0 == "|" }) else { return " " }
        return SportsGuideMatch.norm(String(name[..<mark].prefix(16)))
    }

    /// Tags in brackets ("[DE]", "(UK)").
    private static func tags(_ name: String) -> String {
        var found: [String] = []
        var current: String?
        for ch in name {
            if ch == "[" || ch == "(" { current = "" } else if ch == "]" || ch == ")" {
                if let tag = current, (2...3).contains(tag.count), tag.allSatisfy(\.isLetter) { found.append(tag) }
                current = nil
            } else if current != nil { current?.append(ch) }
        }
        return SportsGuideMatch.norm(found.joined(separator: " "))
    }

    /// Where a channel says it's from: "lang:xx", a region ("UK"…), or nil.
    /// The name says it first, then the group (its start, as "DE| SPORT").
    static func code(name rawName: String, group rawGroup: String?) -> String? {
        // "ᴰᴱ", "ᴴᴰ": superscript letters read as plain ones.
        let name = rawName.precomposedStringWithCompatibilityMapping
        let group = rawGroup?.precomposedStringWithCompatibilityMapping
        let start = prefix(name), tag = tags(name)
        let groupStart = group.map(prefix) ?? " "
        let groupAll = group.map(SportsGuideMatch.norm) ?? " "
        func says(_ words: [String], whole: Bool) -> Bool {
            words.contains { word in
                SportsGuideMatch.has(start, word) || SportsGuideMatch.has(tag, word) || SportsGuideMatch.has(groupStart, word)
                    || (whole && word.count > 3 && SportsGuideMatch.has(groupAll, word))
            }
        }
        // The channel's own name decides before its group.
        for (code, words) in languageWords where words.contains(where: { SportsGuideMatch.has(start, $0) || SportsGuideMatch.has(tag, $0) }) {
            return "lang:" + code
        }
        for (code, words) in regionWords where words.contains(where: { SportsGuideMatch.has(start, $0) || SportsGuideMatch.has(tag, $0) }) {
            return code
        }
        for (code, words) in languageWords where says(words, whole: true) { return "lang:" + code }
        for (code, words) in regionWords where says(words, whole: true) { return code }
        return nil
    }

    /// A channel from `code` belongs to `choice`.
    static func includes(_ code: String?, choice: String) -> Bool {
        if choice.isEmpty { return true }
        guard let code else { return false }
        if choice == english { return regionWords.contains { $0.code == code } }
        return code == choice
    }

    /// Words saying only which copy of a channel it is.
    static let copyWords: Set<String> = [
        "4k", "uhd", "2160", "2160p", "3840p", "fhd", "1080", "1080p", "1080i", "hd", "720", "720p", "sd", "480", "576",
        "hevc", "h265", "h264", "50fps", "60fps", "fps", "backup", "alt", "raw", "web", "vip",
    ]

    /// The same channel's copies share this ("DE: DAZN 1 HD", "DE: DAZN 1
    /// RAW (WEB 1080)" -> "de dazn 1"); another country's don't.
    static func copyKey(_ name: String) -> String {
        SportsGuideMatch.norm(name.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "+", with: " plus "))
            .split(separator: " ").map(String.init).filter { !copyWords.contains($0) }.joined(separator: " ")
    }
}
