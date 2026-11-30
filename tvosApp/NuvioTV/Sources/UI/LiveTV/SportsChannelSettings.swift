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

/// The chips' symbols (chosen from the preview, round 16): each with
/// stand-ins for an older tvOS that hasn't it, the first one there is used.
enum SportsSymbols {
    static let tables = pick(["list.number", "trophy.fill"])
    static let myTeams = pick(["star.fill"])
    static let live = pick(["dot.radiowaves.left.and.right", "antenna.radiowaves.left.and.right"])

    private static let bySport: [Sport: String] = Dictionary(uniqueKeysWithValues: Sport.allCases.map { ($0, pick(candidates($0))) })

    static func symbol(_ sport: Sport) -> String { bySport[sport] ?? "sportscourt.fill" }

    private static func candidates(_ sport: Sport) -> [String] {
        switch sport {
        case .football: return ["soccerball", "soccerball.inverse", "figure.soccer"]
        case .americanFootball: return ["american.football.fill", "figure.american.football", "football.fill"]
        case .basketball: return ["basketball.fill", "figure.basketball", "basketball"]
        case .baseball: return ["baseball.fill", "figure.baseball", "baseball"]
        case .hockey: return ["hockey.puck.fill", "figure.hockey", "hockey.puck"]
        case .racing: return ["flag.pattern.checkered", "flag.checkered", "car.side.fill"]
        case .tennis: return ["tennisball.fill", "figure.tennis", "tennisball"]
        case .golf: return ["figure.golf", "flag.fill"]
        case .fighting: return ["figure.boxing", "figure.martial.arts"]
        case .wrestling: return ["figure.wrestling", "figure.boxing"]
        case .rugby, .aussieRules: return ["figure.rugby", "rugbyball.fill", "american.football.fill"]
        case .cricket: return ["cricket.ball.fill", "figure.cricket", "cricket.ball"]
        case .volleyball: return ["volleyball.fill", "figure.volleyball", "volleyball"]
        case .handball, .netball: return ["figure.handball", "handball"]
        case .gaelic: return ["figure.australian.football", "figure.soccer", "soccerball"]
        case .darts: return ["target", "scope"]
        case .snooker: return ["circle.circle.fill", "8.circle.fill"]
        case .lacrosse: return ["figure.lacrosse", "figure.field.hockey"]
        case .other: return ["sportscourt.fill", "medal.fill"]
        }
    }

    /// The first symbol this Apple TV has; a plain one at the end of all.
    private static func pick(_ names: [String]) -> String {
        names.first { UIImage(systemName: $0) != nil } ?? "sportscourt.fill"
    }
}
