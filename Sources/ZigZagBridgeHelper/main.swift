// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

// The native-messaging host the zig~zag companion add-on talks to. The browser
// starts it (only for the add-on id its manifest allows) and speaks
// length-prefixed JSON on stdin/stdout. It relays each message, unchanged, as
// one line to the running Vorssaint app over a Unix socket in the user's private
// temporary folder, and the app's lines back to the browser. While the app is
// not running it waits and keeps the latest track state for when it starts.
// It exits when the browser closes stdin.

import Foundation

if CommandLine.arguments.contains("--selftest") {
    var deframer = ZigZagBridgeProtocol.NativeDeframer()
    let message = Data(#"{"type":"hello"}"#.utf8)
    let framed = ZigZagBridgeProtocol.nativeFrame(message)
    let ok = deframer.append(framed.prefix(3)).isEmpty && deframer.append(framed.dropFirst(3)) == [message]
    print(ok ? "zigzag-bridge: ok" : "zigzag-bridge: FAILED")
    exit(ok ? 0 : 1)
}

let lock = NSLock()
var socketFD: Int32 = -1
var lastState: Data?
var lastHello: Data?

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
            if written < 0 { if errno == EINTR { continue }; return false }
            offset += written
        }
        return true
    }
}

let stdoutLock = NSLock()
func sendToBrowser(_ json: Data) {
    stdoutLock.lock(); defer { stdoutLock.unlock() }
    _ = writeAll(STDOUT_FILENO, ZigZagBridgeProtocol.nativeFrame(json))
}

func connectSocket() -> Int32 {
    // The release app first, then the Developer build.
    for developer in [false, true] {
        let path = ZigZagBridgeProtocol.socketPath(developer: developer)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { continue }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); continue }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 { return fd }
        close(fd)
    }
    return -1
}

func sendToApp(_ json: Data) {
    var line = json
    line.append(0x0A)
    lock.lock()
    let fd = socketFD
    lock.unlock()
    guard fd >= 0 else { return }
    if !writeAll(fd, line) {
        lock.lock()
        if socketFD == fd { close(fd); socketFD = -1 }
        lock.unlock()
    }
}

/// Keeps one connection to the app, reconnecting every two seconds while it is away.
func appLoop() {
    while true {
        let fd = connectSocket()
        guard fd >= 0 else { Thread.sleep(forTimeInterval: 2); continue }
        lock.lock()
        socketFD = fd
        let replay = [lastHello, lastState].compactMap { $0 }
        lock.unlock()
        replay.forEach(sendToApp)
        var framer = ZigZagBridgeProtocol.LineFramer()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            for line in framer.append(Data(buffer[0..<count])) where ZigZagBridgeProtocol.object(line) != nil {
                sendToBrowser(line)
            }
        }
        lock.lock()
        if socketFD == fd { socketFD = -1 }
        lock.unlock()
        close(fd)
        Thread.sleep(forTimeInterval: 1)
    }
}

signal(SIGPIPE, SIG_IGN)
Thread.detachNewThread(appLoop)

var deframer = ZigZagBridgeProtocol.NativeDeframer()
var buffer = [UInt8](repeating: 0, count: 16_384)
while true {
    let count = read(STDIN_FILENO, &buffer, buffer.count)
    if count < 0, errno == EINTR { continue }
    guard count > 0 else { exit(0) } // the browser closed the port
    for message in deframer.append(Data(buffer[0..<count])) {
        guard let object = ZigZagBridgeProtocol.object(message) else { continue }
        lock.lock()
        switch object["type"] as? String {
        case "state": lastState = message
        case "hello": lastHello = message
        default: break
        }
        lock.unlock()
        sendToApp(message)
    }
}
