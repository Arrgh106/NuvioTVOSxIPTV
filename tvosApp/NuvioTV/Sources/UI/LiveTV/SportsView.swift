import Combine
import SwiftUI

/// Fork (Live TV step 17b): the Sports page, as Android's: on top the sports
/// of the day and the days around; below the day's games by league, two in
/// a row, each in its teams' colours, the one in focus described on the
/// right. Scores come from ESPN (no key).
struct SportsView: View {
    @ObservedObject private var store = SportsStore.shared
    @ObservedObject private var settings = SportsSettings.shared
    /// Your channels showing the games (17e).
    @ObservedObject private var matcher = SportsChannelMatcher.shared
    @State private var sport: Sport?
    /// My Teams, the day's games, or the tables (17d, as Android's chips).
    @State private var page: Page = .events
    @State private var liveOnly = false
    @State private var focusedID: String?
    @State private var showsQuickMenu = false
    @State private var showsLeagues = false
    @State private var showsTeams = false
    @State private var showsSports = false
    /// What's behind every page: the game (or team) in focus, kept while
    /// nothing is.
    @State private var scene: SportsScene?
    /// The game page open (17c).
    @State private var openGame: SportsGameID?
    /// A sport chip being moved (long press), or the Tables page's league
    /// chip: the rest of the page holds still.
    @State private var movingSport: Sport?
    @State private var movingLeague = false
    /// Menu goes one level up: from the games to the day, from the day (or
    /// a page) to the page's chip on top, from there out of Sports.
    @FocusState private var chipFocus: String?
    /// The game in focus (round 17j: down from the day lands on the first).
    @FocusState private var gameFocus: String?
    /// Where focus was last: "chips" (on top), "days", "games". Up and
    /// down land on what's chosen in the next row, not on what the system
    /// finds right above or below (Tomorrow under All Events, Wed 2 over a
    /// game).
    @State private var lastArea: String?
    /// The focused games' summaries (their goals for the panel).
    @State private var panelExtras: [String: SportsGameExtras] = [:]
    /// Redrawn every 30 s (clocks, time bars, Today).
    @State private var tick = Date()

    enum Page { case myTeams, events, tables }

    private static let cardWidth: CGFloat = 380
    private static let paneWidth: CGFloat = 60 + 2 * cardWidth + 28 + 30
    private static let columns = [GridItem(.fixed(cardWidth), spacing: 28, alignment: .top),
                                  GridItem(.fixed(cardWidth), spacing: 28, alignment: .top)]

    private var allGames: [(league: League, events: [SportsEvent])] { store.games(day: store.dayOffset, now: tick) }

    private var shown: [(league: League, events: [SportsEvent])] {
        allGames.compactMap { item in
            guard sport == nil || item.league.sport == sport else { return nil }
            let events = liveOnly ? item.events.filter { $0.state == .live } : item.events
            return events.isEmpty ? nil : (item.league, events)
        }
    }

    var body: some View {
        let games = shown
        let focused = games.flatMap(\.events).first { $0.id == focusedID } ?? games.first?.events.first
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 60)
                .padding(.top, 30)
                .focusSection()
                .disabled(movingLeague)
            Group {
            switch page {
            case .myTeams:
                SportsMyTeamsView(now: tick, onOpen: { openGame = SportsGameID(id: $0.id) },
                                  onFocus: { scene = SportsScene(event: $0) })
                    .focusSection()
                    .onExitCommand { chipFocus = "page.myTeams" }
            case .tables:
                SportsTablesView(onFocus: { scene = SportsScene(team: $0) }, onMoving: { movingLeague = $0 },
                                 onExitChips: { chipFocus = "page.tables" })
                    .focusSection()
            case .events:
            dayStrip
                .padding(.top, 14)
                .focusSection()
                .onExitCommand { chipFocus = pageChipID }
            HStack(alignment: .top, spacing: 30) {
                // Its own section: down from any day lands on a game, even
                // one not right below it.
                list(games)
                    .frame(width: Self.paneWidth)
                    .focusSection()
                    .onExitCommand { chipFocus = "day.\(store.dayOffset)" }
                GeometryReader { box in
                    details(focused, width: max(box.size.width - 56, 200))
                        .padding(28)
                        .frame(width: box.size.width, height: box.size.height, alignment: .topLeading)
                        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .padding(.top, 20)
                .padding(.bottom, 40)
                .padding(.trailing, 60)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            }
            }
            .disabled(movingSport != nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(showsQuickMenu)
        // The same backdrop on every page (the stadium, the teams' colours).
        .background { SportsBackdrop(scene: scene) }
        .task(id: page == .events ? focused?.id : nil) {
            if page == .events, let focused { scene = SportsScene(event: focused) }
        }
        .overlay(alignment: .topTrailing) {
            if showsQuickMenu {
                SportsQuickMenu(onLeagues: { showsQuickMenu = false; showsLeagues = true },
                                onTeams: { showsQuickMenu = false; showsTeams = true },
                                onSports: { showsQuickMenu = false; showsSports = true },
                                onClose: { showsQuickMenu = false })
                    .padding(.top, 20)
                    .padding(.trailing, 40)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: showsQuickMenu)
        .sheet(isPresented: $showsLeagues) { SportsLeaguesPicker() }
        .sheet(isPresented: $showsTeams) { SportsTeamsPicker() }
        .sheet(isPresented: $showsSports) { SportsSportsPicker() }
        // Moving a sport chip: a layer of its own (nothing else to reach,
        // not even the app's side menu).
        .fullScreenCover(isPresented: Binding(get: { movingSport != nil }, set: { if !$0 { movingSport = nil } })) {
            if let moving = movingSport {
                SportsMoveOverlay(movingID: moving.rawValue, items: {
                    let sports = Set(allGames.map(\.league.sport))
                    return settings.visibleSports.filter { sports.contains($0) }
                        .map { SportsMoveItem(id: $0.rawValue, title: $0.label, league: nil, symbol: SportsSymbols.symbol($0)) }
                }, onMove: { direction in
                    let sports = Set(allGames.map(\.league.sport))
                    let shown = settings.visibleSports.filter { sports.contains($0) }
                    let offset: Int
                    switch direction {
                    case .left: offset = -1
                    case .right: offset = 1
                    case .up: offset = -100
                    case .down: offset = 100
                    @unknown default: offset = 0
                    }
                    settings.moveSport(moving, by: offset, among: shown)
                }, onDone: { movingSport = nil })
            }
        }
        .fullScreenCover(item: $openGame) { game in SportsGamePage(eventID: game.id) }
        // Back from watching a game (Menu in full screen): its page again.
        .onReceive(LiveTVWatch.shared.$reopenGame) { id in
            guard let id else { return }
            LiveTVWatch.shared.reopenGame = nil
            openGame = SportsGameID(id: id)
        }
        .onAppear {
            settings.reload()
            store.setVisible(true)
            matcher.refresh()
        }
        .onDisappear { store.setVisible(false) }
        // A day with 3. Liga games: API-Football's list of the day asked
        // ahead (one request, kept), so a game's page needs one only.
        .task(id: store.dayOffset) {
            let events = allGames.filter { SportsAPIFootball.leagueIDs[$0.league.id] != nil }.flatMap(\.events)
            if !events.isEmpty { await SportsAPIFootballStore.shared.prepare(events) }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { tick = $0; matcher.refresh() }
        .onChange(of: store.boards.count) { _, _ in matcher.refresh() }
        .onChange(of: chipFocus) { old, new in routeChips(from: old, to: new) }
        .onChange(of: gameFocus) { old, new in routeGames(from: old, to: new) }
    }

    // MARK: Up and down (round 17j)

    /// Where focus is, as it moves (kept while it's away: a game's page,
    /// the quick menu), so a row it comes into offers only its chosen
    /// element: the system goes straight there, no stop on what's right
    /// below or above (Mon 7 under Racing) and no jump after.
    private func routeChips(from old: String?, to new: String?) {
        guard let new else {
            // Into a page's own content (My Teams, Tables).
            if page != .events { lastArea = "content" }
            return
        }
        lastArea = new.hasPrefix("day.") ? "days" : "chips"
    }

    private func routeGames(from old: String?, to new: String?) {
        if new != nil { lastArea = "games" }
    }

    /// A row's other elements take focus only once focus is in the row.
    private func reachable(_ area: String, chosen: Bool) -> Bool {
        chosen || lastArea == area
    }

    /// Another page or sport: the day back to Today; a sport with nothing
    /// today but on the day shown stays on that day (Racing on the day
    /// after a Grand Prix).
    private func switchTo(_ change: () -> Void) {
        let before = pageChipID
        change()
        guard pageChipID != before else { return }
        focusedID = nil
        if let sport, page == .events, !hasGames(sport, day: 0), hasGames(sport, day: store.dayOffset) { return }
        store.dayOffset = 0
    }

    private func hasGames(_ sport: Sport, day: Int) -> Bool {
        store.games(day: day, now: tick).contains { $0.league.sport == sport && !$0.events.isEmpty }
    }

    /// The chip on top of the page shown (Menu lands there).
    private var pageChipID: String {
        switch page {
        case .myTeams: return "page.myTeams"
        case .tables: return "page.tables"
        case .events: return liveOnly ? "page.live" : (sport.map { "sport." + $0.rawValue } ?? "page.all")
        }
    }

    // MARK: Header

    /// All, the sports of the day, Live; on the right the quick menu and
    /// Refresh.
    private var header: some View {
        let games = allGames
        let sports = Set(games.map(\.league.sport))
        let liveCount = games.reduce(0) { $0 + $1.events.filter { $0.state == .live }.count }
        // The chosen chip may be gone (a sport without a league shown):
        // then every chip takes focus.
        let chosenThere = page != .events || sport == nil || Set(settings.shownLeagues.map(\.sport)).contains(sport!)
        let open = lastArea == "chips" || !chosenThere
        return HStack(spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    Group {
                    SportsChip(title: L10n.string("livetv_sports_my_teams", fallback: "My Teams"), systemImage: SportsSymbols.myTeams,
                               selected: page == .myTeams, focus: $chipFocus, focusID: "page.myTeams") {
                        switchTo { page = .myTeams }
                        store.loadFollowed()
                    }
                    .disabled(!open && pageChipID != "page.myTeams")
                    SportsChip(title: L10n.string("livetv_sports_all", fallback: "All Events"),
                               selected: page == .events && sport == nil && !liveOnly, focus: $chipFocus, focusID: "page.all") {
                        switchTo {
                            page = .events
                            sport = nil
                            liveOnly = false
                        }
                    }
                    .disabled(!open && pageChipID != "page.all")
                    SportsChip(title: liveCount > 0 ? L10n.format("livetv_sports_live_count", fallback: "Live (%d)", liveCount)
                                                    : L10n.string("livetv_sports_live", fallback: "Live"),
                               systemImage: SportsSymbols.live,
                               selected: page == .events && liveOnly, focus: $chipFocus, focusID: "page.live") {
                        switchTo {
                            page = .events
                            liveOnly.toggle()
                        }
                    }
                    .disabled(!open && pageChipID != "page.live")
                    SportsChip(title: L10n.string("livetv_sports_tables", fallback: "Tables"), systemImage: SportsSymbols.tables, selected: page == .tables,
                               focus: $chipFocus, focusID: "page.tables") {
                        switchTo { page = .tables }
                    }
                    .disabled(!open && pageChipID != "page.tables")
                    }
                    // Still while a sport chip moves.
                    .disabled(movingSport != nil)
                    // The fixed chips apart from the sports you can move.
                    SportsChipDivider()
                    // Your sports, in your order (Settings → Sports): every
                    // one with a league shown, whatever the day (round 18: a
                    // chip that came and went with the day left focus
                    // nowhere).
                    let leagueSports = Set(settings.shownLeagues.map(\.sport))
                    let shownSports = settings.visibleSports.filter { leagueSports.contains($0) }
                    ForEach(shownSports, id: \.self) { item in
                        SportsChip(title: item.label, systemImage: SportsSymbols.symbol(item), selected: page == .events && sport == item,
                                   onLongPress: { movingSport = item },
                                   focus: $chipFocus, focusID: "sport." + item.rawValue) {
                            switchTo {
                                page = .events
                                sport = sport == item ? nil : item
                            }
                        }
                        .disabled((movingSport != nil && movingSport != item) || (!open && pageChipID != "sport." + item.rawValue))
                    }
                }
                .padding(.vertical, 14)
                .padding(.leading, 10)
                // Room past the fade: the last chip scrolls clear of it.
                .padding(.trailing, 80)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.95),
                                         .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            // On a sport: how to move it (in the row's own space, nothing moves).
            .overlay(alignment: .topTrailing) {
                SportsMoveTip(chip: chipFocus?.hasPrefix("sport.") == true && movingSport == nil ? chipFocus : nil)
                    .padding(.trailing, 90)
                    .offset(y: -10)
            }
            Spacer(minLength: 12)
            Group {
                // Named too: back from them along the row isn't "from outside".
                SportsChip(systemImage: "arrow.clockwise", selected: false, spinning: store.pending > 0,
                           focus: $chipFocus, focusID: "tool.refresh") { store.refresh() }
                    .accessibilityLabel(L10n.string("livetv_refresh", fallback: "Refresh"))
                SportsChip(systemImage: "gearshape", selected: false, focus: $chipFocus, focusID: "tool.menu") { showsQuickMenu = true }
                    .accessibilityLabel(L10n.string("livetv_sports_quick_menu", fallback: "Sports options"))
            }
            .disabled(movingSport != nil || !open)
        }
    }

    /// A week back to a week ahead.
    private var dayStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(-SportsStore.daysBack...SportsStore.daysAhead, id: \.self) { offset in
                        SportsChip(title: Self.dayTitle(offset), selected: store.dayOffset == offset, small: true,
                                   focus: $chipFocus, focusID: "day.\(offset)") {
                            store.dayOffset = offset
                            focusedID = nil
                        }
                        .disabled(!reachable("days", chosen: offset == store.dayOffset))
                        .id(offset)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 12)
            }
            .scrollClipDisabledIfAvailable()
            .onAppear { proxy.scrollTo(store.dayOffset, anchor: .center) }
        }
    }

    static func dayTitle(_ offset: Int) -> String {
        switch offset {
        case 0: return L10n.string("livetv_cal_today", fallback: "Today")
        case -1: return L10n.string("livetv_cal_yesterday", fallback: "Yesterday")
        case 1: return L10n.string("livetv_cal_tomorrow", fallback: "Tomorrow")
        default:
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE d")
            return formatter.string(from: SportsStore.dayStart(offset))
        }
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        switch LiveTVSettings.shared.clock {
        case .hours24: formatter.dateFormat = "HH:mm"
        case .hours12: formatter.dateFormat = "h:mm a"
        case .system: formatter.setLocalizedDateFormatFromTemplate("jmm")
        }
        return formatter.string(from: date)
    }

    // MARK: Games

    @ViewBuilder
    private func list(_ games: [(league: League, events: [SportsEvent])]) -> some View {
        if games.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: store.pending > 0 ? "hourglass" : "sportscourt")
                    .font(.system(size: 60))
                    .foregroundColor(.white.opacity(0.6))
                Text(store.pending > 0
                     ? L10n.string("livetv_sports_loading", fallback: "Getting the games…")
                     : (liveOnly ? L10n.string("livetv_sports_none_live", fallback: "Nothing live right now.")
                                 : (sport.map { L10n.format("livetv_sports_none_sport_format", fallback: "No %@ this day.", $0.label) }
                                    ?? L10n.string("livetv_sports_none", fallback: "No games this day in your leagues. Add leagues with the gear (Leagues)."))))
                    .font(.system(size: 24))
                    .foregroundColor(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 700)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 36) {
                    ForEach(games, id: \.league.id) { item in
                        VStack(alignment: .leading, spacing: 14) {
                            leagueHeader(item.league, count: item.events.count)
                            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 24) {
                                ForEach(item.events) { event in
                                    SportsGameCard(event: event, league: item.league, width: Self.cardWidth,
                                                   hideScores: settings.hides(event), now: tick,
                                                   focus: $gameFocus,
                                                   onFocus: { focusedID = event.id },
                                                   onOpen: { openGame = SportsGameID(id: event.id) })
                                    .disabled(!reachable("games", chosen: event.id == games.first?.events.first?.id))
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 60)
                .padding(.vertical, 20)
            }
        }
    }

    private func leagueHeader(_ league: League, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SportsLeagueLogo(league: league, logo: store.leagueLogos[league.id], size: 36)
                Text(league.name)
                    .font(.system(size: 28, weight: .bold))
                Spacer()
                Text("\(count)")
                    .font(.system(size: 18, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.15), in: Capsule())
            }
            Rectangle().fill(Color.white.opacity(0.25)).frame(height: 2)
        }
        .frame(width: 2 * Self.cardWidth + 28)
    }

    // MARK: The game in focus

    @ViewBuilder
    private func details(_ event: SportsEvent?, width: CGFloat) -> some View {
        if let event, let league = SportsCatalog.league(event.leagueId) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    SportsLeagueLogo(league: league, logo: store.leagueLogos[league.id], size: 30)
                    Text(league.name)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                    if event.state == .live { SportsLiveBadge() }
                }
                if event.sides.count == 2 {
                    SportsMatchup(event: event, league: league, hideScores: settings.hides(event), width: width,
                                  places: places(event, league: league), showsForm: true)
                } else {
                    Text(event.title)
                        .font(.system(size: 40, weight: .bold))
                        .lineLimit(3)
                }
                // "52' · MHPArena" in one line.
                HStack(spacing: 10) {
                    Text(Self.whenLine(event, hideScores: settings.hides(event)))
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(LiveTVTheme.accent)
                    if let place = event.venue ?? event.subtitle {
                        Text("·").foregroundColor(.white.opacity(0.5))
                        Label(place, systemImage: "mappin.and.ellipse")
                            .font(.system(size: 20))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                if let situation = event.situation, !settings.hides(event) {
                    Text(situation).font(.system(size: 21)).foregroundColor(.white.opacity(0.8))
                }
                if let note = event.note {
                    Text(note).font(.system(size: 20)).foregroundColor(.white.opacity(0.7))
                }
                SportsWatchLine(event: event)
                if settings.showsBroadcasts, !event.broadcasts.isEmpty, matcher.channels(for: event).isEmpty {
                    Label(event.broadcasts.prefix(5).joined(separator: ", "), systemImage: "tv")
                        .font(.system(size: 20))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(2)
                }
                if !settings.hides(event), event.state != .pre {
                    SportsPeriodTable(event: event, league: league)
                }
                extrasSection(event, league: league)
            }
            .frame(width: width, alignment: .topLeading)
            // Its summary (goals, odds) once focus rests on it.
            .task(id: event.id) {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, event.espnId != nil || league.onOpenLiga else { return }
                if let extras = await store.extras(for: event, withAPI: false) {
                    if panelExtras.count > 40 { panelExtras.removeAll() }
                    panelExtras[event.id] = extras
                }
            }
        }
    }

    /// The goals so far, then the odds in one line.
    @ViewBuilder
    private func extrasSection(_ event: SportsEvent, league: League) -> some View {
        let extras = panelExtras[event.id]
        let odds = event.odds ?? extras?.odds
        if let extras, !settings.hides(event), event.state != .pre, !extras.moments.isEmpty {
            panelSection(league.sport == .football ? L10n.string("livetv_sports_goals", fallback: "Goals")
                                                   : L10n.string("livetv_sports_scoring", fallback: "Scoring")) {
                SportsMomentsSummary(moments: extras.moments, event: event, limit: 4)
            }
        }
        if settings.showsOdds, let odds, !odds.isEmpty, event.state != .post {
            SportsOddsView(odds: odds, event: event, league: league, compact: true)
                .padding(.top, 4)
        }
    }

    /// Both teams' places in their table.
    private func places(_ event: SportsEvent, league: League) -> [String: Int] {
        SportsMatchup.places(event, table: store.standings[league.id])
    }

    private func panelSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 15, weight: .heavy))
                .foregroundColor(.white.opacity(0.5))
            content()
        }
        .padding(.top, 4)
    }

    /// ESPN's short words in full: FT (full time), HT (half time), AET
    /// (after extra time), penalties.
    static func readable(_ status: String) -> String {
        switch status.trimmingCharacters(in: .whitespaces).uppercased() {
        case "FT": return L10n.string("livetv_sports_full_time", fallback: "Full Time")
        case "HT": return L10n.string("livetv_sports_half_time", fallback: "Half Time")
        case "AET": return L10n.string("livetv_sports_after_extra", fallback: "After Extra Time")
        case "FT-PENS", "PENS", "AP", "FT-PEN": return L10n.string("livetv_sports_after_pens", fallback: "After Penalties")
        default: return status
        }
    }

    /// "Today · 20:30", "2nd Half · 67'", "Final".
    static func whenLine(_ event: SportsEvent, hideScores: Bool) -> String {
        switch event.state {
        case .pre:
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
            let day = Calendar.current.isDateInToday(event.start) ? L10n.string("livetv_cal_today", fallback: "Today")
                : Calendar.current.isDateInTomorrow(event.start) ? L10n.string("livetv_cal_tomorrow", fallback: "Tomorrow")
                : formatter.string(from: event.start)
            return event.hasTime ? day + " · " + clock(event.start) : day
        case .live:
            return hideScores ? L10n.string("livetv_sports_live", fallback: "Live")
                : readable(event.status ?? L10n.string("livetv_sports_live", fallback: "Live"))
        case .post:
            return hideScores ? L10n.string("livetv_sports_over", fallback: "Over") : readable(event.status ?? "Final")
        case .off:
            return event.status ?? "Postponed"
        }
    }
}

/// A game: the league and when on top, then each team on its colour with
/// its logo, name and score; a time bar while it's on.
struct SportsGameCard: View {
    /// Clubs' names in your language (redraws when they arrive).
    @ObservedObject private var names = SportsTeamNames.shared
    let event: SportsEvent
    let league: League
    let width: CGFloat
    let hideScores: Bool
    let now: Date
    /// The day too (My Teams: games of other days).
    var withDate = false
    /// The page's focus on games (by game id).
    var focus: FocusState<String?>.Binding? = nil
    let onFocus: () -> Void
    let onOpen: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if event.state == .live { SportsLiveBadge() }
                    Text(when)
                        .font(.system(size: 18, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    // On your channels (17e) or ESPN's (the US and Canada's): the
                    // sign only; which ones the panel and the game's page say.
                    if !SportsChannelMatcher.shared.channels(for: event).isEmpty
                        || (SportsSettings.shared.showsBroadcasts && !event.broadcasts.isEmpty) {
                        Image(systemName: "tv")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white.opacity(0.8))
                            .accessibilityLabel(L10n.string("livetv_sports_on_tv", fallback: "On TV"))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                if event.sides.count == 2 {
                    ForEach(Array(event.ordered(league.sport).enumerated()), id: \.offset) { _, side in
                        band(side)
                    }
                } else {
                    Text(event.title)
                        .font(.system(size: 22, weight: .bold))
                        .lineLimit(2)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
                        .background(Color(sportsARGB: league.color).opacity(0.6))
                    if let note = event.note {
                        Text(note).font(.system(size: 16)).foregroundColor(.white.opacity(0.7))
                            .padding(.horizontal, 14).frame(height: 28)
                    }
                }
                // How far the game is.
                GeometryReader { box in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.12))
                        Rectangle().fill(LiveTVTheme.accent).frame(width: box.size.width * progress)
                    }
                }
                .frame(height: 4)
                .opacity(event.state == .live ? 1 : 0)
            }
            .foregroundColor(.white)
            .frame(width: width)
            .background(Color.black.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(focused ? Color.white : Color.white.opacity(0.1), lineWidth: focused ? 4 : 1))
            .scaleEffect(focused ? 1.05 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
        }
        .buttonStyle(LiveTVInvisibleButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: focus, id: event.id))
        .onChange(of: focused) { _, now in if now { onFocus() } }
    }

    /// "Sat 29 Nov · FT" for another day (My Teams), else the state.
    private var when: String {
        let line = SportsView.whenLine(event, hideScores: hideScores)
        guard withDate, event.state != .pre, !Calendar.current.isDateInToday(event.start) else { return line }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return formatter.string(from: event.start) + " · " + line
    }

    /// The clock's share of the game, else the time since the start
    /// against the league's usual length.
    private var progress: CGFloat {
        if let value = event.progress { return CGFloat(value) }
        let done = now.timeIntervalSince(event.start) / Double(league.minutes * 60)
        return CGFloat(min(max(done, 0.02), 0.98))
    }

    private func band(_ side: SportsSide) -> some View {
        let argb = side.team.color ?? side.team.altColor ?? 0xFF333A45
        let color = Color(sportsARGB: argb)
        let showScore = event.hasScore && !hideScores
        let won = showScore && event.state == .post && side.winner
        return HStack(spacing: 12) {
            SportsTeamLogo(team: side.team, size: 40)
            Text(names.short(side.team))
                .font(.system(size: 22, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 8)
            if showScore {
                if won {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: 12, weight: .bold))
                }
                Text(side.score ?? "")
                    .font(.system(size: 28, weight: won || event.state != .post ? .heavy : .medium))
                    .monospacedDigit()
            }
        }
        .foregroundColor(SportsColors.isLight(argb) ? .black : .white)
        .padding(.horizontal, 14)
        .frame(height: 56)
        .background(
            LinearGradient(colors: [color, color.opacity(SportsColors.isLight(argb) ? 0.85 : 0.5)], startPoint: .leading, endPoint: .trailing))
    }
}

/// A team's logo on a light disc (ESPN's logos are made for light
/// backgrounds), else its short name.
struct SportsTeamLogo: View {
    let team: TeamInfo
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.92))
            if let url = SportsTeamLogo.url(team.logo, size: size) {
                SportsImage(url: url, pixels: SportsImageSize.bucket(size)) { initials }
                    .padding(size * 0.14)
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
    }

    private var initials: some View {
        Text(team.abbr.isEmpty ? String(team.name.prefix(3)).uppercased() : team.abbr)
            .font(.system(size: size * 0.28, weight: .heavy))
            .foregroundColor(.black.opacity(0.75))
            .minimumScaleFactor(0.5)
    }

    /// ESPN's logos at the size shown (its own resizer).
    static func url(_ link: String?, size: CGFloat) -> URL? {
        guard let link, let url = URL(string: link) else { return nil }
        // Wikimedia's (OpenLigaDB's logos): a thumbnail about the size shown.
        if url.host == "upload.wikimedia.org" {
            return URL(string: SportsOpenLiga.thumbnail(link, pixels: Int(size * 2))) ?? url
        }
        guard url.host?.hasSuffix("espncdn.com") == true else { return url }
        let pixels = Int(size * 2)
        return URL(string: "https://a.espncdn.com/combiner/i?img=\(url.path)&w=\(pixels)&h=\(pixels)") ?? url
    }
}

struct SportsLiveBadge: View {
    var body: some View {
        Text("LIVE")
            .font(.system(size: 14, weight: .heavy))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.red, in: Capsule())
    }
}

/// The Sports page's quick menu (the gear, as the guide's and the
/// calendar's).
private struct SportsQuickMenu: View {
    let onLeagues: () -> Void
    let onTeams: () -> Void
    let onSports: () -> Void
    let onClose: () -> Void
    @ObservedObject private var settings = SportsSettings.shared
    @FocusState private var focused: Int?
    @State private var choosingRegion = false
    @State private var choosingScores = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("livetv_sports_quick_menu", fallback: "Sports options"))
                .font(.system(size: LiveTVTheme.Font.secondary, weight: .bold))
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            LiveTVQuickRow(title: L10n.string("livetv_sports_scores", fallback: "Scores"),
                           value: settings.scoreMode.title, isFocused: focused == 0) { choosingScores = true }
                .focused($focused, equals: 0)
            LiveTVQuickRow(title: L10n.string("livetv_sports_region", fallback: "Your Region"),
                           value: settings.region.isEmpty
                               ? L10n.format("livetv_settings_calendar_zone_device", fallback: "Apple TV: %@",
                                             SportsCatalog.regionName(settings.effectiveRegion))
                               : SportsCatalog.regionName(settings.region),
                           isFocused: focused == 1) {
                choosingRegion = true
            }
            .focused($focused, equals: 1)
            LiveTVQuickRow(title: L10n.string("livetv_sports_leagues", fallback: "Leagues…"),
                           value: "\(settings.shownLeagues.count)", isFocused: focused == 2, action: onLeagues)
                .focused($focused, equals: 2)
            LiveTVQuickRow(title: L10n.string("livetv_sports_my_teams_menu", fallback: "My Teams…"),
                           value: "\(settings.followed.count)", isFocused: focused == 3, action: onTeams)
                .focused($focused, equals: 3)
            LiveTVQuickRow(title: L10n.string("livetv_sports_sports_menu", fallback: "Sports…"),
                           value: "\(settings.visibleSports.count)", isFocused: focused == 4, action: onSports)
                .focused($focused, equals: 4)
        }
        .padding(18)
        .frame(width: 720)
        .liveTVGlass(cornerRadius: 24)
        .focusSection()
        .onAppear { focused = 0 }
        .onExitCommand(perform: onClose)
        // Nuvio's picker windows (as its language picker).
        .liveTVPicker(isPresented: $choosingScores) {
            LiveTVPickerWindow(
                title: L10n.string("livetv_sports_scores", fallback: "Scores"),
                subtitle: L10n.string("livetv_sports_scores_detail", fallback: "Hide Live Scores: results of games that are over show, running games don't."),
                systemImage: "eye.slash",
                options: SportsSettings.ScoreMode.allCases.map { LiveTVPickerOption(id: $0.rawValue, title: $0.title) },
                selected: settings.scoreMode.rawValue,
                onPick: { if let mode = SportsSettings.ScoreMode(rawValue: $0) { settings.scoreMode = mode } },
                onClose: { choosingScores = false })
        }
        .liveTVPicker(isPresented: $choosingRegion) {
            LiveTVPickerWindow(
                title: L10n.string("livetv_sports_region", fallback: "Your Region"),
                subtitle: L10n.string("livetv_sports_region_detail", fallback: "Which leagues are on at first: a country gets what's on everywhere and its own football."),
                systemImage: "globe",
                options: [LiveTVPickerOption(id: "", title: L10n.format("livetv_settings_calendar_zone_device", fallback: "Apple TV: %@",
                                                                       SportsCatalog.regionName(SportsCatalog.region(ofCountry: SportsSettings.country))))]
                    + SportsCatalog.regions.map { LiveTVPickerOption(id: $0.code, title: $0.name) },
                selected: settings.region,
                onPick: { settings.region = $0 },
                onClose: { choosingRegion = false })
        }
    }
}

/// Which leagues All Events shows, by sport (as Android's Leagues dialog),
/// as Nuvio's settings sheets (as its AI Subtitles sheet): a row per sport that
/// opens and closes (how many of its leagues are on), and under an open
/// one each league with its logo and a switch; football by country first.
/// Only open rows' leagues are made, so the list stays short and scrolls
/// smoothly; logos are asked for as rows come into view, kept in the app's
/// image cache.
struct SportsLeaguesPicker: View {
    @ObservedObject private var settings = SportsSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var open: Set<Sport> = []
    @State private var openAreas: Set<String> = []
    @State private var showsOrder = false

    var body: some View {
        let leagues = SportsCatalog.all.filter(\.hasFeed)
        let sports = settings.visibleSports.filter { sport in leagues.contains { $0.sport == sport } }
        LiveTVSheetPage(
            title: L10n.string("livetv_sports_leagues_title", fallback: "Leagues in All Events"),
            subtitle: L10n.string("livetv_sports_leagues_detail", fallback: "Your region's leagues are on; turn any on or off.")
        ) {
            // The order of the leagues that are on (also: hold OK on a
            // league in Tables, then the arrows).
            let shown = settings.shownLeagues
            SportsGroupRow(title: L10n.string("livetv_sports_league_order", fallback: "Order"),
                           subtitle: L10n.string("livetv_sports_league_order_detail", fallback: "The leagues that are on, in your order"),
                           isOpen: showsOrder, action: { showsOrder.toggle() }) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 24, weight: .bold)).foregroundColor(LiveTVTheme.accent)
            }
            if showsOrder {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, league in
                    HStack(spacing: 12) {
                        HStack(spacing: 14) {
                            SportsLeagueLogo(league: league, logo: SportsStore.shared.leagueLogos[league.id], size: 40)
                            SportsRowTitle(title: league.name)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        SportsMoveButton(systemImage: "chevron.up", enabled: index > 0) {
                            settings.moveLeague(league.id, to: index - 1, among: shown)
                        }
                        SportsMoveButton(systemImage: "chevron.down", enabled: index < shown.count - 1) {
                            settings.moveLeague(league.id, to: index + 1, among: shown)
                        }
                    }
                    .padding(.leading, 40)
                    .focusSection()
                }
            }
            ForEach(sports, id: \.self) { sport in
                let list = leagues.filter { $0.sport == sport }
                SportsGroupRow(title: sport.label, subtitle: count(list), isOpen: open.contains(sport),
                               action: { if open.contains(sport) { open.remove(sport) } else { open.insert(sport) } }) {
                    Image(systemName: SportsSymbols.symbol(sport)).font(.system(size: 28, weight: .semibold))
                }
                if open.contains(sport) {
                    if sport == .football {
                        // Football by country (yours first), then its leagues.
                        ForEach(SportsTeams.orderedAreas(Set(list.map(SportsTeams.footballArea)), country: settings.footballCountry),
                                id: \.self) { area in
                            let inArea = list.filter { SportsTeams.footballArea($0) == area }
                            let info = SportsTeams.areaName(area)
                            SportsGroupRow(title: info.name, subtitle: count(inArea), isOpen: openAreas.contains(area),
                                           action: { if openAreas.contains(area) { openAreas.remove(area) } else { openAreas.insert(area) } }) {
                                Text(info.flag).font(.system(size: 30))
                            }
                            .padding(.leading, 40)
                            if openAreas.contains(area) {
                                ForEach(inArea) { league in
                                    SportsLeagueRow(league: league)
                                        .padding(.leading, 80)
                                }
                            }
                        }
                    } else {
                        ForEach(list) { league in
                            SportsLeagueRow(league: league)
                                .padding(.leading, 40)
                        }
                    }
                }
            }
        }
        .onAppear {
            // The sports with leagues on start open.
            if open.isEmpty, let first = sports.first(where: { sport in leagues.contains { $0.sport == sport && settings.isShown($0) } }) {
                open = [first]
            }
            // Your own country's football starts open.
            if openAreas.isEmpty, let own = SportsCatalog.espnCountry[settings.footballCountry.uppercased()] {
                openAreas = [own]
            }
        }
        .onExitCommand { dismiss() }
    }

    /// "5 of 130 leagues on".
    private func count(_ list: [League]) -> String {
        L10n.format("livetv_sports_leagues_count_format", fallback: "%d of %d leagues on", list.filter(settings.isShown).count, list.count)
    }
}

/// One league: its logo, name and a switch (Nuvio's row look).
private struct SportsLeagueRow: View {
    let league: League
    @ObservedObject private var settings = SportsSettings.shared
    @ObservedObject private var store = SportsStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        let on = settings.isShown(league)
        Button {
            settings.toggle(league)
        } label: {
            LiveTVSettingsRows.rowShell(isFocused: focused, accentColor: LiveTVTheme.accent) {
                SportsLeagueLogo(league: league, logo: store.leagueLogos[league.id], size: 46)
                SportsRowTitle(title: league.name)
                Spacer(minLength: 24)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(on ? LiveTVTheme.accent : Color.white.opacity(0.24))
                    .frame(width: 54, height: 30)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle()
                            .fill(on && LiveTVTheme.isWhiteAccent ? Color.black : Color.white)
                            .frame(width: 22, height: 22)
                            .padding(4)
                    }
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .onAppear { store.wantLogo(league) }
    }
}

/// A small star on a team you follow: only shown, never focused (teams are
/// chosen in one place, My Teams).
struct SportsFollowBadge: View {
    let team: TeamInfo
    var size: CGFloat = 30
    @ObservedObject private var settings = SportsSettings.shared

    var body: some View {
        if settings.isFollowed(team) {
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundColor(LiveTVTheme.isWhiteAccent ? .black : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(LiveTVTheme.accent))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                .accessibilityLabel(L10n.format("livetv_sports_following_format", fallback: "Following %@", team.name))
        }
    }
}

/// A Sports page chip (a page, a sport, a day, Refresh): Nuvio's pill,
/// glass when idle, white when focused, no system lift (its square
/// shadow).
struct SportsChip: View {
    var title: String? = nil
    var systemImage: String? = nil
    let selected: Bool
    var small = false
    /// Turning (Refresh while loading).
    var spinning = false
    var onLongPress: (() -> Void)? = nil
    var focus: FocusState<String?>.Binding? = nil
    var focusID = ""
    let action: () -> Void

    var body: some View {
        SportsChipBody(selected: selected, height: small ? 48 : 56,
                       horizontalPadding: title == nil ? 18 : 24, action: action,
                       onLongPress: onLongPress, focus: focus, focusID: focusID) { _ in
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: small ? 18 : 20, weight: .semibold))
                        .rotationEffect(.degrees(spinning ? 360 : 0))
                        .animation(spinning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: spinning)
                }
                if let title { Text(title).font(.system(size: small ? 20 : 22, weight: selected ? .bold : .semibold)) }
            }
            .lineLimit(1)
        }
    }
}

/// Nuvio's pill for the Sports page (glass when idle, white when focused,
/// no system lift), and moving it: a long press starts (an accent edge,
/// ◀ ▶ beside it), the arrows move it, Menu or OK ends it.
struct SportsChipBody<Label: View>: View {
    let selected: Bool
    var moving = false
    var height: CGFloat = 56
    var horizontalPadding: CGFloat = 20
    let action: () -> Void
    var onLongPress: (() -> Void)? = nil
    var onMove: (MoveCommandDirection) -> Void = { _ in }
    var onDone: () -> Void = {}
    /// The page's focus (Menu brings it back here).
    var focus: FocusState<String?>.Binding? = nil
    var focusID = ""
    @ViewBuilder let label: (Bool) -> Label
    @FocusState private var focused: Bool
    /// When the long press fired: the press's own release isn't a tap.
    @State private var longPressAt = Date.distantPast

    var body: some View {
        Button {
            if moving { onDone(); return }
            guard Date().timeIntervalSince(longPressAt) > 0.8 else { return }
            action()
        } label: {
            label(focused)
                .foregroundColor(focused ? .black : (selected ? LiveTVTheme.accent : .white.opacity(0.9)))
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .background(Capsule().fill(focused ? Color.white : (selected ? Color.white.opacity(0.24) : Color.white.opacity(0.1))))
                .overlay(Capsule().strokeBorder(moving ? LiveTVTheme.accent : Color.white.opacity(focused ? 0 : 0.14),
                                                lineWidth: moving ? 4 : 1))
                .overlay(alignment: .leading) {
                    if moving {
                        Image(systemName: "arrowtriangle.left.fill").font(.system(size: 14, weight: .bold))
                            .foregroundColor(LiveTVTheme.accent).offset(x: -20)
                    }
                }
                .overlay(alignment: .trailing) {
                    if moving {
                        Image(systemName: "arrowtriangle.right.fill").font(.system(size: 14, weight: .bold))
                            .foregroundColor(LiveTVTheme.accent).offset(x: 20)
                    }
                }
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 10, y: 4)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: focus, id: focusID))
        .focusEffectDisabledIfAvailable()
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in
            guard let onLongPress, !moving else { return }
            longPressAt = Date()
            onLongPress()
        })
        .onMoveCommand(perform: moving ? onMove : nil)
        .onExitCommand(perform: moving ? onDone : nil)
        .scaleEffect(focused ? (moving ? 1.1 : 1.06) : 1)
        .animation(.easeOut(duration: 0.14), value: focused)
        .animation(.easeOut(duration: 0.14), value: moving)
    }
}

/// What's behind the Sports pages: the game's (or team's) stadium when
/// Wikipedia has it, else the teams' colours; darkened so the page reads.
struct SportsScene: Equatable {
    var colors: [UInt32]
    var venue: SportsVenueQuery?

    init(event: SportsEvent) {
        colors = event.sides.compactMap { $0.team.color }
        venue = event.venueQuery
    }

    init(team: TeamInfo) {
        colors = [team.color, team.altColor].compactMap { $0 }
        venue = SportsVenueQuery(team: team.fullName.isEmpty ? team.name : team.fullName)
    }
}

extension SportsEvent {
    /// Its venue (and city), else its home team's ground.
    var venueQuery: SportsVenueQuery {
        SportsVenueQuery(venue: venue, city: city,
                         team: home.map { $0.team.fullName.isEmpty ? $0.team.name : $0.team.fullName })
    }
}

struct SportsBackdrop: View {
    let scene: SportsScene?
    /// The stadium's photo (a game's page only; the other pages keep the
    /// teams' colours).
    var photo = false
    @ObservedObject private var venues = SportsVenueStore.shared
    /// The last photo shown: kept until another is there (never black in
    /// between).
    @State private var held: URL?

    var body: some View {
        let colors = (scene?.colors ?? []).map { Color(sportsARGB: $0) }
        let found = photo ? venues.image(scene?.venue) : nil
        // A track's map is no backdrop: the colours as without a photo.
        let image = (found ?? (photo ? held : nil)).flatMap { SportsVenues.isMap($0) ? nil : $0 }
        ZStack {
            Color.black
            // A race track's map isn't a backdrop (the series' colours are;
            // the map is on the race page's Match Info).
            if let image, !SportsVenues.isMap(image) {
                Color.clear
                    .overlay { SportsImage(url: image, fill: true) { Color.clear } }
                    .clipped()
                    .opacity(0.6)
                    .transition(.opacity)
            }
            if colors.count >= 2 {
                LinearGradient(colors: [colors[0].opacity(image == nil ? 0.55 : 0.3), colors[1].opacity(image == nil ? 0.55 : 0.3)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else if let color = colors.first {
                LinearGradient(colors: [color.opacity(image == nil ? 0.55 : 0.3), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            // Darker below, where the page's text is.
            LinearGradient(stops: image == nil
                               ? [.init(color: .black.opacity(0.35), location: 0), .init(color: .black.opacity(0.9), location: 1)]
                               : [.init(color: .black.opacity(0.25), location: 0), .init(color: .black.opacity(0.55), location: 0.4),
                                  .init(color: .black.opacity(0.9), location: 0.62), .init(color: .black.opacity(0.95), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: scene)
        .animation(.easeInOut(duration: 0.4), value: image)
        .onChange(of: found) { _, now in if let now { held = now } }
        .onAppear { if let found { held = found } }
        // Looked up once focus rests on it a moment.
        .task(id: photo ? scene?.venue : nil) {
            guard photo else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            venues.want(scene?.venue)
        }
    }
}

/// A league's logo, else its short name on its colour.
struct SportsLeagueLogo: View {
    let league: League
    let logo: String?
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let url = ((logo?.isEmpty == false ? logo : nil) ?? league.logo).flatMap(URL.init(string:)) {
                ZStack {
                    Circle().fill(Color(white: 0.13))
                    SportsImage(url: url, pixels: SportsImageSize.bucket(size)) { badge }
                        .padding(size * 0.15)
                }
            } else {
                badge
            }
        }
        .frame(width: size, height: size)
    }

    private var badge: some View {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(Color(sportsARGB: league.color))
            .overlay(
                Text(league.short)
                    .font(.system(size: size * 0.3, weight: .heavy))
                    .foregroundColor(.white)
                    .minimumScaleFactor(0.4)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(3))
    }
}

extension Color {
    /// A colour from 0xAARRGGBB.
    init(sportsARGB argb: UInt32) {
        self.init(.sRGB,
                  red: Double((argb >> 16) & 0xFF) / 255,
                  green: Double((argb >> 8) & 0xFF) / 255,
                  blue: Double(argb & 0xFF) / 255,
                  opacity: Double((argb >> 24) & 0xFF) / 255)
    }
}

/// A game page to open (by the game's id).
struct SportsGameID: Identifiable, Hashable {
    let id: String
}

enum SportsColors {
    /// Light enough for dark text on it (white, yellow, light blue).
    static func isLight(_ argb: UInt32) -> Bool {
        let r = Double((argb >> 16) & 0xFF), g = Double((argb >> 8) & 0xFF), b = Double(argb & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b > 170
    }

    /// How bright a colour looks (WCAG's relative luminance, 0…1).
    static func luminance(_ argb: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(argb >> 16) + 0.7152 * channel(argb >> 8) + 0.0722 * channel(argb)
    }

    /// WCAG's contrast ratio (1…21).
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The colour for letters on `fill`: the club's other colour when it
    /// stands out enough (3:1: Leipzig's red on white), else black or
    /// white, whichever reads better.
    static func ink(on fill: UInt32, prefer alt: UInt32?) -> UInt32 {
        if let alt, contrast(alt, fill) >= 3 { return alt | 0xFF000000 }
        return contrast(0xFF000000, fill) >= contrast(0xFFFFFFFF, fill) ? 0xFF111111 : 0xFFFFFFFF
    }

    /// How far apart two colours look (0 the same, ~440 black and white).
    static func distance(_ a: UInt32, _ b: UInt32) -> Double {
        func parts(_ c: UInt32) -> (Double, Double, Double) {
            (Double((c >> 16) & 0xFF), Double((c >> 8) & 0xFF), Double(c & 0xFF))
        }
        let x = parts(a), y = parts(b)
        return ((x.0 - y.0) * (x.0 - y.0) * 0.3 + (x.1 - y.1) * (x.1 - y.1) * 0.59 + (x.2 - y.2) * (x.2 - y.2) * 0.11).squareRoot() * 1.7
    }
}

/// The two teams big: logo, name, record, and the score (or kick-off)
/// between them.
struct SportsMatchup: View {
    /// Clubs' names in your language (redraws when they arrive).
    @ObservedObject private var names = SportsTeamNames.shared
    let event: SportsEvent
    let league: League
    let hideScores: Bool
    let width: CGFloat
    var logoSize: CGFloat = 110
    /// A small star on the logo of a team you follow (the game's page).
    var follow = false
    /// The teams' places in their table (by team id).
    var places: [String: Int] = [:]
    /// The last five results under each team (the Sports page's panel, a
    /// game's page).
    var showsForm = false
    /// Results by team id when the board's game has none (the summary's).
    var forms: [String: [String]] = [:]

    /// Both teams' places in their table.
    static func places(_ event: SportsEvent, table: SportsStandings?) -> [String: Int] {
        guard let table else { return [:] }
        var places: [String: Int] = [:]
        for side in event.sides {
            if let row = table.find(side.team.id)?.row { places[side.team.id] = row.pos }
        }
        return places
    }

    var body: some View {
        let sides = event.ordered(league.sport)
        let showScore = event.hasScore && !hideScores
        HStack(alignment: .center, spacing: 20) {
            column(sides[0])
            Group {
                if showScore {
                    Text("\(sides[0].score ?? "") – \(sides[1].score ?? "")")
                        .font(.system(size: logoSize * 0.5, weight: .heavy))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else {
                    Text(event.state == .pre && event.hasTime ? SportsView.clock(event.start) : "VS")
                        .font(.system(size: logoSize * 0.4, weight: .heavy))
                }
            }
            .frame(width: 160 * logoSize / 110)
            column(sides[1])
        }
        .frame(width: width)
    }

    private func column(_ side: SportsSide) -> some View {
        VStack(spacing: 10) {
            SportsTeamLogo(team: side.team, size: logoSize)
                .overlay(alignment: .topTrailing) {
                    if follow {
                        SportsFollowBadge(team: side.team, size: logoSize * 0.24)
                            .offset(x: 4, y: -2)
                    }
                }
            Text(names.full(side.team))
                .font(.system(size: 24 * max(1, logoSize / 110 * 0.9), weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            // "10th · 4W · 1D · 5L": the place and the season's record.
            let record = SportsMoments.record(side.record ?? side.team.record, draws: league.sport.homeFirst)
            let line = [places[side.team.id].map(SportsStandings.ordinal), record].compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line).font(.system(size: 18, weight: .semibold)).foregroundColor(.white.opacity(0.65)).lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            let results = SportsFormDots.split(side.form).isEmpty ? (forms[side.team.id] ?? []) : SportsFormDots.split(side.form)
            if showsForm, !results.isEmpty, !hideScores {
                SportsFormDots(results: results, size: 22 * max(1, logoSize / 110 * 0.9))
            }
        }
        .frame(width: max((width - 200 * logoSize / 110) / 2, 100))
    }
}

/// Score per period, when the feed has it.
struct SportsPeriodTable: View {
    /// Clubs' names in your language (redraws when they arrive).
    @ObservedObject private var names = SportsTeamNames.shared
    let event: SportsEvent
    let league: League

    var body: some View {
        let sides = event.ordered(league.sport)
        let count = sides.map(\.periods.count).max() ?? 0
        if sides.count == 2, count > 1, count <= 12 {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(sides.enumerated()), id: \.offset) { _, side in
                    HStack(spacing: 0) {
                        Text(side.team.abbr.isEmpty ? names.short(side.team) : side.team.abbr)
                            .font(.system(size: 20, weight: .bold))
                            .frame(width: 90, alignment: .leading)
                        ForEach(0..<count, id: \.self) { index in
                            Text(index < side.periods.count ? side.periods[index] : "")
                                .font(.system(size: 20))
                                .monospacedDigit()
                                .frame(width: 44)
                        }
                        Text(side.score ?? "")
                            .font(.system(size: 20, weight: .heavy))
                            .monospacedDigit()
                            .frame(width: 60)
                    }
                }
            }
            .padding(.top, 6)
        }
    }
}

/// A chip in the move layer.
struct SportsMoveItem: Identifiable, Hashable {
    let id: String
    let title: String
    let league: League?
    /// A sport's symbol before its name.
    var symbol: String? = nil
}

/// Moving a chip, a layer of its own over the page: the row of chips, the
/// one moving marked; ◀ ▶ a place, ▲ to the front, ▼ to the end, Menu or
/// OK done. Nothing else takes focus, so every press moves it. The OK
/// press that opened it (released after the long press) isn't taken as
/// "done".
struct SportsMoveOverlay: View {
    let movingID: String
    /// The chips in their order now (asked again after each move).
    let items: () -> [SportsMoveItem]
    let onMove: (MoveCommandDirection) -> Void
    let onDone: () -> Void
    @ObservedObject private var settings = SportsSettings.shared
    @ObservedObject private var store = SportsStore.shared
    @State private var openedAt = Date()

    var body: some View {
        let list = items()
        ZStack {
            // The remote, read as swipes and ring clicks: a thumb sliding
            // back a little as it lifts isn't a swipe the other way.
            SportsRemoteInput(onMove: { direction in
                guard direction != .down else { return }
                onMove(direction)
            }, onSelect: finish, onMenu: onDone)
            .ignoresSafeArea()
            Color.black.opacity(0.93).ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 34) {
                SportsMoveHint()
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(list) { item in
                                chip(item, moving: item.id == movingID).id(item.id)
                            }
                        }
                        .padding(.horizontal, 80)
                        .padding(.vertical, 30)
                    }
                    .scrollClipDisabledIfAvailable()
                    .allowsHitTesting(false)
                    .onChange(of: list.map(\.id)) { _, _ in
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(movingID, anchor: .center) }
                    }
                    .onAppear { proxy.scrollTo(movingID, anchor: .center) }
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: list.map(\.id))
    }

    private func finish() {
        // The release of the long press that opened the layer.
        guard Date().timeIntervalSince(openedAt) > 0.9 else { return }
        onDone()
    }

    private func chip(_ item: SportsMoveItem, moving: Bool) -> some View {
        HStack(spacing: 10) {
            if moving {
                Image(systemName: "arrowtriangle.left.fill").font(.system(size: 16, weight: .bold))
            }
            if let league = item.league {
                SportsLeagueLogo(league: league, logo: store.leagueLogos[league.id], size: 30)
            }
            if let symbol = item.symbol {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
            }
            Text(item.title).font(.system(size: 22, weight: moving ? .heavy : .semibold)).lineLimit(1)
            if moving {
                Image(systemName: "arrowtriangle.right.fill").font(.system(size: 16, weight: .bold))
            }
        }
        .foregroundColor(moving ? .black : .white.opacity(0.75))
        .padding(.horizontal, 22)
        .frame(height: 58)
        .background(Capsule().fill(moving ? Color.white : Color.white.opacity(0.1)))
        .overlay(Capsule().strokeBorder(moving ? LiveTVTheme.accent : Color.white.opacity(0.14), lineWidth: moving ? 4 : 1))
        .scaleEffect(moving ? 1.12 : 1)
    }
}

/// The remote for the move layer, read by UIKit: swipes (a real swipe, not
/// the small slide back as the thumb lifts) and clicks on the ring's edges
/// move; a click in the middle or Back ends it. A focusable view of its
/// own, the only one on the layer.
struct SportsRemoteInput: UIViewRepresentable {
    let onMove: (MoveCommandDirection) -> Void
    let onSelect: () -> Void
    let onMenu: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> InputView {
        let view = InputView()
        let coordinator = context.coordinator
        for direction in [UISwipeGestureRecognizer.Direction.left, .right, .up, .down] {
            let swipe = UISwipeGestureRecognizer(target: coordinator, action: #selector(Coordinator.swiped(_:)))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
        }
        let presses: [(UIPress.PressType, Selector)] = [
            (.leftArrow, #selector(Coordinator.left)), (.rightArrow, #selector(Coordinator.right)),
            (.upArrow, #selector(Coordinator.up)), (.select, #selector(Coordinator.select)),
            (.menu, #selector(Coordinator.menu)),
        ]
        for (type, action) in presses {
            let tap = UITapGestureRecognizer(target: coordinator, action: action)
            tap.allowedPressTypes = [NSNumber(value: type.rawValue)]
            tap.allowedTouchTypes = []
            view.addGestureRecognizer(tap)
        }
        return view
    }

    func updateUIView(_ uiView: InputView, context: Context) {
        context.coordinator.parent = self
    }

    final class InputView: UIView {
        override var canBecomeFocused: Bool { true }
    }

    final class Coordinator: NSObject {
        var parent: SportsRemoteInput

        init(_ parent: SportsRemoteInput) { self.parent = parent }

        @objc func swiped(_ gesture: UISwipeGestureRecognizer) {
            switch gesture.direction {
            case .left: parent.onMove(.left)
            case .right: parent.onMove(.right)
            case .up: parent.onMove(.up)
            default: parent.onMove(.down)
            }
        }

        @objc func left() { parent.onMove(.left) }
        @objc func right() { parent.onMove(.right) }
        @objc func up() { parent.onMove(.up) }
        @objc func select() { parent.onSelect() }
        @objc func menu() { parent.onMenu() }
    }
}

/// Where a game is on your channels (17e): the best one's logo and name,
/// what its guide says, how many more.
struct SportsWatchLine: View {
    let event: SportsEvent
    @ObservedObject private var matcher = SportsChannelMatcher.shared

    var body: some View {
        // Your region's best, how many more channels (their copies as one).
        let split = matcher.split(for: event)
        let entries = matcher.copies(split.mine).count + matcher.copies(split.others).count
        if let first = split.mine.first, let channel = LiveTVStore.shared.channel(id: first.channelID) {
            HStack(spacing: 10) {
                LiveTVLogo(url: channel.logoURL.flatMap(URL.init(string:)))
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(channel.name).font(.system(size: 20, weight: .bold)).lineLimit(1)
                    if let title = first.title {
                        Text(title).font(.system(size: 15)).foregroundColor(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                if entries > 1 {
                    Text("+\(entries - 1)")
                        .font(.system(size: 16, weight: .heavy))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.15)))
                }
            }
        }
    }
}

/// The line between the fixed chips and the ones you can move.
struct SportsChipDivider: View {
    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.3))
            .frame(width: 3, height: 40)
            .padding(.horizontal, 8)
            .accessibilityHidden(true)
    }
}

/// "Hold OK to move", over the end of the chip row: a reminder only once
/// focus has rested 30 s on the same chip you can move (round 17j: always
/// there it looked odd); gone as focus moves on.
struct SportsMoveTip: View {
    /// The movable chip in focus (nil: none).
    let chip: String?
    @State private var shown = false

    var body: some View {
        Label(L10n.string("livetv_sports_hold_to_move", fallback: "Hold OK to move"), systemImage: "hand.tap")
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white.opacity(0.6))
            .opacity(shown ? 1 : 0)
            .animation(.easeInOut(duration: shown ? 0.6 : 0.15), value: shown)
            .allowsHitTesting(false)
            .task(id: chip) {
                shown = false
                guard chip != nil else { return }
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { shown = true }
            }
    }
}
