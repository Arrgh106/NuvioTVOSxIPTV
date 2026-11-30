import SwiftUI

/// Fork (Live TV step 17c): a game's page, as Android's GamePage: the
/// teams' colours behind, both teams big with the score, the state and the
/// countdown before it starts, then tabs (Overview, Stats, Leaders,
/// Line-ups, Table, Info; the form under the teams) from ESPN's summary. Asked again every
/// 30 s while the game is on. Before kick-off (or with Hide Scores) only
/// what tells nothing of the result.
struct SportsGamePage: View {
    /// Clubs' names in your language (redraws when they arrive).
    @ObservedObject private var names = SportsTeamNames.shared
    let eventID: String

    @ObservedObject private var store = SportsStore.shared
    @ObservedObject private var settings = SportsSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var extras: SportsGameExtras?
    @State private var tab: Tab = .overview
    @State private var now = Date()
    /// API-Football's part still coming (line-ups, cards…).
    @State private var gettingMore = false
    @ObservedObject private var matcher = SportsChannelMatcher.shared
    /// The game's highlights (17g).
    @ObservedObject private var highlights = SportsHighlightsStore.shared
    /// A highlight being opened (its stream asked for).
    @State private var openingVideo: String?
    /// Several channels show it: which one.
    @State private var choosingChannel = false
    /// The other regions' channels opened in the choice.
    @State private var showingOthers = false
    /// The backdrop, kept for the page (see `keepFresh`).
    @State private var scene: SportsScene?
    /// Watch's focus (back from watching), the tabs' (on opening).
    @FocusState private var pageFocus: String?
    /// The tabs got focus once (they come with the summary, after the
    /// system has placed focus: it would land on the timeline).
    @State private var tabsFocused = false
    /// Back from a highlight: its card takes focus once it's there.
    @State private var pendingFocus: String?
    @Namespace private var focusSpace

    enum Tab: String, CaseIterable, Identifiable {
        case overview, highlights, stats, leaders, lineups, table, info
        /// A race weekend (round 18).
        case race, sprint, qualifying, practice, standings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return L10n.string("livetv_sports_tab_overview", fallback: "Overview")
            case .highlights: return L10n.string("livetv_sports_tab_highlights", fallback: "Highlights")
            case .stats: return L10n.string("livetv_sports_tab_stats", fallback: "Stats")
            case .leaders: return L10n.string("livetv_sports_tab_leaders", fallback: "Top Players")
            case .lineups: return L10n.string("livetv_sports_tab_lineups", fallback: "Line-ups")
            case .table: return L10n.string("livetv_sports_tab_table", fallback: "Table")
            case .info: return L10n.string("livetv_sports_tab_info", fallback: "Match Info")
            case .race: return L10n.string("livetv_sports_tab_race", fallback: "Race")
            case .sprint: return L10n.string("livetv_sports_tab_sprint", fallback: "Sprint")
            case .qualifying: return L10n.string("livetv_sports_tab_qualifying", fallback: "Qualifying")
            case .practice: return L10n.string("livetv_sports_tab_practice", fallback: "Practice")
            case .standings: return L10n.string("livetv_sports_tab_standings", fallback: "Standings")
            }
        }
    }

    private var event: SportsEvent? { store.event(id: eventID) }

    /// The tabs with something in them; before kick-off or with Hide
    /// Scores only Table and Info (as Android's).
    private func tabs(_ event: SportsEvent, _ extras: SportsGameExtras?) -> [Tab] {
        guard let extras else { return [] }
        // A race weekend (round 18): its sessions by kind, the
        // championship, the info (results hidden with the scores).
        if let league = SportsCatalog.league(event.leagueId), league.sport == .racing {
            var list: [Tab] = []
            let hidden = settings.hides(event)
            let all = extras.race?.classes.flatMap(\.sessions) ?? []
            if !hidden {
                if all.contains(where: { $0.kind == .race }) { list.append(.race) }
                if all.contains(where: { $0.kind == .sprint }) { list.append(.sprint) }
                if all.contains(where: { $0.kind == .qualifying }) { list.append(.qualifying) }
                if all.contains(where: { $0.kind == .practice }) { list.append(.practice) }
                if league.hasRaceTable { list.append(.standings) }
            }
            list.append(.info)
            return list
        }
        let spoilerFree = event.state == .pre || settings.hides(event)
        var list: [Tab] = []
        let odds = settings.showsOdds && !(event.odds ?? extras.odds ?? SportsOdds()).isEmpty
        if !spoilerFree, !extras.moments.isEmpty || !extras.plays.isEmpty || extras.hasOdds || odds { list.append(.overview) }
        if spoilerFree, extras.hasOdds || odds, event.state == .pre { list.append(.overview) }
        // 17g: a finished game of the last week (they tell the result).
        if highlights.wants(event, hidden: settings.hides(event)) { list.append(.highlights) }
        if !spoilerFree, !extras.stats.isEmpty { list.append(.stats) }
        if !spoilerFree, !extras.performers.isEmpty { list.append(.leaders) }
        if !spoilerFree, !extras.lineups.isEmpty { list.append(.lineups) }
        if !extras.table.isEmpty { list.append(.table) }
        // Form: under the teams in the head; the meetings: in Match Info.
        list.append(.info)
        return list
    }

    var body: some View {
        ZStack {
            if let event, let league = SportsCatalog.league(event.leagueId) {
                backdrop(event)
                page(event, league: league)
            } else {
                Color.black.ignoresSafeArea()
                ProgressView()
            }
        }
        .onExitCommand { dismiss() }
        .onAppear {
            // Back from watching it: the tab it was on, focus on Watch.
            guard let back = Self.returning, back.eventID == eventID else { return }
            Self.returning = nil
            tabsFocused = true
            tab = back.tab
            if let video = back.focus {
                // The highlight just watched (its card comes with the page).
                pendingFocus = video
            } else {
                // Watch; gone (the game is over): the open tab's pill, as
                // the pills prefer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pageFocus = Self.watchFocus }
            }
        }
        .task(id: eventID) { await keepFresh() }
    }

    /// The page left to watch the game (opened again on Menu).
    @MainActor private static var returning: (eventID: String, tab: Tab, focus: String?)?
    private static let watchFocus = "watch"

    /// The summary now, then every 30 s while the game is on (or about to
    /// start).
    private func keepFresh() async {
        var first = true
        while !Task.isCancelled {
            now = Date()
            if let event {
                if event.state == .live || (event.state == .pre && event.start.timeIntervalSinceNow < 15 * 60) {
                    await store.refreshGame(event)
                }
                // What's here at once first (the 3. Liga: OpenLigaDB's), then
                // API-Football's part when it's in.
                if let fresh = self.event, extras == nil, let quick = await store.extras(for: fresh, withAPI: false) { extras = quick }
                if let fresh = self.event {
                    // The line only the first time: later rounds are quiet
                    // (no line coming and going, the page doesn't jump).
                    if first {
                        gettingMore = SportsAPIFootballStore.shared.hasKey && SportsAPIFootball.leagueIDs[fresh.leagueId] != nil
                    }
                    if let found = await store.extras(for: fresh) {
                        extras = found
                        wantPhotos(fresh, extras: found)
                    }
                    gettingMore = false
                    // The teams' places in the head (kept an hour), after
                    // the summary: it doesn't wait for the table.
                    // Again later only while the league's games are on (the
                    // live table: kept five minutes then, else an hour).
                    if let league = SportsCatalog.league(fresh.leagueId) { await store.loadStandings(league) }
                    first = false
                }
                // The backdrop set once the first summary is in: a board
                // that names the venue a little differently later doesn't
                // look the photo up again (the page flashing every 30 s).
                // Highlights: asked here only (when due), the page doesn't
                // wait for them.
                if let fresh = self.event, highlights.wants(fresh, hidden: settings.hides(fresh)) {
                    Task { await highlights.load(fresh) }
                }
                if scene == nil, let fresh = self.event {
                    scene = Self.scene(fresh, extras: extras)
                }
                if let event = self.event, let extras, !tabs(event, extras).contains(tab), let first = tabs(event, extras).first {
                    tab = first
                }
            }
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    /// The top players' photos looked up as soon as the summary is in
    /// (round 17j), not when Top Players opens: they're there by then.
    private func wantPhotos(_ event: SportsEvent, extras: SportsGameExtras) {
        for person in extras.performers.prefix(10) where person.photo == nil {
            let home = person.teamId == event.home?.team.id
            guard let team = (home ? event.home : event.away)?.team else { continue }
            SportsVenueStore.shared.want(SportsVenueQuery(team: team.fullName.isEmpty ? team.name : team.fullName,
                                                          player: person.name))
        }
    }

    /// The stadium (the summary names it too), else the teams' colours:
    /// the Sports page's backdrop.
    private func backdrop(_ event: SportsEvent) -> some View {
        SportsBackdrop(scene: scene ?? Self.scene(event, extras: extras), photo: true)
    }

    /// The game's scene: its venue as the board says, else as the summary
    /// does.
    private static func scene(_ event: SportsEvent, extras: SportsGameExtras?) -> SportsScene {
        var scene = SportsScene(event: event)
        if scene.venue?.venue == nil, let venue = extras?.venue {
            scene.venue?.venue = venue
            scene.venue?.city = extras?.city
        }
        return scene
    }

    private func page(_ event: SportsEvent, league: League) -> some View {
        let list = tabs(event, extras)
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                SportsLeagueLogo(league: league, logo: store.leagueLogos[league.id], size: 40)
                Text([league.name, Self.round(event)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                if event.state == .live { SportsLiveBadge() }
            }
            if event.sides.count == 2 {
                // A small star on a team you follow (only shown).
                // As the Sports page's panel: the place, the record, the
                // last five.
                SportsMatchup(event: event, league: league, hideScores: settings.hides(event), width: 1100, logoSize: 150,
                              follow: true, places: SportsMatchup.places(event, table: store.standings[league.id]),
                              showsForm: true,
                              forms: Dictionary((extras?.form ?? []).compactMap { row in row.teamId.map { ($0, row.results) } },
                                                uniquingKeysWith: { first, _ in first }))
                    .frame(maxWidth: .infinity)
            } else {
                Text(event.title).font(.system(size: 52, weight: .bold)).lineLimit(2)
            }
            VStack(spacing: 6) {
                // The stadium's name only: the feeds' towns are sometimes
                // wrong (ESPN: Signal Iduna Park in "Aue").
                if let venue = extras?.venue ?? event.venue {
                    Label(venue, systemImage: "mappin.and.ellipse")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                }
                Text(SportsView.whenLine(event, hideScores: settings.hides(event)))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(LiveTVTheme.accent)
                // Its own section the page's whole width: up from any tab
                // (the leftmost and rightmost too) lands on it.
                watchButton(event)
                    .frame(maxWidth: .infinity)
                    .focusSection()
                if gettingMore {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.string("livetv_sports_getting_lineups", fallback: "Getting line-ups and cards…"))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.white.opacity(0.65))
                    }
                }
                if let countdown = Self.countdown(event, now: now) {
                    Text(countdown).font(.system(size: 22)).foregroundColor(.white.opacity(0.75))
                }
                if let situation = event.situation, !settings.hides(event) {
                    Text(situation).font(.system(size: 22)).foregroundColor(.white.opacity(0.8))
                }
                if !settings.hides(event), event.state != .pre {
                    SportsPeriodTable(event: event, league: league)
                }
            }
            .frame(maxWidth: .infinity)
            if list.isEmpty {
                Text(extras == nil ? L10n.string("livetv_sports_loading_game", fallback: "Getting more about the game…")
                                   : L10n.string("livetv_sports_no_more", fallback: "ESPN has nothing more about this game yet."))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 14) {
                    ForEach(list) { item in
                        SportsChip(title: item.title, selected: tab == item, focus: $pageFocus, focusID: "tab." + item.rawValue) {
                            tab = item
                        }
                        // The open tab's pill (Overview when the page opens).
                        .prefersDefaultFocus(item == (list.contains(tab) ? tab : list[0]), in: focusSpace)
                    }
                }
                .focusSection()
                .frame(maxWidth: .infinity)
                // Opening: the open tab's pill (Overview), not the first
                // line of the timeline that came at the same moment.
                .onAppear {
                    guard !tabsFocused else { return }
                    tabsFocused = true
                    let first = list.contains(tab) ? tab : list[0]
                    DispatchQueue.main.async { pageFocus = "tab." + first.rawValue }
                }
                if let extras {
                    GeometryReader { box in
                        tabContent(list.contains(tab) ? tab : list[0], event: event, league: league, extras: extras,
                                   height: box.size.height)
                            .frame(maxWidth: (list.contains(tab) ? tab : list[0]) == .lineups ? .infinity : 1400)
                            .frame(width: box.size.width, height: box.size.height, alignment: .top)
                    }
                }
            }
        }
        .padding(.horizontal, 80)
        .padding(.vertical, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .focusScope(focusSpace)
    }

    /// Watch it on your channel (17e): at once with one, a choice with
    /// several; the page closes and Live TV plays it.
    @ViewBuilder
    private func watchButton(_ event: SportsEvent) -> some View {
        let live = LiveTVStore.shared
        let split = matcher.split(for: event)
        // One entry per channel (its copies together), yours first; the
        // other regions' one press away.
        let mine = matcher.copies(split.mine), others = matcher.copies(split.others)
        let shown = mine + (showingOthers ? others : [])
        // Zapping in the player: the entries in order, each with its copies.
        let all = (mine + others).flatMap { $0 }.map(\.channelID)
        if let firstHit = split.mine.first, let first = live.channel(id: firstHit.channelID) {
            let entries = mine.count + others.count
            SportsChip(title: L10n.format("livetv_sports_watch_on_format", fallback: "Watch on %@", first.name)
                       + (entries > 1 ? "  +\(entries - 1)" : ""),
                       systemImage: "play.fill", selected: false, focus: $pageFocus, focusID: Self.watchFocus) {
                if entries > 1 || split.mine.count > 1 { choosingChannel = true } else { watch(first.streamID, all: all) }
            }
            .padding(.vertical, 4)
            .liveTVPicker(isPresented: $choosingChannel) {
                LiveTVPickerWindow(
                    title: L10n.string("livetv_sports_watch_title", fallback: "Watch on"),
                    subtitle: L10n.string("livetv_sports_watch_detail", fallback: "Your channels showing this game, best first."),
                    systemImage: "play.tv",
                    options: shown.compactMap { copies in Self.option(copies, live: live) }
                        + (others.isEmpty || showingOthers ? [] : [LiveTVPickerOption(
                            id: Self.othersID,
                            title: L10n.format("livetv_sports_other_regions_format", fallback: "Other Regions (+%d)", others.count),
                            subtitle: L10n.string("livetv_sports_other_regions_detail", fallback: "Channels from other countries showing it"),
                            systemImage: "globe")]),
                    selected: "",
                    onPick: { id in
                        if id == Self.othersID { showingOthers = true } else if let channelID = Int(id) { watch(channelID, all: all) }
                    },
                    onClose: { choosingChannel = false; showingOthers = false })
            }
        }
    }

    private static let othersID = "__others__"

    /// A channel's entry: its best copy, what the guide says, its other
    /// copies (they follow it when zapping).
    private static func option(_ copies: [SportsGuideMatch.Hit], live: LiveTVStore) -> LiveTVPickerOption? {
        guard let best = copies.first, let channel = live.channel(id: best.channelID) else { return nil }
        let more = copies.dropFirst().compactMap { live.channel(id: $0.channelID)?.name }
        var lines: [String] = []
        if let title = best.title { lines.append(title) }
        if !more.isEmpty { lines.append(L10n.format("livetv_sports_also_on_format", fallback: "Also: %@", more.joined(separator: ", "))) }
        return LiveTVPickerOption(id: String(channel.streamID), title: channel.name,
                                  subtitle: lines.isEmpty ? nil : lines.joined(separator: " · "))
    }

    private func watch(_ channelID: Int, all: [Int]) {
        choosingChannel = false
        Self.returning = (eventID, tab, nil)
        let game = eventID
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            LiveTVWatch.shared.watch(LiveTVWatchRequest(channelID: channelID, listIDs: all, sportsGameID: game))
        }
    }

    /// The round or match day ("14. Spieltag", "Week 12", "Group A"), not
    /// the venue (shown under the score).
    static func round(_ event: SportsEvent) -> String? {
        guard let subtitle = event.subtitle else { return nil }
        let parts = subtitle.components(separatedBy: " · ").filter { $0 != event.venue }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Starts in 2 h 15 min".
    static func countdown(_ event: SportsEvent, now: Date) -> String? {
        guard event.state == .pre, event.hasTime else { return nil }
        let minutes = Int(event.start.timeIntervalSince(now) / 60)
        guard minutes > 0, minutes < 48 * 60 else { return nil }
        let text = minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
        return L10n.format("livetv_sports_starts_in", fallback: "Starts in %@", text)
    }

    // MARK: Tabs

    @ViewBuilder
    private func tabContent(_ tab: Tab, event: SportsEvent, league: League, extras: SportsGameExtras, height: CGFloat) -> some View {
        switch tab {
        case .overview: overview(event, league: league, extras: extras)
        case .highlights: highlightsList(event)
        case .stats: stats(event, league: league, extras: extras)
        case .leaders: leaders(event, league: league, extras: extras)
        case .lineups: SportsLineupView(lineups: extras.lineups, event: event, league: league, height: height)
        case .table: table(event, league: league, extras: extras)
        case .info: info(event, extras: extras)
        case .race: raceTab(extras, kinds: [.race])
        case .sprint: raceTab(extras, kinds: [.sprint])
        case .qualifying: raceTab(extras, kinds: [.qualifying])
        case .practice: raceTab(extras, kinds: [.practice])
        case .standings: raceStandings(league)
        }
    }

    // MARK: A race weekend (round 18)

    @ViewBuilder
    private func raceTab(_ extras: SportsGameExtras, kinds: [SportsRaceSession.Kind]) -> some View {
        if let weekend = extras.race {
            SportsRaceView(weekend: weekend, kinds: kinds)
                .id(kinds.map(\.rawValue).joined())
        }
    }

    /// The championship (Formula 1: drivers and constructors; MotoGP: the
    /// three classes), as on Tables.
    @ViewBuilder
    private func raceStandings(_ league: League) -> some View {
        if let standings = store.standings[league.id] {
            SportsStandingsTable(standings: standings, league: league)
                .frame(maxWidth: 1300)
                .focusSection()
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .task(id: league.id) { await store.loadStandings(league) }
        }
    }

    // MARK: Highlights (17g)

    /// The game's summaries on YouTube, best first: a row of cards, OK
    /// plays one in Nuvio's player (Menu comes back here).
    @ViewBuilder
    private func highlightsList(_ event: SportsEvent) -> some View {
        let videos = highlights.videos(event)
        if videos.isEmpty {
            HStack(spacing: 12) {
                if highlights.isSearching(event) || !highlights.asked(event) { ProgressView() }
                Text(highlights.isSearching(event) || !highlights.asked(event)
                     ? L10n.string("livetv_sports_highlights_searching", fallback: "Looking for highlights…")
                     : L10n.string("livetv_sports_highlights_none",
                                   fallback: "No highlights yet. They usually come one to three hours after the game."))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(videos) { video in
                        SportsHighlightCard(video: video, opening: openingVideo == video.id,
                                            unplayable: highlights.unplayable.contains(video.id),
                                            focus: $pageFocus, focusID: "video." + video.id) {
                            play(video)
                        }
                        .onAppear {
                            guard pendingFocus == "video." + video.id else { return }
                            pendingFocus = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { pageFocus = "video." + video.id }
                        }
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 24)
            }
            .focusSection()
        }
    }

    /// Its stream asked for first (the page stays while it is); then the
    /// page closes and Nuvio's player plays it, as a trailer. One that
    /// won't play here (blocked in your country) is marked.
    private func play(_ video: SportsHighlights.Video) {
        guard openingVideo == nil, !highlights.unplayable.contains(video.id) else { return }
        openingVideo = video.id
        Task {
            let source = await YouTubeTrailerResolver.shared.resolve(youtubeVideoId: video.id, title: video.title, year: nil,
                                                                      separateAudio: true)
            openingVideo = nil
            guard let source, let url = URL(string: source.videoUrl) else {
                highlights.markUnplayable(video.id)
                return
            }
            Self.returning = (eventID, .highlights, "video." + video.id)
            // A video of fixed length, as a film's trailer ("sports" would
            // make the player treat it as live: no seeking).
            let meta = NuvioMeta(id: "sports:highlight:\(video.id)", name: video.title, logoUrl: nil, type: "movie")
            let game = eventID
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                LiveTVWatch.shared.play(url, meta: meta, headers: source.requestHeaders, game: game)
            }
        }
    }

    private func teamColor(_ event: SportsEvent, home: Bool) -> Color {
        let side = home ? event.home : event.away
        return Color(sportsARGB: side?.team.color ?? (home ? 0xFF3A6EA5 : 0xFFB5523B))
    }

    /// What happened (the timeline), beside it the odds and the chances;
    /// once the game is on, the live ticker instead of the odds (17i; they
    /// stay in Match Info).
    private func overview(_ event: SportsEvent, league: League, extras: SportsGameExtras) -> some View {
        let odds = settings.showsOdds ? (event.odds ?? extras.odds) : nil
        let showMoments = !settings.hides(event) && event.state != .pre
        let ticker = showMoments ? extras.ticker : []
        let hasLeft = showMoments && (!extras.moments.isEmpty || !extras.plays.isEmpty)
        return HStack(alignment: .top, spacing: 40) {
            if showMoments, !extras.moments.isEmpty {
                SportsTimeline(moments: extras.moments, event: event, league: league)
                    .frame(maxWidth: .infinity)
                    .focusSection()
            } else if showMoments, !extras.plays.isEmpty {
                plays(extras, league: league)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !ticker.isEmpty {
                VStack(alignment: .leading, spacing: 24) {
                    if event.state == .live, extras.hasOdds {
                        chances(event, league: league, extras: extras)
                    }
                    SportsTickerView(lines: ticker, event: event)
                }
                .frame(width: hasLeft ? 600 : nil)
                .frame(maxWidth: hasLeft ? nil : .infinity, maxHeight: .infinity, alignment: .top)
                .focusSection()
            } else if extras.hasOdds || (odds.map { !$0.isEmpty } ?? false) {
                VStack(alignment: .leading, spacing: 28) {
                    if let odds, !odds.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.string("livetv_sports_odds_title", fallback: "Odds"))
                                .font(.system(size: 22, weight: .bold))
                                .foregroundColor(.white.opacity(0.6))
                            SportsOddsView(odds: odds, event: event, league: league)
                        }
                    }
                    if extras.hasOdds {
                        chances(event, league: league, extras: extras)
                    }
                }
                .frame(width: 520)
            }
        }
    }

    /// The scoring plays as text (a feed without key events).
    private func plays(_ extras: SportsGameExtras, league: League) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("livetv_sports_scoring", fallback: "Scoring"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white.opacity(0.6))
            ForEach(Array(extras.plays.reversed().prefix(8).enumerated()), id: \.offset) { _, play in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(play.clock).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                        .frame(width: 110, alignment: .leading)
                    if let team = play.team {
                        Text(team).font(.system(size: 20, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7).frame(width: 220, alignment: .leading)
                    }
                    Text(play.text).font(.system(size: 20)).lineLimit(2)
                    Spacer(minLength: 10)
                    if let away = play.awayScore, let home = play.homeScore {
                        Text(league.sport.homeFirst ? "\(home)–\(away)" : "\(away)–\(home)")
                            .font(.system(size: 20, weight: .bold)).monospacedDigit()
                    }
                }
            }
        }
    }

    /// Who's likely to win: a bar in the teams' colours (and the draw).
    private func chances(_ event: SportsEvent, league: League, extras: SportsGameExtras) -> some View {
        let home = extras.homeWin ?? 0
        let away = extras.awayWin ?? 0
        let draw = extras.draw ?? 0
        let total = max(home + away + draw, 1)
        let first = league.sport.homeFirst
        let left = first ? home : away
        let right = first ? away : home
        return VStack(alignment: .leading, spacing: 12) {
            Text(event.state == .live ? L10n.string("livetv_sports_win_chance_now", fallback: "Win chance now")
                                      : L10n.string("livetv_sports_win_chance", fallback: "Win chance"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white.opacity(0.6))
            GeometryReader { box in
                HStack(spacing: 3) {
                    Rectangle().fill(teamColor(event, home: first)).frame(width: box.size.width * CGFloat(left / total))
                    if draw > 0 { Rectangle().fill(Color.gray).frame(width: box.size.width * CGFloat(draw / total)) }
                    Rectangle().fill(teamColor(event, home: !first))
                }
            }
            .frame(height: 22)
            .clipShape(Capsule())
            HStack {
                Text(String(format: "%.0f%%", left)).font(.system(size: 24, weight: .heavy))
                Spacer()
                if draw > 0 {
                    Text(L10n.format("livetv_sports_draw_format", fallback: "Draw %@", String(format: "%.0f%%", draw)))
                        .font(.system(size: 20))
                    Spacer()
                }
                Text(String(format: "%.0f%%", right)).font(.system(size: 24, weight: .heavy))
            }
        }
    }

    /// The teams' stats side by side, with bars.
    private func stats(_ event: SportsEvent, league: League, extras: SportsGameExtras) -> some View {
        let first = league.sport.homeFirst
        return VStack(spacing: 18) {
            ForEach(extras.stats, id: \.label) { line in
                let left = first ? line.home : line.away
                let right = first ? line.away : line.home
                let leftValue = (first ? line.homeValue : line.awayValue) ?? 0
                let rightValue = (first ? line.awayValue : line.homeValue) ?? 0
                let sum = max(leftValue + rightValue, 0.0001)
                VStack(spacing: 6) {
                    HStack {
                        Text(left).font(.system(size: 24, weight: .bold)).monospacedDigit()
                        Spacer()
                        Text(line.label).font(.system(size: 18, weight: .semibold)).foregroundColor(.white.opacity(0.65))
                        Spacer()
                        Text(right).font(.system(size: 24, weight: .bold)).monospacedDigit()
                    }
                    GeometryReader { box in
                        HStack(spacing: 4) {
                            Rectangle().fill(teamColor(event, home: first)).frame(width: box.size.width * CGFloat(leftValue / sum))
                            Rectangle().fill(teamColor(event, home: !first))
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())
                }
            }
        }
        .frame(maxWidth: 1000)
    }

    /// The leaders a line per category, as Stats: the left team's player
    /// on the left, the right team's on the right (by their team, never by
    /// ESPN's order: a category one team lacks stays empty on its side),
    /// the category in the middle between the two numbers, the higher one
    /// bold.
    private func leaders(_ event: SportsEvent, league: League, extras: SportsGameExtras) -> some View {
        let first = league.sport.homeFirst
        let leftSide = first ? event.home : event.away
        let rightSide = first ? event.away : event.home
        var categories: [String] = []
        for person in extras.performers where !categories.contains(person.category) { categories.append(person.category) }
        return VStack(spacing: 16) {
            ForEach(Array(categories.prefix(8)), id: \.self) { category in
                let left = extras.performers.first { $0.category == category && $0.teamId == leftSide?.team.id }
                let right = extras.performers.first { $0.category == category && $0.teamId == rightSide?.team.id }
                HStack(spacing: 18) {
                    leader(left, event: event, side: leftSide, home: first, onRight: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    leaderValue(left, other: right)
                        .frame(width: 100, alignment: .trailing)
                    Text(category.uppercased())
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(width: 250)
                    leaderValue(right, other: left)
                        .frame(width: 100, alignment: .leading)
                    leader(right, event: event, side: rightSide, home: !first, onRight: true)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: 1400)
    }

    /// A side's player: the picture outside, the name and position inside.
    @ViewBuilder
    private func leader(_ person: SportsPerformer?, event: SportsEvent, side: SportsSide?, home: Bool, onRight: Bool) -> some View {
        if let person {
            let photo = SportsPlayerPhoto(
                leader: SportsTeamLeader(category: person.category, name: person.name, value: person.line, headshot: person.photo),
                color: teamColor(event, home: home),
                fill: side?.team.color ?? (home ? 0xFF3A6EA5 : 0xFFB5523B),
                altColor: side?.team.altColor,
                team: side.map { $0.team.fullName.isEmpty ? $0.team.name : $0.team.fullName }, size: 64)
                .overlay(Circle().strokeBorder(teamColor(event, home: home), lineWidth: 3))
            let name = VStack(alignment: onRight ? .trailing : .leading, spacing: 2) {
                Text(person.name).font(.system(size: 21, weight: .bold)).lineLimit(1)
                if let position = person.position {
                    Text(position).font(.system(size: 16, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                }
            }
            HStack(spacing: 14) {
                if onRight {
                    name
                    photo
                } else {
                    photo
                    name
                }
            }
        } else {
            Color.clear.frame(height: 64)
        }
    }

    /// A number, bold when it's the higher of the two.
    private func leaderValue(_ person: SportsPerformer?, other: SportsPerformer?) -> some View {
        let value = person?.line ?? ""
        let mine = Double(value.filter { $0.isNumber || $0 == "." })
        let theirs = Double((other?.line ?? "").filter { $0.isNumber || $0 == "." })
        let higher = mine != nil && theirs != nil && mine! > theirs!
        let lower = mine != nil && theirs != nil && mine! < theirs!
        return Text(value)
            .font(.system(size: value.count > 6 ? 19 : 28, weight: higher ? .heavy : .semibold))
            .monospacedDigit()
            .foregroundColor(.white.opacity(lower ? 0.6 : 1))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// The league's table as on the Tables page (the game's groups, its
    /// teams marked); ESPN's excerpt when there is none.
    @ViewBuilder
    private func table(_ event: SportsEvent, league: League, extras: SportsGameExtras) -> some View {
        let ids = Set(event.sides.map(\.team.id))
        if let standings = store.standings[league.id]?.groups(of: ids), standings.groups.contains(where: { $0.rows.contains { ids.contains($0.id) } }) {
            SportsStandingsTable(standings: standings, league: league, highlight: ids)
                .frame(maxWidth: 1300)
                .focusSection()
        } else {
            excerpt(extras)
                .task(id: league.id) { await store.loadStandings(league) }
        }
    }

    private func excerpt(_ extras: SportsGameExtras) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("#").frame(width: 50, alignment: .leading)
                Text("").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(extras.tableHead, id: \.self) { Text($0).frame(width: 90) }
            }
            .font(.system(size: 18, weight: .bold))
            .foregroundColor(.white.opacity(0.55))
            ForEach(Array(extras.table.enumerated()), id: \.offset) { _, row in
                if let group = row.group {
                    Text(group).font(.system(size: 18, weight: .bold)).foregroundColor(.white.opacity(0.55)).padding(.top, 8)
                }
                HStack {
                    Text(row.pos).frame(width: 50, alignment: .leading)
                    Text(row.team).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
                    Text(row.a).frame(width: 90)
                    Text(row.b).frame(width: 90)
                    Text(row.c).frame(width: 90)
                }
                .font(.system(size: 21, weight: row.mine ? .heavy : .regular))
                .monospacedDigit()
                .padding(.vertical, 6)
                .padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 10).fill(row.mine ? LiveTVTheme.accent.opacity(0.34) : Color.clear))
            }
        }
        .padding(24)
        .frame(maxWidth: 1100)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
    }

    /// Everything known about the game, line by line on a glass panel:
    /// kick-off, competition and round, venue, weather, referee, crowd, TV,
    /// odds; beside it the last meetings.
    private func info(_ event: SportsEvent, extras: SportsGameExtras) -> some View {
        let league = SportsCatalog.league(event.leagueId)
        var lines: [(icon: String, label: String, value: String)] = []
        let kickoff = DateFormatter()
        kickoff.setLocalizedDateFormatFromTemplate(event.hasTime ? "EEEE d MMMM yyyy jmm" : "EEEE d MMMM yyyy")
        lines.append(("calendar", L10n.string("livetv_sports_kickoff", fallback: "Kick-off"), kickoff.string(from: event.start)))
        lines.append(("trophy", L10n.string("livetv_sports_competition", fallback: "Competition"),
                      [league?.name, Self.round(event)].compactMap { $0 }.joined(separator: " · ")))
        if let venue = extras.venue ?? event.venue {
            lines.append(("mappin.and.ellipse", L10n.string("livetv_sports_venue", fallback: "Venue"), venue))
        }
        if let temp = extras.tempF {
            let celsius = Int((Double(temp) - 32) * 5 / 9)
            lines.append(("thermometer.medium", L10n.string("livetv_sports_weather", fallback: "Weather"),
                          ["\(celsius) °C", extras.conditions].compactMap { $0 }.joined(separator: " · ")))
        }
        if let referee = extras.referee {
            lines.append(("person.badge.shield.checkmark", L10n.string("livetv_sports_referee_title", fallback: "Referee"), referee))
        }
        if let attendance = extras.attendance {
            lines.append(("person.3", L10n.string("livetv_sports_attendance_title", fallback: "Attendance"), attendance.formatted()))
        }
        if settings.showsOdds, let odds = event.odds ?? extras.odds, !odds.isEmpty, let sport = league?.sport {
            let us = settings.showsBroadcasts
            let sides = event.ordered(sport)
            let parts = sides.map { "\(names.short($0.team)) " + SportsOdds.text($0.home ? odds.home : odds.away, us: us) }
            let draw = odds.draw.map { [L10n.string("livetv_sports_draw", fallback: "Draw") + " " + SportsOdds.text($0, us: us)] } ?? []
            lines.append(("chart.bar", L10n.string("livetv_sports_odds_title", fallback: "Odds"),
                          (parts.count == 2 ? [parts[0]] + draw + [parts[1]] : parts).joined(separator: " · ")))
        }
        if settings.showsBroadcasts, !event.broadcasts.isEmpty {
            lines.append(("tv", L10n.string("livetv_sports_tv", fallback: "TV"), event.broadcasts.joined(separator: ", ")))
        }
        // The teams' places and records are in the head now.
        let panel = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Image(systemName: line.icon)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(LiveTVTheme.accent)
                        .frame(width: 36)
                    Text(line.label)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 260, alignment: .leading)
                    Text(line.value)
                        .font(.system(size: 23, weight: .semibold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 12)
                if index < lines.count - 1 {
                    Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .frame(width: extras.meetings.isEmpty && league?.sport != .racing ? 1100 : 860)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
        // Beside it the earlier meetings (the Form tab's before; the form
        // itself is under the teams in the head).
        // A race: the track's map beside it (round 18).
        let map = league?.sport == .racing ? SportsVenueStore.shared.image(event.venueQuery).flatMap { SportsVenues.isMap($0) ? $0 : nil } : nil
        return HStack(alignment: .top, spacing: 36) {
            panel
            if let map { SportsCircuitCard(map: map, name: event.venue) }
            if !extras.meetings.isEmpty { meetings(event, extras: extras) }
        }
    }

    /// The last meetings of the two: date, logos, score.
    private func meetings(_ event: SportsEvent, extras: SportsGameExtras) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("livetv_sports_meetings", fallback: "Last meetings"))
                .font(.system(size: 22, weight: .bold)).foregroundColor(.white.opacity(0.6))
            ForEach(Array(extras.meetings.enumerated()), id: \.offset) { _, meeting in
                HStack(spacing: 14) {
                    if let date = meeting.date {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.system(size: 18)).foregroundColor(.white.opacity(0.6))
                            .frame(width: 150, alignment: .leading)
                    }
                    if let home = event.sides.first(where: { $0.team.id == meeting.homeId })?.team,
                       let away = event.sides.first(where: { $0.team.id == meeting.awayId })?.team {
                        SportsTeamLogo(team: home, size: 40).accessibilityLabel(home.name)
                        Text("\(meeting.homeScore ?? "")–\(meeting.awayScore ?? "")")
                            .font(.system(size: 22, weight: .heavy)).monospacedDigit()
                        SportsTeamLogo(team: away, size: 40).accessibilityLabel(away.name)
                    } else {
                        Text(meeting.text).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
    }
}
