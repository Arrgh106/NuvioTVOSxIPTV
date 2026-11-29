import SwiftUI

/// Fork (Live TV step 17e): Settings → Sports → Preferred Channel Groups:
/// your playlist's groups, each with a tick; their channels come first for
/// every game. A Nuvio settings sheet.
struct SportsChannelGroupsPicker: View {
    @ObservedObject private var settings = SportsSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = SportsChannelMatcher.shared.channelGroups()
        LiveTVSheetPage(
            title: L10n.string("livetv_sports_preferred_groups", fallback: "Preferred Channel Groups"),
            subtitle: L10n.string("livetv_sports_preferred_groups_sheet",
                                  fallback: "Channels in these groups come first for every game (your country's sports channels, say).")
        ) {
            if groups.isEmpty {
                Text(L10n.string("livetv_sports_no_groups", fallback: "No channel groups yet: add a playlist in Live TV first."))
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
            }
            ForEach(groups, id: \.self) { name in
                SportsCheckRow(title: name,
                               on: settings.preferredGroups.contains(name.lowercased().trimmingCharacters(in: .whitespaces))) {
                    settings.togglePreferredGroup(name)
                }
            }
        }
        .onExitCommand { dismiss() }
    }
}

/// A row with a tick, in Nuvio's settings-row look.
struct SportsCheckRow: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            LiveTVSettingsRows.rowShell(isFocused: focused, accentColor: LiveTVTheme.accent) {
                SportsRowTitle(title: title, subtitle: nil)
                Spacer(minLength: 24)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(on ? LiveTVTheme.accent : .white.opacity(0.4))
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .focusEffectDisabledIfAvailable()
    }
}

/// For a while (Settings → Sports → Icon Preview): the symbols the chips
/// could have, numbered, beside today's emoji (0), as they'd look in the
/// row; focus one to see it chosen. You pick, it goes in, this goes away.
struct SportsIconPreview: View {
    @Environment(\.dismiss) private var dismiss

    /// What a chip is, and the symbols to choose from.
    private struct Row {
        let title: String
        let emoji: String
        let symbols: [String]

        init(_ title: String, _ emoji: String, _ symbols: [String]) {
            self.title = title
            self.emoji = emoji
            self.symbols = symbols
        }
    }

    private static let rows: [Row] = [
        .init("Tables", "🏆", ["list.number", "trophy.fill", "tablecells", "chart.bar.fill", "medal.fill"]),
        .init("My Teams", "", ["star.fill", "heart.fill", "person.2.fill", "star.circle.fill"]),
        .init("Live", "", ["dot.radiowaves.left.and.right", "record.circle", "antenna.radiowaves.left.and.right", "play.circle.fill"]),
        .init("Football", "⚽", ["soccerball", "soccerball.inverse", "figure.soccer", "soccerball.circle.fill"]),
        .init("American Football", "🏈", ["american.football.fill", "figure.american.football", "football.fill", "american.football"]),
        .init("Basketball", "🏀", ["basketball.fill", "figure.basketball", "basketball", "basketball.circle.fill"]),
        .init("Baseball", "⚾", ["baseball.fill", "figure.baseball", "baseball", "baseball.diamond.bases"]),
        .init("Hockey", "🏒", ["hockey.puck.fill", "figure.hockey", "hockey.puck", "figure.ice.hockey"]),
        .init("Racing", "🏁", ["flag.pattern.checkered", "car.side.fill", "flag.checkered", "steeringwheel", "flag.pattern.checkered.2.crossed"]),
        .init("Tennis", "🎾", ["tennisball.fill", "figure.tennis", "tennis.racket", "tennisball"]),
        .init("Golf", "⛳", ["figure.golf", "flag.fill", "figure.golf.circle"]),
        .init("Fighting", "🥊", ["figure.boxing", "figure.martial.arts", "figure.kickboxing", "figure.wrestling"]),
        .init("Rugby", "🏉", ["figure.rugby", "rugbyball.fill", "american.football.professional.fill"]),
        .init("Cricket", "🏏", ["cricket.ball.fill", "figure.cricket", "cricket.ball"]),
        .init("Volleyball", "🏐", ["volleyball.fill", "figure.volleyball", "volleyball"]),
        .init("Handball", "🤾", ["figure.handball", "handball"]),
        .init("Darts", "🎯", ["target", "scope", "dot.scope"]),
        .init("Snooker", "🎱", ["circle.circle.fill", "8.circle.fill", "figure.pool.swim"]),
        .init("Lacrosse", "🥍", ["figure.lacrosse", "figure.field.hockey"]),
        .init("More Sports", "🏅", ["sportscourt.fill", "medal.fill", "figure.run", "trophy.fill"]),
    ]

    var body: some View {
        LiveTVSheetPage(
            title: L10n.string("livetv_sports_icon_preview", fallback: "Icon Preview"),
            subtitle: L10n.string("livetv_sports_icon_preview_sheet",
                                  fallback: "Tell which number you'd like for each chip (0 is today's). Blank ones aren't on this Apple TV.")
        ) {
            ForEach(Self.rows, id: \.title) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.title.uppercased())
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white.opacity(0.5))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            if !row.emoji.isEmpty {
                                numbered(0) { SportsChip(title: row.emoji + " " + row.title, selected: false) {} }
                            }
                            ForEach(Array(row.symbols.enumerated()), id: \.offset) { index, symbol in
                                numbered(index + 1) {
                                    SportsChip(title: row.title, systemImage: symbol, selected: false) {}
                                }
                            }
                        }
                        .padding(.vertical, 14)
                        .padding(.horizontal, 6)
                    }
                    .scrollClipDisabledIfAvailable()
                }
            }
        }
        .onExitCommand { dismiss() }
    }

    private func numbered<Chip: View>(_ number: Int, @ViewBuilder chip: () -> Chip) -> some View {
        VStack(spacing: 6) {
            chip()
            Text("\(number)")
                .font(.system(size: 18, weight: .heavy))
                .foregroundColor(.white.opacity(0.7))
        }
    }
}
