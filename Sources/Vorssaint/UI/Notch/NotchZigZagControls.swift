// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// What the mod adds below the transport with one tab playing: zig~zag's
/// row, or the add-on hint. (Two or more tabs show NotchBrowserCards instead.)
struct NotchZigZagSection: View {
    @ObservedObject private var bridge = ZigZagBridge.shared

    var body: some View {
        if bridge.showsControls {
            NotchZigZagControls()
        } else if bridge.needsAddon {
            NotchZigZagAddonHint()
        }
    }
}

/// Two or more tabs playing in the browser, as cards in place of the player,
/// top to bottom in the order they started playing (a tab joins when it
/// plays and leaves when it closes or unloads). Each card: the thumbnail (a
/// frame of the video, the cover, or the site's icon), which opens that tab in
/// picture-in-picture; the titles, which bring the tab forward; play/pause and
/// skip; and a progress bar. zig~zag's card carries zig~zag's controls when
/// they are on, and its map opens below the list.
struct NotchBrowserCards: View {
    let topInset: CGFloat
    var showsVolume = false
    @ObservedObject private var bridge = ZigZagBridge.shared
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        let text = FeatureStrings.notchZigZag(l10n.language)
        VStack(spacing: NotchLayout.rowSpacing) {
            NotchBrowserCardList(items: bridge.cardItems, columns: bridge.cardColumns, images: bridge.cardImages,
                                 reportedAt: bridge.receivedAt, text: text,
                                 zigZag: ZigZagSupport.section.cardsZigZag ? AnyView(NotchZigZagControls(compact: true)) : nil,
                                 zigZagLast: ZigZagSupport.section.cardsZigZag && bridge.mapOpen,
                                 action: bridge.tab, pictureInPicture: { bridge.pictureInPicture(tab: $0) },
                                 seek: bridge.seek)
                .background(GeometryReader { geometry in
                    Color.clear
                        .onAppear { bridge.cardsResized(geometry.size.width) }
                        .onChange(of: geometry.size.width) { bridge.cardsResized(geometry.size.width) }
                })
            if ZigZagSupport.section.cardsZigZag, bridge.mapOpen {
                NotchZigZagControls(mapOnly: true)
                    .frame(height: ZigZagSupport.mapPanelHeight)
                    .transition(.opacity)
            }
            if showsVolume { NotchAudioControls() }
        }
        .padding(.top, topInset)
        .padding(.bottom, NotchLayout.musicBottomRoom)
        .onAppear { bridge.cardsVisible(true) }
        .onDisappear { bridge.cardsVisible(false) }
    }
}

/// The cards themselves, from plain values so they can be previewed: in
/// one column, or two side by side when more tabs play than one column
/// shows. Three rows show; more scroll. In two columns zig~zag's controls sit
/// below the cards, across, rather than inside its card.
struct NotchBrowserCardList: View {
    let items: [ZigZagSupport.CardItem]
    var columns = 1
    let images: [Int: NSImage]
    var reportedAt: Date?
    let text: NotchZigZagStrings
    var zigZag: AnyView?
    /// The map is open: zig~zag's card moves to the bottom, next to it.
    var zigZagLast = false
    let action: (Int, ZigZagSupport.TabAction) -> Void
    let pictureInPicture: (Int) -> Void
    /// A card's bar dragged to a place, in seconds.
    var seek: (Int, Double) -> Void = { _, _ in }

    init(items: [ZigZagSupport.CardItem], columns: Int = 1, images: [Int: NSImage], reportedAt: Date? = nil,
         text: NotchZigZagStrings, zigZag: AnyView? = nil, zigZagLast: Bool = false,
         action: @escaping (Int, ZigZagSupport.TabAction) -> Void, pictureInPicture: @escaping (Int) -> Void,
         seek: @escaping (Int, Double) -> Void = { _, _ in }) {
        self.items = items; self.columns = max(1, columns); self.images = images; self.reportedAt = reportedAt
        self.text = text; self.zigZag = zigZag; self.zigZagLast = zigZagLast
        self.action = action; self.pictureInPicture = pictureInPicture; self.seek = seek
    }

    init(tabs: [ZigZagSupport.Tab], images: [Int: NSImage], reportedAt: Date? = nil, text: NotchZigZagStrings,
         zigZag: AnyView? = nil, action: @escaping (Int, ZigZagSupport.TabAction) -> Void,
         pictureInPicture: @escaping (Int) -> Void) {
        self.init(items: tabs.map(ZigZagSupport.CardItem.tab), images: images, reportedAt: reportedAt, text: text,
                  zigZag: zigZag, action: action, pictureInPicture: pictureInPicture)
    }

    var body: some View {
        let across = columns > 1
        // In two columns the grid holds the cards alone; zig~zag's row follows it.
        let last = zigZagLast ? items.first { !$0.isFolder && $0.isZigZag } : nil
        let listHeight = ZigZagSupport.listHeight(items, columns: columns, zigZagLast: last != nil)
        let grid = ZigZagSupport.Section(row: false, cards: true, cardsZigZag: zigZag != nil && !across,
                                         cardCount: items.count, cardColumns: columns, listHeight: listHeight)
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: ZigZagSupport.cardGap, alignment: .top), count: columns)
        let cards = items.filter { !$0.isFolder && $0.id != last?.id }, folders = items.filter(\.isFolder)
        VStack(spacing: ZigZagSupport.cardSpacing) {
            ScrollViewReader { scroller in
                ScrollView(.vertical, showsIndicators: listHeight > ZigZagSupport.listLimit) {
                    if across {
                        VStack(spacing: ZigZagSupport.cardGap) {
                            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: ZigZagSupport.cardGap) {
                                ForEach(cards) { item in
                                    card(item, controls: nil)
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                            // Paused tabs, one group per browser folder.
                            if !folders.isEmpty {
                                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: ZigZagSupport.cardGap) {
                                    ForEach(folders) { item in card(item, controls: nil).transition(.opacity) }
                                }
                            }
                            if let last { card(last, controls: nil).id(last.id) }
                        }
                    } else {
                        // One column: one list, so zig~zag's card glides to
                        // the bottom when the map opens, and back.
                        VStack(spacing: ZigZagSupport.cardGap) {
                            ForEach(cards + folders + (last.map { [$0] } ?? [])) { item in
                                card(item, controls: zigZag)
                                    .id(item.id)
                                    .transition(item.isFolder ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                }
                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: items.map(\.id))
                .animation(.easeInOut(duration: 0.7), value: last?.id)
                .onChange(of: last?.id) {
                    guard let id = last?.id else { return }
                    withAnimation(.easeInOut(duration: 0.7)) { scroller.scrollTo(id, anchor: .bottom) }
                }
            }
            .frame(height: ZigZagSupport.cardsHeight(grid, mapShown: false, rowHeight: NotchLayout.zigZagRowHeight,
                                                     spacing: NotchLayout.rowSpacing))
            if across, let zigZag {
                zigZag.frame(height: NotchLayout.zigZagRowHeight)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: columns)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.tabsTitle)
    }

    /// A right click unloads the tab (each one, for a folded site) or
    /// ignores its site; a folder's rows carry their own.
    @ViewBuilder private func card(_ item: ZigZagSupport.CardItem, controls: AnyView?) -> some View {
        let unloadable = item.isFolder ? [] : item.tabs.filter { $0.id != ZigZagSupport.appCardID }
        if unloadable.isEmpty {
            cardBody(item, controls: controls)
        } else {
            cardBody(item, controls: controls).contextMenu {
                ForEach(unloadable) { tab in
                    Button(unloadable.count == 1 ? text.unloadTab : "\(text.unloadTab): \(tab.title ?? tab.site)") {
                        action(tab.id, .unload)
                    }
                }
                Divider()
                // One per site: a site folded into one card is ignored once.
                ForEach(ZigZagSupport.oneTabPerSite(unloadable)) { tab in
                    Button("\(text.ignoreSite): \(tab.site)") { action(tab.id, .ignore) }
                }
            }
        }
    }

    @ViewBuilder private func cardBody(_ item: ZigZagSupport.CardItem, controls: AnyView?) -> some View {
        switch item {
        case .tab(let tab):
            NotchBrowserCard(tab: tab, image: images[tab.id], reportedAt: reportedAt, text: text,
                             controls: tab.zigZag ? controls : nil, skips: columns == 1 && ZigZagSupport.showsJumps(tab),
                             trackButtons: ZigZagSupport.showsTrackButtons(tab),
                             action: { action(tab.id, $0) }, pictureInPicture: { pictureInPicture(tab.id) },
                             seek: { seek(tab.id, $0) })
        case .group(let site, let tabs):
            NotchBrowserGroupCard(site: site, tabs: tabs, image: tabs.lazy.compactMap { images[$0.id] }.first, text: text,
                                  action: action, pictureInPicture: pictureInPicture)
        case .folder(let folder, let tabs):
            NotchBrowserFolderCard(folder: folder, tabs: tabs, images: images, text: text,
                                   action: action, pictureInPicture: pictureInPicture)
        }
    }
}

/// Paused tabs of one browser folder: the folder's name and colour on top,
/// then each tab on its own row, with its picture (picture-in-picture), its
/// title (brings it forward) and play.
private struct NotchBrowserFolderCard: View {
    let folder: ZigZagSupport.Folder
    let tabs: [ZigZagSupport.Tab]
    let images: [Int: NSImage]
    let text: NotchZigZagStrings
    let action: (Int, ZigZagSupport.TabAction) -> Void
    let pictureInPicture: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ZigZagSupport.folderRowSpacing) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(folder.title.isEmpty ? text.tabsTitle : folder.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                Text("\(tabs.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
            }
            .frame(height: ZigZagSupport.folderHeaderHeight)
            .accessibilityElement(children: .combine)
            ForEach(tabs) { tab in row(tab) }
        }
        .padding(ZigZagSupport.cardPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(color.opacity(0.25), lineWidth: 1)
        }
    }

    private func row(_ tab: ZigZagSupport.Tab) -> some View {
        let title = tab.title ?? tab.site
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return HStack(spacing: 8) {
            let picture = Rectangle().fill(.white.opacity(0.07))
                .frame(width: 34, height: 20)
                .overlay {
                    if let image = images[tab.id] {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .aspectRatio(contentMode: image.size.width >= 96 ? .fill : .fit)
                            .frame(maxWidth: image.size.width >= 96 ? nil : 14, maxHeight: image.size.width >= 96 ? nil : 14)
                    }
                }
                .clipShape(shape)
            if tab.takesPictureInPicture {
                Button { pictureInPicture(tab.id) } label: { picture }
                    .buttonStyle(NotchButtonStyle(cornerRadius: 4, lifts: false))
                    .help(text.pip)
                    .accessibilityLabel("\(text.pip): \(title)")
            } else {
                picture.accessibilityHidden(true)
            }
            Button { action(tab.id, .focus) } label: {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                    Text(tab.site)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(text.showTab)
            .accessibilityLabel(title)
            .accessibilityHint(text.showTab)
            if tab.canPlay {
                Button { action(tab.id, .toggle) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchButtonStyle(cornerRadius: 6, lifts: false))
                .help(text.play)
                .accessibilityLabel("\(text.play): \(title)")
            }
        }
        .frame(height: ZigZagSupport.folderRowHeight)
        .contextMenu {
            Button(text.unloadTab) { action(tab.id, .unload) }
            Button("\(text.ignoreSite): \(tab.site)") { action(tab.id, .ignore) }
        }
    }

    /// Firefox's tab group colours.
    private var color: Color {
        switch folder.color {
        case "blue": return .blue
        case "cyan": return .cyan
        case "green": return .green
        case "orange": return .orange
        case "pink": return .pink
        case "purple": return .purple
        case "red": return .red
        case "yellow": return .yellow
        default: return .gray
        }
    }
}

/// Paused tabs of one site, folded into one card: the site, how many, their
/// titles; play resumes the one heard last, and the menu shows any of them.
private struct NotchBrowserGroupCard: View {
    let site: String
    let tabs: [ZigZagSupport.Tab]
    let image: NSImage?
    let text: NotchZigZagStrings
    let action: (Int, ZigZagSupport.TabAction) -> Void
    let pictureInPicture: (Int) -> Void
    private let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        let last = tabs.last
        VStack(spacing: ZigZagSupport.cardSpacing) {
            HStack(spacing: 10) {
                Button { if let last { pictureInPicture(last.id) } } label: {
                    Rectangle().fill(.white.opacity(0.07))
                        .frame(width: ZigZagSupport.cardThumbHeight * 16 / 9, height: ZigZagSupport.cardThumbHeight)
                        .overlay {
                            if let image {
                                Image(nsImage: image).resizable().interpolation(.high)
                                    .aspectRatio(contentMode: image.size.width >= 96 ? .fill : .fit)
                                    .frame(maxWidth: image.size.width >= 96 ? nil : 24, maxHeight: image.size.width >= 96 ? nil : 24)
                                    .opacity(0.6)
                            }
                        }
                        .overlay {
                            Text("\(tabs.count)")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.6), radius: 3)
                        }
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(NotchButtonStyle(cornerRadius: 8, lifts: false))
                // Picture-in-picture for every tab; the app's card has none.
                .allowsHitTesting(last?.takesPictureInPicture == true)
                .help(last?.takesPictureInPicture == true ? text.pip : "")
                .accessibilityHidden(last?.takesPictureInPicture != true)
                .accessibilityLabel("\(text.pip): \(site)")
                Menu {
                    ForEach(tabs) { tab in
                        Button(tab.title ?? tab.site) { action(tab.id, .focus) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(site)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        Text(tabs.compactMap(\.title).joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                // A plain button's menu: the label keeps the card's width.
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help(text.showTab)
                .accessibilityLabel("\(site), \(tabs.count)")
                .accessibilityHint(text.showTab)
                Button { if let last { action(last.id, .toggle) } } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchButtonStyle(cornerRadius: 9, lifts: false))
                .disabled(last?.canPlay != true)
                .help(text.play)
                .accessibilityLabel(text.play)
            }
            .frame(height: ZigZagSupport.cardThumbHeight)
            Capsule().fill(.white.opacity(0.12)).frame(height: ZigZagSupport.cardProgressHeight)
        }
        .padding(ZigZagSupport.cardPadding)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.05), lineWidth: 1)
        }
    }
}

private struct NotchBrowserCard: View {
    let tab: ZigZagSupport.Tab
    let image: NSImage?
    var reportedAt: Date?
    let text: NotchZigZagStrings
    let controls: AnyView?
    /// 10 seconds back and forward (one column only: two leave no room).
    var skips = false
    /// Previous/next, when the site has them and Settings did not hide them.
    var trackButtons = true
    let action: (ZigZagSupport.TabAction) -> Void
    let pictureInPicture: () -> Void
    var seek: (Double) -> Void = { _ in }
    @State private var hovering = false
    /// Where a drag on the bar is, and where it let go (held a moment, until
    /// the tab reports its new place).
    @State private var dragging: Double?
    @State private var released: (fraction: Double, at: Date)?
    @State private var overBar = false
    private let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        let title = tab.title ?? tab.site
        VStack(spacing: ZigZagSupport.cardSpacing) {
            HStack(spacing: 10) {
                // Picture-in-picture for every tab; the app's card has none.
                if tab.takesPictureInPicture {
                    Button(action: pictureInPicture) { thumbnail }
                        .buttonStyle(NotchButtonStyle(cornerRadius: 8, lifts: false))
                        .help(text.pip)
                        .accessibilityLabel("\(text.pip): \(title)")
                } else {
                    thumbnail.accessibilityHidden(true)
                }
                Button { action(.focus) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if tab.playing {
                                NotchLiveEqualizerBars(isPlaying: true, bars: 3, barWidth: 2, height: 9, tint: .white.opacity(0.85))
                                    .frame(width: 10)
                            }
                            Text(title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(tab.playing ? 0.95 : 0.75))
                                .lineLimit(1)
                        }
                        Text([tab.artist, tab.site].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(text.showTab)
                .accessibilityLabel([title, tab.artist].compactMap { $0 }.joined(separator: ", "))
                .accessibilityHint(text.showTab)
                HStack(spacing: 2) {
                    // A playing card has the player's controls; a paused one
                    // keeps to play (and next).
                    if trackButtons && tab.playing && tab.canGoBack {
                        cardButton("backward.fill", text.back) { action(.back) }
                    }
                    if skips {
                        cardButton("gobackward.10", text.skipBack) { jump(by: -ZigZagSupport.skipSeconds) }
                    }
                    if tab.canPlay {
                        cardButton(tab.playing ? "pause.fill" : "play.fill", tab.playing ? text.pause : text.play) { action(.toggle) }
                    }
                    if skips {
                        cardButton("goforward.10", text.skipForward) { jump(by: ZigZagSupport.skipSeconds) }
                    }
                    if trackButtons && tab.canGoNext {
                        cardButton("forward.fill", text.next) { action(.next) }
                    }
                }
            }
            .frame(height: ZigZagSupport.cardThumbHeight)
            progressBar
            if let controls {
                controls.frame(height: NotchLayout.zigZagRowHeight)
            }
        }
        .padding(ZigZagSupport.cardPadding)
        .background(.white.opacity(tab.playing ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(tab.playing ? 0.14 : 0.05), lineWidth: 1)
        }
    }

    /// The bar moves on between reports while the tab plays; a stream with
    /// no end shows an empty track. A track with an end can be dragged or
    /// clicked to a place.
    private var progressBar: some View {
        let seekable = tab.duration != nil && tab.position != nil
        let thick = seekable && (overBar || dragging != nil)
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = reportedAt.map { context.date.timeIntervalSince($0) } ?? 0
            let held = released.flatMap { context.date.timeIntervalSince($0.at) < 2 ? $0.fraction : nil }
            let fraction = dragging ?? held ?? ZigZagSupport.progress(of: tab, elapsed: elapsed)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    if let fraction {
                        Capsule().fill(.white.opacity(tab.playing || thick ? 0.85 : 0.5))
                            .frame(width: max(ZigZagSupport.cardProgressHeight, geometry.size.width * fraction))
                            .animation(dragging == nil ? .linear(duration: 1) : nil, value: fraction)
                    }
                }
                .frame(height: thick ? ZigZagSupport.cardProgressHeight * 2 : ZigZagSupport.cardProgressHeight)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard seekable, geometry.size.width > 0 else { return }
                        dragging = min(1, max(0, value.location.x / geometry.size.width))
                    }
                    .onEnded { value in
                        guard seekable, let duration = tab.duration, geometry.size.width > 0 else { dragging = nil; return }
                        let fraction = min(1, max(0, value.location.x / geometry.size.width))
                        released = (fraction, Date())
                        dragging = nil
                        seek(fraction * duration)
                    })
            }
        }
        // A taller place to grab than the bar's few points.
        .frame(height: ZigZagSupport.cardProgressHeight + 10)
        .padding(.vertical, -5)
        .onHover { overBar = $0 }
        .animation(.easeOut(duration: 0.15), value: thick)
        .accessibilityHidden(true)
    }

    /// A jump from where the bar stands now; the bar shows it at once.
    private func jump(by delta: Double) {
        let elapsed = reportedAt.map { Date().timeIntervalSince($0) } ?? 0
        let from = released.flatMap { Date().timeIntervalSince($0.at) < 2 ? $0.fraction * (tab.duration ?? 0) : nil }
        var base = tab
        if let from { base.position = from; base.playing = false }
        guard let duration = tab.duration, duration > 0,
              let target = ZigZagSupport.skipTarget(base, elapsed: elapsed, by: delta) else { return }
        released = (target / duration, Date())
        seek(target)
    }

    private var thumbnail: some View {
        let width = ZigZagSupport.cardThumbHeight * 16 / 9
        return Rectangle().fill(.white.opacity(0.07))
            .frame(width: width, height: ZigZagSupport.cardThumbHeight)
            .overlay {
                if let image, image.size.width >= 96 {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                } else {
                    Text(String(tab.site.prefix(1)).uppercased())
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .overlay {
                Image(systemName: "pip.enter")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.45))
                    .opacity(hovering && tab.takesPictureInPicture ? 1 : 0)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }

    private func cardButton(_ symbol: String, _ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchButtonStyle(cornerRadius: 9, lifts: false))
        .help(title)
        .accessibilityLabel(title)
    }
}

/// zig~zag's own controls below the player while zig~zag plays, grouped as on
/// zig~zag's site: back («), random (Explore, or shuffle signed out) and next
/// (») with a ▾ for zig~zag's other next modes, the current one checked.
/// Beside them, the map button opens zig~zag's map below the row, where a
/// click sails there; and picture in picture. The player's own next and
/// previous follow zig~zag too: the add-on maps them to » and «.
struct NotchZigZagControls: View {
    /// On zig~zag's card: no picture-in-picture button (the card's thumbnail
    /// opens it), and the map opens below the cards, not here.
    var compact = false
    /// Only the map panel, below the cards.
    var mapOnly = false
    @ObservedObject private var bridge = ZigZagBridge.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.notchZigZagPictureInPicture) private var pictureInPicture = true

    var body: some View {
        NotchZigZagRow(
            model: .init(state: bridge.state, failed: bridge.lastCommandFailed, pictureInPicture: pictureInPicture && !compact && bridge.canPictureInPicture(tab: nil),
                         mapOpen: bridge.mapOpen, mapImage: bridge.mapImage, mapFailed: bridge.mapFailed,
                         mapView: bridge.mapView, mapDetail: bridge.mapDetail.map { ($0.image, $0.region) },
                         mapBoat: bridge.mapBoat, mapShift: bridge.mapShift, mapPreview: bridge.mapPreview, mapVoyage: bridge.mapVoyage,
                         mapHoverLabel: bridge.mapHoverLabel, shuffleIcon: bridge.shuffleIcon, actionIcons: bridge.actionIcons,
                         compact: compact, mapOnly: mapOnly),
            text: FeatureStrings.notchZigZag(l10n.language),
            actions: .init(back: bridge.back, shuffle: bridge.shuffle, press: bridge.press, next: bridge.next, choose: bridge.choose, chooseRow: { bridge.choose(row: $0) },
                           loadModes: bridge.loadModes,
                           toggleMap: bridge.toggleMap, pictureInPicture: bridge.pictureInPicture,
                           mapResized: bridge.mapPanelResized, mapVisible: bridge.mapPanelVisible, hoverMap: bridge.hoverMap,
                           leaveMap: bridge.leaveMap, clickMap: bridge.clickMap, panMap: bridge.panMap,
                           endPan: bridge.endPan, zoomMap: bridge.zoomMap))
    }
}

/// The row itself, drawn from plain values so it can be previewed.
struct NotchZigZagRow: View {
    struct Model {
        var state: ZigZagSupport.State?
        var failed = false
        var pictureInPicture = true
        var mapOpen = false
        var mapImage: NSImage?
        var mapFailed = false
        var mapView = ZigZagSupport.MapView()
        var mapDetail: (image: NSImage, region: CGRect)?
        var mapBoat: CGPoint?
        var mapShift: CGSize = .zero
        var mapPreview = ZigZagSupport.MapPreview()
        var mapVoyage: ZigZagSupport.Voyage?
        var mapHoverLabel: String?
        var shuffleIcon: NSImage?
        /// The site's own icons for its extra buttons, by id.
        var actionIcons: [String: NSImage] = [:]
        var compact = false
        var mapOnly = false
    }

    struct Actions {
        var back: () -> Void = {}
        var shuffle: () -> Void = {}
        var press: (ZigZagSupport.SiteAction) -> Void = { _ in }
        var next: () -> Void = {}
        var choose: (ZigZagSupport.Mode) -> Void = { _ in }
        var chooseRow: (ZigZagSupport.ModeRow) -> Void = { _ in }
        var loadModes: (@escaping ([ZigZagSupport.ModeRow]?) -> Void) -> Void = { $0(nil) }
        var toggleMap: () -> Void = {}
        var pictureInPicture: () -> Void = {}
        var mapResized: (CGSize) -> Void = { _ in }
        var mapVisible: (Bool) -> Void = { _ in }
        var hoverMap: (ZigZagSupport.MapPoint) -> Void = { _ in }
        var leaveMap: () -> Void = {}
        var clickMap: (ZigZagSupport.MapPoint) -> Void = { _ in }
        var panMap: (CGSize) -> Void = { _ in }
        var endPan: (Double) -> Void = { _ in }
        /// Zoom by a factor around a point of the panel (0 to 1), with the
        /// panel's aspect, the wheel's delta and whether it was a pinch.
        var zoomMap: (CGFloat, CGPoint, Double, Double, Bool) -> Void = { _, _, _, _, _ in }
    }

    let model: Model
    let text: NotchZigZagStrings
    let actions: Actions

    var body: some View {
        let state = model.state
        VStack(spacing: NotchLayout.rowSpacing) {
            if !model.mapOnly {
            HStack(spacing: 6) {
                // Only what zig~zag offers now (a boat party offers less).
                NotchZigZagGroup {
                    if state?.canGoBack != false {
                        NotchZigZagSegment(symbol: "chevron.backward.2", title: text.back, action: actions.back)
                        NotchZigZagGroupDivider()
                    }
                    // The site's extra buttons (zig~zag's random, with its own
                    // sailboat drawn from its page). Before the add-on answers,
                    // a sailboat symbol holds random's place.
                    if let state {
                        ForEach(state.actions) { action in
                            NotchZigZagSegment(symbol: action.symbol ?? "circle", image: actionImage(action),
                                               title: action.id == ZigZagSupport.SiteAction.random ? text.random : action.label,
                                               selected: action.active == true, action: { actions.press(action) })
                            NotchZigZagGroupDivider()
                        }
                    } else {
                        NotchZigZagSegment(symbol: "sailboat", image: model.shuffleIcon, title: text.random, action: actions.shuffle)
                        NotchZigZagGroupDivider()
                    }
                    nextSegment(state: state)
                }
                Spacer(minLength: model.compact ? 2 : 4)
                if state?.hasMap != false {
                    NotchIconButton(symbol: "map", title: text.map, selected: model.mapOpen, action: actions.toggleMap)
                }
            }
            .frame(height: NotchLayout.zigZagRowHeight)
            }
            if model.mapOpen && !model.compact {
                NotchZigZagMapPanel(model: model, text: text, actions: actions)
                    .frame(height: model.mapOnly ? nil : ZigZagSupport.mapPanelHeight)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(model.failed ? .orange : .white)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.title)
    }

    /// A site's own icon for a button; random falls back to zig~zag's sailboat.
    private func actionImage(_ action: ZigZagSupport.SiteAction) -> NSImage? {
        model.actionIcons[action.id] ?? (action.id == ZigZagSupport.SiteAction.random ? model.shuffleIcon : nil)
    }

    /// » with the mode it follows, as zig~zag's own button reads, then ▾ with
    /// the other modes. Signed out, zig~zag has no modes and no ▾.
    @ViewBuilder
    private func nextSegment(state: ZigZagSupport.State?) -> some View {
        let label = state?.modeLabel
        let canNext = state?.canGoNext != false
        if canNext {
            NotchZigZagSegment(symbol: "chevron.forward.2", title: [text.next, label].compactMap { $0 }.joined(separator: ": "),
                               label: state?.hasModes == true ? label : nil, emphasized: true, action: actions.next)
        }
        if state?.hasModes == true {
            if canNext { NotchZigZagGroupDivider() }
            NotchMenuButton(title: text.nextOptions, items: ZigZagSupport.Mode.allCases.map { mode in
                NotchMenuItem(title: mode.help(text), checked: state?.mode == mode, symbol: mode.symbolName) {
                    actions.choose(mode)
                }
            }, cornerRadius: 9, load: { done in
                actions.loadModes { rows in
                    guard let rows, !rows.isEmpty else { done(nil); return }
                    done(rows.map { row in
                        let current = state?.modeLabel.map { $0.caseInsensitiveCompare(row.label) == .orderedSame }
                            ?? (row.family != nil && state?.mode == row.family)
                        return NotchMenuItem(title: row.family?.help(text) ?? row.label, checked: current,
                                             symbol: row.family?.symbolName ?? "arrow.triangle.branch",
                                             enabled: !row.disabled) { actions.chooseRow(row) }
                    })
                }
            }) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 22, height: 28)
                    .contentShape(Rectangle())
            }
            .help(text.nextOptions)
        }
    }
}

/// One rounded group of buttons with hairlines between them, as zig~zag
/// groups its player's buttons.
private struct NotchZigZagGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) { content() }
            .frame(height: 28)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(.white.opacity(0.06), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct NotchZigZagGroupDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 14)
    }
}

/// A button of the group: a glyph, and for » the mode it follows.
private struct NotchZigZagSegment: View {
    let symbol: String
    var image: NSImage?
    let title: String
    var label: String?
    var emphasized = false
    /// A toggle that is on (a site's like or repeat): drawn lit.
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Group {
                    if let image {
                        // Pixel art: kept sharp.
                        Image(nsImage: image)
                            .renderingMode(.template)
                            .resizable()
                            .interpolation(.none)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: emphasized ? .semibold : .medium))
                    }
                }
                .foregroundStyle(selected ? Color.accentColor : .white.opacity(emphasized ? 0.95 : 0.7))
                if let label {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, label == nil ? 0 : 9)
            .frame(minWidth: 34, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchButtonStyle(cornerRadius: 0, lifts: false))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// zig~zag's map, cropped to the panel. The pointer shows the release under
/// it, as zig~zag's own map does, and a click sails there. A drag pans and
/// the wheel or a pinch zooms, on the picture at once; past its edge,
/// zig~zag's own map moves. zig~zag's sailboat marks the playing tile.
private struct NotchZigZagMapPanel: View {
    let model: NotchZigZagRow.Model
    let text: NotchZigZagStrings
    let actions: NotchZigZagRow.Actions
    @State private var pointer: CGPoint?
    @State private var dragLast: CGPoint?
    @State private var pinchLast: CGFloat?
    @State private var ripple: (point: CGPoint, id: Int)?
    @State private var rippleGrown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    /// Where a point of the map's world falls on the panel, the view's pan
    /// and zoom applied, the drag zig~zag has not followed yet, and the zoom
    /// it has not drawn yet.
    private func at(_ world: CGPoint, in size: CGSize, center: CGPoint? = nil) -> CGPoint {
        let view = model.mapView
        let center = center ?? view.center
        let x = (world.x - center.x - model.mapShift.width) * view.zoom + 0.5
        let y = (world.y - center.y - model.mapShift.height) * view.zoom + 0.5
        let shown = model.mapPreview.shown(CGPoint(x: x, y: y))
        return CGPoint(x: shown.x * size.width, y: shown.y * size.height)
    }

    /// An image of part of the world (all of it, or a close-up), in place.
    private func placed(_ image: NSImage, covering region: CGRect, in size: CGSize, center: CGPoint? = nil) -> some View {
        let origin = at(region.origin, in: size, center: center)
        let scale = model.mapView.zoom * model.mapPreview.scale
        let width = region.width * scale * size.width, height = region.height * scale * size.height
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: height)
            .position(x: origin.x + width / 2, y: origin.y + height / 2)
            .allowsHitTesting(false)
    }

    /// zig~zag's sailboat over the playing tile, drawn by the app so cached
    /// pictures stay right when the track changes.
    private var boatMarker: some View {
        ZStack {
            Circle().fill(.black.opacity(0.55)).frame(width: 26, height: 26)
            if let icon = model.shuffleIcon {
                // Trimmed to what it draws, so its middle is the marker's.
                Image(nsImage: icon).renderingMode(.template).resizable().interpolation(.none)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "sailboat.fill").font(.system(size: 12, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 3)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .bottomLeading) {
                Color.black
                if let image = model.mapImage {
                    // A voyage moves the camera and the boat every frame.
                    TimelineView(.animation(paused: model.mapVoyage == nil)) { context in
                        let voyage = model.mapVoyage
                        let camera = voyage?.cameraPoint(at: context.date)
                        ZStack {
                            placed(image, covering: CGRect(x: 0, y: 0, width: 1, height: 1), in: size, center: camera)
                            if voyage == nil, let detail = model.mapDetail, model.mapShift == .zero {
                                placed(detail.image, covering: detail.region, in: size)
                            }
                            if let voyage {
                                // The tile it sails to, and the boat on its way.
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                                    .frame(width: 22, height: 22)
                                    .position(at(voyage.target, in: size, center: camera))
                                boatMarker.position(at(voyage.boatPoint(at: context.date), in: size, center: camera))
                            } else if let boat = model.mapBoat {
                                boatMarker.position(at(boat, in: size))
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .allowsHitTesting(false)
                    }

                } else {
                    VStack(spacing: 6) {
                        if !model.mapFailed { ProgressView().controlSize(.small) }
                        Text(model.mapFailed ? text.mapUnavailable : text.mapLoading)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: size.width, height: size.height)
                }
                if let pointer {
                    Circle()
                        .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                        .background(Circle().fill(.white.opacity(0.12)))
                        .frame(width: 20, height: 20)
                        .position(pointer)
                        .allowsHitTesting(false)
                }
                if let ripple {
                    Circle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: 20, height: 20)
                        .scaleEffect(rippleGrown ? 2.6 : 0.6)
                        .opacity(rippleGrown ? 0 : 1)
                        .position(ripple.point)
                        .allowsHitTesting(false)
                        .id(ripple.id)
                }
                caption(model.mapHoverLabel ?? (model.mapImage == nil ? nil : text.mapHint),
                        strong: model.mapHoverLabel != nil)
                    .padding(8)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 1) }
            .contentShape(shape)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    pointer = location
                    actions.hoverMap(ZigZagSupport.MapPoint(location: location, in: size))
                case .ended:
                    pointer = nil
                    actions.leaveMap()
                }
            }
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    let last = dragLast ?? value.startLocation
                    dragLast = value.location
                    pointer = nil
                    actions.panMap(CGSize(width: (value.location.x - last.x) / max(size.width, 1),
                                          height: (value.location.y - last.y) / max(size.height, 1)))
                }
                .onEnded { _ in
                    dragLast = nil
                    actions.endPan(Double(size.width / max(size.height, 1)))
                })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                actions.clickMap(ZigZagSupport.MapPoint(location: value.location, in: size))
                showRipple(at: value.location)
            })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let factor = value.magnification / (pinchLast ?? 1)
                    pinchLast = value.magnification
                    let point = CGPoint(x: value.startLocation.x / max(size.width, 1), y: value.startLocation.y / max(size.height, 1))
                    actions.zoomMap(factor, point, Double(size.width / max(size.height, 1)),
                                    Double(-(factor - 1) * 100), true)
                }
                .onEnded { _ in pinchLast = nil })
            .background(NotchMapWheel { deltaY, location in
                let point = CGPoint(x: location.x / max(size.width, 1), y: location.y / max(size.height, 1))
                // `deltaY` is a browser wheel event's: above 0 zooms out.
                actions.zoomMap(exp(-deltaY * 0.01), point, Double(size.width / max(size.height, 1)), deltaY, false)
            })
            .onAppear {
                actions.mapResized(size)
                actions.mapVisible(true)
            }
            .onDisappear { actions.mapVisible(false) }
            .onChange(of: size) { actions.mapResized(size) }
            .accessibilityElement()
            .accessibilityLabel(text.map)
            .accessibilityHint(text.mapHint)
            .accessibilityAddTraits(.isButton)
        }
    }

    @ViewBuilder
    private func caption(_ line: String?, strong: Bool) -> some View {
        if let line {
            HStack(spacing: 5) {
                Image(systemName: strong ? "music.note" : "cursorarrow.click")
                    .font(.system(size: 9, weight: .semibold))
                Text(line)
                    .font(.system(size: 11, weight: strong ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(.white.opacity(strong ? 0.95 : 0.7))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: line)
        }
    }

    private func showRipple(at point: CGPoint) {
        guard !reduceMotion else { return }
        rippleGrown = false
        ripple = (point, (ripple?.id ?? 0) + 1)
        withAnimation(.easeOut(duration: 0.55)) { rippleGrown = true }
    }
}

/// Shown instead while zig~zag plays in a Firefox-family browser that has no
/// companion add-on: covers and zig~zag's controls need it.
struct NotchZigZagAddonHint: View {
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        let text = FeatureStrings.notchZigZag(l10n.language)
        HStack(spacing: 8) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(text.addonMissing)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(text.getAddon) { ZigZagBridge.shared.showAddon() }
                .buttonStyle(NotchButtonStyle(cornerRadius: 7))
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .frame(height: NotchLayout.zigZagRowHeight)
        .padding(.horizontal, 6)
    }
}

/// The wheel over the map panel, as zoom: a view behind the panel that hears
/// scroll events over it (SwiftUI has no wheel gesture on macOS 14).
private struct NotchMapWheel: NSViewRepresentable {
    let onWheel: (Double, CGPoint) -> Void

    final class WheelView: NSView {
        var onWheel: ((Double, CGPoint) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local) else { return event }
                let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
                guard delta != 0 else { return nil }
                // Top-left origin, as SwiftUI places things.
                self.onWheel?(-Double(delta), CGPoint(x: local.x, y: self.isFlipped ? local.y : self.bounds.height - local.y))
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> WheelView {
        let view = WheelView()
        view.onWheel = onWheel
        return view
    }

    func updateNSView(_ view: WheelView, context: Context) { view.onWheel = onWheel }
}
