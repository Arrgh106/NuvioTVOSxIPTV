import Combine
import Foundation

/// Fork (Live TV step 17a): the Sports page's settings, per profile.
@MainActor
final class SportsSettings: ObservableObject {
    static let shared = SportsSettings()

    private enum Key {
        static let region = "livetv.sports.region"
        static let hideScores = "livetv.sports.hideScores"
        static let scores = "livetv.sports.scores"
        static let changedLeagues = "livetv.sports.changedLeagues"
        static let followed = "livetv.sports.followed"
        static let sportOrder = "livetv.sports.sportOrder"
        static let hiddenSports = "livetv.sports.hiddenSports"
        static let hideOdds = "livetv.sports.hideOdds"
        static let leagueOrder = "livetv.sports.leagueOrder"
        static let englishNames = "livetv.sports.englishTeamNames"
        static let channelRegion = "livetv.sports.channelRegion"
        static let preferredGroups = "livetv.sports.preferredChannelGroups"
    }

    /// Which scores show (17d): all, all but the live ones (results
    /// yes, running games no), or none.
    enum ScoreMode: String, CaseIterable {
        case all, hideLive, hideAll

        var title: String {
            switch self {
            case .all: return L10n.string("livetv_sports_scores_all", fallback: "Show All Scores")
            case .hideLive: return L10n.string("livetv_sports_scores_hide_live", fallback: "Hide Live Scores")
            case .hideAll: return L10n.string("livetv_sports_scores_hide_all", fallback: "Hide All Scores")
            }
        }
    }

    /// "" = from the Apple TV's country.
    @Published var region: String { didSet { ProfileSettings.current.set(region, forKey: Key.region) } }
    @Published var scoreMode: ScoreMode { didSet { ProfileSettings.current.set(scoreMode.rawValue, forKey: Key.scores) } }
    /// Leagues taken off ("id") or added ("+id") in All Events.
    @Published var changedLeagues: Set<String> {
        didSet { ProfileSettings.current.set(Array(changedLeagues).sorted(), forKey: Key.changedLeagues) }
    }
    /// The teams you follow (17d), as Android's SportsFollows.
    @Published private(set) var followed: [TeamInfo] {
        didSet { ProfileSettings.current.set(try? JSONEncoder().encode(followed), forKey: Key.followed) }
    }

    /// Your order of the sports (Settings → Sports); empty: the region's.
    @Published var sportOrder: [String] { didSet { ProfileSettings.current.set(sportOrder, forKey: Key.sportOrder) } }
    /// Sports turned off: gone from the whole Sports page.
    @Published var hiddenSports: Set<String> {
        didSet { ProfileSettings.current.set(Array(hiddenSports).sorted(), forKey: Key.hiddenSports) }
    }

    /// Your order of the leagues (moved on the Tables page or in
    /// Settings); empty: the region's.
    @Published var leagueOrder: [String] { didSet { ProfileSettings.current.set(leagueOrder, forKey: Key.leagueOrder) } }

    /// Betting odds by a game (on unless turned off).
    @Published var showsOdds: Bool { didSet { ProfileSettings.current.set(!showsOdds, forKey: Key.hideOdds) } }

    /// Clubs' names as the feeds give them (English), not in the Apple
    /// TV's language.
    @Published var englishTeamNames: Bool { didSet { ProfileSettings.current.set(englishTeamNames, forKey: Key.englishNames) } }

    /// Where a game's channels come from (see `SportsChannelRegions`):
    /// nil = the Apple TV's language; "" = all.
    @Published var channelRegion: String? {
        didSet { ProfileSettings.current.set(channelRegion, forKey: Key.channelRegion) }
    }
    /// Channel groups always first for a game (lower case).
    @Published var preferredGroups: Set<String> {
        didSet { ProfileSettings.current.set(Array(preferredGroups).sorted(), forKey: Key.preferredGroups) }
    }

    /// The channels' region in effect.
    var effectiveChannelRegion: String { channelRegion ?? SportsChannelRegions.deviceChoice }

    func togglePreferredGroup(_ name: String) {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        if preferredGroups.contains(key) { preferredGroups.remove(key) } else { preferredGroups.insert(key) }
    }

    private init() {
        let store = ProfileSettings.current
        showsOdds = !store.bool(forKey: Key.hideOdds)
        englishTeamNames = store.bool(forKey: Key.englishNames)
        channelRegion = store.string(forKey: Key.channelRegion)
        preferredGroups = Set(store.stringArray(forKey: Key.preferredGroups) ?? [])
        leagueOrder = store.stringArray(forKey: Key.leagueOrder) ?? []
        region = store.string(forKey: Key.region) ?? ""
        scoreMode = Self.scoreMode(store)
        changedLeagues = Set(store.stringArray(forKey: Key.changedLeagues) ?? [])
        followed = Self.followed(store)
        sportOrder = store.stringArray(forKey: Key.sportOrder) ?? []
        hiddenSports = Set(store.stringArray(forKey: Key.hiddenSports) ?? [])
    }

    /// The profile changed: its own settings.
    func reload() {
        let store = ProfileSettings.current
        showsOdds = !store.bool(forKey: Key.hideOdds)
        englishTeamNames = store.bool(forKey: Key.englishNames)
        channelRegion = store.string(forKey: Key.channelRegion)
        preferredGroups = Set(store.stringArray(forKey: Key.preferredGroups) ?? [])
        leagueOrder = store.stringArray(forKey: Key.leagueOrder) ?? []
        region = store.string(forKey: Key.region) ?? ""
        scoreMode = Self.scoreMode(store)
        changedLeagues = Set(store.stringArray(forKey: Key.changedLeagues) ?? [])
        followed = Self.followed(store)
        sportOrder = store.stringArray(forKey: Key.sportOrder) ?? []
        hiddenSports = Set(store.stringArray(forKey: Key.hiddenSports) ?? [])
    }

    // MARK: Sports shown (Settings → Sports)

    /// Every sport in your order.
    var orderedSports: [Sport] { SportsCatalog.sportsOrder(custom: sportOrder, region: effectiveRegion) }

    /// The sports turned on, in your order.
    var visibleSports: [Sport] { orderedSports.filter(isSportShown) }

    func isSportShown(_ sport: Sport) -> Bool { !hiddenSports.contains(sport.rawValue) }

    func toggleSport(_ sport: Sport) {
        if hiddenSports.contains(sport.rawValue) { hiddenSports.remove(sport.rawValue) } else { hiddenSports.insert(sport.rawValue) }
    }

    /// Moves a league to a place among the ones listed (the Tables page's
    /// chips, Settings).
    func moveLeague(_ id: String, to index: Int, among shown: [League]) {
        leagueOrder = SportsCatalog.movingLeague(id, to: index, among: shown.map(\.id))
    }

    func moveSport(_ sport: Sport, by offset: Int, among shown: [Sport]) {
        sportOrder = SportsCatalog.moving(sport, by: offset, among: shown, order: orderedSports)
    }

    /// ESPN's TV channels are the US and Canada's: shown only there (other
    /// countries' come from your own guide).
    var showsBroadcasts: Bool { ["US", "CA"].contains(effectiveRegion) }

    private static func scoreMode(_ store: UserDefaults) -> ScoreMode {
        if let raw = store.string(forKey: Key.scores), let mode = ScoreMode(rawValue: raw) { return mode }
        // 17b's Hide Scores switch.
        return store.bool(forKey: Key.hideScores) ? .hideAll : .all
    }

    private static func followed(_ store: UserDefaults) -> [TeamInfo] {
        guard let data = store.data(forKey: Key.followed) else { return [] }
        return (try? JSONDecoder().decode([TeamInfo].self, from: data)) ?? []
    }

    /// A game's scores are hidden (Hide Live Scores: only while it's on).
    func hides(_ event: SportsEvent) -> Bool {
        switch scoreMode {
        case .all: return false
        case .hideLive: return event.state == .live
        case .hideAll: return true
        }
    }

    static var country: String { Locale.current.region?.identifier ?? "US" }

    var effectiveRegion: String { region.isEmpty ? SportsCatalog.region(ofCountry: Self.country) : region }

    /// Whose football comes first: the region when it's a country, else the
    /// Apple TV's.
    var footballCountry: String { SportsCatalog.isCountry(region) ? region : Self.country }

    func isShown(_ league: League) -> Bool {
        SportsCatalog.shown(league, region: effectiveRegion, country: Self.country, changed: changedLeagues)
    }

    func toggle(_ league: League) {
        changedLeagues = SportsCatalog.toggled(league, region: effectiveRegion, country: Self.country, changed: changedLeagues)
    }

    /// The leagues All Events shows, in the region's order (your own
    /// country's football first among football).
    var shownLeagues: [League] {
        let order = orderedSports
        let region = effectiveRegion
        let country = SportsCatalog.isCountry(region) ? region : Self.country
        func home(_ league: League) -> Int {
            league.sport == .football && SportsCatalog.inRegion(league, region: "", country: country) ? 0 : 1
        }
        let natural = SportsCatalog.all.filter { $0.hasFeed && isShown($0) && isSportShown($0.sport) }
        return SportsCatalog.ordered(natural.enumerated()
            .sorted {
                (order.firstIndex(of: $0.element.sport) ?? 99, home($0.element), $0.offset)
                    < (order.firstIndex(of: $1.element.sport) ?? 99, home($1.element), $1.offset)
            }
            .map(\.element), custom: leagueOrder)
    }

    // MARK: Teams you follow

    /// ESPN's football and rugby teams keep their id in every competition
    /// (Dortmund in the Bundesliga and the Champions League).
    static func sameTeam(_ a: TeamInfo, _ b: TeamInfo) -> Bool {
        if a.key == b.key { return true }
        guard a.id == b.id else { return false }
        func family(_ id: String) -> String? {
            if id.hasPrefix("soccer/") { return "soccer" }
            if id.hasPrefix("rugby/") { return "rugby" }
            return nil
        }
        return family(a.leagueId) != nil && family(a.leagueId) == family(b.leagueId)
    }

    func isFollowed(_ team: TeamInfo) -> Bool { followed.contains { Self.sameTeam($0, team) } }

    func toggleFollow(_ team: TeamInfo) {
        if isFollowed(team) {
            followed.removeAll { Self.sameTeam($0, team) }
        } else {
            followed.append(team)
        }
    }

    /// A game of a team you follow.
    func isMine(_ event: SportsEvent) -> Bool { event.sides.contains { isFollowed($0.team) } }
}

/// Fork (Live TV step 17a): today's games and the days around, from ESPN's
/// scoreboard, as Android's SportsRepository: one request per league and
/// ESPN day, kept on disk; while the page is open, leagues with a game on
/// are asked again every 30 s, the others every 10 minutes (other days
/// less often). The 3. Liga comes from OpenLigaDB (a season per request).
@MainActor
final class SportsStore: ObservableObject {
    static let shared = SportsStore()

    /// The page's days: a week back to a week ahead (as Android's).
    /// Back to yesterday (older results: the teams' schedules), a week ahead.
    static let daysBack = 1
    static let daysAhead = 7

    /// Games by "league|ESPN day" (OpenLigaDB: "league|S2026", a season).
    @Published private(set) var boards: [String: Board] = [:]
    @Published private(set) var leagueLogos: [String: String] = [:]
    /// Leagues still being asked for the day shown.
    @Published private(set) var pending = 0
    /// The day shown: 0 today, -1 yesterday…
    @Published var dayOffset = 0 { didSet { if dayOffset != oldValue { poke() } } }
    /// The schedules of the teams you follow (by team key).
    @Published private(set) var schedules: [String: Board] = [:]
    /// League tables (by league id).
    @Published private(set) var standings: [String: SportsStandings] = [:]
    /// Competitions the feed has no table for (cups): left out of Tables.
    /// Known from the start (`SportsCatalog.withoutTable`) and learnt.
    @Published private(set) var noTable: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: SportsStore.noTableKey) ?? []).union(SportsCatalog.withoutTable)
    private static let noTableKey = "livetv.sports.noTable"
    /// A team's top players (by team key): the Tables page's team panel.
    @Published private(set) var teamLeaders: [String: [SportsTeamLeader]] = [:]
    private var teamAt: [String: Date] = [:]
    private var teamLoading: Set<String> = []
    private var standingsLoading: Set<String> = []

    struct Board: Codable {
        var fetchedAt: Date
        var events: [SportsEvent]
    }

    private struct Saved: Codable {
        var boards: [String: Board]
        var logos: [String: String]
        var schedules: [String: Board]?
    }

    private var visible = false
    private var loop: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    /// OpenLigaDB's goals, by game id.
    private var openLigaGoals: [String: [SportsScoringPlay]] = [:]
    private var standingsAt: [String: Date] = [:]

    private init() {
        load()
        SportsSettings.shared.$changedLeagues.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.poke() }
        }.store(in: &cancellables)
        SportsSettings.shared.$region.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.poke() }
        }.store(in: &cancellables)
        SportsSettings.shared.$hiddenSports.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.poke() }
        }.store(in: &cancellables)
    }

    // MARK: Days

    /// The calendar of the day tabs (the Apple TV's time zone).
    static var calendar: Calendar { Calendar.current }

    static func dayStart(_ offset: Int, now: Date = Date()) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: offset, to: today) ?? today
    }

    /// The boards a league's games of a day are in.
    private static func keys(_ league: League, day offset: Int, now: Date = Date()) -> [String] {
        if league.onOpenLiga { return [league.id + "|S\(SportsOpenLiga.season(dayStart(offset, now: now)))"] }
        if league.onMotoGP { return [league.id + "|Y\(calendar.component(.year, from: dayStart(offset, now: now)))"] }
        return SportsESPN.espnDays(from: dayStart(offset, now: now), to: dayStart(offset + 1, now: now)).map { league.id + "|" + $0 }
    }

    /// The games of a day, each league's in time order, the leagues in the
    /// region's order (stale copies of live games shown as ended).
    func games(day offset: Int, now: Date = Date()) -> [(league: League, events: [SportsEvent])] {
        let start = Self.dayStart(offset, now: now)
        let end = Self.dayStart(offset + 1, now: now)
        var result: [(league: League, events: [SportsEvent])] = []
        for league in SportsSettings.shared.shownLeagues {
            var seen = Set<String>()
            var list: [SportsEvent] = []
            for key in Self.keys(league, day: offset, now: now) {
                for event in boards[key]?.events ?? [] where seen.insert(event.id).inserted {
                    // Several days (a race weekend, a tournament): its own
                    // days only, the last one's included (no day after:
                    // Qatar's Grand Prix showed on the Monday).
                    let inDay = event.hasTime
                        ? (event.start >= start && event.start < end)
                        : (event.start < end && Self.calendar.startOfDay(for: event.end ?? event.start) >= start)
                    if inDay { list.append(SportsStale.fix(event, sport: league.sport, now: now)) }
                }
            }
            if !list.isEmpty { result.append((league, list.sorted { $0.start < $1.start })) }
        }
        return result
    }

    // MARK: Asking

    /// The page is open (asks often) or closed (stops).
    func setVisible(_ on: Bool) {
        visible = on
        if on { poke() } else { loop?.cancel(); loop = nil }
    }

    /// Ask now what's due, then keep going while the page is open.
    func poke() {
        guard visible else { return }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.round()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    /// Everything shown: asked again, whatever its age.
    func refresh() {
        for league in SportsSettings.shared.shownLeagues {
            for key in Self.keys(league, day: dayOffset) { boards[key]?.fetchedAt = .distantPast }
        }
        for key in schedules.keys { schedules[key]?.fetchedAt = .distantPast }
        standingsAt.removeAll()
        poke()
    }

    private static func busy(_ events: [SportsEvent], now: Date) -> Bool {
        events.contains { event in
            event.state == .live
                || (event.state == .pre && event.hasTime && event.start.timeIntervalSince(now) < 15 * 60
                    && now.timeIntervalSince(event.start) < 6 * 3600)
        }
    }

    /// How long a board stays fresh: 30 s with a game on (or about to
    /// start; OpenLigaDB's season 60 s), 10 min around today, longer for
    /// other days (a season 30 min).
    private func maxAge(_ board: Board, league: League, offset: Int, now: Date) -> TimeInterval {
        if league.onOpenLiga { return Self.busy(board.events, now: now) ? 60 : 30 * 60 }
        if league.onMotoGP { return 30 * 60 }
        if Self.busy(board.events, now: now) { return 30 }
        if abs(offset) <= 1 { return 10 * 60 }
        return offset < 0 ? 6 * 3600 : 3 * 3600
    }

    private func round() async {
        let now = Date()
        let offset = dayOffset
        let due = dueBoards(day: offset, now: now)
        if !due.isEmpty {
            pending = due.count
            await fetchBoards(due) { [weak self] in self?.pending = max(0, (self?.pending ?? 1) - 1) }
            pending = 0
        }
        await refreshSchedules(now: now)
        // Tables shown with games on: asked again (five minutes), so the
        // live table sees when the feed counts a game.
        for league in SportsSettings.shared.shownLeagues where standings[league.id] != nil && !recentGames(league, now: now).isEmpty {
            await loadStandings(league)
        }
        // The days either side, quietly: switching day shows them at once.
        if !Task.isCancelled {
            let around = [offset - 1, offset + 1].filter { (-Self.daysBack...Self.daysAhead).contains($0) }
                .flatMap { dueBoards(day: $0, now: now) }
            if !around.isEmpty { await fetchBoards(around) {} }
        }
        scheduleSave()
    }

    /// The boards of a day not fresh enough.
    private func dueBoards(day offset: Int, now: Date) -> [(League, String)] {
        var due: [(League, String)] = []
        var seen: Set<String> = []
        for league in SportsSettings.shared.shownLeagues {
            for key in Self.keys(league, day: offset, now: now) where seen.insert(key).inserted {
                if let board = boards[key], now.timeIntervalSince(board.fetchedAt) < maxAge(board, league: league, offset: offset, now: now) {
                    continue
                }
                due.append((league, key))
            }
        }
        return due
    }

    /// Asks the boards six at a time, the next as soon as one is in;
    /// each is read off the main thread and shows as it comes.
    private func fetchBoards(_ due: [(League, String)], onEach: @escaping () -> Void) async {
        await withTaskGroup(of: (String, ParsedBoard?).self) { group in
            var next = 0
            func add() {
                guard next < due.count else { return }
                let (league, key) = due[next]
                next += 1
                group.addTask {
                    guard let data = await Self.fetchBoard(league, key: key) else { return (key, nil) }
                    return (key, Self.parse(league, data: data))
                }
            }
            for _ in 0..<min(6, due.count) { add() }
            for await (key, parsed) in group {
                if let parsed { apply(parsed, key: key) }
                onEach()
                if !Task.isCancelled { add() }
            }
        }
    }

    /// A board read: its games, OpenLigaDB's goals, ESPN's league logo.
    private struct ParsedBoard: Sendable {
        let leagueID: String
        let events: [SportsEvent]
        let goals: [String: [SportsScoringPlay]]
        let logo: String?
    }

    nonisolated private static func parse(_ league: League, data: Data) -> ParsedBoard {
        if league.onOpenLiga {
            let parsed = SportsOpenLiga.parseMatches(league, data: data)
            return ParsedBoard(leagueID: league.id, events: parsed.events, goals: parsed.goals, logo: nil)
        }
        if league.onMotoGP {
            return ParsedBoard(leagueID: league.id, events: SportsRacing.motoGPEvents(data, leagueId: league.id), goals: [:], logo: nil)
        }
        return ParsedBoard(leagueID: league.id, events: SportsESPN.parseScoreboard(league, data: data), goals: [:],
                           logo: SportsESPN.leagueLogo(data))
    }

    private func apply(_ parsed: ParsedBoard, key: String) {
        boards[key] = Board(fetchedAt: Date(), events: parsed.events)
        if !parsed.goals.isEmpty { openLigaGoals.merge(parsed.goals) { _, new in new } }
        if (leagueLogos[parsed.leagueID] ?? "").isEmpty, let logo = parsed.logo { leagueLogos[parsed.leagueID] = logo }
    }

    private func store(_ league: League, key: String, data: Data) {
        if league.onMotoGP {
            boards[key] = Board(fetchedAt: Date(), events: SportsRacing.motoGPEvents(data, leagueId: league.id))
            return
        }
        if league.onOpenLiga {
            let parsed = SportsOpenLiga.parseMatches(league, data: data)
            boards[key] = Board(fetchedAt: Date(), events: parsed.events)
            openLigaGoals.merge(parsed.goals) { _, new in new }
            return
        }
        boards[key] = Board(fetchedAt: Date(), events: SportsESPN.parseScoreboard(league, data: data))
        if (leagueLogos[league.id] ?? "").isEmpty, let logo = SportsESPN.leagueLogo(data) { leagueLogos[league.id] = logo }
    }

    nonisolated private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// A board: an ESPN day ("league|20261127") or an OpenLigaDB season
    /// ("league|S2026").
    nonisolated private static func fetchBoard(_ league: League, key: String) async -> Data? {
        let tail = String(key.split(separator: "|").last ?? "")
        if league.onMotoGP {
            // The season's id first, then its weekends.
            guard tail.hasPrefix("Y"), let year = Int(tail.dropFirst()), let seasonsURL = SportsRacing.motoGPSeasonsURL(),
                  let seasons = await fetch(seasonsURL), let season = SportsRacing.motoGPSeason(seasons, year: year),
                  let url = SportsRacing.motoGPEventsURL(season: season) else { return nil }
            return await fetch(url)
        }
        if league.onOpenLiga {
            guard tail.hasPrefix("S"), let season = Int(tail.dropFirst()),
                  let url = SportsOpenLiga.matchesURL(league, season: season) else { return nil }
            return await fetch(url)
        }
        guard let url = SportsESPN.scoreboardURL(league, day: tail) else { return nil }
        return await fetch(url)
    }

    // MARK: League logos

    private var logoAsking: Set<String> = []
    private var logoQueue: [League] = []
    private var logoRunning = 0

    /// A league's logo, asked for when it isn't known yet (the Leagues
    /// list: as rows come into view; ESPN's core API, a few kilobytes).
    /// Two at a time.
    func wantLogo(_ league: League) {
        guard league.onESPN, leagueLogos[league.id] == nil, logoAsking.insert(league.id).inserted else { return }
        logoQueue.append(league)
        pumpLogos()
    }

    private func pumpLogos() {
        while logoRunning < 2, !logoQueue.isEmpty {
            let league = logoQueue.removeFirst()
            logoRunning += 1
            Task {
                // "" when it has none: asked once, its colour badge after that.
                if let url = SportsESPN.coreLeagueURL(league), let data = await Self.fetch(url) {
                    leagueLogos[league.id] = SportsESPN.coreLeagueLogo(league, data: data) ?? ""
                    scheduleSave()
                } else if let logo = SportsESPN.patternLogo(league) {
                    leagueLogos[league.id] = logo
                }
                logoRunning -= 1
                pumpLogos()
            }
        }
    }

    // MARK: Teams you follow (17d)

    /// The followed teams' schedules from ESPN, all at once (football:
    /// its results and its coming games, two requests side by side), kept
    /// an hour (30 s with a game on).
    private func refreshSchedules(now: Date) async {
        let due = SportsSettings.shared.followed.filter { team in
            guard let board = schedules[team.key] else { return true }
            return now.timeIntervalSince(board.fetchedAt) >= (Self.busy(board.events, now: now) ? 30 : 3600)
        }
        await withTaskGroup(of: Void.self) { group in
            for team in due {
                group.addTask { _ = await self.refreshSchedule(team) }
            }
        }
    }

    /// One team's schedule; its season comes back too (for its leaders),
    /// and whether every request answered. A part that failed never
    /// empties what was there: the games found join the ones kept.
    @discardableResult
    private func refreshSchedule(_ team: TeamInfo) async -> (season: (year: Int, type: Int)?, complete: Bool) {
        guard let league = SportsCatalog.league(team.leagueId), league.onESPN, let path = league.espnPath else { return (nil, false) }
        let variants = league.sport == .football ? ["", "?fixture=true"] : [""]
        let urls = variants.compactMap {
            URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/teams/\(team.id)/schedule\($0)")
        }
        var answers: [Data] = []
        await withTaskGroup(of: Data?.self) { group in
            for url in urls { group.addTask { await Self.fetch(url) } }
            for await data in group { if let data { answers.append(data) } }
        }
        let complete = answers.count == urls.count
        let events = answers.flatMap { SportsESPN.parseSchedule(league, data: $0) }
        if complete, !events.isEmpty {
            schedules[team.key] = Board(fetchedAt: Date(), events: events)
        } else if !events.isEmpty {
            var byID = Dictionary((schedules[team.key]?.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            for event in events { byID[event.id] = event }
            schedules[team.key] = Board(fetchedAt: schedules[team.key]?.fetchedAt ?? .distantPast,
                                        events: byID.values.sorted { $0.start < $1.start })
        } else if schedules[team.key] == nil {
            schedules[team.key] = Board(fetchedAt: .distantPast, events: [])
        }
        return (answers.lazy.compactMap { SportsTeams.scheduleSeason($0) }.first, complete)
    }

    /// The team panels being filled (their "Loading…").
    @Published private(set) var teamsLoading: Set<String> = []

    /// A team shown in the Tables page's panel: its games and its top
    /// players, asked side by side. It runs to the end even when focus moves
    /// on (the panel shows it when you come back); it counts as done for an
    /// hour only when every part came, else it's asked again next time.
    func wantTeam(_ team: TeamInfo) {
        guard !teamsLoading.contains(team.key) else { return }
        if let at = teamAt[team.key], Date().timeIntervalSince(at) < 3600 { return }
        teamsLoading.insert(team.key)
        Task { [weak self] in
            await self?.loadTeam(team)
            self?.teamsLoading.remove(team.key)
        }
    }

    private func loadTeam(_ team: TeamInfo) async {
        guard let league = SportsCatalog.league(team.leagueId) else { return }
        if league.onOpenLiga {
            // The season in one request: games and goals.
            let key = league.id + "|S\(SportsOpenLiga.season(Date()))"
            if boards[key] == nil, let data = await Self.fetchBoard(league, key: key) { store(league, key: key, data: data) }
            // The season's top scorer as OpenLigaDB has it; his photo from
            // the club's squad on API-Football when you have a key.
            var scorers = SportsTeams.openLigaScorers(team: team.name, goals: Array(openLigaGoals.values))
            let photos = await SportsAPIFootballStore.shared.photos(team: team.fullName.isEmpty ? team.name : team.fullName,
                                                                   league: league)
            for index in scorers.indices {
                if let key = SportsTeams.scorerKey(scorers[index].name), let photo = photos[key] { scorers[index].headshot = photo }
            }
            teamLeaders[team.key] = scorers
            if boards[key] != nil { teamAt[team.key] = Date() }
            return
        }
        let schedule = await refreshSchedule(team)
        guard let season = schedule.season,
              let url = SportsTeams.leadersURL(league, teamID: team.id, year: season.year, type: season.type),
              let data = await Self.fetch(url) else { return }
        let picks = SportsTeams.parseLeaders(data)
        var found: [Int: SportsTeamLeader] = [:]
        await withTaskGroup(of: (Int, SportsTeamLeader?).self) { group in
            for (index, pick) in picks.enumerated() {
                group.addTask {
                    guard let data = await Self.fetch(pick.athleteURL) else { return (index, nil) }
                    return (index, SportsTeams.leader(pick, athlete: data))
                }
            }
            for await (index, leader) in group { if let leader { found[index] = leader } }
        }
        let leaders = found.keys.sorted().compactMap { found[$0] }
        if !leaders.isEmpty || teamLeaders[team.key] == nil { teamLeaders[team.key] = leaders }
        if schedule.complete, found.count == picks.count { teamAt[team.key] = Date() }
    }

    /// A followed team's games: the latest copy of each (a day's board
    /// over the schedule), in time order.
    func games(of team: TeamInfo, now: Date = Date()) -> [SportsEvent] {
        var byID: [String: SportsEvent] = [:]
        for event in schedules[team.key]?.events ?? [] { byID[event.id] = event }
        for board in boards.values {
            for event in board.events where event.sides.contains(where: { SportsSettings.sameTeam($0.team, team) }) {
                byID[event.id] = event
            }
        }
        return byID.values
            .map { SportsStale.fix($0, sport: SportsCatalog.league($0.leagueId)?.sport, now: now) }
            .sorted { $0.start < $1.start }
    }

    /// Several tables side by side (the Tables page: every league's at
    /// once, so a cup without one is known before it's chosen).
    func loadStandings(_ leagues: [League]) async {
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            for _ in 0..<min(6, leagues.count) {
                let league = leagues[next]
                next += 1
                group.addTask { _ = await self.loadStandings(league) }
            }
            for await _ in group where next < leagues.count {
                let league = leagues[next]
                next += 1
                group.addTask { _ = await self.loadStandings(league) }
            }
        }
    }

    /// The teams you follow: their schedules asked now.
    func loadFollowed() {
        Task { await refreshSchedules(now: Date()) }
        for league in Set(SportsSettings.shared.followed.compactMap { SportsCatalog.league($0.leagueId) }) where league.onOpenLiga {
            let key = league.id + "|S\(SportsOpenLiga.season(Date()))"
            if boards[key] == nil {
                Task {
                    if let data = await Self.fetchBoard(league, key: key) { store(league, key: key, data: data) }
                }
            }
        }
    }

    // MARK: Tables (17d)

    /// A league's table (kept an hour; five minutes while its games are on
    /// or just ended: the live table waits for the feed to count them).
    @discardableResult
    func loadStandings(_ league: League) async -> SportsStandings? {
        let maxAge: TimeInterval = recentGames(league, now: Date()).isEmpty ? 3600 : 300
        if let at = standingsAt[league.id], Date().timeIntervalSince(at) < maxAge, let kept = standings[league.id] { return kept }
        // Asked already: its answer lands in `standings`.
        guard !standingsLoading.contains(league.id) else { return standings[league.id] }
        standingsLoading.insert(league.id)
        defer { standingsLoading.remove(league.id) }
        let table: SportsStandings?
        if league.hasRaceTable {
            table = await Self.raceStandings(league, year: Self.calendar.component(.year, from: Date()))
        } else if league.onOpenLiga {
            guard let url = SportsOpenLiga.tableURL(league, season: SportsOpenLiga.season(Date())),
                  let data = await Self.fetch(url) else { return standings[league.id] }
            table = SportsOpenLiga.parseTable(league, data: data)
        } else {
            guard let url = SportsStandings.espnURL(league), let data = await Self.fetch(url) else { return standings[league.id] }
            table = SportsStandings.parseESPN(league, data: data)
        }
        standingsAt[league.id] = Date()
        if let table { standings[league.id] = table }
        // Asked and answered without a table: a cup, not shown in Tables.
        if (table == nil) != noTable.contains(league.id) {
            if table == nil { noTable.insert(league.id) } else { noTable.remove(league.id) }
            UserDefaults.standard.set(Array(noTable), forKey: Self.noTableKey)
        }
        return table ?? standings[league.id]
    }

    // MARK: Live table (round 17j)

    /// What the table counted when a game was first seen (by game id): its
    /// teams' games played then; empty when the table counts it already.
    /// The game is added while the table still shows those numbers.
    private var liveBaseline: [String: [String: Int]] = [:]

    /// A league's games on now or ended in the last four hours.
    private func recentGames(_ league: League, now: Date) -> [SportsEvent] {
        guard league.sport == .football else { return [] }
        var seen: Set<String> = []
        var out: [SportsEvent] = []
        let prefix = league.id + "|"
        for (key, board) in boards where key.hasPrefix(prefix) {
            for event in board.events where event.state != .pre && event.start <= now
                && now.timeIntervalSince(event.start) < 4 * 3600 && seen.insert(event.id).inserted {
                let fixed = SportsStale.fix(event, sport: league.sport, now: now)
                if fixed.state == .live || fixed.state == .post { out.append(fixed) }
            }
        }
        return out
    }

    /// `table` with the league's games on now (and those just ended it
    /// doesn't count yet) counted at their score; nil when there are none
    /// (or their scores are hidden).
    func liveTable(_ table: SportsStandings, league: League, now: Date = Date()) -> SportsLiveTable.Result? {
        guard league.sport == .football, table.kind == .table else { return nil }
        let games = recentGames(league, now: now)
        guard !games.isEmpty else { return nil }
        var played: [String: Int] = [:]
        for group in table.groups {
            for row in group.rows { played[row.id] = Int(row.values["gamesPlayed"] ?? "") }
        }
        if liveBaseline.count > 300 { liveBaseline.removeAll() }
        let asked = standingsAt[league.id] ?? .distantPast
        var counted: [SportsLiveTable.Game] = []
        for event in games where !SportsSettings.shared.hides(event) {
            guard let home = event.home, let away = event.away,
                  let homeGoals = Int(home.score ?? ""), let awayGoals = Int(away.score ?? ""),
                  let homePlayed = played[home.team.id], let awayPlayed = played[away.team.id] else { continue }
            if liveBaseline[event.id] == nil {
                // Seen first after it ended, in a table asked well after
                // the kick-off: the table has it.
                let inTable = event.state == .post && asked > event.start.addingTimeInterval(150 * 60)
                liveBaseline[event.id] = inTable ? [:] : [home.team.id: homePlayed, away.team.id: awayPlayed]
            }
            guard let base = liveBaseline[event.id], base[home.team.id] == homePlayed, base[away.team.id] == awayPlayed else { continue }
            counted.append(SportsLiveTable.Game(id: event.id, home: home.team.id, away: away.team.id,
                                                homeGoals: homeGoals, awayGoals: awayGoals,
                                                homeLogo: home.team.logo, awayLogo: away.team.logo, live: event.state == .live))
        }
        return SportsLiveTable.apply(table, games: counted)
    }

    // MARK: Motorsport (round 18)

    private var raceWeekends: [String: (at: Date, weekend: SportsRaceWeekend)] = [:]

    /// The championships: Formula 1's drivers and constructors (Jolpica),
    /// MotoGP's, Moto2's and Moto3's riders (MotoGP's API).
    nonisolated private static func raceStandings(_ league: League, year: Int) async -> SportsStandings? {
        if league.onMotoGP {
            guard let seasonsURL = SportsRacing.motoGPSeasonsURL(), let seasons = await fetch(seasonsURL),
                  let season = SportsRacing.motoGPSeason(seasons, year: year)
                    ?? SportsRacing.motoGPSeason(seasons, year: year - 1),
                  let categoriesURL = SportsRacing.motoGPCategoriesURL(season: season),
                  let categoriesData = await fetch(categoriesURL) else { return nil }
            var groups: [SportsStandingsGroup] = []
            for category in SportsRacing.motoGPCategories(categoriesData) {
                guard let url = SportsRacing.motoGPStandingsURL(season: season, category: category.id),
                      let data = await fetch(url),
                      let group = SportsRacing.motoGPStandings(data, className: category.name) else { continue }
                groups.append(group)
            }
            return groups.isEmpty ? nil : SportsStandings(leagueId: league.id, kind: .racing, columns: SportsRacing.racingColumns, groups: groups)
        }
        for season in [year, year - 1] {
            guard let driversURL = SportsRacing.jolpicaDriversURL(year: season), let drivers = await fetch(driversURL) else { continue }
            var teams: Data?
            if let teamsURL = SportsRacing.jolpicaTeamsURL(year: season) { teams = await fetch(teamsURL) }
            if let table = SportsRacing.jolpicaStandings(leagueId: league.id, drivers: drivers, teams: teams) { return table }
        }
        return nil
    }

    /// A race weekend's sessions and results: Formula 1 from OpenF1,
    /// MotoGP's three classes from its API (kept 2 minutes while it's on,
    /// else 30).
    func raceWeekend(_ event: SportsEvent, league: League) async -> SportsRaceWeekend? {
        let maxAge: TimeInterval = event.state == .live ? 120 : 30 * 60
        if let kept = raceWeekends[event.id], Date().timeIntervalSince(kept.at) < maxAge { return kept.weekend }
        let weekend: SportsRaceWeekend?
        if league.onMotoGP, let eventID = event.espnId {
            weekend = await Self.motoGPWeekend(eventID: eventID, year: Self.calendar.component(.year, from: event.start))
        } else if league.id == "racing/f1" {
            weekend = await Self.f1Weekend(from: event.start, to: event.end ?? event.start.addingTimeInterval(3 * 24 * 3600))
        } else {
            weekend = nil
        }
        guard let weekend else { return raceWeekends[event.id]?.weekend }
        if raceWeekends.count > 20 { raceWeekends.removeAll() }
        raceWeekends[event.id] = (Date(), weekend)
        return weekend
    }

    nonisolated private static func f1Weekend(from: Date, to: Date) async -> SportsRaceWeekend? {
        let year = Calendar.current.component(.year, from: from)
        guard let url = SportsRacing.openF1SessionsURL(year: year), let data = await fetch(url) else { return nil }
        let found = SportsRacing.openF1Sessions(data, from: from, to: to)
        guard !found.isEmpty else { return nil }
        let now = Date()
        // The drivers once (the latest session started), the results of
        // each session started, two at a time (OpenF1 asks for restraint).
        let started = found.filter { ($0.session.start ?? .distantFuture) <= now }
        var driverData: Data?
        if let last = started.last, let url = SportsRacing.openF1DriversURL(session: last.key) { driverData = await fetch(url) }
        let drivers = driverData
        var sessions = found.map(\.session)
        for chunk in stride(from: 0, to: started.count, by: 2).map({ Array(started[$0..<min($0 + 2, started.count)]) }) {
            await withTaskGroup(of: (String, [SportsRaceResult]).self) { group in
                for item in chunk {
                    group.addTask {
                        guard let url = SportsRacing.openF1ResultsURL(session: item.key), let data = await fetch(url) else {
                            return (item.session.id, [])
                        }
                        return (item.session.id, SportsRacing.openF1Results(data, drivers: drivers, kind: item.session.kind))
                    }
                }
                for await (id, results) in group {
                    if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].results = results }
                }
            }
        }
        return SportsRaceWeekend(classes: [SportsRaceClass(name: "Formula 1", sessions: sessions)])
    }

    nonisolated private static func motoGPWeekend(eventID: String, year: Int) async -> SportsRaceWeekend? {
        guard let seasonsURL = SportsRacing.motoGPSeasonsURL(), let seasons = await fetch(seasonsURL),
              let season = SportsRacing.motoGPSeason(seasons, year: year),
              let categoriesURL = SportsRacing.motoGPCategoriesURL(season: season),
              let categoriesData = await fetch(categoriesURL) else { return nil }
        let now = Date()
        var classes: [SportsRaceClass] = []
        for category in SportsRacing.motoGPCategories(categoriesData) {
            guard let url = SportsRacing.motoGPSessionsURL(event: eventID, category: category.id),
                  let data = await fetch(url) else { continue }
            var sessions = SportsRacing.motoGPSessions(data)
            let started = sessions.filter { ($0.start ?? .distantFuture) <= now }
            await withTaskGroup(of: (String, [SportsRaceResult]).self) { group in
                for session in started {
                    group.addTask {
                        guard let url = SportsRacing.motoGPClassificationURL(session: session.id), let data = await fetch(url) else {
                            return (session.id, [])
                        }
                        return (session.id, SportsRacing.motoGPClassification(data, kind: session.kind))
                    }
                }
                for await (id, results) in group {
                    if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].results = results }
                }
            }
            if !sessions.isEmpty { classes.append(SportsRaceClass(name: category.name, sessions: sessions)) }
        }
        return classes.isEmpty ? nil : SportsRaceWeekend(classes: classes)
    }

    // MARK: A game's page (17c)

    private var summaries: [String: (at: Date, extras: SportsGameExtras)] = [:]

    /// A game as the latest board has it.
    func event(id: String) -> SportsEvent? {
        for board in boards.values {
            if let event = board.events.first(where: { $0.id == id }) {
                return SportsStale.fix(event, sport: SportsCatalog.league(event.leagueId)?.sport, now: Date())
            }
        }
        for board in schedules.values {
            if let event = board.events.first(where: { $0.id == id }) {
                return SportsStale.fix(event, sport: SportsCatalog.league(event.leagueId)?.sport, now: Date())
            }
        }
        return nil
    }

    /// The summary of a game (scoring, stats, leaders, line-ups, table,
    /// info, chances): kept 25 s while it's on, 30 minutes otherwise (as
    /// Android's). OpenLigaDB: its goals and the table.
    /// `withAPI`: API-Football's part too (a game's page; the Sports page's
    /// panel doesn't spend your requests).
    func extras(for event: SportsEvent, withAPI: Bool = true) async -> SportsGameExtras? {
        guard let league = SportsCatalog.league(event.leagueId) else { return nil }
        if league.onOpenLiga {
            var extras = SportsGameExtras()
            extras.plays = openLigaGoals[event.id] ?? []
            extras.moments = SportsOpenLiga.moments(extras.plays, home: event.home?.team.name)
            // Form and meetings from the season's games (OpenLigaDB has no
            // summary of its own).
            let season = boards.values.flatMap(\.events).filter { $0.leagueId == league.id && $0.state == .post && $0.start < event.start }
                .sorted { $0.start < $1.start }
            for side in event.sides {
                let results = season.filter { $0.sides.contains { $0.team.id == side.team.id } }.suffix(5).map { game -> String in
                    let mine = game.sides.first { $0.team.id == side.team.id }
                    let other = game.sides.first { $0.team.id != side.team.id }
                    let us = Int(mine?.score ?? "") ?? 0, them = Int(other?.score ?? "") ?? 0
                    return us > them ? "W" : (us < them ? "L" : "D")
                }
                if !results.isEmpty { extras.form.append(SportsFormRow(teamId: side.team.id, team: side.team.name, results: results)) }
            }
            let ids = Set(event.sides.map(\.team.id))
            extras.meetings = season.filter { Set($0.sides.map(\.team.id)) == ids }.suffix(3).reversed().map { game in
                SportsMeeting(date: game.start, text: "\(game.home?.team.name ?? "") \(game.home?.score ?? "")–\(game.away?.score ?? "") \(game.away?.team.name ?? "")",
                              homeId: game.home?.team.id, awayId: game.away?.team.id,
                              homeScore: game.home?.score, awayScore: game.away?.score)
            }
            if let table = await loadStandings(league) {
                let around = table.around(Set(event.sides.map(\.team.id)))
                extras.tableTitle = around.title
                extras.tableHead = around.head
                extras.table = around.rows
            }
            // With your API-Football key (17h): cards, substitutions and
            // assists, the line-ups, stats, referee and venue.
            if withAPI, let detail = await SportsAPIFootballStore.shared.detail(for: event, league: league) {
                if !detail.moments.isEmpty { extras.moments = detail.moments }
                extras.lineups = [detail.home, detail.away].compactMap { $0 }
                if !detail.stats.isEmpty { extras.stats = detail.stats }
                extras.referee = detail.referee ?? extras.referee
                extras.venue = detail.venue ?? extras.venue
                extras.city = detail.city ?? extras.city
            }
            return extras
        }
        // Motorsport: no game summary (ESPN has none for a race); the
        // weekend's sessions from the series' own sources (round 18).
        if league.sport == .racing {
            var extras = SportsGameExtras()
            extras.venue = event.venue
            extras.city = event.city
            // The race page only: the Sports page's panel spends no requests.
            if withAPI { extras.race = await raceWeekend(event, league: league) }
            return extras
        }
        guard let espnId = event.espnId, let url = SportsSummary.url(league, espnId: espnId) else { return nil }
        let maxAge: TimeInterval = event.state == .live ? 25 : 30 * 60
        if let kept = summaries[event.id], Date().timeIntervalSince(kept.at) < maxAge { return kept.extras }
        guard let data = await Self.fetch(url) else { return summaries[event.id]?.extras }
        let extras = SportsSummary.parse(data, event: event, sport: league.sport)
        if summaries.count > 50 { summaries.removeAll() }
        summaries[event.id] = (Date(), extras)
        return extras
    }

    /// A game's league asked again now (its page, while it's on).
    func refreshGame(_ event: SportsEvent) async {
        guard let league = SportsCatalog.league(event.leagueId) else { return }
        let key = league.onOpenLiga ? league.id + "|S\(SportsOpenLiga.season(event.start))"
            : (league.onMotoGP ? league.id + "|Y\(Self.calendar.component(.year, from: event.start))"
                               : league.id + "|" + SportsESPN.espnDay(event.start))
        guard let data = await Self.fetchBoard(league, key: key) else { return }
        store(league, key: key, data: data)
    }

    nonisolated private static func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        // As Android: a desktop browser's name (ESPN answers it best).
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    // MARK: Disk

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("livetv-sports-boards.json")
    }

    private func load() {
        guard let url = Self.fileURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        boards = saved.boards
        leagueLogos = saved.logos
        schedules = saved.schedules ?? [:]
    }

    /// Saved a moment after the last change; days far from today dropped.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            let keep = Set((-(Self.daysBack + 1)...(Self.daysAhead + 1)).flatMap {
                SportsESPN.espnDays(from: Self.dayStart($0), to: Self.dayStart($0 + 1))
            })
            let season = "S\(SportsOpenLiga.season(Date()))"
            let kept = self.boards.filter {
                let tail = String($0.key.split(separator: "|").last ?? "")
                return keep.contains(tail) || tail == season
            }
            let followed = Set(SportsSettings.shared.followed.map(\.key))
            let saved = Saved(boards: kept, logos: self.leagueLogos, schedules: self.schedules.filter { followed.contains($0.key) })
            let url = Self.fileURL
            Task.detached(priority: .utility) {
                guard let url, let data = try? JSONEncoder().encode(saved) else { return }
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
