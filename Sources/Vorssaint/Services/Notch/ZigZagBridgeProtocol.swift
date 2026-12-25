// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// What the zig~zag companion add-on, its native-messaging helper and the app
/// share. Foundation only: the helper compiles this file on its own.
///
/// The route is: zig~zag tab → add-on → browser native messaging (only the
/// add-on id named in the manifest may start the helper) → helper → a Unix
/// socket in the user's private temporary folder → the app. No port is opened
/// and nothing leaves the Mac.
enum ZigZagBridgeProtocol {
    static let nativeHostName = "nowplaying_relay_bridge"
    /// Now Playing Relay, the Firefox/Zen add-on this bridge serves.
    static let extensionID = "{7040b287-a95b-4d58-8636-8c9b1b21144e}"
    static let helperName = "VorssaintZigZagBridge"
    /// A track's metadata and a few labels: well below this.
    static let maximumMessageBytes = 64 * 1_024

    /// The per-user temporary folder (mode 0700), the same for every process of
    /// the user whatever their environment, so the browser's child finds it too.
    static func userTemporaryDirectory() -> String {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard length > 0 else { return NSTemporaryDirectory() }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) == length else { return NSTemporaryDirectory() }
        return String(cString: buffer)
    }

    /// One socket per app variant, so the Developer build and the release can
    /// run side by side; the helper tries the release's first.
    static func socketPath(developer: Bool, directory: String = userTemporaryDirectory()) -> String {
        (directory as NSString).appendingPathComponent(developer ? "vorssaint-dev-zigzag.sock" : "vorssaint-zigzag.sock")
    }

    /// Where Firefox and the browsers built on it (Zen, LibreWolf, Floorp…)
    /// look for a user's native-messaging hosts on macOS.
    static func manifestURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Mozilla/NativeMessagingHosts/\(nativeHostName).json")
    }

    static func manifest(helperPath: String) -> Data {
        let object: [String: Any] = [
            "name": nativeHostName,
            "description": "Vorssaint bridge for the Now Playing Relay add-on",
            "path": helperPath,
            "type": "stdio",
            "allowed_extensions": [extensionID],
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// The helper a manifest names, to tell whether it is this app's.
    static func helperPath(inManifest data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["path"] as? String
    }

    // MARK: Native messaging framing (browser ↔ helper)

    /// A message for the browser: its byte length in native order, then the JSON.
    static func nativeFrame(_ json: Data) -> Data {
        var length = UInt32(json.count).littleEndian
        var data = Data(bytes: &length, count: 4)
        data.append(json)
        return data
    }

    /// Splits the browser's stream into messages. An oversized message is
    /// dropped whole, and its length still keeps the stream in step.
    struct NativeDeframer {
        private var buffer = Data()
        private var skipping = 0

        mutating func append(_ data: Data) -> [Data] {
            buffer.append(data)
            var messages: [Data] = []
            while true {
                if skipping > 0 {
                    let drop = min(skipping, buffer.count)
                    buffer = Data(buffer.dropFirst(drop))
                    skipping -= drop
                    if skipping > 0 { return messages }
                }
                guard buffer.count >= 4 else { return messages }
                let header = [UInt8](buffer.prefix(4))
                let length = Int(header[0]) | Int(header[1]) << 8 | Int(header[2]) << 16 | Int(header[3]) << 24
                if length > ZigZagBridgeProtocol.maximumMessageBytes {
                    buffer = Data(buffer.dropFirst(4))
                    skipping = length
                    continue
                }
                guard buffer.count >= 4 + length else { return messages }
                messages.append(Data(buffer.dropFirst(4).prefix(length)))
                buffer = Data(buffer.dropFirst(4 + length))
            }
        }
    }

    // MARK: Socket framing (helper ↔ app)

    /// One JSON object per line. A line past the limit is discarded through
    /// its newline only.
    struct LineFramer {
        private var line = Data()
        private var discarding = false

        mutating func append(_ data: Data) -> [Data] {
            var lines: [Data] = []
            for byte in data {
                if byte == 0x0A {
                    if !discarding, !line.isEmpty { lines.append(line) }
                    line.removeAll(keepingCapacity: true)
                    discarding = false
                } else if !discarding {
                    if line.count >= ZigZagBridgeProtocol.maximumMessageBytes {
                        line.removeAll(keepingCapacity: true)
                        discarding = true
                    } else {
                        line.append(byte)
                    }
                }
            }
            return lines
        }
    }

    /// Writes all of `data` to a socket that may not block (the app's ends
    /// do not): a full buffer is waited out for up to `seconds`, not cut
    /// short, which would leave half a line for the next one to join. False
    /// when the peer is gone or does not read in time.
    static func writeAll(_ data: Data, to fd: Int32, waitingUpTo seconds: Double = 1) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base + offset, raw.count - offset)
                if written > 0 { offset += written; continue }
                if written < 0, errno == EINTR { continue }
                guard written < 0, errno == EAGAIN || errno == EWOULDBLOCK else { return false }
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { return false }
                var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&ready, 1, Int32(max(1, min(left, 1) * 1_000))) < 0, errno != EINTR { return false }
            }
            return true
        }
    }

    /// A JSON object as one line, or nil when it is not one or is too large.
    static func line(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object),
              data.count < maximumMessageBytes else { return nil }
        data.append(0x0A)
        return data
    }

    static func object(_ data: Data) -> [String: Any]? {
        guard data.count <= maximumMessageBytes else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
