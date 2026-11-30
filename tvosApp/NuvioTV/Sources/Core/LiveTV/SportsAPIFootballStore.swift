import Foundation
import Security

/// Fork (Live TV step 17h): API-Football with your own key, spent sparingly
/// (the free plan has 100 requests a day, 10 a minute): only what you open
/// is asked (a game's page, a team's panel), one request at a time and at
/// least 7 s apart, everything kept on the Apple TV (a finished game for a
/// month, the day's games and top players for hours), and nothing more is
/// asked once only a few requests are left today. The key lives in the
/// Keychain, never in a file, a log or the app.
@MainActor
final class SportsAPIFootballStore: ObservableObject {
    static let shared = SportsAPIFootballStore()

    /// A key is set.
    @Published private(set) var hasKey: Bool
    /// What the last check said ("Free plan · 12 of 100 today", "Wrong key").
    @Published private(set) var status: String?
    /// Requests left today (from the answers' headers).
    @Published private(set) var remaining: Int?

    private static let keychainService = "com.nuvio.livetv.apifootball"
    private static let remainingKey = "livetv.sports.apifootball.remaining"
    /// When the last requests went: no more than 9 in a minute (the free
    /// plan allows 10).
    private var sent: [Date] = []
    /// Our game's API-Football game (found once, kept): "id|swapped".
    private var fixtureIDs: [String: String]
    private static let fixtureIDsKey = "livetv.sports.apifootball.fixtures"

    private init() {
        fixtureIDs = UserDefaults.standard.dictionary(forKey: Self.fixtureIDsKey) as? [String: String] ?? [:]
        hasKey = !Self.readKey().isEmpty
        Self.dropOldFiles()
        let saved = UserDefaults.standard.dictionary(forKey: Self.remainingKey)
        if let day = saved?["day"] as? String, day == Self.today, let left = saved?["left"] as? Int { remaining = left }
    }

    // MARK: The key (Keychain)

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: "key"]
    }

    private static func readKey() -> String {
        var q = query()
        q[kSecReturnData as String] = kCFBooleanTrue
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Saves (or, empty, removes) the key; shown only as dots.
    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(Self.query() as CFDictionary)
        if !trimmed.isEmpty {
            var add = Self.query()
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecValueData as String] = Data(trimmed.utf8)
            SecItemAdd(add as CFDictionary, nil)
        }
        hasKey = !trimmed.isEmpty
        status = nil
    }

    /// Asks the account's plan and today's use (doesn't count).
    func check() async {
        guard hasKey, let url = SportsAPIFootball.statusURL else {
            status = L10n.string("livetv_sports_apifootball_none", fallback: "No key")
            return
        }
        status = L10n.string("livetv_sports_apifootball_checking", fallback: "Checking…")
        guard let data = await send(url, counts: false) else {
            status = L10n.string("livetv_sports_apifootball_unreachable", fallback: "Couldn't reach API-Football")
            return
        }
        if let error = SportsAPIFootball.error(data) {
            status = error
        } else if let info = SportsAPIFootball.status(data) {
            if let used = info.used, let limit = info.limit { setRemaining(limit - used) }
            status = [info.plan, info.used.flatMap { used in info.limit.map { "\(used) / \($0) " + L10n.string("livetv_sports_apifootball_today", fallback: "today") } }]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    // MARK: What the pages ask

    /// A game of a competition API-Football covers: its events, line-ups,
    /// stats, referee and venue; nil without a key, when it's not found or
    /// today's requests are (nearly) spent.
    func detail(for event: SportsEvent, league: League) async -> SportsAPIFootball.Detail? {
        guard hasKey, SportsAPIFootball.leagueIDs[league.id] != nil, let home = event.home, let away = event.away,
              let found = await fixture(for: event),
              let url = SportsAPIFootball.fixtureURL(id: found.id) else { return nil }
        let maxAge: TimeInterval
        switch event.state {
        case .post: maxAge = 30 * 86400
        case .live: maxAge = 90
        default: maxAge = 3600
        }
        guard let data = await cached(url, maxAge: maxAge) else { return nil }
        let swapped = found.swapped
        return await Task.detached(priority: .userInitiated) {
            SportsAPIFootball.parseDetail(data, swapped: swapped, ourHome: home, ourAway: away)
        }.value
    }

    /// The day's games of the leagues API-Football covers, found ahead (one
    /// request a day, kept); read off the main thread.
    func prepare(_ events: [SportsEvent]) async {
        guard hasKey else { return }
        let missing = events.filter { fixtureIDs[$0.id] == nil && $0.home != nil && $0.away != nil }
        for (day, games) in Dictionary(grouping: missing, by: { Self.day($0.start) }) {
            guard let url = SportsAPIFootball.fixturesURL(day: day),
                  let list = await cached(url, maxAge: Self.listAge(games.first?.start ?? Date())) else { continue }
            await map(games, in: list)
        }
    }

    /// Our game's API-Football id: found before, or in its day's list.
    private func fixture(for event: SportsEvent) async -> (id: Int, swapped: Bool)? {
        if let kept = fixtureIDs[event.id] { return Self.decode(kept) }
        guard let url = SportsAPIFootball.fixturesURL(day: Self.day(event.start)),
              let list = await cached(url, maxAge: Self.listAge(event.start)) else { return nil }
        await map([event], in: list)
        return fixtureIDs[event.id].flatMap(Self.decode)
    }

    private func map(_ events: [SportsEvent], in list: Data) async {
        let wanted = events.compactMap { event -> (String, String, String, Date, Int)? in
            guard let home = event.home?.team, let away = event.away?.team,
                  let league = SportsAPIFootball.leagueIDs[event.leagueId] else { return nil }
            return (event.id, home.fullName.isEmpty ? home.name : home.fullName,
                    away.fullName.isEmpty ? away.name : away.fullName, event.start, league)
        }
        let found: [String: String] = await Task.detached(priority: .userInitiated) {
            let all = SportsAPIFootball.parseFixtures(list)
            var out: [String: String] = [:]
            for (id, home, away, start, league) in wanted {
                if let match = SportsAPIFootball.match(home: home, away: away, kickoff: start, in: all.filter { $0.leagueID == league }) {
                    out[id] = "\(match.fixture.id)|\(match.swapped ? 1 : 0)"
                }
            }
            return out
        }.value
        guard !found.isEmpty else { return }
        fixtureIDs.merge(found) { _, new in new }
        if fixtureIDs.count > 2000 { fixtureIDs = found }
        UserDefaults.standard.set(fixtureIDs, forKey: Self.fixtureIDsKey)
    }

    private static func decode(_ text: String) -> (id: Int, swapped: Bool)? {
        let parts = text.split(separator: "|")
        guard parts.count == 2, let id = Int(parts[0]) else { return nil }
        return (id, parts[1] == "1")
    }

    /// A day's list: kept for good once the day is over.
    private static func listAge(_ start: Date) -> TimeInterval {
        Date().timeIntervalSince(start) > 36 * 3600 ? 30 * 86400 : 6 * 3600
    }

    /// A club's players' photos (by surname and initial): the club found
    /// by name once (kept a month), its squad kept a week.
    func photos(team: String, league: League) async -> [String: String] {
        guard hasKey, SportsAPIFootball.leagueIDs[league.id] != nil,
              let searchURL = SportsAPIFootball.teamSearchURL(team),
              let found = await cached(searchURL, maxAge: 30 * 86400),
              let id = SportsAPIFootball.team(found, named: team),
              let squadURL = SportsAPIFootball.squadURL(team: id),
              let squad = await cached(squadURL, maxAge: 7 * 86400) else { return [:] }
        return SportsAPIFootball.squadPhotos(squad)
    }

    // MARK: Asking, sparingly

    /// From the Apple TV when fresh enough, else asked (when today allows).
    private func cached(_ url: URL, maxAge: TimeInterval) async -> Data? {
        let file = Self.cacheFile(url)
        if let file, let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           let date = attributes[.modificationDate] as? Date, Date().timeIntervalSince(date) < maxAge,
           let data = try? Data(contentsOf: file) {
            return data
        }
        guard let data = await send(url, counts: true) else {
            // Old beats nothing.
            return file.flatMap { try? Data(contentsOf: $0) }
        }
        if SportsAPIFootball.error(data) == nil, let file { try? data.write(to: file) }
        return SportsAPIFootball.error(data) == nil ? data : nil
    }

    /// At once, unless 9 went in the last minute (the free plan allows 10);
    /// none when three or fewer are left today.
    private func send(_ url: URL, counts: Bool) async -> Data? {
        if counts, let remaining, remaining <= 3 {
            status = L10n.string("livetv_sports_apifootball_spent", fallback: "Today's requests are used up")
            return nil
        }
        if counts {
            while true {
                sent.removeAll { Date().timeIntervalSince($0) > 60 }
                guard sent.count >= 9, let oldest = sent.first else { break }
                try? await Task.sleep(nanoseconds: UInt64(max(0.2, 60.5 - Date().timeIntervalSince(oldest)) * 1_000_000_000))
            }
            sent.append(Date())
        }
        let key = Self.readKey()
        guard !key.isEmpty else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(key, forHTTPHeaderField: "x-apisports-key")
        guard let answer = try? await URLSession.shared.data(for: request),
              let http = answer.1 as? HTTPURLResponse else { return nil }
        if let left = (http.value(forHTTPHeaderField: "x-ratelimit-requests-remaining")).flatMap(Int.init) { setRemaining(left) }
        if http.statusCode == 429 {
            status = L10n.string("livetv_sports_apifootball_spent", fallback: "Today's requests are used up")
            return nil
        }
        return http.statusCode == 200 ? answer.0 : nil
    }

    private func setRemaining(_ left: Int) {
        remaining = left
        UserDefaults.standard.set(["day": Self.today, "left": left], forKey: Self.remainingKey)
    }

    /// The service's day (UTC): its count starts again at midnight UTC.
    private static var today: String { day(Date()) }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Answers older than a month go (a day's games are a megabyte).
    private static func dropOldFiles() {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("livetv-apifootball", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(date) > 31 * 86400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func cacheFile(_ url: URL) -> URL? {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("livetv-apifootball", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (url.path + "?" + (url.query ?? "")).map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return folder.appendingPathComponent(name + ".json")
    }
}
