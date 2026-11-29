import Foundation

/// One line of a game's live ticker: "67' · Goal! Freiburg 2, RB Leipzig 2…".
struct SportsTickerLine: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable {
        case goal, ownGoal, penaltyGoal, penaltyMiss, yellow, red, yellowRed, sub
        case shot, woodwork, corner, foul, offside, video, whistle, other
    }

    /// ESPN's sequence: the order in the game.
    let id: Int
    /// "67'", "90'+3'"; empty before and after the game.
    let minute: String
    let text: String
    let kind: Kind
    /// The home team's (true), the away team's (false), neither (nil).
    let home: Bool?

    /// Goals and cards stand out.
    var isGoal: Bool { [.goal, .ownGoal, .penaltyGoal].contains(kind) }
    var isCard: Bool { [.yellow, .red, .yellowRed].contains(kind) }
}

/// Fork (Live TV step 17i): ESPN's commentary of a football game, in the
/// summary the game's page asks for anyway (every 30 s while it's on): the
/// Overview shows it instead of the odds once the game has started. Only
/// where ESPN writes a real ticker (the big leagues); where it repeats the
/// key events only (2. Bundesliga, Süper Lig) there is none. English, as
/// ESPN writes it. Pure, tested in Tests/LiveTVLogic.
enum SportsTicker {
    private typealias JSON = [String: Any]

    /// The ticker, newest first; empty when ESPN has no real one.
    /// `homeNames` / `awayNames`: the teams' names as ESPN gives them.
    static func lines(_ root: [String: Any], homeNames: [String], awayNames: [String]) -> [SportsTickerLine] {
        let commentary = root["commentary"] as? [JSON] ?? []
        let keyEvents = root["keyEvents"] as? [JSON] ?? []
        guard commentary.count > keyEvents.count else { return [] }
        let home = Set(homeNames.map(fold).filter { !$0.isEmpty })
        let away = Set(awayNames.map(fold).filter { !$0.isEmpty })
        var out: [SportsTickerLine] = []
        for (index, item) in commentary.enumerated() {
            guard let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                continue
            }
            let play = item["play"] as? JSON
            let type = play?["type"] as? JSON
            let slug = (type?["type"] as? String) ?? (type?["text"] as? String) ?? ""
            let team = ((play?["team"] as? JSON)?["displayName"] as? String).map(fold)
            let side: Bool? = team.flatMap { home.contains($0) ? true : (away.contains($0) ? false : nil) }
            let minute = ((item["time"] as? JSON)?["displayValue"] as? String)
                ?? ((play?["clock"] as? JSON)?["displayValue"] as? String) ?? ""
            out.append(SportsTickerLine(
                id: (item["sequence"] as? NSNumber)?.intValue ?? index,
                minute: minute.trimmingCharacters(in: .whitespaces),
                text: text, kind: kind(slug, text: text), home: side))
        }
        return out.sorted { $0.id > $1.id }
    }

    static func lines(_ data: Data, homeNames: [String], awayNames: [String]) -> [SportsTickerLine] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return [] }
        return lines(root, homeNames: homeNames, awayNames: awayNames)
    }

    /// What a line is, by ESPN's play type ("goal---volley", "yellow-card")
    /// or, without one, its text ("First Half begins.").
    static func kind(_ slug: String, text: String) -> SportsTickerLine.Kind {
        let s = slug.lowercased().replacingOccurrences(of: " ", with: "-")
        let t = text.lowercased()
        if s.contains("own-goal") || (s.hasPrefix("goal") && t.contains("own goal")) { return .ownGoal }
        if s.contains("penalty") {
            if s.contains("scored") { return .penaltyGoal }
            if s.contains("missed") || s.contains("saved") { return .penaltyMiss }
        }
        if s.hasPrefix("goal") { return .goal }
        if s.contains("yellow-red") || s.contains("second-yellow") { return .yellowRed }
        if s.contains("red-card") { return .red }
        if s.contains("yellow-card") { return .yellow }
        if s.contains("substitution") { return .sub }
        if s.contains("woodwork") { return .woodwork }
        if s.contains("shot") || s.contains("attempt") { return .shot }
        if s.contains("corner") { return .corner }
        if s.contains("offside") { return .offside }
        if s.contains("foul") || s.contains("handball") { return .foul }
        if s.hasPrefix("var") { return .video }
        if ["halftime", "half-time", "kickoff", "kick-off", "end-regular-time", "end-delay", "start-delay", "full-time",
            "extra-time", "start", "end"].contains(where: { s.hasPrefix($0) }) {
            return .whistle
        }
        if s.isEmpty, ["half begins", "half ends", "match ends", "second half", "first half", "extra time"].contains(where: { t.contains($0) }) {
            return .whistle
        }
        return .other
    }

    private static func fold(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespaces)
    }
}
