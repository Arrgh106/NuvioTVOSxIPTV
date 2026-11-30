import SwiftUI
import UIKit

/// Live TV's own player (LIVE_TV_DESIGN.md, step 3), as on Android: one
/// player for the preview window and full screen. OK on a channel plays it
/// small in the info panel; OK on the channel already playing makes the same
/// picture full screen. Same stream, no reconnect: accounts with a single
/// connection can't run a preview and a full-screen player side by side.
///
/// Built on the app's playback session (AetherEngine for HLS / live, MPV as
/// fallback), with its own engines, separate from the film player.
@MainActor
final class LiveTVPlayer: ObservableObject {
    /// One for the app: the preview lives in the Live TV tab, full screen
    /// over the whole app (like the film player), both show this one.
    static let shared = LiveTVPlayer()

    enum Status: Equatable {
        case idle
        case loading
        case playing
        case failed(String)
    }

    let session = PlaybackSessionCoordinator()
    /// The guide over the full-screen picture (step 4b).
    let overlay = LiveTVOverlayModel()
    @Published private(set) var channel: XtreamLiveChannel?
    @Published private(set) var status: Status = .idle
    /// Where the preview window is on screen (nil: not on screen).
    @Published var previewFrame: CGRect?
    /// Something of Live TV's lies over the preview window (the quick menu):
    /// the picture, drawn over the whole app, would cover it.
    @Published var previewCovered = false
    @Published var isFullscreen = false {
        didSet {
            if !isFullscreen {
                hideBar()
                overlay.close()
                if oldValue {
                    // Ended another way than Menu (an error, Multiview):
                    // Live TV's own from now on.
                    LiveTVWatch.shared.forgetBack()
                    LiveTVFocusLinks.guideWillReturn?()
                    // Without a preview window nothing would show the
                    // picture: back in the guide, playback ends.
                    if !LiveTVSettings.shared.previewActive {
                        Task { @MainActor [weak self] in
                            guard let self, !self.isFullscreen else { return }
                            self.stop()
                        }
                    }
                }
            }
            if LiveTVFullscreenState.shared.isActive != isFullscreen {
                LiveTVFullscreenState.shared.isActive = isFullscreen
            }
        }
    }

    // MARK: Info bar (step 4)

    enum Bar: Equatable {
        case hidden
        /// Channel and what's on (after switching channels, Right).
        case compact
        /// OK: also the channel row.
        case expanded
    }

    @Published private(set) var bar: Bar = .hidden
    /// The playing channel's programmes (stored guide, else now/next).
    @Published private(set) var programmes: [XtreamProgram] = []
    /// The channel row: recently watched, the playing one first.
    @Published private(set) var rowChannels: [XtreamLiveChannel] = []
    @Published private(set) var rowIndex = 0

    /// Set by Live TV: recently watched channels, and starting a channel
    /// from the row (it knows the store and the zapping list).
    var recentChannels: () -> [XtreamLiveChannel] = { [] }
    var startChannel: (XtreamLiveChannel) -> Void = { _ in }
    /// Set by Live TV: plays a show of a channel again (it knows the links).
    var startReplay: (XtreamLiveChannel, XtreamProgram) -> Void = { _, _ in }
    private var barTimer: Timer?
    private var programmesTask: Task<Void, Never>?

    private var watch: Timer?
    private var loadStarted = Date.distantPast
    private var triedFallback = false

    /// A show played again (catch-up, step 6); nil: live.
    @Published private(set) var replay: XtreamProgram?
    /// The replay links not tried yet (panels differ, see LiveTVCatchup).
    private var replayLinks: [URL] = []
    private var replayHeaders: [String: String] = [:]
    /// What each replay link got, for the message when none plays: the
    /// form of the link (no login or server) and the answer.
    private var replayLog: [String] = []
    private var replayZone = ""
    private var currentURL: URL?
    /// Every replay link of this show, for asking the server what it sends.
    private var replayAll: [URL] = []
    private var probeTask: Task<Void, Never>?
    /// A replay link being followed to where the panel sends it.
    private var resolving: Task<Void, Never>?
    /// The replay link playing (1-based) of how many, shown while it loads.
    @Published private(set) var replayAttempt: (index: Int, of: Int) = (0, 0)
    /// A replay's first picture: make sure it plays (a Play/Pause press
    /// during the switch could leave it paused).
    private var playOnFirstFrame = false
    /// A replay paused, Play/Pause again: continue it, or back to live?
    @Published private(set) var resumeChoice = false

    /// Starts `channel` (or switches to it). The picture stays where it is:
    /// in the preview window or full screen.
    func play(_ channel: XtreamLiveChannel, item: LiveTVStore.PlaybackItem) {
        resumeChoice = false
        replay = nil
        replayLinks = []
        start(channel, url: item.url, headers: item.headers, live: true)
    }

    /// Plays a past show of `channel` from its start, trying the links in turn.
    func playCatchup(
        _ channel: XtreamLiveChannel, programme: XtreamProgram, urls: [URL], headers: [String: String], zone: String = ""
    ) {
        guard let first = urls.first else { return }
        replayLog = []
        replayZone = zone
        replayAll = urls
        probeTask?.cancel()
        resumeChoice = false
        replay = programme
        replayLinks = Array(urls.dropFirst())
        replayHeaders = headers
        replayAttempt = (1, urls.count)
        playOnFirstFrame = true
        start(channel, url: first, headers: headers, live: false)
    }

    private func start(_ channel: XtreamLiveChannel, url: URL, headers: [String: String], live: Bool) {
        self.channel = channel
        currentURL = url
        status = .loading
        loadStarted = Date()
        loadProgrammes(for: channel)
        triedFallback = !live
        resolving?.cancel()
        resolving = nil
        // Stalker (step 13e): the portal gives the link to play now.
        if url.scheme == LiveTVStalker.scheme,
           let source = LiveTVSourceStore.shared.source(slot: LiveTVSourceIDs.slot(ofChannel: channel.streamID)) {
            resolving = Task { [weak self] in
                do {
                    let (target, portalHeaders) = try await LiveTVStalker.resolve(url, sourceID: source.id)
                    guard !Task.isCancelled, let self, self.currentURL == url else { return }
                    self.resolving = nil
                    self.loadStarted = Date()
                    self.load(channel, url: target, headers: portalHeaders, live: live)
                } catch is CancellationError {
                } catch {
                    guard !Task.isCancelled, let self, self.currentURL == url else { return }
                    self.resolving = nil
                    self.status = .failed(error.localizedDescription)
                }
            }
            startWatching()
            return
        }
        guard live else {
            // Replays: many panels send them on to another server; the
            // player got lost there (no picture, "unrecognized file
            // format"), so the link it plays is the one at the end.
            resolving = Task { [weak self] in
                let target = await Self.finalURL(url, headers: headers)
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.resolving = nil
                self.loadStarted = Date()
                self.load(channel, url: target, headers: headers, live: false)
            }
            startWatching()
            return
        }
        load(channel, url: url, headers: headers, live: true)
    }

    /// Where a link ends up after the panel's redirects (a byte asked for,
    /// at most 8 s); the link itself when that doesn't answer.
    static func finalURL(_ url: URL, headers: [String: String]) async -> URL {
        var request = URLRequest(url: url, timeoutInterval: 8)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let answer = try? await URLSession.shared.data(for: request),
              let http = answer.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let final = http.url else { return url }
        return final
    }

    private func load(_ channel: XtreamLiveChannel, url: URL, headers: [String: String], live: Bool) {
        var request = PlaybackLoadRequest(
            videoURL: url,
            httpHeaders: headers,
            // A preview must not switch the TV's display mode.
            matchContentEnabled: false,
            cacheProfile: .fromSettings(ProfileSettings.current.string(forKey: SettingsKey.networkCache)),
            isLiveStream: live,
            streamName: channel.name,
            filename: channel.name,
            nowPlayingTitle: replay?.title ?? channel.name,
            nowPlayingSubtitle: replay == nil ? nil : channel.name
        )
        // Time-shift (step 14): the engine keeps the channel for a while,
        // from the same connection.
        let settings = LiveTVSettings.shared
        if live, settings.timeshift { request.liveDVRWindowSeconds = Double(settings.timeshiftMinutes * 60) }
        behindLive = 0
        session.load(request)
        PlaybackWakeLock.acquire(ownerID: session.wakeLockOwnerID)
        startWatching()
    }

    /// No link played: the report, then what the server sends for the
    /// first HLS and TS link, asked directly.
    private func failReplay(_ report: String) {
        status = .failed(report)
        let links = [replayAll.first { $0.pathExtension == "m3u8" }, replayAll.first { $0.pathExtension == "ts" }].compactMap { $0 }
        let headers = replayHeaders
        let shown = replay
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            var lines: [String] = []
            for link in links {
                let answer = await Self.probe(link, headers: headers)
                lines.append(L10n.string("livetv_catchup_server_sends", fallback: "Server sends for ") + "." + link.pathExtension + ": " + answer)
            }
            guard !Task.isCancelled, let self, self.replay == shown, case .failed = self.status, !lines.isEmpty else { return }
            self.status = .failed(report + "\n" + lines.joined(separator: "\n"))
        }
    }

    /// The first bytes of a link: status, type, size, and the start of a
    /// text answer with the login blanked out.
    static func probe(_ url: URL, headers: [String: String]) async -> String {
        var request = URLRequest(url: url, timeoutInterval: 10)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return "no HTTP answer" }
            var parts = ["HTTP \(http.statusCode)"]
            if let type = http.value(forHTTPHeaderField: "Content-Type"), !type.isEmpty { parts.append(type) }
            parts.append("\(data.count) bytes")
            if let final = http.url, final.host != url.host || final.path != url.path {
                parts.append("redirected" + (final.host != url.host ? " to another server" : ""))
            }
            if data.first == 0x47 {
                parts.append("TS data")
            } else if !data.isEmpty, var text = String(data: data.prefix(160), encoding: .utf8) {
                // The login out of what's shown (it's in the timeshift path).
                let path = url.path.split(separator: "/").map(String.init)
                if let index = path.firstIndex(of: "timeshift"), path.count > index + 2 {
                    for secret in [path[index + 1], path[index + 2]] where secret.count > 1 {
                        text = text.replacingOccurrences(of: secret, with: "\u{2022}\u{2022}\u{2022}")
                    }
                }
                let line = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                parts.append("\u{201C}" + String(line.prefix(90)) + "\u{201D}")
            }
            return parts.joined(separator: " \u{00B7} ")
        } catch {
            return error.localizedDescription
        }
    }

    private func noteReplay(_ answer: String) {
        guard let currentURL else { return }
        replayLog.append("\(replayAttempt.index). \(Self.form(of: currentURL)): \(answer)")
    }

    /// Every link tried and what it got, with the time zone the start was
    /// written in: what's needed to find out why a provider refuses.
    private func replayReport(_ last: String) -> String {
        var lines = [L10n.string("livetv_catchup_failed", fallback: "This show can't be played again.")]
        if !replayZone.isEmpty {
            lines.append(L10n.string("livetv_catchup_zone", fallback: "Start written in: ") + replayZone)
        }
        lines += replayLog.isEmpty ? [last] : replayLog
        return lines.joined(separator: "\n")
    }

    /// A replay link without login or server: "120 min from
    /// 2026-11-14:21-05 .m3u8", or "timeshift.php 2026-11-14:21-05".
    static func form(of url: URL) -> String {
        let parts = url.path.split(separator: "/").map(String.init)
        if let index = parts.firstIndex(of: "timeshift"), parts.count >= index + 6 {
            let minutes = parts[index + 3]
            let stamp = parts[index + 4]
            let ext = (parts[index + 5] as NSString).pathExtension
            return "\(minutes) min from \(stamp) .\(ext)"
        }
        if url.path.hasSuffix("timeshift.php") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let start = items.first { $0.name == "start" }?.value ?? ""
            let duration = items.first { $0.name == "duration" }?.value ?? ""
            return "timeshift.php \(duration) min from \(start)"
        }
        return url.pathExtension.isEmpty ? "link" : "." + url.pathExtension
    }

    /// The next replay link, when the one playing failed.
    private func tryNextReplayLink() -> Bool {
        guard let channel, replay != nil, !replayLinks.isEmpty else { return false }
        let next = replayLinks.removeFirst()
        replayAttempt = (replayAttempt.index + 1, replayAttempt.of)
        start(channel, url: next, headers: replayHeaders, live: false)
        return true
    }

    // MARK: Replay controls

    var isPaused: Bool { !session.activeEngine.isPlayerPlaying }

    // MARK: Time-shift (step 14)

    /// Seconds behind live on a live channel (paused or rewound); 0 at live.
    @Published private(set) var behindLive: Double = 0

    /// Live, and kept far enough back to rewind (or already behind).
    var isTimeShifted: Bool { replay == nil && behindLive >= 3 }

    /// What the engine keeps of the channel playing: how far back it can
    /// go and where it is. nil without time-shift (or on the MPV fallback).
    private var liveWindow: (range: ClosedRange<Double>, now: Double)? {
        guard replay == nil, LiveTVSettings.shared.timeshift,
              session.activeBackend == .aether, let controller = session.aetherController,
              let range = controller.liveRewindRange else { return nil }
        return (range, controller.liveTime)
    }

    /// Twice a second while something plays: cheap reads.
    private func updateBehindLive() {
        let behind = liveWindow.map { max(0, $0.range.upperBound - $0.now) } ?? 0
        // Whole seconds only: every publish redraws the bar.
        if abs(behind - behindLive) >= 1 || (behind == 0) != (behindLive == 0) { behindLive = behind.rounded() }
    }

    /// Play/Pause pauses and plays on. Live that's all; a replay paused
    /// asks: continue it, or back to the live feed?
    func togglePause() {
        // The choice open: Play/Pause continues.
        if resumeChoice {
            resumeReplay()
            return
        }
        let engine = session.activeEngine
        if engine.isPlayerPlaying {
            engine.pausePlayback()
        } else if replay != nil || isTimeShifted {
            // Behind live (a replay, or a channel paused or rewound):
            // continue, or back to live?
            resumeChoice = true
            return
        } else {
            engine.playPlayback()
        }
        showBar(.compact)
    }

    /// The choice: the replay goes on where it paused.
    func resumeReplay() {
        resumeChoice = false
        session.activeEngine.playPlayback()
        showBar(.compact)
    }

    /// The choice: the channel's live feed (time-shifted: the same
    /// stream at its live edge, nothing loaded again).
    func backToLive() {
        resumeChoice = false
        guard let channel else { return }
        if replay == nil, let controller = session.aetherController, session.activeBackend == .aether {
            controller.goLive()
            behindLive = 0
        } else {
            startChannel(channel)
        }
        showBar(.compact)
    }

    /// The choice closed with Menu: stays paused.
    func dismissResumeChoice() {
        resumeChoice = false
    }

    /// Left / Right in a replay (or behind live): back 10 s, on 30 s.
    func skip(by seconds: Double) {
        if replay == nil {
            // Time-shift: within what's kept; on past live is live.
            guard let window = liveWindow, let controller = session.aetherController else { return }
            let target = window.now + seconds
            if target >= window.range.upperBound - 3 {
                controller.goLive()
                behindLive = 0
            } else {
                controller.seekLive(to: max(window.range.lowerBound, target))
                behindLive = max(0, window.range.upperBound - target).rounded()
            }
            showBar(.compact)
            return
        }
        let engine = session.activeEngine
        let duration = engine.durationMs
        var target = engine.positionMs + Int64(seconds * 1000)
        target = max(0, duration > 0 ? min(target, duration - 1000) : target)
        engine.seekToMs(target)
        showBar(.compact)
    }

    /// Ends playback and frees the provider connection.
    func stop() {
        watch?.invalidate()
        watch = nil
        session.stopAll()
        PlaybackWakeLock.release(ownerID: session.wakeLockOwnerID)
        programmesTask?.cancel()
        channel = nil
        replay = nil
        replayLinks = []
        resumeChoice = false
        programmes = []
        status = .idle
        isFullscreen = false
    }

    /// Up / Down while full screen: the next channel of the group it was
    /// started from (Android and the film player do the same).
    func zap(by delta: Int) {
        // "Reverse channel up/down" (as on Android).
        let step = LiveTVSettings.shared.reverseZap ? -delta : delta
        guard let next = LiveTVZapper.shared.step(by: step) else { return }
        startChannel(next.channel)
        if LiveTVSettings.shared.infoBarOnZap { showBar(.compact) }
    }

    func showBar(_ kind: Bar) {
        if kind == .expanded {
            rowChannels = Array(recentChannels().prefix(20))
            rowIndex = rowChannels.firstIndex { $0.streamID == channel?.streamID } ?? 0
        }
        withAnimation(.easeOut(duration: 0.2)) { bar = kind }
        restartBarTimer()
    }

    func hideBar() {
        barTimer?.invalidate()
        barTimer = nil
        guard bar != .hidden else { return }
        withAnimation(.easeIn(duration: 0.2)) { bar = .hidden }
    }

    /// Left / Right in the channel row.
    func moveInRow(by delta: Int) {
        guard !rowChannels.isEmpty else { return }
        rowIndex = min(max(0, rowIndex + delta), rowChannels.count - 1)
        restartBarTimer()
    }

    /// OK in the channel row: that channel.
    func playRowSelection() {
        guard rowChannels.indices.contains(rowIndex) else { return }
        let target = rowChannels[rowIndex]
        // The channel replaying a show: live again.
        if target.streamID != channel?.streamID || replay != nil { startChannel(target) }
        showBar(.compact)
    }

    /// The bar goes after a while (longer with the channel row open).
    private func restartBarTimer() {
        barTimer?.invalidate()
        barTimer = Timer.scheduledTimer(withTimeInterval: bar == .expanded ? 10 : 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideBar() }
        }
    }

    private func loadProgrammes(for channel: XtreamLiveChannel) {
        programmesTask?.cancel()
        programmes = LiveTVGuideRows.shared.cached(channel) ?? []
        programmesTask = Task { [weak self] in
            let list = await LiveTVGuideRows.shared.programmes(for: channel)
            guard !Task.isCancelled, let self, self.channel?.streamID == channel.streamID else { return }
            self.programmes = list
        }
    }

    /// Loading, first picture, errors. A few cheap property reads twice a
    /// second, only while something plays.
    private func startWatching() {
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        guard channel != nil else { return }
        if replay == nil, status == .playing { updateBehindLive() }
        // Still following a replay link: the last answer isn't this one's.
        if resolving != nil { return }
        // A replay given up on: written once, not again every tick.
        if replay != nil, case .failed = status { return }
        let engine = session.activeEngine
        let error = session.lastLoadError ?? engine.currentErrorMessage
        if engine.hasFirstFrameReadyForDisplay {
            if status != .playing { status = .playing }
            if playOnFirstFrame {
                playOnFirstFrame = false
                if replay != nil, !engine.isPlayerPlaying { engine.playPlayback() }
            }
            return
        }
        if !error.isEmpty {
            // A replay link the panel refused: the next form.
            if replay != nil {
                noteReplay(error)
                if tryNextReplayLink() { return }
                failReplay(replayReport(error))
                return
            }
            // Live streams that don't start natively get one try with MPV.
            if !triedFallback, session.requestLiveStartupFallback(generation: session.loadGeneration) {
                triedFallback = true
                return
            }
            status = .failed(error)
            return
        }
        // A replay without a picture after 12 s: the next link.
        // Archives start slower than live, on the server they're sent to.
        if replay != nil, Date().timeIntervalSince(loadStarted) > 20 {
            noteReplay(L10n.string("livetv_catchup_no_picture_20", fallback: "no picture after 20 s"))
            if !tryNextReplayLink() {
                failReplay(replayReport(L10n.string("livetv_catchup_failed", fallback: "This show can't be played again.")))
            }
            return
        }
        // No picture after 10 s: the same fallback, once.
        if !triedFallback, Date().timeIntervalSince(loadStarted) > 10 {
            triedFallback = true
            if session.requestLiveStartupFallback(generation: session.loadGeneration) {
                loadStarted = Date()
            }
        }
    }
}

/// Whether Live TV plays full screen, for views outside Live TV (the
/// activity pill hides then).
@MainActor
final class LiveTVFullscreenState: ObservableObject {
    static let shared = LiveTVFullscreenState()
    @Published var isActive = false
    /// Multiview (step 15) is open over the app.
    @Published var multiviewActive = false
}

// MARK: - Video

/// The engine's picture. Rendered at full-screen size and scaled down for
/// the preview (as the app's post-play mini window), so going full screen
/// only changes the scale: the decoder and its surface never resize.
struct LiveTVVideoSurface: View {
    @ObservedObject var session: PlaybackSessionCoordinator

    var body: some View {
        switch session.activeBackend {
        case .aether:
            if let controller = session.aetherController {
                AetherPlayerSurface(controller: controller)
            } else {
                Color.black
            }
        case .mpv:
            MPVVideoSurface(controller: session.mpvController)
        }
    }
}

/// The preview window's place in the info panel (16:9). It reports where
/// it is on screen; the picture itself is drawn over the app there by
/// `LiveTVVideoHost`, with the status and the outline on top.
struct LiveTVPreviewSlot: View {
    static let size = CGSize(width: 288, height: 162)
    @ObservedObject var player = LiveTVPlayer.shared

    var body: some View {
        RoundedRectangle(cornerRadius: LiveTVTheme.Metric.cornerRadius, style: .continuous)
            .fill(Color.black)
            .frame(width: Self.size.width, height: Self.size.height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                player.previewFrame = frame
            }
            .onDisappear { player.previewFrame = nil }
            // Over the picture (the picture layer sits below Live TV's
            // overlays but above the panel; see LiveTVVideoHost).
            .overlay { LiveTVPlayerStatus(player: player) }
            .overlay(
                RoundedRectangle(cornerRadius: LiveTVTheme.Metric.cornerRadius, style: .continuous)
                    .strokeBorder(LiveTVTheme.accent.opacity(player.channel == nil ? 0 : 0.8), lineWidth: 2)
            )
    }
}

/// The picture, over the whole app, in one place for the whole session:
/// moving the engine's view between the preview and full screen blacked it
/// out (SwiftUI took it out of its new place). Rendered at full-screen size
/// and scaled to the preview window, so going full screen only changes the
/// scale and position.
struct LiveTVVideoHost: View {
    @ObservedObject var player = LiveTVPlayer.shared
    /// Another full-screen screen or a notice covers Live TV.
    var covered = false
    /// Where this layer's (zero-size) anchor sits on screen.
    @State private var anchor: CGPoint = .zero

    var body: some View {
        // Takes no room at all: a full-screen layer, even an empty one, over
        // the tab view hid the tab bar's "Live TV" pill and kept Menu from
        // reaching it. The picture hangs off a zero-size anchor instead.
        Color.clear
            .frame(width: 0, height: 0)
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { anchor = $0 }
            .overlay(alignment: .topLeading) {
                if player.channel != nil { picture }
            }
            .allowsHitTesting(false)
    }

    private var picture: some View {
        let screen = UIScreen.main.bounds.size
        let rect = player.isFullscreen ? CGRect(origin: .zero, size: screen) : (player.previewFrame ?? .zero)
        // Only a running picture: the status and the hint in the preview
        // window are below this layer.
        let visible = player.status == .playing
            && (player.isFullscreen || (rect.width > 1 && !covered && !player.previewCovered))
        return StablePlayerSurfacePresentation(
            viewportSize: screen,
            presentationSize: CGSize(width: max(rect.width, 1), height: max(rect.height, 1))
        ) {
            LiveTVVideoSurface(session: player.session)
        }
        .clipShape(RoundedRectangle(
            cornerRadius: player.isFullscreen ? 0 : LiveTVTheme.Metric.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LiveTVTheme.Metric.cornerRadius, style: .continuous)
                .strokeBorder(LiveTVTheme.accent.opacity(player.isFullscreen ? 0 : 0.8), lineWidth: 2)
        )
        .offset(x: rect.minX - anchor.x, y: rect.minY - anchor.y)
        .opacity(visible ? 1 : 0)
        // The picture never takes focus or presses.
        .disabled(true)
    }
}

/// Loading, errors, and the hint before anything plays.
struct LiveTVPlayerStatus: View {
    @ObservedObject var player: LiveTVPlayer

    var body: some View {
        switch player.status {
        case .idle:
            Text(L10n.string("livetv_preview_hint", fallback: "Press OK on a channel to preview"))
                .font(.system(size: LiveTVTheme.Font.badge))
                .foregroundColor(LiveTVTheme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(12)
        case .loading:
            if let replay = player.replay {
                // What's being tried, so a failing replay isn't a mystery.
                VStack(spacing: 12) {
                    ProgressView()
                    Text("↺ " + replay.title)
                        .font(.system(size: LiveTVTheme.Font.small, weight: .semibold))
                    Text(String(
                        format: L10n.string("livetv_catchup_trying", fallback: "Replay link %d of %d"),
                        player.replayAttempt.index, player.replayAttempt.of))
                        .font(.system(size: LiveTVTheme.Font.badge))
                        .foregroundColor(LiveTVTheme.secondaryText)
                }
                .foregroundColor(.white)
            } else {
                ProgressView()
            }
        case .playing:
            EmptyView()
        case .failed(let message):
            Text(message)
                .font(.system(size: player.isFullscreen ? LiveTVTheme.Font.secondary : LiveTVTheme.Font.badge))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                // A replay that didn't play lists every link it tried.
                .lineLimit(12)
                .padding(12)
        }
    }
}

/// Live TV full screen, over the whole app (as the film player): the tab
/// bar and its sidebar are out of reach, so no swipe or Menu press can
/// open them. The app shows this while `LiveTVFullscreenState` is active.
struct LiveTVFullscreenHost: View {
    @ObservedObject var player = LiveTVPlayer.shared

    var body: some View {
        ZStack {
            // The picture is below, in LiveTVVideoHost.
            LiveTVPlayerStatus(player: player)
            // Menu: back where it was started from, else Live TV's guide.
            LiveTVFullscreenControls(player: player, overlay: player.overlay, onExit: {
                if !LiveTVWatch.shared.goBack() { player.isFullscreen = false }
            })
            LiveTVPlayerBar(player: player)
                .allowsHitTesting(false)
            LiveTVOverlayView(overlay: player.overlay, player: player)
            LiveTVResumeChoice(player: player)
        }
        .ignoresSafeArea()
    }
}

/// Full screen: the remote talks to the player (as on Android): Up / Down
/// switch channels, Right shows the info bar, OK the bar with the channel
/// row (Left / Right / OK in it), Left the guide over the picture, Menu goes
/// back to the guide (first closing the bar or the overlay).
struct LiveTVFullscreenControls: View {
    @ObservedObject var player: LiveTVPlayer
    @ObservedObject var overlay: LiveTVOverlayModel
    let onExit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        // A button for OK; it draws nothing.
        Button(action: select) { Color.clear.contentShape(Rectangle()) }
            .buttonStyle(LiveTVInvisibleButtonStyle())
            .focused($focused)
            .onMoveCommand(perform: move)
            .onExitCommand {
                if overlay.isOpen {
                    overlay.back()
                } else if player.bar != .hidden {
                    player.hideBar()
                } else {
                    onExit()
                }
            }
            .onAppear {
                focused = true
                LiveTVPlayPausePress.shared.install { LiveTVPlayer.shared.togglePause() }
            }
            .onDisappear { LiveTVPlayPausePress.shared.remove() }
            // A replay started or the overlay closed: the controls take the
            // remote again (without focus tvOS sent OK and Play/Pause to the
            // player itself, which only paused).
            .onChange(of: player.replay) { _, _ in focused = true }
            .onChange(of: player.status) { _, _ in focused = true }
            .onChange(of: overlay.isOpen) { _, _ in focused = true }
            .onChange(of: player.resumeChoice) { _, open in if !open { focused = true } }
            // A question (reminder) closed: the controls take the remote again.
            .onReceive(NotificationCenter.default.publisher(for: LiveTVAlert.closedNotification)) { _ in
                focused = true
            }
            // The choice takes the remote while it's open.
            .disabled(player.resumeChoice)
    }

    private func select() {
        if overlay.isOpen {
            overlay.select(playing: player.channel)
        } else if player.bar == .expanded {
            player.playRowSelection()
        } else {
            player.showBar(.expanded)
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        if overlay.isOpen {
            overlay.move(direction)
            return
        }
        // A replay, or a channel behind live (time-shift, step 14): Left /
        // Right skip back and on (Up / Down: live channels).
        if player.replay != nil || player.isTimeShifted, player.bar != .expanded {
            switch direction {
            case .left: player.skip(by: -10); return
            case .right: player.skip(by: 30); return
            default: break
            }
        }
        let inRow = player.bar == .expanded
        switch direction {
        case .up:
            if inRow { player.showBar(.compact) } else { player.zap(by: -1) }
        case .down:
            if !inRow { player.zap(by: 1) }
        case .left:
            if inRow {
                player.moveInRow(by: -1)
            } else {
                player.hideBar()
                overlay.open(playing: player.channel)
            }
        case .right:
            if inRow { player.moveInRow(by: 1) } else { player.showBar(.compact) }
        @unknown default:
            break
        }
    }
}

/// A replay paused, Play/Pause again: continue it or back to live.
struct LiveTVResumeChoice: View {
    @ObservedObject var player: LiveTVPlayer
    @FocusState private var focus: Choice?

    private enum Choice {
        case resume
        case live
    }

    var body: some View {
        if player.resumeChoice {
            VStack(spacing: 28) {
                if player.replay == nil, player.isTimeShifted {
                    Text(L10n.format("livetv_timeshift_behind_format", fallback: "%@ behind live",
                                     LiveTVPlayerBar.duration(player.behindLive)))
                        .font(.system(size: LiveTVTheme.Font.secondary, weight: .bold))
                        .foregroundColor(LiveTVTheme.primaryText)
                }
                if let show = player.replay {
                    Text(show.title)
                        .font(.system(size: LiveTVTheme.Font.secondary, weight: .bold))
                        .foregroundColor(LiveTVTheme.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(LiveTVInfoPanel.clock(show.start, now: Date()) + " – "
                         + LiveTVInfoPanel.clock(show.end, now: Date(), withDay: false))
                        .font(.system(size: LiveTVTheme.Font.small))
                        .foregroundColor(LiveTVTheme.secondaryText)
                }
                HStack(spacing: 30) {
                    Button(action: { player.resumeReplay() }) {
                        Label(L10n.string("livetv_resume", fallback: "Continue watching"), systemImage: "play.fill")
                    }
                    .focused($focus, equals: .resume)
                    Button(action: { player.backToLive() }) {
                        Label(L10n.string("livetv_back_to_live", fallback: "Back to live"),
                              systemImage: "dot.radiowaves.left.and.right")
                    }
                    .focused($focus, equals: .live)
                }
            }
            .padding(44)
            .frame(maxWidth: 1000)
            .liveTVGlass()
            .onAppear { focus = .resume }
            .onExitCommand { player.dismissResumeChoice() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }
}

/// Play/Pause in full screen, caught on the window: as a focused view's
/// command it often never reached Live TV (tvOS gave it to the player as a
/// system play/pause, so it only paused and the choice never came).
@MainActor
final class LiveTVPlayPausePress: NSObject {
    static let shared = LiveTVPlayPausePress()

    private var recognizer: UITapGestureRecognizer?
    private var action: () -> Void = {}

    func install(action: @escaping () -> Void) {
        self.action = action
        guard recognizer == nil, let window = Self.keyWindow else { return }
        let press = UITapGestureRecognizer(target: self, action: #selector(pressed))
        press.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        window.addGestureRecognizer(press)
        recognizer = press
    }

    func remove() {
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        recognizer = nil
    }

    @objc private func pressed() {
        // A question is up (reminder): it takes the press.
        guard !LiveTVAlert.isShowing else { return }
        action()
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }
}

struct LiveTVInvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
