import SwiftUI

/// Settings → Sports (step 17): the Sports page's own place in Settings, as
/// Android's Sports settings: your region, which scores show, the leagues
/// in All Events. (The gear on the Sports page has the same.)
struct SportsSettingsView: View {
    let accentColor: Color
    @ObservedObject private var settings = SportsSettings.shared
    @State private var showsLeagues = false
    @State private var showsTeams = false
    @State private var showsSports = false
    @State private var showsGroups = false
    @State private var showsIcons = false
    @ObservedObject private var apiFootball = SportsAPIFootballStore.shared
    /// What's typed; the saved key itself is never shown.
    @State private var keyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LiveTVSettingsRows.group(
                title: L10n.string("nav_sports", fallback: "Sports"),
                subtitle: L10n.string("livetv_settings_sports_subtitle", fallback: "Live scores, tables and the teams you follow (ESPN, OpenLigaDB)")
            ) {
                LiveTVSettingsRows.choice(
                    title: L10n.string("livetv_sports_region", fallback: "Your Region"),
                    subtitle: L10n.string("livetv_sports_region_detail", fallback: "Which leagues are on at first: a country gets what's on everywhere and its own football."),
                    selection: $settings.region,
                    options: [""] + SportsCatalog.regions.map(\.code),
                    accentColor: accentColor,
                    optionLabel: { code in
                        code.isEmpty
                            ? L10n.format("livetv_settings_calendar_zone_device", fallback: "Apple TV: %@",
                                          SportsCatalog.regionName(SportsCatalog.region(ofCountry: SportsSettings.country)))
                            : SportsCatalog.regionName(code)
                    }
                )
                // Right from the sidebar lands here, the first row.
                .settingsEntryAnchor()
                LiveTVSettingsRows.choice(
                    title: L10n.string("livetv_sports_scores", fallback: "Scores"),
                    subtitle: L10n.string("livetv_sports_scores_detail", fallback: "Hide Live Scores: results of games that are over show, running games don't."),
                    selection: Binding(get: { settings.scoreMode.rawValue },
                                       set: { settings.scoreMode = SportsSettings.ScoreMode(rawValue: $0) ?? .all }),
                    options: SportsSettings.ScoreMode.allCases.map(\.rawValue),
                    accentColor: accentColor,
                    optionLabel: { SportsSettings.ScoreMode(rawValue: $0)?.title ?? $0 }
                )
                LiveTVSettingsRows.toggle(
                    title: L10n.string("livetv_sports_odds", fallback: "Show Betting Odds"),
                    subtitle: L10n.string("livetv_sports_odds_detail", fallback: "The bookmakers' odds by a game (as information, no links)."),
                    isOn: $settings.showsOdds,
                    accentColor: accentColor
                )
                LiveTVSettingsRows.toggle(
                    title: L10n.string("livetv_sports_english_names", fallback: "Team Names in English"),
                    subtitle: L10n.string("livetv_sports_english_names_detail",
                                          fallback: "Off: clubs are named in the Apple TV's language where known (German clubs from OpenLigaDB, others from Wikidata), else as ESPN names them."),
                    isOn: $settings.englishTeamNames,
                    accentColor: accentColor
                )
                LiveTVSettingsRows.action(
                    title: L10n.string("livetv_sports_sports_title", fallback: "Sports"),
                    subtitle: L10n.string("livetv_sports_sports_settings", fallback: "Which sports the Sports page shows, and in which order."),
                    value: L10n.format("livetv_sports_sports_on_format", fallback: "%d on", settings.visibleSports.count),
                    accentColor: accentColor,
                    action: { showsSports = true }
                )
                LiveTVSettingsRows.action(
                    title: L10n.string("livetv_sports_leagues_title", fallback: "Leagues in All Events"),
                    subtitle: L10n.string("livetv_sports_leagues_detail", fallback: "Your region's leagues are on; turn any on or off."),
                    value: L10n.format("livetv_sports_leagues_on_format", fallback: "%d on", settings.shownLeagues.count),
                    accentColor: accentColor,
                    action: { showsLeagues = true }
                )
                LiveTVSettingsRows.action(
                    title: L10n.string("livetv_sports_my_teams_title", fallback: "My Teams"),
                    subtitle: L10n.string("livetv_sports_my_teams_settings", fallback: "The teams you follow: add or remove them, by league."),
                    value: L10n.format("livetv_sports_teams_format", fallback: "%d teams", settings.followed.count),
                    accentColor: accentColor,
                    action: { showsTeams = true }
                )
            }
            channelsGroup
            apiFootballGroup
        }
        .sheet(isPresented: $showsLeagues) { SportsLeaguesPicker() }
        .sheet(isPresented: $showsTeams) { SportsTeamsPicker() }
        .sheet(isPresented: $showsSports) { SportsSportsPicker() }
        .sheet(isPresented: $showsGroups) { SportsChannelGroupsPicker() }
        .sheet(isPresented: $showsIcons) { SportsIconPreview() }
    }

    /// Your channels showing a game (17e): which region's first, which
    /// groups always on top.
    private var channelsGroup: some View {
        LiveTVSettingsRows.group(
            title: L10n.string("livetv_sports_channels_title", fallback: "Channels Showing a Game"),
            subtitle: L10n.string("livetv_sports_channels_subtitle",
                                  fallback: "Found in your own guide and channel names. A game lists your region's channels; the others are one press away.")
        ) {
            LiveTVSettingsRows.choice(
                title: L10n.string("livetv_sports_channels_from", fallback: "Channels From"),
                subtitle: L10n.string("livetv_sports_channels_from_detail",
                                      fallback: "Told by the channel's name or group (\"DE: …\", \"UK | Sports\"). Channels that don't say go with the others."),
                selection: Binding(get: { settings.channelRegion ?? Self.deviceChoice },
                                   set: { settings.channelRegion = $0 == Self.deviceChoice ? nil : $0 }),
                options: [Self.deviceChoice] + SportsChannelRegions.choices.map(\.code),
                accentColor: accentColor,
                optionLabel: { code in
                    code == Self.deviceChoice
                        ? L10n.format("livetv_sports_channels_device_format", fallback: "Apple TV: %@",
                                      SportsChannelRegions.name(SportsChannelRegions.deviceChoice))
                        : SportsChannelRegions.name(code)
                }
            )
            LiveTVSettingsRows.action(
                title: L10n.string("livetv_sports_preferred_groups", fallback: "Preferred Channel Groups"),
                subtitle: L10n.string("livetv_sports_preferred_groups_detail",
                                      fallback: "Their channels come first for every game, whatever their names say."),
                value: settings.preferredGroups.isEmpty ? L10n.string("livetv_none", fallback: "None") : "\(settings.preferredGroups.count)",
                accentColor: accentColor,
                action: { showsGroups = true }
            )
            LiveTVSettingsRows.action(
                title: L10n.string("livetv_sports_icon_preview", fallback: "Icon Preview"),
                subtitle: L10n.string("livetv_sports_icon_preview_detail", fallback: "For a while: the symbols the chips could have, to choose from."),
                value: "", accentColor: accentColor,
                action: { showsIcons = true }
            )
        }
    }

    /// "The Apple TV's" in the choice (not stored).
    private static let deviceChoice = "device"

    /// API-Football (17h): your own free key (api-sports.io) for the 3.
    /// Liga's cards, substitutions, line-ups, stats and top players.
    private var apiFootballGroup: some View {
        LiveTVSettingsRows.group(
            title: "API-Football",
            subtitle: L10n.string("livetv_sports_apifootball_subtitle",
                                  fallback: "Your own free key from api-sports.io (100 requests a day): line-ups, cards, substitutions, stats and top players where ESPN has none (3. Liga). Only what you open is asked, and kept.")
        ) {
            LiveTVSettingsRows.textField(
                title: L10n.string("livetv_sports_apifootball_key", fallback: "API Key"),
                subtitle: apiFootball.hasKey ? L10n.string("livetv_sports_apifootball_saved", fallback: "Saved in the Keychain; type a new one to replace it.")
                                             : L10n.string("livetv_sports_apifootball_get", fallback: "Sign up free at dashboard.api-football.com, then copy the key here."),
                placeholder: apiFootball.hasKey ? "••••••••" : L10n.string("livetv_sports_apifootball_placeholder", fallback: "Key"),
                text: Binding(get: { keyText }, set: { keyText = $0; apiFootball.setKey($0) }),
                status: apiFootball.status, isSecure: true)
            if apiFootball.hasKey {
                LiveTVSettingsRows.action(
                    title: L10n.string("livetv_sports_apifootball_check", fallback: "Check Key"),
                    subtitle: L10n.string("livetv_sports_apifootball_check_detail", fallback: "Your plan and today's requests (doesn't count as one)."),
                    value: apiFootball.remaining.map { L10n.format("livetv_sports_apifootball_left_format", fallback: "%d left today", $0) } ?? "",
                    accentColor: accentColor,
                    action: { Task { await apiFootball.check() } })
                LiveTVSettingsRows.action(
                    title: L10n.string("livetv_sports_apifootball_remove", fallback: "Remove Key"),
                    subtitle: L10n.string("livetv_sports_apifootball_remove_detail", fallback: "Back to ESPN and OpenLigaDB only."),
                    value: "", accentColor: accentColor,
                    action: { keyText = ""; apiFootball.setKey("") })
            }
        }
    }
}
