import Foundation

/// Fork (Live TV step 17e): the games of the Sports page on your channels,
/// found in your guide (and the channels' names) in the background: from
/// eight hours ago to two days ahead, at most every five minutes, again when
/// the guide or the games change. Nothing is asked anywhere.
@MainActor
final class SportsChannelMatcher: ObservableObject {
    static let shared = SportsChannelMatcher()

    /// A game's channels, best first (by game id).
    @Published private(set) var matches: [String: [SportsGuideMatch.Hit]] = [:]
    @Published private(set) var running = false

    /// Where each channel is from ("lang:de", "UK"…) and its group (lower
    /// case), for your region and preferred groups.
    private var regions: [Int: String] = [:]
    private var groupNames: [Int: String] = [:]
    private var lastRun = Date.distantPast
    private var lastSignature = ""
    private var task: Task<Void, Never>?

    /// The channels of a game, best first: your preferred groups, then
    /// your region's, then the rest (each as sure, liked and sharp as
    /// found).
    func channels(for event: SportsEvent) -> [SportsGuideMatch.Hit] {
        let hits = matches[event.id] ?? []
        guard hits.count > 1 else { return hits }
        let settings = SportsSettings.shared
        let choice = settings.effectiveChannelRegion, groups = settings.preferredGroups
        func rank(_ hit: SportsGuideMatch.Hit) -> Int {
            if !groups.isEmpty, let group = groupNames[hit.channelID], groups.contains(group) { return 2 }
            return !choice.isEmpty && SportsChannelRegions.includes(regions[hit.channelID], choice: choice) ? 1 : 0
        }
        return hits.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            return ra != rb ? ra > rb : a.offset < b.offset
        }.map(\.element)
    }

    /// A game's channels split: yours (preferred groups, your region) and
    /// the others, one press away. None of yours: all are shown.
    func split(for event: SportsEvent) -> (mine: [SportsGuideMatch.Hit], others: [SportsGuideMatch.Hit]) {
        let hits = channels(for: event)
        let settings = SportsSettings.shared
        let choice = settings.effectiveChannelRegion, groups = settings.preferredGroups
        guard !choice.isEmpty || !groups.isEmpty else { return (hits, []) }
        let mine = hits.filter { hit in
            (groupNames[hit.channelID].map { groups.contains($0) } ?? false)
                || (!choice.isEmpty && SportsChannelRegions.includes(regions[hit.channelID], choice: choice))
        }
        guard !mine.isEmpty else { return (hits, []) }
        let kept = Set(mine.map(\.channelID))
        return (mine, hits.filter { !kept.contains($0.channelID) })
    }

    /// The best channel to watch it on (your region's when there is one).
    func best(for event: SportsEvent) -> SportsGuideMatch.Hit? { split(for: event).mine.first }

    /// Hits with the same channel's copies together ("DAZN 1 4K", "DAZN 1
    /// HD"): one entry each, its best copy first.
    func copies(_ hits: [SportsGuideMatch.Hit]) -> [[SportsGuideMatch.Hit]] {
        var order: [String] = []
        var groups: [String: [SportsGuideMatch.Hit]] = [:]
        for hit in hits {
            let name = LiveTVStore.shared.channel(id: hit.channelID)?.originalName ?? ""
            var key = SportsChannelRegions.copyKey(name)
            if key.isEmpty { key = "#\(hit.channelID)" }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(hit)
        }
        return order.compactMap { groups[$0] }
    }

    /// Every channel group's name with channels (Settings → Sports →
    /// Preferred Channel Groups).
    func channelGroups() -> [String] {
        LiveTVStore.shared.categoryGroups.filter { $0.count > 0 }.map(\.name)
    }

    /// The game on a channel now (its score on the player's bar): a sure
    /// match whose programme runs now.
    func game(onChannel id: Int, now: Date = Date()) -> SportsEvent? {
        let store = SportsStore.shared
        for (eventID, hits) in matches {
            guard hits.contains(where: { $0.channelID == id && $0.score >= 82 && ($0.start ?? .distantFuture) <= now && ($0.end ?? .distantPast) > now }),
                  let event = store.event(id: eventID) else { continue }
            return event
        }
        return nil
    }

    /// Looks again (when due): the Sports page's games against the guide.
    func refresh(force: Bool = false) {
        let now = Date()
        let events = Self.events(now: now)
        let listSignature = "\(LiveTVGuide.shared.updated?.timeIntervalSince1970 ?? 0)|\(LiveTVStore.shared.listRevision)"
        let signature = "\(events.count)|\(events.first?.id ?? "")|" + listSignature
        guard force || signature != lastSignature || now.timeIntervalSince(lastRun) > 5 * 60, task == nil else { return }
        guard let database = LiveTVGuide.shared.reader(), !events.isEmpty else { return }
        lastRun = now
        lastSignature = signature

        let live = LiveTVStore.shared
        // The channels' facts, ready from before (same list, same guide), or
        // what's needed to work them out away from the screen: copies only
        // here, the work for every channel took seconds on the main thread.
        let ready = preparedSignature == listSignature ? prepared : nil
        let channels = ready == nil ? live.channels(inGroup: LiveTVGroup.allID) : []
        let groupTitles = ready == nil
            ? Dictionary(live.categoryGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            : [:]
        let links = ready == nil ? LiveTVGuide.shared.guideLinks() : [:]
        let favorites = Set(live.favoriteIDs)
        let games: [SportsGuideMatch.Game] = events.compactMap { event in
            guard let league = SportsCatalog.league(event.leagueId), let home = event.home?.team, let away = event.away?.team else { return nil }
            let football = league.sport == .football
            let a = SportsGuideMatch.names(fullName: home.fullName, name: home.name, location: home.location, football: football)
            let b = SportsGuideMatch.names(fullName: away.fullName, name: away.name, location: away.location, football: football)
            return SportsGuideMatch.Game(
                id: event.id, strongA: a.strong, weakA: a.weak, strongB: b.strong, weakB: b.weak,
                leagueWords: league.guideWords.map { SportsGuideMatch.norm($0).trimmingCharacters(in: .whitespaces) }
                    .filter { $0.count >= 2 },
                start: event.start)
        }
        guard !games.isEmpty else { return }
        let from = (games.map(\.start).min() ?? now).addingTimeInterval(-100 * 60)
        let to = (games.map(\.start).max() ?? now).addingTimeInterval(70 * 60)
        running = true
        task = Task.detached(priority: .utility) { [weak self] in
            let info = ready ?? Self.prepare(channels, groupTitles: groupTitles, links: links)
            let byGuide = info.byGuide
            let channelNames = info.names
            // Games by the hour they start: a programme meets only the games
            // around its own start.
            var byHour: [Int: [SportsGuideMatch.Game]] = [:]
            for game in games { byHour[Int(game.start.timeIntervalSince1970 / 3600), default: []].append(game) }
            var hits: [String: [SportsGuideMatch.Hit]] = [:]
            database.scan(from: from, to: to) { key, start, end, title in
                guard let ids = byGuide[key] else { return }
                let hour = Int(start.timeIntervalSince1970 / 3600)
                for h in (hour - 1)...(hour + 2) {
                    for game in byHour[h] ?? [] {
                        let score = SportsGuideMatch.score(game, title: title, start: start, end: end)
                        guard score >= 58 else { continue }
                        for id in ids {
                            hits[game.id, default: []].append(.init(channelID: id, score: score, title: title, start: start, end: end))
                        }
                    }
                }
            }
            // Channels named after the game (event channels).
            for (id, name) in channelNames {
                for game in games where game.start > now.addingTimeInterval(-5 * 3600) {
                    let score = SportsGuideMatch.nameScore(game, channel: name)
                    if score > 0 { hits[game.id, default: []].append(.init(channelID: id, score: score, title: nil, start: nil, end: nil)) }
                }
            }
            var ranked: [String: [SportsGuideMatch.Hit]] = [:]
            for (id, list) in hits { ranked[id] = SportsGuideMatch.ranked(list, names: channelNames, favorites: favorites) }
            await MainActor.run {
                guard let self else { return }
                if ready == nil {
                    self.prepared = info
                    self.preparedSignature = listSignature
                }
                self.regions = info.regions
                self.groupNames = info.groups
                self.matches = ranked
                self.running = false
                self.task = nil
            }
        }
    }

    /// Each channel's guide key (lower case), name, region and group.
    struct Prepared: Sendable {
        var byGuide: [String: [Int]] = [:]
        var names: [Int: String] = [:]
        var regions: [Int: String] = [:]
        var groups: [Int: String] = [:]
    }

    /// The channels' facts, worked out once per channel list and guide.
    private var prepared: Prepared?
    private var preparedSignature = ""

    /// Works out every channel's facts (away from the screen). `links`:
    /// the guide's stream → channel key; else the provider's guide id.
    nonisolated static func prepare(_ channels: [XtreamLiveChannel], groupTitles: [String: String],
                                    links: [Int: String]) -> Prepared {
        var out = Prepared()
        for channel in channels {
            out.names[channel.streamID] = channel.name
            let group = channel.categoryID.flatMap { groupTitles[$0] }
            if let group { out.groups[channel.streamID] = group.lowercased().trimmingCharacters(in: .whitespaces) }
            if let code = SportsChannelRegions.code(name: channel.originalName, group: group) { out.regions[channel.streamID] = code }
            let own = channel.epgChannelID?.trimmingCharacters(in: .whitespaces)
            if let key = (links[channel.streamID] ?? (own?.isEmpty == false ? own : nil))?.lowercased() {
                out.byGuide[key, default: []].append(channel.streamID)
            }
        }
        return out
    }

    /// The games worth finding: two teams, from eight hours ago to two days
    /// ahead, of the leagues shown and the teams you follow.
    private static func events(now: Date) -> [SportsEvent] {
        let store = SportsStore.shared
        var seen: Set<String> = []
        var out: [SportsEvent] = []
        for offset in 0...2 {
            for item in store.games(day: offset, now: now) {
                for event in item.events where event.sides.count == 2 && event.state != .off && seen.insert(event.id).inserted
                    && event.start > now.addingTimeInterval(-8 * 3600) && event.start < now.addingTimeInterval(56 * 3600) {
                    out.append(event)
                }
            }
        }
        for item in store.games(day: -1, now: now) {
            for event in item.events where event.sides.count == 2 && event.start > now.addingTimeInterval(-8 * 3600)
                && seen.insert(event.id).inserted {
                out.append(event)
            }
        }
        return out
    }
}
