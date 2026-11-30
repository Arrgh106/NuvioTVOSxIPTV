import Foundation

/// One line of a game's live ticker: "67' · Goal! Freiburg 2, RB Leipzig 2…".
struct SportsTickerLine: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable {
        case goal, ownGoal, penaltyGoal, penaltyMiss, yellow, red, yellowRed, sub
        /// Shots: off target, saved, blocked, against the post or bar.
        case shot, shotSaved, shotBlocked, woodwork
        case corner, foul, offside, video, whistle, injury, other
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
    /// Not a scene of the game: kick-off, half-time, line-ups, delays.
    var isQuiet: Bool { [.whistle, .injury, .other].contains(kind) }
    /// The line taken apart for reading at a glance (see `SportsTicker.describe`).
    var info: SportsTickerInfo { SportsTicker.describe(text, kind: kind) }
}

/// A ticker line taken apart: "GOAL [2–2]", "Christoph Baumgartner",
/// "Right footed shot… · Assist: David Raum".
struct SportsTickerInfo: Hashable, Sendable {
    /// What happened, short ("GOAL", "SHOT BLOCKED"); empty when unknown.
    var headline: String
    /// The score after it ("2–2", home first), or the added time ("+4").
    var score: String? = nil
    var team: String? = nil
    var who: String? = nil
    /// A substitution: who came on, who went off.
    var playerIn: String? = nil
    var playerOut: String? = nil
    var detail: String? = nil
}

/// Fork (Live TV step 17i): ESPN's commentary of a football game, in the
/// summary the game's page asks for anyway (every 30 s while it's on): the
/// Overview shows it instead of the odds once the game has started. Only
/// where ESPN writes a real ticker (the big leagues); where it repeats the
/// key events only (2. Bundesliga, Süper Lig) there is none. English, as
/// ESPN writes it. A foul and the free kick it gives are one line.
/// Pure, tested in Tests/LiveTVLogic.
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
        return mergeEnd(mergeFouls(out.sorted { $0.id < $1.id })).sorted { $0.id > $1.id }
    }

    /// The end and the start, as one reads them: "Match ends" (no minute
    /// from ESPN) with the final whistle just before it ("Second Half
    /// ends", 90'+5'): one line, that minute; else the last minute given.
    /// The kick-off at 0'. `lines`: oldest first.
    static func mergeEnd(_ lines: [SportsTickerLine]) -> [SportsTickerLine] {
        var out: [SportsTickerLine] = []
        for line in lines {
            let text = line.text.lowercased()
            if line.minute.isEmpty, text.hasPrefix("match ends") {
                if let last = out.last, last.kind == .whistle, last.text.lowercased().contains("ends"), !last.minute.isEmpty {
                    out.removeLast()
                    out.append(SportsTickerLine(id: max(last.id, line.id), minute: last.minute, text: line.text,
                                                kind: .whistle, home: nil))
                } else {
                    let minute = out.last(where: { !$0.minute.isEmpty })?.minute ?? ""
                    out.append(SportsTickerLine(id: line.id, minute: minute, text: line.text, kind: .whistle, home: nil))
                }
                continue
            }
            if line.minute.isEmpty, text.hasPrefix("first half begins") {
                out.append(SportsTickerLine(id: line.id, minute: "0'", text: line.text, kind: .whistle, home: nil))
                continue
            }
            out.append(line)
        }
        return out
    }

    // MARK: Reading a line

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let goalRx = regex(#"^Goal!\s*[^.]*\.\s*(.+?) \(([^)]+)\)\s*(.*)$"#)
    private static let ownGoalRx = regex(#"^Own Goal by (.+?), ([^.]+)\."#)
    private static let penaltyMissRx = regex(#"^Penalty (?:missed|saved)!\s*(?:Bad penalty by )?(.+?) \(([^)]+)\)\s*(.*)$"#)
    private static let attemptRx = regex(#"^Attempt (?:missed|saved|blocked)\.\s*(.+?) \(([^)]+)\)\s*(.*)$"#)
    private static let hitsRx = regex(#"^(.+?) \(([^)]+)\) (hits .*)$"#)
    private static let cardRx = regex(#"^(.+?) \(([^)]+)\) is shown the [a-z ]*card\s*(.*)$"#)
    private static let subRx = regex(#"^Substitution,\s*([^.]+)\.\s*(.+?) replaces (.+?)(?: because of an injury)?\.?$"#)
    private static let foulRx = regex(#"^Foul by (.+?) \(([^)]+)\)\.\s*(?:(.+?) \(([^)]+)\) wins a free kick (.*))?$"#)
    private static let freeKickRx = regex(#"^(.+?) \(([^)]+)\) wins a free kick (.*)$"#)
    private static let handballRx = regex(#"^Hand ball by (.+?) \(([^)]+)\)"#)
    private static let cornerRx = regex(#"^Corner,\s*([^.]+)\.\s*Conceded by (.+?)\.?$"#)
    private static let offsideRx = regex(#"^Offside,\s*([^.]+)\.\s*(?:(.+?) tries a through ball, but )?(.+?) is caught offside"#)
    private static let injuryRx = regex(#"^Delay in match because of an injury (.+?) \(([^)]+)\)"#)
    private static let penaltyConcededRx = regex(#"^Penalty conceded by (.+?) \(([^)]+)\)\s*(.*)$"#)
    private static let penaltyDrawnRx = regex(#"^Penalty ([^.]+)\.\s*(.+?) draws a foul in the penalty area"#)
    private static let addedRx = regex(#"(\d+) minutes? of added time"#)
    private static let varRx = regex(#"^VAR Decision:\s*(.*)$"#)
    private static let scoreRx = regex(#"^(?:Goal!|Own Goal by [^.]*\.|[A-Za-z ]+(?:ends|begins),?)\s*.*? (\d+), .*? (\d+)\."#)

    private static func groups(_ rx: NSRegularExpression?, _ text: String) -> [String?]? {
        guard let rx, let match = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// "right footed shot from the centre of the box." -> "Right footed
    /// shot from the centre of the box".
    private static func clean(_ text: String?) -> String? {
        guard var value = text?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        while value.hasSuffix(".") { value.removeLast() }
        guard let first = value.first else { return nil }
        return first.uppercased() + value.dropFirst()
    }

    /// A shot's or goal's words, the assist apart: "Right footed shot… ·
    /// Assist: David Raum".
    private static func shotDetail(_ rest: String?) -> String? {
        guard let rest else { return nil }
        let parts = rest.components(separatedBy: "Assisted by ")
        let how = clean(parts.first)
        let assist = parts.count > 1 ? clean(parts[1]) : nil
        let joined = [how, assist.map { "Assist: " + $0 }].compactMap { $0 }.joined(separator: " · ")
        return joined.isEmpty ? nil : joined
    }

    /// A line taken apart by ESPN's fixed wording (the same in every
    /// league); what isn't known keeps its text as the detail.
    static func describe(_ raw: String, kind: SportsTickerLine.Kind) -> SportsTickerInfo {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        var info = SportsTickerInfo(headline: "")
        if let g = groups(scoreRx, text), let a = g[0], let b = g[1],
           [.goal, .ownGoal, .penaltyGoal, .whistle].contains(kind) {
            info.score = a + "–" + b
        }
        switch kind {
        case .goal, .penaltyGoal:
            info.headline = kind == .goal ? "GOAL" : "PENALTY GOAL"
            if let g = groups(goalRx, text) {
                info.who = g[0]; info.team = g[1]; info.detail = shotDetail(g[2])
            }
        case .ownGoal:
            info.headline = "OWN GOAL"
            if let g = groups(ownGoalRx, text) { info.who = g[0]; info.team = g[1] }
        case .penaltyMiss:
            info.headline = lower.contains("saved") ? "PENALTY SAVED" : "PENALTY MISSED"
            if let g = groups(penaltyMissRx, text) { info.who = g[0]; info.team = g[1]; info.detail = clean(g[2]) }
        case .yellow, .red, .yellowRed:
            info.headline = kind == .yellow ? "YELLOW CARD" : (kind == .red ? "RED CARD" : "SECOND YELLOW")
            if let g = groups(cardRx, text) { info.who = g[0]; info.team = g[1]; info.detail = clean(g[2]) }
        case .sub:
            info.headline = "SUBSTITUTION"
            if let g = groups(subRx, text) {
                info.team = g[0]; info.playerIn = g[1]; info.playerOut = g[2]
                if lower.contains("because of an injury") { info.detail = "Injury" }
            }
        case .shot, .shotSaved, .shotBlocked:
            info.headline = kind == .shot ? "SHOT MISSED" : (kind == .shotSaved ? "SHOT SAVED" : "SHOT BLOCKED")
            if let g = groups(attemptRx, text) { info.who = g[0]; info.team = g[1]; info.detail = shotDetail(g[2]) }
        case .woodwork:
            info.headline = "WOODWORK"
            if let g = groups(hitsRx, text) { info.who = g[0]; info.team = g[1]; info.detail = shotDetail(g[2]) }
        case .corner:
            info.headline = "CORNER"
            if let g = groups(cornerRx, text) { info.team = g[0]; info.detail = g[1].map { "Conceded by " + $0 } }
        case .foul:
            if let g = groups(handballRx, text) {
                info.headline = "HANDBALL"; info.who = g[0]; info.team = g[1]
            } else if let g = groups(foulRx, text) {
                info.headline = "FOUL"; info.who = g[0]; info.team = g[1]
                if let won = g[2] {
                    info.detail = ["Free kick: " + won, clean(g[4])].compactMap { $0 }.joined(separator: " · ")
                }
            } else if let g = groups(freeKickRx, text) {
                info.headline = "FREE KICK"; info.who = g[0]; info.team = g[1]; info.detail = clean(g[2])
            } else {
                info.headline = "FOUL"
            }
        case .offside:
            info.headline = "OFFSIDE"
            if let g = groups(offsideRx, text) {
                info.team = g[0]; info.who = g[2]; info.detail = g[1].map { "Through ball: " + $0 }
            }
        case .video:
            info.headline = "VAR"
            info.detail = clean((groups(varRx, text)?.first ?? nil) ?? text)
        case .injury:
            info.headline = "INJURY"
            if let g = groups(injuryRx, text) { info.who = g[0]; info.team = g[1] }
        case .whistle:
            if lower.hasPrefix("match ends") { info.headline = "FULL TIME" }
            else if lower.contains("penalty shootout") { info.headline = "PENALTIES" }
            else if lower.contains("extra time") { info.headline = lower.contains("ends") ? "END OF EXTRA TIME HALF" : "EXTRA TIME" }
            else if lower.hasPrefix("first half ends") { info.headline = "HALF TIME" }
            else if lower.hasPrefix("second half ends") { info.headline = "END OF SECOND HALF" }
            else if lower.hasPrefix("first half begins") { info.headline = "KICK-OFF" }
            else if lower.hasPrefix("second half begins") { info.headline = "SECOND HALF" }
            else { info.headline = "WHISTLE" }
        case .other:
            if let g = groups(addedRx, text), let minutes = g[0] {
                info.headline = "ADDED TIME"; info.score = "+" + minutes
            } else if lower.hasPrefix("lineups") {
                info.headline = "LINE-UPS"
            } else if lower.hasPrefix("delay over") {
                info.headline = "PLAY RESUMES"
            } else if let g = groups(penaltyConcededRx, text) {
                info.headline = "PENALTY CONCEDED"; info.who = g[0]; info.team = g[1]; info.detail = clean(g[2])
            } else if let g = groups(penaltyDrawnRx, text) {
                info.headline = "PENALTY"; info.team = g[0]; info.who = g[1]
            }
        }
        // Nothing taken out of it: its words as they are.
        if info.who == nil, info.playerIn == nil, info.detail == nil, info.score == nil,
           kind != .whistle, kind != .corner || info.team == nil {
            info.detail = clean(text)
        }
        return info
    }

    static func lines(_ data: Data, homeNames: [String], awayNames: [String]) -> [SportsTickerLine] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return [] }
        return lines(root, homeNames: homeNames, awayNames: awayNames)
    }

    /// ESPN writes a foul twice, one after the other: "X wins a free kick…"
    /// and "Foul by Y (Team)." One line: "Foul by Y (Team). X wins a free
    /// kick…". `lines`: oldest first.
    static func mergeFouls(_ lines: [SportsTickerLine]) -> [SportsTickerLine] {
        var out: [SportsTickerLine] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if index + 1 < lines.count {
                let next = lines[index + 1]
                let pair = [line, next]
                if line.kind == .foul, next.kind == .foul, line.minute == next.minute, line.home == next.home,
                   let foul = pair.first(where: { $0.text.lowercased().hasPrefix("foul by") }),
                   let won = pair.first(where: { $0.text.lowercased().contains("wins a free kick") }), foul != won {
                    out.append(SportsTickerLine(id: max(line.id, next.id), minute: line.minute,
                                                text: foul.text + " " + won.text, kind: .foul, home: foul.home))
                    index += 2
                    continue
                }
            }
            out.append(line)
            index += 1
        }
        return out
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
        if s.contains("on-target") || s.contains("saved") || t.hasPrefix("attempt saved") { return .shotSaved }
        if s.contains("blocked") || t.hasPrefix("attempt blocked") { return .shotBlocked }
        if s.contains("shot") || s.contains("attempt") || t.hasPrefix("attempt missed") { return .shot }
        if s.contains("corner") { return .corner }
        if s.contains("offside") { return .offside }
        if s.contains("foul") || s.contains("handball") { return .foul }
        if s.hasPrefix("var") { return .video }
        if s.contains("delay") { return t.contains("injur") ? .injury : .other }
        if ["halftime", "half-time", "kickoff", "kick-off", "end-regular-time", "full-time", "extra-time", "start", "end"]
            .contains(where: { s.hasPrefix($0) }) {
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
