// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// Optional, off by default: the play/pause key follows the browser tab that
/// really plays. The browser hands macOS one player, sometimes the video
/// touched last rather than what you hear, and the key then plays that one.
/// While the browser holds Now Playing and the add-on lists its tabs, the key
/// pauses what plays, or plays the tab that played last; the key is then not
/// passed on. In every other case it goes to macOS untouched. Needs
/// Accessibility, as any app that reads media keys does.
final class ZigZagPlayKey {
    static let shared = ZigZagPlayKey()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The key press this class handled, so its release is kept too.
    private var swallowing = false

    private init() {}

    func syncWithPreferences() {
        if ZigZagSupport.playKeyFollowsTabs(), AXIsProcessTrusted() { install() } else { remove() }
    }

    private func install() {
        guard tap == nil else { return }
        let systemDefined = CGEventType(rawValue: MusicLaunchSupport.systemDefinedEventTypeRawValue)!
        // Served by Vorssaint's tap thread, so a busy main thread never holds
        // up the keyboard: a key the handler does not answer in time goes on
        // to macOS untouched.
        guard let tap = MainHandledTap.create(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: CGEventMask(1 << systemDefined.rawValue),
                                              callback: { _, type, event, _ in
                                                  ZigZagPlayKey.shared.handle(type: type, event: event)
                                              }, userInfo: nil) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            MainHandledTap.retire(tap, source: nil)
            return
        }
        self.tap = tap
        self.source = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func remove() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        MainHandledTap.retire(tap, source: source)
        self.tap = nil
        source = nil
        swallowing = false
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Switched off, or (from Vorssaint's tap thread) events missed
            // while the main thread was busy: a release may have gone by, so
            // the next one is not kept back for a press it never saw.
            swallowing = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == MusicLaunchSupport.systemDefinedEventTypeRawValue,
              let nsEvent = NSEvent(cgEvent: event) else { return Unmanaged.passUnretained(event) }
        let key = ZigZagSupport.playKey(subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1)
        guard key.isPlay else { return Unmanaged.passUnretained(event) }
        if !key.down {
            // The release of a press handled here stays here too.
            defer { swallowing = false }
            return swallowing ? nil : Unmanaged.passUnretained(event)
        }
        let actions = ZigZagBridge.shared.playKeyActions()
        guard !actions.isEmpty else { swallowing = false; return Unmanaged.passUnretained(event) }
        swallowing = true
        DispatchQueue.main.async {
            for (tab, action) in actions { ZigZagBridge.shared.tab(tab, action) }
        }
        return nil
    }
}
