// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation

/// The zig~zag companion's decisions and wire format: what the add-on reports,
/// what the island sends back, and the framing between browser, helper and app.
enum NotchZigZagTests {
    static func run(_ suite: TestSuite) {
        suite.run("zig~zag state") { stateChecks(suite) }
        suite.run("zig~zag commands") { commandChecks(suite) }
        suite.run("zig~zag map") { mapChecks(suite) }
        suite.run("zig~zag tabs") { tabChecks(suite) }
        suite.run("zig~zag visibility") { visibilityChecks(suite) }
        suite.run("zig~zag framing") { framingChecks(suite) }
        suite.run("zig~zag manifest") { manifestChecks(suite) }
        suite.run("zig~zag strings") { stringChecks(suite) }
        suite.run("Now Playing sources") { mediaSources(suite) }
        suite.run("zig~zag preferences") { preferenceChecks(suite) }
        suite.run("zig~zag recorded session") { recordedSessionChecks(suite) }
    }

    private static func stateChecks(_ suite: TestSuite) {
        let report: [String: Any] = [
            "title": "  Song  ", "artist": "Artist", "album": "",
            "artwork": "https://i.discogs.com/large.jpg",
            "playing": true, "canGoBack": true, "canGoNext": true, "hasPlayer": true,
            "mode": ["id": "gems-shuffle", "family": "surprise", "label": "surprise me"],
        ]
        let state = ZigZagSupport.State.decode(report)
        suite.expect(state?.title == "Song", "the title is trimmed")
        suite.expect(state?.album == nil, "an empty album is no album")
        suite.expect(state?.artwork?.host == "i.discogs.com", "an https cover is kept")
        suite.expect(state?.mode == .surprise, "the mode comes from its family")
        suite.expect(state?.playing == true && state?.hasPlayer == true, "flags are read")

        var insecure = report
        insecure["artwork"] = "http://example.com/a.jpg"
        suite.expect(ZigZagSupport.State.decode(insecure)?.artwork == nil, "a cover not on https is dropped")

        var byLabel = report
        byLabel["mode"] = ["label": "Loop"]
        suite.expect(ZigZagSupport.State.decode(byLabel)?.mode == .loop, "a label alone names the mode")
        byLabel["mode"] = ["label": "Some Release Title"]
        let release = ZigZagSupport.State.decode(byLabel)
        suite.expect(release?.mode == nil && release?.modeLabel == "Some Release Title",
                     "a release name is shown but names no mode")

        var long = report
        long["title"] = String(repeating: "x", count: 5_000)
        suite.expect(ZigZagSupport.State.decode(long)?.title?.count == 512, "a title is capped")

        siteControlChecks(suite, report: report)

        suite.expect(ZigZagSupport.State.decode("nope") == nil, "a non-object is no state")
        let empty = ZigZagSupport.State.decode([String: Any]())
        suite.expect(empty?.hasPlayer == false && empty?.playing == false, "missing flags are false")
        suite.expect(empty?.canShuffle == false && empty?.hasModes == false && empty?.hasMap == false,
                     "no random, modes or map unless the add-on says so")
        suite.expect(state?.hasModes == true, "an older add-on's mode family means zig~zag has modes")
        var signedOut = report
        signedOut["mode"] = ["label": "shuffle"]
        signedOut["hasModes"] = false
        signedOut["canShuffle"] = true
        signedOut["hasMap"] = true
        let shuffle = ZigZagSupport.State.decode(signedOut)
        suite.expect(shuffle?.hasModes == false && shuffle?.canShuffle == true && shuffle?.hasMap == true,
                     "signed out: random and the map, no modes")
    }

    /// An icon is cut to what it draws, whichever margin is wider.
    private static func trimChecks(_ suite: TestSuite) {
        func icon(inkTop: Int, inkHeight: Int) -> NSImage {
            let size = 20
            let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            // Drawing space counts from the bottom; `inkTop` from the top.
            context.fill(CGRect(x: 6, y: size - inkTop - inkHeight, width: 8, height: inkHeight))
            return NSImage(cgImage: context.makeImage()!, size: NSSize(width: size, height: size))
        }
        func inked(_ image: NSImage) -> (ink: Int, all: Int) {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let c = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return (0, 0) }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let p = c.data!.bindMemory(to: UInt8.self, capacity: cg.width * cg.height * 4)
            return ((0..<(cg.width * cg.height)).filter { p[$0 * 4 + 3] > 8 }.count, cg.width * cg.height)
        }
        for (top, height, name) in [(1, 4, "near the top"), (14, 4, "near the bottom"), (5, 9, "off the middle")] {
            let cut = ZigZagSupport.trimmed(icon(inkTop: top, inkHeight: height))
            let counted = inked(cut)
            suite.expect(counted.ink == 8 * height && counted.all == 8 * height,
                         "an icon \(name) is cut to exactly what it draws (\(counted.ink) of \(counted.all))")
        }
    }

    /// Zooming out past the picture: nothing a quick scroll asks for is lost.
    private static func wheelChecks(_ suite: TestSuite) {
        typealias Queue = ZigZagSupport.WheelQueue
        let at = ZigZagSupport.MapPoint(x: 0.5, y: 0.5, aspect: 1)
        var queue = Queue()
        suite.expect(queue.add(.init(point: at, deltaY: 40, pinch: false))?.deltaY == 40, "the first step goes at once")
        suite.expect(queue.add(.init(point: at, deltaY: 30, pinch: false)) == nil
                     && queue.add(.init(point: at, deltaY: 30, pinch: false)) == nil, "later ones wait while it is on its way")
        suite.expect(queue.finished()?.deltaY == 60, "what waited is sent as one step, summed")
        suite.expect(queue.inFlight, "and is on its way in turn")
        suite.expect(queue.finished() == nil && !queue.inFlight, "nothing left: the queue is idle")
        _ = queue.add(.init(point: at, deltaY: 400, pinch: false))
        for _ in 0..<5 { _ = queue.add(.init(point: at, deltaY: 400, pinch: false)) }
        suite.expect(queue.finished()?.deltaY == Queue.maximumDelta, "a sum never passes what the page takes")
        _ = queue.finished()
        _ = queue.add(.init(point: at, deltaY: 10, pinch: false))
        _ = queue.add(.init(point: at, deltaY: 10, pinch: false))
        _ = queue.add(.init(point: at, deltaY: -10, pinch: false))
        suite.expect(queue.finished() == nil && !queue.inFlight, "a scroll that cancels out sends nothing more")
        _ = queue.add(.init(point: at, deltaY: 10, pinch: false))
        _ = queue.add(.init(point: at, deltaY: 10, pinch: false))
        _ = queue.add(.init(point: at, deltaY: 5, pinch: true))
        suite.expect(queue.finished() == .init(point: at, deltaY: 15, pinch: true), "a pinch adds to a waiting wheel step")
        suite.expect(ZigZagSupport.wheelDelta(from: 1, to: 2) == -100 * log(2.0), "a zoom in by 2 is −100·ln 2")
        suite.expect(abs(ZigZagSupport.wheelDelta(from: 2, to: 1) - 100 * log(2.0)) < 1e-9, "and back out is its opposite")
        suite.expect(ZigZagSupport.wheelDelta(from: 2.5, to: 2.5) == 0 && ZigZagSupport.wheelDelta(from: 0, to: 1) == 0,
                     "a preview at its limit, or a broken scale, sends nothing")
        // Steps in these units add up to the whole zoom the preview took.
        let steps = [1.1, 1.25, 0.9].map { CGFloat($0) }
        var scale: CGFloat = 1, sum = 0.0
        for factor in steps { sum += ZigZagSupport.wheelDelta(from: scale, to: scale * factor); scale *= factor }
        suite.expect(abs(exp(-sum / 100) - Double(scale)) < 1e-9, "summed steps zoom zig~zag as far as the preview went")
        queue.reset()
        suite.expect(!queue.inFlight && queue.pending == nil, "closing the map clears it")
        suite.expect(queue.add(.init(point: at, deltaY: .nan, pinch: false)) == nil, "a broken delta is ignored")

        // The map closed and opened again while a step was on its way: the
        // late answer finishes nothing sent since.
        var reopened = Queue()
        _ = reopened.add(.init(point: at, deltaY: 40, pinch: false))
        let before = reopened.generation
        reopened.reset()
        _ = reopened.add(.init(point: at, deltaY: 20, pinch: false))
        _ = reopened.add(.init(point: at, deltaY: 20, pinch: false))
        suite.expect(reopened.finished(generation: before) == nil && reopened.inFlight && reopened.pending?.deltaY == 20,
                     "an answer from before the reset is ignored")
        suite.expect(reopened.finished(generation: reopened.generation)?.deltaY == 20, "the current answer moves on")
        // A step whose answer never comes: the request's own timeout
        // answers nil, which finishes it like any answer.
        suite.expect(reopened.finished(generation: reopened.generation) == nil && !reopened.inFlight,
                     "a timed-out step leaves the queue idle, never stuck")
    }

    /// Site controls: any site's extra buttons in one shape, with an older
    /// add-on's random still understood.
    private static func siteControlChecks(_ suite: TestSuite, report: [String: Any]) {
        let icon = "data:image/png;base64,iVBORw0KGgo="
        var legacy = report
        legacy["canShuffle"] = true
        legacy["shuffleIcon"] = icon
        let old = ZigZagSupport.State.decode(legacy)
        suite.expect(old?.actions.map(\.id) == ["random"] && old?.actions.first?.icon == icon && old?.hasSiteControls == false,
                     "an older add-on's shuffle becomes the random button")
        suite.expect(ZigZagSupport.State.decode(report)?.actions.isEmpty == true, "no shuffle, no random")

        var modern = report
        modern["canShuffle"] = false
        modern["hasMap"] = false
        modern["controls"] = [
            "version": 1, "back": true, "modes": false, "map": true,
            "actions": [
                ["id": "random", "label": "Explore", "symbol": "sailboat", "icon": icon],
                ["id": "like", "label": "  Like  ", "symbol": "heart", "active": true],
                ["id": "like", "label": "Twice"],
                ["id": "Bad ID", "label": "x"],
                ["id": "repeat", "symbol": "no.such.symbol.here", "icon": "javascript:alert(1)"],
            ] as [[String: Any]],
        ] as [String: Any]
        let state = ZigZagSupport.State.decode(modern)
        suite.expect(state?.hasSiteControls == true, "controls mean the add-on knows the action command")
        suite.expect(state?.actions.map(\.id) == ["random", "like", "repeat"], "valid ids, each once, in the site's order")
        suite.expect(state?.actions[1].label == "Like" && state?.actions[1].active == true, "labels trimmed, toggles kept")
        suite.expect(state?.actions[2].label == "repeat" && state?.actions[2].symbol == nil && state?.actions[2].icon == nil,
                     "a missing label is the id; unknown symbols and non-PNG icons are dropped")
        suite.expect(state?.canShuffle == true && state?.hasMap == true && state?.hasModes == false,
                     "controls win over the older flags")
        var many = report
        many["controls"] = ["actions": (0..<10).map { ["id": "b\($0)"] }]
        suite.expect(ZigZagSupport.State.decode(many)?.actions.count == ZigZagSupport.SiteAction.maximumCount,
                     "at most six extra buttons")
        let press = ZigZagSupport.Command.action("like").message(id: UUID())
        suite.expect(press["action"] as? String == "action" && press["button"] as? String == "like",
                     "an extra button is pressed by its id")
    }

    private static func commandChecks(_ suite: TestSuite) {
        let id = UUID()
        let next = ZigZagSupport.Command.next.message(id: id)
        suite.expect(next["type"] as? String == "command" && next["action"] as? String == "next"
                     && next["id"] as? String == id.uuidString, "next is a command with its id")
        suite.expect(ZigZagSupport.Command.back.message(id: id)["action"] as? String == "back", "back is «")
        suite.expect(ZigZagSupport.Command.focus.message(id: id)["type"] as? String == "focus", "focus asks the browser")
        suite.expect(ZigZagSupport.Command.shuffle.message(id: id)["action"] as? String == "shuffle", "random is shuffle")
        let mode = ZigZagSupport.Command.mode(.community, play: true).message(id: id)
        suite.expect(mode["mode"] as? String == "community" && mode["play"] as? Bool == true,
                     "a mode carries its family and whether to play")
        suite.expect(ZigZagBridgeProtocol.line(mode) != nil, "every command fits a line")
        suite.expect(ZigZagSupport.Mode.allCases.map(\.rawValue) == ["navigate", "community", "surprise", "release", "loop"],
                     "the island's modes match the add-on's families")
        suite.expect(ZigZagSupport.mode(forLabel: "SURPRISE ME") == .surprise, "labels match without case")
    }

    private static func visibilityChecks(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_000)
        var state = ZigZagSupport.State.decode(["hasPlayer": true, "playing": false, "title": "Café"])!
        func shows(_ state: ZigZagSupport.State?, age: TimeInterval = 1,
                   bundle: String? = "app.zen-browser.zen", title: String? = "cafe") -> Bool {
            ZigZagSupport.showsControls(state: state, receivedAt: now.addingTimeInterval(-age), now: now,
                                        playbackBundle: bundle, playbackTitle: title)
        }
        suite.expect(shows(state), "a paused zig~zag track matching Now Playing shows the controls")
        suite.expect(!shows(state, title: "Other"), "another paused song hides them")
        suite.expect(!shows(state, bundle: "com.spotify.client"), "a song outside a Firefox browser hides them")
        suite.expect(!shows(state, age: ZigZagSupport.freshness + 1), "a stale report hides them")
        suite.expect(!shows(nil), "no report, no controls")
        state.playing = true
        suite.expect(shows(state, title: "Other"), "zig~zag playing shows them whatever the title")
        state.hasPlayer = false
        suite.expect(!shows(state), "a zig~zag tab without a player hides them")

        let zig = URL(string: "https://zig-zag.fm/release/1")!
        suite.expect(ZigZagSupport.isZigZag(zig), "zig-zag.fm is zig~zag")
        suite.expect(!ZigZagSupport.isZigZag(URL(string: "https://zig-zag.fm.example.com/")!), "a lookalike host is not")
        suite.expect(!ZigZagSupport.isZigZag(URL(string: "http://zig-zag.fm/")!), "plain http is not")
        suite.expect(ZigZagSupport.needsAddon(addonSeen: false, playbackBundle: "app.zen-browser.zen", sessionTabs: [zig]),
                     "a zig~zag tab without the add-on asks for it")
        suite.expect(!ZigZagSupport.needsAddon(addonSeen: true, playbackBundle: "app.zen-browser.zen", sessionTabs: [zig]),
                     "once the add-on answered, no hint")
        suite.expect(!ZigZagSupport.needsAddon(addonSeen: false, playbackBundle: "app.zen-browser.zen", sessionTabs: []),
                     "no zig~zag tab, no hint")
    }

    /// The app's socket ends do not block: a full buffer must be waited
    /// out, never left with half a line.
    private static func socketWriteChecks(_ suite: TestSuite) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { suite.expect(false, "a socket pair opens"); return }
        defer { close(pair[0]); close(pair[1]) }
        _ = fcntl(pair[0], F_SETFL, fcntl(pair[0], F_GETFL) | O_NONBLOCK)
        let payload = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0) })
        // Nobody reads: the buffer fills and the write gives up in time.
        let started = Date()
        suite.expect(!ZigZagBridgeProtocol.writeAll(payload, to: pair[0], waitingUpTo: 0.2), "a peer that never reads fails")
        suite.expect(Date().timeIntervalSince(started) < 2, "and within the wait")
        var drain = [UInt8](repeating: 0, count: 65_536)
        _ = fcntl(pair[1], F_SETFL, fcntl(pair[1], F_GETFL) | O_NONBLOCK)
        while read(pair[1], &drain, drain.count) > 0 {}
        _ = fcntl(pair[1], F_SETFL, fcntl(pair[1], F_GETFL) & ~O_NONBLOCK)
        // A slow reader gets every byte, in order.
        let reader = pair[1]
        var received = Data()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while received.count < payload.count {
                let count = read(reader, &buffer, buffer.count)
                guard count > 0 else { break }
                received.append(contentsOf: buffer[0..<count])
                usleep(200)
            }
            done.signal()
        }
        suite.expect(ZigZagBridgeProtocol.writeAll(payload, to: pair[0], waitingUpTo: 10), "a slow reader takes the whole line")
        _ = done.wait(timeout: .now() + 10)
        suite.expect(received == payload, "nothing cut or reordered")
    }

    private static func framingChecks(_ suite: TestSuite) {
        socketWriteChecks(suite)
        let json = Data(#"{"type":"hello"}"#.utf8)
        let frame = ZigZagBridgeProtocol.nativeFrame(json)
        suite.expect(frame.count == json.count + 4 && frame.first == UInt8(json.count), "the length leads, little-endian")

        var deframer = ZigZagBridgeProtocol.NativeDeframer()
        var stream = frame + frame
        var got: [Data] = []
        while !stream.isEmpty {
            got += deframer.append(Data(stream.prefix(3)))
            stream = Data(stream.dropFirst(3))
        }
        suite.expect(got == [json, json], "messages survive any split")

        var oversized = ZigZagBridgeProtocol.NativeDeframer()
        let big = Data(repeating: 0x20, count: ZigZagBridgeProtocol.maximumMessageBytes + 1)
        let afterBig = oversized.append(ZigZagBridgeProtocol.nativeFrame(big) + frame)
        suite.expect(afterBig == [json], "an oversized message is skipped and the next still arrives")

        var lines = ZigZagBridgeProtocol.LineFramer()
        suite.expect(lines.append(Data("a\nb".utf8)) == [Data("a".utf8)], "a line ends at its newline")
        suite.expect(lines.append(Data("c\n\n".utf8)) == [Data("bc".utf8)], "a line spans reads; blank lines vanish")
        var longLines = ZigZagBridgeProtocol.LineFramer()
        let long = Data(repeating: 0x41, count: ZigZagBridgeProtocol.maximumMessageBytes + 10)
        suite.expect(longLines.append(long + Data("\nok\n".utf8)) == [Data("ok".utf8)],
                     "an overlong line is discarded through its newline only")

        let line = ZigZagBridgeProtocol.line(["type": "state", "n": 1])
        suite.expect(line?.last == 0x0A, "a line ends with a newline")
        suite.expect(ZigZagBridgeProtocol.object(Data(line!.dropLast()))?["type"] as? String == "state", "a line reads back")
        suite.expect(ZigZagBridgeProtocol.line(["big": String(repeating: "x", count: 70_000)]) == nil, "too large is no line")
    }

    private static func manifestChecks(_ suite: TestSuite) {
        let helper = "/Applications/Vorssaint.app/Contents/MacOS/VorssaintZigZagBridge"
        let data = ZigZagBridgeProtocol.manifest(helperPath: helper)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        suite.expect(object?["name"] as? String == ZigZagBridgeProtocol.nativeHostName, "the manifest names the host")
        suite.expect(object?["type"] as? String == "stdio", "the host speaks stdio")
        suite.expect(object?["allowed_extensions"] as? [String] == [ZigZagBridgeProtocol.extensionID],
                     "only the companion add-on may start the helper")
        suite.expect(ZigZagBridgeProtocol.helperPath(inManifest: data) == helper, "the helper path reads back")

        let home = URL(fileURLWithPath: "/Users/example")
        suite.expect(ZigZagBridgeProtocol.manifestURL(home: home).path
                     == "/Users/example/Library/Application Support/Mozilla/NativeMessagingHosts/nowplaying_relay_bridge.json",
                     "the manifest goes where Firefox and Zen look")
        suite.expect(ZigZagBridgeProtocol.socketPath(developer: true, directory: "/t")
                     != ZigZagBridgeProtocol.socketPath(developer: false, directory: "/t"),
                     "the Developer build and the release use their own sockets")
        let path = ZigZagBridgeProtocol.socketPath(developer: false)
        suite.expect(path.utf8.count < 104, "the socket path fits sun_path")

        // When the Now Playing Relay checkout sits next to this one, its id and
        // host name must match the app's.
        if let manifest = (try? Data(contentsOf: URL(fileURLWithPath: "../nowplaying-relay/src/manifest.json")))
            .flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
            let gecko = ((manifest["browser_specific_settings"] as? [String: Any])?["gecko"] as? [String: Any])
            suite.expect(gecko?["id"] as? String == ZigZagBridgeProtocol.extensionID, "the add-on's id is the allowed one")
            let background = (try? String(contentsOfFile: "../nowplaying-relay/src/background.js", encoding: .utf8)) ?? ""
            suite.expect(background.contains("'\(ZigZagBridgeProtocol.nativeHostName)'"),
                         "the add-on connects to the app's host name")
        }
    }

    private static func mapChecks(_ suite: TestSuite) {
        wheelChecks(suite)
        trimChecks(suite)
        let id = UUID()
        let map = ZigZagSupport.Command.map(aspect: 2.5, width: 800).message(id: id)
        suite.expect(map["action"] as? String == "map" && map["aspect"] as? Double == 2.5 && map["width"] as? Int == 800,
                     "a snapshot asks for the panel's crop and width")
        let close = ZigZagSupport.Command.map(aspect: 2, width: 600, region: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
                                               known: "abc").message(id: id)
        suite.expect(close["rx"] as? Double == 0.25 && close["rh"] as? Double == 0.25 && close["known"] as? String == "abc",
                     "a close-up names its region and the image the app has")
        let drag = ZigZagSupport.Command.mapDrag(.init(x: 0.4, y: 0.6, aspect: 2), phase: "move").message(id: id)
        let wheel = ZigZagSupport.Command.mapWheel(.init(x: 0.5, y: 0.5, aspect: 2), deltaY: -40, pinch: true).message(id: id)
        suite.expect(drag["action"] as? String == "mapDrag" && drag["phase"] as? String == "move" && drag["x"] as? Double == 0.4
                     && wheel["action"] as? String == "mapWheel" && wheel["deltaY"] as? Double == -40 && wheel["pinch"] as? Bool == true,
                     "drags and the wheel reach zig~zag's own map")

        let opened = ZigZagSupport.MapView()
        suite.expect(opened.zoom == 1 && opened.visible == CGRect(x: 0, y: 0, width: 1, height: 1),
                     "the panel opens on zig~zag's whole view: a closer look is zig~zag's own, sharp zoom")
        suite.expect(opened.panned(by: CGSize(width: 0.1, height: 0)).excess.width < 0,
                     "a drag there moves zig~zag's own map")
        var view = ZigZagSupport.MapView()
        view.zoom = 1.6
        let corner = view.world(CGPoint(x: 0, y: 0))
        suite.expect(abs(view.panel(corner).x) < 1e-9 && abs(view.panel(corner).y) < 1e-9, "panel and world points round-trip")
        let pan = view.panned(by: CGSize(width: -0.1, height: 0))
        suite.expect(pan.view.center.x > 0.5 && pan.excess == .zero, "dragging left shows more to the right, inside the world")
        let far = view.panned(by: CGSize(width: -5, height: 0))
        suite.expect(far.view.visible.maxX <= 1 + 1e-9 && far.excess.width > 0, "past the edge, the rest is left for zig~zag's map")
        // The wheel reaches zig~zag as the browser's own wheel event would:
        // the panel's delta is already browser-style, so it goes unchanged
        // (it once went inverted, and zig~zag zoomed in on a zoom out).
        let controls = (try? String(contentsOfFile: "Sources/Vorssaint/UI/Notch/NotchZigZagControls.swift", encoding: .utf8)) ?? ""
        suite.expect(controls.contains("onWheel?(-Double(delta)")
                     && controls.contains("actions.zoomMap(exp(-deltaY * 0.01), point, Double(size.width / max(size.height, 1)), deltaY, false)"),
                     "a wheel zoom out zooms zig~zag's map out (deltaY above 0)")
        suite.expect(controls.contains("Double(-(factor - 1) * 100), true)"), "a pinch together zooms out too (deltaY above 0)")
        var preview = ZigZagSupport.MapPreview()
        suite.expect(preview.isIdle && preview.shown(CGPoint(x: 0.3, y: 0.7)) == CGPoint(x: 0.3, y: 0.7),
                     "no zoom waiting: the picture as it is")
        preview.zoom(by: 2, at: CGPoint(x: 0.25, y: 0.5))
        preview.zoom(by: 1.5, at: CGPoint(x: 0.9, y: 0.9))
        suite.expect(preview.scale == ZigZagSupport.MapPreview.range.upperBound
                     && preview.anchor == CGPoint(x: 0.25, y: 0.5),
                     "a zoom shows at once, around where it started, within limits")
        suite.expect(preview.shown(CGPoint(x: 0.25, y: 0.5)) == CGPoint(x: 0.25, y: 0.5)
                     && abs(preview.shown(CGPoint(x: 0.35, y: 0.5)).x - 0.5) < 1e-9,
                     "the point under the pointer stays, the rest spreads")
        let tapped = CGPoint(x: 0.8, y: 0.1)
        suite.expect(abs(preview.shown(preview.underlying(tapped)).x - tapped.x) < 1e-9
                     && abs(preview.shown(preview.underlying(tapped)).y - tapped.y) < 1e-9,
                     "a voyage drawn on the previewed picture starts where the click was")
        var out = ZigZagSupport.MapPreview()
        out.zoom(by: 0.01, at: CGPoint(x: 0.5, y: 0.5))
        out.zoom(by: .nan, at: .zero)
        suite.expect(out.scale == ZigZagSupport.MapPreview.range.lowerBound, "zooming out shows too, and nonsense is ignored")
        let zoomIn = view.zoomed(by: 2, at: CGPoint(x: 0.25, y: 0.5))
        suite.expect(abs(zoomIn.view.zoom - 3.2) < 1e-9 && !zoomIn.widerThanWorld, "zooming in")
        let anchor = view.world(CGPoint(x: 0.25, y: 0.5))
        suite.expect(abs(zoomIn.view.world(CGPoint(x: 0.25, y: 0.5)).x - anchor.x) < 1e-9, "the point under the pointer stays")
        view.zoom = 1.1
        let wide = view.zoomed(by: 0.5, at: CGPoint(x: 0.5, y: 0.5))
        suite.expect(wide.view.zoom == 1 && wide.widerThanWorld, "wider than the world zooms zig~zag's own map out")
        suite.expect(view.zoomed(by: 100, at: CGPoint(x: 0.5, y: 0.5)).view.zoom == ZigZagSupport.MapView.maxZoom, "zoom has a limit")

        let unchanged = ZigZagSupport.mapSnapshot(inResult: ["map": ["unchanged": true, "hash": "h1", "boat": ["x": 0.5, "y": 0.45]]])
        suite.expect(unchanged?.unchanged == true && unchanged?.image == nil && unchanged?.boat == CGPoint(x: 0.5, y: 0.45),
                     "an unchanged map sends no picture, but still where the boat is")
        suite.expect(ZigZagSupport.mapSnapshot(inResult: ["map": ["hash": "h1"]]) == nil, "a changed map with no picture is no answer")

        let start0 = Date(timeIntervalSince1970: 1000)
        let voyage = ZigZagSupport.Voyage(camera: CGPoint(x: 0.5, y: 0.5), boat: nil, target: CGPoint(x: 0.8, y: 0.3), start: start0)
        suite.expect(voyage.duration >= 1.8 && voyage.duration <= 3.4, "a voyage is slow, longer the farther")
        let near = { (a: CGPoint, b: CGPoint) in abs(a.x - b.x) < 1e-6 && abs(a.y - b.y) < 1e-6 }
        suite.expect(near(voyage.cameraPoint(at: start0), CGPoint(x: 0.5, y: 0.5))
                     && near(voyage.cameraPoint(at: start0.addingTimeInterval(10)), CGPoint(x: 0.8, y: 0.3))
                     && voyage.isOver(at: start0.addingTimeInterval(voyage.duration + 0.01)),
                     "the camera sets off from the view and ends on the tile")
        let early = voyage.progress(at: start0.addingTimeInterval(voyage.duration * 0.1))
        let middle = voyage.progress(at: start0.addingTimeInterval(voyage.duration * 0.5))
        suite.expect(early < 0.02 && abs(middle - 0.5) < 1e-4, "slow to leave, halfway at half time")
        let quarter = ZigZagSupport.Voyage.point(from: .zero, to: CGPoint(x: 1, y: 0), at: 0.25)
        let threeQuarters = ZigZagSupport.Voyage.point(from: .zero, to: CGPoint(x: 1, y: 0), at: 0.75)
        suite.expect(quarter.y > 0.01 && threeQuarters.y < -0.01, "the path bends one way, then the other: an S")

        var cache = ZigZagSupport.MapCache<Int>(limit: 2, lifetime: 60)
        let start = Date()
        cache.store(1, for: "a", now: start); cache.store(2, for: "b", now: start)
        _ = cache.image(for: "a", now: start)
        cache.store(3, for: "c", now: start)
        suite.expect(cache.image(for: "b", now: start) == nil && cache.image(for: "a", now: start) == 1 && cache.count == 2,
                     "the cache drops what was used least recently")
        suite.expect(cache.image(for: "c", now: start.addingTimeInterval(61)) == nil, "cached pictures expire")
        suite.expect(ZigZagSupport.MapCache<Int>.key(hash: "h", region: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5))
                     == ZigZagSupport.MapCache<Int>.key(hash: "h", region: CGRect(x: 0.1004, y: 0.2, width: 0.5, height: 0.5)),
                     "nearly the same close-up shares an entry")

        let point = ZigZagSupport.MapPoint(location: CGPoint(x: 100, y: 45), in: CGSize(width: 400, height: 180))
        suite.expect(abs(point.x - 0.25) < 0.0001 && abs(point.y - 0.25) < 0.0001 && abs(point.aspect - 400.0 / 180) < 0.0001,
                     "a point is a fraction of the panel")
        let outside = ZigZagSupport.MapPoint(location: CGPoint(x: -20, y: 500), in: CGSize(width: 400, height: 180))
        suite.expect(outside.x == 0 && outside.y == 1, "a point stays inside the panel")
        let click = ZigZagSupport.Command.mapClick(point).message(id: id)
        suite.expect(click["action"] as? String == "mapClick" && click["x"] as? Double == point.x
                     && click["aspect"] as? Double == point.aspect, "a click carries its point")
        suite.expect(ZigZagSupport.Command.mapHover(point).message(id: id)["action"] as? String == "mapHover", "a hover")
        suite.expect(ZigZagSupport.Command.mapLeave.message(id: id)["action"] as? String == "mapLeave", "leaving the map")

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let answer: [String: Any] = ["ok": true, "map": ["image": "data:image/jpeg;base64," + jpeg.base64EncodedString(),
                                                         "width": 640, "height": 288]]
        suite.expect(ZigZagSupport.mapImage(inResult: answer) == jpeg, "a snapshot's JPEG is decoded")
        suite.expect(ZigZagSupport.mapImage(inResult: ["map": ["image": "https://example.com/a.jpg"]]) == nil,
                     "only a data URL is an image")
        suite.expect(ZigZagSupport.mapImage(inResult: ["map": ["image": "data:text/html;base64,PGI+"]]) == nil,
                     "only an image data URL is an image")
        suite.expect(ZigZagSupport.mapImage(inResult: ["ok": false]) == nil, "no map, no image")

        suite.expect(ZigZagSupport.mapHoverLabel(inResult: ["hover": ["title": " Album ", "artist": "Band"]]) == "Album · Band",
                     "the hovered release reads as one line")
        suite.expect(ZigZagSupport.mapHoverLabel(inResult: ["hover": ["title": "Album", "artist": ""]]) == "Album",
                     "a release without an artist")
        suite.expect(ZigZagSupport.mapHoverLabel(inResult: ["hover": NSNull()]) == nil, "nothing under the pointer")

        let closed = NotchLayout.zigZagHeight
        ZigZagSupport.mapShown = true
        let open = NotchLayout.zigZagHeight
        ZigZagSupport.mapShown = false
        suite.expect(closed == NotchLayout.zigZagRowHeight
                     && open == NotchLayout.zigZagRowHeight + NotchLayout.rowSpacing + ZigZagSupport.mapPanelHeight,
                     "the island grows by the map while it is open")
        suite.expect(NotchLayout.musicPlayerHeight(band: 0, showZigZag: true)
                     == NotchLayout.musicPlayerHeight(band: 0) + NotchLayout.rowSpacing + NotchLayout.zigZagRowHeight,
                     "the closed row adds only its own height")

        // The add-on's page script handles every action the app sends.
        if let page = try? String(contentsOfFile: "../nowplaying-relay/src/page.js", encoding: .utf8) {
            for action in ["shuffle", "map", "mapHover", "mapClick", "mapLeave"] {
                suite.expect(page.contains("case '\(action)'"), "the add-on handles \(action)")
            }
        }
    }

    private static func tabChecks(_ suite: TestSuite) {
        let list: [[String: Any]] = [
            ["id": 1, "site": "zig-zag.fm", "title": "Funkyland", "artist": "Bam Bam", "playing": false, "canPlay": true, "canGoNext": true,
             "artwork": "https://i.discogs.com/a.jpg", "icon": "http://zig-zag.fm/i.png", "zigZag": true],
            ["id": 2, "site": "youtube.com", "title": " Talk ", "artist": "", "playing": true, "canPlay": true, "hasVideo": true,
             "artwork": "javascript:alert(1)"],
            ["id": 3, "site": "zig-zag.fm", "title": "Other", "playing": false],
            ["site": "nobody.example", "title": "no id"],
        ]
        let tabs = ZigZagSupport.Tab.decodeList(list)
        suite.expect(tabs.map(\.id) == [1, 2, 3], "tabs without an id are dropped")
        suite.expect(tabs[1].title == "Talk" && tabs[1].artist == nil, "titles are trimmed and an empty artist is none")
        suite.expect(tabs[2].canPlay == false && tabs[2].canGoNext == false, "missing abilities are off")
        suite.expect(ZigZagSupport.Tab.decodeList("nope").isEmpty, "no list, no tabs")
        let many = (0..<40).map { ["id": $0, "site": "s\($0)"] as [String: Any] }
        suite.expect(ZigZagSupport.Tab.decodeList(many).count == 24, "the list is capped at what the add-on sends")
        // Ignoring a site: from a card (by tab), and back from Settings (by name).
        let ask = UUID()
        let ignore = ZigZagSupport.Command.tab(7, .ignore).message(id: ask)
        suite.expect(ignore["type"] as? String == "ignore" && ignore["tab"] as? Int == 7, "a card's Ignore names its tab")
        let back = ZigZagSupport.Command.unignore("example.com").message(id: ask)
        suite.expect(back["type"] as? String == "unignore" && back["host"] as? String == "example.com", "Stop ignoring names the site")
        suite.expect(ZigZagSupport.ignoredSites(["Example.com", "example.com", "bad host", "nodot", 5, "music.youtube.com"])
                     == ["example.com", "music.youtube.com"], "the ignored list keeps real host names, once each")
        suite.expect(ZigZagSupport.ignoredSites(nil).isEmpty && ZigZagSupport.ignoredSites(Array(repeating: "a.b", count: 3)) == ["a.b"],
                     "no list is an empty one")
        let sameSite = [["id": 1, "site": "a.com"], ["id": 2, "site": "a.com"], ["id": 3, "site": "b.com"]] as [[String: Any]]
        suite.expect(ZigZagSupport.oneTabPerSite(ZigZagSupport.Tab.decodeList(sameSite)).map(\.id) == [1, 3],
                     "a card's menu offers to ignore each site once")

        // Several browsers: one list, ids apart, commands back to their browser.
        let now = Date()
        let playingZigZag = ZigZagSupport.State.decode(["title": "Song", "playing": true, "hasPlayer": true])
        let pausedZigZag = ZigZagSupport.State.decode(["title": "Other", "playing": false, "hasPlayer": true])
        let main = ZigZagSupport.Tab.decodeList([["id": 5, "site": "youtube.com", "playing": true],
                                                 ["id": 1_000_009, "site": "x.com"],
                                                 ["id": 6, "site": "zig-zag.fm", "zigZag": true]])
        let appTabs = ZigZagSupport.Tab.decodeList([["id": 5, "site": "zig-zag.fm", "zigZag": true, "playing": true]])
        let one = ZigZagSupport.merge([.init(slot: 0, state: pausedZigZag, tabs: main, ignored: ["a.com"], receivedAt: now)], now: now)
        suite.expect(one.tabs == main && one.state == pausedZigZag && one.stateSlot == 0 && one.ignored == ["a.com"],
                     "one browser's list is merged as it is")
        let stale = ZigZagSupport.merge([.init(slot: 0, state: nil, tabs: main, ignored: [], receivedAt: now.addingTimeInterval(-60))], now: now)
        suite.expect(stale.tabs == main && stale.slots == [0], "one browser alone stays listed when quiet (it ages out as before)")
        let two = ZigZagSupport.merge([
            .init(slot: 0, state: pausedZigZag, tabs: main, ignored: ["a.com"], receivedAt: now.addingTimeInterval(-1)),
            .init(slot: 1, state: playingZigZag, tabs: appTabs, ignored: ["b.com", "a.com"], receivedAt: now.addingTimeInterval(-2)),
        ], now: now)
        suite.expect(two.tabs.map(\.id) == [5, 1_000_009, 6, 10_000_005], "two browsers' tab 5 are two cards")
        suite.expect(two.tabs.first { $0.id == 1_000_009 }?.browserTab == 9
                     && ZigZagSupport.merge([.init(slot: 1, state: nil, tabs: main, ignored: [], receivedAt: now)], now: now)
                        .tabs.first { $0.id == 11_000_009 }?.browserTab == 10_000_009,
                     "browser tabs move with their ids")
        suite.expect(two.stateSlot == 1 && two.state == playingZigZag, "zig~zag's row follows the browser playing it")
        suite.expect(two.tabs.filter(\.zigZag).map(\.id) == [10_000_005], "only that browser's zig~zag tab is zig~zag's card")
        suite.expect(two.ignored == ["a.com", "b.com"] && two.receivedAt == now.addingTimeInterval(-1),
                     "ignored sites are every browser's; the list is as fresh as its newest report")
        let quietApp = ZigZagSupport.merge([
            .init(slot: 0, state: pausedZigZag, tabs: main, ignored: [], receivedAt: now),
            .init(slot: 1, state: playingZigZag, tabs: appTabs, ignored: [], receivedAt: now.addingTimeInterval(-20)),
        ], now: now)
        suite.expect(quietApp.slots == [0] && quietApp.stateSlot == 0 && quietApp.tabs.count == 3,
                     "a browser gone quiet leaves the list while another reports")
        suite.expect(ZigZagSupport.merge([], now: now) == ZigZagSupport.MergedReports(), "no browser, no list")
        let manyTabs = (0..<20).map { ["id": $0, "site": "s\($0).com", "playing": $0 == 2] as [String: Any] }
        let crowded = ZigZagSupport.merge([
            .init(slot: 0, state: nil, tabs: ZigZagSupport.Tab.decodeList(manyTabs), ignored: [], receivedAt: now),
            .init(slot: 1, state: nil, tabs: ZigZagSupport.Tab.decodeList(manyTabs), ignored: [], receivedAt: now),
        ], now: now)
        suite.expect(crowded.tabs.count == ZigZagSupport.Tab.maximumTabs && crowded.tabs.contains { $0.id == 2 }
                     && crowded.tabs.contains { $0.id == 10_000_002 } && crowded.tabs.last?.id == 10_000_019,
                     "a merged list keeps the cap, playing tabs and the latest first")
        let routed = ZigZagSupport.Command.seek(10_000_005, position: 3).routed()
        suite.expect(routed.slot == 1 && routed.command == .seek(5, position: 3), "a tab's command goes to its browser, in its ids")
        suite.expect(ZigZagSupport.Command.tab(1_000_009, .toggle).routed().slot == 0
                     && ZigZagSupport.Command.thumb(20_000_001, width: 9).routed().command == .thumb(1, width: 9),
                     "the first browser keeps its ids")
        suite.expect(ZigZagSupport.Command.next.routed().slot == nil
                     && ZigZagSupport.Command.tab(ZigZagSupport.appCardID, .toggle).routed().slot == nil,
                     "zig~zag's own commands go to the browser it plays in")

        suite.expect(tabs[0].artwork?.absoluteString == "https://i.discogs.com/a.jpg" && tabs[0].icon == nil,
                     "a card's pictures are https addresses only")
        suite.expect(tabs[1].artwork == nil && tabs[1].hasVideo && !tabs[1].zigZag && tabs[0].zigZag,
                     "other schemes are dropped; video and zig~zag's tab are marked")
        suite.expect(!ZigZagSupport.showsCards(Array(tabs.prefix(1))) && ZigZagSupport.showsCards(tabs),
                     "one tab keeps the player; two turn it into cards")

        let id = UUID()
        let toggle = ZigZagSupport.Command.tab(2, .toggle).message(id: id)
        suite.expect(toggle["type"] as? String == "command" && toggle["action"] as? String == "toggle"
                     && toggle["tab"] as? Int == 2, "play/pause names its tab")
        suite.expect(ZigZagSupport.Command.tab(2, .next).message(id: id)["action"] as? String == "next", "skip names its tab")
        let focus = ZigZagSupport.Command.tab(3, .focus).message(id: id)
        suite.expect(focus["type"] as? String == "focus" && focus["tab"] as? Int == 3, "showing a tab names it")
        let thumb = ZigZagSupport.Command.thumb(2, width: 480).message(id: id)
        suite.expect(thumb["action"] as? String == "thumb" && thumb["tab"] as? Int == 2 && thumb["width"] as? Int == 480,
                     "a frame names its tab and width")
        let frame = "data:image/jpeg;base64," + Data([1, 2, 3]).base64EncodedString()
        suite.expect(ZigZagSupport.thumbImage(inResult: ["thumb": ["image": frame]]) == Data([1, 2, 3])
                     && ZigZagSupport.thumbImage(inResult: ["thumb": ["image": "https://x/y.jpg"]]) == nil,
                     "only a data URL frame is read")
        let icon = "data:image/png;base64," + Data([9]).base64EncodedString()
        suite.expect(ZigZagSupport.State.decode(["shuffleIcon": icon])?.shuffleIcon == icon
                     && ZigZagSupport.State.decode(["shuffleIcon": "https://x/sail.png"])?.shuffleIcon == nil
                     && ZigZagSupport.State.decode(["shuffleIcon": "data:image/png;base64," + String(repeating: "A", count: 20_000)])?.shuffleIcon == nil,
                     "zig~zag's random icon is a small PNG data URL")

        suite.expect(ZigZagSupport.coverTab(tabs: tabs, title: tabs[2].title)?.id == tabs[2].id,
                     "the cover opens the tab Now Playing names")
        var onePlaying = tabs.map { var t = $0; t.title = "x\(t.id)"; t.playing = false; return t }
        onePlaying[0].playing = true
        suite.expect(ZigZagSupport.coverTab(tabs: onePlaying, title: "other")?.id == onePlaying[0].id,
                     "else the one tab playing")
        onePlaying[1].playing = true
        suite.expect(ZigZagSupport.coverTab(tabs: onePlaying, title: nil) == nil
                     && ZigZagSupport.coverTab(tabs: [onePlaying[2]], title: nil)?.id == onePlaying[2].id,
                     "two playing and no name: no guess; a single tab is that tab")
        var timed = tabs[1]; timed.position = 30; timed.duration = 120
        suite.expect(ZigZagSupport.progress(of: timed, elapsed: 30) == 0.5, "a playing tab's bar moves on between reports")
        timed.playing = false
        suite.expect(ZigZagSupport.progress(of: timed, elapsed: 30) == 0.25, "a paused tab's bar stays")
        timed.playing = true
        suite.expect(ZigZagSupport.progress(of: timed, elapsed: 500) == 1 && ZigZagSupport.progress(of: tabs[0], elapsed: 1) == nil,
                     "the bar stays within the track; no end, no bar")
        suite.expect(ZigZagSupport.Tab.decodeList([["id": 9, "position": 12.5, "duration": 200.0] as [String: Any]]).first?.duration == 200
                     && ZigZagSupport.Tab.decodeList([["id": 9, "position": -1.0, "duration": 0.0] as [String: Any]]).first?.duration == nil,
                     "position and duration are read, nonsense dropped")
        var paused = tabs; paused[1].playing = false
        suite.expect(ZigZagSupport.playKeyActions(tabs: tabs, lastPlaying: 1).map { "\($0.tab)\($0.action)" } == ["2pause"],
                     "the play/pause key pauses what plays, not macOS's pick")
        suite.expect(ZigZagSupport.playKeyActions(tabs: paused, lastPlaying: 2).map { "\($0.tab)\($0.action)" } == ["2play"],
                     "with nothing playing it plays the tab heard last")
        suite.expect(ZigZagSupport.playKeyActions(tabs: paused, lastPlaying: nil).isEmpty
                     && ZigZagSupport.playKeyActions(tabs: paused, lastPlaying: 3).isEmpty,
                     "else the key goes on to macOS (a tab that cannot play included)")
        let press = ZigZagSupport.playKey(subtype: 8, data1: (16 << 16) | (0x0A << 8))
        let release = ZigZagSupport.playKey(subtype: 8, data1: (16 << 16) | (0x0B << 8))
        let next = ZigZagSupport.playKey(subtype: 8, data1: (17 << 16) | (0x0A << 8))
        suite.expect(press.isPlay && press.down && release.isPlay && !release.down && !next.isPlay,
                     "the play key is read from the event; next is not it")
        let scratch = "com.vorssaint.tests.zigzag.key.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: scratch) {
            suite.expect(!ZigZagSupport.playKeyFollowsTabs(in: defaults) && Defaults.registeredDefaults[DefaultsKey.notchBrowserPlayKey] as? Bool == false,
                         "the play/pause key is left alone unless asked")
            defaults.removePersistentDomain(forName: scratch)
        }

        let row: CGFloat = 30, spacing: CGFloat = 8
        let card = ZigZagSupport.cardHeight, gap = ZigZagSupport.cardGap
        suite.expect(ZigZagSupport.sectionHeight(.init(row: true), mapShown: false, rowHeight: row, spacing: spacing) == row,
                     "one tab: the row alone")
        suite.expect(ZigZagSupport.sectionHeight(.init(row: true), mapShown: true, rowHeight: row, spacing: spacing)
                     == row + spacing + ZigZagSupport.mapPanelHeight, "one tab: the row and its map")
        suite.expect(ZigZagSupport.sectionHeight(.init(row: true, cards: true), mapShown: true, rowHeight: row, spacing: spacing) == 0,
                     "with cards nothing sits below the transport")
        suite.expect(ZigZagSupport.cardsHeight(.init(row: false, cards: true, cardCount: 2), mapShown: true, rowHeight: row, spacing: spacing)
                     == 2 * card + gap, "two cards, one above the other")
        suite.expect(ZigZagSupport.cardsHeight(.init(row: false, cards: true, cardCount: 9), mapShown: false, rowHeight: row, spacing: spacing)
                     == 3 * card + 2 * gap, "three cards show, more scroll")
        suite.expect(ZigZagSupport.cardsHeight(.init(row: false, cards: true, cardsZigZag: true, cardCount: 2), mapShown: true,
                                               rowHeight: row, spacing: spacing)
                     == 2 * card + gap + ZigZagSupport.cardSpacing + row + spacing + ZigZagSupport.mapPanelHeight,
                     "zig~zag's card carries its row, and its map opens below the cards")
        suite.expect(ZigZagSupport.cardsHeight(.init(row: true), mapShown: true, rowHeight: row, spacing: spacing) == 0,
                     "no cards, no height")
        suite.expect(ZigZagSupport.cardsHeight(.init(row: false, cards: true, cardCount: 5, cardColumns: 2), mapShown: false,
                                               rowHeight: row, spacing: spacing) == 3 * card + 2 * gap,
                     "five cards side by side take three rows")
        func tab(_ id: Int, _ site: String, playing: Bool = false, zigZag: Bool = false) -> ZigZagSupport.Tab {
            ZigZagSupport.Tab(id: id, site: site, title: "t\(id)", artist: nil, playing: playing, canPlay: true, canGoNext: false,
                              zigZag: zigZag)
        }
        let queue = [tab(1, "zig-zag.fm", playing: true, zigZag: true), tab(2, "youtube.com"), tab(3, "netflix.com"),
                    tab(4, "youtube.com", playing: true), tab(5, "youtube.com"), tab(6, "netflix.com"), tab(7, "youtube.com")]
        suite.expect(ZigZagSupport.cardItems(Array(queue.prefix(3)), room: 3).count == 3, "with room, every tab has its card")
        let folded = ZigZagSupport.cardItems(queue, room: 4)
        suite.expect(folded.map(\.id) == ["tab-1", "tab-4", "group-youtube.com", "group-netflix.com"],
                     "what plays comes first and stays apart; paused tabs of one site fold together, in the first one's place")
        suite.expect(folded[2].tabs.map(\.id) == [2, 5, 7] && folded.flatMap(\.tabs).count == queue.count,
                     "a folded card keeps every tab")
        suite.expect(ZigZagSupport.cardItems(queue, room: 6).map(\.id) == ["tab-1", "tab-4", "group-youtube.com", "tab-3", "tab-6"],
                     "the site with the most paused tabs folds first, and folding stops once they fit")
        let work = ZigZagSupport.Folder(id: 7, title: "Work", color: "blue")
        let music = ZigZagSupport.Folder(id: 8, title: "Music", color: "green")
        var filed = queue
        filed[1].folder = work; filed[2].folder = work; filed[4].folder = music; filed[3].folder = music
        let byFolder = ZigZagSupport.cardItems(filed, room: 9)
        suite.expect(byFolder.map(\.id) == ["tab-1", "tab-4", "tab-5", "tab-6", "tab-7", "folder-7"],
                     "paused tabs go to their folder, after the cards; a playing tab stays a card; a folder's only paused tab too")
        suite.expect(byFolder[5].tabs.map(\.id) == [2, 3], "a folder keeps its tabs, one row each")
        suite.expect(!byFolder.contains { $0.isFolder && $0.tabs.count < 2 }, "no folder card holds a single tab")
        // Playing tabs on top, in the order they started, folder or not.
        var mixed = filed
        mixed[2].playing = true
        let started = [3: Date(timeIntervalSince1970: 10), 1: Date(timeIntervalSince1970: 20), 4: Date(timeIntervalSince1970: 30)]
        suite.expect(ZigZagSupport.cardItems(mixed, room: 9, startedAt: started).map(\.id)
                     == ["tab-3", "tab-1", "tab-4", "tab-2", "tab-5", "tab-6", "tab-7"],
                     "playing tabs come first in the order they started, out of their folder; a folder left with one paused tab is no folder card")
        suite.expect(ZigZagSupport.cardItems(mixed, room: 9).prefix(3).map(\.id) == ["tab-1", "tab-3", "tab-4"],
                     "without start times, playing tabs keep the queue's order")
        mixed[2].playing = false
        suite.expect(ZigZagSupport.cardItems(mixed, room: 9, startedAt: started).map(\.id)
                     == ["tab-1", "tab-4", "tab-5", "tab-6", "tab-7", "folder-7"]
                     && ZigZagSupport.cardItems(mixed, room: 9)[5].tabs.map(\.id) == [2, 3],
                     "paused again, a tab goes back to its folder")
        // 10-second jumps: from where the track is now, within it.
        var song = ZigZagSupport.Tab(id: 1, site: "youtube.com", title: "t", artist: nil, playing: true, canPlay: true, canGoNext: false)
        suite.expect(!ZigZagSupport.skips(song) && ZigZagSupport.skipTarget(song, elapsed: 0, by: -10) == nil,
                     "a track with no end or place has no jumps")
        song.position = 30; song.duration = 100
        suite.expect(ZigZagSupport.skips(song), "a track with an end and a place has the jumps")
        suite.expect(ZigZagSupport.skipTarget(song, elapsed: 5, by: -10) == 25, "back 10 counts the time since the report while playing")
        song.playing = false
        suite.expect(ZigZagSupport.skipTarget(song, elapsed: 5, by: 10) == 40, "paused, the place stays where it was reported")
        song.position = 4
        suite.expect(ZigZagSupport.skipTarget(song, elapsed: 0, by: -10) == 0, "back never goes before the start")
        song.position = 95
        suite.expect(ZigZagSupport.skipTarget(song, elapsed: 0, by: 10) == 99, "forward stops short of the end")
        suite.expect(ZigZagSupport.cardsWide([.tab(song)], columns: 1) && !ZigZagSupport.cardsWide([.tab(song)], columns: 2)
                     && !ZigZagSupport.cardsWide([.tab(queue[0])], columns: 1),
                     "the island widens for one column holding a card with jumps, only")
        suite.expect(ZigZagSupport.Section(wide: true) != ZigZagSupport.Section(), "widening changes the section, so the island lays out again")
        // Settings choose the buttons of YouTube, SoundCloud and zig~zag cards.
        typealias Site = ZigZagSupport.CardSite
        suite.expect(Site(host: "www.youtube.com") == .youTube && Site(host: "music.youtube.com") == .youTube
                     && Site(host: "soundcloud.com") == .soundCloud && Site(host: "zig-zag.fm") == .zigZag
                     && Site(host: "notyoutube.com") == nil && Site(host: "example.org") == nil,
                     "a card's site is known by its address, subdomains included")
        let siteKeys = Site.allCases.flatMap { [$0.jumpsKey, $0.trackButtonsKey] }
        suite.expect(Set(siteKeys).count == 6 && siteKeys.allSatisfy { Defaults.registeredDefaults[$0] as? Bool == true },
                     "each site has its own two options, on by default")
        let cardsDomain = "com.vorssaint.tests.cards.\(UUID().uuidString)"
        if let cards = UserDefaults(suiteName: cardsDomain) {
            defer { cards.removePersistentDomain(forName: cardsDomain) }
            suite.expect(ZigZagSupport.showsJumps(song, in: cards) && ZigZagSupport.showsTrackButtons(song, in: cards),
                         "options never set read as on")
            cards.set(false, forKey: Site.youTube.jumpsKey)
            cards.set(false, forKey: Site.youTube.trackButtonsKey)
            suite.expect(!ZigZagSupport.showsJumps(song, in: cards) && !ZigZagSupport.showsTrackButtons(song, in: cards)
                         && !ZigZagSupport.cardsWide([.tab(song)], columns: 1, in: cards),
                         "turned off for YouTube, its card has neither, and the island does not widen for it")
            var other = song
            other.site = "soundcloud.com"
            suite.expect(ZigZagSupport.showsJumps(other, in: cards) && ZigZagSupport.showsTrackButtons(other, in: cards),
                         "another site keeps its own buttons")
            other.site = "example.org"
            suite.expect(ZigZagSupport.showsJumps(other, in: cards), "a site without its own options keeps the jumps")
        } else { suite.expect(false, "a scratch domain opens") }
        let decoded = ZigZagSupport.Tab.decodeList([["id": 1, "site": "a", "canGoBack": true], ["id": 2, "site": "b"]])
        suite.expect(decoded.map(\.canGoBack) == [true, false], "a tab's \"previous\" comes from the add-on, off when unsaid")
        suite.expect(ZigZagSupport.TabAction.back.rawValue == "back", "previous goes to the add-on as \"back\"")
        // Picture-in-picture: a click shows the tab ("focus"), as the build
        // before 1.2 did; the add-on's `pip` flag (always off from 1.2 on)
        // gates nothing, and the app's own card has none.
        let pipTabs = ZigZagSupport.Tab.decodeList([["id": 1, "site": "a", "pip": false], ["id": 1000005, "site": "b"]])
        suite.expect(pipTabs.allSatisfy(\.takesPictureInPicture), "every browser tab's picture takes a click")
        let pipID = UUID()
        let shown = ZigZagSupport.pictureInPictureCommand(tab: 7)?.message(id: pipID)
        suite.expect(shown?["type"] as? String == "focus" && shown?["tab"] as? Int == 7,
                     "picture-in-picture shows the tab first")
        let zigZagShown = ZigZagSupport.pictureInPictureCommand(tab: nil)?.message(id: pipID)
        suite.expect(zigZagShown?["type"] as? String == "focus" && zigZagShown?["tab"] == nil, "else zig~zag's tab")
        suite.expect(ZigZagSupport.pictureInPictureCommand(tab: ZigZagSupport.appCardID) == nil
                     && !ZigZagSupport.Tab(id: ZigZagSupport.appCardID, site: "", title: nil, artist: nil, playing: true,
                                           canPlay: true, canGoNext: true).takesPictureInPicture,
                     "the app's card has no picture-in-picture")
        // zig~zag's boat with a wider margin on one side is cut to what it draws.
        let padded = NSImage(size: NSSize(width: 20, height: 10), flipped: false) { _ in
            NSColor.white.setFill(); NSRect(x: 2, y: 1, width: 6, height: 5).fill(); return true
        }
        let cut = ZigZagSupport.trimmed(NSImage(data: padded.tiffRepresentation!)!)
        let cutPixels = cut.cgImage(forProposedRect: nil, context: nil, hints: nil).map { ($0.width, $0.height) }
        suite.expect(cutPixels.map { $0.0 * 10 == $0.1 * 12 && $0.0 < 20 } == true,
                     "a picture's transparent margins are cut away, so it sits in the middle (\(String(describing: cutPixels)))")
        var backTab = decoded[0]
        backTab.canGoNext = true
        let backPlayback = ZigZagSupport.playback(of: backTab, bundle: "app.zen-browser.zen", pid: 1, at: Date())
        suite.expect(backPlayback.canSkipPrevious == true && backPlayback.canSkipNext == true,
                     "the island's player offers previous and next as the tab does")
        let folderList = ZigZagSupport.listHeight(byFolder, columns: 1)
        suite.expect(folderList == 5 * card + ZigZagSupport.folderHeight(rows: 2) + 5 * gap,
                     "the list's height: the cards, then each folder")
        suite.expect(ZigZagSupport.listHeight(byFolder, columns: 2)
                     == 3 * card + ZigZagSupport.folderHeight(rows: 2) + 3 * gap,
                     "side by side, a row of folders is as tall as its taller one")
        suite.expect(ZigZagSupport.cardLayout(Array(queue.prefix(3)), width: 900).columns == 1,
                     "a few tabs stay in one column, however wide the island")
        let app = ZigZagSupport.Tab(id: ZigZagSupport.appCardID, site: "Spotify", title: "Song", artist: nil, playing: true,
                                    canPlay: true, canGoNext: true)
        suite.expect(ZigZagSupport.listedTabs([queue[1]], app: app).map(\.id) == [ZigZagSupport.appCardID, 2]
                     && ZigZagSupport.listedTabs([], app: app).isEmpty,
                     "another app playing lists first, with the browser's tabs, and only with them")
        var withZigZag = Array(queue.prefix(4)); withZigZag[0].zigZag = true
        let zzItems = withZigZag.map(ZigZagSupport.CardItem.tab)
        suite.expect(ZigZagSupport.listHeight(zzItems, columns: 1, zigZagLast: true) == ZigZagSupport.listHeight(zzItems, columns: 1)
                     && ZigZagSupport.listHeight(zzItems, columns: 2, zigZagLast: true) == 3 * card + 2 * gap,
                     "with the map open zig~zag's card moves down; in two columns it takes a row of its own")
        let crowd = (1...12).map { tab($0, "s\($0)", playing: true) }
        suite.expect(ZigZagSupport.cardLayout(crowd, width: 900).columns == 2 && ZigZagSupport.cardLayout(crowd, width: 400).columns == 1,
                     "two columns only when one would still scroll, and only with room for two")

        let savedSection = ZigZagSupport.section, savedMap = ZigZagSupport.mapShown
        ZigZagSupport.section = .init(row: false, cards: true, cardsZigZag: true, cardCount: 4)
        ZigZagSupport.mapShown = true
        let grown = NotchLayout.musicCardsGrowth(band: 32, playing: true)
        ZigZagSupport.mapShown = false
        ZigZagSupport.section = .init(row: false, cards: true, cardCount: 2)
        let small = NotchLayout.musicCardsGrowth(band: 32, playing: true)
        ZigZagSupport.section = .init(row: true)
        suite.expect(grown > small && NotchLayout.musicCardsGrowth(band: 32, playing: true) == 0,
                     "the island grows with more cards and the map, and not without cards")
        ZigZagSupport.section = savedSection; ZigZagSupport.mapShown = savedMap

        if let background = try? String(contentsOfFile: "../nowplaying-relay/src/background.js", encoding: .utf8),
           let media = try? String(contentsOfFile: "../nowplaying-relay/src/media.js", encoding: .utf8),
           let kit = try? String(contentsOfFile: "../nowplaying-relay/src/kit.js", encoding: .utf8),
           let zigZag = try? String(contentsOfFile: "../nowplaying-relay/src/adapters/zig-zag.fm.js", encoding: .utf8) {
            suite.expect(background.contains("message.tab") && background.contains("tabs: tabList()"),
                         "the add-on lists tabs and routes commands to one")
            suite.expect(background.contains("reconnectTabs"), "the add-on reconnects tabs already open")
            for action in ["play", "pause", "toggle", "next", "thumb"] {
                suite.expect(media.contains("case '\(action)'"), "any site handles \(action)")
            }
            suite.expect(kit.contains("nowplaying-relay:v2:retire") && zigZag.contains("kit.register('zig-zag.fm'")
                         && zigZag.contains("shuffleIcon"), "zig~zag is an adapter of the kit, with its random icon")
        }
    }

    private static func mediaSources(_ suite: TestSuite) {
        typealias Sources = NotchMediaSources
        let start = Date()
        var picker = Sources()
        suite.expect(picker.current([.init(key: .system, playing: true), .init(key: .tab(1), playing: true)], now: start) == .system,
                     "sources already playing together: macOS's own first")
        suite.expect(picker.current([.init(key: .system, playing: true), .init(key: .tab(1), playing: true),
                                     .init(key: .tab(2), playing: true)], now: start + 5) == .tab(2),
                     "the source that started playing last is followed")
        suite.expect(picker.current([.init(key: .system, playing: false), .init(key: .tab(1), playing: false),
                                     .init(key: .tab(2), playing: false)], now: start + 9) == .tab(2),
                     "with everything paused, the one heard last stays")
        picker.pin(.tab(1), now: start + 10)
        suite.expect(picker.current([.init(key: .system, playing: true), .init(key: .tab(1), playing: false)], now: start + 10) == .tab(1),
                     "a picked source holds while others keep playing")
        suite.expect(picker.current([.init(key: .system, playing: false), .init(key: .tab(1), playing: false)], now: start + 11) == .tab(1)
                     && picker.current([.init(key: .system, playing: true), .init(key: .tab(1), playing: false)], now: start + 12) == .system,
                     "a picked source that is paused gives way to one that starts after it")
        picker.pin(.tab(3), now: start + 13)
        suite.expect(picker.current([.init(key: .system, playing: true)], now: start + 13) == .system && picker.pinned == nil,
                     "a picked source that went away is forgotten")
        var empty = Sources()
        suite.expect(empty.current([]) == nil, "nothing to follow")

        // A tab listed under a new id keeps its place among the sources.
        var renamed = Sources()
        _ = renamed.current([.init(key: .tab(1000009), playing: true)], now: start)
        _ = renamed.current([.init(key: .tab(1000009), playing: true), .init(key: .tab(1), playing: true)], now: start + 1)
        renamed.pin(.tab(1000009), now: start + 2)
        renamed.rename(.tab(1000009), to: .tab(2))
        suite.expect(renamed.pinned == .tab(2), "a pin follows the tab")
        renamed.pin(nil)
        suite.expect(renamed.current([.init(key: .tab(2), playing: true), .init(key: .tab(1), playing: true)], now: start + 3) == .tab(1),
                     "and when it started: the tab that started after it is still the one followed")

        let tab = ZigZagSupport.Tab(id: 4, site: "youtube.com", title: "Song", artist: nil, playing: true, canPlay: true,
                                    canGoNext: false, position: 30, duration: 200)
        let reading = ZigZagSupport.playback(of: tab, bundle: "app.zen-browser.zen", pid: 77, at: start)
        suite.expect(reading.track.title == "Song" && reading.track.artist == "youtube.com" && reading.canSendCommandsDirectly
                     && reading.canSkipNext == false && reading.canSkipPrevious == false && reading.canSeek
                     && reading.commandContext == NotchPlaybackContext(pid: 77, revision: ZigZagSupport.tabRevision(4)),
                     "a tab reads as a player of its own, with its commands")
        var later = tab; later.position = 31
        suite.expect(ZigZagSupport.samePlayback(reading, ZigZagSupport.playback(of: later, bundle: "app.zen-browser.zen", pid: 77,
                                                                                 at: start + 1), now: start + 1),
                     "a position moving on as it should is no new reading")
        later.position = 90
        suite.expect(!ZigZagSupport.samePlayback(reading, ZigZagSupport.playback(of: later, bundle: "app.zen-browser.zen", pid: 77,
                                                                                  at: start + 1), now: start + 1),
                     "a jump is")
        suite.expect(ZigZagSupport.tabRevision(4) == ZigZagSupport.tabRevision(4) && ZigZagSupport.tabRevision(4) != ZigZagSupport.tabRevision(5),
                     "each tab keeps its own command context")
    }

    private static func stringChecks(_ suite: TestSuite) {
        for language in AppLanguage.allCases {
            let text = FeatureStrings.notchZigZag(language)
            let fields = Mirror(reflecting: text).children.compactMap { $0.value as? String }
            suite.expect(fields.count == 49 && fields.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                         "every zig~zag string is written in \(language.rawValue)")
        }
    }

    private static func preferenceChecks(_ suite: TestSuite) {
        let name = "com.vorssaint.tests.zigzag.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { return suite.expect(false, "a scratch domain opens") }
        defer { defaults.removePersistentDomain(forName: name) }
        suite.expect(!ZigZagSupport.isEnabled(in: defaults), "off until the feature is added")
        suite.expect(!ZigZagSupport.offersPictureInPicture(in: defaults), "no picture in picture while off")
        suite.expect(!ZigZagSupport.showsZigZag(in: defaults) && !ZigZagSupport.listsTabs(in: defaults),
                     "neither option while browser media is off")
        let registered = Defaults.registeredDefaults
        suite.expect(registered[DefaultsKey.notchZigZagControls] as? Bool == true
                     && registered[DefaultsKey.notchBrowserTabs] as? Bool == true,
                     "both options start on, so turning browser media on shows what it did before")
    }

    // MARK: Recorded session

    /// What a Now Playing Relay 1.2.0 sent the app while the cards kept
    /// turning back into the player (titles and addresses replaced): zig~zag
    /// as a page with site controls, two YouTube tabs and another video site
    /// that Firefox only hears (ids from 1000000, no picture, no position),
    /// in two browser folders. Framed as the browser frames it, length then
    /// JSON, so the helper's own deframer reads it back.
    static let recordedMessages: [String] = [
        #"{"type":"hello","version":"1.2.0"}"#,
        #"{"type":"state","version":"1.2.0","tab":1,"state":{"kind":"site","site":"zig-zag.fm","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"shuffleIcon":null,"hasMedia":true,"canPlay":true,"title":"Artist – Album","artist":"Artist","album":"Album","artwork":"https://i.discogs.com/cover.jpeg","playing":false,"mode":null,"canGoBack":false,"canShuffle":false,"hasModes":false,"hasMap":false,"controls":{"version":1,"actions":[],"back":false,"modes":false,"map":false},"canGoNext":true,"hasPlayer":false,"canPip":false},"tabs":[{"id":1000009,"site":"youtube.com","title":"Liquid mix - YouTube","artist":null,"playing":true,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000008,"site":"youtube.com","title":"House set - YouTube","artist":null,"playing":true,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000050,"site":"hydrahd.app","title":"An episode | Video site","artist":null,"playing":false,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":8,"title":"Watch","color":"zen-workspace-co"}},{"id":1,"site":"zig-zag.fm","title":"Artist – Album","artist":"Artist","playing":false,"canPlay":true,"canGoNext":true,"canGoBack":false,"pip":false,"artwork":"https://i.discogs.com/cover.jpeg","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"position":null,"duration":null,"zigZag":true,"folder":null}]}"#,
        // zig~zag paused on its page; Firefox still hears its tab.
        #"{"type":"state","version":"1.2.0","tab":1,"state":{"kind":"site","site":"zig-zag.fm","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"shuffleIcon":null,"hasMedia":true,"canPlay":true,"title":"Artist – Album","artist":"Artist","album":"Album","artwork":"https://i.discogs.com/cover.jpeg","playing":false,"position":8.3,"duration":3246.8,"mode":{"id":"main-map-similar","family":"navigate","label":"navigate"},"canGoBack":false,"canShuffle":true,"hasModes":true,"hasMap":true,"controls":{"version":1,"actions":[{"id":"random","label":"Explore","symbol":"sailboat","icon":null,"active":null}],"back":false,"modes":true,"map":true},"canGoNext":true,"hasPlayer":true,"canPip":true},"tabs":[{"id":1000009,"site":"youtube.com","title":"Liquid mix - YouTube","artist":null,"playing":true,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000008,"site":"youtube.com","title":"House set - YouTube","artist":null,"playing":true,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000050,"site":"hydrahd.app","title":"An episode | Video site","artist":null,"playing":false,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":8,"title":"Watch","color":"zen-workspace-co"}},{"id":1,"site":"zig-zag.fm","title":"Artist – Album","artist":"Artist","playing":true,"canPlay":true,"canGoNext":true,"canGoBack":false,"pip":true,"artwork":"https://i.discogs.com/cover.jpeg","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"position":8.3,"duration":3246.8,"zigZag":true,"folder":null}]}"#,
        // Everything paused.
        #"{"type":"state","version":"1.2.0","tab":1,"state":{"kind":"site","site":"zig-zag.fm","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"shuffleIcon":null,"hasMedia":true,"canPlay":true,"title":"Artist – Album","artist":"Artist","album":"Album","artwork":"https://i.discogs.com/cover.jpeg","playing":false,"position":8.3,"duration":3246.8,"mode":{"id":"main-map-similar","family":"navigate","label":"navigate"},"canGoBack":false,"canShuffle":true,"hasModes":true,"hasMap":true,"controls":{"version":1,"actions":[{"id":"random","label":"Explore","symbol":"sailboat","icon":null,"active":null}],"back":false,"modes":true,"map":true},"canGoNext":true,"hasPlayer":true,"canPip":true},"tabs":[{"id":1000009,"site":"youtube.com","title":"Liquid mix - YouTube","artist":null,"playing":false,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000008,"site":"youtube.com","title":"House set - YouTube","artist":null,"playing":false,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":7,"title":"Videos","color":"zen-workspace-co"}},{"id":1000050,"site":"hydrahd.app","title":"An episode | Video site","artist":null,"playing":false,"canPlay":true,"canGoNext":false,"canGoBack":false,"pip":false,"artwork":null,"icon":null,"hasVideo":false,"position":null,"duration":null,"zigZag":false,"folder":{"id":8,"title":"Watch","color":"zen-workspace-co"}},{"id":1,"site":"zig-zag.fm","title":"Artist – Album","artist":"Artist","playing":false,"canPlay":true,"canGoNext":true,"canGoBack":false,"pip":true,"artwork":"https://i.discogs.com/cover.jpeg","icon":"https://www.zig-zag.fm/logos/logoicon.webp","hasVideo":false,"position":8.3,"duration":3246.8,"zigZag":true,"folder":null}]}"#,
    ]

    /// The recorded messages as the app reads them: framed by the browser,
    /// split by the helper's deframer, parsed as the app parses a line.
    static func recordedObjects() -> [[String: Any]] {
        var stream = Data()
        for message in recordedMessages { stream.append(ZigZagBridgeProtocol.nativeFrame(Data(message.utf8))) }
        var deframer = ZigZagBridgeProtocol.NativeDeframer()
        // In uneven pieces, as a pipe delivers them.
        var messages: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(stream.count, offset + 777)
            messages += deframer.append(stream.subdata(in: offset..<end))
            offset = end
        }
        return messages.compactMap(ZigZagBridgeProtocol.object)
    }

    private static func recordedSessionChecks(_ suite: TestSuite) {
        let objects = recordedObjects()
        suite.expect(objects.count == recordedMessages.count, "every recorded message reads back")
        let states = objects.filter { $0["type"] as? String == "state" }
        let lists = states.map { ZigZagSupport.Tab.decodeList($0["tabs"]) }
        suite.expect(lists.allSatisfy { $0.map(\.id) == [1000009, 1000008, 1000050, 1] }, "the same four tabs throughout")

        // Cards: the list alone decides, whatever macOS names meanwhile.
        for tabs in lists {
            suite.expect(ZigZagSupport.wantsCards(running: true, fresh: true, listsTabs: true, listed: tabs),
                         "four tabs listed: cards")
            suite.expect(!ZigZagSupport.wantsCards(running: true, fresh: false, listsTabs: true, listed: tabs),
                         "a silent add-on: no cards")
            suite.expect(!ZigZagSupport.wantsCards(running: true, fresh: true, listsTabs: false, listed: tabs),
                         "tabs not listed: no cards")
        }
        suite.expect(!ZigZagSupport.wantsCards(running: true, fresh: true, listsTabs: true, listed: Array(lists[0].prefix(1))),
                     "one tab keeps the player")

        // A drop shorter than the grace keeps the cards; a longer one or the
        // add-on going ends them.
        let t0 = Date(timeIntervalSince1970: 10_000)
        var hold = ZigZagSupport.CardsHold()
        suite.expect(!hold.update(wanted: false, allowed: true, now: t0), "nothing shown, nothing held")
        suite.expect(hold.update(wanted: true, allowed: true, now: t0), "cards come")
        var flips = 0
        for step in 1...20 {
            // The reading that used to flip them every half second.
            let shown = hold.update(wanted: step % 2 == 0, allowed: true, now: t0.addingTimeInterval(Double(step) * 0.5))
            if !shown { flips += 1 }
        }
        suite.expect(flips == 0, "readings that come and go every half second never turn the cards back")
        let later = t0.addingTimeInterval(20)
        suite.expect(hold.update(wanted: false, allowed: true, now: later) && hold.holdEnds == later.addingTimeInterval(2),
                     "a drop is held, and says until when")
        suite.expect(hold.update(wanted: false, allowed: true, now: later.addingTimeInterval(1.9)), "still within the grace")
        suite.expect(!hold.update(wanted: false, allowed: true, now: later.addingTimeInterval(2)) && hold.holdEnds == nil,
                     "a lasting drop ends the cards")
        _ = hold.update(wanted: true, allowed: true, now: later.addingTimeInterval(3))
        suite.expect(!hold.update(wanted: false, allowed: false, now: later.addingTimeInterval(3.1)),
                     "the add-on gone, or the list off: at once")

        // Play/pause: what the card shows decides, not the add-on's toggle.
        let paused = lists[1]
        let zigZag = paused.first { $0.zigZag }
        let pageState = ZigZagSupport.State.decode(states[1]["state"])
        suite.expect(pageState?.playing == false && zigZag?.playing == true,
                     "recorded: zig~zag's page paused while its tab still sounds")
        suite.expect(ZigZagSupport.resolved(.toggle, for: zigZag) == .pause,
                     "the card's pause button pauses (a toggle would have played the page again)")
        suite.expect(ZigZagSupport.resolved(.toggle, for: lists[2][0]) == .play, "a paused card's button plays")
        suite.expect(ZigZagSupport.resolved(.toggle, for: nil) == .toggle, "an unknown tab keeps the toggle")
        suite.expect(ZigZagSupport.resolved(.next, for: zigZag) == .next, "other actions go as they are")
        let pause = ZigZagSupport.Command.tab(1000009, .pause).message(id: UUID())
        suite.expect(pause["action"] as? String == "pause" && pause["tab"] as? Int == 1000009, "pause names the tab")

        // The pause shows at once, through the reports that still hear it.
        var refused = ZigZagSupport.PendingPlay()
        refused.expect(1000009, playing: false, now: t0)
        refused.cancel(1000009)
        suite.expect(refused.wanted.isEmpty && refused.apply(lists[1], now: t0).first { $0.id == 1000009 }?.playing == true,
                     "a refused play/pause shows the tab as reported at once")
        var pending = ZigZagSupport.PendingPlay()
        pending.expect(1000009, playing: false, now: t0)
        let shown = pending.apply(lists[1], now: t0.addingTimeInterval(1))
        suite.expect(shown.first { $0.id == 1000009 }?.playing == false && shown.first { $0.id == 1000008 }?.playing == true,
                     "the tab paused shows paused, the others as reported")
        suite.expect(pending.nextExpiry == t0.addingTimeInterval(ZigZagSupport.PendingPlay.patience), "the wait has an end")
        suite.expect(pending.apply(lists[1], now: t0.addingTimeInterval(3)).first { $0.id == 1000009 }?.playing == false,
                     "still audible a moment later: still shown paused")
        suite.expect(pending.apply(lists[2], now: t0.addingTimeInterval(3.5)).first { $0.id == 1000009 }?.playing == false
                     && pending.wanted.isEmpty, "the report agrees: the request ends")
        suite.expect(pending.apply(lists[1], now: t0.addingTimeInterval(3.6)).first { $0.id == 1000009 }?.playing == true,
                     "afterwards the reports rule again")
        pending.expect(1000008, playing: false, now: t0)
        suite.expect(pending.apply(lists[1], now: t0.addingTimeInterval(4)).first { $0.id == 1000008 }?.playing == true
                     && pending.wanted.isEmpty, "a request the add-on never carries out ends after the wait")

        // Site controls: pressed by id, whatever on/off the drawn button had.
        let state = ZigZagSupport.State.decode(states[2]["state"])
        var drawn = state!.actions[0]
        drawn.active = true
        drawn.icon = "data:image/png;base64,AAAA"
        if case .action("random")? = ZigZagSupport.siteCommand(for: drawn, state: state) {} else {
            suite.expect(false, "a button drawn from an older report still presses")
        }
        let gone = ZigZagSupport.SiteAction(id: "like", label: "Like")
        suite.expect(ZigZagSupport.siteCommand(for: gone, state: state) == nil, "a button the site no longer has does nothing")
        let legacy = ZigZagSupport.State.decode(["hasPlayer": true, "canShuffle": true])
        if case .shuffle? = ZigZagSupport.siteCommand(for: legacy!.actions[0], state: legacy) {} else {
            suite.expect(false, "an add-on from before site controls gets shuffle for random")
        }

        // Ids: each once and never negative (the app's own card is -1), so
        // the cards' dictionaries never meet a duplicate.
        var raw = (states[1]["tabs"] as? [[String: Any]]) ?? []
        raw.append(raw[0])
        raw.append(["id": ZigZagSupport.appCardID, "site": "x", "title": "x"])
        let decoded = ZigZagSupport.Tab.decodeList(raw)
        suite.expect(decoded.map(\.id) == [1000009, 1000008, 1000050, 1], "a repeated or negative id is dropped")
        let twice = lists[1] + [lists[1][0]]
        suite.expect(ZigZagSupport.cardItems(twice, room: 3).count >= 1, "cards built from a list with a repeated id")

        // The recorded cards: what plays on top, paused tabs in their folders.
        let items = ZigZagSupport.cardItems(lists[2], room: ZigZagSupport.visibleCards)
        suite.expect(items.map(\.id) == ["browser-50", "tab-1", "folder-7"],
                     "everything paused: the cards in the queue's order (a folder's only tab among them), then the folder of two")
        let playing = ZigZagSupport.cardItems(lists[0], room: ZigZagSupport.visibleCards,
                                              startedAt: [1000009: t0, 1000008: t0.addingTimeInterval(1)])
        suite.expect(playing.map(\.id) == ["browser-9", "browser-8", "browser-50", "tab-1"],
                     "playing tabs first, in the order they started; a heard tab's card goes by its browser tab")
        suite.expect(lists[0].map(\.browserTab) == [9, 8, 50, nil], "heard ids carry Firefox's tab id")

        // A heard tab becomes a page (the add-on's scripts reached it), in
        // one report: the same card, not a new one.
        var healed = lists[0]
        healed[0] = ZigZagSupport.Tab(id: 2, site: "youtube.com", title: "Liquid mix", artist: "Channel", playing: true,
                                      canPlay: true, canGoNext: true, hasVideo: true)
        let swaps = ZigZagSupport.replacements(from: lists[0], to: healed)
        suite.expect(swaps == [2: 1000009], "the page entry replaces the heard one of its site")
        var both = healed
        both[0].browserTab = 9
        suite.expect(ZigZagSupport.replacements(from: lists[0], to: both) == [2: 1000009], "or by the browser tab it names")
        var twoGone = lists[0]
        twoGone.removeAll { $0.id == 1000009 || $0.id == 1000008 }
        twoGone.insert(healed[0], at: 0)
        suite.expect(ZigZagSupport.replacements(from: lists[0], to: twoGone).isEmpty,
                     "two of a site leaving for one arriving: no guess")
        var newcomer = healed[0]
        newcomer.browserTab = 77
        var oneGone = lists[0]
        oneGone.removeAll { $0.id == 1000009 }
        oneGone.insert(newcomer, at: 0)
        suite.expect(ZigZagSupport.replacements(from: lists[0], to: oneGone).isEmpty,
                     "a page on another browser tab never takes a closed tab's card")
        var closed = lists[0]
        closed.removeAll { $0.id == 1000050 }
        suite.expect(ZigZagSupport.replacements(from: lists[0], to: closed).isEmpty, "a tab that closed replaces nothing")
        // With the browser tab carried over, the card and its order stay.
        var carried = healed
        carried[0].browserTab = 9
        let kept = ZigZagSupport.cardItems(carried, room: ZigZagSupport.visibleCards,
                                           startedAt: [2: t0, 1000008: t0.addingTimeInterval(1)])
        suite.expect(kept.map(\.id) == ["browser-9", "browser-8", "browser-50", "tab-1"], "same card id, same place")
        suite.expect(ZigZagSupport.playback(of: carried[0], bundle: "app.zen-browser.zen", pid: 1, at: t0).itemIdentifier
                     == ZigZagSupport.playback(of: lists[0][0], bundle: "app.zen-browser.zen", pid: 1, at: t0).itemIdentifier,
                     "and the same item for the island, so no new-song notice")
        var pendingSwap = ZigZagSupport.PendingPlay()
        pendingSwap.expect(1000009, playing: false, now: t0)
        pendingSwap.rename(1000009, to: 2)
        suite.expect(pendingSwap.apply(carried, now: t0.addingTimeInterval(1)).first?.playing == false,
                     "a pause asked of the heard tab holds for its page")
        var cardsHold = ZigZagSupport.CardsHold()
        _ = cardsHold.update(wanted: true, allowed: true, now: t0)
        suite.expect(cardsHold.update(wanted: ZigZagSupport.wantsCards(running: true, fresh: true, listsTabs: true, listed: carried),
                                      allowed: true, now: t0.addingTimeInterval(1)), "the cards stay through the swap")
    }
}
