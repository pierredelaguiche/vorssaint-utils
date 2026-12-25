// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreImage
import Foundation

/// Decisions behind zig~zag's controls in the island, kept out of views and
/// sockets so they can be tested.
enum ZigZagSupport {
    /// zig~zag's "next" modes the island offers, as the add-on names their
    /// families (each family covers the menu ids zig~zag uses for it).
    enum Mode: String, CaseIterable, Equatable {
        case navigate, community, surprise, release, loop

        /// zig~zag's own label on its menu row, kept as zig~zag writes it.
        var zigZagLabel: String {
            switch self {
            case .navigate: return "navigate"
            case .community: return "community"
            case .surprise: return "surprise me"
            case .release: return "next track"
            case .loop: return "Loop"
            }
        }

        var symbolName: String {
            switch self {
            case .navigate: return "safari"
            case .community: return "person.3"
            case .surprise: return "sparkles"
            case .release: return "opticaldisc"
            case .loop: return "repeat.1"
            }
        }

        func help(_ text: NotchZigZagStrings) -> String {
            switch self {
            case .navigate: return text.navigate
            case .community: return text.community
            case .surprise: return text.surprise
            case .release: return text.release
            case .loop: return text.loop
            }
        }
    }

    /// What the add-on reports about the zig~zag tab it follows.
    struct State: Equatable {
        var title: String?
        var artist: String?
        var album: String?
        var artwork: URL?
        var playing: Bool
        var mode: Mode?
        var modeLabel: String?
        var canGoBack: Bool
        var canGoNext: Bool
        var hasPlayer: Bool
        /// zig~zag's random button: Explore signed in, shuffle signed out.
        var canShuffle = false
        /// Whether zig~zag offers its next modes (only signed in).
        var hasModes = false
        /// Whether the page has zig~zag's map to show.
        var hasMap = false
        /// zig~zag's own icon for its random button (a small white PNG data
        /// URL the add-on draws from the page), shown on the island's.
        var shuffleIcon: String?
        /// The site's extra buttons, in the shape every site adapter uses
        /// (the add-on's `controls`). zig~zag's is random.
        var actions: [SiteAction] = []
        /// Whether the add-on sent `controls` (it then knows the `action` command).
        var hasSiteControls = false

        static func decode(_ value: Any?) -> State? {
            guard let object = value as? [String: Any] else { return nil }
            func text(_ key: String, limit: Int = 512) -> String? {
                guard let raw = object[key] as? String else { return nil }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
            }
            let modeInfo = object["mode"] as? [String: Any]
            let artwork = text("artwork", limit: 2_048).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            let label = (modeInfo?["label"] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
            let controls = object["controls"] as? [String: Any]
            let shuffleIcon = (object["shuffleIcon"] as? String).flatMap(ZigZagSupport.iconDataURL)
            let canShuffle = object["canShuffle"] as? Bool ?? false
            // An add-on from before site controls reports only random.
            let actions = controls.map { SiteAction.decodeList($0["actions"]) }
                ?? (canShuffle ? [SiteAction(id: SiteAction.random, label: "Explore", symbol: "sailboat", icon: shuffleIcon)] : [])
            return State(title: text("title"), artist: text("artist"), album: text("album"), artwork: artwork,
                         playing: object["playing"] as? Bool ?? false,
                         mode: (modeInfo?["family"] as? String).flatMap(Mode.init(rawValue:)) ?? label.flatMap(mode(forLabel:)),
                         modeLabel: label?.isEmpty == false ? label : nil,
                         canGoBack: object["canGoBack"] as? Bool ?? false,
                         canGoNext: object["canGoNext"] as? Bool ?? false,
                         hasPlayer: object["hasPlayer"] as? Bool ?? false,
                         canShuffle: controls == nil ? canShuffle : actions.contains { $0.id == SiteAction.random },
                         // An older add-on does not say; it reports a mode only signed in.
                         hasModes: controls?["modes"] as? Bool ?? object["hasModes"] as? Bool ?? (modeInfo?["family"] is String),
                         hasMap: controls?["map"] as? Bool ?? object["hasMap"] as? Bool ?? false,
                         shuffleIcon: shuffleIcon,
                         actions: actions, hasSiteControls: controls != nil)
        }
    }

    /// What pressing one of the site's buttons sends: found by its id in the
    /// latest report (the button drawn may carry an older on/off), and
    /// random as shuffle for an add-on from before site controls. Nil for a
    /// button the site no longer has.
    static func siteCommand(for action: SiteAction, state: State?) -> Command? {
        guard let state, state.actions.contains(where: { $0.id == action.id }) else { return nil }
        if action.id == SiteAction.random, !state.hasSiteControls { return .shuffle }
        return .action(action.id)
    }

    /// One of a site's extra buttons (like, repeat, zig~zag's random…), as
    /// its adapter in the add-on describes it. The island draws the site's
    /// own icon when it sends one, else the SF Symbol it names.
    struct SiteAction: Equatable, Identifiable {
        /// zig~zag's random button (Explore, or shuffle signed out).
        static let random = "random"
        static let maximumCount = 6

        var id: String
        var label: String
        var symbol: String?
        /// A small white PNG as a data URL.
        var icon: String?
        /// On or off for a toggle (like, repeat); nil for a plain button.
        var active: Bool? = nil

        static func decodeList(_ value: Any?) -> [SiteAction] {
            guard let list = value as? [[String: Any]] else { return [] }
            var seen = Set<String>()
            return list.compactMap { object -> SiteAction? in
                guard let id = object["id"] as? String, isValidID(id), seen.insert(id).inserted else { return nil }
                let label = (object["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let symbol = (object["symbol"] as? String).flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil }
                return SiteAction(id: id, label: String((label?.isEmpty == false ? label! : id).prefix(60)), symbol: symbol,
                                  icon: (object["icon"] as? String).flatMap(ZigZagSupport.iconDataURL),
                                  active: object["active"] as? Bool)
            }
            .prefix(maximumCount).map { $0 }
        }

        static func isValidID(_ id: String) -> Bool {
            !id.isEmpty && id.count <= 32 && id.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
    }

    /// The family a button readout names, when the add-on has not seen the menu.
    static func mode(forLabel label: String) -> Mode? {
        switch label.lowercased() {
        case "navigate": return .navigate
        case "community": return .community
        case "surprise me": return .surprise
        case "loop": return .loop
        default: return nil
        }
    }

    /// A row of zig~zag's ▾ menu as the page shows it now.
    struct ModeRow: Equatable {
        var id: String
        var label: String
        var family: Mode?
        var disabled = false

        static func decodeList(_ answer: [String: Any]?) -> [ModeRow]? {
            guard let answer, answer["ok"] as? Bool == true, let list = answer["modes"] as? [[String: Any]] else { return nil }
            return list.compactMap { row in
                guard let id = row["id"] as? String, !id.isEmpty, let label = row["label"] as? String, !label.isEmpty else { return nil }
                return ModeRow(id: String(id.prefix(64)), label: String(label.prefix(80)),
                               family: (row["family"] as? String).flatMap(Mode.init(rawValue:)),
                               disabled: row["disabled"] as? Bool ?? false)
            }
        }
    }

    /// A command for the add-on, with an id its answer carries back.
    enum Command: Equatable {
        case next, back, focus, shuffle
        case mode(Mode, play: Bool)
        /// The rows zig~zag's ▾ menu offers now, and one of them picked.
        case modes
        case modeRow(ModeRow, play: Bool)
        /// A snapshot of zig~zag's map, cropped to `aspect` (width / height)
        /// and `width` pixels wide.
        case map(aspect: Double, width: Int, region: CGRect? = nil, known: String? = nil)
        /// zig~zag's own map moved: a drag (start, move, end) or the wheel, at
        /// a point of the world.
        case mapDrag(MapPoint, phase: String)
        case mapWheel(MapPoint, deltaY: Double, pinch: Bool)
        /// The pointer over the map, or a click there, at a point of that
        /// crop from 0 to 1 on each axis.
        case mapHover(MapPoint)
        case mapClick(MapPoint)
        case mapLeave
        /// Play, pause or skip one tab of the list, or bring it forward.
        case tab(Int, TabAction)
        /// A frame of a tab's video, `width` pixels wide, for its card.
        case thumb(Int, width: Int)
        /// One tab's track to a place, in seconds.
        case seek(Int, position: Double)
        /// One of the site's extra buttons, by its id.
        case action(String)
        /// A site ignored no more, by its name.
        case unignore(String)

        func message(id: UUID) -> [String: Any] {
            let command = { (action: String) -> [String: Any] in ["type": "command", "id": id.uuidString, "action": action] }
            switch self {
            case .next: return command("next")
            case .back: return command("back")
            case .shuffle: return command("shuffle")
            case .focus: return ["type": "focus", "id": id.uuidString]
            case .mode(let mode, let play):
                return command("mode").merging(["mode": mode.rawValue, "play": play]) { $1 }
            case .modes: return command("modes")
            case .modeRow(let row, let play):
                return command("mode").merging(["row": row.id, "mode": row.family?.rawValue ?? "", "play": play]) { $1 }
            case .map(let aspect, let width, let region, let known):
                var fields: [String: Any] = ["aspect": aspect, "width": width]
                if let region {
                    fields.merge(["rx": Double(region.minX), "ry": Double(region.minY),
                                  "rw": Double(region.width), "rh": Double(region.height)]) { $1 }
                }
                if let known { fields["known"] = known }
                return command("map").merging(fields) { $1 }
            case .mapDrag(let point, let phase):
                return command("mapDrag").merging(point.fields.merging(["phase": phase]) { $1 }) { $1 }
            case .mapWheel(let point, let deltaY, let pinch):
                return command("mapWheel").merging(point.fields.merging(["deltaY": deltaY, "pinch": pinch]) { $1 }) { $1 }
            case .mapHover(let point):
                return command("mapHover").merging(point.fields) { $1 }
            case .mapClick(let point):
                return command("mapClick").merging(point.fields) { $1 }
            case .mapLeave: return command("mapLeave")
            case .tab(let tab, .focus): return ["type": "focus", "id": id.uuidString, "tab": tab]
            case .tab(let tab, .unload): return ["type": "unload", "id": id.uuidString, "tab": tab]
            case .tab(let tab, .ignore): return ["type": "ignore", "id": id.uuidString, "tab": tab]
            case .unignore(let host): return ["type": "unignore", "id": id.uuidString, "host": host]
            case .tab(let tab, let action): return command(action.rawValue).merging(["tab": tab]) { $1 }
            case .thumb(let tab, let width): return command("thumb").merging(["tab": tab, "width": width]) { $1 }
            case .seek(let tab, let position): return command("seek").merging(["tab": tab, "position": position]) { $1 }
            case .action(let id): return command("action").merging(["button": id]) { $1 }
            }
        }

        /// The browser slot a command about one tab goes to, with the tab as
        /// that browser numbers it; nil for the others (zig~zag's browser).
        func routed() -> (slot: Int?, command: Command) {
            switch self {
            case .tab(let id, let action):
                guard let local = ZigZagSupport.localID(id) else { return (nil, self) }
                return (local.slot, .tab(local.id, action))
            case .thumb(let id, let width):
                guard let local = ZigZagSupport.localID(id) else { return (nil, self) }
                return (local.slot, .thumb(local.id, width: width))
            case .seek(let id, let position):
                guard let local = ZigZagSupport.localID(id) else { return (nil, self) }
                return (local.slot, .seek(local.id, position: position))
            default: return (nil, self)
            }
        }
    }

    enum TabAction: String, Equatable {
        case play, pause, toggle, next, focus
        /// The site's own "previous" (the add-on calls it back).
        case back
        /// Firefox's "Unload tab": it stays, unloaded, until opened again.
        case unload
        /// Leave the tab's site out of the list from now on (the add-on
        /// keeps the list, and stops looking for media there).
        case ignore
    }

    /// Play/pause as the person sees it: a toggle becomes what the tab's
    /// card or player shows it needs. The add-on toggles by its own reading,
    /// which lags (Firefox keeps a tab "audible" for seconds after it
    /// stopped, a page can stop while its tab still sounds), so a toggle
    /// could play what the island shows playing, and a second press, made
    /// because nothing seemed to happen, undo the first. Every add-on knows
    /// play and pause.
    /// What a click on a cover or a card's picture sends before the app
    /// presses the browser's picture-in-picture shortcut: "show this tab"
    /// (selected, its window and the browser forward), as for zig~zag's own
    /// tab when none is named. The add-on has no picture-in-picture command
    /// of its own; nothing but such a click sends it. Nil for the app's card.
    static func pictureInPictureCommand(tab: Int?) -> Command? {
        guard let tab else { return .focus }
        return tab == appCardID ? nil : .tab(tab, .focus)
    }

    static func resolved(_ action: TabAction, for tab: Tab?) -> TabAction {
        guard action == .toggle, let tab else { return action }
        return tab.playing ? .pause : .play
    }

    /// Play and pause asked of tabs, shown at once until the add-on's reports
    /// agree or a few seconds pass: a tab Firefox only hears stays audible
    /// for a moment after it paused, and the card would keep its pause
    /// button meanwhile.
    struct PendingPlay {
        static let patience: TimeInterval = 4

        private(set) var wanted: [Int: (playing: Bool, at: Date)] = [:]

        mutating func expect(_ tab: Int, playing: Bool, now: Date = Date()) {
            wanted[tab] = (playing, now)
        }

        /// The tabs as the person asked for them; a report that agrees, or
        /// the end of the wait, ends each request.
        mutating func apply(_ tabs: [Tab], now: Date = Date()) -> [Tab] {
            wanted = wanted.filter { id, want in
                now.timeIntervalSince(want.at) < Self.patience
                    && tabs.contains { $0.id == id && $0.playing != want.playing }
            }
            return tabs.map { tab in
                guard let want = wanted[tab.id] else { return tab }
                var shown = tab
                shown.playing = want.playing
                return shown
            }
        }

        /// The add-on refused the request (or could not be reached): the
        /// reports show again at once.
        mutating func cancel(_ tab: Int) { wanted.removeValue(forKey: tab) }

        /// The add-on lists a tab under another id: its request follows.
        mutating func rename(_ old: Int, to new: Int) {
            if let want = wanted.removeValue(forKey: old) { wanted[new] = want }
        }

        /// When the earliest request runs out, to show the reports again.
        var nextExpiry: Date? { wanted.values.map { $0.at.addingTimeInterval(Self.patience) }.min() }
    }

    /// A tab playing in the browser, as the add-on lists them when "Show
    /// other tabs playing" is on.
    struct Tab: Equatable, Identifiable {
        var id: Int
        var site: String
        var title: String?
        var artist: String?
        var playing: Bool
        var canPlay: Bool
        var canGoNext: Bool
        /// The site has a "previous".
        var canGoBack = false
        /// Firefox's picture-in-picture can take its video now.
        var pip = false
        /// The card's picture: the cover (or the page's preview image), and
        /// the site's icon; whether the add-on can send a frame of its video.
        var artwork: URL? = nil
        var icon: URL? = nil
        var hasVideo = false
        /// The tab zig~zag's controls follow.
        var zigZag = false
        /// Where the track is, in seconds, when it has an end.
        var position: Double? = nil
        var duration: Double? = nil
        /// The browser folder (tab group) the tab sits in.
        var folder: Folder? = nil
        /// Firefox's own id for the tab, when known: from a tab Firefox only
        /// hears (its id is `heardBase` plus it), from the add-on's
        /// `browserTab`, or carried over from the heard entry a page entry
        /// replaced (`replacements`).
        var browserTab: Int? = nil

        /// A click on its picture tries picture-in-picture: every browser
        /// tab, whatever its `pip` says; never the app's own card.
        var takesPictureInPicture: Bool { id != ZigZagSupport.appCardID }

        /// What keeps a card the same card when the add-on lists its tab
        /// under another id.
        var cardKey: String { browserTab.map { "browser-\($0)" } ?? "tab-\(id)" }

        /// As many as the add-on sends at most.
        static let maximumTabs = 24

        static func decodeList(_ value: Any?) -> [Tab] {
            guard let list = value as? [[String: Any]] else { return [] }
            // Each id once (the cards, their order and the sources are keyed
            // by it), and never a negative one, which the app's own card has.
            var seen = Set<Int>()
            return list.prefix(maximumTabs).compactMap { object in
                guard let id = object["id"] as? Int, id >= 0, seen.insert(id).inserted else { return nil }
                func text(_ key: String) -> String? {
                    guard let raw = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty else { return nil }
                    return String(raw.prefix(300))
                }
                func link(_ key: String) -> URL? {
                    guard let raw = object[key] as? String, raw.utf8.count <= 2_048, let url = URL(string: raw),
                          url.scheme == "https", url.host != nil else { return nil }
                    return url
                }
                return Tab(id: id, site: text("site") ?? "", title: text("title"), artist: text("artist"),
                           playing: object["playing"] as? Bool ?? false, canPlay: object["canPlay"] as? Bool ?? false,
                           canGoNext: object["canGoNext"] as? Bool ?? false,
                           canGoBack: object["canGoBack"] as? Bool ?? false, pip: object["pip"] as? Bool ?? false, artwork: link("artwork"), icon: link("icon"),
                           hasVideo: object["hasVideo"] as? Bool ?? false, zigZag: object["zigZag"] as? Bool ?? false,
                           position: (object["position"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                           duration: (object["duration"] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                           folder: Folder(object["folder"]),
                           browserTab: (object["browserTab"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
                               ?? (id >= heardBase ? id - heardBase : nil))
            }
        }
    }

    /// Cards only when there is a choice: one tab keeps the player.
    static func showsCards(_ tabs: [Tab]) -> Bool { tabs.count >= 2 }

    /// Whether the island turns the player into cards: the add-on's list
    /// is fresh, tabs are to be listed, and there is a choice. What macOS's
    /// own Now Playing names does not count: tabs are sources of their own,
    /// and that reading comes and goes (a browser between videos, an app
    /// with no title), which turned the cards back into the player and
    /// back again with each reading.
    static func wantsCards(running: Bool, fresh: Bool, listsTabs: Bool, listed: [Tab]) -> Bool {
        running && fresh && listsTabs && showsCards(listed)
    }

    /// The cards stay through a short drop: a tab's page reloading leaves
    /// the list for a moment, a report can be late. They go at once when the
    /// feature, the list or the add-on itself is gone.
    struct CardsHold {
        static let grace: TimeInterval = 2

        private(set) var shown = false
        private(set) var lostAt: Date?

        mutating func update(wanted: Bool, allowed: Bool, now: Date = Date()) -> Bool {
            if wanted && allowed {
                shown = true
                lostAt = nil
            } else if !allowed || !shown {
                shown = false
                lostAt = nil
            } else if let lostAt {
                if now.timeIntervalSince(lostAt) >= Self.grace { shown = false; self.lostAt = nil }
            } else {
                lostAt = now
            }
            return shown
        }

        /// When a drop being held through ends, to decide again then.
        var holdEnds: Date? { lostAt.map { $0.addingTimeInterval(Self.grace) } }
    }

    /// A tab as a Now Playing reading: the browser's app, the tab's track,
    /// its place as of the add-on's report, and commands of its own.
    static func playback(of tab: Tab, bundle: String?, pid: Int32, at reportedAt: Date) -> NotchPlayback {
        let duration = tab.duration ?? 0
        var playback = NotchPlayback(
            track: RadialNowPlayingSnapshot(title: tab.title, artist: tab.artist ?? tab.site, album: nil, artworkData: nil,
                                            appBundleIdentifier: bundle, appPID: pid),
            isPlaying: tab.playing, elapsed: tab.position ?? 0, duration: duration, rate: 1, sampledAt: reportedAt,
            canSeek: duration > 0)
        playback.hasPosition = duration > 0 && tab.position != nil
        // The same song when the add-on lists its tab under another id.
        playback.itemIdentifier = tab.cardKey
        playback.commandContext = NotchPlaybackContext(pid: pid, revision: tabRevision(tab.id))
        playback.canSendCommandsDirectly = true
        playback.canSkipNext = tab.canGoNext
        playback.canSkipPrevious = tab.canGoBack
        return playback
    }

    /// A stable command context per tab.
    static func tabRevision(_ id: Int) -> UUID {
        let hex = String(format: "%012llx", UInt64(truncatingIfNeeded: id))
        return UUID(uuidString: "7AB00000-0000-4000-8000-\(hex.suffix(12))") ?? UUID()
    }

    /// Whether a newer reading of a tab says nothing new: the same track,
    /// state and commands, and a position where the older one put it.
    static func samePlayback(_ old: NotchPlayback, _ new: NotchPlayback, now: Date = Date()) -> Bool {
        old.track == new.track && old.isPlaying == new.isPlaying && old.duration == new.duration
            && old.canSkipNext == new.canSkipNext && old.hasPosition == new.hasPosition
            && abs(old.position(at: now) - new.position(at: now)) < 2
    }

    /// The add-on's ids for tabs Firefox only hears: this plus Firefox's id.
    static let heardBase = 1_000_000

    /// Tabs listed under a new id that are an entry of the previous list
    /// (new id → old id): the add-on lists a tab it only heard (id from
    /// `heardBase`) as a page once its scripts reach it, or the other way
    /// round. The same browser tab when both say so; else the one entry of
    /// a site that left as the one of that site that came, in the same
    /// report.
    static func replacements(from old: [Tab], to new: [Tab]) -> [Int: Int] {
        let oldIDs = Set(old.map(\.id)), newIDs = Set(new.map(\.id))
        let gone = old.filter { !newIDs.contains($0.id) }, came = new.filter { !oldIDs.contains($0.id) }
        var result: [Int: Int] = [:]
        var taken = Set<Int>()
        for tab in came {
            guard let browserTab = tab.browserTab,
                  let match = gone.first(where: { $0.browserTab == browserTab && !taken.contains($0.id) }) else { continue }
            result[tab.id] = match.id
            taken.insert(match.id)
        }
        for tab in came where result[tab.id] == nil && !tab.site.isEmpty {
            // Two entries that both name their browser tab, and not the same
            // one, are two tabs, whatever their site.
            let left = gone.filter { $0.site == tab.site && !taken.contains($0.id)
                && ($0.id >= heardBase) != (tab.id >= heardBase)
                && (tab.browserTab == nil || $0.browserTab == nil) }
            let arriving = came.filter { $0.site == tab.site && result[$0.id] == nil }
            guard left.count == 1, arriving.count == 1 else { continue }
            result[tab.id] = left[0].id
            taken.insert(left[0].id)
        }
        return result
    }

    // MARK: Several browsers

    /// The add-on can run in several browsers (or profiles) at once, each
    /// with a connection of its own. Each holds a slot (0 to 7); its ids move
    /// to a span of their own, so two browsers' tab 5 are two cards, and a
    /// command goes back to the browser its tab came from. Slot 0, the first
    /// browser, keeps its ids as they are.
    static let sourceSpan = 10_000_000
    static let maximumSources = 8

    static func globalID(_ id: Int, slot: Int) -> Int { slot * sourceSpan + id }

    /// The slot and the browser's own id behind an id of the merged list.
    static func localID(_ id: Int) -> (slot: Int, id: Int)? {
        guard id >= 0, id < sourceSpan * maximumSources else { return nil }
        return (id / sourceSpan, id % sourceSpan)
    }

    /// One browser's latest report.
    struct SourceReport {
        var slot: Int
        var state: State?
        var tabs: [Tab]
        var ignored: [String]
        var receivedAt: Date
    }

    /// The reports as one: every fresh browser's tabs (and the newest
    /// browser's, fresh or not, so one browser alone behaves as before), the
    /// zig~zag the controls follow, and every browser's ignored sites.
    struct MergedReports: Equatable {
        var state: State?
        var stateSlot: Int?
        var tabs: [Tab] = []
        var ignored: [String] = []
        var receivedAt: Date?
        var slots: [Int] = []
    }

    static func merge(_ reports: [SourceReport], now: Date) -> MergedReports {
        guard let newest = reports.map(\.receivedAt).max() else { return MergedReports() }
        let included = reports
            .filter { $0.receivedAt == newest || now.timeIntervalSince($0.receivedAt) < freshness }
            .sorted { $0.slot < $1.slot }
        // zig~zag's row follows one browser: the one playing it, else the
        // one that reported it last. Its tab alone stays zig~zag's card.
        let withState = included.filter { $0.state != nil }
        let owner = withState.first { $0.state?.playing == true } ?? withState.max { $0.receivedAt < $1.receivedAt }
        var merged = MergedReports(state: owner?.state, stateSlot: owner?.slot, receivedAt: newest,
                                   slots: included.map(\.slot))
        for report in included {
            for var tab in report.tabs where tab.id < sourceSpan && (tab.browserTab ?? 0) < sourceSpan {
                tab.id = globalID(tab.id, slot: report.slot)
                tab.browserTab = tab.browserTab.map { globalID($0, slot: report.slot) }
                if let owner, owner.slot != report.slot { tab.zigZag = false }
                merged.tabs.append(tab)
            }
            for host in report.ignored where !merged.ignored.contains(host) { merged.ignored.append(host) }
        }
        merged.tabs = capped(merged.tabs)
        return merged
    }

    /// At most `Tab.maximumTabs`, in their order: tabs playing and zig~zag's
    /// first, then the latest of the others (the add-on lists latest last).
    static func capped(_ tabs: [Tab]) -> [Tab] {
        guard tabs.count > Tab.maximumTabs else { return tabs }
        var keep = Set(tabs.filter { $0.playing || $0.zigZag }.suffix(Tab.maximumTabs).map(\.id))
        for tab in tabs.reversed() where keep.count < Tab.maximumTabs { keep.insert(tab.id) }
        return tabs.filter { keep.contains($0.id) }
    }

    /// The card of an app playing outside the browser (Spotify, Music…),
    /// listed first with the browser's tabs; its buttons drive that app.
    static let appCardID = -1

    /// The list the cards show: the browser's tabs, with the app macOS plays
    /// on top when it is not the browser.
    static func listedTabs(_ tabs: [Tab], app: Tab?) -> [Tab] {
        guard let app, !tabs.isEmpty else { return tabs }
        return [app] + tabs
    }

    /// A browser folder: Zen's folders are Firefox's tab groups.
    struct Folder: Equatable, Hashable {
        var id: Int
        var title: String
        /// Firefox's names: blue, cyan, grey, green, orange, pink, purple, red, yellow.
        var color: String

        init(id: Int, title: String, color: String) { self.id = id; self.title = title; self.color = color }

        init?(_ value: Any?) {
            guard let object = value as? [String: Any], let id = object["id"] as? Int, id >= 0 else { return nil }
            self.id = id
            title = String(((object["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            color = String(((object["color"] as? String) ?? "grey").prefix(16))
        }
    }

    /// What one card holds: a tab, or paused tabs of one site folded
    /// together when there are more tabs than room.
    enum CardItem: Equatable, Identifiable {
        case tab(Tab)
        case group(site: String, tabs: [Tab])
        /// Paused tabs of one browser folder, one row each.
        case folder(Folder, tabs: [Tab])

        var id: String {
            switch self {
            case .tab(let tab): return tab.cardKey
            case .group(let site, _): return "group-\(site)"
            case .folder(let folder, _): return "folder-\(folder.id)"
            }
        }
        var tabs: [Tab] {
            switch self {
            case .tab(let tab): return [tab]
            case .group(_, let tabs), .folder(_, let tabs): return tabs
            }
        }
        var isFolder: Bool { if case .folder = self { return true }; return false }
        var isZigZag: Bool { tabs.contains(where: \.zigZag) }
    }

    /// The cards and their columns: one column, folding paused tabs as
    /// needed; two side by side only when very crowded (one column would
    /// still scroll) and the island is wide enough for two.
    static let minimumCardWidth: CGFloat = 250
    static func cardLayout(_ tabs: [Tab], width: CGFloat, startedAt: [Int: Date] = [:]) -> (items: [CardItem], columns: Int) {
        let single = cardItems(tabs, room: visibleCards, startedAt: startedAt)
        guard listHeight(single, columns: 1) > listLimit, width >= minimumCardWidth * 2 + cardGap else { return (single, 1) }
        return (cardItems(tabs, room: visibleCards * 2, startedAt: startedAt), 2)
    }

    /// The cards in three blocks: what plays, in the order it started (else
    /// the queue's), whatever folder it sits in; then the paused tabs outside
    /// folders, in the queue's order; then one group per browser folder of
    /// two or more paused tabs, one row each (a folder's only paused tab is
    /// a card of its own, with the others). With more tabs than room, paused tabs of
    /// the same site fold into one card (in the place of the first), the site
    /// with the most first, until they fit; what plays never folds, nor
    /// zig~zag's tab.
    static func cardItems(_ tabs: [Tab], room: Int, startedAt: [Int: Date] = [:]) -> [CardItem] {
        let queue = Dictionary(tabs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playing = tabs.filter(\.playing).sorted { a, b in
            switch (startedAt[a.id], startedAt[b.id]) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return queue[a.id, default: 0] < queue[b.id, default: 0]
            }
        }
        let inFolder = { (tab: Tab) in !tab.playing && !tab.zigZag && tab.folder != nil }
        var folders: [(Folder, [Tab])] = []
        for tab in tabs where inFolder(tab) {
            guard let folder = tab.folder else { continue }
            if let at = folders.firstIndex(where: { $0.0.id == folder.id }) { folders[at].1.append(tab) }
            else { folders.append((folder, [tab])) }
        }
        let lone = Set(folders.filter { $0.1.count < 2 }.flatMap { $0.1.map(\.id) })
        folders.removeAll { $0.1.count < 2 }
        let folded = foldBySite(playing + tabs.filter { !$0.playing && (!inFolder($0) || lone.contains($0.id)) }, room: room)
        return folded + folders.map { CardItem.folder($0.0, tabs: $0.1) }
    }

    private static func foldBySite(_ tabs: [Tab], room: Int) -> [CardItem] {
        var items = tabs.map(CardItem.tab)
        guard items.count > room else { return items }
        let foldable = Dictionary(grouping: tabs.filter { !$0.playing && !$0.zigZag && !$0.site.isEmpty }, by: \.site)
            .filter { $0.value.count >= 2 }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
        for (site, members) in foldable where items.count > room {
            let ids = Set(members.map(\.id))
            guard let first = items.firstIndex(where: { if case .tab(let tab) = $0 { return ids.contains(tab.id) }; return false })
            else { continue }
            items.removeAll { if case .tab(let tab) = $0 { return ids.contains(tab.id) && tab.id != members[0].id }; return false }
            let at = min(first, items.count - 1)
            items[at] = .group(site: site, tabs: members)
        }
        return items
    }

    /// The width the cards last had, which sets their columns (the cards'
    /// view measures it).
    static var cardsWidth: CGFloat = 0

    /// How far a card's progress bar reaches, `elapsed` seconds after the
    /// report: it moves on while the tab plays, and stays within the track.
    static func progress(of tab: Tab, elapsed: TimeInterval) -> Double? {
        guard let duration = tab.duration, let position = tab.position else { return nil }
        let now = position + (tab.playing ? max(0, elapsed) : 0)
        return min(1, max(0, now / duration))
    }

    /// A card's jumps back and forward: for a track with an end and a known
    /// place, the add-on (or macOS, for the app's card) seeks it.
    static let skipSeconds: Double = 10
    /// Two card buttons and their spacing.
    static let cardSkipRoom: CGFloat = 64
    static func skips(_ tab: Tab) -> Bool { tab.duration != nil && tab.position != nil }

    /// The first tab of each site, in order (a card's menu ignores a site once).
    static func oneTabPerSite(_ tabs: [Tab]) -> [Tab] {
        var seen = Set<String>()
        return tabs.filter { seen.insert($0.site).inserted }
    }

    /// The sites the add-on ignores, as it names them (host names).
    static func ignoredSites(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        var seen = Set<String>()
        return list.prefix(200).compactMap { item in
            guard let host = (item as? String)?.lowercased() else { return nil }
            guard host.count <= 253, host.contains("."), host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
                  seen.insert(host).inserted else { return nil }
            return host
        }
    }

    /// The sites whose card buttons Settings can choose.
    enum CardSite: CaseIterable {
        case youTube, soundCloud, zigZag

        var name: String {
            switch self {
            case .youTube: return "YouTube"
            case .soundCloud: return "SoundCloud"
            case .zigZag: return "zig~zag"
            }
        }

        var jumpsKey: String {
            switch self {
            case .youTube: return DefaultsKey.notchCardJumpsYouTube
            case .soundCloud: return DefaultsKey.notchCardJumpsSoundCloud
            case .zigZag: return DefaultsKey.notchCardJumpsZigZag
            }
        }

        var trackButtonsKey: String {
            switch self {
            case .youTube: return DefaultsKey.notchCardTrackButtonsYouTube
            case .soundCloud: return DefaultsKey.notchCardTrackButtonsSoundCloud
            case .zigZag: return DefaultsKey.notchCardTrackButtonsZigZag
            }
        }

        /// The site a tab's address (its host, as the add-on names it) is.
        init?(host: String) {
            let host = host.lowercased()
            func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
            if on("youtube.com") || on("youtu.be") { self = .youTube }
            else if on("soundcloud.com") { self = .soundCloud }
            else if on("zig-zag.fm") { self = .zigZag }
            else { return nil }
        }
    }

    /// An option that is on unless turned off (a key never written reads on).
    private static func on(_ key: String, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    /// Whether a card shows the 10-second jumps: its track has an end and a
    /// place, and Settings did not turn them off for its site.
    static func showsJumps(_ tab: Tab, in defaults: UserDefaults = .standard) -> Bool {
        guard skips(tab) else { return false }
        guard let site = CardSite(host: tab.site) else { return true }
        return on(site.jumpsKey, in: defaults)
    }

    /// Whether a card shows previous/next (when its site has them).
    static func showsTrackButtons(_ tab: Tab, in defaults: UserDefaults = .standard) -> Bool {
        guard let site = CardSite(host: tab.site) else { return true }
        return on(site.trackButtonsKey, in: defaults)
    }
    /// Where a jump of `delta` seconds lands, `elapsed` seconds after the
    /// report: within the track, short of its very end (which would end it).
    static func skipTarget(_ tab: Tab, elapsed: TimeInterval, by delta: Double) -> Double? {
        guard let duration = tab.duration, let position = tab.position, delta.isFinite else { return nil }
        let now = min(duration, position + (tab.playing ? max(0, elapsed) : 0))
        return min(max(0, now + delta), max(0, duration - 1))
    }
    /// Whether the cards widen the island for the jumps: one column holding
    /// a card that has them.
    static func cardsWide(_ items: [CardItem], columns: Int, in defaults: UserDefaults = .standard) -> Bool {
        columns == 1 && items.contains { if case .tab(let tab) = $0 { return showsJumps(tab, in: defaults) }; return false }
    }

    /// What the play/pause key does when it follows the browser's tabs:
    /// pause every tab playing, else play the one that played last. Nothing
    /// (the key goes on to macOS) when neither applies.
    static func playKeyActions(tabs: [Tab], lastPlaying: Int?) -> [(tab: Int, action: TabAction)] {
        let playing = tabs.filter(\.playing)
        if !playing.isEmpty { return playing.map { ($0.id, .pause) } }
        if let lastPlaying, let tab = tabs.first(where: { $0.id == lastPlaying }), tab.canPlay {
            return [(tab.id, .play)]
        }
        return []
    }

    /// The play/pause key in a system-defined event: subtype 8, key 16
    /// (NX_KEYTYPE_PLAY); `down` when pressed, false when released.
    static func playKey(subtype: Int, data1: Int) -> (isPlay: Bool, down: Bool) {
        let key = (data1 & 0xFFFF_0000) >> 16
        let state = (data1 & 0xFF00) >> 8
        return (subtype == 8 && key == 16, state == 0x0A)
    }

    /// A zoom from one preview scale to another, as the add-on takes it:
    /// −100·ln(factor), above 0 zooming out as a wheel's deltaY does.
    static func wheelDelta(from before: CGFloat, to after: CGFloat) -> Double {
        guard before > 0, after > 0, before.isFinite, after.isFinite else { return 0 }
        let delta = -100 * log(Double(after / before))
        return abs(delta) < 0.01 ? 0 : delta
    }

    /// Zoom steps for zig~zag's own map (past the edge of the picture), one
    /// request at a time. What the wheel or a pinch adds while one is on its
    /// way is summed and sent next, so a quick scroll zooms as far as it was
    /// meant to instead of one small step.
    struct WheelQueue {
        struct Step: Equatable {
            var point: MapPoint
            var deltaY: Double
            var pinch: Bool
        }
        /// What zig~zag's page takes at once (the add-on clamps the same).
        static let maximumDelta = 500.0

        private(set) var inFlight = false
        private(set) var pending: Step?
        /// Which opening of the map the steps belong to: an answer from
        /// before a reset finishes nothing sent since.
        private(set) var generation = 0

        /// The step to send now, or nil while one is on its way.
        mutating func add(_ step: Step) -> Step? {
            guard step.deltaY.isFinite else { return nil }
            if !inFlight {
                inFlight = true
                return Self.clamped(step)
            }
            // Wheel and pinch steps are both a zoom the preview already
            // shows (−100·ln of its factor): they add up, whichever came.
            if var waiting = pending {
                waiting.deltaY += step.deltaY
                waiting.point = step.point
                waiting.pinch = step.pinch
                pending = Self.clamped(waiting)
            } else {
                pending = Self.clamped(step)
            }
            return nil
        }

        /// The previous step was answered (or timed out): the next one to
        /// send, if any. An answer to a step sent before a reset is ignored.
        mutating func finished(generation: Int? = nil) -> Step? {
            if let generation, generation != self.generation { return nil }
            guard let next = pending, abs(next.deltaY) >= 0.5 else {
                pending = nil
                inFlight = false
                return nil
            }
            pending = nil
            return next
        }

        mutating func reset() { pending = nil; inFlight = false; generation += 1 }

        private static func clamped(_ step: Step) -> Step {
            var step = step
            step.deltaY = min(max(step.deltaY, -maximumDelta), maximumDelta)
            return step
        }
    }

    /// A point of the map panel, from 0 to 1 on each axis, and the panel's
    /// aspect, so the add-on finds the same spot on zig~zag's own map.
    struct MapPoint: Equatable {
        var x: Double
        var y: Double
        var aspect: Double

        /// A location in a panel of `size`, kept inside it.
        init(location: CGPoint, in size: CGSize) {
            let width = max(size.width, 1), height = max(size.height, 1)
            x = min(max(location.x / width, 0), 1)
            y = min(max(location.y / height, 0), 1)
            aspect = width / height
        }

        init(x: Double, y: Double, aspect: Double) {
            self.x = x; self.y = y; self.aspect = aspect
        }

        var fields: [String: Any] { ["x": x, "y": y, "aspect": aspect] }
    }

    /// The part of the map's "world" (the add-on's whole snapshot, 0 to 1 on
    /// each axis, the panel's aspect) the panel shows: its centre and zoom (1
    /// shows all of it). The panel pans and zooms here without asking the
    /// add-on; only past the world's edge or its widest view does zig~zag's
    /// own map move.
    struct MapView: Equatable {
        var center = CGPoint(x: 0.5, y: 0.5)
        var zoom: CGFloat = MapView.defaultZoom
        /// zig~zag's whole view: a closer look is zig~zag's own zoom, which
        /// draws the map sharp at any scale (an enlarged picture blurs).
        static let defaultZoom: CGFloat = 1
        static let maxZoom: CGFloat = 8

        var visible: CGRect {
            let side = 1 / zoom
            return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }

        /// A point of the panel (0 to 1) on the world, and back.
        func world(_ panel: CGPoint) -> CGPoint {
            CGPoint(x: center.x + (panel.x - 0.5) / zoom, y: center.y + (panel.y - 0.5) / zoom)
        }
        func panel(_ world: CGPoint) -> CGPoint {
            CGPoint(x: (world.x - center.x) * zoom + 0.5, y: (world.y - center.y) * zoom + 0.5)
        }

        /// Kept inside the world.
        func clamped() -> MapView {
            var view = self
            view.zoom = min(max(zoom, 1), MapView.maxZoom)
            let half = 0.5 / view.zoom
            view.center.x = min(max(center.x, half), 1 - half)
            view.center.y = min(max(center.y, half), 1 - half)
            return view
        }

        /// The view after a drag of `delta` (a fraction of the panel), and the
        /// part of it the world could not follow, in world units.
        func panned(by delta: CGSize) -> (view: MapView, excess: CGSize) {
            var moved = self
            moved.center.x -= delta.width / zoom
            moved.center.y -= delta.height / zoom
            let kept = moved.clamped()
            return (kept, CGSize(width: moved.center.x - kept.center.x, height: moved.center.y - kept.center.y))
        }

        /// The view after zooming by `factor` around a point of the panel,
        /// which stays under the pointer; whether it wanted to go wider than
        /// the whole world.
        func zoomed(by factor: CGFloat, at panel: CGPoint) -> (view: MapView, widerThanWorld: Bool) {
            let anchor = world(panel)
            var view = self
            view.zoom = zoom * factor
            let wider = view.zoom < 1
            view.zoom = min(max(view.zoom, 1), MapView.maxZoom)
            view.center = CGPoint(x: anchor.x - (panel.x - 0.5) / view.zoom, y: anchor.y - (panel.y - 0.5) / view.zoom)
            return (view.clamped(), wider)
        }
    }

    /// While zig~zag's own map zooms (each step goes to the page, a fresh
    /// picture follows), the panel shows the zoom at once: the picture it
    /// has, scaled around the pointer, until the fresh one arrives.
    struct MapPreview: Equatable {
        static let range: ClosedRange<CGFloat> = 0.4...2.5
        /// How long a preview waits for zig~zag's picture, after its last
        /// step was answered, before it lets go (zig~zag at its limit).
        static let patience: TimeInterval = 1.5

        var scale: CGFloat = 1
        var anchor = CGPoint(x: 0.5, y: 0.5)

        var isIdle: Bool { scale == 1 }

        mutating func zoom(by factor: CGFloat, at point: CGPoint) {
            guard factor.isFinite, factor > 0 else { return }
            if isIdle { anchor = point }
            scale = min(max(scale * factor, Self.range.lowerBound), Self.range.upperBound)
        }

        /// A point of the panel (0 to 1) as the preview shows it.
        func shown(_ point: CGPoint) -> CGPoint {
            CGPoint(x: anchor.x + (point.x - anchor.x) * scale, y: anchor.y + (point.y - anchor.y) * scale)
        }

        /// The point of the picture the preview shows at a point of the panel.
        func underlying(_ point: CGPoint) -> CGPoint {
            CGPoint(x: anchor.x + (point.x - anchor.x) / scale, y: anchor.y + (point.y - anchor.y) / scale)
        }
    }

    /// After a click on the map, the panel sails to the tile as zig~zag
    /// does: along a gentle S, slow to leave and slow to arrive. The camera
    /// ends with the tile in the middle, where zig~zag's own map puts it; the
    /// sailboat goes from where it was to the tile.
    struct Voyage: Equatable {
        var camera: CGPoint
        var boat: CGPoint
        var target: CGPoint
        var start: Date
        var duration: TimeInterval

        init(camera: CGPoint, boat: CGPoint?, target: CGPoint, start: Date = Date()) {
            self.camera = camera
            self.boat = boat ?? camera
            self.target = target
            self.start = start
            let distance = hypot(target.x - camera.x, target.y - camera.y)
            duration = min(3.4, max(1.8, 1.6 + Double(distance) * 4))
        }

        /// How far along, 0 to 1, with the speed easing in and out gradually.
        func progress(at date: Date) -> CGFloat {
            let t = CGFloat(min(1, max(0, date.timeIntervalSince(start) / duration)))
            return t * t * t * (t * (t * 6 - 15) + 10)
        }

        func isOver(at date: Date) -> Bool { date.timeIntervalSince(start) >= duration }

        /// A point of the S from `from` to the target.
        static func point(from: CGPoint, to: CGPoint, at e: CGFloat) -> CGPoint {
            let dx = to.x - from.x, dy = to.y - from.y
            // The bends: a fifth of the way out to either side.
            let nx = -dy * 0.2, ny = dx * 0.2
            let p1 = CGPoint(x: from.x + dx / 3 + nx, y: from.y + dy / 3 + ny)
            let p2 = CGPoint(x: from.x + 2 * dx / 3 - nx, y: from.y + 2 * dy / 3 - ny)
            let u = 1 - e
            let a = u * u * u, b = 3 * u * u * e, c = 3 * u * e * e, d = e * e * e
            return CGPoint(x: a * from.x + b * p1.x + c * p2.x + d * to.x,
                           y: a * from.y + b * p1.y + c * p2.y + d * to.y)
        }

        func cameraPoint(at date: Date) -> CGPoint { Self.point(from: camera, to: target, at: progress(at: date)) }
        func boatPoint(at date: Date) -> CGPoint { Self.point(from: boat, to: target, at: progress(at: date)) }
    }

    /// The add-on's answer to a map request.
    struct MapSnapshot {
        var image: Data?
        var unchanged = false
        var hash: String?
        /// zig~zag's sailboat, as a point of the world.
        var boat: CGPoint?
        /// A close-up: the part of the world it shows.
        var region: CGRect?
    }

    static func mapSnapshot(inResult object: [String: Any]) -> MapSnapshot? {
        guard let map = object["map"] as? [String: Any] else { return nil }
        var snapshot = MapSnapshot()
        snapshot.unchanged = map["unchanged"] as? Bool ?? false
        snapshot.hash = (map["hash"] as? String).map { String($0.prefix(16)) }
        if let boat = map["boat"] as? [String: Any], let x = boat["x"] as? Double, let y = boat["y"] as? Double,
           x.isFinite, y.isFinite, abs(x) < 10, abs(y) < 10 {
            snapshot.boat = CGPoint(x: x, y: y)
        }
        if let r = map["region"] as? [String: Any], let x = r["x"] as? Double, let y = r["y"] as? Double,
           let w = r["w"] as? Double, let h = r["h"] as? Double, w > 0, h > 0 {
            snapshot.region = CGRect(x: x, y: y, width: w, height: h)
        }
        if !snapshot.unchanged {
            snapshot.image = mapImage(inResult: object)
            guard snapshot.image != nil else { return nil }
        }
        return snapshot
    }

    /// Snapshots the bridge keeps, by world and region, for a short while
    /// (zig~zag can redraw tiles): the least recently used goes first.
    struct MapCache<Image> {
        var limit = 16
        var lifetime: TimeInterval = 60
        private var entries: [String: (image: Image, at: Date)] = [:]
        private var order: [String] = []

        init(limit: Int = 16, lifetime: TimeInterval = 60) { self.limit = limit; self.lifetime = lifetime }

        static func key(hash: String, region: CGRect?) -> String {
            guard let region else { return hash }
            func r(_ v: CGFloat) -> Int { Int((v * 50).rounded()) }
            return "\(hash)|\(r(region.minX)),\(r(region.minY)),\(r(region.width)),\(r(region.height))"
        }

        mutating func image(for key: String, now: Date = Date()) -> Image? {
            guard let entry = entries[key] else { return nil }
            guard now.timeIntervalSince(entry.at) < lifetime else { remove(key); return nil }
            order.removeAll { $0 == key }; order.append(key)
            return entry.image
        }

        mutating func store(_ image: Image, for key: String, now: Date = Date()) {
            entries[key] = (image, now)
            order.removeAll { $0 == key }; order.append(key)
            while order.count > limit { remove(order[0]) }
        }

        mutating func removeAll() { entries = [:]; order = [] }

        private mutating func remove(_ key: String) {
            entries[key] = nil
            order.removeAll { $0 == key }
        }

        var count: Int { entries.count }
    }

    /// The map panel below zig~zag's row: its height, and whether it is open
    /// (the island's layout reads it, the bridge sets it).
    static let mapPanelHeight: CGFloat = 176
    static var mapShown = false

    /// What the mod adds to the music page. With one tab playing: zig~zag's
    /// row (or the add-on hint) below the transport, and its map below that.
    /// With two or more: cards, one per tab, in place of the player; the
    /// zig~zag card carries zig~zag's controls and the map opens below them.
    /// The bridge sets it; layout reads it.
    struct Section: Equatable {
        var row = true
        var cards = false
        var cardsZigZag = false
        /// How many cards: the list shows up to `visibleCards` rows, then
        /// scrolls; in how many columns.
        var cardCount = 0
        var cardColumns = 1
        /// The whole list's height when it holds folders (else the cards'
        /// rows make it); past `listLimit` it scrolls.
        var listHeight: CGFloat? = nil
        /// A card in one column has the 10-second jumps: the island widens
        /// by `cardSkipRoom` to keep room for the titles.
        var wide = false
    }
    static var section = Section()

    /// One card, top to bottom: the thumbnail, the titles and the buttons
    /// on a line, the progress bar below them.
    static let cardThumbHeight: CGFloat = 44
    static let cardPadding: CGFloat = 8
    static let cardProgressHeight: CGFloat = 3
    static let cardSpacing: CGFloat = 6
    static let cardGap: CGFloat = 6
    static let visibleCards = 3
    static var cardHeight: CGFloat { cardPadding * 2 + cardThumbHeight + cardSpacing + cardProgressHeight }

    /// A folder's group: its name on top, then one row per tab.
    static let folderHeaderHeight: CGFloat = 16
    static let folderRowHeight: CGFloat = 26
    static let folderRowSpacing: CGFloat = 4
    static func folderHeight(rows: Int) -> CGFloat {
        cardPadding * 2 + folderHeaderHeight + CGFloat(rows) * (folderRowHeight + folderRowSpacing)
    }
    /// The tallest the list grows before it scrolls: four cards' worth and a
    /// little more, so two cards and two folders fit without scrolling.
    static var listLimit: CGFloat { 4 * cardHeight + 3 * cardGap + 90 }

    /// The list's whole height: the cards' rows, then the folders' rows (side
    /// by side in two columns, each row as tall as its taller folder).
    /// With `zigZagLast` (the map open) zig~zag's card moves below the
    /// folders, next to the map; in two columns it takes a row of its own.
    static func listHeight(_ items: [CardItem], columns: Int, zigZagLast: Bool = false) -> CGFloat {
        let columns = max(1, columns)
        let ownRow = zigZagLast && columns > 1 && items.contains { !$0.isFolder && $0.isZigZag }
        let cards = items.filter { !$0.isFolder }.count - (ownRow ? 1 : 0)
        let folders = items.compactMap { item -> Int? in
            if case .folder(_, let tabs) = item { return tabs.count }
            return nil
        }
        var blocks: [CGFloat] = []
        let cardRows = (cards + columns - 1) / columns
        blocks += Array(repeating: cardHeight, count: cardRows)
        var index = 0
        while index < folders.count {
            let row = folders[index..<min(folders.count, index + columns)]
            blocks.append(folderHeight(rows: row.max() ?? 0))
            index += columns
        }
        if ownRow { blocks.append(cardHeight) }
        return blocks.reduce(0, +) + CGFloat(max(0, blocks.count - 1)) * cardGap
    }

    /// The section below the transport, with one tab playing.
    static func sectionHeight(_ section: Section, mapShown: Bool, rowHeight: CGFloat, spacing: CGFloat) -> CGFloat {
        guard section.row, !section.cards else { return 0 }
        return rowHeight + (mapShown ? spacing + mapPanelHeight : 0)
    }

    /// The cards, which take the player's place.
    static func cardsHeight(_ section: Section, mapShown: Bool, rowHeight: CGFloat, spacing: CGFloat) -> CGFloat {
        guard section.cards, section.cardCount > 0 else { return 0 }
        let rows = (section.cardCount + max(1, section.cardColumns) - 1) / max(1, section.cardColumns)
        let shown = min(rows, visibleCards)
        var height = section.listHeight.map { min($0, listLimit) }
            ?? CGFloat(shown) * cardHeight + CGFloat(shown - 1) * cardGap
        if section.cardsZigZag {
            // zig~zag's row inside its card, its map below the list.
            height += cardSpacing + rowHeight
            if mapShown { height += spacing + mapPanelHeight }
        }
        return height
    }

    /// A small PNG data URL, as the add-on sends icons.
    static func iconDataURL(_ raw: String) -> String? {
        raw.hasPrefix("data:image/png;base64,") && raw.utf8.count <= 16_000 ? raw : nil
    }

    /// A picture cut to what it draws: its transparent margins, often wider
    /// on one side, would put it off the middle of the place it sits in.
    static func trimmed(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let width = cg.width, height = cg.height
        guard width > 0, height > 0, width * height <= 1_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.bindMemory(to: UInt8.self, capacity: width * height * 4) else { return image }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height { for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY, maxX - minX + 1 < width || maxY - minY + 1 < height,
              let made = context.makeImage(),
              // The bitmap's first row is the image's top row, as for a crop.
              let cut = made.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return image }
        return NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height))
    }

    static func image(dataURL: String?) -> Data? {
        guard let dataURL else { return nil }
        for prefix in ["data:image/jpeg;base64,", "data:image/png;base64,"] where dataURL.hasPrefix(prefix) {
            return Data(base64Encoded: String(dataURL.dropFirst(prefix.count)))
        }
        return nil
    }

    /// A frame of a tab's video in an add-on's answer.
    static func thumbImage(inResult object: [String: Any]) -> Data? {
        guard let thumb = object["thumb"] as? [String: Any], let url = thumb["image"] as? String,
              url.utf8.count < ZigZagBridgeProtocol.maximumMessageBytes else { return nil }
        return image(dataURL: url)
    }

    /// The snapshot image in an add-on's answer: a base64 WebP (sharper for
    /// its size), JPEG or PNG data URL.
    static func mapImage(inResult object: [String: Any]) -> Data? {
        guard let map = object["map"] as? [String: Any], let url = map["image"] as? String,
              url.utf8.count < ZigZagBridgeProtocol.maximumMessageBytes else { return nil }
        for prefix in ["data:image/webp;base64,", "data:image/jpeg;base64,", "data:image/png;base64,"] where url.hasPrefix(prefix) {
            return Data(base64Encoded: String(url.dropFirst(prefix.count)))
        }
        return nil
    }

    /// A map snapshot, decoded and lightly sharpened: the message size keeps
    /// it compressed, and a little unsharp mask brings its edges back.
    static func sharpenedMapImage(_ data: Data) -> NSImage? {
        guard let input = CIImage(data: data) else { return NSImage(data: data) }
        let filter = CIFilter(name: "CIUnsharpMask")
        filter?.setValue(input, forKey: kCIInputImageKey)
        filter?.setValue(1.4, forKey: kCIInputRadiusKey)
        filter?.setValue(0.55, forKey: kCIInputIntensityKey)
        guard let output = filter?.outputImage?.cropped(to: input.extent),
              let cg = mapContext.createCGImage(output, from: input.extent) else { return NSImage(data: data) }
        return NSImage(cgImage: cg, size: NSSize(width: input.extent.width, height: input.extent.height))
    }
    private static let mapContext = CIContext(options: [.cacheIntermediates: false])

    /// The release zig~zag shows for the tile under the pointer, as one line.
    static func mapHoverLabel(inResult object: [String: Any]) -> String? {
        guard let hover = object["hover"] as? [String: Any] else { return nil }
        let parts = ["title", "artist"].compactMap { key -> String? in
            guard let value = (hover[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return String(value.prefix(120))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The Firefox-family browsers, which the add-on runs in.
    static var browserBundleIdentifiers: Set<String> { Set(NotchBrowserArtworkSupport.profileFolders.keys) }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchZigZag.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchZigZagEnabled)
    }

    /// The two options of browser media: zig~zag's own controls, and the list
    /// of the browser's tabs playing.
    static func showsZigZag(in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && defaults.bool(forKey: DefaultsKey.notchZigZagControls)
    }

    static func listsTabs(in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && defaults.bool(forKey: DefaultsKey.notchBrowserTabs)
    }

    /// The tab a click on the player's cover puts in picture-in-picture: the
    /// one Now Playing names, else the one playing, else the only one. Nil
    /// when the list cannot tell (the cover then does what it always did).
    static func coverTab(tabs: [Tab], title: String?) -> Tab? {
        if let title, !title.isEmpty, let named = tabs.first(where: { $0.title == title }) { return named }
        let playing = tabs.filter(\.playing)
        if playing.count == 1 { return playing[0] }
        return tabs.count == 1 ? tabs[0] : nil
    }

    /// Optional, off by default: the play/pause key acts on the tab playing.
    static func playKeyFollowsTabs(in defaults: UserDefaults = .standard) -> Bool {
        listsTabs(in: defaults) && defaults.bool(forKey: DefaultsKey.notchBrowserPlayKey)
    }

    static func offersPictureInPicture(in defaults: UserDefaults = .standard) -> Bool {
        showsZigZag(in: defaults) && defaults.bool(forKey: DefaultsKey.notchZigZagPictureInPicture)
    }

    /// An add-on report older than this is the add-on gone quiet.
    static let freshness: TimeInterval = 15

    /// The controls belong to the song on screen: a browser plays it, and it
    /// is the track zig~zag reports (the add-on gives Now Playing zig~zag's
    /// own title) or zig~zag says it is playing.
    static func showsControls(state: State?, receivedAt: Date?, now: Date = Date(),
                              playbackBundle: String?, playbackTitle: String?) -> Bool {
        guard let state, state.hasPlayer, let receivedAt, now.timeIntervalSince(receivedAt) < freshness,
              let playbackBundle, browserBundleIdentifiers.contains(playbackBundle) else { return false }
        if state.playing { return true }
        guard let title = state.title, let playbackTitle else { return false }
        return title.compare(playbackTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    static func isZigZag(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "zig-zag.fm" || host == "www.zig-zag.fm"
    }

    /// The hint to install the add-on: a browser plays, the add-on has never
    /// answered, and the browser's saved session has a zig~zag tab open.
    static func needsAddon(addonSeen: Bool, playbackBundle: String?, sessionTabs: [URL]) -> Bool {
        guard !addonSeen, let playbackBundle, browserBundleIdentifiers.contains(playbackBundle) else { return false }
        return sessionTabs.contains(where: isZigZag)
    }
}
