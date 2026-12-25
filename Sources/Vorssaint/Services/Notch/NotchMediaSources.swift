// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Everything playing, as one list, and which of it the island follows.
///
/// macOS's Now Playing names one app at a time, and for a browser one tab,
/// often not the one playing. The add-on lists every tab, so each tab is a
/// source of its own beside the app macOS reports (`system`). The island
/// follows the source that started playing last; a source the person picks
/// holds until it goes away, or until another starts while it is paused.
struct NotchMediaSources {
    enum Key: Hashable {
        case system
        case tab(Int)
    }

    struct Candidate: Equatable {
        let key: Key
        let playing: Bool
    }

    private(set) var pinned: Key?
    private var pinnedAt = Date.distantPast
    private var startedAt: [Key: Date] = [:]
    private var playedAt: [Key: Date] = [:]
    private var wasPlaying: Set<Key> = []
    private var last: Key?

    /// A source listed under another key (a browser tab the add-on now
    /// names by another id) keeps its place: when it started, whether it
    /// was pinned or followed.
    mutating func rename(_ old: Key, to new: Key) {
        guard old != new else { return }
        if pinned == old { pinned = new }
        if last == old { last = new }
        if let date = startedAt.removeValue(forKey: old) { startedAt[new] = date }
        if let date = playedAt.removeValue(forKey: old) { playedAt[new] = date }
        if wasPlaying.remove(old) != nil { wasPlaying.insert(new) }
    }

    mutating func pin(_ key: Key?, now: Date = Date()) {
        pinned = key
        pinnedAt = now
    }

    /// The source to follow among `candidates`, read in order (macOS's own
    /// first); nil when there is none.
    mutating func current(_ candidates: [Candidate], now: Date = Date()) -> Key? {
        let key = pick(candidates, now: now)
        last = key
        return key
    }

    private mutating func pick(_ candidates: [Candidate], now: Date) -> Key? {
        let keys = Set(candidates.map(\.key))
        for candidate in candidates where candidate.playing {
            if !wasPlaying.contains(candidate.key) { startedAt[candidate.key] = now }
            playedAt[candidate.key] = now
        }
        wasPlaying = Set(candidates.filter(\.playing).map(\.key))
        startedAt = startedAt.filter { keys.contains($0.key) }
        playedAt = playedAt.filter { keys.contains($0.key) }
        if let pinned {
            let pinnedPlays = candidates.contains { $0.key == pinned && $0.playing }
            let newer = candidates.contains { $0.key != pinned && $0.playing && (startedAt[$0.key] ?? .distantPast) > pinnedAt }
            if !keys.contains(pinned) || (!pinnedPlays && newer) { self.pinned = nil }
        }
        if let pinned { return pinned }
        let order = Dictionary(uniqueKeysWithValues: candidates.enumerated().map { ($1.key, $0) })
        // Later first; at the same moment, the earlier in the list.
        let later = { (dates: [Key: Date], a: Candidate, b: Candidate) -> Bool in
            let first = dates[a.key] ?? .distantPast, second = dates[b.key] ?? .distantPast
            return first != second ? first < second : order[a.key, default: 0] > order[b.key, default: 0]
        }
        if let playing = candidates.filter(\.playing).max(by: { later(startedAt, $0, $1) }) { return playing.key }
        // Everything paused: the one followed stays.
        if let last, keys.contains(last) { return last }
        if let heard = candidates.filter({ playedAt[$0.key] != nil }).max(by: { later(playedAt, $0, $1) }) { return heard.key }
        return candidates.first?.key
    }
}
