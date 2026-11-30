import Compression
import CryptoKit
import Foundation
import SQLite3

/// The programme guide, stored on the device in SQLite: the provider's own
/// (`xmltv.php`) and any added XMLTV guides (step 9). Tens of thousands of
/// channels make an XMLTV file hundreds of MB, so each is downloaded to a
/// file, read as a stream, and only programmes of guide channels the
/// provider's channels use within a time window are kept.
///
/// Refreshes in the background when older than `maxAge` or when the guides
/// change; progress is published for the activity pill.
@MainActor
final class LiveTVGuide: ObservableObject {
    static let shared = LiveTVGuide()

    enum Status: Equatable {
        case idle
        /// `part`: which guide, when there are several ("2 / 3").
        case downloading(fraction: Double?, part: String?)
        case importing(programmes: Int)
        case ready(programmes: Int, updated: Date)
        case failed(String)
    }

    /// How one guide did at the last import, for Settings → Live TV.
    struct FeedResult: Codable, Equatable, Sendable {
        var programmes = 0
        /// Guide channels in use (matched or chosen).
        var channels = 0
        var error: String?
    }

    @Published private(set) var status: Status = .idle {
        didSet { reportActivity() }
    }
    /// Source id ("" = the provider's guide) → result of the last import.
    @Published private(set) var results: [String: FeedResult] = [:]
    @Published private(set) var updated: Date?

    private func reportActivity() {
        let id = "livetv.guide"
        let center = ActivityCenter.shared
        switch status {
        case .idle, .ready:
            center.finish(id)
        case .downloading(let fraction, let part):
            let label = L10n.string("livetv_guide_downloading_label", fallback: "Downloading guide")
            center.update(id, label: part.map { label + " · " + $0 } ?? label, fraction: fraction)
        case .importing(let count):
            center.update(id, label: L10n.format("livetv_guide_importing_label", fallback: "Reading guide · %@ programmes", count.formatted()))
        case .failed(let message):
            center.fail(id, message: L10n.string("livetv_guide", fallback: "Guide") + ": " + message)
        }
    }

    /// Kept: 24 h back (as on Android; catch-up needs the past) to 3 days
    /// ahead. Refreshed every 12 h, also as on Android.
    nonisolated static let pastWindow: TimeInterval = 24 * 3600
    nonisolated static let futureWindow: TimeInterval = 3 * 24 * 3600
    static let maxAge: TimeInterval = 12 * 3600

    private var database: GuideDatabase?
    private var scope: String?
    private var refreshTask: Task<Void, Never>?
    /// Stream → guide channel key, worked out at import (steps 8a, 9).
    /// Empty for a guide stored before matching: then the provider's guide
    /// id counts.
    private var links: [Int: String] = [:]
    /// Bumped when the stored guide changes how it reads (re-import once).
    /// 4: a source's own guide for its own channels (step 13a).
    /// 5: keys in lower case (a second source's own guide was not found).
    private static let formatVersion = "5"
    /// Unchanged guide files and channels are not read again for this
    /// long (the window moves on: then once more).
    private static let rereadAge: TimeInterval = 36 * 3600
    /// A forced refresh asked for while one runs: done right after it.
    private var queued: (force: Bool, reuseDownloads: Bool)?
    /// The sources changed while a refresh ran (a source turned off during
    /// a read): done with these once it ends, else the change was lost.
    private var pending: (builtIn: [LiveTVGuideFeed], channels: [LiveTVEPGChannelRef],
                          overrides: [Int: String], extra: [LiveTVGuideFeed], reuseDownloads: Bool)?
    private var sourcesObserver: NSObjectProtocol?

    private init() {
        // "Update now" in Settings → Live TV → Guide Sources, also while
        // Live TV hasn't been opened yet.
        sourcesObserver = NotificationCenter.default.addObserver(
            forName: LiveTVEPGSources.changedNotification, object: nil, queue: .main
        ) { note in
            let force = note.userInfo?["force"] as? Bool ?? false
            Task { @MainActor in LiveTVGuide.shared.refreshAgain(force: force) }
        }
    }

    // MARK: Reading

    /// The stored guide, for queries off the main thread (the handle is
    /// thread-safe). Nil until a guide has been imported.
    func reader() -> GuideDatabase? {
        // Another profile since it was opened: its own guide (or none).
        let active = ProfileSettings.activeProfileScope
        if let scope, scope != active, refreshTask == nil {
            closeDatabase()
            self.scope = active
        }
        return openDatabase()
    }

    /// The guide channel a stream reads its programmes from: the match from
    /// the import (manual, id or name), else the provider's guide id.
    func guideID(streamID: Int, fallback: String?) -> String? {
        _ = reader()
        if let link = links[streamID] { return link }
        let id = fallback?.trimmingCharacters(in: .whitespaces)
        return id?.isEmpty == false ? id : nil
    }

    func guideID(for channel: XtreamLiveChannel) -> String? {
        guideID(streamID: channel.streamID, fallback: channel.epgChannelID)
    }

    /// Every stream's guide channel key from the import (Sports works out
    /// its channels away from the screen with it; `guideID` for the rest).
    func guideLinks() -> [Int: String] {
        _ = reader()
        return links
    }

    // MARK: Refresh

    /// Starts a background refresh when the stored guide is missing, older
    /// than `maxAge` or read from other guides (or always with `force`).
    /// `channels`: the channels to find guide channels for (by id or name,
    /// as on Android); `overrides`: the user's choices (stream → guide
    /// channel key, "" for none); `extra`: the added guides, in order;
    /// `builtIn`: the sources' own guides (`builtInFeeds`).
    func refreshIfNeeded(
        builtIn: [LiveTVGuideFeed], channels: [LiveTVEPGChannelRef],
        overrides: [Int: String] = [:], extra: [LiveTVGuideFeed] = [],
        force: Bool = false, reuseDownloads: Bool = false
    ) {
        let scope = ProfileSettings.activeProfileScope
        if scope != self.scope { closeDatabase(); self.scope = scope }
        if refreshTask != nil {
            if force {
                queued = (true, (queued?.reuseDownloads ?? true) && reuseDownloads)
            } else {
                pending = (builtIn, channels, overrides, extra, (pending?.reuseDownloads ?? true) && reuseDownloads)
            }
            return
        }
        // Added guides first: they win a tie (as on Android). The same link
        // twice (a playlist naming its login's xmltv.php) is read once.
        var seenLinks = Set<String>()
        let feeds = (extra + builtIn).filter { seenLinks.insert($0.url.absoluteString).inserted }
        let fingerprint = LiveTVEPGSourceRules.fingerprint(feeds)
        let db = openDatabase()
        if !force, let db, db.meta("version") == Self.formatVersion, db.meta("sources") == fingerprint,
           let updated = db.updatedAt(), Date().timeIntervalSince(updated) < Self.maxAge {
            status = .ready(programmes: db.storedCount(), updated: updated)
            Self.saveChannels(channels, scope: scope, always: false)
            return
        }
        guard !channels.isEmpty, !feeds.isEmpty, let target = Self.databaseURL(scope: scope) else { return }
        let version = Self.formatVersion
        // Only sources' own guides came or went (a source added, turned on
        // or off): only those are read or dropped (step 13).
        var change: (removed: Set<String>, added: Set<String>)?
        if !force, let db, db.meta("version") == version, let old = db.meta("sources"),
           let updated = db.updatedAt(), Date().timeIntervalSince(updated) < Self.maxAge {
            change = LiveTVEPGSourceRules.change(from: old, to: fingerprint)
        }
        // What the last full read was made of: the same files and channels
        // again aren't read again.
        let sameSources = db?.meta("version") == version && db?.meta("sources") == fingerprint
        let previous = sameSources ? db?.meta("content") : nil
        let importedAt = db?.meta("imported").flatMap(Double.init)

        status = reuseDownloads ? .importing(programmes: 0) : .downloading(fraction: nil, part: nil)
        refreshTask = Task { [weak self] in
            defer {
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshTask = nil
                    if let again = self.queued {
                        self.queued = nil
                        self.pending = nil
                        self.refreshAgain(force: again.force, reuseDownloads: again.reuseDownloads)
                    } else if let next = self.pending {
                        self.pending = nil
                        self.refreshIfNeeded(
                            builtIn: next.builtIn, channels: next.channels, overrides: next.overrides,
                            extra: next.extra, reuseDownloads: next.reuseDownloads)
                    }
                }
            }
            if let change, let self, await self.updateSources(
                change: change, feeds: feeds, channels: channels, overrides: overrides,
                scope: scope, target: target, fingerprint: fingerprint, reuseDownloads: reuseDownloads) {
                return
            }
            var files: [(feed: LiveTVGuideFeed, file: URL)] = []
            var failures: [String: String] = [:]
            // For a refresh from Settings or after Assign EPG.
            Self.saveChannels(channels, scope: scope, always: true)
            do {
                for (index, feed) in feeds.enumerated() {
                    let part = feeds.count > 1 ? "\(index + 1) / \(feeds.count)" : nil
                    guard let kept = Self.feedURL(feed, scope: scope) else { continue }
                    // After Assign EPG: the files downloaded last time are read again.
                    if reuseDownloads, FileManager.default.fileExists(atPath: kept.path) {
                        files.append((feed, kept))
                        continue
                    }
                    do {
                        try await self?.fetch(feed, to: kept, part: part)
                        files.append((feed, kept))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // One guide that fails doesn't stop the others.
                        failures[feed.sourceID.lowercased()] = error.localizedDescription
                    }
                }
                guard !files.isEmpty else {
                    throw GuideImporter.Failed.feeds(failures)
                }
                let wanted = Set(files.map(\.file.lastPathComponent))
                Self.removeOldFeeds(scope: scope, keeping: wanted)
                let inputs = files
                let known = failures
                // The same files for the same channels as last time: nothing
                // to read again (once in a while still, as the window moves).
                let content = await Task.detached(priority: .utility) {
                    GuideFiles.content(files: inputs.map(\.file), channels: channels, overrides: overrides)
                }.value
                if !reuseDownloads, known.isEmpty, let content, content == previous, let importedAt,
                   Date().timeIntervalSince1970 - importedAt < Self.rereadAge,
                   let count = await Task.detached(priority: .utility, operation: { GuideImporter.keepFresh(target) }).value {
                    await MainActor.run {
                        guard let self else { return }
                        self.closeDatabase()
                        _ = self.openDatabase()
                        self.status = .ready(programmes: count, updated: Date())
                    }
                    return
                }
                await MainActor.run { self?.status = .importing(programmes: 0) }
                let count = try await Task.detached(priority: .utility) {
                    try GuideImporter.importXMLTV(
                        files: inputs, into: target, channels: channels, overrides: overrides,
                        failures: known, fingerprint: fingerprint, version: version, content: content
                    ) { imported in
                        Task { @MainActor in self?.status = .importing(programmes: imported) }
                    }
                }.value
                await MainActor.run {
                    guard let self else { return }
                    self.closeDatabase()
                    _ = self.openDatabase()
                    self.status = .ready(programmes: count, updated: Date())
                    NotificationCenter.default.post(name: Self.updatedNotification, object: nil)
                }
            } catch is CancellationError {
                await MainActor.run { self?.status = .idle }
            } catch {
                var reasons = failures
                var message = error.localizedDescription
                if let failed = error as? GuideImporter.Failed, case .feeds(let all) = failed {
                    reasons.merge(all) { _, new in new }
                    message = failed.message
                }
                let known = reasons
                let text = message
                await MainActor.run {
                    guard let self else { return }
                    self.results = known.mapValues { FeedResult(error: $0) }
                    self.status = .failed(text)
                }
            }
        }
    }

    func cancel() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Downloads a guide to the file kept for it (unpacked).
    private func fetch(_ feed: LiveTVGuideFeed, to kept: URL, part: String?) async throws {
        status = .downloading(fraction: nil, part: part)
        // A Stalker portal's guide (step 13e): asked from the portal,
        // written as XMLTV.
        if LiveTVStalker.isGuideLink(feed.url) {
            try await LiveTVStalker.writeGuide(feed.url, to: kept)
            return
        }
        let file = try await GuideDownloader.download(feed.url) { [weak self] fraction in
            Task { @MainActor in self?.status = .downloading(fraction: fraction, part: part) }
        }
        try await Task.detached(priority: .utility) {
            let unpacked = try GuideFiles.unpacked(file)
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.moveItem(at: unpacked, to: kept)
        }.value
    }

    /// Sources' own guides came or went (step 13): a source turned off or
    /// removed takes its programmes with it (nothing is read); a source
    /// added or turned on has its own guide read, and the added guides
    /// from their kept files, for its channels only. The other sources'
    /// guides stay as they are. False: not possible, everything is read.
    private func updateSources(
        change: (removed: Set<String>, added: Set<String>), feeds: [LiveTVGuideFeed],
        channels: [LiveTVEPGChannelRef], overrides: [Int: String], scope: String, target: URL,
        fingerprint: String, reuseDownloads: Bool
    ) async -> Bool {
        guard let channelsFile = Self.channelsURL(scope: scope) else { return false }
        let before = await Task.detached(priority: .utility) { () -> Set<Int>? in
            guard let data = try? Data(contentsOf: channelsFile),
                  let list = try? JSONDecoder().decode([LiveTVEPGChannelRef].self, from: data) else { return nil }
            return Set(list.map(\.streamID))
        }.value
        guard let before else { return false }
        _ = reader()
        let stored = links
        // Read again: the channels of sources whose own guide is new and of
        // sources none of whose channels were in, and channels whose guide
        // channel came from a guide that's gone.
        let slotsBefore = Set(before.map { LiveTVSourceIDs.slot(ofChannel: $0) })
        let addedSlots = Set(feeds.filter { change.added.contains($0.sourceID.lowercased()) }.compactMap(\.slot))
        let newSlots = Set(channels.map { LiveTVSourceIDs.slot(ofChannel: $0.streamID) }).subtracting(slotsBefore)
        let slots = addedSlots.union(newSlots)
        let affected = channels.filter { channel in
            if slots.contains(LiveTVSourceIDs.slot(ofChannel: channel.streamID)) { return true }
            guard let key = stored[channel.streamID] else { return false }
            return change.removed.contains(LiveTVEPGSourceRules.sourceID(ofKey: key))
        }
        let affectedSlots = Set(affected.map { LiveTVSourceIDs.slot(ofChannel: $0.streamID) })
        // The guides those channels can use, each with its place in the list
        // (for ties, as in a full read).
        var files: [(feed: LiveTVGuideFeed, file: URL, guide: Int)] = []
        var failures: [String: String] = [:]
        if !affected.isEmpty {
            let reads = feeds.enumerated().filter { _, feed in
                feed.slot.map { affectedSlots.contains($0) } ?? true
            }
            let downloads = reads.filter { _, feed in
                guard let kept = Self.feedURL(feed, scope: scope) else { return false }
                let new = change.added.contains(feed.sourceID.lowercased()) && !reuseDownloads
                return new || !FileManager.default.fileExists(atPath: kept.path)
            }.map(\.offset)
            for (index, feed) in reads {
                guard let kept = Self.feedURL(feed, scope: scope) else { continue }
                if let place = downloads.firstIndex(of: index) {
                    let part = downloads.count > 1 ? "\(place + 1) / \(downloads.count)" : nil
                    do {
                        try await fetch(feed, to: kept, part: part)
                    } catch is CancellationError {
                        status = .idle
                        return true
                    } catch {
                        failures[feed.sourceID.lowercased()] = error.localizedDescription
                        continue
                    }
                }
                files.append((feed, kept, index))
            }
        }
        status = .importing(programmes: 0)
        let keep = Set(feeds.compactMap { Self.feedURL($0, scope: scope)?.lastPathComponent })
        let inputs = files
        let known = failures
        let feedIDs = feeds.map { $0.sourceID.lowercased() }
        let version = Self.formatVersion
        do {
            let count = try await Task.detached(priority: .utility) {
                LiveTVGuide.removeOldFeeds(scope: scope, keeping: keep)
                return try GuideImporter.update(
                    files: inputs, into: target, channels: channels, affected: affected, overrides: overrides,
                    change: change, feeds: feedIDs, failures: known, fingerprint: fingerprint, version: version
                ) { imported in
                    Task { @MainActor [weak self] in self?.status = .importing(programmes: imported) }
                }
            }.value
            closeDatabase()
            _ = openDatabase()
            status = .ready(programmes: count, updated: updated ?? Date())
            Self.saveChannels(channels, scope: scope, always: true)
            NotificationCenter.default.post(name: Self.updatedNotification, object: nil)
        } catch is CancellationError {
            status = .idle
        } catch {
            // Half done: the full read puts it right.
            closeDatabase()
            return false
        }
        return true
    }

    static let updatedNotification = Notification.Name("nuvio.tv.livetv.guide.updated")

    // MARK: Files

    private func openDatabase() -> GuideDatabase? {
        if let database { return database }
        let scope = self.scope ?? ProfileSettings.activeProfileScope
        guard let url = Self.databaseURL(scope: scope),
              FileManager.default.fileExists(atPath: url.path) else {
            // Only when it changes: this runs on every read while there's no guide.
            if !results.isEmpty { results = [:] }
            if updated != nil { updated = nil }
            return nil
        }
        database = GuideDatabase(url: url, readOnly: true)
        links = database?.links() ?? [:]
        results = database?.meta("results")
            .flatMap { try? JSONDecoder().decode([String: FeedResult].self, from: Data($0.utf8)) } ?? [:]
        updated = database?.updatedAt()
        return database
    }

    private func closeDatabase() {
        database = nil
        links = [:]
    }

    nonisolated static func databaseURL(scope: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LiveTV", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("guide-\(scope).sqlite")
    }

    /// The provider's channels the last import matched (JSON).
    nonisolated static func channelsURL(scope: String) -> URL? {
        databaseURL(scope: scope)?.deletingPathExtension().appendingPathExtension("channels.json")
    }

    /// Kept for `refreshAgain` (Settings → Guide Sources → Update now).
    nonisolated static func saveChannels(_ channels: [LiveTVEPGChannelRef], scope: String, always: Bool) {
        guard let url = channelsURL(scope: scope) else { return }
        Task.detached(priority: .utility) {
            if !always, FileManager.default.fileExists(atPath: url.path) { return }
            try? JSONEncoder().encode(channels).write(to: url, options: .atomic)
        }
    }

    /// Where a guide's file is kept between refreshes (Caches: the system
    /// may clear it, then it's downloaded again).
    nonisolated static func feedURL(_ feed: LiveTVGuideFeed, scope: String) -> URL? {
        let name = String(LiveTVEPGSourceRules.fnv1a(feed.sourceID + "|" + feed.url.absoluteString), radix: 36)
        return databaseURL(scope: scope)?.deletingLastPathComponent()
            .appendingPathComponent("feed-\(scope)-\(name).xml")
    }

    /// Files of guides no longer read (removed or changed links).
    nonisolated static func removeOldFeeds(scope: String, keeping: Set<String>) {
        guard let dir = databaseURL(scope: scope)?.deletingLastPathComponent(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("feed-\(scope)-") && !keeping.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Refreshes without Live TV open: the account, the channels of the
    /// last import, the guides as set now. `reuseDownloads`: read the files
    /// kept from last time instead of downloading.
    func refreshAgain(force: Bool, reuseDownloads: Bool = false) {
        guard let url = Self.channelsURL(scope: ProfileSettings.activeProfileScope) else { return }
        let builtIn = Self.builtInFeeds()
        Task {
            let channels = await Task.detached(priority: .utility) {
                (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([LiveTVEPGChannelRef].self, from: $0) } ?? []
            }.value
            guard !channels.isEmpty else { return }
            refreshIfNeeded(
                builtIn: builtIn, channels: channels,
                overrides: LiveTVEPGOverrides.load(), extra: LiveTVEPGSources.shared.feeds(),
                force: force, reuseDownloads: reuseDownloads)
        }
    }

    /// A choice from Assign EPG. True when the stored guide already has it
    /// (the guide channel's programmes are kept, or no guide): written at
    /// once, nothing is read again.
    func apply(streamID: Int, choice: String?) -> Bool {
        _ = reader()
        guard refreshTask == nil, let choice = choice?.lowercased(),
              choice.isEmpty || links.values.contains(choice),
              let url = Self.databaseURL(scope: scope ?? ProfileSettings.activeProfileScope),
              let writer = GuideDatabase(url: url, readOnly: false) else { return false }
        writer.setLink(stream: streamID, key: choice.isEmpty ? nil : choice)
        links[streamID] = choice.isEmpty ? nil : choice
        NotificationCenter.default.post(name: Self.updatedNotification, object: nil)
        return true
    }

    /// A choice from Assign EPG whose programmes weren't kept: only that
    /// guide channel is read from its guide's kept file (not every guide
    /// again). False when that can't be done (no file): then a full read.
    func addChannel(streamID: Int, choice: String) async -> Bool {
        let key = choice.lowercased()
        guard refreshTask == nil, !key.isEmpty else { return false }
        let id = LiveTVEPGSourceRules.guideID(fromKey: key)
        let sourceID = key == id ? "" : String(key.dropLast(id.count + 1))
        let scope = self.scope ?? ProfileSettings.activeProfileScope
        var seen = Set<String>()
        let feeds = (LiveTVEPGSources.shared.feeds() + Self.builtInFeeds()).filter { seen.insert($0.url.absoluteString).inserted }
        guard let feed = feeds.first(where: { $0.sourceID.lowercased() == sourceID }),
              let file = Self.feedURL(feed, scope: scope), FileManager.default.fileExists(atPath: file.path),
              let url = Self.databaseURL(scope: scope) else { return false }
        let before = status
        status = .importing(programmes: 0)
        let now = Date().timeIntervalSince1970
        let count = await Task.detached(priority: .userInitiated) { () -> Int? in
            guard let stream = InputStream(url: file),
                  let writer = GuideDatabase(url: url, readOnly: false),
                  let inserter = GuideDatabase.Inserter(database: writer) else { return nil }
            let delegate = OneChannelParser(
                id: id, shift: Int64(feed.shiftMinutes) * 60,
                from: Int64(now - LiveTVGuide.pastWindow), to: Int64(now + LiveTVGuide.futureWindow))
            let parser = XMLParser(stream: stream)
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            parser.parse()
            writer.execute("BEGIN")
            writer.execute("DELETE FROM programmes WHERE ch = '\(key.replacingOccurrences(of: "'", with: "''"))'")
            for programme in delegate.programmes {
                inserter.insert(channel: key, start: programme.start, stop: programme.stop,
                                title: programme.title, descr: programme.descr)
            }
            writer.setLink(stream: streamID, key: key)
            writer.execute("COMMIT")
            return delegate.programmes.count
        }.value
        status = before
        guard let count else { return false }
        links[streamID] = key
        NotificationCenter.default.post(name: Self.updatedNotification, object: nil)
        return count >= 0
    }

    /// The guide id of a source's own guide in results and guide keys: the
    /// first source keeps the provider guide's "" (step 13a).
    nonisolated static func builtInID(_ source: LiveTVSource) -> String {
        // Lower case: stored keys and lookups are.
        source.slot == 0 ? "" : "builtin:" + source.id.lowercased()
    }

    /// Every source's own guide that's on, in your order of the sources.
    static func builtInFeeds() -> [LiveTVGuideFeed] {
        // By slot, not your order: moving a source doesn't read the guides again.
        let sources = LiveTVSourceStore.shared.enabled.sorted { $0.slot < $1.slot }
        return sources.flatMap { source -> [LiveTVGuideFeed] in
            guard source.builtInGuide else { return [] }
            let name = sources.count > 1
                ? source.displayName
                : L10n.string("livetv_epg_provider", fallback: "Provider's guide")
            if let account = source.xtream {
                guard let url = xmltvURL(account: account, password: XtreamAccountStore.password(for: account)) else { return [] }
                return [LiveTVGuideFeed(sourceID: builtInID(source), name: name, url: url, shiftMinutes: source.guideShiftMinutes, slot: source.slot)]
            }
            // Stalker (step 13e): the portal's guide.
            if source.kind == .stalker {
                guard let url = LiveTVStalker.guideLink(sourceID: source.id) else { return [] }
                return [LiveTVGuideFeed(sourceID: builtInID(source), name: name, url: url, shiftMinutes: source.guideShiftMinutes, slot: source.slot)]
            }
            // M3U (step 13b): every guide linked in the playlist.
            return LiveTVStore.shared.guideLinks(sourceID: source.id).enumerated().compactMap { index, link in
                guard let url = URL(string: link) else { return nil }
                return LiveTVGuideFeed(
                    sourceID: builtInID(source) + (index == 0 ? "" : "#\(index + 1)"),
                    name: name, url: url, shiftMinutes: source.guideShiftMinutes, slot: source.slot)
            }
        }
    }

    nonisolated static func xmltvURL(account: XtreamAccount, password: String) -> URL? {
        guard var components = URLComponents(string: "\(account.server)/xmltv.php") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "username", value: account.username),
            URLQueryItem(name: "password", value: password),
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}

/// Guide refresh failures, worded for the Live TV header and Settings.
enum GuideError: LocalizedError {
    case storage
    case unreadable
    case notXMLTV
    case empty
    case noMatchingChannels

    var errorDescription: String? {
        switch self {
        case .storage:
            return L10n.string("livetv_guide_error_storage", fallback: "Couldn't create the guide database on the Apple TV.")
        case .unreadable:
            return L10n.string("livetv_guide_error_unreadable", fallback: "The downloaded guide file couldn't be opened.")
        case .notXMLTV:
            return L10n.string("livetv_guide_error_not_xmltv", fallback: "This isn't an XMLTV guide.")
        case .empty:
            return L10n.string("livetv_guide_error_empty", fallback: "The guide is empty.")
        case .noMatchingChannels:
            return L10n.string("livetv_guide_error_no_match", fallback: "The guide has no programmes for your visible channels.")
        }
    }
}

// MARK: - SQLite

/// Thin SQLite wrapper: one table of programmes indexed by channel and start.
final class GuideDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()

    init?(url: URL, readOnly: Bool) {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
    }

    deinit { sqlite3_close(db) }

    func execute(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func createSchema() {
        execute("""
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            CREATE TABLE IF NOT EXISTS programmes (ch TEXT NOT NULL, start INTEGER NOT NULL, stop INTEGER NOT NULL, title TEXT NOT NULL, descr TEXT);
            CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
            CREATE TABLE IF NOT EXISTS links (stream INTEGER PRIMARY KEY, ch TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS channels (id TEXT PRIMARY KEY, name TEXT NOT NULL, source TEXT NOT NULL DEFAULT '');
            """)
    }

    func meta(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT v FROM meta WHERE k = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    /// Stream → guide channel (empty in a guide stored before matching).
    func links() -> [Int: String] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT stream, ch FROM links", -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result: [Int: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1) {
                result[Int(sqlite3_column_int64(statement, 0))] = String(cString: text)
            }
        }
        return result
    }

    /// The guides' channels (key, first name, guide name), for choosing one by hand.
    func guideChannels() -> [(id: String, name: String, source: String)] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, name, source FROM channels ORDER BY name COLLATE NOCASE", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [(id: String, name: String, source: String)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let name = sqlite3_column_text(statement, 1) else { continue }
            let source = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            result.append((String(cString: id), String(cString: name), source))
        }
        return result
    }

    func writeLinks(_ links: [Int: String]) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO links (stream, ch) VALUES (?, ?)", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for (stream, ch) in links {
            sqlite3_bind_int64(statement, 1, Int64(stream))
            sqlite3_bind_text(statement, 2, ch, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }
    }

    /// One stream's guide channel; nil: none.
    func setLink(stream: Int, key: String?) {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        let sql = key == nil ? "DELETE FROM links WHERE stream = ?" : "INSERT OR REPLACE INTO links (stream, ch) VALUES (?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(stream))
        if let key { sqlite3_bind_text(statement, 2, key, -1, SQLITE_TRANSIENT_DESTRUCTOR) }
        sqlite3_step(statement)
    }

    func writeChannels(_ channels: [(id: String, name: String, source: String)]) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO channels (id, name, source) VALUES (?, ?, ?)", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for channel in channels {
            sqlite3_bind_text(statement, 1, channel.id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_bind_text(statement, 2, channel.name, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_bind_text(statement, 3, channel.source, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }
    }

    func createIndex() {
        execute("CREATE INDEX IF NOT EXISTS programmes_ch_start ON programmes (ch, start);")
    }

    /// The programmes of these guide channels go (by the index).
    func deleteProgrammes(keys: Set<String>) {
        guard !keys.isEmpty else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM programmes WHERE ch = ?", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for key in keys {
            sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }
    }

    /// Guide channels (for choosing by hand) whose key matches go.
    func deleteChannels(where matches: (String) -> Bool) {
        let gone = Set(guideChannels().map(\.id).filter(matches))
        guard !gone.isEmpty else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM channels WHERE id = ?", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for id in gone {
            sqlite3_bind_text(statement, 1, id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }
    }

    /// Programmes per guide channel (from the index, off the main thread).
    func programmeCounts() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT ch, COUNT(*) FROM programmes GROUP BY ch", -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result: [String: Int] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) {
                result[String(cString: text)] = Int(sqlite3_column_int64(statement, 1))
            }
        }
        return result
    }

    func setMeta(_ key: String, _ value: String) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(statement, 2, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_step(statement)
    }

    func updatedAt() -> Date? {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT v FROM meta WHERE k = 'updated'", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0),
              let seconds = Double(String(cString: text)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Programme count written at import (a COUNT(*) over hundreds of
    /// thousands of rows would stall the main thread).
    /// After the import (fresh database, not on the main thread).
    func programmeCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM programmes", -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    func storedCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT v FROM meta WHERE k = 'count'", -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return 0 }
        return Int(String(cString: text)) ?? 0
    }

    func programmes(channel: String, from: Date, to: Date, limit: Int = 200) -> [XtreamProgram] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        let sql = "SELECT start, stop, title, descr FROM programmes WHERE ch = ? AND stop > ? AND start < ? ORDER BY start LIMIT \(max(1, limit))"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, channel.lowercased(), -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_int64(statement, 2, Int64(from.timeIntervalSince1970))
        sqlite3_bind_int64(statement, 3, Int64(to.timeIntervalSince1970))
        var result: [XtreamProgram] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let title = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            let descr = sqlite3_column_text(statement, 3).map { String(cString: $0) }
            result.append(XtreamProgram(
                title: title,
                description: descr,
                start: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 0))),
                end: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 1)))
            ))
        }
        return result
    }

    /// Every programme between two times (any channel), one by one: key,
    /// start, stop, title. For the calendar's On my TV (16d).
    func scan(from: Date, to: Date, _ each: (String, Date, Date, String) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        let sql = "SELECT ch, start, stop, title FROM programmes WHERE stop > ? AND start < ?"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(from.timeIntervalSince1970))
        sqlite3_bind_int64(statement, 2, Int64(to.timeIntervalSince1970))
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let channel = sqlite3_column_text(statement, 0), let title = sqlite3_column_text(statement, 3) else { continue }
            each(String(cString: channel),
                 Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 1))),
                 Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 2))),
                 String(cString: title))
        }
    }

    /// Prepared insert, reused for the whole import.
    final class Inserter {
        private var statement: OpaquePointer?
        private let db: OpaquePointer?

        init?(database: GuideDatabase) {
            db = database.db
            guard sqlite3_prepare_v2(db, "INSERT INTO programmes (ch, start, stop, title, descr) VALUES (?, ?, ?, ?, ?)", -1, &statement, nil) == SQLITE_OK else { return nil }
        }

        deinit { sqlite3_finalize(statement) }

        func insert(channel: String, start: Int64, stop: Int64, title: String, descr: String?) {
            sqlite3_bind_text(statement, 1, channel, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_bind_int64(statement, 2, start)
            sqlite3_bind_int64(statement, 3, stop)
            sqlite3_bind_text(statement, 4, title, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            if let descr { sqlite3_bind_text(statement, 5, descr, -1, SQLITE_TRANSIENT_DESTRUCTOR) } else { sqlite3_bind_null(statement, 5) }
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }
    }
}

/// `SQLITE_TRANSIENT` isn't imported into Swift.
private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - Download

/// Downloads to a temporary file with progress, so a huge XMLTV file never
/// sits in memory.
private final class GuideDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private let onProgress: @Sendable (Double?) -> Void
    private var lastReported = -1.0

    private init(onProgress: @escaping @Sendable (Double?) -> Void) {
        self.onProgress = onProgress
    }

    static func download(_ url: URL, onProgress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let delegate = GuideDownloader(onProgress: onProgress)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 30 * 60
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(XtreamClient.userAgent, forHTTPHeaderField: "User-Agent")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let fraction: Double? = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil
        let step = fraction ?? Double(totalBytesWritten / 5_000_000)
        guard step - lastReported >= 0.01 || fraction == nil && step != lastReported else { return }
        lastReported = step
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            continuation?.resume(throwing: XtreamError.badStatus(http.statusCode))
            continuation = nil
            return
        }
        // The file is deleted when this returns: move it somewhere we own.
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("xmltv-\(UUID().uuidString).xml")
        do {
            try FileManager.default.moveItem(at: location, to: target)
            continuation?.resume(returning: target)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        continuation = nil
    }
}

// MARK: - Unpacking

/// Guides often come as `.xml.gz`: unpacked to a file next to the download
/// in steps of 1 MB, so the whole guide never sits in memory.
enum GuideFiles {
    /// What a full read is made of: the guide files' bytes, the channels
    /// and the choices by hand. The same again: nothing to read again.
    static func content(files: [URL], channels: [LiveTVEPGChannelRef], overrides: [Int: String]) -> String? {
        var hasher = SHA256()
        for file in files {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var done = false
            while !done {
                if Task.isCancelled { return nil }
                autoreleasepool {
                    let chunk = handle.readData(ofLength: 1 << 20)
                    if chunk.isEmpty { done = true } else { hasher.update(data: chunk) }
                }
            }
            hasher.update(data: Data([0]))
        }
        var text = ""
        for channel in channels {
            text += "\(channel.streamID)\t\(channel.epgID ?? "")\t\(channel.name)\n"
        }
        for (stream, key) in overrides.sorted(by: { $0.key < $1.key }) { text += "\(stream)=\(key)\n" }
        hasher.update(data: Data(text.utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func unpacked(_ file: URL) throws -> URL {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let head = [UInt8](input.readData(ofLength: 64 * 1024))
        guard LiveTVEPGSourceRules.isGzip(head) else { return file }
        guard let start = LiveTVEPGSourceRules.gzipHeaderLength(head) else { throw GuideError.unreadable }
        try input.seek(toOffset: UInt64(start))

        let target = file.deletingPathExtension().appendingPathExtension("unpacked.xml")
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let output = try FileHandle(forWritingTo: target)
        var keep = false
        defer {
            try? output.close()
            if !keep { try? FileManager.default.removeItem(at: target) }
        }
        // Far above any real guide: a broken or hostile file can't fill the disk.
        let limit: UInt64 = 2 << 30
        var total: UInt64 = 0

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw GuideError.unreadable
        }
        defer { compression_stream_destroy(stream) }
        let size = 1 << 20
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }

        var finished = false
        var wrote = false
        var tooBig = false
        while !finished {
            if Task.isCancelled { throw CancellationError() }
            let chunk = input.readData(ofLength: size)
            let last = chunk.isEmpty
            var failed = false
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(buffer)
                stream.pointee.src_size = raw.count
                while true {
                    stream.pointee.dst_ptr = buffer
                    stream.pointee.dst_size = size
                    let flags = last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let status = compression_stream_process(stream, flags)
                    let produced = size - stream.pointee.dst_size
                    if produced > 0 {
                        total += UInt64(produced)
                        if total > limit { failed = true; tooBig = true; return }
                        output.write(Data(bytes: buffer, count: produced))
                        wrote = true
                    }
                    if status == COMPRESSION_STATUS_END { finished = true; return }
                    if status != COMPRESSION_STATUS_OK { failed = true; return }
                    // All taken in and room left: on to the next chunk.
                    if stream.pointee.src_size == 0 && stream.pointee.dst_size > 0 { return }
                }
            }
            // A cut-off file: what came so far is read (the parser stops at the cut).
            if failed || last { break }
        }
        guard wrote, !tooBig else { throw GuideError.unreadable }
        keep = true
        try? FileManager.default.removeItem(at: file)
        return target
    }
}

// MARK: - Import

/// Streams the XMLTV files into a fresh database next to the live one, then
/// swaps it in.
private enum GuideImporter {
    /// No guide brought anything (each one's reason by source id).
    enum Failed: Error {
        case feeds([String: String])

        var message: String {
            switch self {
            case .feeds(let all):
                return all[""] ?? all.values.first
                    ?? GuideError.noMatchingChannels.localizedDescription
            }
        }
    }

    static func importXMLTV(
        files: [(feed: LiveTVGuideFeed, file: URL)],
        into target: URL,
        channels: [LiveTVEPGChannelRef],
        overrides: [Int: String],
        failures: [String: String],
        fingerprint: String,
        version: String,
        content: String? = nil,
        onProgress: @escaping @Sendable (Int) -> Void
    ) throws -> Int {
        let staging = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".new")
        try? FileManager.default.removeItem(at: staging)
        guard let database = GuideDatabase(url: staging, readOnly: false) else {
            throw GuideError.storage
        }
        // The table must exist before the insert statement can be prepared.
        database.createSchema()
        guard let inserter = GuideDatabase.Inserter(database: database) else {
            throw GuideError.storage
        }

        let now = Date().timeIntervalSince1970
        let state = GuideImportState(picker: LiveTVEPGMatch.Picker(channels: channels, overrides: overrides))
        var errors = failures
        database.execute("BEGIN")
        for (index, item) in files.enumerated() {
            guard let stream = InputStream(url: item.file) else {
                errors[item.feed.sourceID.lowercased()] = GuideError.unreadable.localizedDescription
                continue
            }
            let before = state.count
            let delegate = XMLTVParserDelegate(
                state: state, feed: item.feed, guide: index,
                from: Int64(now - LiveTVGuide.pastWindow),
                to: Int64(now + LiveTVGuide.futureWindow)
            ) { programme in
                inserter.insert(channel: programme.channel, start: programme.start, stop: programme.stop,
                                title: programme.title, descr: programme.descr)
            } onCount: { count in
                if count % 5000 == 0 {
                    database.execute("COMMIT; BEGIN")
                    onProgress(count)
                }
            }
            let parser = XMLParser(stream: stream)
            parser.delegate = delegate
            parser.shouldResolveExternalEntities = false
            let ok = parser.parse()
            if Task.isCancelled {
                database.execute("COMMIT")
                throw CancellationError()
            }
            if state.count == before {
                // Typically an HTML error page or an empty answer instead of XMLTV.
                let error: GuideError = delegate.sawProgrammes ? .noMatchingChannels : (ok ? .empty : .notXMLTV)
                errors[item.feed.sourceID.lowercased()] = error.localizedDescription
            }
        }
        database.execute("COMMIT")
        guard state.count > 0 else { throw Failed.feeds(errors) }

        // Which guide channel each stream reads; programmes of guide channels
        // kept as candidates but not picked go again.
        let links = state.picker.links(stats: state.stats, now: Int64(now))
        database.execute("BEGIN")
        database.writeLinks(links)
        database.writeChannels(state.guideChannels)
        database.execute("DELETE FROM programmes WHERE ch NOT IN (SELECT ch FROM links)")
        database.execute("COMMIT")
        database.createIndex()
        let count = database.programmeCount()
        guard count > 0 else { throw Failed.feeds(errors) }

        // How each guide did, for Settings → Live TV.
        var results: [String: LiveTVGuide.FeedResult] = [:]
        for item in files { results[item.feed.sourceID.lowercased()] = LiveTVGuide.FeedResult() }
        for key in Set(links.values) {
            let source = (state.sourceOf[key] ?? "").lowercased()
            results[source, default: LiveTVGuide.FeedResult()].channels += 1
            results[source, default: LiveTVGuide.FeedResult()].programmes += state.stats[key]?.count ?? 0
        }
        for (source, message) in errors where (results[source]?.channels ?? 0) == 0 {
            results[source] = LiveTVGuide.FeedResult(error: message)
        }
        if let data = try? JSONEncoder().encode(results), let text = String(data: data, encoding: .utf8) {
            database.setMeta("results", text)
        }
        database.setMeta("updated", String(Date().timeIntervalSince1970))
        database.setMeta("count", String(count))
        database.setMeta("sources", fingerprint)
        database.setMeta("version", version)
        database.setMeta("imported", String(Date().timeIntervalSince1970))
        if let content { database.setMeta("content", content) }

        // Swap: the reader opens the file again after the refresh.
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)
        return count
    }
}

extension GuideImporter {
    /// Nothing new in the guides: only programmes out of the window go.
    static func keepFresh(_ target: URL) -> Int? {
        guard let database = GuideDatabase(url: target, readOnly: false) else { return nil }
        let cutoff = Int64(Date().timeIntervalSince1970 - LiveTVGuide.pastWindow)
        database.execute("DELETE FROM programmes WHERE stop < \(cutoff)")
        let count = database.programmeCount()
        database.setMeta("count", String(count))
        database.setMeta("updated", String(Date().timeIntervalSince1970))
        return count
    }

    /// Sources' own guides came or went (`LiveTVGuide.updateSources`):
    /// in the stored guide, the links and programmes of guides gone and of
    /// channels gone are dropped; `affected` channels are matched again
    /// from `files` (programmes already stored aren't stored twice).
    static func update(
        files: [(feed: LiveTVGuideFeed, file: URL, guide: Int)],
        into target: URL,
        channels: [LiveTVEPGChannelRef],
        affected: [LiveTVEPGChannelRef],
        overrides: [Int: String],
        change: (removed: Set<String>, added: Set<String>),
        feeds: [String],
        failures: [String: String],
        fingerprint: String,
        version: String,
        onProgress: @escaping @Sendable (Int) -> Void
    ) throws -> Int {
        guard let database = GuideDatabase(url: target, readOnly: false) else { throw GuideError.storage }
        // Stopped or failed half way: read in full the next time.
        database.setMeta("version", "updating")
        let present = Set(channels.map(\.streamID))
        let again = Set(affected.map(\.streamID))
        func gone(_ key: String) -> Bool { change.removed.contains(LiveTVEPGSourceRules.sourceID(ofKey: key)) }
        let old = database.links()
        var links = old.filter { present.contains($0.key) && !again.contains($0.key) && !gone($0.value) }
        let stored = Set(links.values)
        database.execute("BEGIN")
        database.deleteProgrammes(keys: Set(old.values).subtracting(stored))
        database.deleteChannels(where: gone)
        database.execute("COMMIT")

        var errors = failures
        if !affected.isEmpty, !files.isEmpty {
            guard let inserter = GuideDatabase.Inserter(database: database) else { throw GuideError.storage }
            let now = Date().timeIntervalSince1970
            let state = GuideImportState(picker: LiveTVEPGMatch.Picker(channels: affected, overrides: overrides))
            final class Keys { var inserted = Set<String>() }
            let keys = Keys()
            database.execute("BEGIN")
            for item in files {
                guard let stream = InputStream(url: item.file) else {
                    errors[item.feed.sourceID.lowercased()] = GuideError.unreadable.localizedDescription
                    continue
                }
                let before = state.count
                let delegate = XMLTVParserDelegate(
                    state: state, feed: item.feed, guide: item.guide,
                    from: Int64(now - LiveTVGuide.pastWindow),
                    to: Int64(now + LiveTVGuide.futureWindow)
                ) { programme in
                    // Already stored for a channel that keeps it.
                    guard !stored.contains(programme.channel) else { return }
                    keys.inserted.insert(programme.channel)
                    inserter.insert(channel: programme.channel, start: programme.start, stop: programme.stop,
                                    title: programme.title, descr: programme.descr)
                } onCount: { count in
                    if count % 5000 == 0 {
                        database.execute("COMMIT; BEGIN")
                        onProgress(count)
                    }
                }
                let parser = XMLParser(stream: stream)
                parser.delegate = delegate
                parser.shouldResolveExternalEntities = false
                let ok = parser.parse()
                if Task.isCancelled {
                    database.execute("COMMIT")
                    database.deleteProgrammes(keys: keys.inserted)
                    throw CancellationError()
                }
                let id = item.feed.sourceID.lowercased()
                if state.count == before, change.added.contains(id) {
                    let error: GuideError = delegate.sawProgrammes ? .noMatchingChannels : (ok ? .empty : .notXMLTV)
                    errors[id] = error.localizedDescription
                }
            }
            database.execute("COMMIT")
            let picked = state.picker.links(stats: state.stats, now: Int64(now))
            links.merge(picked) { _, new in new }
            database.execute("BEGIN")
            database.deleteProgrammes(keys: keys.inserted.subtracting(picked.values))
            database.writeChannels(state.guideChannels)
            database.execute("COMMIT")
        }
        database.execute("BEGIN")
        database.execute("DELETE FROM links")
        database.writeLinks(links)
        database.execute("COMMIT")

        // How each guide does now, for Settings → Live TV.
        let counts = database.programmeCounts()
        let previous = database.meta("results")
            .flatMap { try? JSONDecoder().decode([String: LiveTVGuide.FeedResult].self, from: Data($0.utf8)) } ?? [:]
        var results: [String: LiveTVGuide.FeedResult] = [:]
        for id in feeds { results[id] = LiveTVGuide.FeedResult() }
        for key in Set(links.values) {
            let source = LiveTVEPGSourceRules.sourceID(ofKey: key)
            guard results[source] != nil else { continue }
            results[source]?.channels += 1
            results[source]?.programmes += counts[key] ?? 0
        }
        for (source, message) in errors where (results[source]?.channels ?? 0) == 0 {
            results[source] = LiveTVGuide.FeedResult(error: message)
        }
        // A guide not read now keeps what went wrong last time.
        for (source, result) in previous where result.error != nil && !change.added.contains(source)
            && results[source]?.channels == 0 && results[source]?.error == nil {
            results[source] = result
        }
        if let data = try? JSONEncoder().encode(results), let text = String(data: data, encoding: .utf8) {
            database.setMeta("results", text)
        }
        let count = counts.values.reduce(0, +)
        database.setMeta("count", String(count))
        database.setMeta("sources", fingerprint)
        // Other channels than at the full read: the next one reads again.
        database.execute("DELETE FROM meta WHERE k = 'content'")
        database.setMeta("version", version)
        return count
    }
}

/// What the import gathers over all guide files.
private final class GuideImportState {
    var picker: LiveTVEPGMatch.Picker
    /// Guide channel key → its listings kept.
    var stats: [String: LiveTVEPGMatch.ChannelStat] = [:]
    /// Guide channel key → source id ("" = the provider's).
    var sourceOf: [String: String] = [:]
    /// Every guide channel (key, first name, guide name), for choosing by hand.
    var guideChannels: [(id: String, name: String, source: String)] = []
    var count = 0

    init(picker: LiveTVEPGMatch.Picker) {
        self.picker = picker
    }
}

/// SAX handler for `<programme start stop channel><title/><desc/></programme>`,
/// one per guide file.
/// One guide channel's programmes from a guide file (Assign EPG).
private final class OneChannelParser: NSObject, XMLParserDelegate {
    private let id: String
    private let shift: Int64
    private let from: Int64
    private let to: Int64
    private(set) var programmes: [(start: Int64, stop: Int64, title: String, descr: String?)] = []
    private var current: (start: Int64, stop: Int64)?
    private var element: String?
    private var title = ""
    private var descr = ""

    init(id: String, shift: Int64, from: Int64, to: Int64) {
        self.id = id
        self.shift = shift
        self.from = from
        self.to = to
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        switch elementName {
        case "programme":
            guard attributes["channel"]?.trimmingCharacters(in: .whitespaces).lowercased() == id,
                  let start = attributes["start"].flatMap(XMLTVParserDelegate.parseTime).map({ $0 + shift }),
                  let stop = attributes["stop"].flatMap(XMLTVParserDelegate.parseTime).map({ $0 + shift }),
                  stop > from, start < to, stop > start else {
                current = nil
                return
            }
            current = (start, stop)
            title = ""
            descr = ""
        case "title", "desc":
            element = current == nil ? nil : elementName
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch element {
        case "title": if title.count < 300 { title += string }
        case "desc": if descr.count < 2000 { descr += string }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "title", "desc":
            element = nil
        case "programme":
            if let current {
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanDescr = descr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanTitle.isEmpty {
                    programmes.append((current.start, current.stop, cleanTitle, cleanDescr.isEmpty ? nil : cleanDescr))
                }
            }
            current = nil
        default:
            break
        }
    }
}

private final class XMLTVParserDelegate: NSObject, XMLParserDelegate {
    struct Programme {
        let channel: String
        let start: Int64
        let stop: Int64
        let title: String
        let descr: String?
    }

    private let state: GuideImportState
    private let feed: LiveTVGuideFeed
    private let guide: Int
    private let shift: Int64
    private let from: Int64
    private let to: Int64
    private let onProgramme: (Programme) -> Void
    private let onCount: (Int) -> Void
    /// Any <programme> at all, matched or not (tells "no guide" from "no
    /// matching channels").
    private(set) var sawProgrammes = false
    /// The names of each `<channel>` (they come before the programmes).
    private var displayNames: [String: [String]] = [:]
    /// Per guide channel id: worth keeping? Decided at its first programme.
    private var decided: [String: Bool] = [:]
    private var channelID: String?
    private var channelNames: [String] = []
    private var displayName: String?

    private var current: (channel: String, start: Int64, stop: Int64)?
    private var title = ""
    private var descr = ""
    private var element: String?

    init(state: GuideImportState, feed: LiveTVGuideFeed, guide: Int, from: Int64, to: Int64,
         onProgramme: @escaping (Programme) -> Void, onCount: @escaping (Int) -> Void) {
        self.state = state
        self.feed = feed
        self.guide = guide
        self.shift = Int64(feed.shiftMinutes) * 60
        self.from = from
        self.to = to
        self.onProgramme = onProgramme
        self.onCount = onCount
    }

    private func key(_ id: String) -> String {
        LiveTVEPGSourceRules.key(sourceID: feed.sourceID, guideID: id)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if Task.isCancelled { parser.abortParsing(); return }
        switch elementName {
        case "channel":
            channelID = attributes["id"]?.trimmingCharacters(in: .whitespaces).lowercased()
            channelNames = []
        case "display-name":
            displayName = channelID == nil ? nil : ""
        case "programme":
            sawProgrammes = true
            // Guide ids are matched without regard to case (as on Android);
            // the guide's time shift moves its listings.
            guard let id = attributes["channel"]?.trimmingCharacters(in: .whitespaces).lowercased(),
                  wanted(id),
                  let start = attributes["start"].flatMap(Self.parseTime).map({ $0 + shift }),
                  let stop = attributes["stop"].flatMap(Self.parseTime).map({ $0 + shift }),
                  stop > from, start < to, stop > start else {
                current = nil
                return
            }
            current = (key(id), start, stop)
            title = ""
            descr = ""
        case "title", "desc":
            element = current == nil ? nil : elementName
        default:
            break
        }
    }

    /// Asked once per guide channel, at its first programme.
    private func wanted(_ id: String) -> Bool {
        if let known = decided[id] { return known }
        let names = displayNames[id] ?? []
        if displayNames[id] == nil {
            // A guide without a <channel> list: only the id to go by.
            addChannel(id, name: id)
        }
        let keep = state.picker.saw(key: key(id), id: id, names: names, guide: guide, slot: feed.slot)
        decided[id] = keep
        return keep
    }

    private func addChannel(_ id: String, name: String) {
        let key = key(id)
        state.guideChannels.append((key, name, feed.name))
        state.sourceOf[key] = feed.sourceID
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if displayName != nil, displayName!.count < 200 { displayName! += string; return }
        switch element {
        case "title": if title.count < 300 { title += string }
        case "desc": if descr.count < 2000 { descr += string }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "display-name":
            if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                channelNames.append(name)
            }
            displayName = nil
        case "channel":
            if let channelID, displayNames[channelID] == nil {
                displayNames[channelID] = channelNames
                addChannel(channelID, name: channelNames.first ?? channelID)
            }
            channelID = nil
        case "title", "desc":
            element = nil
        case "programme":
            if let current {
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanTitle.isEmpty {
                    state.stats[current.channel, default: LiveTVEPGMatch.ChannelStat()]
                        .add(stop: current.stop, placeholder: LiveTVEPGMatch.isPlaceholder(cleanTitle))
                    let cleanDescr = descr.trimmingCharacters(in: .whitespacesAndNewlines)
                    onProgramme(Programme(channel: current.channel, start: current.start, stop: current.stop,
                                          title: cleanTitle, descr: cleanDescr.isEmpty ? nil : cleanDescr))
                    state.count += 1
                    onCount(state.count)
                }
            }
            current = nil
        default:
            break
        }
    }

    /// XMLTV time: "20261109201500 +0100" (offset optional).
    static func parseTime(_ value: String) -> Int64? {
        let parts = value.split(separator: " ")
        guard let stamp = parts.first, stamp.count >= 14 else { return nil }
        let digits = Array(stamp.prefix(14))
        func number(_ range: Range<Int>) -> Int? { Int(String(digits[range])) }
        guard let year = number(0..<4), let month = number(4..<6), let day = number(6..<8),
              let hour = number(8..<10), let minute = number(10..<12), let second = number(12..<14) else { return nil }
        var offset = 0
        if parts.count > 1 {
            let zone = parts[1]
            if zone.count == 5, let sign = zone.first, sign == "+" || sign == "-",
               let hh = Int(zone.dropFirst().prefix(2)), let mm = Int(zone.suffix(2)) {
                offset = (hh * 3600 + mm * 60) * (sign == "-" ? -1 : 1)
            }
        }
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second
        components.timeZone = TimeZone(secondsFromGMT: 0)
        guard let date = Calendar(identifier: .gregorian).date(from: components) else { return nil }
        return Int64(date.timeIntervalSince1970) - Int64(offset)
    }
}
