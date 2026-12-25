// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import Foundation

/// The app's end of the zig~zag companion add-on.
///
/// While the feature is on, the app registers its bridge helper as the
/// browser's native-messaging host for the add-on (a manifest in the user's
/// Mozilla folder that names only the add-on's id) and listens on a Unix socket
/// in the user's private temporary folder. The helper the browser starts relays
/// the add-on's reports here and the island's commands back. Turning the
/// feature off closes the socket and removes the manifest. Main thread only,
/// as the island's other services.
final class ZigZagBridge: ObservableObject {
    static let shared = ZigZagBridge()

    /// The add-on's last report about the zig~zag tab, and when it came.
    @Published private(set) var state: ZigZagSupport.State?
    @Published private(set) var receivedAt: Date?
    /// Whether the add-on has answered since the app started.
    @Published private(set) var addonSeen = false
    @Published private(set) var connectionCount = 0
    /// zig~zag plays in a browser without the add-on: the island offers it.
    @Published private(set) var needsAddon = false
    /// Whether the island shows zig~zag's row for the song playing now.
    @Published private(set) var showsControls = false
    @Published private(set) var lastCommandFailed = false
    /// zig~zag's map below the row: open or not, its latest snapshot, whether
    /// the add-on could take one, and the release under the pointer.
    @Published private(set) var mapOpen = false
    @Published private(set) var mapImage: NSImage?
    @Published private(set) var mapFailed = false
    @Published private(set) var mapHoverLabel: String?
    /// The part of the map's world the panel shows, a sharp close-up of it
    /// (with the part it covers and the world it was cut from), zig~zag's
    /// sailboat as a point of the world, and how far the image stands in for
    /// a drag zig~zag's own map has not followed yet.
    @Published private(set) var mapView = ZigZagSupport.MapView()
    @Published private(set) var mapDetail: (image: NSImage, region: CGRect, hash: String)?
    @Published private(set) var mapBoat: CGPoint?
    @Published private(set) var mapShift: CGSize = .zero
    @Published private(set) var mapPreview = ZigZagSupport.MapPreview()
    /// The panel sailing to a clicked tile, and when it arrived (the next
    /// world from zig~zag, with the tile in the middle, ends it).
    @Published private(set) var mapVoyage: ZigZagSupport.Voyage?
    private var worldsSinceFull = 0
    /// The pointer over the panel (0 to 1), for the wheel and pinches.
    private(set) var mapPointer: ZigZagSupport.MapPoint?
    /// Every tab playing in the browser, when the add-on lists them, and
    /// whether the island shows them as cards in place of the player (only
    /// with more than one), with a picture for each.
    @Published private(set) var tabs: [ZigZagSupport.Tab] = []
    /// The sites the add-on leaves out of the list (Settings lists them).
    @Published private(set) var ignoredSites: [String] = []
    /// The cards as shown: tabs, and paused tabs of one site folded together;
    /// in how many columns.
    @Published private(set) var cardItems: [ZigZagSupport.CardItem] = []
    @Published private(set) var cardColumns = 1
    @Published private(set) var showsCards = false
    @Published private(set) var cardImages: [Int: NSImage] = [:]
    /// zig~zag's own icon for its random button, drawn from its page.
    @Published private(set) var shuffleIcon: NSImage?

    private var server: ZigZagSocketServer?
    private var playbackObserver: AnyCancellable?
    private var artworkObserver: AnyCancellable?
    private var freshnessTimer: Timer?
    /// The tabs as the add-on last listed them; `tabs` shows them with the
    /// play and pause just asked for.
    private var reportedTabs: [ZigZagSupport.Tab] = []
    /// Each browser's latest report, by its connection's slot, with its own
    /// ids (`ZigZagSupport.merge` makes them the list above). The browser
    /// tab carried over to a page entry that replaced a heard one, too.
    private struct Source {
        var serial: Int
        var state: ZigZagSupport.State?
        var tabs: [ZigZagSupport.Tab] = []
        var ignored: [String] = []
        var receivedAt: Date?
        var browserTabs: [Int: Int] = [:]
    }
    private var sources: [Int: Source] = [:]
    /// The browser zig~zag's row follows, and the slots merged last.
    private var stateSlot: Int?
    private var mergedSlots: [Int] = []
    private var pendingPlay = ZigZagSupport.PendingPlay()
    private var cardsHold = ZigZagSupport.CardsHold()
    /// A refresh due when a held drop of the cards, or a play or pause
    /// awaiting the add-on, runs out without a report to end it.
    private var dueRefresh: Timer?
    private var dueAt: Date?
    private var sessionCheck: (bundle: String, at: Date, zigZag: Bool)?
    private var pending: [String: ([String: Any]?) -> Void] = [:]
    private var mapTimer: Timer?
    private var mapRequest: (aspect: Double, width: Int)?
    private var mapInFlight = false
    private var mapWorldHash: String?
    private var mapWorldAt: Date?
    private var mapInteractedAt: Date?
    private var mapViewChangedAt: Date?
    private var mapShiftPending = false
    private var mapWheel = ZigZagSupport.WheelQueue()
    /// When zig~zag answered the last zoom step, with none waiting.
    private var wheelSettledAt: Date?
    /// A drag being passed on to zig~zag's map, step by step.
    private var dragInFlight = false
    private var mapCache = ZigZagSupport.MapCache<NSImage>()
    private var hoverInFlight = false
    private var queuedHover: ZigZagSupport.MapPoint?
    private var shuffleIconSource: String?
    /// The tab heard last, which the play/pause key plays again.
    private var lastPlayingTab: Int?
    // Card pictures: covers and icons by address, frames of videos by tab.
    private let imageCache = NSCache<NSURL, NSImage>()
    private var loading: Set<URL> = []
    /// Pictures that would not load; the card falls back to the next one
    /// (the cover, then the site's logo).
    private var failedImages: [URL: Date] = [:]
    private var frameTimer: Timer?
    private var frameFailures: [Int: Date] = [:]
    private var frames: [Int: NSImage] = [:]
    private lazy var imageSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private init() {}

    var isConnected: Bool { connectionCount > 0 }

    private var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(ZigZagBridgeProtocol.helperName)")
    }

    // MARK: Lifecycle

    func syncWithPreferences() {
        if ZigZagSupport.isEnabled() { start(); refresh() } else { stop() }
        ZigZagPlayKey.shared.syncWithPreferences()
    }

    private func start() {
        installManifest()
        guard server == nil else { return }
        let server = ZigZagSocketServer(path: ZigZagBridgeProtocol.socketPath(developer: AppInfo.isDeveloperBuild))
        server.onMessage = { object, slot, serial in
            DispatchQueue.main.async { ZigZagBridge.shared.receive(object, slot: slot, serial: serial) }
        }
        server.onConnections = { connections in
            DispatchQueue.main.async { ZigZagBridge.shared.connectionsChanged(connections) }
        }
        server.start()
        self.server = server
        playbackObserver = NotchMusicService.shared.$playback
            .receive(on: RunLoop.main)
            .sink { _ in ZigZagBridge.shared.refresh() }
        NotchMusicService.shared.tabCommandRoute = { id, command, playback in
            switch command {
            case .toggle: ZigZagBridge.shared.tab(id, .toggle); return true
            case .next:
                guard playback.canSkipNext == true else { return false }
                ZigZagBridge.shared.tab(id, .next); return true
            case .previous:
                guard playback.canSkipPrevious == true else { return false }
                ZigZagBridge.shared.tab(id, .back); return true
            case .seek(let position): ZigZagBridge.shared.seek(id, position); return true
            default: return nil
            }
        }
        artworkObserver = NotchMusicService.shared.$artwork
            .receive(on: RunLoop.main)
            .sink { _ in if ZigZagBridge.shared.appCard != nil { ZigZagBridge.shared.updateCardImages() } }
        // Reports arrive every second while zig~zag is open; their absence
        // hides the row again.
        freshnessTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            // A browser gone quiet leaves the list while another reports.
            ZigZagBridge.shared.mergeSources(onlyIfDropped: true)
            ZigZagBridge.shared.refresh()
        }
        refresh()
    }

    func stop() {
        removeManifest()
        guard let server else { return }
        server.stop()
        self.server = nil
        playbackObserver = nil; artworkObserver = nil
        tabPlaybacks = [:]; NotchMusicService.shared.updateTabs([]); NotchMusicService.shared.tabCommandRoute = nil
        freshnessTimer?.invalidate(); freshnessTimer = nil
        state = nil; receivedAt = nil; needsAddon = false; sessionCheck = nil; connectionCount = 0; tabs = []
        sources = [:]; stateSlot = nil; mergedSlots = []
        reportedTabs = []; pendingPlay = ZigZagSupport.PendingPlay(); dueRefresh?.invalidate(); dueRefresh = nil; dueAt = nil
        cardsHold = ZigZagSupport.CardsHold()
        frames = [:]; frameFailures = [:]; cardImages = [:]; frameTimer?.invalidate(); frameTimer = nil
        closeMap()
        pending.values.forEach { $0(nil) }
        pending.removeAll()
        refresh()
    }

    // MARK: Native-messaging manifest

    private func installManifest() {
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else { return }
        let url = ZigZagBridgeProtocol.manifestURL()
        let data = ZigZagBridgeProtocol.manifest(helperPath: helperURL.path)
        if (try? Data(contentsOf: url)) == data { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("Vorssaint: could not register the zig~zag bridge: %@", error.localizedDescription)
        }
    }

    /// Only a manifest naming this app's helper is removed: another install
    /// (the release beside the Developer build) keeps its own.
    private func removeManifest() {
        let url = ZigZagBridgeProtocol.manifestURL()
        guard let data = try? Data(contentsOf: url),
              ZigZagBridgeProtocol.helperPath(inManifest: data) == helperURL.path else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Messages

    private func receive(_ object: [String: Any], slot: Int, serial: Int) {
        guard server != nil else { return }
        switch object["type"] as? String {
        case "hello":
            addonSeen = true
        case "state":
            addonSeen = true
            var source = sources[slot].flatMap { $0.serial == serial ? $0 : nil } ?? Source(serial: serial)
            source.state = ZigZagSupport.State.decode(object["state"])
            let previous = source.tabs
            var listed = ZigZagSupport.Tab.decodeList(object["tabs"])
            source.ignored = ZigZagSupport.ignoredSites(object["ignored"])
            // A tab listed under a new id is the same card: its browser tab,
            // its place, and what was asked of it follow.
            source.browserTabs = source.browserTabs.filter { id, _ in listed.contains { $0.id == id } }
            for (new, old) in ZigZagSupport.replacements(from: previous, to: listed) {
                if let browserTab = previous.first(where: { $0.id == old })?.browserTab { source.browserTabs[new] = browserTab }
                renameTab(ZigZagSupport.globalID(old, slot: slot), to: ZigZagSupport.globalID(new, slot: slot))
            }
            for index in listed.indices where listed[index].browserTab == nil {
                listed[index].browserTab = source.browserTabs[listed[index].id]
            }
            source.tabs = listed
            source.receivedAt = Date()
            sources[slot] = source
            mergeSources()
            if let playing = listed.last(where: \.playing) {
                lastPlayingTab = ZigZagSupport.globalID(playing.id, slot: slot)
            }
        case "result":
            guard let id = object["id"] as? String, let done = pending.removeValue(forKey: id) else { return }
            done(object)
        default:
            return
        }
        refresh()
    }

    /// Makes the list, zig~zag's state and the ignored sites from every
    /// browser's report; `onlyIfDropped`: only when a browser went quiet
    /// (or its connection closed) since the last time.
    private func mergeSources(onlyIfDropped: Bool = false) {
        let now = Date()
        let reports = sources.sorted { $0.key < $1.key }.compactMap { slot, source in
            source.receivedAt.map { ZigZagSupport.SourceReport(slot: slot, state: source.state, tabs: source.tabs,
                                                               ignored: source.ignored, receivedAt: $0) }
        }
        let merged = ZigZagSupport.merge(reports, now: now)
        if onlyIfDropped, merged.slots == mergedSlots { return }
        mergedSlots = merged.slots
        state = merged.state
        stateSlot = merged.stateSlot
        if merged.ignored != ignoredSites { ignoredSites = merged.ignored }
        reportedTabs = merged.tabs
        receivedAt = merged.receivedAt
        showTabs()
        updateShuffleIcon()
    }

    private func connectionsChanged(_ connections: [Int: Int]) {
        connectionCount = connections.count
        let before = sources.count
        sources = sources.filter { connections[$0.key] == $0.value.serial }
        guard sources.count != before else { return }
        // A browser that closed takes its tabs with it, unless it was the
        // only one: then the list ages out as before.
        if !sources.isEmpty { mergeSources(); refresh() }
    }

    /// Sends a command to the add-on; `done` hears whether zig~zag carried it out.
    func send(_ command: ZigZagSupport.Command, done: ((Bool) -> Void)? = nil) {
        request(command, quiet: false) { answer in done?(answer?["ok"] as? Bool ?? false) }
    }

    /// Sends a command and hands back the add-on's whole answer (nil when
    /// there is none). A quiet request, such as a map snapshot, does not turn
    /// the row orange when it fails.
    private func request(_ command: ZigZagSupport.Command, quiet: Bool, answer: @escaping ([String: Any]?) -> Void) {
        let id = UUID()
        // To the browser the tab is in; zig~zag's own commands to the
        // browser it plays in; a site no more ignored to the ones ignoring it.
        let (slot, local) = command.routed()
        var target = slot ?? stateSlot
        if case .unignore(let host) = command {
            // Every browser when more than one ignores it.
            let ignoring = sources.filter { $0.value.ignored.contains(host) }.map(\.key)
            target = ignoring.count == 1 ? ignoring[0] : nil
        }
        guard let server, isConnected,
              let line = ZigZagBridgeProtocol.line(local.message(id: id)) else {
            if !quiet { lastCommandFailed = true }
            answer(nil)
            return
        }
        if !quiet { lastCommandFailed = false }
        pending[id.uuidString] = { [weak self] object in
            if !quiet { self?.lastCommandFailed = object?["ok"] as? Bool != true }
            answer(object)
        }
        server.send(line, toSlot: target)
        // An add-on that never answers must not keep the request forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            ZigZagBridge.shared.pending.removeValue(forKey: id.uuidString)?(nil)
        }
    }

    // MARK: Island state

    private func refresh() {
        defer { pushSources() }
        let playback = NotchMusicService.shared.playback
        let bundle = playback?.track.appBundleIdentifier
        // The cards go by what macOS itself reports: another app there gets a card.
        let system = NotchMusicService.shared.systemPlayback ?? playback
        let systemBundle = system?.track.appBundleIdentifier
        let zigZag = ZigZagSupport.showsZigZag()
        let shows = server != nil && zigZag && ZigZagSupport.showsControls(
            state: state, receivedAt: receivedAt, playbackBundle: bundle, playbackTitle: playback?.track.title)
        let hint = server != nil && zigZag && !addonSeen && ZigZagSupport.needsAddon(
            addonSeen: addonSeen, playbackBundle: bundle, sessionTabs: zigZagSessionTabs(bundle: bundle))
        // Cards while the add-on's list is fresh and offers a choice;
        // zig~zag's card carries its controls whatever macOS shows.
        let now = Date()
        let fresh = receivedAt.map { now.timeIntervalSince($0) < ZigZagSupport.freshness } ?? false
        // Another app playing (Spotify…) gets a card of its own above them.
        let inBrowser = systemBundle.map(ZigZagSupport.browserBundleIdentifiers.contains) == true
        let app = inBrowser ? nil : appTab(system, at: receivedAt)
        let listed = ZigZagSupport.listedTabs(tabs, app: app)
        let listsTabs = ZigZagSupport.listsTabs()
        let cards = cardsHold.update(
            wanted: ZigZagSupport.wantsCards(running: server != nil, fresh: fresh, listsTabs: listsTabs, listed: listed),
            allowed: server != nil && fresh && listsTabs && !listed.isEmpty, now: now)
        appCard = cards ? app : nil
        cardTabs = listed
        let cardsZigZag = cards && zigZag && state != nil && tabs.contains(where: \.zigZag)
        // Side by side when very crowded; paused tabs of one site folded
        // together when even that is not enough.
        playingSince = Dictionary(listed.filter(\.playing).map { ($0.id, playingSince[$0.id] ?? now) },
                                  uniquingKeysWith: { first, _ in first })
        let layout = ZigZagSupport.cardLayout(listed, width: ZigZagSupport.cardsWidth, startedAt: playingSince)
        let columns = layout.columns
        let items = cards ? layout.items : []
        if items != cardItems { cardItems = items }
        if columns != cardColumns { cardColumns = columns }
        let section = ZigZagSupport.Section(row: !cards && (shows || hint), cards: cards, cardsZigZag: cardsZigZag,
                                            cardCount: items.count, cardColumns: cards ? columns : 1,
                                            listHeight: cards ? ZigZagSupport.listHeight(items, columns: columns,
                                                                                         zigZagLast: mapOpen && cardsZigZag) : nil,
                                            wide: cards && ZigZagSupport.cardsWide(items, columns: columns))
        let changed = shows != showsControls || hint != needsAddon || section != ZigZagSupport.section || cards != showsCards
        showsControls = shows
        showsCards = cards
        ZigZagSupport.section = section
        if !tabs.isEmpty { updateCardImages() }
        if !(cards ? cardsZigZag : shows), mapOpen { closeMap() }
        needsAddon = hint
        scheduleDueRefresh()
        // The row changes the island's height.
        if changed { NotchService.shared.refreshPresentation() }
    }


    private func renameTab(_ old: Int, to new: Int) {
        if let since = playingSince.removeValue(forKey: old) { playingSince[new] = since }
        pendingPlay.rename(old, to: new)
        if let frame = frames.removeValue(forKey: old) { frames[new] = frame }
        frameFailures.removeValue(forKey: old)
        if let playback = tabPlaybacks.removeValue(forKey: old) { tabPlaybacks[new] = playback }
        if lastPlayingTab == old { lastPlayingTab = new }
        NotchMusicService.shared.renameTab(old, to: new)
    }

    /// The tabs as shown: the add-on's list with the play and pause asked
    /// for since, until it reports them.
    private func showTabs() {
        let shown = pendingPlay.apply(reportedTabs)
        if shown != tabs { tabs = shown }
    }

    /// Without a report to decide again, a held drop of the cards or a play
    /// awaiting the add-on would stay as it is until the next one.
    private func scheduleDueRefresh() {
        let due = [cardsHold.holdEnds, pendingPlay.nextExpiry].compactMap { $0 }.min()
        guard due != dueAt else { return }
        dueAt = due
        dueRefresh?.invalidate()
        dueRefresh = due.map { date in
            let timer = Timer(fire: date.addingTimeInterval(0.05), interval: 0, repeats: false) { _ in
                let bridge = ZigZagBridge.shared
                bridge.dueRefresh = nil
                bridge.dueAt = nil
                bridge.showTabs()
                bridge.refresh()
            }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    /// Whether the playing browser's saved session has a zig~zag tab, read at
    /// most every half minute and only while no add-on has answered.
    private func zigZagSessionTabs(bundle: String?) -> [URL] {
        guard !addonSeen, let bundle, ZigZagSupport.browserBundleIdentifiers.contains(bundle) else { return [] }
        if let check = sessionCheck, check.bundle == bundle, Date().timeIntervalSince(check.at) < 30 {
            return check.zigZag ? [URL(string: "https://www.zig-zag.fm/")!] : []
        }
        let found = Self.sessionHasZigZag(bundle: bundle)
        sessionCheck = (bundle, Date(), found)
        return found ? [URL(string: "https://www.zig-zag.fm/")!] : []
    }

    private static func sessionHasZigZag(bundle: String) -> Bool {
        guard let folder = NotchBrowserArtworkSupport.profileFolders[bundle],
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return false }
        let profiles = (try? FileManager.default.contentsOfDirectory(
            at: support.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil)) ?? []
        let newest = profiles
            .flatMap { profile in NotchBrowserArtworkSupport.sessionFiles.map { profile.appendingPathComponent($0) } }
            .compactMap { file -> (URL, Date, Int)? in
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let modified = values.contentModificationDate, let size = values.fileSize else { return nil }
                return (file, modified, size)
            }
            .max { $0.1 < $1.1 }
        guard let newest, newest.2 <= NotchBrowserArtworkSupport.maximumSessionFileBytes else { return false }
        return autoreleasepool {
            guard let json = (try? Data(contentsOf: newest.0)).flatMap(NotchBrowserArtworkSupport.decodeMozLZ4) else { return false }
            return NotchBrowserArtworkSupport.openTabs(inSession: json).contains { ZigZagSupport.isZigZag($0.url) }
        }
    }

    // MARK: Actions

    /// Whether the music page holds the section below the transport (one tab
    /// playing); with more, the cards take the player's place instead.
    var showsSection: Bool { !showsCards && (showsControls || needsAddon) }

    /// What the play/pause key does, when it follows the tabs: only while
    /// the browser holds Now Playing and the add-on's list is fresh.
    func playKeyActions() -> [(tab: Int, action: ZigZagSupport.TabAction)] {
        let fresh = receivedAt.map { Date().timeIntervalSince($0) < ZigZagSupport.freshness } ?? false
        let bundle = NotchMusicService.shared.playback?.track.appBundleIdentifier
        guard server != nil, isConnected, fresh, ZigZagSupport.playKeyFollowsTabs(),
              bundle.map(ZigZagSupport.browserBundleIdentifiers.contains) == true else { return [] }
        return ZigZagSupport.playKeyActions(tabs: tabs, lastPlaying: lastPlayingTab)
    }

    // MARK: Cards

    /// Each extra button's own icon, by its id, decoded once per picture.
    @Published private(set) var actionIcons: [String: NSImage] = [:]
    private var actionIconSources: [String: String] = [:]

    private func updateActionIcons() {
        let sources = Dictionary(uniqueKeysWithValues: (state?.actions ?? []).compactMap { a in a.icon.map { (a.id, $0) } })
        guard sources != actionIconSources else { return }
        actionIconSources = sources
        actionIcons = sources.compactMapValues { source in
            let image = ZigZagSupport.image(dataURL: source).flatMap(NSImage.init(data:)).map(ZigZagSupport.trimmed)
            image?.isTemplate = true
            return image
        }
    }

    private func updateShuffleIcon() {
        updateActionIcons()
        let source = state?.shuffleIcon
        guard source != shuffleIconSource else { return }
        shuffleIconSource = source
        let image = ZigZagSupport.image(dataURL: source).flatMap(NSImage.init(data:)).map(ZigZagSupport.trimmed)
        image?.isTemplate = true
        shuffleIcon = image
    }

    /// The app macOS plays, when it is not the browser, as a card: its name
    /// for the site, its track, its position as of the add-on's last report
    /// (the cards' progress counts from then).
    private var appCard: ZigZagSupport.Tab?
    private var cardTabs: [ZigZagSupport.Tab] = []
    /// When each card's tab started playing, which orders the cards on top.
    private var playingSince: [Int: Date] = [:]

    private func appTab(_ playback: NotchPlayback?, at reportedAt: Date?) -> ZigZagSupport.Tab? {
        guard let playback, let title = playback.track.title, !title.isEmpty else { return nil }
        let name = RadialNowPlayingApplication.playerApplication(bundleIdentifier: playback.track.appBundleIdentifier,
                                                                pid: playback.track.appPID)?.localizedName
        var position: Double?
        if playback.hasPosition, playback.duration > 0 {
            let since = playback.isPlaying ? (reportedAt ?? Date()).timeIntervalSince(playback.sampledAt) * max(playback.rate, 0) : 0
            position = min(max(playback.elapsed + since, 0), playback.duration)
        }
        return ZigZagSupport.Tab(id: ZigZagSupport.appCardID, site: name ?? playback.track.appBundleIdentifier ?? "",
                                 title: title, artist: playback.track.artist, playing: playback.isPlaying, canPlay: true,
                                 canGoNext: playback.canSkipNext ?? true, canGoBack: playback.canSkipPrevious ?? true,
                                 position: position,
                                 duration: playback.duration > 0 ? playback.duration : nil)
    }

    /// Each card's picture: a frame of its video when the add-on can take
    /// one, else its cover or the page's preview image, else the site's icon.
    /// The app's card shows the cover macOS has.
    private func updateCardImages() {
        var images: [Int: NSImage] = [:]
        if appCard != nil, let cover = NotchMusicService.shared.systemArtwork { images[ZigZagSupport.appCardID] = cover }
        for tab in tabs {
            if let frame = frames[tab.id] { images[tab.id] = frame; continue }
            for url in [tab.artwork, tab.icon].compactMap({ $0 }) {
                if let image = imageCache.object(forKey: url as NSURL) { images[tab.id] = image; break }
                if let failed = failedImages[url], Date().timeIntervalSince(failed) < 120 { continue }
                load(url)
                break
            }
        }
        let ids = Set(tabs.map(\.id))
        frames = frames.filter { ids.contains($0.key) }
        if images != cardImages { cardImages = images; pushSources() }
    }

    /// Covers and icons are the addresses the page itself shows; they are
    /// fetched without cookies and kept in memory only.
    private func load(_ url: URL) {
        guard url.scheme == "https", !loading.contains(url) else { return }
        loading.insert(url)
        imageSession.dataTask(with: url) { data, _, _ in
            let image = data.flatMap { $0.count < 4_000_000 ? NSImage(data: $0) : nil }
                .flatMap { $0.isValid && $0.size.width > 0 ? $0 : nil }
            DispatchQueue.main.async {
                let bridge = ZigZagBridge.shared
                bridge.loading.remove(url)
                guard let image else {
                    bridge.failedImages[url] = Date()
                    if bridge.showsCards { bridge.updateCardImages() }
                    return
                }
                bridge.imageCache.setObject(image, forKey: url as NSURL)
                if bridge.showsCards { bridge.updateCardImages() }
            }
        }.resume()
    }

    /// While the cards are on screen, videos send a fresh frame every few
    /// seconds; a protected video (it draws black) falls back to its cover
    /// and is asked again only after a while.
    /// The cards' width changed: their columns may too.
    func cardsResized(_ width: CGFloat) {
        guard abs(width - ZigZagSupport.cardsWidth) > 1 else { return }
        let before = ZigZagSupport.cardLayout(cardTabs, width: ZigZagSupport.cardsWidth, startedAt: playingSince).columns
        ZigZagSupport.cardsWidth = width
        if ZigZagSupport.cardLayout(cardTabs, width: width, startedAt: playingSince).columns != before { refresh() }
    }

    func cardsVisible(_ visible: Bool) {
        frameTimer?.invalidate(); frameTimer = nil
        guard visible else { return }
        refreshFrames()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { _ in ZigZagBridge.shared.refreshFrames() }
    }

    private func refreshFrames() {
        guard showsCards else { return }
        let width = Int(240 * (NSScreen.main?.backingScaleFactor ?? 2))
        for tab in tabs where tab.hasVideo && !tab.zigZag {
            if let failed = frameFailures[tab.id], Date().timeIntervalSince(failed) < 30 { continue }
            request(.thumb(tab.id, width: min(480, width)), quiet: true) { [weak self] answer in
                guard let self else { return }
                if let data = answer.flatMap(ZigZagSupport.thumbImage(inResult:)), let image = NSImage(data: data) {
                    self.frames[tab.id] = image
                    self.frameFailures[tab.id] = nil
                } else {
                    self.frameFailures[tab.id] = Date()
                }
                self.updateCardImages()
            }
        }
    }

    // MARK: Tabs as Now Playing sources

    private var tabPlaybacks: [Int: NotchPlayback] = [:]

    /// Every tab the add-on lists goes to the music service as a source of
    /// its own, so the island, its strip and notices follow the tab that
    /// plays rather than whichever one macOS picked.
    private func pushSources() {
        let service = NotchMusicService.shared
        guard isConnected, ZigZagSupport.isEnabled(), let receivedAt,
              Date().timeIntervalSince(receivedAt) < ZigZagSupport.freshness,
              let browser = Self.browserApp() else {
            tabPlaybacks = [:]
            service.updateTabs([])
            return
        }
        var kept: [Int: NotchPlayback] = [:]
        let sources = tabs.compactMap { tab -> NotchMusicService.TabSource? in
            guard let title = tab.title, !title.isEmpty else { return nil }
            let reading = ZigZagSupport.playback(of: tab, bundle: browser.bundleIdentifier,
                                                 pid: browser.processIdentifier, at: receivedAt)
            // The same reading while only the position moves on as it
            // should: no new song for the island every second.
            let playback = tabPlaybacks[tab.id].flatMap { ZigZagSupport.samePlayback($0, reading) ? $0 : nil } ?? reading
            kept[tab.id] = playback
            return NotchMusicService.TabSource(id: tab.id, title: title, site: tab.site, playback: playback,
                                               artwork: cardImages[tab.id])
        }
        tabPlaybacks = kept
        service.updateTabs(sources)
    }

    /// The browser the add-on runs in: the one macOS reports playing, else
    /// the last seen playing, else the first running.
    static func browserApp() -> NSRunningApplication? {
        let browsers = ZigZagSupport.browserBundleIdentifiers
        let playing = NotchMusicService.shared.systemPlayback?.track.appBundleIdentifier.flatMap { browsers.contains($0) ? $0 : nil }
        if let playing { lastBrowser = playing }
        return (playing ?? lastBrowser).flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
            ?? NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier.map(browsers.contains) == true }
    }

    /// Plays, pauses, skips or shows one tab of the list; the tab reports
    /// its new state itself.
    func tab(_ id: Int, _ action: ZigZagSupport.TabAction) {
        if id == ZigZagSupport.appCardID { appAction(action); return }
        let action = ZigZagSupport.resolved(action, for: tabs.first { $0.id == id })
        if action == .play || action == .pause {
            // Shown at once; the add-on's next reports confirm it.
            pendingPlay.expect(id, playing: action == .play)
            showTabs()
            refresh()
        }
        guard action == .focus else {
            send(.tab(id, action)) { [weak self] ok in
                // Refused or unanswered: the card shows what the tab really does.
                guard !ok, let self, action == .play || action == .pause else { return }
                self.pendingPlay.cancel(id)
                self.showTabs()
                self.refresh()
            }
            return
        }
        // Showing the tab brings the browser forward too.
        send(.tab(id, .focus)) { ok in if ok { Self.activateBrowser() } }
    }

    /// A site Settings shows as ignored goes back to the list.
    func stopIgnoring(_ host: String) {
        ignoredSites.removeAll { $0 == host }
        send(.unignore(host))
    }

    /// A card's bar dragged to a place; the app's card seeks through macOS.
    func seek(_ id: Int, _ position: Double) {
        guard position.isFinite, position >= 0 else { return }
        if id == ZigZagSupport.appCardID {
            let service = NotchMusicService.shared
            if let playback = service.playback { service.seek(to: position, in: playback.track, context: playback.commandContext) }
            return
        }
        send(.seek(id, position: position))
    }

    /// The app's card drives the app through macOS, as the player does.
    private func appAction(_ action: ZigZagSupport.TabAction) {
        let service = NotchMusicService.shared
        switch action {
        case .toggle: service.send(.toggle)
        case .play, .pause:
            if (service.playback?.isPlaying == true) != (action == .play) { service.send(.toggle) }
        case .next: service.send(.next)
        case .back: service.send(.previous)
        case .unload, .ignore: break
        case .focus:
            if let track = service.playback?.track { RadialNowPlayingApplication.open(track) }
        }
    }

    /// The browser playing (else the last one seen playing, else the first
    /// one running) to the front.
    @discardableResult
    static func activateBrowser() -> NSRunningApplication? {
        let app = browserApp()
        if let app { bringForward(app) }
        return app
    }
    private static var lastBrowser: String?

    /// An accessory app's plain `activate()` is ignored by macOS; Vorssaint
    /// hands its own activation over, as opening the player does.
    static func bringForward(_ app: NSRunningApplication, allWindows: Bool = true) {
        if app.isHidden { app.unhide() }
        ActivationHandoff.yield(to: app)
        let options: NSApplication.ActivationOptions = allWindows ? [.activateAllWindows] : []
        if !app.activate(from: NSRunningApplication.current, options: options) {
            app.activate(options: options)
        }
    }

    /// The player's title: the browser tab it is, brought forward, else the
    /// player app.
    func showPlayer(_ playback: NotchPlayback) {
        if let id = NotchMusicService.shared.currentTabID, isConnected { tab(id, .focus); return }
        if let bundle = playback.track.appBundleIdentifier, ZigZagSupport.browserBundleIdentifiers.contains(bundle),
           isConnected, let tab = ZigZagSupport.coverTab(tabs: tabs, title: playback.track.title) {
            self.tab(tab.id, .focus)
            return
        }
        RadialNowPlayingApplication.open(playback.track)
    }

    func back() { send(.back) }
    func next() { send(.next) }
    func shuffle() { send(.shuffle) }

    /// Presses one of the site's extra buttons. An add-on from before site
    /// controls knows random only as shuffle.
    func press(_ action: ZigZagSupport.SiteAction) {
        guard let command = ZigZagSupport.siteCommand(for: action, state: state) else { return }
        send(command)
    }

    // MARK: Map

    /// Opens or closes zig~zag's map below the row; the island grows for it.
    func toggleMap() {
        if mapOpen { closeMap() } else { openMap() }
    }

    private func openMap() {
        guard showsControls || ZigZagSupport.section.cardsZigZag else { return }
        mapOpen = true
        mapFailed = false
        mapWheel.reset()
        wheelSettledAt = nil
        mapPreview = ZigZagSupport.MapPreview()
        // zig~zag's whole view, around the playing tile (the add-on centres
        // its picture there); zig~zag keeps its own zoom.
        mapView = ZigZagSupport.MapView()
        // A recent world shows at once; a fresh one follows.
        if let hash = mapWorldHash, let cached = mapCache.image(for: ZigZagSupport.MapCache<NSImage>.key(hash: hash, region: nil)) {
            mapImage = cached
        }
        ZigZagSupport.mapShown = true
        refresh()
        NotchService.shared.refreshPresentation()
    }

    /// While the panel is on screen the snapshot follows zig~zag: every 2.5 s
    /// at rest, every 0.3 s while the pointer works on it. Most answers are
    /// "unchanged". A collapsed island asks for none.
    func mapPanelVisible(_ visible: Bool) {
        mapTimer?.invalidate(); mapTimer = nil
        guard visible, mapOpen else { return }
        mapWorldAt = nil
        tickMap()
        mapTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in ZigZagBridge.shared.tickMap() }
    }

    func closeMap() {
        mapTimer?.invalidate(); mapTimer = nil
        let wasOpen = mapOpen
        mapOpen = false
        mapImage = nil
        mapDetail = nil
        mapBoat = nil
        mapShift = .zero
        mapPreview = ZigZagSupport.MapPreview()
        wheelSettledAt = nil
        dragInFlight = false
        mapVoyage = nil
        mapHoverLabel = nil
        mapRequest = nil
        queuedHover = nil
        ZigZagSupport.mapShown = false
        if wasOpen { refresh(); NotchService.shared.refreshPresentation() }
    }

    /// The panel's size in points, which sets the snapshot's aspect and width.
    func mapPanelResized(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let next = (aspect: Double(size.width / size.height), width: min(1200, Int(size.width * scale)))
        if let mapRequest, abs(mapRequest.aspect - next.aspect) < 0.01, mapRequest.width == next.width { return }
        mapRequest = next
        mapWorldAt = nil
        tickMap()
    }

    private var interacting: Bool { mapInteractedAt.map { Date().timeIntervalSince($0) < 1.5 } ?? false }

    /// One request at a time: the world when it is due, else a sharp
    /// close-up of the part on screen once the view rests.
    func tickMap() {
        guard mapOpen, !mapInFlight, let mapRequest else { return }
        // No picture mid-sail: zig~zag's map is moving too, and the panel
        // shows the voyage on the picture it has.
        if let voyage = mapVoyage, !voyage.isOver(at: Date()) { return }
        // No picture between zoom steps either: it would show zig~zag half
        // way under the preview. Once the steps are answered, a moment for
        // zig~zag to draw, then the picture that ends the preview.
        if mapWheel.inFlight || dragInFlight { return }
        if !mapPreview.isIdle {
            let now = Date()
            let settled = wheelSettledAt ?? now
            wheelSettledAt = settled
            if now.timeIntervalSince(settled) > ZigZagSupport.MapPreview.patience {
                mapPreview = ZigZagSupport.MapPreview()
                wheelSettledAt = nil
            } else if now.timeIntervalSince(settled) < 0.15 { return }
        }
        let due = mapWorldAt.map { Date().timeIntervalSince($0) >= (interacting ? 0.3 : 2.5) } ?? true
        if due { requestWorld(mapRequest); return }
        requestDetailIfNeeded(mapRequest)
    }

    private func requestWorld(_ size: (aspect: Double, width: Int)) {
        mapInFlight = true
        let askedAt = Date()
        mapWorldAt = askedAt
        // The world holds more than the panel shows: it is sent a little wider.
        let width = min(1200, Int(Double(size.width) * 1.4))
        // Now and then, and after a voyage, a whole picture whatever the
        // add-on thinks changed.
        worldsSinceFull += 1
        let full = mapVoyage != nil || worldsSinceFull >= 6
        if full { worldsSinceFull = 0 }
        request(.map(aspect: size.aspect, width: width, known: full ? nil : mapWorldHash), quiet: true) { [weak self] answer in
            guard let self else { return }
            self.mapInFlight = false
            guard self.mapOpen else { return }
            guard let snapshot = answer.flatMap(ZigZagSupport.mapSnapshot(inResult:)) else {
                if self.mapImage == nil { self.mapFailed = true }
                return
            }
            // Taken before zig~zag finished a zoom or a drag the panel shows
            // already: it would show part of it twice. The next one shows it.
            let settled = self.wheelSettledAt.map { askedAt >= $0 } ?? false
            if self.dragInFlight || (!self.mapPreview.isIdle && !settled) { return }
            // zig~zag did not change after the zoom (at its limit): the
            // preview ends, a moment after the steps were answered.
            if snapshot.unchanged, !self.mapPreview.isIdle, let at = self.wheelSettledAt, askedAt.timeIntervalSince(at) > 0.4 {
                self.mapPreview = ZigZagSupport.MapPreview()
                self.wheelSettledAt = nil
            }
            self.mapBoat = snapshot.boat
            self.mapFailed = false
            // A drag past the edge moved zig~zag's map: the new world shows it,
            // so the shift that stood in for it goes.
            if self.mapShiftPending { self.mapShiftPending = false; self.mapShift = .zero }
            guard !snapshot.unchanged, let data = snapshot.image, let image = ZigZagSupport.sharpenedMapImage(data) else { return }
            // The voyage is over: zig~zag put the tile in the middle, and so
            // does the panel, at the zoom it had.
            if self.mapVoyage != nil {
                self.mapVoyage = nil
                var view = self.mapView
                view.center = CGPoint(x: 0.5, y: 0.5)
                self.mapView = view.clamped()
                self.mapViewChangedAt = Date()
            }
            self.mapImage = image
            // Asked for once zig~zag had zoomed: it shows the zoom itself.
            if !self.mapPreview.isIdle, let settled = self.wheelSettledAt, askedAt >= settled {
                self.mapPreview = ZigZagSupport.MapPreview()
                self.wheelSettledAt = nil
            }
            self.mapWorldHash = snapshot.hash
            if let hash = snapshot.hash {
                self.mapCache.store(image, for: ZigZagSupport.MapCache<NSImage>.key(hash: hash, region: nil))
            }
            // The world changed: the close-up stays until a fresh one replaces
            // it (dropping it would blur the panel in between), and one is
            // asked for at once.
            if self.mapDetail?.hash != snapshot.hash { self.mapViewChangedAt = .distantPast }
        }
    }

    private func requestDetailIfNeeded(_ size: (aspect: Double, width: Int)) {
        guard let hash = mapWorldHash, mapView.zoom > 1.15, mapShift == .zero,
              let rested = mapViewChangedAt, Date().timeIntervalSince(rested) > 0.25 else { return }
        let visible = mapView.visible.insetBy(dx: -0.04 / mapView.zoom, dy: -0.04 / mapView.zoom)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        if let detail = mapDetail, detail.hash == hash, detail.region.contains(mapView.visible.insetBy(dx: 0.002, dy: 0.002)) { return }
        let key = ZigZagSupport.MapCache<NSImage>.key(hash: hash, region: visible)
        if let cached = mapCache.image(for: key) { mapDetail = (cached, visible, hash); return }
        mapInFlight = true
        request(.map(aspect: size.aspect, width: size.width, region: visible), quiet: true) { [weak self] answer in
            guard let self else { return }
            self.mapInFlight = false
            guard self.mapOpen, let snapshot = answer.flatMap(ZigZagSupport.mapSnapshot(inResult:)),
                  let data = snapshot.image, let image = ZigZagSupport.sharpenedMapImage(data) else { return }
            let region = snapshot.region ?? visible
            self.mapCache.store(image, for: key)
            // Only if the world is still the one it was cut from.
            if self.mapWorldHash == hash { self.mapDetail = (image, region, hash) }
        }
    }

    private func setView(_ view: ZigZagSupport.MapView) {
        guard view != mapView else { return }
        mapView = view
        mapViewChangedAt = Date()
    }

    private func worldPoint(_ point: ZigZagSupport.MapPoint) -> ZigZagSupport.MapPoint {
        let world = mapView.world(CGPoint(x: point.x, y: point.y))
        return ZigZagSupport.MapPoint(x: Double(world.x), y: Double(world.y), aspect: point.aspect)
    }

    /// The pointer over the panel: zig~zag shows that tile's card, and its
    /// release comes back for the panel. One hover at a time; the latest
    /// point waits for the one in flight.
    func hoverMap(_ point: ZigZagSupport.MapPoint) {
        guard mapOpen, mapVoyage == nil else { return }
        mapInteractedAt = Date()
        mapPointer = point
        guard !hoverInFlight else { queuedHover = point; return }
        hoverInFlight = true
        request(.mapHover(worldPoint(point)), quiet: true) { [weak self] answer in
            guard let self else { return }
            self.hoverInFlight = false
            guard self.mapOpen else { return }
            self.mapHoverLabel = answer.flatMap(ZigZagSupport.mapHoverLabel(inResult:))
            if let queued = self.queuedHover {
                self.queuedHover = nil
                self.hoverMap(queued)
            }
        }
    }

    func leaveMap() {
        queuedHover = nil
        mapHoverLabel = nil
        mapPointer = nil
        guard mapOpen else { return }
        request(.mapLeave, quiet: true) { _ in }
    }

    /// A click on the panel: zig~zag plays that tile, then sails there.
    func clickMap(_ point: ZigZagSupport.MapPoint) {
        guard mapOpen else { return }
        mapInteractedAt = Date()
        // zig~zag plays the tile under the point as the panel shows it; the
        // voyage is drawn over the picture, which a zoom preview enlarges.
        let target = mapView.world(mapPreview.underlying(CGPoint(x: point.x, y: point.y)))
        let now = Date()
        // A click mid-voyage sets off from where the panel is.
        let camera = mapVoyage.map { $0.cameraPoint(at: now) } ?? mapView.center
        let boat = mapVoyage.map { $0.boatPoint(at: now) } ?? mapBoat
        mapVoyage = ZigZagSupport.Voyage(camera: camera, boat: boat, target: target, start: now)
        mapDetail = nil
        mapShift = .zero
        send(.mapClick(worldPoint(point)))
        // Once the voyage is over, pictures come quickly until zig~zag's map
        // has arrived too.
        let duration = mapVoyage?.duration ?? 2
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            let bridge = ZigZagBridge.shared
            bridge.mapInteractedAt = Date()
            bridge.mapWorldAt = nil
            bridge.tickMap()
        }
        // zig~zag may not move (a tile already in the middle): the voyage
        // ends anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 4) {
            let bridge = ZigZagBridge.shared
            if let voyage = bridge.mapVoyage, voyage.start == now {
                bridge.mapVoyage = nil
                var view = bridge.mapView
                view.center = voyage.target
                bridge.mapView = view.clamped()
            }
        }
    }

    /// A drag on the panel, `delta` a fraction of it since the last change:
    /// the view pans over the world; past its edge the image follows the
    /// pointer, and zig~zag's own map moves when the drag ends.
    func panMap(by delta: CGSize) {
        guard mapOpen else { return }
        mapInteractedAt = Date()
        // Under a zoom preview the picture shows larger: the pointer's move is
        // that much less of it.
        let scale = mapPreview.scale
        let result = mapView.panned(by: CGSize(width: delta.width / scale, height: delta.height / scale))
        setView(result.view)
        mapShift.width += result.excess.width
        mapShift.height += result.excess.height
    }

    func endPan(aspect: Double) {
        mapInteractedAt = Date()
        let shift = mapShift
        guard abs(shift.width) > 0.005 || abs(shift.height) > 0.005 else { mapShift = .zero; return }
        // The world's centre dragged the other way by the shift.
        let from = ZigZagSupport.MapPoint(x: 0.5, y: 0.5, aspect: aspect)
        let to = ZigZagSupport.MapPoint(x: 0.5 - Double(shift.width), y: 0.5 - Double(shift.height), aspect: aspect)
        let middle = ZigZagSupport.MapPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2, aspect: aspect)
        // One step after the other: the add-on spreads each move over time.
        let steps: [(ZigZagSupport.MapPoint, String)] = [(from, "start"), (middle, "move"), (to, "move"), (to, "end")]
        // No picture until zig~zag has moved: one taken half way would show
        // the drag twice, under the shift.
        dragInFlight = true
        func run(_ index: Int) {
            let bridge = ZigZagBridge.shared
            guard bridge.mapOpen, bridge.dragInFlight else { return }
            guard index < steps.count else {
                // zig~zag moved: the next world shows it, and the shift goes.
                bridge.dragInFlight = false
                bridge.mapShiftPending = true
                bridge.mapWorldAt = nil
                bridge.tickMap()
                return
            }
            request(.mapDrag(steps[index].0, phase: steps[index].1), quiet: true) { _ in run(index + 1) }
        }
        run(0)
        mapDetail = nil
    }

    /// Zooming (a pinch, or the wheel) around a point of the panel: zig~zag's
    /// own map zooms by the same factor the panel previews until zig~zag's
    /// fresh picture arrives (`deltaY`, a wheel's, only says which way).
    func zoomMap(by factor: CGFloat, at point: CGPoint, aspect: Double, deltaY: Double, pinch: Bool) {
        guard mapOpen, mapVoyage == nil, factor.isFinite, factor > 0, deltaY.isFinite, deltaY != 0 else { return }
        mapInteractedAt = Date()
        // The point as the panel shows it: zig~zag has zoomed by the steps
        // it answered, as the preview shows, so that is its point too.
        let world = mapView.world(point)
        var preview = mapPreview
        let before = preview.scale
        preview.zoom(by: factor, at: point)
        mapPreview = preview
        // zig~zag zooms by what the preview took (none past its range), as
        // −100·ln(factor): the add-on turns that into the wheel events that
        // zoom zig~zag's map by exactly it, so its picture matches.
        let shown = ZigZagSupport.wheelDelta(from: before, to: preview.scale)
        guard shown != 0 else { return }
        wheelSettledAt = nil
        let step = ZigZagSupport.WheelQueue.Step(point: .init(x: Double(world.x), y: Double(world.y), aspect: aspect),
                                                 deltaY: shown, pinch: pinch)
        if let now = mapWheel.add(step) { sendWheel(now) }
    }

    /// One zoom step to zig~zag's map; what piled up meanwhile follows.
    private func sendWheel(_ step: ZigZagSupport.WheelQueue.Step) {
        mapWorldAt = nil
        mapDetail = nil
        // An answer (or the request's timeout, which answers nil) finishes
        // the step; one from before the map last opened finishes nothing.
        let generation = mapWheel.generation
        request(.mapWheel(step.point, deltaY: step.deltaY, pinch: step.pinch), quiet: true) { _ in
            let bridge = ZigZagBridge.shared
            guard bridge.mapOpen else { bridge.mapWheel.reset(); return }
            if let next = bridge.mapWheel.finished(generation: generation) { bridge.sendWheel(next); return }
            guard !bridge.mapWheel.inFlight, generation == bridge.mapWheel.generation else { return }
            // All answered: zig~zag draws, then the picture that shows it.
            bridge.wheelSettledAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                let bridge = ZigZagBridge.shared
                bridge.mapWorldAt = nil
                bridge.tickMap()
            }
        }
    }

    func choose(_ mode: ZigZagSupport.Mode) { send(.mode(mode, play: mode != .loop)) }
    func choose(row: ZigZagSupport.ModeRow) { send(.modeRow(row, play: row.family != .loop)) }

    /// The ▾ menu's rows, read from zig~zag each time it opens; nil when
    /// the page did not answer (the known modes show then).
    func loadModes(_ done: @escaping ([ZigZagSupport.ModeRow]?) -> Void) {
        request(.modes, quiet: true) { answer in done(ZigZagSupport.ModeRow.decodeList(answer)) }
    }

    /// Firefox and Zen give pages no picture-in-picture API, only a
    /// shortcut, ⌘⌥⇧], that takes the video of the tab in front. So, on a
    /// click on a cover or a card's picture, and only then: the add-on shows
    /// the tab (selects it and focuses its window), the browser comes
    /// forward for the app to press the shortcut, which posting a key to
    /// another app needs Accessibility for, and the app the person was on
    /// comes back.
    func pictureInPicture() { pictureInPicture(tab: nil) }

    /// Whether a click can take a tab (else zig~zag's) to
    /// picture-in-picture: the add-on is there and lists it. Whether the
    /// video goes is the browser's to say.
    func canPictureInPicture(tab: Int?) -> Bool {
        guard isConnected else { return false }
        if let tab { return tab != ZigZagSupport.appCardID && tabs.contains { $0.id == tab } }
        return state != nil || tabs.contains(where: \.zigZag)
    }

    /// The tab a click on the player's cover would take to
    /// picture-in-picture, when it can go.
    func coverPictureInPictureTab(_ playback: NotchPlayback?) -> Int?? {
        if let id = NotchMusicService.shared.currentTabID, isConnected {
            return canPictureInPicture(tab: id) ? .some(id) : nil
        }
        guard let playback, isConnected, ZigZagSupport.isEnabled(),
              let bundle = playback.track.appBundleIdentifier,
              ZigZagSupport.browserBundleIdentifiers.contains(bundle) else { return nil }
        if let tab = ZigZagSupport.coverTab(tabs: tabs, title: playback.track.title) { return .some(tab.id) }
        guard state != nil, ZigZagSupport.showsZigZag(), canPictureInPicture(tab: nil) else { return nil }
        return .some(nil)
    }

    /// A click on the player's cover: its tab in picture-in-picture. False
    /// when it cannot go, so the cover does what it always did.
    func coverPictureInPicture(_ playback: NotchPlayback?) -> Bool {
        guard let target = coverPictureInPictureTab(playback) else { return false }
        pictureInPicture(tab: target)
        return true
    }

    private var pictureInPictureBusy = false

    /// The same for one card's tab.
    func pictureInPicture(tab: Int?) {
        guard canPictureInPicture(tab: tab), let command = ZigZagSupport.pictureInPictureCommand(tab: tab),
              !pictureInPictureBusy else { return }
        guard AXIsProcessTrusted() else { Permissions.shared.requestAccessibility(); return }
        pictureInPictureBusy = true
        // Where the person is: they go back there once the video floats.
        let before = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        send(command) { [weak self] ok in
            guard let self else { return }
            guard ok, let app = Self.browserApp() else {
                self.pictureInPictureBusy = false
                return
            }
            let known = Self.windows(of: app)
            // Only the browser's front window, not all of them.
            Self.bringForward(app, allWindows: false)
            Self.pressPictureInPictureShortcut(in: app, tries: 20) { pressed in
                Self.awaitPictureInPicture(of: app, besides: known, tries: pressed ? 30 : 0) { window in
                    if let window { Self.placePictureInPicture(window, tries: 6, lastSize: nil) }
                    if let before, before.processIdentifier != app.processIdentifier {
                        Self.bringForward(before, allWindows: false)
                    }
                    self.pictureInPictureBusy = false
                }
            }
        }
    }

    /// The shortcut goes only to the browser, once it is in front (never to
    /// whatever else is, which would beep). False when it never came.
    private static func pressPictureInPictureShortcut(in app: NSRunningApplication, tries: Int,
                                                      then done: @escaping (Bool) -> Void) {
        guard tries > 0 else { done(false); return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                pressPictureInPictureShortcut(in: app, tries: tries - 1, then: done)
            }
            return
        }
        // A moment for the browser to give its focused frame the keys.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { done(false); return }
            pressPictureInPictureShortcut()
            done(true)
        }
    }

    private static func windows(of app: NSRunningApplication) -> [AXUIElement] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }

    /// The video's window, once it opens (nil after a moment without one).
    private static func awaitPictureInPicture(of app: NSRunningApplication, besides known: [AXUIElement], tries: Int,
                                              then done: @escaping (AXUIElement?) -> Void) {
        if let window = windows(of: app).first(where: { window in !known.contains { CFEqual($0, window) } }) {
            done(window)
        } else if tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                awaitPictureInPicture(of: app, besides: known, tries: tries - 1, then: done)
            }
        } else {
            done(nil)
        }
    }

    private static func axSize(_ window: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private static func axPosition(_ window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        var point = CGPoint.zero
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    /// Beside the notch, at the top of the island's screen: moved once, when
    /// its size has settled, and only when it is not there already (Firefox
    /// opens it where it last was).
    private static func placePictureInPicture(_ window: AXUIElement, tries: Int, lastSize: CGSize?) {
        let size = axSize(window) ?? CGSize(width: 384, height: 216)
        if size != lastSize, tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                placePictureInPicture(window, tries: tries - 1, lastSize: size)
            }
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main,
              let primary = NSScreen.screens.first else { return }
        // Right of the camera, just below the menu bar; AX counts from the
        // top left of the main screen.
        let right = screen.auxiliaryTopRightArea ?? NSRect(x: screen.frame.midX + 100, y: screen.frame.maxY, width: 0, height: 0)
        let top = screen.frame.maxY - screen.visibleFrame.maxY
        var origin = CGPoint(x: min(right.minX + 12, screen.frame.maxX - size.width - 12),
                             y: primary.frame.maxY - screen.frame.maxY + top + 8)
        if let now = axPosition(window), abs(now.x - origin.x) < 4, abs(now.y - origin.y) < 4 { return }
        if let position = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        }
    }

    private static func pressPictureInPictureShortcut() {
        let source = CGEventSource(stateID: .hidSystemState)
        let key = CGKeyCode(kVK_ANSI_RightBracket)
        let flags: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift]
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    /// Now Playing Relay's page on Mozilla's add-on site. It opens in Firefox
    /// or Zen only when that is the default browser.
    func showAddon() {
        guard let page = URL(string: "https://addons.mozilla.org/firefox/addon/now-playing-relay/") else { return }
        NSWorkspace.shared.open(page)
    }
}

/// The Unix socket the bridge helper connects to. Everything here runs on its
/// own queue; the bridge hears of lines and connections through callbacks.
final class ZigZagSocketServer: @unchecked Sendable {
    /// A message and the slot of the connection it came on, with that
    /// connection's serial (a slot freed and taken again is a new browser).
    var onMessage: (([String: Any], _ slot: Int, _ serial: Int) -> Void)?
    /// The connections open now: slot → serial.
    var onConnections: (([Int: Int]) -> Void)?

    private let path: String
    private let queue = DispatchQueue(label: "com.vorssaint.zigzag-bridge")
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: (source: DispatchSourceRead, framer: ZigZagBridgeProtocol.LineFramer, slot: Int, serial: Int)] = [:]
    private var serials = 0
    private var connections: [Int: Int] { Dictionary(uniqueKeysWithValues: clients.values.map { ($0.slot, $0.serial) }) }

    init(path: String) { self.path = path }

    func start() {
        queue.async { self.open() }
    }

    func stop() {
        queue.async {
            self.acceptSource?.cancel()
            self.acceptSource = nil
            for client in self.clients.values { client.source.cancel() }
            self.clients.removeAll()
            unlink(self.path)
        }
    }

    /// Sends a line to the connection in `slot`, or to every one (nil, or
    /// no connection there any more).
    func send(_ line: Data, toSlot slot: Int? = nil) {
        queue.async {
            let targeted = self.clients.filter { $0.value.slot == slot }.map(\.key)
            for fd in (targeted.isEmpty ? Array(self.clients.keys) : targeted)
            where !ZigZagBridgeProtocol.writeAll(line, to: fd, waitingUpTo: 0.5) {
                // A helper that cannot take a whole line is dropped rather
                // than sent half of one.
                self.clients.removeValue(forKey: fd)?.source.cancel()
                self.onConnections?(self.connections)
            }
        }
    }

    private func open() {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        // Owner only, on top of the private folder it lives in.
        let mask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(mask)
        guard bound == 0, listen(fd, 4) == 0 else {
            NSLog("Vorssaint: the zig~zag bridge socket could not open (%d)", errno)
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { self.accept(listener: fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    private func accept(listener: Int32) {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            // Only this user's processes can reach the socket; check anyway.
            var uid: uid_t = 0, gid: gid_t = 0
            let taken = Set(clients.values.map(\.slot))
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid(),
                  let slot = (0..<ZigZagSupport.maximumSources).first(where: { !taken.contains($0) }) else {
                close(client)
                continue
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: client, queue: queue)
            source.setEventHandler { self.read(client) }
            source.setCancelHandler { close(client) }
            serials += 1
            clients[client] = (source, ZigZagBridgeProtocol.LineFramer(), slot, serials)
            source.resume()
            onConnections?(connections)
        }
    }

    private func read(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let count = Darwin.read(fd, &buffer, buffer.count)
        guard count > 0 else {
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            clients.removeValue(forKey: fd)?.source.cancel()
            onConnections?(connections)
            return
        }
        guard var client = clients[fd] else { return }
        let lines = client.framer.append(Data(buffer[0..<count]))
        clients[fd] = client
        for line in lines {
            if let object = ZigZagBridgeProtocol.object(line) { onMessage?(object, client.slot, client.serial) }
        }
    }
}
