import SwiftUI

// Fork (Live TV step 17d): the parts of a game's page and the Sports
// page's game panel: the timeline (goals, cards, substitutions, scores per
// sport), the odds, form dots and the line-ups as a picture.

// MARK: Timeline

/// What happened, team by team: the left team's moments on the left, the
/// right team's on the right, the minute between them; a section per half,
/// period, quarter or inning, with the score at its end. Newest on top
/// (the latest half first), as the live ticker beside it. Each line takes
/// focus, so the remote scrolls through a long game.
struct SportsTimeline: View {
    let moments: [SportsMoment]
    let event: SportsEvent
    let league: League

    var body: some View {
        let leftHome = league.sport.homeFirst
        let sections = SportsMoments.sections(moments)
        // The newest on top: new moments come in there.
        let newest = sections.last?.items.last?.index
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    // No logos on top: the page's head shows the sides.
                    ForEach(Array(sections.reversed()), id: \.period) { section in
                        if sections.count > 1 || section.period > 0 {
                            SportsPeriodHeader(title: SportsTimeline.periodTitle(league.sport, section.period),
                                               score: section.items.last(where: { $0.moment.score != nil })?.moment.score
                                                   .map { leftHome ? $0 : Self.flip($0) })
                        }
                        // Each moment's own number in the whole game (a section's
                        // own count would repeat from one half to the next).
                        ForEach(Array(section.items.reversed()), id: \.index) { item in
                            SportsMomentRow(moment: item.moment, leftHome: leftHome, color: argb(item.moment.home))
                                .id(item.index)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 10)
                .animation(.easeOut(duration: 0.35), value: newest)
            }
            .onChange(of: newest) { _, now in follow(now, proxy: proxy) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    /// A new moment while it's on: back to the top, where it comes in.
    private func follow(_ index: Int?, proxy: ScrollViewProxy) {
        guard event.state == .live, let index else { return }
        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .top) }
    }

    private func argb(_ home: Bool?) -> UInt32 {
        let side = home == true ? event.home : (home == false ? event.away : nil)
        return side?.team.color ?? 0xFF5A5F6B
    }

    /// "1–2" read the other way round ("2–1").
    static func flip(_ score: String) -> String {
        let parts = score.components(separatedBy: "–")
        return parts.count == 2 ? parts[1] + "–" + parts[0] : score
    }

    static func periodTitle(_ sport: Sport, _ period: Int) -> String {
        switch sport {
        case .football, .rugby:
            switch period {
            case 1: return L10n.string("livetv_sports_first_half", fallback: "1st Half")
            case 2: return L10n.string("livetv_sports_second_half", fallback: "2nd Half")
            case 3, 4: return L10n.string("livetv_sports_extra_time", fallback: "Extra Time")
            case 5: return L10n.string("livetv_sports_shootout", fallback: "Penalties")
            default: return L10n.string("livetv_sports_match", fallback: "Match")
            }
        case .hockey:
            return period > 3 ? L10n.string("livetv_sports_overtime", fallback: "Overtime")
                : L10n.format("livetv_sports_period_format", fallback: "Period %d", period)
        case .baseball:
            return L10n.format("livetv_sports_inning_format", fallback: "Inning %d", period)
        default:
            return period > 4 ? L10n.string("livetv_sports_overtime", fallback: "Overtime")
                : L10n.format("livetv_sports_quarter_format", fallback: "Quarter %d", period)
        }
    }
}

/// A box's section title, the same for the timeline's halves and the
/// ticker (so the two boxes line up): a line, the title (the live dot
/// before it), the score, a line.
struct SportsPeriodHeader: View {
    let title: String
    let score: String?
    var live = false

    var body: some View {
        HStack(spacing: 14) {
            Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1)
            if live { SportsLiveDot() }
            Text(title.uppercased()).font(.system(size: 16, weight: .heavy)).foregroundColor(.white.opacity(0.6)).fixedSize()
            if let score {
                Text(score).font(.system(size: 16, weight: .heavy)).monospacedDigit()
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .fixedSize()
            }
            Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1)
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

/// One moment: on its team's side, its sign (ball, card, arrows, the
/// score's kind), who, the assist or who went off, the score after it.
private struct SportsMomentRow: View {
    let moment: SportsMoment
    let leftHome: Bool
    /// The team's colour (0xAARRGGBB): the minute's capsule.
    let color: UInt32
    @FocusState private var focused: Bool

    var body: some View {
        let onLeft = moment.home.map { $0 == leftHome } ?? true
        Button(action: {}) {
            HStack(spacing: 0) {
                Group { if onLeft { content(alignRight: true) } else { Spacer(minLength: 0) } }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text(moment.clock)
                    .font(.system(size: 18, weight: .heavy))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 86, height: 34)
                    // Dark text on a light colour (Cologne's white).
                    .background(Capsule().fill(Color(sportsARGB: color)))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(SportsColors.isLight(color) ? 0.35 : 0), lineWidth: 1))
                    .foregroundColor(SportsColors.isLight(color) ? .black : .white)
                    .padding(.horizontal, 16)
                Group { if !onLeft { content(alignRight: false) } else { Spacer(minLength: 0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(focused ? 0.16 : 0)))
        }
        .buttonStyle(LiveTVInvisibleButtonStyle())
        .focused($focused)
    }

    @ViewBuilder
    private func content(alignRight: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if alignRight {
                texts(alignRight: true)
                sign
            } else {
                sign
                texts(alignRight: false)
            }
        }
    }

    private var sign: some View {
        SportsMomentSign(kind: moment.kind, tag: moment.kind == .score ? moment.detail : nil)
    }

    @ViewBuilder
    private func texts(alignRight: Bool) -> some View {
        VStack(alignment: alignRight ? .trailing : .leading, spacing: 2) {
            HStack(spacing: 8) {
                if alignRight, let score = moment.score { scoreBadge(score) }
                Text(title)
                    .font(.system(size: moment.kind == .score || moment.kind == .penalty ? 18 : 21, weight: .bold))
                    .lineLimit(2)
                    .multilineTextAlignment(alignRight ? .trailing : .leading)
                if !alignRight, let score = moment.score { scoreBadge(score) }
            }
            if let line = secondLine {
                Text(line.text)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(line.color)
                    .lineLimit(1)
            }
        }
    }

    private func scoreBadge(_ score: String) -> some View {
        Text(leftHome ? score : SportsTimeline.flip(score))
            .font(.system(size: 17, weight: .heavy))
            .monospacedDigit()
            .padding(.horizontal, 9).padding(.vertical, 2)
            .background(Capsule().fill(Color.white.opacity(0.18)))
    }

    private var title: String {
        let name = moment.player ?? ""
        switch moment.kind {
        case .ownGoal: return name + " (" + L10n.string("livetv_sports_own_goal_short", fallback: "OG") + ")"
        case .penaltyGoal: return name + " (" + L10n.string("livetv_sports_penalty_short", fallback: "Pen") + ")"
        case .penaltyMiss: return name + " · " + L10n.string("livetv_sports_penalty_missed", fallback: "Penalty missed")
        default: return name
        }
    }

    private var secondLine: (text: String, color: Color)? {
        guard let detail = moment.detail, moment.kind != .score else { return nil }
        switch moment.kind {
        case .sub: return ("↓ " + detail, Color(red: 1, green: 0.45, blue: 0.45))
        case .goal, .penaltyGoal: return (L10n.format("livetv_sports_assist_format", fallback: "Assist: %@", detail), .white.opacity(0.65))
        default: return (detail, .white.opacity(0.65))
        }
    }
}

/// The live ticker (17i): ESPN's commentary, newest on top, its title in
/// the box (the timeline's half titles are too); new lines slide in. The
/// rows take focus, so the list scrolls with it.
struct SportsTickerView: View {
    let lines: [SportsTickerLine]
    let event: SportsEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // As the timeline's first half title: 18 + 12 from the top, 10
            // from the sides (its list's padding and the title's own).
            SportsPeriodHeader(title: event.state == .live ? L10n.string("livetv_sports_ticker_live", fallback: "Live Ticker")
                                                           : L10n.string("livetv_sports_ticker", fallback: "Ticker"),
                               score: nil, live: event.state == .live)
                .padding(.horizontal, 10)
                .padding(.top, 18)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(lines) { line in
                        SportsTickerRow(line: line, color: color(line.home))
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 8)
                .padding(.horizontal, 10)
                .animation(.easeOut(duration: 0.35), value: lines.first?.id)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    private func color(_ home: Bool?) -> UInt32? {
        let side = home == true ? event.home : (home == false ? event.away : nil)
        return side.map { $0.team.color ?? 0xFF5A5F6B }
    }
}

/// "Live": a red dot that fades slowly in and out (as Nuvio's loading
/// screen breathes), never quite gone.
struct SportsLiveDot: View {
    var size: CGFloat = 12
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: size, height: size)
            .opacity(dim ? 0.25 : 1)
            .animation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}

/// A ticker line read at a glance: what happened (and the score), who, the
/// rest small. Goals stand out by a bar in the team's colour and a larger
/// title; only the line in focus is light.
private struct SportsTickerRow: View {
    let line: SportsTickerLine
    /// The team's colour (0xAARRGGBB) for the minute; nil: neither team's.
    let color: UInt32?
    @FocusState private var focused: Bool

    var body: some View {
        let info = line.info
        Button(action: {}) {
            HStack(alignment: .top, spacing: 12) {
                minute
                SportsTickerSign(kind: line.kind, size: 26).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 3) {
                    if !info.headline.isEmpty {
                        head(info)
                    }
                    if let playerIn = info.playerIn {
                        HStack(spacing: 14) {
                            Label(playerIn, systemImage: "arrow.up").foregroundColor(Color(red: 0.3, green: 0.85, blue: 0.5))
                            if let playerOut = info.playerOut {
                                Label(playerOut, systemImage: "arrow.down").foregroundColor(Color(red: 1, green: 0.45, blue: 0.45))
                            }
                        }
                        .font(.system(size: 19, weight: .bold))
                        .lineLimit(1)
                    } else if let who = info.who {
                        Text(who)
                            .font(.system(size: line.isGoal ? 21 : 19, weight: .bold))
                            .lineLimit(1)
                    }
                    if let detail = info.detail {
                        Text(detail)
                            .font(.system(size: info.headline.isEmpty ? 19 : 16, weight: .regular))
                            .foregroundColor(.white.opacity(info.headline.isEmpty ? 0.85 : 0.6))
                            .lineLimit(focused ? 8 : (info.headline.isEmpty ? 3 : 1))
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
            .padding(.vertical, 8)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(focused ? 0.16 : 0)))
            // A goal: a bar in the team's colour (no fill: light means focus).
            .overlay(alignment: .leading) {
                if line.isGoal {
                    Capsule()
                        .fill(color.map { Color(sportsARGB: $0) } ?? LiveTVTheme.accent)
                        .frame(width: 5)
                        .padding(.vertical, 8)
                }
            }
        }
        .buttonStyle(LiveTVInvisibleButtonStyle())
        .focused($focused)
    }

    private func head(_ info: SportsTickerInfo) -> some View {
        HStack(spacing: 8) {
            Text(info.headline)
                .font(.system(size: line.isGoal ? 20 : 15, weight: .heavy))
                .tracking(0.6)
                .foregroundColor(.white.opacity(line.isGoal || line.isCard ? 1 : (line.isQuiet ? 0.5 : 0.7)))
                .lineLimit(1)
            if let score = info.score {
                Text(score)
                    .font(.system(size: line.isGoal ? 18 : 15, weight: .heavy))
                    .monospacedDigit()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
            }
            if let team = info.team, info.who != nil || info.playerIn != nil || line.kind == .corner || line.kind == .offside {
                Text("· " + team)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
            }
        }
    }

    /// The minute in the team's colour; grey for neither team's line;
    /// nothing before the game (line-ups).
    @ViewBuilder
    private var minute: some View {
        let text = Text(line.minute)
            .font(.system(size: 16, weight: .heavy))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: 76, height: 30)
        if line.minute.isEmpty {
            Color.clear.frame(width: 76, height: 30)
        } else if let fill = color {
            text
                .background(Capsule().fill(Color(sportsARGB: fill)))
                .overlay(Capsule().strokeBorder(Color.black.opacity(SportsColors.isLight(fill) ? 0.35 : 0), lineWidth: 1))
                .foregroundColor(SportsColors.isLight(fill) ? .black : .white)
        } else {
            text
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .foregroundColor(.white.opacity(0.75))
        }
    }
}

/// A ticker line's sign, in the timeline's look (`SportsMomentSign`: the
/// same ball, cards and arrows; white, colour only where it means
/// something). The goal frame, the corner flag and VAR are drawn.
struct SportsTickerSign: View {
    let kind: SportsTickerLine.Kind
    var size: CGFloat = 26

    var body: some View {
        Group {
            switch kind {
            case .goal: SportsMomentSign(kind: .goal, size: size)
            case .ownGoal: SportsMomentSign(kind: .ownGoal, size: size)
            case .penaltyGoal: SportsMomentSign(kind: .penaltyGoal, size: size)
            case .penaltyMiss: SportsMomentSign(kind: .penaltyMiss, size: size)
            case .yellow: SportsMomentSign(kind: .yellow, size: size)
            case .red: SportsMomentSign(kind: .red, size: size)
            case .yellowRed: SportsMomentSign(kind: .yellowRed, size: size)
            case .sub: SportsMomentSign(kind: .sub, size: size)
            case .shot: symbol("figure.soccer")
            case .shotSaved: symbol("hand.raised.fill")
            case .shotBlocked: symbol("shield.fill")
            case .woodwork: woodwork
            case .corner: corner
            case .foul: symbol("figure.fall")
            case .offside: symbol("flag.fill")
            case .video: video
            case .whistle: symbol("stopwatch", opacity: 0.5)
            case .injury: symbol("cross.case.fill", opacity: 0.5)
            case .other: Color.clear
            }
        }
        .frame(width: size, height: size)
    }

    private func symbol(_ name: String, opacity: Double = 0.9) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.75, weight: .semibold))
            .foregroundColor(.white.opacity(opacity))
    }

    /// The goal's frame, the ball against the post.
    private var woodwork: some View {
        ZStack(alignment: .topTrailing) {
            SportsGoalFrame()
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: max(2, size * 0.1), lineCap: .round, lineJoin: .round))
            Circle().fill(Color.white).frame(width: size * 0.3, height: size * 0.3).offset(x: size * 0.02, y: size * 0.08)
        }
        .frame(width: size * 0.9, height: size * 0.8)
    }

    /// The corner flag on its quarter circle.
    private var corner: some View {
        ZStack {
            SportsCornerArc()
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: max(2, size * 0.08), lineCap: .round))
            SportsCornerFlag().fill(Color.white.opacity(0.9))
        }
        .frame(width: size * 0.85, height: size * 0.85)
    }

    private var video: some View {
        Text("VAR")
            .font(.system(size: size * 0.32, weight: .heavy))
            .foregroundColor(.white.opacity(0.9))
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
    }
}

/// Posts and bar, open below.
private struct SportsGoalFrame: Shape {
    func path(in r: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: r.minX + r.width * 0.08, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + r.width * 0.08, y: r.minY + r.height * 0.25))
        path.addLine(to: CGPoint(x: r.maxX - r.width * 0.2, y: r.minY + r.height * 0.25))
        path.addLine(to: CGPoint(x: r.maxX - r.width * 0.2, y: r.maxY))
        return path
    }
}

/// The corner's quarter circle and the flag's pole.
private struct SportsCornerArc: Shape {
    func path(in r: CGRect) -> Path {
        var path = Path()
        let foot = CGPoint(x: r.minX + r.width * 0.15, y: r.maxY - r.height * 0.1)
        path.move(to: foot)
        path.addLine(to: CGPoint(x: foot.x, y: r.minY + r.height * 0.05))
        path.move(to: CGPoint(x: foot.x + r.width * 0.55, y: foot.y))
        path.addArc(center: foot, radius: r.width * 0.55, startAngle: .degrees(0), endAngle: .degrees(-90), clockwise: true)
        return path
    }
}

/// The flag at the top of the pole.
private struct SportsCornerFlag: Shape {
    func path(in r: CGRect) -> Path {
        var path = Path()
        let x = r.minX + r.width * 0.15
        path.move(to: CGPoint(x: x, y: r.minY + r.height * 0.05))
        path.addLine(to: CGPoint(x: r.maxX - r.width * 0.05, y: r.minY + r.height * 0.2))
        path.addLine(to: CGPoint(x: x, y: r.minY + r.height * 0.38))
        path.closeSubpath()
        return path
    }
}

/// A moment's sign: a ball, a card, the substitution's arrows, the kind of
/// score ("TD", "Try").
struct SportsMomentSign: View {
    let kind: SportsMoment.Kind
    var tag: String? = nil
    var size: CGFloat = 30

    var body: some View {
        Group {
            switch kind {
            case .goal, .penaltyGoal:
                Image(systemName: "soccerball").font(.system(size: size * 0.8, weight: .semibold)).foregroundColor(.white)
            case .ownGoal:
                Image(systemName: "soccerball").font(.system(size: size * 0.8, weight: .semibold)).foregroundColor(Color(red: 1, green: 0.45, blue: 0.45))
            case .penaltyMiss:
                Image(systemName: "xmark.circle.fill").font(.system(size: size * 0.8)).foregroundColor(Color(red: 1, green: 0.45, blue: 0.45))
            case .yellow:
                card(.yellow)
            case .red:
                card(.red)
            case .yellowRed:
                ZStack { card(.yellow).offset(x: -4, y: -2); card(.red).offset(x: 4, y: 2) }
            case .sub:
                VStack(spacing: 0) {
                    Image(systemName: "arrow.up").foregroundColor(.green)
                    Image(systemName: "arrow.down").foregroundColor(Color(red: 1, green: 0.45, blue: 0.45))
                }
                .font(.system(size: size * 0.42, weight: .heavy))
            case .penalty:
                Image(systemName: "timer").font(.system(size: size * 0.75, weight: .semibold)).foregroundColor(.orange)
            case .score:
                Text((tag ?? "•").uppercased())
                    .font(.system(size: size * 0.42, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 6)
                    .frame(minWidth: size, minHeight: size * 0.8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LiveTVTheme.accent.opacity(0.85)))
                    .foregroundColor(LiveTVTheme.isWhiteAccent ? .black : .white)
            }
        }
        .frame(minWidth: size, minHeight: size)
    }

    private func card(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(color).frame(width: size * 0.5, height: size * 0.7)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.black.opacity(0.3), lineWidth: 1))
    }
}

/// The key moments in a few lines (the Sports page's game panel): goals
/// and red cards, or the scores; a team's logo by each.
struct SportsMomentsSummary: View {
    let moments: [SportsMoment]
    let event: SportsEvent
    var limit = 6

    var body: some View {
        let key = moments.filter { $0.isGoal || $0.kind == .red || $0.kind == .yellowRed || $0.kind == .penaltyMiss || $0.kind == .score }
        let shown = Array(key.suffix(limit))
        VStack(alignment: .leading, spacing: 8) {
            // The newest show; how many earlier ones don't.
            if key.count > shown.count {
                Text(L10n.format("livetv_sports_more_before_format", fallback: "+%d earlier", key.count - shown.count))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white.opacity(0.5))
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, moment in
                HStack(spacing: 10) {
                    if let side = moment.home == true ? event.home : (moment.home == false ? event.away : nil) {
                        SportsTeamLogo(team: side.team, size: 28)
                    }
                    SportsMomentSign(kind: moment.kind, tag: moment.kind == .score ? moment.detail : nil, size: 24)
                    Text(moment.clock).font(.system(size: 18, weight: .bold)).monospacedDigit().foregroundColor(.white.opacity(0.7))
                    Text(moment.player ?? "").font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    if let score = moment.score {
                        Text(score).font(.system(size: 18, weight: .heavy)).monospacedDigit()
                    }
                }
            }
        }
    }
}

// MARK: Odds and form

/// The odds side by side: the first team, the draw, the second team (each
/// team's logo), over/under, and whose odds they are.
struct SportsOddsView: View {
    let odds: SportsOdds
    let event: SportsEvent
    let league: League
    var compact = false

    var body: some View {
        let us = SportsSettings.shared.showsBroadcasts
        let values = self.values
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 8) {
                        if let side = item.0 {
                            SportsTeamLogo(team: side.team, size: compact ? 26 : 34)
                        } else {
                            Text("X").font(.system(size: compact ? 16 : 19, weight: .heavy)).foregroundColor(.white.opacity(0.6))
                                .frame(width: compact ? 26 : 34)
                        }
                        Text(SportsOdds.text(item.1, us: us))
                            .font(.system(size: compact ? 19 : 24, weight: .heavy))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, compact ? 5 : 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
                }
                if let total = odds.overUnder {
                    Text(L10n.format("livetv_sports_over_under_format", fallback: "O/U %@", SportsOdds.line(total)))
                        .lineLimit(1)
                        .fixedSize()
                        .font(.system(size: compact ? 17 : 20, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                }
            }
        }
    }
}

extension SportsOddsView {
    /// The first team, the draw, the second team, in the order they're said.
    fileprivate var values: [(SportsSide?, Double?)] {
        let sides = event.ordered(league.sport)
        guard sides.count == 2 else { return [] }
        var list: [(SportsSide?, Double?)] = [(sides[0], sides[0].home ? odds.home : odds.away)]
        if let draw = odds.draw { list.append((nil, draw)) }
        list.append((sides[1], sides[1].home ? odds.home : odds.away))
        return list
    }
}

/// The last results as dots: W green, D grey, L red.
struct SportsFormDots: View {
    let results: [String]
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: size * 0.25) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                Text(Self.letter(result))
                    .font(.system(size: size * 0.45, weight: .heavy))
                    .foregroundColor(result == "D" || result == "T" ? .black : .white)
                    .frame(width: size, height: size)
                    .background(Circle().fill(Self.color(result)))
            }
        }
    }

    static func color(_ result: String) -> Color {
        switch result {
        case "W": return Color(red: 0.2, green: 0.75, blue: 0.35)
        case "L": return Color(red: 0.9, green: 0.25, blue: 0.3)
        default: return Color(white: 0.82)
        }
    }

    static func letter(_ result: String) -> String {
        switch result {
        case "W": return L10n.string("livetv_sports_win_short", fallback: "W")
        case "L": return L10n.string("livetv_sports_loss_short", fallback: "L")
        default: return L10n.string("livetv_sports_draw_short", fallback: "D")
        }
    }

    /// "WDLWW" as ["W", "D", "L", "W", "W"].
    static func split(_ form: String?) -> [String] {
        (form ?? "").map { String($0) }.filter { ["W", "D", "L", "T"].contains($0) }
    }
}

// MARK: Line-ups

/// A shirt with its number: the kit's colour (the game's, from the feed;
/// else the club's), the number dark on a light shirt.
struct SportsJersey: View {
    let color: UInt32
    var numberColor: UInt32? = nil
    let number: String?
    var size: CGFloat = 46

    var body: some View {
        let light = SportsColors.isLight(color)
        ZStack {
            Image(systemName: "tshirt.fill")
                .resizable()
                .scaledToFit()
                .foregroundColor(Color(sportsARGB: color))
            Image(systemName: "tshirt")
                .resizable()
                .scaledToFit()
                .foregroundColor(light ? Color.black.opacity(0.55) : Color.white.opacity(0.7))
            Text(number ?? "")
                .font(.system(size: size * 0.34, weight: .heavy))
                .foregroundColor(numberColor.map { Color(sportsARGB: $0) } ?? (light ? .black : .white))
                .minimumScaleFactor(0.6)
                .offset(y: size * 0.06)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

/// The line-ups as a picture: football on a pitch (each team from its
/// goalkeeper to its forwards, as its formation and the players' places
/// say), basketball and hockey by position; each player a shirt in the
/// game's kit (the goalkeeper's own), what he did beside it; the benches
/// at the sides. The whole width and height of the tab; the lists when the
/// positions make no picture.
struct SportsLineupView: View {
    /// Clubs' names in your language (redraws when they arrive).
    @ObservedObject private var names = SportsTeamNames.shared
    let lineups: [SportsLineup]
    let event: SportsEvent
    let league: League
    /// The room the tab has.
    var height: CGFloat = 430

    private static let benchWidth: CGFloat = 250

    var body: some View {
        let ordered = orderedLineups
        let layouts = ordered.map { self.layout(for: $0) }
        if ordered.count == 2, layouts.allSatisfy({ $0 != nil }) {
            GeometryReader { box in
                let kits = kits(ordered)
                HStack(alignment: .top, spacing: 20) {
                    bench(ordered[0], kit: kits.left, alignRight: false)
                    SportsField(left: layouts[0] ?? [], right: layouts[1] ?? [],
                                leftKit: kits.left, rightKit: kits.right,
                                leftTitle: title(ordered[0]), rightTitle: title(ordered[1]), sport: league.sport)
                        .frame(width: max(box.size.width - 2 * Self.benchWidth - 40, 600), height: max(height - 6, 300))
                    bench(ordered[1], kit: kits.right, alignRight: true)
                }
                .frame(width: box.size.width, alignment: .center)
            }
            .frame(height: max(height - 6, 300))
        } else {
            HStack(alignment: .top, spacing: 80) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, lineup in
                    VStack(alignment: .leading, spacing: 6) {
                        Text([lineup.team, lineup.formation].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 24, weight: .bold))
                            .padding(.bottom, 6)
                        ForEach(Array(lineup.players.prefix(11).enumerated()), id: \.offset) { _, player in
                            Text(player).font(.system(size: 20))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The left team first (the home team in football).
    private var orderedLineups: [SportsLineup] {
        let leftID = (league.sport.homeFirst ? event.home : event.away)?.team.id
        return lineups.filter { $0.teamId == leftID } + lineups.filter { $0.teamId != leftID }
    }

    private func layout(for lineup: SportsLineup) -> [[SportsLineupPlayer]]? {
        if league.sport == .football { return SportsMoments.pitchRows(lineup.starters, formation: lineup.formation) }
        let rows = SportsMoments.groupRows(lineup.starters, sport: league.sport)
        return rows.count > 1 ? rows : nil
    }

    private func side(_ lineup: SportsLineup) -> SportsSide? {
        event.sides.first { $0.team.id == lineup.teamId }
    }

    /// Each team's kit: the game's (the feed's), else the club's colour;
    /// the second team's other colour when both look alike.
    private func kits(_ ordered: [SportsLineup]) -> (left: SportsKit, right: SportsKit) {
        let left = SportsKit(lineup: ordered[0], team: side(ordered[0])?.team)
        var right = SportsKit(lineup: ordered[1], team: side(ordered[1])?.team)
        if SportsColors.distance(left.shirt, right.shirt) < 90 {
            right.shirt = side(ordered[1])?.team.altColor.flatMap { SportsColors.distance(left.shirt, $0) >= 90 ? $0 : nil }
                ?? (SportsColors.isLight(left.shirt) ? 0xFF1C1F26 : 0xFFF2F2F2)
            right.number = nil
        }
        return (left, right)
    }

    /// Only the formation ("4-3-3"): the teams are named above the pitch.
    private func title(_ lineup: SportsLineup) -> String {
        lineup.formation ?? ""
    }

    /// The substitutes, each with his shirt: the ones who came on first, in
    /// the order they did (minute, green arrow).
    private func bench(_ lineup: SportsLineup, kit: SportsKit, alignRight: Bool) -> some View {
        let came = lineup.bench.filter { $0.subbedOn != nil }
            .enumerated()
            .sorted { (SportsMoments.footballMinute($0.element.subbedOn ?? ""), $0.offset)
                    < (SportsMoments.footballMinute($1.element.subbedOn ?? ""), $1.offset) }
            .map(\.element)
        let rest = lineup.bench.filter { $0.subbedOn == nil }
        let anyCame = !came.isEmpty
        let rows = Int(max((height - 90) / 34, 4))
        return VStack(alignment: alignRight ? .trailing : .leading, spacing: 6) {
            Text(L10n.string("livetv_sports_bench", fallback: "Bench").uppercased())
                .font(.system(size: 14, weight: .heavy)).foregroundColor(.white.opacity(0.5))
            // Three columns, mirrored on the right: the shirt on the outside,
            // the minute (kept empty for the unused), the name inside.
            ForEach(Array((came + rest).prefix(rows).enumerated()), id: \.offset) { _, player in
                let shirt = SportsJersey(color: kit.color(for: player), numberColor: kit.numberColor(for: player),
                                         number: player.jersey, size: 28)
                let minute = HStack(spacing: 3) {
                    if let minute = player.subbedOn {
                        Image(systemName: "arrow.up").font(.system(size: 12, weight: .heavy)).foregroundColor(.green)
                        Text(minute).font(.system(size: 14, weight: .bold)).foregroundColor(.green).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .frame(width: 56, alignment: alignRight ? .trailing : .leading)
                let name = Text(SportsFieldPlayer.lastName(player.shortName))
                    .font(.system(size: 16, weight: player.subbedOn != nil ? .bold : .regular))
                    .foregroundColor(.white.opacity(player.subbedOn != nil ? 1 : 0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 8) {
                    if alignRight {
                        name
                        if anyCame { minute }
                        shirt
                    } else {
                        shirt
                        if anyCame { minute }
                        name
                    }
                }
            }
        }
        .frame(width: Self.benchWidth, alignment: alignRight ? .trailing : .leading)
    }
}

/// A team's kit in a game: the shirt and number colours, the goalkeeper's.
struct SportsKit {
    var shirt: UInt32
    var number: UInt32?
    var keeper: UInt32
    var keeperNumber: UInt32?

    init(lineup: SportsLineup, team: TeamInfo?) {
        shirt = lineup.kit ?? team?.color ?? 0xFF555A66
        number = lineup.kitNumber
        // The goalkeeper apart: his own kit, else a colour far from the shirt.
        keeper = lineup.keeperKit ?? (SportsColors.distance(shirt, 0xFFF2C200) > 140 ? 0xFFF2C200 : 0xFF2E7D32)
        keeperNumber = lineup.keeperKit == nil ? nil : lineup.keeperNumber
    }

    private static func isKeeper(_ player: SportsLineupPlayer) -> Bool {
        ["G", "GK"].contains((player.position ?? "").uppercased())
    }

    func color(for player: SportsLineupPlayer) -> UInt32 { Self.isKeeper(player) ? keeper : shirt }
    func numberColor(for player: SportsLineupPlayer) -> UInt32? { Self.isKeeper(player) ? keeperNumber : number }
}

/// A pitch (or court, or rink) with both teams' starters: the left team
/// from its goal to the middle, the right team mirrored; the players spread
/// over the whole height.
private struct SportsField: View {
    let left: [[SportsLineupPlayer]]
    let right: [[SportsLineupPlayer]]
    let leftKit: SportsKit
    let rightKit: SportsKit
    let leftTitle: String
    let rightTitle: String
    let sport: Sport

    var body: some View {
        GeometryReader { box in
            let w = box.size.width, h = box.size.height
            ZStack {
                surface(w, h)
                ForEach(Array(left.enumerated()), id: \.offset) { r, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { i, player in
                        SportsFieldPlayer(player: player, kit: leftKit)
                            .position(x: x(r, of: left.count, w: w, mirrored: false), y: y(i, of: row.count, h: h, mirrored: false))
                    }
                }
                ForEach(Array(right.enumerated()), id: \.offset) { r, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { i, player in
                        SportsFieldPlayer(player: player, kit: rightKit)
                            .position(x: x(r, of: right.count, w: w, mirrored: true), y: y(i, of: row.count, h: h, mirrored: true))
                    }
                }
                VStack {
                    HStack {
                        Text(leftTitle)
                        Spacer()
                        Text(rightTitle)
                    }
                    .font(.system(size: 18, weight: .heavy))
                    .foregroundColor(.white.opacity(0.85))
                    // Inside the corners, under the touchline.
                    .padding(.horizontal, 30)
                    .padding(.top, 22)
                    Spacer()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// A row's place from the goal (6 %) to near the middle (44 %).
    private func x(_ row: Int, of count: Int, w: CGFloat, mirrored: Bool) -> CGFloat {
        let share = count > 1 ? 0.06 + 0.38 * CGFloat(row) / CGFloat(count - 1) : 0.25
        return mirrored ? w * (1 - share) : w * share
    }

    /// Spread over the height (clear of the titles on top); a team playing
    /// right to left has its left at the bottom.
    private func y(_ index: Int, of count: Int, h: CGFloat, mirrored: Bool) -> CGFloat {
        let slot = mirrored ? count - 1 - index : index
        let top = h * 0.08, room = h * 0.86
        return top + room * (CGFloat(slot) + 0.5) / CGFloat(count)
    }

    @ViewBuilder
    private func surface(_ w: CGFloat, _ h: CGFloat) -> some View {
        let line = Color.white.opacity(0.35)
        switch sport {
        case .football, .rugby:
            ZStack {
                LinearGradient(colors: [Color(red: 0.13, green: 0.42, blue: 0.2), Color(red: 0.1, green: 0.34, blue: 0.16)],
                               startPoint: .top, endPoint: .bottom)
                Rectangle().strokeBorder(line, lineWidth: 2).padding(10)
                Rectangle().fill(line).frame(width: 2).padding(.vertical, 10)
                Circle().strokeBorder(line, lineWidth: 2).frame(width: h * 0.26, height: h * 0.26)
                HStack {
                    Rectangle().strokeBorder(line, lineWidth: 2).frame(width: w * 0.12, height: h * 0.5)
                    Spacer()
                    Rectangle().strokeBorder(line, lineWidth: 2).frame(width: w * 0.12, height: h * 0.5)
                }
                .padding(.horizontal, 10)
            }
        case .basketball:
            ZStack {
                Color(red: 0.55, green: 0.36, blue: 0.2)
                Rectangle().strokeBorder(line, lineWidth: 2).padding(10)
                Rectangle().fill(line).frame(width: 2).padding(.vertical, 10)
                Circle().strokeBorder(line, lineWidth: 2).frame(width: h * 0.3, height: h * 0.3)
            }
        case .hockey:
            ZStack {
                Color(red: 0.86, green: 0.9, blue: 0.95).opacity(0.25)
                RoundedRectangle(cornerRadius: 60).strokeBorder(line, lineWidth: 2).padding(10)
                Rectangle().fill(Color.red.opacity(0.6)).frame(width: 3).padding(.vertical, 10)
                HStack {
                    Rectangle().fill(Color.blue.opacity(0.6)).frame(width: 3)
                    Spacer()
                    Rectangle().fill(Color.blue.opacity(0.6)).frame(width: 3)
                }
                .padding(.horizontal, w * 0.33)
                .padding(.vertical, 10)
            }
        default:
            Color.white.opacity(0.08)
        }
    }
}

/// A player on the field: his shirt with the number, his name below, the
/// minute he went off under it; goals and a card beside the shirt, clear
/// of the name.
struct SportsFieldPlayer: View {
    let player: SportsLineupPlayer
    let kit: SportsKit

    var body: some View {
        VStack(spacing: 2) {
            SportsJersey(color: kit.color(for: player), numberColor: kit.numberColor(for: player), number: player.jersey, size: 46)
                .overlay(alignment: .trailing) {
                    if player.goals > 0 {
                        HStack(spacing: 1) {
                            Image(systemName: "soccerball").font(.system(size: 13, weight: .bold))
                            if player.goals > 1 { Text("\(player.goals)").font(.system(size: 12, weight: .heavy)) }
                        }
                        .foregroundColor(.white)
                        .padding(3)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .fixedSize()
                        .offset(x: 26)
                    }
                }
                .overlay(alignment: .leading) {
                    if player.red || player.yellow {
                        RoundedRectangle(cornerRadius: 2).fill(player.red ? Color.red : Color.yellow)
                            .frame(width: 11, height: 15)
                            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.black.opacity(0.35), lineWidth: 1))
                            .offset(x: -14)
                    }
                }
            Text(Self.lastName(player.shortName))
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 120)
                .shadow(color: .black.opacity(0.8), radius: 2)
            if let minute = player.subbedOff {
                HStack(spacing: 1) {
                    Image(systemName: "arrow.down").font(.system(size: 9, weight: .heavy))
                    Text(minute).font(.system(size: 11, weight: .heavy))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(Color(red: 0.85, green: 0.25, blue: 0.3)))
                .fixedSize()
            }
        }
    }

    /// "N. Füllkrug" as "Füllkrug"; one name as it is.
    static func lastName(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count > 1, parts[0].hasSuffix(".") else { return name }
        return parts.dropFirst().joined(separator: " ")
    }
}

/// One highlights video (17g): its picture with the length, the title, who
/// uploaded it and when. Focused: lifted with a white ring (Nuvio's cards).
struct SportsHighlightCard: View {
    let video: SportsHighlights.Video
    var opening = false
    var unplayable = false
    /// The page's focus (back from the player: this card).
    var focus: FocusState<String?>.Binding? = nil
    var focusID = ""
    let action: () -> Void
    @FocusState private var focused: Bool

    private static let width: CGFloat = 360

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    SportsImage(url: video.thumbnail, fill: true, pixels: 640) {
                        Rectangle().fill(Color.white.opacity(0.08))
                            .overlay(Image(systemName: "play.rectangle").font(.system(size: 40)).foregroundColor(.white.opacity(0.4)))
                    }
                    .frame(width: Self.width, height: Self.width * 9 / 16)
                    .clipped()
                    if opening {
                        Color.black.opacity(0.45)
                        ProgressView()
                    } else if unplayable {
                        Color.black.opacity(0.6)
                        Text(L10n.string("livetv_sports_highlight_unavailable", fallback: "Not available here"))
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(video.length)
                        .font(.system(size: 16, weight: .bold)).monospacedDigit()
                        .foregroundColor(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(focused ? 1 : 0.12), lineWidth: focused ? 4 : 1))
                Text(video.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(unplayable ? 0.5 : 0.95))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(width: Self.width, alignment: .leading)
                Text([video.channel, Self.ago(video.published)].joined(separator: " · "))
                    .font(.system(size: 16))
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
                    .frame(width: Self.width, alignment: .leading)
            }
            .scaleEffect(focused ? 1.05 : 1)
            .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 16, y: 8)
            .animation(.easeOut(duration: 0.18), value: focused)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: focus, id: focusID))
        .focusEffectDisabledIfAvailable()
    }

    /// "2 h ago", "3 days ago" (YouTube tells no more).
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let minutes = max(Int(now.timeIntervalSince(date) / 60), 0)
        if minutes < 60 { return "\(max(minutes, 1)) min ago" }
        if minutes < 24 * 60 { return "\(minutes / 60) h ago" }
        let days = minutes / (24 * 60)
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }
}
