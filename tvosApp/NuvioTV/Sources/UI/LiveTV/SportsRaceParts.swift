import SwiftUI

/// Fork (Live TV round 18): a race weekend's sessions on its page: the
/// class (MotoGP, Moto2, Moto3) and the session (FP1, Q2…) as chips, then
/// the result: place (the podium marked), the team's colour or the flag,
/// number, name, team, time or gap, points; before it starts, when.
struct SportsRaceView: View {
    let weekend: SportsRaceWeekend
    /// The tab's kinds (Race, Sprint, Qualifying, Practice).
    let kinds: [SportsRaceSession.Kind]
    @State private var className: String?
    @State private var sessionID: String?

    var body: some View {
        let raceClass = weekend.classes.first { $0.name == className } ?? weekend.classes.first
        let sessions = (raceClass?.sessions ?? []).filter { kinds.contains($0.kind) }
        let session = sessions.first { $0.id == sessionID }
            ?? sessions.last(where: { !$0.results.isEmpty }) ?? sessions.first
        VStack(alignment: .leading, spacing: 18) {
            if weekend.classes.count > 1 || sessions.count > 1 {
                HStack(spacing: 12) {
                    if weekend.classes.count > 1 {
                        ForEach(weekend.classes) { item in
                            SportsChip(title: item.name, selected: item.name == raceClass?.name, small: true) {
                                className = item.name
                                sessionID = nil
                            }
                        }
                        if sessions.count > 1 { SportsChipDivider() }
                    }
                    if sessions.count > 1 {
                        ForEach(sessions) { item in
                            SportsChip(title: item.name, selected: item.id == session?.id, small: true) { sessionID = item.id }
                        }
                    }
                }
                .focusSection()
            }
            if let session {
                if session.results.isEmpty {
                    Text(Self.when(session))
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                } else {
                    results(session)
                }
            }
        }
        .frame(maxWidth: 1400, alignment: .leading)
    }

    private func results(_ session: SportsRaceSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SportsPeriodHeader(title: [session.name, session.start.map(Self.day)].compactMap { $0 }.joined(separator: " · "), score: nil)
                .padding(.horizontal, 10)
                .padding(.top, 18)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(session.results.enumerated()), id: \.offset) { index, result in
                        SportsRaceRow(result: result, shaded: index % 2 == 1)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(LiveTVGlass(shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .focusSection()
    }

    /// "Starts Sat 28 Nov · 15:25".
    static func when(_ session: SportsRaceSession) -> String {
        guard let start = session.start else { return L10n.string("livetv_sports_race_none", fallback: "No result yet.") }
        if start > Date() {
            return L10n.format("livetv_sports_race_starts_format", fallback: "Starts %@", day(start))
        }
        return L10n.string("livetv_sports_race_waiting", fallback: "No result yet. It comes once the session is over.")
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return formatter.string(from: date) + " · " + SportsView.clock(date)
    }
}

/// A line of a session's result: focusable, so the list scrolls.
private struct SportsRaceRow: View {
    let result: SportsRaceResult
    let shaded: Bool
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: {}) {
            HStack(spacing: 14) {
                Text(result.position.map(String.init) ?? (result.status ?? "–"))
                    .font(.system(size: 21, weight: .heavy))
                    .monospacedDigit()
                    .foregroundColor(placeColor)
                    .frame(width: 60, alignment: .leading)
                if let color = result.teamColor {
                    Capsule().fill(Color(sportsARGB: color)).frame(width: 5, height: 30)
                } else if let flag = result.flag {
                    Text(flag).font(.system(size: 24))
                } else {
                    Color.clear.frame(width: 5, height: 30)
                }
                if let number = result.number {
                    Text(number)
                        .font(.system(size: 17, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 40, alignment: .trailing)
                }
                Text(result.name)
                    .font(.system(size: 21, weight: (result.position ?? 99) <= 3 ? .heavy : .semibold))
                    .lineLimit(1)
                if let team = result.team {
                    Text(team)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                Text(result.value ?? (result.laps.map { "\($0) laps" } ?? ""))
                    .font(.system(size: 20, weight: result.position == 1 ? .heavy : .semibold))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(result.status == nil ? 0.95 : 0.5))
                    .frame(width: 180, alignment: .trailing)
                Text(result.points.map { "+" + $0 } ?? "")
                    .font(.system(size: 18, weight: .bold))
                    .monospacedDigit()
                    .foregroundColor(LiveTVTheme.accent)
                    .frame(width: 60, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(focused ? 0.16 : (shaded ? 0.045 : 0))))
        }
        .buttonStyle(LiveTVInvisibleButtonStyle())
        .focused($focused)
    }

    /// Gold, silver, bronze for the podium.
    private var placeColor: Color {
        switch result.position {
        case 1: return Color(red: 1, green: 0.82, blue: 0.25)
        case 2: return Color(red: 0.82, green: 0.84, blue: 0.88)
        case 3: return Color(red: 0.85, green: 0.55, blue: 0.3)
        default: return .white.opacity(result.position == nil ? 0.5 : 0.85)
        }
    }
}

/// The track's map (the article's drawing) on a light card: the race
/// page's Match Info (round 18; as a backdrop it was too loud).
struct SportsCircuitCard: View {
    let map: URL
    let name: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("livetv_sports_circuit", fallback: "Circuit").uppercased())
                .font(.system(size: 16, weight: .heavy))
                .foregroundColor(.white.opacity(0.6))
            SportsImage(url: map, pixels: 1024) { Color.clear }
                .padding(18)
                .frame(width: 440, height: 330)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.92)))
            if let name {
                Text(name).font(.system(size: 19, weight: .semibold)).foregroundColor(.white.opacity(0.8)).lineLimit(2)
            }
        }
        .frame(width: 440, alignment: .leading)
    }
}
