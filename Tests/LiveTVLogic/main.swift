// Live TV guide logic tests. Plain Swift (no Xcode, no simulator), so CI runs
// them on Linux in seconds:
//   swiftc tvosApp/NuvioTV/Sources/Core/LiveTV/LiveTVTimeline.swift \
//          Tests/LiveTVLogic/main.swift -o livetv-tests && ./livetv-tests
import Foundation

struct Show: LiveTVTimed, Equatable {
    let title: String
    let start: Date
    let end: Date
}

var failures = 0
var passed = 0

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failures += 1
        print("FAIL (line \(line)): \(message)")
    }
}

/// 2026-11-04 20:00 UTC as the base; minutes from there.
let base = Date(timeIntervalSince1970: 1_793_822_400)
func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
func show(_ title: String, _ from: Double, _ to: Double) -> Show { Show(title: title, start: at(from), end: at(to)) }

// A row: 20:00–20:15 News, 20:15–21:45 Film, gap 21:45–22:00, 22:00–23:00 Late.
let row = [show("News", 0, 15), show("Film", 15, 105), show("Late", 120, 180)]
let limit = at(3 * 24 * 60)

// MARK: floorSlot

check(LiveTVTimeline.floorSlot(at(0)) == at(0), "floor on boundary")
check(LiveTVTimeline.floorSlot(at(29)) == at(0), "floor inside slot")
check(LiveTVTimeline.floorSlot(at(31)) == at(30), "floor second slot")

// MARK: block(at:)

check(LiveTVTimeline.block(at: at(20), in: row).programme?.title == "Film", "inside a programme")
check(LiveTVTimeline.block(at: at(15), in: row).programme?.title == "Film", "on a start boundary")
let gap = LiveTVTimeline.block(at: at(110), in: row)
check(gap.programme == nil && gap.start == at(105) && gap.end == at(120), "gap between two programmes is one block")
let before = LiveTVTimeline.block(at: at(-50), in: row)
check(before.programme == nil && before.start == at(-60) && before.end == at(-30), "before the first listing: half hour slot")
let trimmed = LiveTVTimeline.block(at: at(-10), in: row)
check(trimmed.start == at(-30) && trimmed.end == at(0), "slot trimmed against the next programme")
let after = LiveTVTimeline.block(at: at(190), in: row)
check(after.programme == nil && after.start == at(180) && after.end == at(210), "after the last listing: slot trimmed to its end")
let empty = LiveTVTimeline.block(at: at(40), in: [Show]())
check(empty.start == at(30) && empty.end == at(60), "no listings at all: half hour slots")

// MARK: Moving

var timeline = LiveTVTimeline(now: at(20))
check(timeline.cursor == nil && timeline.windowStart == at(0), "starts on now, window on the slot")
check(timeline.moveRight(in: row, now: at(20), limit: limit), "right from now")
check(timeline.cursor == at(105), "right lands on the gap after the film")
check(timeline.windowStart == at(30), "half a slot from the right edge: the window moves one slot")
timeline.moveRight(in: row, now: at(20), limit: limit)
check(timeline.cursor == at(120), "right again: next programme")
check(timeline.windowStart == at(30), "still far enough from the edge: the window stays")
check(timeline.windowEnd > at(120).addingTimeInterval(LiveTVTimeline.slot / 2), "cursor at least half a slot from the right edge")

check(timeline.moveLeft(in: row, now: at(20)), "left from Late")
check(LiveTVTimeline.block(at: timeline.cursor!, in: row).start == at(105), "left lands on the gap")
let movedBack = timeline.moveLeft(in: row, now: at(20))
check(movedBack, "left from the gap")
check(timeline.cursor == nil, "stepping back onto what's on now rests on now")
check(timeline.windowStart == at(0), "window back on the current slot")
check(!timeline.moveLeft(in: row, now: at(20)), "left on now leaves the grid")

// Right stops at the end of the guide.
var nearEnd = LiveTVTimeline(now: at(20))
check(!nearEnd.moveRight(in: row, now: at(20), limit: at(100)), "no further than the guide's end")
check(nearEnd.cursor == nil, "cursor unchanged at the end")

// MARK: Clock

var ticking = LiveTVTimeline(now: at(20))
check(!ticking.tick(now: at(25)), "same slot: no move")
check(ticking.tick(now: at(31)) && ticking.windowStart == at(30), "window follows the clock on now")
ticking.moveRight(in: row, now: at(31), limit: limit)
check(!ticking.tick(now: at(65)), "browsing ahead: the window stays")

// MARK: Visible blocks

let visible = LiveTVTimeline(now: at(20)).visibleBlocks(in: row)
check(visible.map { $0.programme?.title ?? "-" } == ["News", "Film", "-"], "blocks across the window")
check(visible.first?.start == at(0) && visible.last?.end == at(120), "first and last block")
let later = LiveTVTimeline(now: at(100)).visibleBlocks(in: row)
check(later.map { $0.programme?.title ?? "-" } == ["Film", "-", "Late", "-"], "window 21:30–23:30")
check(later.first?.start == at(15), "a programme that started before the window keeps its real start")
check(LiveTVTimeline(now: at(20)).visibleBlocks(in: [Show]()).count == 4, "empty row: four half hours")

// Overlapping listings don't loop or go backwards.
let overlapping = [show("A", 0, 60), show("B", 30, 90)]
let overlapBlocks = LiveTVTimeline(now: at(0)).visibleBlocks(in: overlapping)
check(zip(overlapBlocks, overlapBlocks.dropFirst()).allSatisfy { $0.end <= $1.start }, "blocks never go backwards")

// MARK: Info panel

let info = LiveTVProgrammeInfo(start: at(15), end: at(105), title: "Film", description: nil)
check(info.isOn(at: at(15)) && !info.isOn(at: at(105)), "on from start, not at end")
check(abs(info.progress(at: at(60)) - 0.5) < 0.0001, "half way")
check(info.progress(at: at(0)) == 0 && info.progress(at: at(200)) == 1, "progress clamped")
check(info.minutesLeft(at: at(33)) == 72, "1 h 12 min left")
check(info.minutesLeft(at: at(104.5)) == 1, "30 s left shows 1 min")
check(info.minutesLeft(at: at(110)) == 0, "over: 0 min")
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
check(LiveTVProgrammeInfo.dayOffset(of: at(180), from: at(0), calendar: utc) == 0, "23:00 is today")
check(LiveTVProgrammeInfo.dayOffset(of: at(300), from: at(0), calendar: utc) == 1, "01:00 is tomorrow")

// MARK: List window (guide over the video)

var window = LiveTVListWindow(rows: 10)
window.follow(5, count: 100)
check(window.range(count: 100) == 0..<10, "inside: no move")
window.follow(9, count: 100)
check(window.range(count: 100) == 1..<11, "bottom row: one row down, the next peeks in")
window.follow(0, count: 100)
check(window.range(count: 100) == 0..<10, "back to the top")
window.follow(99, count: 100)
check(window.range(count: 100) == 90..<100, "wrap to the end: last rows")
window.land(on: 50, count: 100)
check(window.range(count: 100) == 47..<57, "opening: a few rows above")
var short = LiveTVListWindow(rows: 10)
short.follow(4, count: 5)
check(short.range(count: 5) == 0..<5, "short list: all of it")
var stepping = LiveTVListWindow(rows: 10)
var alwaysContext = true
for index in 0..<100 {
    stepping.follow(index, count: 100)
    let range = stepping.range(count: 100)
    if !range.contains(index) || (index < 99 && index == range.upperBound - 1) { alwaysContext = false }
}
check(alwaysContext, "stepping down: on screen, never on the last row before the end")
check(LiveTVListWindow(rows: 10).range(count: 0).isEmpty, "empty list")
var dates = LiveTVListWindow(rows: 10)
dates.begin(at: 40, count: 100)
check(dates.range(count: 100) == 40..<50, "a date: its heading on the top row")
dates.begin(at: 95, count: 100)
check(dates.range(count: 100) == 90..<100, "a date near the end: the last rows")

// MARK: Catch-up

// The row again (20:00 News, 20:15–21:45 Film, 22:00 Late), now 21:00 on Film.
var past = LiveTVTimeline(now: at(60))
let earliest = at(-60)
check(past.moveLeft(in: row, now: at(60), earliest: earliest), "catch-up: left from now goes back")
check(LiveTVTimeline.block(at: past.cursorTime(now: at(60)), in: row).programme?.title == "News", "onto News")
check(past.windowStart <= at(0), "the window follows into the past")
check(past.moveLeft(in: row, now: at(60), earliest: earliest), "before News: the slot before the first listing")
check(!past.moveLeft(in: row, now: at(60), earliest: at(-10)), "nothing before the earliest: leaves the grid")
check(past.cursor == nil, "and rests on now again")
var noArchive = LiveTVTimeline(now: at(60))
check(!noArchive.moveLeft(in: row, now: at(60)), "without catch-up Left on now still leaves")

check(LiveTVCatchup.isAvailable(start: at(0), archiveDays: 1, now: at(60)), "an hour ago, one day archive")
check(!LiveTVCatchup.isAvailable(start: at(0), archiveDays: 0, now: at(60)), "no archive")
check(!LiveTVCatchup.isAvailable(start: at(90), archiveDays: 3, now: at(60)), "not started yet")
check(!LiveTVCatchup.isAvailable(start: at(-3000), archiveDays: 1, now: at(60)), "older than the archive")
check(LiveTVCatchup.earliest(archiveDays: 7, now: at(60)) == at(60 - 24 * 60), "the guide keeps 24 h back")
check(LiveTVCatchup.earliest(archiveDays: 0, now: at(60)) == nil, "no archive, no past")

let berlin = TimeZone(identifier: "Europe/Berlin")!
// 2026-11-04 20:00 UTC is 21:00 in Berlin.
check(LiveTVCatchup.stamp(at(0), in: berlin) == "2026-11-04:21-00", "server time")
let links = LiveTVCatchup.xtreamURLs(
    server: "http://example.test:8080", username: "user", password: "p+ss", streamID: 42,
    start: at(15), end: at(105), now: at(200), fileExtension: "m3u8", serverTimeZone: berlin)
check(links.first?.absoluteString == "http://example.test:8080/timeshift/user/p%2Bss/90/2026-11-04:21-15/42.m3u8", "timeshift link first")
check(links.count > 1 && links[1].absoluteString.hasSuffix("/42.ts"), "then the other extension")
check(links.contains { $0.absoluteString.contains("timeshift.php?") && $0.absoluteString.contains("password=p%2Bss") }, "timeshift.php form")
check(!links.contains { $0.absoluteString.contains("2026-11-04:20-15") }, "server zone known: no other-clock guess")
let onAir = LiveTVCatchup.xtreamURLs(
    server: "http://example.test", username: "u", password: "p", streamID: 1,
    start: at(15), end: at(105), now: at(45), fileExtension: "ts", serverTimeZone: nil)
check(onAir.contains { $0.absoluteString.contains("/30/") }, "on air: the aired 30 minutes")
check(Set(onAir.map(\.absoluteString)).count == onAir.count, "no link twice")

// MARK: Reminders

func reminder(_ channel: Int, _ minutes: Double, _ title: String = "Show") -> LiveTVReminder {
    LiveTVReminder(channelID: channel, channelName: "Ch \(channel)", title: title, start: at(minutes))
}
var reminders = LiveTVReminderList()
check(reminders.toggle(reminder(1, 60, "Late")), "toggle sets a reminder")
check(reminders.toggle(reminder(2, 30, "Early")), "a second one")
check(reminders.items.map(\.title) == ["Early", "Late"], "sorted by start")
check(reminders.contains(channelID: 1, start: at(60)), "found by channel and start")
check(!reminders.contains(channelID: 1, start: at(30)), "not another start")
check(!reminders.toggle(reminder(1, 60)), "toggle again cancels it")
check(reminders.items.count == 1, "one left")
// Due a minute before, until ten minutes after; shown ones not again.
check(reminders.due(now: at(28.5), shown: []) == nil, "not due 90 s before")
check(reminders.due(now: at(29), shown: [])?.title == "Early", "due a minute before")
check(reminders.due(now: at(39.9), shown: [])?.title == "Early", "still due just under ten minutes after")
check(reminders.due(now: at(40), shown: []) == nil, "not ten minutes after")
check(reminders.due(now: at(30), shown: [reminder(2, 30).id]) == nil, "shown already")
check(reminders.upcoming(now: at(35)).count == 1, "upcoming while it can still show")
check(reminders.upcoming(now: at(41)).isEmpty, "not upcoming after that")
// Dropped half an hour after the start.
check(!reminders.prune(now: at(60)), "kept 30 minutes after")
check(reminders.prune(now: at(60.5)), "dropped after that")
check(reminders.items.isEmpty, "empty")

// MARK: Guide matching (step 8a)

check(LiveTVEPGMatch.normalize("DE: Sky Cinema Action HD") == "skycinemaaction", "prefix and quality go")
check(LiveTVEPGMatch.normalize("Das Erste (FHD)") == "daserste", "brackets go")
check(LiveTVEPGMatch.normalize("UK| BBC One [backup]") == "bbcone", "| prefix and [..] go")
check(LiveTVEPGMatch.normalize("ProSieben 4K") == "prosieben", "4K goes")
check(LiveTVEPGMatch.idName("DasErste.de") == "daserste", "id: country end goes")
check(LiveTVEPGMatch.idName("GloboSP.br") == "globosp", "id: .br goes")

func ref(_ id: Int, _ epg: String?, _ name: String) -> LiveTVEPGChannelRef {
    LiveTVEPGChannelRef(streamID: id, epgID: epg, name: name)
}
var picker = LiveTVEPGMatch.Picker(channels: [
    ref(1, "DasErste.de", "DE: Das Erste HD"),   // id
    ref(2, nil, "ZDF HD"),                       // name
    ref(3, "wrong.id", "Sky Sport 1"),           // wrong id: name
    ref(4, nil, "Nothing Like It"),              // none
    ref(5, nil, "RTL"),                          // by hand
    ref(6, "daserste.de", "Das Erste"),          // by hand: no guide
], overrides: [5: "rtl.manual", 6: ""])
check(picker.saw(guideID: "daserste.de", names: ["Das Erste"]), "id match kept")
check(picker.saw(guideID: "zdf.de", names: ["ZDF"]), "name match kept")
check(picker.saw(guideID: "skysport1.de", names: ["Sky Sport 1 HD"]), "name match despite wrong id")
check(picker.saw(guideID: "zdf.backup", names: ["ZDF"]), "second name match kept")
check(picker.saw(guideID: "rtl.manual", names: ["Something else"]), "manual kept")
check(!picker.saw(guideID: "other.tv", names: ["Other"]), "nobody's: not kept")
let all: Set = ["daserste.de", "zdf.de", "skysport1.de", "zdf.backup", "rtl.manual"]
let guideLinks = picker.links(listed: all)
check(guideLinks[1] == "daserste.de", "by id")
check(guideLinks[2] == "zdf.de", "by name, the first")
check(guideLinks[3] == "skysport1.de", "by name when the id isn't in the guide")
check(guideLinks[4] == nil, "no match")
check(guideLinks[5] == "rtl.manual", "by hand wins")
check(guideLinks[6] == nil, "by hand: no guide")
check(picker.links(listed: all.subtracting(["zdf.de"]))[2] == "zdf.backup", "only guide channels with programmes")

// MARK: Several guides (step 9)

check(LiveTVEPGMatch.isPlaceholder(" No Information. "), "placeholder title")
check(!LiveTVEPGMatch.isPlaceholder("Tagesschau"), "real title")
var stat = LiveTVEPGMatch.ChannelStat()
for _ in 0..<8 { stat.add(stop: 100, placeholder: true) }
stat.add(stop: 50, placeholder: false); stat.add(stop: 50, placeholder: false)
check(!stat.isReal && stat.lastStop == 100, "80 % placeholders: not real")
stat.add(stop: 50, placeholder: false)
check(stat.isReal, "under 80 %: real")

let extraKey = LiveTVEPGSourceRules.key(sourceID: "xabc", guideID: "ZDF.de")
check(extraKey == "xabc|zdf.de", "added guide key")
check(LiveTVEPGSourceRules.key(sourceID: "", guideID: "ZDF.de") == "zdf.de", "provider key as it was")
check(LiveTVEPGSourceRules.guideID(fromKey: extraKey) == "zdf.de", "id back from key")
check(LiveTVEPGSourceRules.guideID(fromKey: "zdf.de") == "zdf.de", "provider id stays")

let hour: Int64 = 3600
let nowTime: Int64 = 1_000_000
var multi = LiveTVEPGMatch.Picker(channels: [
    ref(1, nil, "ZDF"),          // added guide goes further ahead
    ref(2, nil, "Arte"),         // provider real, added placeholders
    ref(3, "kika.de", "KiKA"),   // id in the provider's, name in the added one
    ref(4, nil, "3sat"),         // same in both: added guide first
    ref(5, nil, "Phoenix"),      // by hand in the added guide
], overrides: [5: "xabc|phoenix.tv"])
// Added guide (place 0), then the provider's (place 1).
check(multi.saw(key: "xabc|zdf.de", id: "zdf.de", names: ["ZDF"], guide: 0), "added: name")
check(multi.saw(key: "xabc|arte.fr", id: "arte.fr", names: ["Arte"], guide: 0), "added: arte")
check(multi.saw(key: "xabc|kika", id: "kika", names: ["KiKA"], guide: 0), "added: kika by name")
check(multi.saw(key: "xabc|3sat", id: "3sat", names: ["3sat"], guide: 0), "added: 3sat")
check(multi.saw(key: "xabc|phoenix.tv", id: "phoenix.tv", names: ["Something"], guide: 0), "added: by hand")
check(multi.saw(key: "zdf.de", id: "zdf.de", names: ["ZDF"], guide: 1), "provider: zdf")
check(multi.saw(key: "arte.de", id: "arte.de", names: ["Arte"], guide: 1), "provider: arte")
check(multi.saw(key: "kika.de", id: "kika.de", names: ["KiKA"], guide: 1), "provider: kika by id")
check(multi.saw(key: "3sat.de", id: "3sat.de", names: ["3sat"], guide: 1), "provider: 3sat")
check(!multi.saw(key: "phoenix.de", id: "phoenix.de", names: ["Phoenix"], guide: 1), "chosen by hand: no automatic match")
func stats(_ count: Int, placeholders: Int = 0, aheadHours: Int64) -> LiveTVEPGMatch.ChannelStat {
    LiveTVEPGMatch.ChannelStat(count: count, placeholders: placeholders, lastStop: nowTime + aheadHours * hour)
}
let multiLinks = multi.links(stats: [
    "xabc|zdf.de": stats(40, aheadHours: 72), "zdf.de": stats(20, aheadHours: 24),
    "xabc|arte.fr": stats(10, placeholders: 10, aheadHours: 72), "arte.de": stats(20, aheadHours: 24),
    "xabc|kika": stats(20, aheadHours: 24), "kika.de": stats(20, aheadHours: 24),
    "xabc|3sat": stats(20, aheadHours: 24), "3sat.de": stats(20, aheadHours: 24),
    "xabc|phoenix.tv": stats(1, placeholders: 1, aheadHours: 1), "phoenix.de": stats(20, aheadHours: 72),
], now: nowTime)
check(multiLinks[1] == "xabc|zdf.de", "further ahead wins")
check(multiLinks[2] == "arte.de", "real listings beat placeholders")
check(multiLinks[3] == "kika.de", "id match beats name match")
check(multiLinks[4] == "xabc|3sat", "a tie: the added guide first")
check(multiLinks[5] == "xabc|phoenix.tv", "by hand wins over everything")

check(LiveTVEPGSourceRules.shiftLabel(0) == "None", "no shift")
check(LiveTVEPGSourceRules.shiftLabel(90) == "+1:30 h", "+90 min")
check(LiveTVEPGSourceRules.shiftLabel(-30) == "−0:30 h", "−30 min")
check(LiveTVEPGSourceRules.shiftChoices.count == 97 && LiveTVEPGSourceRules.shiftChoices.contains(0)
      && LiveTVEPGSourceRules.shiftChoices.first == -1440 && LiveTVEPGSourceRules.shiftChoices.last == 1440,
      "shift choices: a day either way in half hours")
check(LiveTVEPGSourceRules.host(of: " http://epg.example.test/guide.xml.gz ") == "epg.example.test", "host")
let feedA = LiveTVGuideFeed(sourceID: "xabc", name: "A", url: URL(string: "http://a.test/e.xml")!, shiftMinutes: 0)
let feedB = LiveTVGuideFeed(sourceID: "xabc", name: "A", url: URL(string: "http://a.test/e.xml")!, shiftMinutes: 60)
check(LiveTVEPGSourceRules.fingerprint([feedA]) != LiveTVEPGSourceRules.fingerprint([feedB]), "shift changes the fingerprint")
check(!LiveTVEPGSourceRules.fingerprint([feedA]).contains("a.test"), "no link in the fingerprint")

// Step 13: a source's own guide in lower case, and only the sources' own
// guides read again when one comes or goes.
let ownKey = LiveTVEPGSourceRules.key(sourceID: "builtin:AB12-CD", guideID: "ARD.de")
check(ownKey == "builtin:ab12-cd|ard.de", "own guide key in lower case")
check(LiveTVEPGSourceRules.guideID(fromKey: ownKey) == "ard.de", "id back from an own guide's key")
check(LiveTVEPGSourceRules.sourceID(ofKey: ownKey) == "builtin:ab12-cd", "own guide from its key")
check(LiveTVEPGSourceRules.sourceID(ofKey: "xabc|zdf.de") == "xabc", "added guide from its key")
check(LiveTVEPGSourceRules.sourceID(ofKey: "zdf.de") == "", "first source's guide from its key")
check(LiveTVEPGSourceRules.isBuiltIn(sourceID: "") && LiveTVEPGSourceRules.isBuiltIn(sourceID: "builtin:x#2"), "own guides")
check(!LiveTVEPGSourceRules.isBuiltIn(sourceID: "xabc"), "added guide is not own")
let own0 = LiveTVGuideFeed(sourceID: "", name: "P", url: URL(string: "http://p.test/xmltv.php")!, shiftMinutes: 0, slot: 0)
let own1 = LiveTVGuideFeed(sourceID: "builtin:b1", name: "Q", url: URL(string: "http://q.test/xmltv.php")!, shiftMinutes: 0, slot: 1)
let printBoth = LiveTVEPGSourceRules.fingerprint([feedA, own0, own1])
let printFirst = LiveTVEPGSourceRules.fingerprint([feedA, own0])
let added = LiveTVEPGSourceRules.change(from: printFirst, to: printBoth)
check(added?.added == ["builtin:b1"] && added?.removed.isEmpty == true, "a source added: only its guide")
let removed = LiveTVEPGSourceRules.change(from: printBoth, to: printFirst)
check(removed?.removed == ["builtin:b1"] && removed?.added.isEmpty == true, "a source off: only its guide goes")
let firstOff = LiveTVEPGSourceRules.change(from: printBoth, to: LiveTVEPGSourceRules.fingerprint([feedA, own1]))
check(firstOff?.removed == [""], "the first source off")
check(LiveTVEPGSourceRules.change(from: printFirst, to: LiveTVEPGSourceRules.fingerprint([feedB, own0])) == nil,
      "an added guide changed: everything again")
check(LiveTVEPGSourceRules.change(from: LiveTVEPGSourceRules.fingerprint([own0]), to: printFirst) == nil,
      "an added guide new: everything again")

check(LiveTVEPGSourceRules.gzipHeaderLength([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3, 0xaa]) == 10, "plain gzip header")
let named: [UInt8] = [0x1f, 0x8b, 8, 0x08, 0, 0, 0, 0, 0, 3] + Array("epg.xml".utf8) + [0, 0xaa]
check(LiveTVEPGSourceRules.gzipHeaderLength(named) == 18, "gzip header with a file name")
check(LiveTVEPGSourceRules.gzipHeaderLength(Array("<?xml".utf8)) == nil, "not gzip")
check(!LiveTVEPGSourceRules.isGzip(Array("<tv>".utf8)), "xml isn't gzip")

// MARK: Channel names (step 10a)

check(LiveTVNameCleaner.terms(" HD, FHD ,HD, ,24/7") == ["24/7", "FHD", "HD"], "terms: trimmed, no doubles, longest first")
let cleaner = LiveTVNameCleaner.Cleaner(terms: LiveTVNameCleaner.terms("USA, US, UK, 24/7, FHD, HD"))
func cleaned(_ name: String, _ expected: String) {
    let result = cleaner.clean(name)
    check(result == expected, "clean \"\(name)\" -> \"\(result)\", expected \"\(expected)\"")
}
cleaned("USA: ESPN HD", "ESPN")
cleaned("USA Network", "USA Network")
cleaned("Sky Cinema FHD", "Sky Cinema")
cleaned("|UK| BBC One", "BBC One")
cleaned("Discovery", "Discovery")
cleaned("Music HD", "Music")
cleaned("HD", "HD")
cleaned("Movies 24/7", "Movies")
cleaned("[US] Fox News", "Fox News")
cleaned("  KiKA  ", "KiKA")
let tags = LiveTVNameCleaner.Cleaner(terms: LiveTVNameCleaner.terms(LiveTVNameCleaner.common))
check(tags.clean("ARD ᴴᴰ") == "ARD", "superscript tag stuck on")
check(LiveTVNameCleaner.Cleaner(terms: []).clean(" ZDF ") == " ZDF ", "no words: name untouched")

let usaList = ["USA ESPN", "USA CNN", "USA HBO", "USA FOX", "USA ABC", "USA Network"]
check(LiveTVNameCleaner.spacePrefixes(names: usaList, terms: ["USA", "HD"]) == ["usa"], "space prefix used by 5+ channels")
check(LiveTVNameCleaner.spacePrefixes(names: Array(usaList.prefix(4)), terms: ["USA"]).isEmpty, "fewer than 5: no space prefix")
let usa = LiveTVNameCleaner.Cleaner(terms: ["USA"], names: usaList)
check(usa.clean("USA CNN") == "CNN", "space prefix off")
check(usa.clean("USA USA Network") == "USA Network", "space prefix off only once")

var nameEdits = LiveTVNameEdits()
check(nameEdits.isEmpty, "no edits")
nameEdits.channelNames = [1: "Mine"]
nameEdits.removals = "HD"
let shownNames = nameEdits.channelDisplayNames([(id: 1, name: "ZDF HD"), (id: 2, name: "ARD HD"), (id: 3, name: "KiKA")])
check(shownNames == [1: "Mine", 2: "ARD"], "rename first, then cleanup, unchanged left out")
nameEdits.groupNames = ["g1": "News"]
let groupCleaner = LiveTVNameCleaner.Cleaner(terms: ["DE"])
check(nameEdits.groupDisplayName(id: "g1", name: "DE | Nachrichten", cleaner: groupCleaner) == "News", "group rename wins")
check(nameEdits.groupDisplayName(id: "g2", name: "DE | Sport", cleaner: groupCleaner) == "DE | Sport", "group cleanup off")
nameEdits.cleanGroups = true
check(nameEdits.groupDisplayName(id: "g2", name: "DE | Sport", cleaner: groupCleaner) == "Sport", "group cleanup on")

var resets = LiveTVNameEdits()
check(resets.channelRename("ZDF", providerName: "ZDF") == nil, "back to the provider's name: nothing kept")
check(resets.channelRename("  ", providerName: "ZDF") == nil, "empty: nothing kept")
check(resets.channelRename("Zweites", providerName: "ZDF") == "Zweites", "a real rename is kept")
resets.removals = "HD"
check(resets.channelRename("ZDF", providerName: "ZDF") == nil, "cleanup can't change it: nothing kept")
check(resets.channelRename("ZDF HD", providerName: "ZDF HD") == "ZDF HD", "cleanup would change it: kept whole")
resets.removals = "DE"
check(resets.channelRename("DE ZDF", providerName: "DE ZDF") == "DE ZDF", "maybe a space prefix: kept whole")
check(resets.groupRename("DE | Sport", providerName: "DE | Sport") == nil, "group cleanup off: nothing kept")
resets.cleanGroups = true
check(resets.groupRename("DE | Sport", providerName: "DE | Sport") == "DE | Sport", "group cleanup on: kept whole")
check(resets.groupRename("Sport", providerName: "DE | Sport") == nil, "the cleaned name: nothing kept")

// MARK: Your order (step 10b)

let natural = [1, 2, 3, 4, 5]
check(LiveTVListOrder.ordered(natural, saved: nil, id: { $0 }) == natural, "no order: as it is")
check(LiveTVListOrder.ordered(natural, saved: [3, 1], id: { $0 }) == [3, 4, 5, 1, 2], "unsaved wait behind the saved one above")
check(LiveTVListOrder.ordered(natural, saved: [9, 2], id: { $0 }) == [1, 2, 3, 4, 5], "gone ones skipped, new ones on top stay on top")
check(LiveTVListOrder.ordered(natural, saved: [5, 4, 3, 2, 1, 1], id: { $0 }) == [5, 4, 3, 2, 1], "all saved, doubles once")
check(LiveTVListOrder.ordered(["a", "b", "c"], saved: ["c"], id: { $0 }) == ["a", "b", "c"], "saved last: same as before")
check(LiveTVListOrder.move(["a", "b", "c", "d"], from: 0, to: 2) == ["b", "c", "a", "d"], "move down takes the place")
check(LiveTVListOrder.move(["a", "b", "c", "d"], from: 3, to: 0) == ["d", "a", "b", "c"], "move up takes the place")
check(LiveTVListOrder.move(["a", "b"], from: 0, to: 5) == ["a", "b"], "out of range: unchanged")

// MARK: Your groups (step 10c)

var mine = LiveTVCustomGroups.create([], name: "  ", id: "custom:a")
check(mine.count == 1 && mine[0].name == LiveTVCustomGroups.fallbackName, "empty name: My Group")
mine = LiveTVCustomGroups.create(mine, name: " Sport ", id: "custom:b")
check(mine[1].name == "Sport", "name trimmed")
mine = LiveTVCustomGroups.add(mine, id: "custom:b", channel: 7)
mine = LiveTVCustomGroups.add(mine, id: "custom:b", channel: 3)
mine = LiveTVCustomGroups.add(mine, id: "custom:b", channel: 7)
check(mine[1].channelIDs == [7, 3], "added at the end, once")
check(mine[0].channelIDs.isEmpty, "other group untouched")
mine = LiveTVCustomGroups.add(mine, id: "custom:b", channel: 9)
mine = LiveTVCustomGroups.setOrder(mine, id: "custom:b", shown: [9, 7])
check(mine[1].channelIDs == [9, 7, 3], "reordered; the one not shown kept at the end")
mine = LiveTVCustomGroups.setOrder(mine, id: "custom:b", shown: [5, 3, 3, 9])
check(mine[1].channelIDs == [3, 9, 7], "not yours and doubles ignored")
mine = LiveTVCustomGroups.remove(mine, id: "custom:b", channel: 9)
check(mine[1].channelIDs == [3, 7], "removed")
check(LiveTVCustomGroups.rename(mine, id: "custom:b", to: " ")[1].name == "Sport", "empty rename keeps the name")
check(LiveTVCustomGroups.rename(mine, id: "custom:b", to: "News")[1].name == "News", "renamed")
mine = LiveTVCustomGroups.delete(mine, id: "custom:a")
check(mine.map(\.id) == ["custom:b"], "deleted")
check(LiveTVCustomGroup.isCustom("custom:b") && !LiveTVCustomGroup.isCustom("__all__") && !LiveTVCustomGroup.isCustom("12"), "custom ids")

// MARK: Parental controls (step 11)

check(LiveTVParental.isAdult("XXX Movies") && LiveTVParental.isAdult("For Adults") && LiveTVParental.isAdult("Kino 18+"), "adult names")
check(LiveTVParental.isAdult("+18 Night") && LiveTVParental.isAdult("NSFW"), "adult names, more")
check(!LiveTVParental.isAdult("Sport") && !LiveTVParental.isAdult("Sussex News") && !LiveTVParental.isAdult("Kids 18"), "not adult")
check(LiveTVParental.isValidPin("1234") && LiveTVParental.isValidPin("12345678"), "valid PINs")
check(!LiveTVParental.isValidPin("123") && !LiveTVParental.isValidPin("123456789") && !LiveTVParental.isValidPin("12a4") && !LiveTVParental.isValidPin("１２３４"), "invalid PINs")
let parentalGroups: [(id: String, name: String)] = [("1", "Sport"), ("2", "XXX"), ("3", "News")]
check(LiveTVParental.lockedIDs(groups: parentalGroups, locked: ["3"], lockAdult: true, unlocked: [], enabled: false).isEmpty, "no PIN: nothing locked")
check(LiveTVParental.lockedIDs(groups: parentalGroups, locked: ["3"], lockAdult: true, unlocked: [], enabled: true) == ["2", "3"], "locked by you and by name")
check(LiveTVParental.lockedIDs(groups: parentalGroups, locked: ["3"], lockAdult: false, unlocked: [], enabled: true) == ["3"], "automatic lock off")
check(LiveTVParental.lockedIDs(groups: parentalGroups, locked: ["3"], lockAdult: true, unlocked: ["2"], enabled: true) == ["3"], "unlocked stays open")
check(LiveTVParental.lockout(afterFailures: 4) == 0 && LiveTVParental.lockout(afterFailures: 5) == 30, "wait after 5 wrong PINs")
check(LiveTVParental.lockout(afterFailures: 6) == 60 && LiveTVParental.lockout(afterFailures: 30) == 900, "wait doubles, at most 15 min")

// MARK: VOD (step 12a)

check(OnDemandTitle.key("EN - Dune (2021)", tags: ["en"]) == "dune", "learned tag, year in brackets off")
check(OnDemandTitle.key("|DE| Der Pate") == "derpate", "pipe tag off")
check(OnDemandTitle.key("Dune 2021 4K") == "dune", "year and quality off")
check(OnDemandTitle.key("1917") == "1917", "a year alone is the title")
check(OnDemandTitle.key("Nf - Dune") == "nfdune", "a tag not learned and not like one stays")
check(OnDemandTitle.yearInName("Dune (2021)") == 2021 && OnDemandTitle.yearInName("Dune 2021") == 2021, "year in name")
check(OnDemandTitle.yearInName("1917") == nil && OnDemandTitle.yearInName("2001: A Space Odyssey") == nil, "titles are no years")
check(OnDemandTitle.year(field: "2021-10-22") == 2021 && OnDemandTitle.year(field: nil) == nil && OnDemandTitle.year(field: "abc") == nil, "year field")
let tagNames = (0..<20).map { "EN - Film \($0)" } + ["NF: One", "NF: Two"]
check(OnDemandTitle.learnTags(tagNames) == ["en"], "tags learned from 15+ names only")
check(OnDemandTitle.quality("Dune 4K") == "4K" && OnDemandTitle.quality("Dune FHD") == "1080p" && OnDemandTitle.quality("Dune") == nil, "quality from name")

func vod(_ id: Int, _ name: String, tmdb: Int? = nil, year: Int? = nil) -> OnDemandItem {
    OnDemandItem(kind: .movie, id: id, name: name, key: OnDemandTitle.key(name), categoryID: "1", ext: "mkv", tmdb: tmdb, year: year)
}
let vods = [vod(1, "Dune", tmdb: 438631, year: 2021), vod(2, "Dune 4K", year: 2021), vod(3, "Dune", tmdb: 841, year: 1984), vod(4, "Dune", year: 2020)]
check(OnDemandMatch.copies(of: vods, name: "Dune", year: 2021, tmdb: 438631).map(\.id) == [1], "by TMDB id first")
check(OnDemandMatch.copies(of: vods, name: "Dune", year: 2021, tmdb: nil).map(\.id) == [2, 1, 4], "by name, year within one, 4K first")
check(OnDemandMatch.copies(of: vods, name: "Dune", year: 2021, tmdb: 999).map(\.id) == [2, 4], "another TMDB id is another title")
check(OnDemandMatch.copies(of: vods, name: "Arrival", year: 2016, tmdb: nil).isEmpty, "no match")

let episodeList = [
    OnDemandEpisode(id: 11, season: 1, episode: 1, ext: "mkv", title: "A"),
    OnDemandEpisode(id: 12, season: 1, episode: 2, ext: "mkv", title: "B"),
]
check(OnDemandMatch.episode(episodeList, season: 1, episode: 2)?.id == 12, "episode by season and number")
check(OnDemandMatch.episode(episodeList, season: 3, episode: 2)?.id == 12, "one season only: number alone")
check(OnDemandMatch.episode(episodeList + [OnDemandEpisode(id: 21, season: 2, episode: 1, ext: "mp4", title: "C")], season: 3, episode: 2) == nil, "several seasons: exact only")

let seriesJSON = #"{"episodes": {"2": [{"id": "21", "episode_num": 1, "container_extension": "mkv", "title": "C"}], "1": [{"id": 11, "season": "1", "episode_num": "1"}]}}"#
let parsedEpisodes = OnDemandParse.episodes(Data(seriesJSON.utf8))
check(parsedEpisodes.map(\.id) == [11, 21] && parsedEpisodes[0].ext == "mp4" && parsedEpisodes[1].season == 2, "series info parsed, sorted")

let listJSON = #"[{"stream_id": "5", "name": "Dune (2021)", "category_id": 7, "container_extension": "mkv", "tmdb": "438631"}, {"stream_id": 6, "name": "", "title": "Arrival", "year": "", "releaseDate": "2016-11-10", "tmdb": "0"}, {"name": "no id"}]"#
let parsedItems = OnDemandParse.items(Data(listJSON.utf8), kind: .movie) ?? []
check(parsedItems.count == 2, "entries without id left out")
check(parsedItems.first?.id == 5 && parsedItems.first?.tmdb == 438631 && parsedItems.first?.year == 2021 && parsedItems.first?.categoryID == "7" && parsedItems.first?.key == "dune", "numbers as strings, year from name")
check(parsedItems.last?.name == "Arrival" && parsedItems.last?.tmdb == nil && parsedItems.last?.year == 2016 && parsedItems.last?.ext == nil, "title fallback, tmdb 0 ignored, first non-empty year field")

// MARK: VOD page and Home row (step 12b)

check(OnDemandID.make(.movie, 5) == "ondemand:movie:5" && OnDemandID.episode(seriesID: 7, season: 1, episode: 2) == "ondemand:series:7:1:2", "ids")
let parsedID = OnDemandID.parse("ondemand:series:7:1:2")
check(parsedID?.kind == .series && parsedID?.id == 7 && parsedID?.season == 1 && parsedID?.episode == 2, "episode id parsed")
check(OnDemandID.parse("ondemand:movie:5")?.season == nil && OnDemandID.parse("tt123") == nil && OnDemandID.parse("ondemand:book:1") == nil, "title ids, others")
check(OnDemandTitle.searchName("EN - Dune (2021) 4K", tags: ["en"]) == "Dune", "search name: tag, year, quality off")
check(OnDemandTitle.searchName("|DE| Der Pate 1972") == "Der Pate", "search name: pipe tag, year at the end")
check(OnDemandTitle.searchName("1917") == "1917", "search name: a year alone stays")
let found: [(id: String, name: String, year: Int?)] = [("tt1", "Dune", 1984), ("tt2", "Dune", 2021), ("tt3", "Dune: Part Two", 2024)]
check(OnDemandMatch.pick(found, key: "dune", year: 2021) == "tt2", "closest year")
check(OnDemandMatch.pick(found, key: "dune", year: 2010) == nil, "year too far")
check(OnDemandMatch.pick(found, key: "dune", year: nil) == "tt1", "no year: first of that name")
check(OnDemandMatch.pick(found, key: "arrival", year: 2016) == nil, "other name")

// MARK: VOD search and duplicates (step 12c)

check(OnDemandTitle.searchWords("The Dark Knight 2008") == ["the", "dark", "knight"], "search words: year off")
check(OnDemandTitle.searchWords("Dune 4K") == ["dune"], "search words: quality off")
check(OnDemandTitle.searchWords("1917") == ["1917"], "search words: a year alone stays")
check(OnDemandTitle.searchWords("  ") == [], "search words: nothing")
func vod12c(_ id: Int, _ name: String, tmdb: Int? = nil, year: Int? = nil, kind: OnDemandKind = .movie) -> OnDemandItem {
    OnDemandItem(kind: kind, id: id, name: name, key: OnDemandTitle.key(name), categoryID: "1", ext: "mkv", tmdb: tmdb, year: year)
}
var dedupe = OnDemandDedupe()
let copies12c = [vod12c(1, "Dune 4K", tmdb: 438631, year: 2021), vod12c(2, "Dune", tmdb: 438631, year: 2021),
                 vod12c(3, "Dune", year: 1984), vod12c(4, "Dune HD", year: 2021), vod12c(5, "Dune", kind: .series), vod12c(6, "Arrival", year: 2016)]
check(dedupe.filter(copies12c).map(\.id) == [1, 3, 5, 6], "dedupe: same TMDB id, same name and year; other years and kinds stay")
var noYear = OnDemandDedupe()
check(noYear.filter([vod12c(1, "Heat"), vod12c(2, "Heat", year: 1995)]).map(\.id) == [1], "dedupe: no year matches any year")
var keepsLater = OnDemandDedupe()
_ = keepsLater.filter([vod12c(1, "Up", year: 2009)])
check(keepsLater.filter([vod12c(2, "Up 4K", year: 2009), vod12c(3, "Cars", year: 2006)]).map(\.id) == [3], "dedupe: across pages")
let known12c: [(name: String, year: Int?, tmdb: Int?)] = [("Dune", 2021, nil), ("Arrival", nil, 329865)]
let only = OnDemandSearchMatch.providerOnly(
    [vod12c(1, "Dune", year: 2022), vod12c(2, "Dune", year: 1984), vod12c(3, "Arrival 2016", tmdb: 329865), vod12c(4, "Local Show")],
    known: known12c)
check(only.map(\.id) == [2, 4], "provider only: year within one and TMDB id count as known")
let movies12c = (1...30).map { vod12c($0, "M\($0)") }
let series12c = (100...104).map { vod12c($0, "S\($0)", kind: .series) }
let mixed = OnDemandSearchMatch.mix(movies: movies12c, series: series12c, limit: 20)
check(mixed.count == 20 && mixed.filter { $0.kind == .series }.count == 5, "mix: all series fit, movies fill up")
check(OnDemandSearchMatch.mix(movies: movies12c, series: (100...140).map { vod12c($0, "S\($0)", kind: .series) }, limit: 20)
    .filter { $0.kind == .movie }.count == 10, "mix: half each when both are long")

// MARK: VOD tags, languages, versions (step 12c)

check(OnDemandTitle.key("4K-NF - GOAT (2026)") == "goat", "tag-like: quality and service")
check(OnDemandTitle.key("4K-AR: GOAT (2026)") == "goat" && OnDemandTitle.key("4K-FR-HDR - Goat (2025)") == "goat", "tag-like: language with colon or dash")
check(OnDemandTitle.key("EN - Dune") == "dune" && OnDemandTitle.searchName("DE - Der Pate (1972)") == "Der Pate", "tag-like: language codes")
check(OnDemandTitle.key("CSI: Miami") == "csimiami" && OnDemandTitle.key("FBI: Most Wanted") == "fbimostwanted", "capitals alone are no tag")
check(OnDemandTitle.key("Mission: Impossible - Fallout") == "missionimpossiblefallout", "titles with separators stay")
check(OnDemandLanguage.code(name: "4K-AR: GOAT (2026)", category: "NETFLIX KIDS") == "ar", "language from the name's tag")
check(OnDemandLanguage.code(name: "Goat (2025)", category: "FR - ANIMATION") == "fr", "language from the category's tag")
check(OnDemandLanguage.code(name: "|TR| Kurtlar Vadisi", category: nil) == "tr", "language from a pipe tag")
check(OnDemandLanguage.code(name: "Goat", category: "\u{0623}\u{0641}\u{0644}\u{0627}\u{0645} \u{0623}\u{0637}\u{0641}\u{0627}\u{0644}") == "ar", "language from the category's script")
check(OnDemandLanguage.code(name: "Greek Movies", category: "Greek Movies") == "el", "language from a category word")
check(OnDemandLanguage.code(name: "4K-NF - GOAT (2026)", category: "NETFLIX KIDS") == nil, "no language given")
check(OnDemandLanguage.code(name: "Dune: Part Two", category: "Movies") == nil, "titles are no tags")
let languageFilter = OnDemandLanguageFilter(languages: ["de", "en"], keepUnknown: true)
check(languageFilter.allows("de") && !languageFilter.allows("ar") && languageFilter.allows(nil), "language filter: picked and unknown")
check(!OnDemandLanguageFilter(languages: ["de"], keepUnknown: false).allows(nil) && OnDemandLanguageFilter().allows("ar"), "language filter: unknown off, none picked")
check(!OnDemandLanguageFilter(languages: ["de"]).allows(nil), "language filter: unknown out by default once one is picked")
check(OnDemandLanguage.code(name: "4K-SC - GOAT (2026)", category: "NORDIC BARN") == OnDemandLanguage.nordic
      && OnDemandLanguage.code(name: "GOAT", category: "NORDIC FILM") == OnDemandLanguage.nordic, "language: Nordic packs")
check(OnDemandLanguage.code(name: "4K-A+ - Nocturne (2026) (US)", category: "APPLE+ SERIES") == nil
      && OnDemandLanguage.code(name: "4K-DE-DV - Nocturne (2026) (US)", category: "GERMANY DV") == "de", "language: the head tag, not the country after")
let versionLanguages: [String?] = ["de", nil, "nordic", nil]
check(OnDemandLanguageFilter(languages: ["de"], keepUnknown: true).versions(versionLanguages) { $0 } == ["de"]
      && OnDemandLanguageFilter(languages: ["fr"], keepUnknown: true).versions(versionLanguages) { $0 } == [nil, nil],
      "versions: unknown ones go when a picked language is there")
check(OnDemandLanguage.displayName("nordic") == "Nordic (Scandinavian)", "language: Nordic name")
let tiers12c = [vod(1, "Goat 4K", year: 2026), vod(2, "Goat 4K HDR", year: 2026), vod(3, "Goat UHD", year: 2026),
                vod(4, "Goat FHD", year: 2026), vod(5, "Goat HD", year: 2026), vod(6, "Goat 2160p", year: 2026)]
check(OnDemandMatch.copies(of: tiers12c, name: "Goat", year: 2026, tmdb: nil, limit: 4).map { OnDemandTitle.quality($0.name) }
    == ["4K", "1080p", "720p", "4K"], "versions: one of each quality before more 4K")

// MARK: Sources (step 13a)

check(LiveTVSourceIDs.channel(slot: 0, raw: 12345) == 12345 && LiveTVSourceIDs.group(slot: 0, category: "17") == "17",
      "sources: the first keeps the provider's ids")
let otherChannel = LiveTVSourceIDs.channel(slot: 3, raw: 12345)
check(otherChannel != 12345 && LiveTVSourceIDs.slot(ofChannel: otherChannel) == 3 && LiveTVSourceIDs.raw(ofChannel: otherChannel) == 12345,
      "sources: another slot's channel id goes back to its stream id")
check(LiveTVSourceIDs.slot(ofChannel: 987_654_321) == 0 && LiveTVSourceIDs.raw(ofChannel: 987_654_321) == 987_654_321,
      "sources: big stream ids of the first source")
let otherGroup = LiveTVSourceIDs.group(slot: 2, category: "17")
check(otherGroup == "s2:17" && LiveTVSourceIDs.slot(ofGroup: otherGroup) == 2 && LiveTVSourceIDs.category(ofGroup: otherGroup) == "17",
      "sources: another slot's group id")
check(LiveTVSourceIDs.slot(ofGroup: "__favorites__") == 0 && LiveTVSourceIDs.slot(ofGroup: "sports") == 0
      && LiveTVSourceIDs.slot(ofGroup: "s:x") == 0 && LiveTVSourceIDs.category(ofGroup: "sports") == "sports",
      "sources: the first's and the app's groups")
check(LiveTVSourceIDs.sourceID(ofHeading: LiveTVSourceIDs.heading(sourceID: "abc")) == "abc"
      && LiveTVSourceIDs.sourceID(ofHeading: "17") == nil, "sources: headings")
check(LiveTVSourceIDs.nextSlot(after: 0) == 1 && LiveTVSourceIDs.nextSlot(after: 4) == 5, "sources: next slot")

// MARK: M3U playlists (step 13b)

let m3uText = """
#EXTM3U url-tvg="http://guide.example/a.xml.gz,http://guide.example/b.xml" x-tvg-url="http://guide.example/a.xml.gz"
#EXTINF:-1 tvg-id="das.erste" tvg-name="Das Erste HD" tvg-logo="http://logo.example/1.png" group-title="DE | News;Extra" tvg-chno="7",Das Erste, HD
http://stream.example/live/1.m3u8
#EXTINF:-1 tvg-id="" group-title="",Plain
#EXTGRP:Sports
#EXTVLCOPT:http-user-agent=MyAgent/1.0
#EXTVLCOPT:http-referrer=http://ref.example/
http://stream.example/2.ts|Referer=http://other.example/&Origin=http://origin.example
#EXTINF:-1 group-title="Movies",Dune (2021)
http://stream.example/movie/u/p/55.mkv
#EXTINF:-1 group-title="News" user-agent="Agent2",Third
#EXTHTTP:{"Cookie":"a=b"}
http://stream.example/live/3
"""
let m3u = LiveTVM3U.parse(m3uText)
check(m3u.guideURLs == ["http://guide.example/a.xml.gz", "http://guide.example/b.xml"], "m3u: linked guides, once each")
check(m3u.entries.count == 3, "m3u: channels in, movies out")
let m3uFirst = m3u.entries[0]
check(m3uFirst.name == "Das Erste, HD" && m3uFirst.tvgID == "das.erste" && m3uFirst.tvgName == "Das Erste HD"
      && m3uFirst.logo == "http://logo.example/1.png" && m3uFirst.group == "DE | News" && m3uFirst.number == 7
      && m3uFirst.url == "http://stream.example/live/1.m3u8", "m3u: attributes, name after the comma outside quotes")
let m3uSecond = m3u.entries[1]
check(m3uSecond.tvgID == nil && m3uSecond.group == "Sports" && m3uSecond.url == "http://stream.example/2.ts"
      && m3uSecond.headers["User-Agent"] == "MyAgent/1.0" && m3uSecond.headers["Referer"] == "http://other.example/"
      && m3uSecond.headers["Origin"] == "http://origin.example", "m3u: #EXTGRP, #EXTVLCOPT, link headers win")
check(m3u.entries[2].headers["User-Agent"] == "Agent2" && m3u.entries[2].headers["Cookie"] == "a=b", "m3u: user-agent attribute, #EXTHTTP")
check(LiveTVM3U.groups(of: m3u.entries) == ["DE | News", "Sports", "News"], "m3u: groups in their order")
check(LiveTVM3U.isVOD(url: "http://x/series/u/p/1.mp4") && LiveTVM3U.isVOD(url: "http://x/a/film.mkv?t=1")
      && !LiveTVM3U.isVOD(url: "http://x/live/u/p/1.ts") && !LiveTVM3U.isVOD(url: "http://x/u/p/123"), "m3u: what counts as VOD")
let m3uIDs = LiveTVM3U.ids(for: m3u.entries)
check(Set(m3uIDs).count == 3 && m3uIDs.allSatisfy { $0 > 0 && $0 <= 0x7FFF_FFFF }, "m3u: ids, distinct and below 2^31")
var m3uMoved = m3u.entries
m3uMoved[0].url = "http://stream.example/live/1.m3u8?token=new"
check(LiveTVM3U.ids(for: m3uMoved) == m3uIDs, "m3u: a new link keeps the id")
let m3uTwins = [LiveTVM3UEntry(name: "Same", url: "http://a"), LiveTVM3UEntry(name: "Same", url: "http://b")]
check(Set(LiveTVM3U.ids(for: m3uTwins)).count == 2, "m3u: the same name twice gets two ids")
check(LiveTVM3U.parse("#EXTINF:-1,No link\n").entries.isEmpty && LiveTVM3U.parse("http://lonely\n").entries.isEmpty,
      "m3u: an entry needs both lines")

// MARK: A source's own guide (step 13a)

let firstSourceChannel = 7
let secondSourceChannel = LiveTVSourceIDs.channel(slot: 2, raw: 7)
var own = LiveTVEPGMatch.Picker(channels: [
    ref(firstSourceChannel, "zdf.de", "ZDF"),
    ref(secondSourceChannel, "zdf.de", "ZDF"),
    ref(LiveTVSourceIDs.channel(slot: 2, raw: 8), nil, "Phoenix"),
], overrides: [LiveTVSourceIDs.channel(slot: 2, raw: 8): "phoenix.tv"])
check(own.saw(key: "b2|zdf.de", id: "zdf.de", names: ["ZDF"], guide: 1, slot: 2), "own guide: kept for its source")
check(own.saw(key: "c|zdf.de", id: "zdf.de", names: ["ZDF"], guide: 2, slot: 5) == false, "own guide: not for another source")
check(own.saw(key: "phoenix.tv", id: "phoenix.tv", names: ["Phoenix"], guide: 0, slot: 0), "own guide: a choice by hand counts anyway")
let ownLinks = own.links(listed: ["b2|zdf.de", "phoenix.tv"])
check(ownLinks[secondSourceChannel] == "b2|zdf.de" && ownLinks[firstSourceChannel] == nil, "own guide: only its channel linked")

// MARK: VOD from every login (step 13c)

let vodFirst = OnDemandItem(kind: .movie, id: 55, name: "Dune", key: "dune", categoryID: "12", ext: "mkv", tmdb: 1, year: 2021)
check(vodFirst.inSource(slot: 0) == vodFirst, "vod sources: the first login keeps its ids")
var vodOtherSource = vodFirst
vodOtherSource.icon = "http://icon"
let vodMoved = vodOtherSource.inSource(slot: 3)
check(LiveTVSourceIDs.slot(ofChannel: vodMoved.id) == 3 && LiveTVSourceIDs.raw(ofChannel: vodMoved.id) == 55
      && vodMoved.categoryID == "s3:12" && vodMoved.icon == "http://icon" && vodMoved.key == "dune",
      "vod sources: another login's ids, the rest kept")

// MARK: M3U catch-up (step 13d)

let catchupList = LiveTVM3U.parse("""
#EXTM3U catchup="shift" catchup-days="3"
#EXTINF:-1 tvg-id="a",Shifted
http://cdn.example/a/index.m3u8
#EXTINF:-1 catchup="append" catchup-source="?start={utc}&end={utcend}" catchup-days="7",Appended
http://cdn.example/b.ts
#EXTINF:-1 catchup="flussonic",Fluss
http://fs.example/ch1/index.m3u8?token=x
""")
check(catchupList.entries[0].catchup == LiveTVM3UCatchup(type: "shift", source: nil, days: 3), "m3u catch-up: the playlist's for every entry")
check(catchupList.entries[1].catchup?.type == "append" && catchupList.entries[1].catchup?.days == 7, "m3u catch-up: the entry's own wins")
check(LiveTVM3UCatchup(attributes: ["tvg-rec": "2"])?.type == "default" && LiveTVM3UCatchup(attributes: [:]) == nil,
      "m3u catch-up: days alone mean default, nothing means none")
let cStart = Date(timeIntervalSince1970: 1_800_000_000)
let cEnd = cStart.addingTimeInterval(3600)
let cNow = cStart.addingTimeInterval(7200)
check(LiveTVCatchupM3U.urls(live: "http://cdn.example/a/index.m3u8", catchup: LiveTVM3UCatchup(type: "shift", source: nil, days: 3),
                            start: cStart, end: cEnd, now: cNow).first?.absoluteString
      == "http://cdn.example/a/index.m3u8?utc=1800000000&lutc=1800007200", "m3u catch-up: shift")
check(LiveTVCatchupM3U.urls(live: "http://cdn.example/b.ts", catchup: catchupList.entries[1].catchup!,
                            start: cStart, end: cEnd, now: cNow).first?.absoluteString
      == "http://cdn.example/b.ts?start=1800000000&end=1800003600", "m3u catch-up: append")
check(LiveTVCatchupM3U.urls(live: "http://fs.example/ch1/index.m3u8?token=x", catchup: LiveTVM3UCatchup(type: "flussonic", source: nil, days: 1),
                            start: cStart, end: cEnd, now: cNow).first?.absoluteString
      == "http://fs.example/ch1/index-1800000000-3600.m3u8?token=x", "m3u catch-up: flussonic")
let xcLinks = LiveTVCatchupM3U.urls(live: "http://xt.example:8080/user/pass/123.ts", catchup: LiveTVM3UCatchup(type: "xc", source: nil, days: 1),
                                    start: cStart, end: cEnd, now: cNow, serverTimeZone: TimeZone(identifier: "UTC"))
check(xcLinks.first?.absoluteString == "http://xt.example:8080/timeshift/user/pass/60/2027-01-15:08-00/123.ts" && xcLinks.count > 1,
      "m3u catch-up: xc as Xtream's forms")
check(LiveTVCatchupM3U.fill("{utc:Y-m-d H:M:S}|${duration:60}|{offset}", start: 1_800_000_000, end: 1_800_003_600,
                            now: 1_800_007_200, duration: 3600) == "2027-01-15 08:00:00|60|7200", "m3u catch-up: templates")

// Step 13e: Stalker portals.
check(LiveTVStalkerConfig.normalisedMAC("00-1a-79-ab-cd-ef") == "00:1A:79:AB:CD:EF", "stalker: MAC normalised")
check(LiveTVStalkerConfig.normalisedMAC("00:1A:79:AB:CD") == nil, "stalker: short MAC refused")
check(LiveTVStalkerWire.endpoints(portal: "http://portal.example:8080/c/")
      == ["http://portal.example:8080/portal.php", "http://portal.example:8080/server/load.php",
          "http://portal.example:8080/stalker_portal/server/load.php"], "stalker: /c/ portal")
check(LiveTVStalkerWire.endpoints(portal: "http://portal.example/stalker_portal/server/load.php")
      == ["http://portal.example/stalker_portal/server/load.php", "http://portal.example/stalker_portal/portal.php"],
      "stalker: load.php as given first")
check(LiveTVStalkerWire.endpoints(portal: "ftp://portal.example/c/").isEmpty, "stalker: not http")
check(LiveTVStalkerWire.installationBase("http://portal.example/stalker_portal/server/load.php")
      == "http://portal.example/stalker_portal/", "stalker: installation folder")
check(LiveTVStalkerWire.requestURL(endpoint: "http://portal.example/portal.php",
                                   parameters: [("type", "stb"), ("action", "handshake"), ("token", "")])?.absoluteString
      == "http://portal.example/portal.php?type=stb&action=handshake&token=&JsHttpRequest=1-xml", "stalker: request link")
check(LiveTVStalkerWire.requestURL(endpoint: "http://portal.example/portal.php",
                                   parameters: [("password", "a+b")])?.absoluteString.contains("a%2Bb") == true,
      "stalker: + escaped")
if case .value(let js) = LiveTVStalkerWire.unwrap(Data(#"{"js":{"token":"abc","random":"r"}}"#.utf8)),
   let object = js as? [String: Any] {
    check(LiveTVStalkerWire.text(object, "token") == "abc", "stalker: js envelope")
} else {
    check(false, "stalker: js envelope")
}
if case .unauthorised = LiveTVStalkerWire.unwrap(Data("Authorization failed.".utf8)) {
    check(true, "stalker: auth message")
} else {
    check(false, "stalker: auth message")
}
if case .invalid = LiveTVStalkerWire.unwrap(Data("<html>".utf8)) { check(true, "stalker: html refused") } else { check(false, "stalker: html refused") }
let stalkerRows = LiveTVStalkerWire.rows(["total_items": 2, "data": [["id": "1"], ["id": 2]]] as [String: Any])
check(stalkerRows?.count == 2 && LiveTVStalkerWire.text(stalkerRows![1], "id") == "2", "stalker: rows, number ids")
check(LiveTVStalkerWire.flag(["a": "1", "b": 0] as [String: Any], "a") == true
      && LiveTVStalkerWire.flag(["b": 0] as [String: Any], "b") == false, "stalker: flags")
check(LiveTVStalkerWire.direct("ffmpeg http://cdn.example/live/1.ts")?.absoluteString == "http://cdn.example/live/1.ts",
      "stalker: direct link without wrapper")
check(LiveTVStalkerWire.direct("ffmpeg http://localhost/ch/1_") == nil, "stalker: placeholder host needs create_link")
let loadPHP = "http://portal.example/stalker_portal/server/load.php"
check(LiveTVStalkerWire.resolved("ffrt http://cdn.example/a.m3u8?t=1", endpoint: loadPHP)?.absoluteString
      == "http://cdn.example/a.m3u8?t=1", "stalker: resolved absolute")
check(LiveTVStalkerWire.resolved("/media/42.mpg", endpoint: loadPHP)?.absoluteString
      == "http://portal.example/stalker_portal/media/42.mpg", "stalker: resolved path under the installation")
check(LiveTVStalkerWire.resolved("//cdn.example/b.ts", endpoint: loadPHP)?.absoluteString == "http://cdn.example/b.ts",
      "stalker: resolved protocol-relative")
check(LiveTVStalkerWire.image("/logos/1.png", endpoint: loadPHP) == "http://portal.example/logos/1.png", "stalker: logo path")
let stalkerUTC = TimeZone(identifier: "UTC")!
check(LiveTVStalkerWire.timestamp("1731700000", zone: stalkerUTC)?.timeIntervalSince1970 == 1_731_700_000, "stalker: unix time")
check(LiveTVStalkerWire.timestamp("1731700000000", zone: stalkerUTC)?.timeIntervalSince1970 == 1_731_700_000, "stalker: ms time")
check(LiveTVStalkerWire.timestamp("2027-01-15 08:00:00", zone: stalkerUTC)?.timeIntervalSince1970 == 1_800_000_000, "stalker: date time")
let keyedGuide: [String: Any] = ["data": ["12": [
    ["name": "News", "start_timestamp": "1800000000", "stop_timestamp": "1800003600", "descr": "Today"],
    ["name": "Broken", "start_timestamp": "1800003600", "stop_timestamp": "1800003600"],
]]]
let keyedProgrammes = LiveTVStalkerWire.programmes(keyedGuide, zone: stalkerUTC)
check(keyedProgrammes.count == 1 && keyedProgrammes[0].channel == "12" && keyedProgrammes[0].description == "Today",
      "stalker: guide keyed by channel, empty show left out")
let listGuide: [Any] = [["ch_id": 7, "title": "Film", "start": "2027-01-15 08:00:00", "stop": "2027-01-15 09:30:00"]]
check(LiveTVStalkerWire.programmes(listGuide, zone: stalkerUTC).first?.stop.timeIntervalSince1970 == 1_800_005_400,
      "stalker: guide list with ch_id")
check(LiveTVStalkerWire.xmltvTime(Date(timeIntervalSince1970: 1_800_000_000)) == "20270115080000 +0000", "stalker: XMLTV time")
check(LiveTVStalkerWire.xmlEscaped("A & B <\"C\">\u{01}") == "A &amp; B &lt;&quot;C&quot;&gt;", "stalker: XML escaped")

// Step 13f: Stalker movies, series and catch-up.
let movieRow: [String: Any] = [
    "id": "42", "name": "The Film (2019)", "cmd": "/media/file_42.mpg", "category_id": "7",
    "screenshot_uri": "/posters/42.jpg", "added": "2026-01-02 03:04:05", "rating_imdb": "7.1",
    "description": "A plot.", "use_http_tmp_link": "0", "has_files": 1,
]
let movieEntry = LiveTVStalkerWire.vodEntry(movieRow, endpoint: loadPHP, zone: stalkerUTC)
check(movieEntry?.isSeries == false && movieEntry?.ref.cmd == "/media/file_42.mpg" && movieEntry?.ref.fixed == true
      && movieEntry?.ref.hasFiles == true && movieEntry?.ref.plot == "A plot.", "stalker vod: movie row")
check(movieEntry?.poster == "http://portal.example/posters/42.jpg" && movieEntry?.rating == "7.1"
      && movieEntry?.added == 1_767_323_045, "stalker vod: poster, rating, added")
let vodSeriesRow: [String: Any] = ["id": "42", "name": "A Show", "is_series": "1", "cmd": "", "category_id": "3"]
check(LiveTVStalkerWire.vodEntry(vodSeriesRow, endpoint: loadPHP, zone: stalkerUTC)?.ref.variant == "v",
      "stalker vod: series in the movie list")
let ownSeriesRow: [String: Any] = ["id": "9", "name": "Old Show", "cmd": "/media/9.mpg", "series": [1, 2, "3", 0]]
let ownSeries = LiveTVStalkerWire.vodEntry(ownSeriesRow, endpoint: loadPHP, zone: stalkerUTC, variant: "c")
check(ownSeries?.ref.variant == "c" && ownSeries?.ref.selectors == "1,2,3", "stalker vod: own series with episode numbers")
let decodedRef = LiveTVStalkerWire.VODRef.decode(movieEntry?.ref.encoded())
check(decodedRef == movieEntry?.ref, "stalker vod: play ref round trip")
check(LiveTVStalkerWire.number(for: "42") == 42, "stalker vod: small id kept")
check(LiveTVStalkerWire.number(for: "42", salt: "v") != 42 && LiveTVStalkerWire.number(for: "42", salt: "v") > 0,
      "stalker vod: salted id apart")
check(LiveTVStalkerWire.number(for: "abc") == LiveTVStalkerWire.number(for: "abc"), "stalker vod: text id stable")
let stalkerItems = OnDemandStalker.items(
    [movieEntry!, LiveTVStalkerWire.vodEntry(["id": "42", "name": "Copy"], endpoint: loadPHP, zone: stalkerUTC)!],
    kind: .movie)
check(stalkerItems.items.count == 2 && stalkerItems.items[0].id == 42 && stalkerItems.items[1].id == 43
      && stalkerItems.items[0].year == 2019 && LiveTVStalkerWire.VODRef.decode(stalkerItems.items[0].play)?.id == "42",
      "stalker vod: items with unique ids, year and play ref")
let single = LiveTVStalkerWire.singleSeason(ownSeries!.ref, title: "Old Show")
check(single?.selectors == ["1", "2", "3"], "stalker vod: older portal's one season")
let classic = LiveTVStalkerWire.classicEpisodes(single!)
check(classic.count == 3 && classic[1].ref.selectors == "2" && classic[1].ref.cmd == "/media/9.mpg"
      && classic[1].number == 2, "stalker vod: classic episodes")
let seasonRows: [[String: Any]] = [["id": "s1", "name": "Season 1", "video_id": "77", "season_number": "1", "is_season": true],
                                   ["id": "x", "is_season": false]]
let vodSeasons = LiveTVStalkerWire.seasons(seasonRows, of: LiveTVStalkerWire.VODRef(id: "42", variant: "v"))
check(vodSeasons.count == 1 && vodSeasons[0].movieID == "77" && vodSeasons[0].number == 1, "stalker vod: seasons")
let episodeRows: [[String: Any]] = [["id": "e5", "name": "Pilot", "series_number": "1", "cmd": "/media/e5.mpg"]]
let vodEpisodes = LiveTVStalkerWire.episodes(episodeRows, of: vodSeasons[0], endpoint: loadPHP)
check(vodEpisodes.first?.ref.selectors == "1" && vodEpisodes.first?.ref.seasonID == "s1"
      && vodEpisodes.first?.ref.movieID == "77", "stalker vod: episodes")
let linkParameters = LiveTVStalkerWire.vodLinkParameters(vodEpisodes[0].ref, command: "/media/e5.mpg")
check(linkParameters.contains { $0 == ("series", "1") } && linkParameters.contains { $0 == ("season_id", "s1") }
      && linkParameters.contains { $0 == ("movie_id", "77") }, "stalker vod: create_link parameters")
check(LiveTVStalkerWire.archiveDays(["tv_archive": "1", "tv_archive_duration": "3"]) == 3
      && LiveTVStalkerWire.archiveDays(["tv_archive": 0, "tv_archive_duration": 3]) == 0, "stalker catch-up: archive days")
let archiveRows: [[String: Any]] = [
    ["id": "100", "start_timestamp": "1800000000", "mark_archive": "1"],
    ["id": "101", "start_timestamp": "1800000120", "mark_archive": "0"],
    ["id": "bad id", "start_timestamp": "1800000060", "mark_archive": "1"],
]
let shows = LiveTVStalkerWire.archivedShows(archiveRows, zone: stalkerUTC)
check(LiveTVStalkerWire.archivedShow(shows, start: Date(timeIntervalSince1970: 1_800_000_100)) == "100",
      "stalker catch-up: archived show nearest the start")
check(LiveTVStalkerWire.archivedShow(shows, start: Date(timeIntervalSince1970: 1_800_001_000)) == nil,
      "stalker catch-up: nothing within five minutes")
check(LiveTVStalkerWire.archiveCommand("100") == "auto /media/100.mpg", "stalker catch-up: command")
check(LiveTVStalkerWire.day(Date(timeIntervalSince1970: 1_800_000_000), zone: stalkerUTC) == "2027-01-15",
      "stalker catch-up: day in the portal's zone")

// Step 15: Multiview layouts.
check(LiveTVMultiviewLayout.allCases.allSatisfy { $0.frames.count == $0.paneCount }, "multiview: a frame per pane")
check(LiveTVMultiviewLayout.allCases.allSatisfy { layout in
    abs(layout.frames.reduce(0) { $0 + $1.width * $1.height } - 1) < 0.0001
}, "multiview: panes fill the screen")
check(LiveTVMultiviewLayout.fitting(3) == .three && LiveTVMultiviewLayout.fitting(9) == .four
      && LiveTVMultiviewLayout.fitting(0) == .one, "multiview: layout for a count")
check(LiveTVMultiviewLayout.four.next(from: 0, .right) == 1 && LiveTVMultiviewLayout.four.next(from: 1, .down) == 3
      && LiveTVMultiviewLayout.four.next(from: 1, .right) == 1, "multiview: 2 x 2 arrows, no wrap")
check(LiveTVMultiviewLayout.fourWideTop.next(from: 0, .down) == 2 && LiveTVMultiviewLayout.fourWideTop.next(from: 3, .up) == 0,
      "multiview: wide top")
check(LiveTVMultiviewLayout.threeBigLeft.next(from: 2, .left) == 0 && LiveTVMultiviewLayout.threeBigLeft.next(from: 1, .down) == 2,
      "multiview: big left")
check(LiveTVMultiviewLayout.three.isTop(1) && !LiveTVMultiviewLayout.three.isTop(2), "multiview: top row")
check(LiveTVMultiviewLayout.back(pickerOpen: true, fullScreen: true, overlaysShown: true) == .closePicker
      && LiveTVMultiviewLayout.back(pickerOpen: false, fullScreen: true, overlaysShown: true) == .allPanes
      && LiveTVMultiviewLayout.back(pickerOpen: false, fullScreen: false, overlaysShown: true) == .hideOverlays
      && LiveTVMultiviewLayout.back(pickerOpen: false, fullScreen: false, overlaysShown: false) == .leave,
      "multiview: back one level at a time")
check(LiveTVMultiviewLayout.nextFull([0, 2, 3], from: 3, forward: true) == 0
      && LiveTVMultiviewLayout.nextFull([0, 2, 3], from: 0, forward: false) == 3, "multiview: full screen goes round")

// Step 15b: backup copies.
check(LiveTVBackupNames.key("US: ESPN HD") == "espn" && LiveTVBackupNames.key("ESPN (Backup)") == "espn",
      "backup: prefix, quality and backup notes left out")
check(LiveTVBackupNames.key("UK | Sky Sports F1 FHD") == "sky sports f1", "backup: pipe prefix")
check(LiveTVBackupNames.key("DE - Sky Cinema 4K 50fps") == "sky cinema", "backup: dash prefix, fps")
check(LiveTVBackupNames.key("Discovery 5.1 RAW") == "discovery", "backup: sound layout")
check(LiveTVBackupNames.stationNote("FOX (WNYW)") == "wnyw" && LiveTVBackupNames.stationNote("FOX (HD)") == nil,
      "backup: station note, not quality")
let copies = [
    LiveTVBackupNames.Copy(id: 1, name: "US: ESPN HD", slot: 0),
    LiveTVBackupNames.Copy(id: 2, name: "ESPN Backup", slot: 0),
    LiveTVBackupNames.Copy(id: 3, name: "USA | ESPN FHD", slot: 1),
    LiveTVBackupNames.Copy(id: 4, name: "FOX (WNYW)", slot: 0),
    LiveTVBackupNames.Copy(id: 5, name: "FOX (KTTV)", slot: 1),
    LiveTVBackupNames.Copy(id: 6, name: "FOX", slot: 1),
    LiveTVBackupNames.Copy(id: 7, name: "A", slot: 1),
]
let backupIndex = LiveTVBackupNames.index(copies)
check(LiveTVBackupNames.backup(for: copies[0], in: backupIndex, tried: [1])?.id == 3, "backup: other source first")
check(LiveTVBackupNames.backup(for: copies[0], in: backupIndex, tried: [1, 3])?.id == 2, "backup: then the same source")
check(LiveTVBackupNames.backup(for: copies[0], in: backupIndex, tried: [1, 2, 3]) == nil, "backup: none left")
check(LiveTVBackupNames.backup(for: copies[3], in: backupIndex, tried: [4])?.id == 6, "backup: never another local station")
check(LiveTVBackupNames.backup(for: copies[6], in: backupIndex, tried: []) == nil, "backup: names too short")

// Step 16: the calendar.
func calEpisode(_ season: Int, _ number: Int, _ day: String = "2026-11-20", at stamp: Date? = nil,
                order: Int? = nil) -> LiveTVCalendarEpisode {
    LiveTVCalendarEpisode(season: season, number: number, name: nil, airstamp: stamp, airdate: day,
                          runtime: 45, image: nil, summary: nil, seasonEpisodes: order)
}
check(LiveTVCalendarLogic.tags(first: calEpisode(1, 1), last: calEpisode(1, 1), showEnded: false, highestSeason: 1)
      == [.seriesPremiere], "calendar: series premiere")
check(LiveTVCalendarLogic.tags(first: calEpisode(3, 1), last: calEpisode(3, 1, order: 8), showEnded: false, highestSeason: 3)
      == [.seasonPremiere], "calendar: season premiere, not a finale on E1")
check(LiveTVCalendarLogic.tags(first: calEpisode(3, 8), last: calEpisode(3, 8, order: 8), showEnded: false, highestSeason: 3)
      == [.seasonFinale], "calendar: season finale")
check(LiveTVCalendarLogic.tags(first: calEpisode(3, 8), last: calEpisode(3, 8, order: 8), showEnded: true, highestSeason: 3)
      == [.seriesFinale], "calendar: series finale")
check(LiveTVCalendarLogic.grouped([calEpisode(2, 1), calEpisode(2, 2), calEpisode(2, 3, "2026-11-21")], streaming: true).map(\.count)
      == [2, 1], "calendar: a drop on one day is one card")
check(LiveTVCalendarLogic.isNew(aired: true, watched: false, day: "2026-11-19", today: "2026-11-20")
      && !LiveTVCalendarLogic.isNew(aired: true, watched: false, day: "2026-11-18", today: "2026-11-20")
      && !LiveTVCalendarLogic.isNew(aired: false, watched: false, day: "2026-11-20", today: "2026-11-20"), "calendar: new")
check(LiveTVCalendarLogic.episodeName("Episode 4") == nil && LiveTVCalendarLogic.episodeName("TBA") == nil
      && LiveTVCalendarLogic.episodeName("Pilot") == "Pilot", "calendar: placeholder names")
check(LiveTVCalendarLogic.plainText("<p>Tom &amp; Jerry&#39;s day</p>") == "Tom & Jerry's day", "calendar: summary text")
check(!LiveTVCalendarLogic.isAhead(season: 2, episode: 4, furthest: (2, 3))
      && !LiveTVCalendarLogic.isAhead(season: 3, episode: 1, furthest: (2, 9))
      && LiveTVCalendarLogic.isAhead(season: 2, episode: 6, furthest: (2, 3)), "calendar: spoilers past the next one")
check(LiveTVCalendarLogic.isWatched(season: 1, episode: 4, marked: [], furthest: (2, 1))
      && LiveTVCalendarLogic.isWatched(season: 2, episode: 7, marked: ["2:7"], furthest: nil)
      && !LiveTVCalendarLogic.isWatched(season: 2, episode: 2, marked: [], furthest: (2, 1)), "calendar: watched")
check(LiveTVCalendarLogic.day("2026-12-31", plus: 1) == "2027-01-01" && LiveTVCalendarLogic.day("2026-03-01", plus: -1) == "2026-02-28",
      "calendar: day arithmetic")
// West Coast: an East Coast show at 20:00 ET airs at 20:00 PT on the Pacific feed.
let calPacific = TimeZone(identifier: "America/Los_Angeles")!
let calBerlin = TimeZone(identifier: "Europe/Berlin")!
let eightET = Date(timeIntervalSince1970: 1_795_222_800) // 2026-11-21 01:00 UTC = 20:00 EST
let pacificAir = LiveTVCalendarLogic.localAir(listed: eightET, networkZone: "America/New_York", scheduleTime: "20:00",
                                              streaming: false, local: calPacific)
var pacificCalendar = Calendar(identifier: .gregorian)
pacificCalendar.timeZone = calPacific
check(pacificAir.map { pacificCalendar.component(.hour, from: $0) } == 20, "calendar: Pacific feed at the same clock time")
check(LiveTVCalendarLogic.localAir(listed: eightET, networkZone: "America/New_York", scheduleTime: "20:00",
                                   streaming: false, local: calBerlin) == eightET, "calendar: abroad, the real time")
check(LiveTVCalendarLogic.localAir(listed: eightET, networkZone: "America/New_York", scheduleTime: "20:00",
                                   streaming: true, local: calPacific) == eightET, "calendar: streaming, the real time")
// Lists.
let utcZone = TimeZone(identifier: "UTC")!
let calNow = Date(timeIntervalSince1970: 1_795_176_000) // 2026-11-20 12:00 UTC
func calEntry(_ key: String, _ day: String, _ air: Date?, watched: Bool = false) -> LiveTVCalendarEntry {
    LiveTVCalendarEntry(key: key, kind: .episode, contentID: key, title: key, air: air, day: day, watched: watched, runtime: 60)
}
let calEntries = [
    calEntry("past", "2026-11-19", nil, watched: true),
    calEntry("morning", "2026-11-20", calNow.addingTimeInterval(-3 * 3600)),
    calEntry("running", "2026-11-20", calNow.addingTimeInterval(-1800)),
    calEntry("later", "2026-11-22", nil),
]
check(LiveTVCalendarLogic.upcoming(calEntries, now: calNow, zone: utcZone).map(\.key) == ["running", "later"],
      "calendar: upcoming keeps what's still on")
check(LiveTVCalendarLogic.recent(calEntries, now: calNow, zone: utcZone, unwatchedOnly: false).map(\.key)
      == ["running", "morning", "past"], "calendar: recent, newest first")
check(LiveTVCalendarLogic.recent(calEntries, now: calNow, zone: utcZone, unwatchedOnly: true).map(\.key)
      == ["running", "morning"], "calendar: unwatched only")
// Films.
let filmCards = LiveTVCalendarLogic.movieCards(
    .init(theatrical: "2026-11-25", digital: nil, disc: "2027-01-10"), from: "2026-10-21", to: "2027-03-20",
    label: { tag, day in "\(tag.rawValue) \(day)" })
check(filmCards.map(\.tag) == [.inTheaters, .onDisc] && filmCards.first?.note == "atHome ", "calendar: film cards")

// On my TV (16d).
check(LiveTVCalendarGuideMatch.normalize("Grey's Anatomy!") == "greys anatomy", "guide: names folded")
check(LiveTVCalendarGuideMatch.names("Tulsa King: Der Deal") == ["tulsa king der deal", "tulsa king"], "guide: title before a colon")
let guideAir = Date(timeIntervalSince1970: 1_800_000_000)
let guideHits = LiveTVCalendarGuideMatch.match(
    [.init(key: "ep", title: "Tulsa King", network: "Paramount Network", air: guideAir)],
    channels: [
        "one": [.init(id: 1, name: "Some Channel", logo: nil, favorite: false)],
        "two": [.init(id: 2, name: "Paramount Network HD", logo: nil, favorite: false)],
        "far": [.init(id: 3, name: "Other", logo: nil, favorite: true)],
    ],
    rows: { each in
        each("one", guideAir, guideAir.addingTimeInterval(3600), "Tulsa King")
        each("two", guideAir.addingTimeInterval(600), guideAir.addingTimeInterval(4200), "Tulsa King - Folge 7")
        each("far", guideAir.addingTimeInterval(6 * 3600), guideAir.addingTimeInterval(7 * 3600), "Tulsa King")
        each("one", guideAir, guideAir.addingTimeInterval(3600), "Tulsa Kingdom")
    })
check(guideHits["ep"]?.channelID == 2 && guideHits["ep"]?.others == 1, "guide: the network's channel first, not a rerun hours later")

// MARK: Sports (step 17a): ESPN's scoreboard

let espnJSON = """
{"leagues":[{"logos":[{"href":"https://a.espncdn.com/l.png","rel":["full","default"]},{"href":"https://a.espncdn.com/d.png","rel":["full","dark"]}]}],
 "events":[{"id":"401","date":"2026-11-27T19:30Z","name":"Bayern at Dortmund",
  "competitions":[{"status":{"period":2,"clock":4020,"displayClock":"67'","type":{"state":"in","name":"STATUS_SECOND_HALF","shortDetail":"67'"}},
   "venue":{"fullName":"Signal Iduna Park"},
   "broadcasts":[{"market":"home","names":["Sky"]},{"market":"national","names":["DAZN","ESPN App"]}],
   "competitors":[
    {"homeAway":"home","score":"2","winner":false,"team":{"id":"124","displayName":"Borussia Dortmund","shortDisplayName":"Dortmund","abbreviation":"BVB","color":"fde100","logo":"https://a.espncdn.com/bvb.png"},
     "linescores":[{"value":1},{"value":1}]},
    {"homeAway":"away","score":"1","team":{"id":"132","displayName":"Bayern Munich","shortDisplayName":"Bayern","abbreviation":"FCB","color":"#dc052d"}}]}]},
  {"id":"402","date":"2026-11-28T14:30Z","competitions":[{"status":{"type":{"state":"pre","name":"STATUS_SCHEDULED"}},
   "competitors":[{"homeAway":"home","score":"0","team":{"id":"1","displayName":"A"}},{"homeAway":"away","score":"0","team":{"id":"2","displayName":"B"}}]}]},
  {"id":"403","date":"2026-11-28T14:30Z","competitions":[{"status":{"type":{"state":"post","name":"STATUS_POSTPONED","description":"Postponed"}},
   "competitors":[{"homeAway":"home","team":{"id":"1","displayName":"A"}},{"homeAway":"away","team":{"id":"2","displayName":"B"}}]}]}]}
"""
let bundesliga = SportsCatalog.league("soccer/ger.1")!
let games = SportsESPN.parseScoreboard(bundesliga, data: Data(espnJSON.utf8))
check(games.count == 3, "sports: three games")
check(games.first?.state == .live && games.first?.status == "67'", "sports: live with its minute")
check(games.first?.title == "Dortmund v Bayern", "sports: football says home v away")
check(games.first?.broadcasts == ["DAZN", "ESPN App", "Sky"], "sports: national first (apps after its channels), then the home team's")
check(games.first?.home?.team.color == 0xFFFDE100 && games.first?.away?.team.color == 0xFFDC052D, "sports: team colours")
check(games.first?.home?.periods == ["1", "1"] && games.first?.hasScore == true, "sports: score and halves")
check(abs((games.first?.progress ?? 0) - 67.0 / 90) < 0.01, "sports: time bar from the minute")
check(games[1].state == .pre && games[1].home?.score == nil, "sports: no score before kick-off")
check(games.first?.venue == "Signal Iduna Park", "sports: venue")
check(games[2].state == .off && games[2].status == "Postponed", "sports: postponed")
check(SportsESPN.leagueLogo(Data(espnJSON.utf8)) == "https://a.espncdn.com/d.png", "sports: league logo for dark")
check(SportsESPN.clockLast("4:12 - 3rd") == "3rd · 4:12", "sports: clock last")
check(SportsESPN.espnDay(Date(timeIntervalSince1970: 1_795_824_000)) == "20261127", "sports: ESPN day in New York")
check(SportsCatalog.inRegion(SportsCatalog.league("soccer/ger.2")!, region: "OTHER", country: "DE"), "sports: your country's leagues")
check(!SportsCatalog.inRegion(SportsCatalog.league("soccer/ger.2")!, region: "OTHER", country: "FR"), "sports: not another country's")
check(SportsCatalog.league("racing/nascar-premier")?.logo?.hasPrefix("https://") == true, "sports: a league ESPN has no logo for gets Wikipedia's")
check(SportsCatalog.league("soccer/ger.1")?.logo == nil, "sports: ESPN's leagues keep ESPN's logo")
let changed = SportsCatalog.toggled(bundesliga, region: "OTHER", country: "DE", changed: [])
check(changed == ["soccer/ger.1"] && !SportsCatalog.shown(bundesliga, region: "OTHER", country: "DE", changed: changed), "sports: league off")
let stale = SportsStale.fix(games[0], sport: .football, now: games[0].start.addingTimeInterval(6 * 3600))
check(stale.state == .post && stale.home?.score == nil, "sports: an old live copy is over")

// MARK: Sports (step 17c): a game's summary

let summaryJSON = """
{"keyEvents":[{"type":{"text":"Goal"},"clock":{"displayValue":"12'"},"team":{"displayName":"Dortmund"},"text":"Goal! Dortmund 1, Bayern 0."},
              {"type":{"text":"Yellow Card"},"clock":{"displayValue":"30'"}},
              {"type":{"text":"Goal - Missed"},"clock":{"displayValue":"40'"}}],
 "boxscore":{"teams":[{"homeAway":"away","team":{"id":"132"},"statistics":[{"name":"possessionPct","label":"Possession","displayValue":"58.1"},{"name":"totalShots","label":"Shots","displayValue":"12"}]},
                      {"homeAway":"home","team":{"id":"124"},"statistics":[{"name":"possessionPct","label":"Possession","displayValue":"41.9"},{"name":"totalShots","label":"Shots","displayValue":"9"}]}]},
 "lastFiveGames":[{"team":{"id":"124"},"events":[{"gameResult":"W"},{"gameResult":"D"},{"gameResult":"L"}]}],
 "gameInfo":{"venue":{"fullName":"Signal Iduna Park","address":{"city":"Dortmund","country":"Germany"}},"attendance":81365,
             "officials":[{"displayName":"Felix Zwayer","position":{"name":"Referee"}}]},
 "predictor":{"homeTeam":{"gameProjection":"40.1"},"awayTeam":{"gameProjection":"35.2"}}}
"""
let extras = SportsSummary.parse(Data(summaryJSON.utf8), event: games[0], sport: .football)
check(extras.plays.count == 1 && extras.plays.first?.clock == "12'", "summary: goals only (no cards, no misses)")
check(extras.stats.first?.label == "POSSESSION" && extras.stats.first?.home == "41.9" && extras.stats.first?.awayValue == 58.1, "summary: stats home and away")
check(extras.form.first?.results == ["L", "D", "W"] && extras.form.first?.team == "Dortmund", "summary: form newest last")
check(extras.venue == "Signal Iduna Park" && extras.city == "Dortmund, Germany" && extras.referee == "Felix Zwayer" && extras.attendance == 81365, "summary: match info")
check(extras.homeWin == 40.1 && extras.awayWin == 35.2 && abs((extras.draw ?? 0) - 24.7) < 0.01, "summary: chances with the draw")
check(SportsSummary.number("24:12") == 1452 && SportsSummary.number("4-11") == 4 && SportsSummary.number("54.2%") == 54.2, "summary: numbers for the bars")

// MARK: Sports (step 17d): 3. Liga, tables, regions

let liga3 = SportsCatalog.league("openligadb/bl3")!
check(SportsCatalog.inRegion(liga3, region: "DE", country: "US") && !SportsCatalog.inRegion(liga3, region: "OTHER", country: "FR"), "sports: the 3. Liga for Germany")
check(SportsCatalog.region(ofCountry: "DE") == "DE" && SportsCatalog.region(ofCountry: "GB") == "UK", "sports: Germany is a region")
check(SportsCatalog.inRegion(SportsCatalog.league("soccer/uefa.champions")!, region: "DE", country: "US"), "sports: a country gets what's on everywhere else")
check(SportsCatalog.all.firstIndex { $0.id == "openligadb/bl3" } == (SportsCatalog.all.firstIndex { $0.id == "soccer/ger.2" } ?? -9) + 1, "sports: 3. Liga after the 2. Bundesliga")
let ligaJSON = """
[{"matchID":1,"matchDateTimeUTC":"2026-11-22T18:30:00Z","matchIsFinished":true,"group":{"groupName":"14. Spieltag"},
  "team1":{"teamId":107,"teamName":"MSV Duisburg","shortName":"Duisburg","teamIconUrl":"https://upload.wikimedia.org/wikipedia/en/c/c8/Msv.svg"},
  "team2":{"teamId":102,"teamName":"Hansa Rostock","shortName":"Rostock","teamIconUrl":"https://x/y.png"},
  "matchResults":[{"resultTypeID":1,"pointsTeam1":0,"pointsTeam2":0},{"resultTypeID":2,"pointsTeam1":2,"pointsTeam2":0}],
  "goals":[{"scoreTeam1":1,"scoreTeam2":0,"matchMinute":68,"goalGetterName":"D. Kother","scoringTeamId":107,"isPenalty":true}]},
 {"matchID":2,"matchDateTimeUTC":"2026-11-27T18:00:00Z","matchIsFinished":false,
  "team1":{"teamId":1,"teamName":"A"},"team2":{"teamId":2,"teamName":"B"},"matchResults":[],"goals":[]}]
"""
let liga = SportsOpenLiga.parseMatches(liga3, data: Data(ligaJSON.utf8), now: Date(timeIntervalSince1970: 1_795_806_000))
check(liga.events.count == 2 && liga.events[0].state == .post && liga.events[0].home?.score == "2" && liga.events[0].home?.winner == true, "liga: final score")
check(liga.events[0].subtitle == "14. Spieltag" && liga.events[0].title == "Duisburg v Rostock", "liga: round and names")
check(liga.events[0].home?.team.logo == "https://upload.wikimedia.org/wikipedia/en/thumb/c/c8/Msv.svg/250px-Msv.svg.png", "liga: SVG logos as PNG")
check(liga.goals[liga.events[0].id]?.first?.text == "D. Kother (pen.)" && liga.goals[liga.events[0].id]?.first?.team == "Duisburg", "liga: goals")
check(liga.events[1].state == .live && liga.events[1].home?.score == "0", "liga: started and not over is live")
check(SportsOpenLiga.season(Date(timeIntervalSince1970: 1_795_806_000)) == 2026, "liga: season 2026/27")
let tableJSON = """
[{"teamInfoId":2199,"teamName":"Viktoria Köln","shortName":"Viktoria Köln","points":32,"goals":42,"opponentGoals":19,"matches":14,"won":10,"lost":2,"draw":2,"goalDiff":23}]
"""
let ligaTable = SportsOpenLiga.parseTable(liga3, data: Data(tableJSON.utf8))
check(ligaTable?.groups.first?.rows.first?.values["points"] == "32" && ligaTable?.groups.first?.rows.first?.values["pointDifferential"] == "+23", "liga: table")
check(ligaTable?.placeText("2199") == "1st · 3. Liga", "liga: place in the table")
let espnTable = """
{"children":[{"name":"Bundesliga","standings":{"entries":[
 {"team":{"id":"124","displayName":"Borussia Dortmund","logos":[{"href":"https://a.espncdn.com/bvb.png"}]},"note":{"description":"Champions League","color":"#81D6AC"},
  "stats":[{"name":"rank","value":2,"displayValue":"2"},{"name":"gamesPlayed","displayValue":"11"},{"name":"points","displayValue":"24"},{"name":"ties","displayValue":"3"},{"name":"pointDifferential","displayValue":"+12"}]},
 {"team":{"id":"132","displayName":"Bayern Munich"},"stats":[{"name":"rank","value":1,"displayValue":"1"},{"name":"gamesPlayed","displayValue":"11"},{"name":"points","displayValue":"31"}]}]}}]}
"""
let table = SportsStandings.parseESPN(bundesliga, data: Data(espnTable.utf8))
check(table?.kind == .table && table?.groups.first?.rows.first?.name == "Bayern Munich", "standings: in rank order")
check(table?.find("124")?.row.zone?.color == 0xFF81D6AC && table?.columns.map(\.key).contains("points") == true, "standings: zone colour and columns")
check(table?.around(["124"]).rows.last?.mine == true, "standings: mini table marks the game's team")

// Teams: season, leaders, top scorers, football by country (17d)
let schedSeason = SportsTeams.scheduleSeason(Data(#"{"season":{"year":2026,"type":14358}}"#.utf8))
check(schedSeason?.year == 2026 && schedSeason?.type == 14358, "teams: the schedule's season")
check(SportsTeams.leadersURL(bundesliga, teamID: "124", year: 2026, type: 14358)?.absoluteString
      == "https://sports.core.api.espn.com/v2/sports/soccer/leagues/ger.1/seasons/2026/types/1/teams/124/leaders",
      "teams: football's leaders are of type 1")
let leadersJSON = """
{"categories":[
 {"name":"goalsLeaders","displayName":"Goals","leaders":[{"value":5.0,"athlete":{"$ref":"http://sports.core.api.espn.com/v2/sports/soccer/leagues/ger.1/seasons/2026/athletes/281122"}}]},
 {"name":"assistsLeaders","displayName":"Assists","leaders":[{"value":2.0,"athlete":{"$ref":"http://sports.core.api.espn.com/v2/sports/soccer/leagues/ger.1/seasons/2026/athletes/324820"}}]},
 {"name":"goals","displayName":"Goals","leaders":[{"value":5.0,"athlete":{"$ref":"http://x/1"}}]},
 {"name":"saves","displayName":"Saves","leaders":[{"value":28.0,"athlete":{"$ref":"http://x/2"}}]}]}
"""
let picks = SportsTeams.parseLeaders(Data(leadersJSON.utf8))
check(picks.map(\.category) == ["Goals", "Assists"] && picks.first?.value == "5", "teams: goals and assists, each once")
check(picks.first?.athleteURL.absoluteString.hasPrefix("https://") == true, "teams: the player asked over https")
let athleteJSON = #"{"displayName":"Felix Nmecha","jersey":"8","flag":{"href":"https://a.espncdn.com/i/teamlogos/countries/500/ger.png"}}"#
let topScorer = picks.first.flatMap { SportsTeams.leader($0, athlete: Data(athleteJSON.utf8)) }
check(topScorer?.name == "Felix Nmecha" && topScorer?.jersey == "8" && topScorer?.headshot == nil && topScorer?.flag != nil,
      "teams: the player's name, number and flag")
check(SportsTeams.format(27.25) == "27.2" || SportsTeams.format(27.25) == "27.3", "teams: one decimal")
let seasonGoals: [[SportsScoringPlay]] = [
    [SportsScoringPlay(clock: "10'", team: "MSV Duisburg", text: "Tim Müller", awayScore: nil, homeScore: nil),
     SportsScoringPlay(clock: "50'", team: "MSV Duisburg", text: "Tim Müller (pen.)", awayScore: nil, homeScore: nil)],
    [SportsScoringPlay(clock: "20'", team: "MSV Duisburg", text: "Jan Ober (o.g.)", awayScore: nil, homeScore: nil),
     SportsScoringPlay(clock: "30'", team: "Rot-Weiss Essen", text: "Ahmet Arslan", awayScore: nil, homeScore: nil)],
]
let duisburgTop = SportsTeams.openLigaScorers(team: "MSV Duisburg", goals: seasonGoals)
check(duisburgTop.first?.name == "Tim Müller" && duisburgTop.first?.value == "2", "teams: 3. Liga top scorer, penalties count, own goals don't")
check(SportsTeams.footballArea(liga3) == "ger" && SportsTeams.footballArea(bundesliga) == "ger", "teams: the 3. Liga is Germany's")
let areaOrder = SportsTeams.orderedAreas(["eng", "uefa", "ger", "fifa", "esp"], country: "DE")
check(areaOrder == ["ger", "uefa", "fifa", "eng", "esp"], "teams: your country, the confederations, then A to Z")

// Round 8: scorers, sports order, cups, stadium pictures (17d)
let messyGoals: [[SportsScoringPlay]] = [[
    SportsScoringPlay(clock: "1'", team: "Rot-Weiss Essen", text: "", awayScore: nil, homeScore: nil),
    SportsScoringPlay(clock: "2'", team: "Rot-Weiss Essen", text: "", awayScore: nil, homeScore: nil),
    SportsScoringPlay(clock: "3'", team: "Rot-Weiss Essen", text: "", awayScore: nil, homeScore: nil),
    SportsScoringPlay(clock: "4'", team: "Rot-Weiss Essen", text: "Jaka Potocnik", awayScore: nil, homeScore: nil),
    SportsScoringPlay(clock: "5'", team: "Rot-Weiss Essen", text: "Jaka Cuber Potocnik", awayScore: nil, homeScore: nil),
    SportsScoringPlay(clock: "6'", team: "Rot-Weiss Essen", text: "S. Telalovic", awayScore: nil, homeScore: nil),
]]
let essenTop = SportsTeams.openLigaScorers(team: "Rot-Weiss Essen", goals: messyGoals)
check(essenTop.first?.name == "Jaka Cuber Potocnik" && essenTop.first?.value == "2",
      "scorers: goals without a name left out, one player's spellings counted once")
check(SportsTeams.openLigaScorers(team: "Rot-Weiss Essen", goals: [[messyGoals[0][5]]]).isEmpty, "scorers: one goal is not enough")
check(SportsTeams.scorerKey("J. Potocnik") == SportsTeams.scorerKey("Jaka Cuber Potocnik") && SportsTeams.scorerKey(" ") == nil,
      "scorers: initial and surname")
let customOrder = SportsCatalog.sportsOrder(custom: ["tennis", "nonsense", "football"], region: "OTHER")
check(Array(customOrder.prefix(3)) == [.tennis, .football, .racing] && customOrder.count == Sport.allCases.count,
      "sports: yours first, then the region's, each once")
let movedOrder = SportsCatalog.moving(.racing, by: -1, among: [.football, .racing, .tennis], order: SportsCatalog.sportsOrder(region: "OTHER"))
check(Array(movedOrder.prefix(3)) == ["racing", "football", "tennis"], "sports: moved up among the ones listed")
check(SportsCatalog.withoutTable.contains("soccer/ger.dfb_pokal") && !SportsCatalog.withoutTable.contains("soccer/ger.1")
      && SportsCatalog.withoutTable.allSatisfy { SportsCatalog.league($0) != nil }, "tables: cups known without a table, all in the catalogue")
let wikiPage = #"{"query":{"pages":[{"title":"Weserstadion","pageprops":{"wikibase_item":"Q154475"},"extract":"The Weserstadion is a football stadium in Bremen, Germany.","thumbnail":{"source":"https://upload.wikimedia.org/x.jpg"}}]}}"#
let weser = SportsVenues.parsePage(Data(wikiPage.utf8))
let weserItem = #"{"entities":{"Q154475":{"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q1154710"}}}}],"P1083":[{"mainsnak":{"datavalue":{"value":{"amount":"+42100"}}}}]}}}}"#
check(weser?.item == "Q154475" && weser?.image == "https://upload.wikimedia.org/x.jpg", "venues: the article's item and picture")
check(weser.map { SportsVenues.isVenue($0, item: Data(weserItem.utf8), city: "Bremen") } == true, "venues: a stadium in the city given")
check(weser.map { SportsVenues.isVenue($0, item: Data(weserItem.utf8), city: "Minden") } == false, "venues: another city's is not taken")
let oldGround = #"{"entities":{"Q154475":{"claims":{"P1083":[{"mainsnak":{"datavalue":{"value":{"amount":"+20000"}}}}],"P576":[{"mainsnak":{"datavalue":{"value":{"time":"+2012"}}}}]}}}}"#
check(weser.map { SportsVenues.isVenue($0, item: Data(oldGround.utf8), city: "Bremen") } == false, "venues: a demolished ground is not taken")
let district = #"{"entities":{"Q154475":{"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q1739536"}}}}]}}}}"#
check(weser.map { SportsVenues.isVenue($0, item: Data(district.utf8), city: "Bremen") } == false, "venues: a district of the same name is not taken")
let disambiguation = #"{"query":{"pages":[{"title":"Arsenal","pageprops":{"disambiguation":"","wikibase_item":"Q1"},"extract":"Arsenal may refer to"}]}}"#
check(SportsVenues.parsePage(Data(disambiguation.utf8))?.disambiguation == true
      && SportsVenues.parsePage(Data(#"{"query":{"pages":[{"title":"X","missing":true}]}}"#.utf8)) == nil, "venues: no disambiguation, no missing page")
let clubItem = #"{"entities":{"Q1":{"claims":{"P115":[{"mainsnak":{"datavalue":{"value":{"id":"Q571520"}}},"qualifiers":{"P582":[{}]}},{"mainsnak":{"datavalue":{"value":{"id":"Q1656716"}}}}]}}}}"#
check(SportsVenues.homeGround(team: Data(clubItem.utf8), item: "Q1") == "Q1656716", "venues: the team's current ground, not its old one")
let groundItem = #"{"entities":{"Q1656716":{"claims":{"P18":[{"mainsnak":{"datavalue":{"value":"Stadion essen.jpg"}}}]}}}}"#
check(SportsVenues.groundImage(Data(groundItem.utf8), item: "Q1656716") == "https://commons.wikimedia.org/wiki/Special:FilePath/Stadion_essen.jpg?width=1920",
      "venues: the ground's Commons picture")
check(SportsVenueQuery(venue: "Stadion an der Hafenstraße", city: "Essen").key == "v:stadion an der hafenstrasse|essen"
      && SportsVenueQuery(team: "Rot-Weiss Essen").key == "t:rot weiss essen" && SportsVenueQuery().key == nil, "venues: the cache key")

// Round 9: timeline, line-ups, odds, player photos (17d)
let keyEventsJSON = """
{"keyEvents":[
 {"type":{"type":"kickoff"},"clock":{"displayValue":"0'"},"period":{"number":1}},
 {"type":{"type":"penalty---scored"},"clock":{"displayValue":"27'"},"period":{"number":1},"team":{"id":"268"},"participants":[{"athlete":{"displayName":"Kevin Diks"}}]},
 {"type":{"type":"yellow-card"},"clock":{"displayValue":"36'"},"period":{"number":1},"team":{"id":"268"},"participants":[{"athlete":{"displayName":"Jens Castrop"}}]},
 {"type":{"type":"goal"},"clock":{"displayValue":"38'"},"period":{"number":1},"team":{"id":"137"},"participants":[{"athlete":{"displayName":"Eren Dinkci"}}]},
 {"type":{"type":"substitution"},"clock":{"displayValue":"45'"},"period":{"number":2},"team":{"id":"137"},"participants":[{"athlete":{"displayName":"Mick Schmetgens"}},{"athlete":{"displayName":"Paul Erevbenagie"}}]},
 {"type":{"type":"goal---volley"},"clock":{"displayValue":"90'+2'"},"period":{"number":2},"team":{"id":"137"},"participants":[{"athlete":{"displayName":"Niclas Füllkrug"}},{"athlete":{"displayName":"Romano Schmid"}}]}
]}
"""
let gameMoments = SportsMoments.parse(Data(keyEventsJSON.utf8), sport: .football, homeId: "137", finalHome: "2", finalAway: "1")
check(gameMoments.map(\.kind) == [.penaltyGoal, .yellow, .goal, .sub, .goal], "timeline: penalty, card, goal, substitution, goal; no kick-off")
check(gameMoments.map(\.score) == ["0–1", nil, "1–1", nil, "2–1"], "timeline: the score after each goal, home first")
check(gameMoments[3].player == "Mick Schmetgens" && gameMoments[3].detail == "Paul Erevbenagie" && gameMoments[3].home == true,
      "timeline: who came on, who went off, whose")
check(gameMoments[4].detail == "Romano Schmid" && gameMoments[1].detail == nil, "timeline: the assist; a card has none")
let wrongCount = SportsMoments.parse(Data(keyEventsJSON.utf8), sport: .football, homeId: "137", finalHome: "3", finalAway: "1")
check(wrongCount.allSatisfy { $0.score == nil }, "timeline: no scores when the count misses the final score")
let nflPlays = #"{"scoringPlays":[{"period":{"number":2},"clock":{"displayValue":"4:12"},"team":{"id":"4"},"scoringType":{"abbreviation":"TD"},"text":"Chase 12 Yd pass","homeScore":7,"awayScore":3}]}"#
let nflMoments = SportsMoments.parse(Data(nflPlays.utf8), sport: .americanFootball, homeId: "4", finalHome: nil, finalAway: nil)
check(nflMoments.first?.kind == .score && nflMoments.first?.detail == "TD" && nflMoments.first?.score == "7–3"
      && nflMoments.first?.period == 2 && nflMoments.first?.home == true, "timeline: other sports' scoring plays with their kind")
let olMoments = SportsOpenLiga.moments([SportsScoringPlay(clock: "12'", team: "MSV Duisburg", text: "Tim Müller (pen.)", awayScore: "0", homeScore: "1")],
                                       home: "MSV Duisburg")
check(olMoments.first?.kind == .penaltyGoal && olMoments.first?.player == "Tim Müller" && olMoments.first?.score == "1–0"
      && olMoments.first?.home == true, "timeline: the 3. Liga's goals")

func starter(_ position: String, _ place: Int, _ jersey: String) -> SportsLineupPlayer {
    SportsLineupPlayer(name: "P" + jersey, shortName: "P" + jersey, jersey: jersey, position: position, formationPlace: place, starter: true)
}
let bremen = [starter("G", 1, "1"), starter("CD-L", 6, "32"), starter("CD-R", 5, "5"), starter("LB", 3, "2"), starter("RB", 2, "13"),
              starter("AM", 10, "20"), starter("LM", 4, "44"), starter("RM", 8, "15"), starter("F", 9, "10"),
              starter("AM-L", 11, "38"), starter("AM-R", 7, "18")]
let bremenRows = SportsMoments.pitchRows(bremen, formation: "4-2-3-1")
check(bremenRows?.map(\.count) == [1, 4, 2, 3, 1], "line-ups: 4-2-3-1 from the goalkeeper forward")
check(bremenRows?[1].map(\.jersey) == ["2", "32", "5", "13"] && bremenRows?[3].map(\.jersey) == ["38", "20", "18"],
      "line-ups: each row left to right")
let gladbach = [starter("G", 1, "33"), starter("CD-L", 6, "16"), starter("CD", 5, "2"), starter("CD-R", 4, "4"),
                starter("LWB", 3, "29"), starter("RWB", 2, "17"), starter("CM-L", 8, "10"), starter("CM-R", 7, "47"),
                starter("AM-L", 11, "36"), starter("AM-R", 10, "9"), starter("F", 9, "18")]
check(SportsMoments.pitchRows(gladbach, formation: "3-4-2-1")?.map(\.count) == [1, 3, 4, 2, 1], "line-ups: 3-4-2-1 with wing-backs in midfield")
check(SportsMoments.pitchRows(gladbach, formation: nil)?.first?.first?.jersey == "33", "line-ups: rows from positions without a formation")
check(SportsMoments.pitchRows(bremen.map { starter($0.jersey == "1" ? "G" : "XYZ", 0, $0.jersey ?? "") }, formation: "4-4-2") == nil,
      "line-ups: unknown positions make no picture")
let fives = [starter("PG", 0, "1"), starter("SG", 0, "2"), starter("SF", 0, "3"), starter("PF", 0, "4"), starter("C", 0, "5")]
check(SportsMoments.groupRows(fives, sport: .basketball).map(\.count) == [2, 2, 1], "line-ups: basketball guards, forwards, centre")
let rosterJSON = """
{"rosters":[{"team":{"id":"137"},"formation":"4-2-3-1","roster":[
 {"starter":true,"formationPlace":"9","jersey":"10","position":{"abbreviation":"F"},"athlete":{"displayName":"Niclas Füllkrug","shortName":"N. Füllkrug"},
  "plays":[{"clock":{"displayValue":"44'"},"yellowCard":true},{"clock":{"displayValue":"90'+2'"},"didScore":true}]},
 {"starter":false,"subbedIn":true,"jersey":"14","position":{"abbreviation":"SUB"},"athlete":{"displayName":"Senne Lynen","shortName":"S. Lynen"},
  "plays":[{"clock":{"displayValue":"86'"},"substitution":true}]}]}]}
"""
let parsedRoster = (try? JSONSerialization.jsonObject(with: Data(rosterJSON.utf8))) as? [String: Any] ?? [:]
let rosterPlayers = SportsMoments.lineups(parsedRoster)["137"]?.players ?? []
check(rosterPlayers.first?.goals == 1 && rosterPlayers.first?.yellow == true && rosterPlayers.first?.formationPlace == 9,
      "line-ups: a starter's goal and card")
check(rosterPlayers.last?.subbedOn == "86'" && rosterPlayers.last?.starter == false, "line-ups: when a substitute came on")

let betOdds = SportsOdds.parse([["provider": ["name": "Bet 365"], "homeTeamOdds": ["value": 8.0], "awayTeamOdds": ["value": 1.286],
                                 "drawOdds": ["value": 6.5]]])
check(betOdds?.home == 8.0 && betOdds?.draw == 6.5 && betOdds?.provider == "Bet 365", "odds: decimals as given")
let dkOdds = SportsOdds.parse([["provider": ["displayName": "DraftKings"], "overUnder": 2.5,
                                "moneyline": ["home": ["close": ["odds": "+150"]], "away": ["close": ["odds": "-200"]],
                                              "draw": ["open": ["odds": "+265"]]]]])
check(dkOdds?.home == 2.5 && dkOdds?.away == 1.5 && abs((dkOdds?.draw ?? 0) - 3.65) < 0.001 && dkOdds?.overUnder == 2.5,
      "odds: money lines as decimals")
check(SportsOdds.american(2.5) == "+150" && SportsOdds.american(1.5) == "-200" && SportsOdds.text(nil, us: false) == "–",
      "odds: back to money lines for the US")
check(SportsOdds.parse([["provider": ["name": "X"]]]) == nil, "odds: none without numbers")

let players = #"{"entities":{"Q1":{"claims":{"P106":[{"mainsnak":{"datavalue":{"value":{"id":"Q937857"}}}}],"P54":[{"mainsnak":{"datavalue":{"value":{"id":"Q41420"}}}}],"P18":[{"mainsnak":{"datavalue":{"value":"Jobe Bellingham May 2022.jpg"}}}]}},"Q2":{"claims":{"P106":[{"mainsnak":{"datavalue":{"value":{"id":"Q937857"}}}}],"P54":[{"mainsnak":{"datavalue":{"value":{"id":"Q41420"}}},"qualifiers":{"P582":[{}]}}],"P18":[{"mainsnak":{"datavalue":{"value":"Old.jpg"}}}]}}}}"#
check(SportsVenues.playerImage(Data(players.utf8), ids: ["Q2", "Q1"], team: "Q41420")?.hasSuffix("Jobe_Bellingham_May_2022.jpg?width=1920") == true,
      "photos: the player of the team now, not a former one")
check(SportsVenues.playerImage(Data(players.utf8), ids: ["Q1"], team: "Q9") == nil, "photos: a namesake at another team is not taken")
check(SportsVenueQuery(team: "Borussia Dortmund", player: "Jobe Bellingham").key == "p:jobe bellingham|borussia dortmund", "photos: the cache key")
let twoGroups = SportsStandings(leagueId: "x", kind: .table, columns: [], groups: [
    SportsStandingsGroup(name: "A", rows: [SportsStandingsRow(id: "1", name: "One", shortName: "One", logo: nil, pos: 1, values: [:])]),
    SportsStandingsGroup(name: "B", rows: [SportsStandingsRow(id: "2", name: "Two", shortName: "Two", logo: nil, pos: 1, values: [:])])])
check(twoGroups.groups(of: ["2"]).groups.map(\.name) == ["B"], "tables: a game's page shows its teams' group")

// Round 10: sections with their own numbers, records, photos not logos (17d)
let sectioned = SportsMoments.sections(gameMoments)
let numbers = sectioned.flatMap { $0.items.map(\.index) }
check(sectioned.map(\.period) == [1, 2] && numbers.count == gameMoments.count && Set(numbers).count == numbers.count,
      "timeline: every moment of every half kept, each with its own number")
check(SportsMoments.record("3-4-4", draws: true) == "3W · 4D · 4L" && SportsMoments.record("10-2", draws: false) == "10W · 2L"
      && SportsMoments.record("Top 4", draws: true) == "Top 4", "records: won, drawn, lost the short way")
check(!SportsVenues.isPhoto("https://upload.wikimedia.org/RheinEnergieSTADION_Logo.svg/1920px.png")
      && SportsVenues.isPhoto("https://upload.wikimedia.org/Germany_bremen_stadium.jpg"), "venues: a logo is not a stadium photo")
let logoGround = #"{"entities":{"Q7":{"claims":{"P18":[{"mainsnak":{"datavalue":{"value":"Stadium logo.svg"}}}]}}}}"#
check(SportsVenues.groundImage(Data(logoGround.utf8), item: "Q7") == nil, "venues: a drawing on Wikidata is not taken either")
check(SportsOdds.line(2.5).count == 3 && SportsOdds.line(48).count == 2, "odds: the over/under line, one decimal when it has one")

// Round 11: table lines apart per competition, league order, logo links (17d)
check(SportsStandings.rowKey(league: "soccer/eng.1", group: "Premier League", team: "364")
      != SportsStandings.rowKey(league: "soccer/uefa.champions", group: "League Phase", team: "364"),
      "tables: Liverpool's line in the Premier League is not its line in the Champions League")
check(SportsStandings.rowKey(league: "soccer/ger.1", group: "x", team: "126")
      != SportsStandings.rowKey(league: "openligadb/bl3", group: "x", team: "126"), "tables: ESPN's and OpenLigaDB's numbers never meet")
check(SportsStandings.phaseName("League Phase", league: "Champions League") == "League Phase"
      && SportsStandings.phaseName("2026-27 German Bundesliga", league: "Bundesliga") == nil
      && SportsStandings.phaseName("3. Liga", league: "3. Liga") == nil, "tables: a phase's name, not a season's")
let leagueA = SportsCatalog.all[0], leagueB = SportsCatalog.all[1], leagueC = SportsCatalog.all[2]
check(SportsCatalog.ordered([leagueA, leagueB, leagueC], custom: [leagueC.id]).map(\.id) == [leagueC.id, leagueA.id, leagueB.id],
      "leagues: yours first, the rest as they came")
check(SportsCatalog.movingLeague("c", to: 0, among: ["a", "b", "c"]) == ["c", "a", "b"]
      && SportsCatalog.movingLeague("a", to: 9, among: ["a", "b", "c"]) == ["b", "c", "a"], "leagues: moved to the front, to the end")
let fortuna = SportsOpenLiga.logo("https://upload.wikimedia.org/wikipedia/commons/thumb/d/d0/SC_Fortuna_Koeln_Logo_2013–2019%2C_2026–.svg/250px-SC_Fortuna_Koeln_Logo_2013–2019%2C_2026–.svg.png")
check(fortuna?.contains("–") == false && fortuna?.contains("2013%E2%80%932019") == true && fortuna.flatMap(URL.init(string:)) != nil,
      "logos: a half-encoded link encoded one way")
check(SportsOpenLiga.logo("https://upload.wikimedia.org/wikipedia/commons/c/c0/Rot-Weiss_Essen.png")
      == "https://upload.wikimedia.org/wikipedia/commons/c/c0/Rot-Weiss_Essen.png", "logos: a clean link stays as it is")

// Round 12: API-Football (17h)
check(SportsAPIFootball.nameScore("TSG 1899 Hoffenheim II", "Hoffenheim II") == 1
      && SportsAPIFootball.nameScore("SG Sonnenhof Großaspach", "Grossaspach") == 1
      && SportsAPIFootball.nameScore("Hoffenheim II", "Hoffenheim") < 1, "api-football: club names alike, a second team apart")
let afKickoff = Date(timeIntervalSince1970: 1_796_000_000)
let afFixtures = [
    SportsAPIFootball.Fixture(id: 1, homeID: 10, awayID: 11, home: "Hoffenheim II", away: "Rot-Weiss Essen", kickoff: afKickoff),
    SportsAPIFootball.Fixture(id: 2, homeID: 12, awayID: 13, home: "MSV Duisburg", away: "Verl", kickoff: afKickoff),
]
let afMatch = SportsAPIFootball.match(home: "Rot-Weiss Essen", away: "TSG 1899 Hoffenheim II", kickoff: afKickoff.addingTimeInterval(600), in: afFixtures)
check(afMatch?.fixture.id == 1 && afMatch?.swapped == true, "api-football: our game found, home and away the other way round")
check(SportsAPIFootball.match(home: "Rot-Weiss Essen", away: "Hoffenheim II", kickoff: afKickoff.addingTimeInterval(4 * 3600), in: afFixtures) == nil,
      "api-football: not another day's game")
let afDetailJSON = """
{"response":[{"fixture":{"id":1,"referee":"Tobias Welz, Germany","venue":{"name":"Stadion an der Hafenstraße","city":"Essen"}},
 "teams":{"home":{"id":10,"name":"Hoffenheim II"},"away":{"id":11,"name":"Rot-Weiss Essen"}},
 "goals":{"home":0,"away":2},
 "events":[
  {"time":{"elapsed":12,"extra":null},"team":{"id":11},"player":{"id":101,"name":"S. Telalovic"},"assist":{"id":102,"name":"M. Janssen"},"type":"Goal","detail":"Normal Goal"},
  {"time":{"elapsed":30,"extra":null},"team":{"id":10},"player":{"id":201,"name":"A. Kerr"},"assist":{"id":null,"name":null},"type":"Card","detail":"Yellow Card"},
  {"time":{"elapsed":45,"extra":2},"team":{"id":10},"player":{"id":202,"name":"B. Ozer"},"assist":{"id":null,"name":null},"type":"Goal","detail":"Own Goal"},
  {"time":{"elapsed":70,"extra":null},"team":{"id":11},"player":{"id":103,"name":"J. Potocnik"},"assist":{"id":102,"name":"M. Janssen"},"type":"subst","detail":"Substitution 1"}
 ],
 "lineups":[
  {"team":{"id":11,"name":"Rot-Weiss Essen"},"formation":"4-4-2","startXI":[
    {"player":{"id":100,"name":"J. Golz","number":1,"pos":"G","grid":"1:1"}},
    {"player":{"id":101,"name":"S. Telalovic","number":9,"pos":"F","grid":"4:1"}},
    {"player":{"id":102,"name":"M. Janssen","number":10,"pos":"M","grid":"3:2"}}],
   "substitutes":[{"player":{"id":103,"name":"J. Potocnik","number":20,"pos":"F","grid":null}}]}],
 "statistics":[
  {"team":{"id":10},"statistics":[{"type":"Ball Possession","value":"45%"},{"type":"Total Shots","value":8}]},
  {"team":{"id":11},"statistics":[{"type":"Ball Possession","value":"55%"},{"type":"Total Shots","value":13}]}]}]}
"""
let afHome = SportsSide(team: TeamInfo(leagueId: "openligadb/bl3", id: "e", name: "Rot-Weiss Essen", fullName: "Rot-Weiss Essen", abbr: "RWE"),
                        score: "2", record: nil, winner: true, home: true)
let afAway = SportsSide(team: TeamInfo(leagueId: "openligadb/bl3", id: "h", name: "Hoffenheim II", fullName: "TSG 1899 Hoffenheim II", abbr: "TSG"),
                        score: "0", record: nil, winner: false, home: false)
let afDetail = SportsAPIFootball.parseDetail(Data(afDetailJSON.utf8), swapped: true, ourHome: afHome, ourAway: afAway)
check(afDetail?.moments.map(\.kind) == [.goal, .yellow, .ownGoal, .sub], "api-football: goal, card, own goal, substitution")
check(afDetail?.moments.first?.home == true && afDetail?.moments.first?.detail == "M. Janssen" && afDetail?.moments.first?.score == "1–0",
      "api-football: our home team's goal with its assist and the score")
check(afDetail?.moments[2].home == true && afDetail?.moments[2].score == "2–0", "api-football: an own goal counts for the other team")
check(afDetail?.moments[3].player == "J. Potocnik" && afDetail?.moments[3].detail == "M. Janssen",
      "api-football: who came on, who went off (whoever was on the pitch went off)")
check(afDetail?.home?.formation == "4-4-2" && afDetail?.home?.starters.first(where: { $0.jersey == "9" })?.goals == 1
      && afDetail?.home?.starters.first(where: { $0.jersey == "10" })?.subbedOff == "70'"
      && afDetail?.home?.bench.first?.subbedOn == "70'" && afDetail?.away == nil, "api-football: our home team's line-up with what each did")
check(afDetail?.stats.first?.home == "55%" && afDetail?.stats.first?.away == "45%" && afDetail?.referee == "Tobias Welz"
      && afDetail?.venue == "Stadion an der Hafenstraße", "api-football: stats ours, the referee and the venue")
check(SportsAPIFootball.error(Data(#"{"errors":{"plan":"Free plans do not have access to this season."},"response":[]}"#.utf8))?.contains("Free plans") == true
      && SportsAPIFootball.error(Data(#"{"errors":[],"response":[]}"#.utf8)) == nil, "api-football: its complaints, none when there are none")
let afTop = #"{"response":[{"player":{"id":5,"name":"L. Lobinger","photo":"https://media.api-sports.io/football/players/5.png"},"statistics":[{"team":{"name":"Viktoria Köln"},"goals":{"total":8,"assists":2}}]},{"player":{"id":6,"name":"S. Telalovic","photo":"p.png"},"statistics":[{"team":{"name":"Rot-Weiss Essen"},"goals":{"total":4,"assists":1}}]}]}"#
check(SportsAPIFootball.leader(Data(afTop.utf8), team: "Rot-Weiss Essen", category: "Goals")?.name == "S. Telalovic"
      && SportsAPIFootball.leader(Data(afTop.utf8), team: "Rot-Weiss Essen", category: "Assists")?.value == "1", "api-football: the team's top scorer and assists")

// Round 13: API-Football's free plan (a day's games, a club, its squad)
let afDay = #"{"response":[{"fixture":{"id":7,"date":"2026-11-28T13:00:00+00:00"},"league":{"id":80},"teams":{"home":{"id":1,"name":"Rot-Weiß Essen"},"away":{"id":2,"name":"Hoffenheim II"}}},{"fixture":{"id":8,"date":"2026-11-28T13:00:00+00:00"},"league":{"id":79},"teams":{"home":{"id":3,"name":"Hertha BSC"},"away":{"id":4,"name":"Karlsruher SC"}}}]}"#
check(SportsAPIFootball.parseFixtures(Data(afDay.utf8), league: 80).map(\.id) == [7] && SportsAPIFootball.parseFixtures(Data(afDay.utf8)).count == 2,
      "api-football: a day's games, one competition's")
let afTeams = #"{"response":[{"team":{"id":20,"name":"Hoffenheim II"}},{"team":{"id":21,"name":"1899 Hoffenheim"}}]}"#
check(SportsAPIFootball.team(Data(afTeams.utf8), named: "TSG 1899 Hoffenheim") == 21
      && SportsAPIFootball.team(Data(afTeams.utf8), named: "TSG 1899 Hoffenheim II") == 20, "api-football: the club, not its second team")
let afSquad = #"{"response":[{"players":[{"name":"J. Potočnik","photo":"https://media.api-sports.io/football/players/9.png"}]}]}"#
check(SportsAPIFootball.squadPhotos(Data(afSquad.utf8))[SportsTeams.scorerKey("Jaka Cuber Potocnik") ?? ""] != nil,
      "api-football: a scorer's photo from his squad")

// Round 14: games on your channels (17e), kits
check(SportsGuideMatch.norm("Borussia Mönchengladbach & Co.") == " borussia monchengladbach and co ", "channels: words as the guide is read")
let gmHome = SportsGuideMatch.names(fullName: "Werder Bremen", name: "Bremen", location: "Bremen", football: true)
let gmAway = SportsGuideMatch.names(fullName: "Borussia Mönchengladbach", name: "Gladbach", location: nil, football: true)
check(gmAway.strong.contains("gladbach") && gmAway.strong.contains("monchengladbach") && gmHome.strong.contains("werder bremen"),
      "channels: a club's names and the ones the guides use")
let gmKick = Date(timeIntervalSince1970: 1_796_000_000)
let gmGame = SportsGuideMatch.Game(id: "g", strongA: gmHome.strong, weakA: gmHome.weak, strongB: gmAway.strong, weakB: gmAway.weak,
                                   leagueWords: ["bundesliga"], start: gmKick)
check(SportsGuideMatch.score(gmGame, title: "Bundesliga: SV Werder Bremen - Borussia Mönchengladbach", start: gmKick.addingTimeInterval(-15 * 60),
                             end: gmKick.addingTimeInterval(2 * 3600)) == 100, "channels: both teams in the title")
check(SportsGuideMatch.score(gmGame, title: "Bundesliga Highlights: Werder Bremen - Gladbach", start: gmKick.addingTimeInterval(3 * 3600),
                             end: gmKick.addingTimeInterval(4 * 3600)) == 0
      && SportsGuideMatch.score(gmGame, title: "Werder Bremen - Gladbach (Wiederholung)", start: gmKick, end: gmKick.addingTimeInterval(7200)) == 0,
      "channels: highlights and replays aren't the game")
check(SportsGuideMatch.score(gmGame, title: "Werder Bremen - Gladbach", start: gmKick.addingTimeInterval(2 * 3600),
                             end: gmKick.addingTimeInterval(4 * 3600)) == 0, "channels: not a programme long after kick-off")
check(SportsGuideMatch.score(gmGame, title: "Bundesliga Konferenz mit Werder Bremen", start: gmKick, end: gmKick.addingTimeInterval(7200)) == 58,
      "channels: one team with the league, less sure")
check(SportsGuideMatch.score(gmGame, title: "Werder Bremen v Gladbach", start: gmKick.addingTimeInterval(-2 * 3600),
                             end: gmKick.addingTimeInterval(2 * 3600)) == 90, "channels: a long show starting early, a little less sure")
check(SportsGuideMatch.nameScore(gmGame, channel: "DE: Bundesliga 03 | Werder Bremen vs Gladbach") == 95
      && SportsGuideMatch.nameScore(gmGame, channel: "Sky Sport Bundesliga 3 HD") == 0, "channels: an event channel named after the game")
let gmRanked = SportsGuideMatch.ranked([
    .init(channelID: 1, score: 100, title: nil, start: nil, end: nil), .init(channelID: 2, score: 100, title: nil, start: nil, end: nil),
    .init(channelID: 3, score: 58, title: nil, start: nil, end: nil), .init(channelID: 1, score: 90, title: nil, start: nil, end: nil)],
    names: [1: "Sky Sport Bundesliga 3 SD", 2: "Sky Sport Bundesliga 3 FHD", 3: "Sky Sport News"], favorites: [])
check(gmRanked.map(\.channelID) == [2, 1, 3], "channels: the surest and best picture first, each once")
check(SportsMoments.hexColor("00cc00") == 0xFF00CC00 && SportsMoments.hexColor("#FFFFFF") == 0xFFFFFFFF && SportsMoments.hexColor("x") == nil,
      "kits: the feed's colours")

// Round 15: logo links, channels' regions, clubs' names
let hansa = "https://upload.wikimedia.org/wikipedia/commons/thumb/8/8f/F.C._Hansa_Rostock_Logo.svg/960px-F.C._Hansa_Rostock_Logo.svg.png"
check(SportsOpenLiga.clean(hansa + "?utm_source=de.wikipedia.org&utm_campaign=parser&utm_content=thumbnail") == hansa,
      "logos: a link's tracking dropped, not encoded into the file's name")
check(SportsOpenLiga.clean("https://example.org/a.png?width=100&utm_x=1") == "https://example.org/a.png?width=100",
      "logos: a link's own query kept")
check(SportsOpenLiga.thumbnail(hansa, pixels: 92).hasSuffix("/120px-F.C._Hansa_Rostock_Logo.svg.png")
      && SportsOpenLiga.thumbnail(hansa, pixels: 400).hasSuffix("/500px-F.C._Hansa_Rostock_Logo.svg.png"),
      "logos: Wikimedia's thumbnail about the size shown")
let smallThumb = "https://upload.wikimedia.org/wikipedia/commons/thumb/8/89/X.svg/120px-X.svg.png"
check(SportsOpenLiga.thumbnail(smallThumb, pixels: 400) == smallThumb
      && SportsOpenLiga.thumbnail("https://upload.wikimedia.org/wikipedia/commons/c/c0/Rot-Weiss_Essen.png", pixels: 92)
          == "https://upload.wikimedia.org/wikipedia/commons/c/c0/Rot-Weiss_Essen.png",
      "logos: never wider than given, files as they are")
check(SportsChannelRegions.code(name: "SKYGO: DAZN 1 4K", group: "DE| SKY GO SPORT VIP") == "lang:de"
      && SportsChannelRegions.code(name: "PT: DAZN 1 4K", group: "PT| SPORT") == "lang:pt"
      && SportsChannelRegions.code(name: "BR: SPORTV HD", group: nil) == "lang:pt"
      && SportsChannelRegions.code(name: "[UK] Sky Sports Main Event", group: nil) == "UK",
      "channels: where they're from, by their names and groups")
check(SportsChannelRegions.code(name: "DE: Sky Sport 1", group: "PT| MIX") == "lang:de",
      "channels: the name says it before the group")
check(SportsChannelRegions.code(name: "4K: ZIGGO SPORT", group: "4K | SPORTS") == nil,
      "channels: one that doesn't say")
check(SportsChannelRegions.includes("UK", choice: "EN") && !SportsChannelRegions.includes("lang:pt", choice: "lang:de")
      && !SportsChannelRegions.includes(nil, choice: "lang:de") && SportsChannelRegions.includes(nil, choice: ""),
      "channels: a region chosen")
check(SportsChannelRegions.choice(language: "de-DE") == "lang:de" && SportsChannelRegions.choice(language: "en-GB") == "EN",
      "channels: the Apple TV's language as the region")
check(SportsChannelRegions.copyKey("DE: DAZN 1 HD") == "de dazn 1" && SportsChannelRegions.copyKey("DE: DAZN 1 RAW (WEB 1080)") == "de dazn 1"
      && SportsChannelRegions.copyKey("PT: DAZN 1 4K") == "pt dazn 1",
      "channels: a channel's copies together, another country's apart")
let clubs: [SportsTeamNaming.Name] = [
    .init(full: "1. FC Köln", short: "Köln"), .init(full: "Fortuna Köln", short: "Fortuna Köln"),
    .init(full: "Viktoria Köln", short: "Viktoria Köln"), .init(full: "FC Bayern München", short: "Bayern"),
    .init(full: "VfB Stuttgart II", short: "Stuttgart II"), .init(full: "VfB Stuttgart", short: "Stuttgart"),
    .init(full: "Eintracht Frankfurt", short: "Frankfurt"), .init(full: "FSV Frankfurt", short: "FSV"),
]
check(SportsTeamNaming.germanName(fullName: "FC Cologne", name: "Cologne", in: clubs)?.full == "1. FC Köln"
      && SportsTeamNaming.germanName(fullName: "Bayern Munich", name: "Bayern", in: clubs)?.full == "FC Bayern München",
      "names: German clubs as OpenLigaDB names them")
check(SportsTeamNaming.germanName(fullName: "VfB Stuttgart", name: "Stuttgart", in: clubs)?.full == "VfB Stuttgart"
      && SportsTeamNaming.germanName(fullName: "Eintracht Frankfurt", name: "Frankfurt", in: clubs)?.full == "Eintracht Frankfurt"
      && SportsTeamNaming.germanName(fullName: "Inter Milan", name: "Inter", in: clubs) == nil,
      "names: never the second team, the closest club, none for others")
let olTeams = Data(#"[{"teamName":"FC Schalke 04","shortName":"S04"},{"teamName":"Hamburger SV","shortName":"HSV"}]"#.utf8)
let parsedClubs = SportsTeamNaming.parseOpenLigaTeams(olTeams)
check(parsedClubs.count == 2 && parsedClubs[0].short == nil && parsedClubs[1].short == "HSV",
      "names: OpenLigaDB's clubs, codes with digits aren't names")
check(SportsTeamNaming.short(found: .init(full: "1. FC Köln", short: nil), espnFull: "FC Cologne", espnShort: "Cologne") == "Köln"
      && SportsTeamNaming.short(found: .init(full: "FC Bayern München", short: nil), espnFull: "Bayern Munich", espnShort: "Bayern") == "Bayern",
      "names: a short name in the language")
let wikidataLabels = Data(#"{"entities":{"Q1":{"labels":{"it":{"value":"Milano"}},"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q515"}}}}]}},"Q2":{"labels":{"it":{"value":"FC Internazionale Milano"}},"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q476028"}}}}],"P1813":[{"mainsnak":{"datavalue":{"value":{"text":"Inter","language":"it"}}}}]}}}}"#.utf8)
let wikidataName = SportsTeamNaming.clubName(wikidataLabels, ids: ["Q1", "Q2"], language: "it")
check(wikidataName?.full == "FC Internazionale Milano" && wikidataName?.short == "Inter",
      "names: Wikidata's name of a club, never a town's")

// Round 16: the bench in the order the players came on.
let cameOn = ["83'", "45'", "90'+3'", "65'", "45'+2'"].sorted { SportsMoments.footballMinute($0) < SportsMoments.footballMinute($1) }
check(cameOn == ["45'", "45'+2'", "65'", "83'", "90'+3'"] && SportsMoments.footballMinute("") == .infinity,
      "line-ups: substitutions by minute, stoppage time after its minute")

// Step 17g: a finished game's highlights from YouTube's search.
check(SportsHighlights.seconds("8:42") == 522 && SportsHighlights.seconds("1:02:03") == 3723 && SportsHighlights.seconds("LIVE") == nil,
      "highlights: lengths")
check(SportsHighlights.age("vor 2 Stunden")?.ago == 7200 && SportsHighlights.age("2 hours ago")?.unit == 3600
      && SportsHighlights.age("hace 1 día")?.ago == 86400 && SportsHighlights.age("il y a 3 jours")?.ago == 3 * 86400
      && SportsHighlights.age("vor 6 Monaten")?.unit == 30 * 86400 && SportsHighlights.age("1 year ago")?.unit == 365 * 86400
      && SportsHighlights.age("Streamed 2 hours ago") == nil && SportsHighlights.age("gestern") == nil,
      "highlights: how long ago, in YouTube's languages; streams aren't")
let titleScores = SportsHighlights.scores(in: "Magdeburg - Cottbus | 2:1 | 2. Bundesliga 2026-27, 20:30")
check(titleScores.count == 1 && titleScores[0] == (2, 1), "highlights: the score in a title, not a season or a time")
let ytFixture = Data(#"{"contents":{"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"runs":[{"text":"1. FC Magdeburg – Energie Cottbus | 2. Bundesliga | sportstudio"}]},"ownerText":{"runs":[{"text":"sportstudio fußball"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"10:00"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"bbbbbbbbbbb","title":{"runs":[{"text":"Magdeburg - Energie Cottbus | 2-1 | Highlights"}]},"ownerText":{"runs":[{"text":"Sponitor"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"2:55"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"ccccccccccc","title":{"runs":[{"text":"FC Magdeburg - Energie Cottbus | 2:1 | Highlights"}]},"ownerText":{"runs":[{"text":"Fan Channel"}]},"lengthText":{"simpleText":"2:56"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"ddddddddddd","title":{"runs":[{"text":"Magdeburg gegen Cottbus | Highlights"}]},"ownerText":{"runs":[{"text":"DAZN Fußball"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"6:07"},"publishedTimeText":{"simpleText":"vor 6 Monaten"}}},{"videoRenderer":{"videoId":"eeeeeeeeeee","title":{"runs":[{"text":"LIVE-WATCHPARTY Magdeburg - Cottbus"}]},"ownerText":{"runs":[{"text":"Watch Club"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}]}},{"videoRenderer":{"videoId":"fffffffffff","title":{"runs":[{"text":"Magdeburg - Energie Cottbus 0-3 Highlights"}]},"ownerText":{"runs":[{"text":"Sky Sport"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"5:00"},"publishedTimeText":{"simpleText":"vor 2 Stunden"}}},{"videoRenderer":{"videoId":"ggggggggggg","title":{"runs":[{"text":"Magdeburg - Energie Cottbus | Highlights"}]},"ownerText":{"runs":[{"text":"Sky Sport Frauen-Bundesliga"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"5:04"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"hhhhhhhhhhh","title":{"runs":[{"text":"Highlights gegen Cottbus | Magdeburg"}]},"ownerText":{"runs":[{"text":"1. FC Magdeburg"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"4:10"},"publishedTimeText":{"simpleText":"vor 2 Stunden"}}},{"videoRenderer":{"videoId":"iiiiiiiiiii","title":{"runs":[{"text":"Pressekonferenz nach Magdeburg - Cottbus"}]},"ownerText":{"runs":[{"text":"1. FC Magdeburg"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"16:10"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"jjjjjjjjjjj","title":{"runs":[{"text":"Magdeburg - Energie Cottbus | ganze 2. Halbzeit"}]},"ownerText":{"runs":[{"text":"Sky Sport"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"25:00"},"publishedTimeText":{"simpleText":"vor 1 Stunde"}}},{"videoRenderer":{"videoId":"kkkkkkkkkkk","title":{"runs":[{"text":"Magdeburg - Energie Cottbus | Highlights"}]},"ownerText":{"runs":[{"text":"Sky Sport"}]},"ownerBadges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_VERIFIED"}}],"lengthText":{"simpleText":"5:00"},"publishedTimeText":{"simpleText":"Vor 1 Stunde gestreamt"}}}]}}]}}}"#.utf8)
let ytFound = SportsHighlights.parse(ytFixture)
check(ytFound.count == 11 && ytFound[0].verified && !ytFound[2].verified && ytFound[4].live && ytFound[0].age == "vor 1 Stunde",
      "highlights: YouTube's search answer read")
let ytNow = Date(timeIntervalSince1970: 1_800_000_000)
let ytPicked = SportsHighlights.pick(
    ytFound,
    home: SportsHighlights.names(fullName: "1. FC Magdeburg", name: "Magdeburg", location: "Magdeburg", local: []),
    away: SportsHighlights.names(fullName: "Energie Cottbus", name: "Energie Cottbus", location: "Cottbus", local: []),
    start: ytNow.addingTimeInterval(-3 * 3600), score: (2, 1), women: false,
    leagueWords: ["2. Bundesliga"], language: "de", now: ytNow)
check(ytPicked.map(\.id) == ["aaaaaaaaaaa", "hhhhhhhhhhh"],
      "highlights: verified, both clubs, after kick-off, right score, men's, 1-20 min; broadcaster, club; no re-upload then")
check(SportsHighlights.query(home: "Freiburg", away: "Leipzig") == "Freiburg Leipzig Highlights"
      && ytPicked.first?.length == "10:00", "highlights: the search, the length shown")

// Step 17g, second round: broadcasters without YouTube's badge, reserve teams, re-uploads last.
func ytItem(_ id: String, _ title: String, _ channel: String, verified: Bool = true, length: String = "5:30",
            age: String = "vor 20 Stunden") -> SportsHighlights.Found {
    SportsHighlights.Found(id: id, title: title, channel: channel, verified: verified, live: false, length: length, age: age)
}
let essen = SportsHighlights.names(fullName: "Rot-Weiss Essen", name: "RW Essen", location: "Essen", local: [])
let hoffenheimII = SportsHighlights.names(fullName: "TSG 1899 Hoffenheim II", name: "Hoffenheim II", location: "Sinsheim", local: [])
let reserveGame = SportsHighlights.pick([
    ytItem("m1", "Rot-Weiss Essen - TSG Hoffenheim II | Highlights 3. Liga | MAGENTA SPORT", "MAGENTA SPORT"),
    ytItem("m2", "Rot-Weiss Essen - TSG Hoffenheim II | Highlights mit Live-Kommentar | 3. Liga | MAGENTA SPORT",
           "MAGENTA SPORT", length: "3:00"),
    ytItem("s1", "Wieder zu Null! RWE überzeugend! | Rot-Weiss Essen - TSG Hoffenheim II | Highlights - 3. Liga",
           "Sky Sport 3. Liga"),
    ytItem("r1", "Rot-Weiss Essen - Hoffenheim II | 2:0 | Zusammenfassung | 3. Liga", "Sponitor"),
], home: essen, away: hoffenheimII, start: ytNow.addingTimeInterval(-24 * 3600), score: (2, 0), women: false,
   leagueWords: ["3. Liga"], language: "de", now: ytNow)
check(reserveGame.map(\.id) == ["m1", "m2", "s1"],
      "highlights: a reserve team's own game, \"Live-Kommentar\" is fine, broadcasters only")
let firstTeam = SportsHighlights.pick([
    ytItem("x1", "Eintracht Frankfurt - TSG Hoffenheim II | Highlights", "Sky Sport"),
    ytItem("x2", "Eintracht Frankfurt - TSG Hoffenheim | Highlights", "Sky Sport Bundesliga", verified: false, length: "1:30"),
    ytItem("x3", "Eintracht Frankfurt - Hoffenheim | 2:1 | Highlights", "CHEFON FF"),
], home: SportsHighlights.names(fullName: "Eintracht Frankfurt", name: "Frankfurt", location: "Frankfurt", local: []),
   away: SportsHighlights.names(fullName: "TSG Hoffenheim", name: "Hoffenheim", location: "Sinsheim", local: []),
   start: ytNow.addingTimeInterval(-24 * 3600), score: (2, 1), women: false,
   leagueWords: ["Bundesliga"], language: "de", now: ytNow)
check(firstTeam.map(\.id) == ["x2"],
      "highlights: never the reserves' for the first team; a broadcaster without the badge; no re-upload then")
let onlyReuploads = SportsHighlights.pick([ytItem("y1", "Frankfurt - Hoffenheim | 2:1 | Highlights", "CHEFON FF")],
    home: SportsHighlights.names(fullName: "Eintracht Frankfurt", name: "Frankfurt", location: "Frankfurt", local: []),
    away: SportsHighlights.names(fullName: "TSG Hoffenheim", name: "Hoffenheim", location: "Sinsheim", local: []),
    start: ytNow.addingTimeInterval(-24 * 3600), score: (2, 1), women: false,
    leagueWords: ["Bundesliga"], language: "de", now: ytNow)
check(onlyReuploads.map(\.id) == ["y1"] && onlyReuploads[0].rank == 2
      && SportsHighlights.pick([ytItem("z1", "Frankfurt - Hoffenheim | Highlights", "Fan TV", verified: false)],
                               home: essen, away: hoffenheimII, start: ytNow, score: nil, women: false,
                               leagueWords: [], language: "de", now: ytNow).isEmpty,
      "highlights: a re-upload when there's nothing else; never an unverified one that isn't a broadcaster")
check(SportsHighlights.queries(home: "Köln", away: "Elversberg", league: "Bundesliga")
        == ["Köln Elversberg Highlights", "Köln Elversberg Bundesliga Highlights"]
      && SportsHighlights.queries(home: "A", away: "B", league: nil) == ["A B Highlights"]
      && SportsHighlights.merge([[ytItem("a", "", ""), ytItem("b", "", "")], [ytItem("b", "", ""), ytItem("c", "", "")]])
        .map(\.id) == ["a", "b", "c"],
      "highlights: two searches, each video once")

// Step 17i: ESPN's live ticker, newest first.
let tickerJSON = Data(#"{"keyEvents":[{"id":"1"}],"commentary":[{"sequence":0,"time":{"displayValue":""},"text":"First Half begins."},{"sequence":1,"time":{"displayValue":"6'"},"text":"Corner, Freiburg. Conceded by Maxime Estève.","play":{"type":{"text":"Corner Awarded","type":"corner-awarded"},"team":{"displayName":"SC Freiburg"}}},{"sequence":3,"time":{"displayValue":"90'+3'"},"text":"Goal! Freiburg 2, RB Leipzig 2.","play":{"type":{"text":"Goal - Volley","type":"goal---volley"},"team":{"displayName":"RB Leipzig"}}},{"sequence":2,"time":{"displayValue":"55'"},"text":"Lukas Kübler (Freiburg) is shown the yellow card.","play":{"type":{"text":"Yellow Card","type":"yellow-card"},"team":{"displayName":"SC Freiburg"}}}]}"#.utf8)
let ticker = SportsTicker.lines(tickerJSON, homeNames: ["SC Freiburg", "Freiburg"], awayNames: ["RB Leipzig", "Leipzig"])
check(ticker.map(\.id) == [3, 2, 1, 0] && ticker[0].kind == .goal && ticker[0].home == false && ticker[0].minute == "90'+3'"
      && ticker[1].isCard && ticker[1].home == true && ticker[2].kind == .corner && ticker[3].kind == .whistle
      && ticker[3].home == nil && ticker[3].minute == "0'",
      "ticker: newest first, what each line is, whose; the kick-off at 0'")
check(SportsTicker.lines(Data(#"{"keyEvents":[{"id":"1"},{"id":"2"}],"commentary":[{"sequence":0,"text":"Goal!"},{"sequence":1,"text":"Goal!"}]}"#.utf8),
                         homeNames: [], awayNames: []).isEmpty,
      "ticker: none where ESPN only repeats the key events")
check(SportsTicker.kind("penalty---scored", text: "") == .penaltyGoal && SportsTicker.kind("shot-hit-woodwork", text: "") == .woodwork
      && SportsTicker.kind("own-goal", text: "") == .ownGoal && SportsTicker.kind("substitution", text: "") == .sub
      && SportsTicker.kind("var---referee-decision-cancelled", text: "") == .video && SportsTicker.kind("", text: "Lineups are announced.") == .other,
      "ticker: the kinds of line")

// Round 17j: a foul and its free kick as one line; the shots told apart.
let fouls = SportsTicker.lines(Data(#"{"keyEvents":[],"commentary":[{"sequence":110,"time":{"displayValue":"90'+5'"},"text":"Matthias Ginter (Freiburg) wins a free kick in the defensive half.","play":{"type":{"type":"foul"},"team":{"displayName":"RB Leipzig"}}},{"sequence":111,"time":{"displayValue":"90'+5'"},"text":"Foul by David Raum (RB Leipzig).","play":{"type":{"type":"foul"},"team":{"displayName":"RB Leipzig"}}},{"sequence":112,"time":{"displayValue":"90'+5'"},"text":"Attempt saved. Someone (Freiburg) right footed shot.","play":{"type":{"type":"shot-on-target"},"team":{"displayName":"SC Freiburg"}}}]}"#.utf8),
                               homeNames: ["SC Freiburg"], awayNames: ["RB Leipzig"])
check(fouls.count == 2 && fouls[1].kind == .foul && fouls[1].home == false
      && fouls[1].text == "Foul by David Raum (RB Leipzig). Matthias Ginter (Freiburg) wins a free kick in the defensive half."
      && fouls[0].kind == .shotSaved,
      "ticker: a foul and its free kick are one line")
check(SportsTicker.kind("shot-blocked", text: "") == .shotBlocked && SportsTicker.kind("shot-off-target", text: "") == .shot
      && SportsTicker.kind("start-delay", text: "Delay in match because of an injury X.") == .injury
      && SportsTicker.kind("end-delay", text: "Delay over.") == .other && SportsTicker.kind("kickoff", text: "") == .whistle,
      "ticker: shots saved, blocked, off target; delays")

// Round 17j: OpenLigaDB's names with the founding year.
let hoffenheimOLDB = SportsHighlights.names(fullName: "TSG 1899 Hoffenheim II", name: "TSG 1899 Hoffenheim II", location: nil, local: [])
let essenOLDB = SportsHighlights.names(fullName: "Rot-Weiss Essen", name: "Rot-Weiss Essen", location: nil, local: [])
check(hoffenheimOLDB.strong.contains("tsg hoffenheim ii") && hoffenheimOLDB.strong.contains("hoffenheim ii")
      && !SportsGuideMatch.names(fullName: "SC Paderborn 07", name: "Paderborn 07", location: nil, football: true).strong.contains("paderborn"),
      "names: without the founding year, two digits kept")
check(SportsHighlights.pick([
    ytItem("m1", "Rot-Weiss Essen - TSG Hoffenheim II | Highlights 3. Liga | MAGENTA SPORT", "MAGENTA SPORT"),
], home: essenOLDB, away: hoffenheimOLDB, start: ytNow.addingTimeInterval(-24 * 3600), score: (2, 0), women: false,
   leagueWords: ["3. Liga"], language: "de", now: ytNow).map(\.id) == ["m1"],
      "highlights: OpenLigaDB's \"TSG 1899 Hoffenheim II\" found as \"TSG Hoffenheim II\"")

// Round 17j: the live table.
func tableRow(_ id: String, _ pos: Int, p: Int, w: Int, d: Int, l: Int, goals: String, gd: String, pts: Int,
              zone: SportsStandingsZone? = nil) -> SportsStandingsRow {
    SportsStandingsRow(id: id, name: id, shortName: id, logo: nil, pos: pos,
                       values: ["gamesPlayed": "\(p)", "wins": "\(w)", "ties": "\(d)", "losses": "\(l)",
                                "goals": goals, "pointDifferential": gd, "points": "\(pts)"], zone: zone)
}
let cl = SportsStandingsZone(label: "Champions League", color: 0xFF2E7D32)
let tableBefore = SportsStandings(leagueId: "ger.1", kind: .table, columns: SportsStandings.tableColumns, groups: [
    SportsStandingsGroup(name: "Bundesliga", rows: [
        tableRow("bvb", 1, p: 10, w: 7, d: 3, l: 0, goals: "17:7", gd: "+10", pts: 24, zone: cl),
        tableRow("fcb", 2, p: 11, w: 6, d: 5, l: 0, goals: "30:10", gd: "+20", pts: 23, zone: cl),
        tableRow("b04", 3, p: 10, w: 6, d: 2, l: 2, goals: "24:11", gd: "+13", pts: 20),
        tableRow("svw", 4, p: 10, w: 5, d: 3, l: 2, goals: "15:10", gd: "+5", pts: 18),
    ]),
])
let liveResult = SportsLiveTable.apply(tableBefore, games: [
    SportsLiveTable.Game(id: "g1", home: "bvb", away: "b04", homeGoals: 1, awayGoals: 0),
    SportsLiveTable.Game(id: "g2", home: "svw", away: "xyz", homeGoals: 3, awayGoals: 0),
])
let liveRows = liveResult?.standings.groups.first?.rows ?? []
check(liveRows.map(\.id) == ["bvb", "fcb", "b04", "svw"] && liveRows[0].values["points"] == "27"
      && liveRows[0].values["gamesPlayed"] == "11" && liveRows[0].values["goals"] == "18:7"
      && liveRows[0].values["pointDifferential"] == "+11" && liveRows[2].values["losses"] == "3"
      && liveRows[2].values["pointDifferential"] == "+12" && liveRows[3].values["points"] == "18",
      "live table: the score counted (a game against a team not in the table is left out)")
check(liveResult?.chips["bvb"]?.outcome == 1 && liveResult?.chips["b04"]?.outcome == -1 && liveResult?.chips["fcb"] == nil
      && liveResult?.moves["bvb"] == 0,
      "live table: each side's game and how it goes")
let swapped = SportsLiveTable.apply(tableBefore, games: [SportsLiveTable.Game(id: "g3", home: "b04", away: "fcb", homeGoals: 4, awayGoals: 0)])
let swappedRows = swapped?.standings.groups.first?.rows ?? []
check(swappedRows.map(\.id) == ["bvb", "b04", "fcb", "svw"] && swapped?.moves["b04"] == 1 && swapped?.moves["fcb"] == -1
      && swappedRows[1].zone == cl && swappedRows[2].zone == nil && swappedRows[1].pos == 2,
      "live table: sorted by points, then goal difference; the zones stay with the places")
check(SportsLiveTable.apply(tableBefore, games: []) == nil
      && SportsLiveTable.apply(tableBefore, games: [SportsLiveTable.Game(id: "g4", home: "a", away: "b", homeGoals: 1, awayGoals: 1)]) == nil,
      "live table: none without a game in it")

// Round 17j: a player's photo cut round the face.
let portrait = SportsFaceFrame.square(width: 300, height: 400, face: (x: 120, y: 60, width: 50, height: 60))
check(portrait == SportsFaceFrame.Square(x: 67, y: 27, side: 156)
      && SportsFaceFrame.square(width: 400, height: 300, face: nil) == SportsFaceFrame.Square(x: 50, y: 0, side: 300)
      && SportsFaceFrame.square(width: 300, height: 400, face: (x: 280, y: 380, width: 20, height: 20))
        == SportsFaceFrame.Square(x: 248, y: 348, side: 52),
      "face: a square round the face, kept inside; the top middle without one")

// Round 17j, second part: the end as one line, lines taken apart.
let ending = SportsTicker.lines(Data(#"{"keyEvents":[],"commentary":[{"sequence":0,"time":{"displayValue":""},"text":"Lineups are announced and players are warming up."},{"sequence":112,"time":{"displayValue":"90'+5'"},"text":"Second Half ends, Freiburg 2, RB Leipzig 2.","play":{"type":{"type":"end-regular-time"}}},{"sequence":113,"time":{"displayValue":""},"text":"Match ends, Freiburg 2, RB Leipzig 2."}]}"#.utf8),
                                homeNames: [], awayNames: [])
check(ending.count == 2 && ending[0].minute == "90'+5'" && ending[0].text.hasPrefix("Match ends")
      && ending[0].info.headline == "FULL TIME" && ending[0].info.score == "2–2" && ending[1].minute.isEmpty,
      "ticker: Match ends with the final whistle's minute, one line; line-ups without a minute")
let goalInfo = SportsTicker.describe("Goal! Borussia Dortmund 1, Bayer 04 Leverkusen 2. Equi Fernández (Bayer 04 Leverkusen) header from very close range to the bottom left corner. Assisted by Alejandro Grimaldo with a cross.", kind: .goal)
check(goalInfo.headline == "GOAL" && goalInfo.score == "1–2" && goalInfo.who == "Equi Fernández"
      && goalInfo.team == "Bayer 04 Leverkusen"
      && goalInfo.detail == "Header from very close range to the bottom left corner · Assist: Alejandro Grimaldo with a cross",
      "ticker: a goal taken apart (score, scorer, how, assist)")
let subInfo = SportsTicker.describe("Substitution, RB Leipzig. Ridle Baku replaces Benjamin Henrichs because of an injury.", kind: .sub)
let blockInfo = SportsTicker.describe("Attempt blocked. Derry Scherhant (Freiburg) right footed shot from the left side of the box is blocked. Assisted by Cyriaque Irié.", kind: .shotBlocked)
let foulInfo = SportsTicker.describe("Foul by David Raum (RB Leipzig). Matthias Ginter (Freiburg) wins a free kick in the defensive half.", kind: .foul)
check(subInfo.playerIn == "Ridle Baku" && subInfo.playerOut == "Benjamin Henrichs" && subInfo.team == "RB Leipzig"
      && subInfo.detail == "Injury"
      && blockInfo.headline == "SHOT BLOCKED" && blockInfo.who == "Derry Scherhant"
      && blockInfo.detail == "Right footed shot from the left side of the box is blocked · Assist: Cyriaque Irié"
      && foulInfo.who == "David Raum" && foulInfo.detail == "Free kick: Matthias Ginter · In the defensive half",
      "ticker: a substitution, a blocked shot, a foul taken apart")
let cornerInfo = SportsTicker.describe("Corner, Freiburg. Conceded by Maxime Estève.", kind: .corner)
let offsideInfo = SportsTicker.describe("Offside, Freiburg. Lucas Höler tries a through ball, but Keisuke Goto is caught offside.", kind: .offside)
let addedInfo = SportsTicker.describe("Fourth official has announced 4 minutes of added time.", kind: .other)
let cardInfo = SportsTicker.describe("Neil El Aynaoui (RB Leipzig) is shown the yellow card for a bad foul.", kind: .yellow)
let oddInfo = SportsTicker.describe("Something new happens.", kind: .other)
check(cornerInfo.team == "Freiburg" && cornerInfo.detail == "Conceded by Maxime Estève"
      && offsideInfo.who == "Keisuke Goto" && offsideInfo.detail == "Through ball: Lucas Höler"
      && addedInfo.headline == "ADDED TIME" && addedInfo.score == "+4"
      && cardInfo.who == "Neil El Aynaoui" && cardInfo.detail == "For a bad foul"
      && oddInfo.headline.isEmpty && oddInfo.detail == "Something new happens",
      "ticker: corner, offside, added time, a card; unknown words kept")

// Round 18: motorsport (OpenF1, Jolpica, MotoGP's results API).
let f1Sessions = SportsRacing.openF1Sessions(Data(#"[{"session_key":11421,"session_name":"Practice 1","date_start":"2026-11-27T13:30:00+00:00"},{"session_key":11424,"session_name":"Qualifying","date_start":"2026-11-28T18:00:00+00:00"},{"session_key":11428,"session_name":"Race","date_start":"2026-11-29T16:00:00+00:00"},{"session_key":11500,"session_name":"Race","date_start":"2026-12-06T13:00:00+00:00"}]"#.utf8),
                                             from: SportsRacing.date("2026-11-27T13:30:00Z")!, to: SportsRacing.date("2026-11-29T16:00:00Z")!)
check(f1Sessions.map(\.key) == [11421, 11424, 11428] && f1Sessions.map(\.session.name) == ["FP1", "Qualifying", "Race"]
      && f1Sessions.map(\.session.kind) == [.practice, .qualifying, .race],
      "racing: OpenF1's sessions of the weekend, named and kinded")
let f1Drivers = Data(#"[{"driver_number":12,"first_name":"Kimi","last_name":"Antonelli","team_name":"Mercedes","team_colour":"27F4D2"},{"driver_number":63,"first_name":"George","last_name":"Russell","team_name":"Mercedes","team_colour":"27F4D2"},{"driver_number":14,"first_name":"Fernando","last_name":"Alonso","team_name":"Aston Martin","team_colour":"229971"}]"#.utf8)
let f1Race = SportsRacing.openF1Results(Data(#"[{"position":null,"driver_number":14,"number_of_laps":34,"points":0.0,"dnf":true,"dns":false,"dsq":false,"gap_to_leader":null,"duration":null},{"position":2,"driver_number":63,"number_of_laps":57,"points":18.0,"dnf":false,"dns":false,"dsq":false,"gap_to_leader":31.476,"duration":5069.685},{"position":1,"driver_number":12,"number_of_laps":57,"points":25.0,"dnf":false,"dns":false,"dsq":false,"gap_to_leader":0,"duration":5038.209}]"#.utf8),
                                        drivers: f1Drivers, kind: .race)
check(f1Race.map(\.name) == ["Kimi Antonelli", "George Russell", "Fernando Alonso"] && f1Race[0].value == "1:23:58.209"
      && f1Race[1].value == "+31.476" && f1Race[0].points == "25" && f1Race[0].teamColor == 0xFF27F4D2
      && f1Race[2].status == "DNF" && f1Race[2].position == nil && f1Race[2].value == nil,
      "racing: a race's result (time, gap, points, team colour, out last)")
let f1Quali = SportsRacing.openF1Results(Data(#"[{"position":1,"driver_number":63,"duration":[82.557,82.079,81.695],"gap_to_leader":[0.0,0.0,0.0]},{"position":2,"driver_number":12,"duration":[82.708,82.373,81.823],"gap_to_leader":[0.151,0.294,0.128]}]"#.utf8),
                                         drivers: f1Drivers, kind: .qualifying)
check(f1Quali.map(\.value) == ["1:21.695", "+0.128"], "racing: qualifying's last round (best lap, gap)")
let jolpica = SportsRacing.jolpicaStandings(leagueId: "racing/f1",
    drivers: Data(#"{"MRData":{"StandingsTable":{"StandingsLists":[{"DriverStandings":[{"position":"1","points":"427","wins":"10","Driver":{"driverId":"antonelli","givenName":"Andrea Kimi","familyName":"Antonelli"},"Constructors":[{"name":"Mercedes"}]}]}]}}}"#.utf8),
    teams: Data(#"{"MRData":{"StandingsTable":{"StandingsLists":[{"ConstructorStandings":[{"position":"1","points":"709","wins":"13","Constructor":{"constructorId":"mercedes","name":"Mercedes"}}]}]}}}"#.utf8))
check(jolpica?.groups.map(\.name) == ["Drivers", "Constructors"] && jolpica?.groups[0].rows[0].name == "Andrea Kimi Antonelli"
      && jolpica?.groups[0].rows[0].values["points"] == "427" && jolpica?.groups[1].rows[0].values["wins"] == "13"
      && jolpica?.kind == .racing,
      "racing: Jolpica's championships (drivers, constructors)")
let motoEvents = SportsRacing.motoGPEvents(Data(#"[{"id":"t1","test":true,"name":"VALENCIA TEST","date_start":"2026-12-01","date_end":"2026-12-01","status":"NOT-STARTED","circuit":{"name":"Ricardo Tormo"}},{"id":"e1","test":false,"name":"GRAND PRIX OF VALENCIA","sponsored_name":"MOTUL GRAND PRIX OF VALENCIA","date_start":"2026-11-27","date_end":"2026-11-29","status":"FINISHED","circuit":{"name":"Circuit Ricardo Tormo","place":"Cheste"}}]"#.utf8),
                                           leagueId: "guide/motogp")
check(motoEvents.count == 1 && motoEvents[0].title == "Motul Grand Prix of Valencia" && !motoEvents[0].hasTime
      && motoEvents[0].state == .post && motoEvents[0].venue == "Circuit Ricardo Tormo" && motoEvents[0].espnId == "e1",
      "racing: MotoGP's weekends (tests left out), named, several days")
let motoSessions = SportsRacing.motoGPSessions(Data(#"[{"id":"r","type":"RAC","date":"2026-11-29T14:00:00+00:00"},{"id":"w","type":"WUP","date":"2026-11-29T09:40:00+00:00"},{"id":"q2","type":"Q","number":2,"date":"2026-11-28T11:15:00+00:00"},{"id":"f1","type":"FP","number":1,"date":"2026-11-27T10:45:00+00:00"},{"id":"s","type":"SPR","date":"2026-11-28T15:25:00+00:00"}]"#.utf8))
check(motoSessions.map(\.name) == ["FP1", "Q2", "Sprint", "Race"], "racing: MotoGP's sessions in order, warm-up left out")
let motoRace = SportsRacing.motoGPClassification(Data(#"{"classification":[{"position":1,"rider":{"full_name":"Raul Fernandez","number":25,"country":{"iso":"ES"}},"team":{"name":"Trackhouse"},"gap":{"first":"0.000","lap":"0"},"time":"40:46.900","points":25,"status":"INSTND","total_laps":27},{"position":2,"rider":{"full_name":"Marc Marquez","number":93,"country":{"iso":"ES"}},"team":{"name":"Ducati"},"gap":{"first":"10.309","lap":"0"},"points":20,"status":"INSTND"},{"position":null,"rider":{"full_name":"Someone","number":1,"country":{"iso":"IT"}},"gap":{"first":"","lap":""},"status":"OUTSTND"}]}"#.utf8),
                                                  kind: .race)
check(motoRace.map(\.value) == ["40:46.900", "+10.309", nil] && motoRace[0].flag == "🇪🇸" && motoRace[2].status == "DNF"
      && motoRace[1].points == "20" && motoRace[0].number == "25",
      "racing: MotoGP's result (time, gap, flag, out)")
check(SportsRacing.titleCase("QATAR AIRWAYS GRAND PRIX OF QATAR") == "Qatar Airways Grand Prix of Qatar"
      && SportsRacing.lapTime(81.695) == "1:21.695" && SportsRacing.raceTime(2446.9) == "40:46.900",
      "racing: names and times")

print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
