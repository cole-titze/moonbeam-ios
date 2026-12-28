//
//  VNCClient.swift
//  Moonbeam
//
//  A small RFB (VNC) client: RFC 6143 handshake, None / VNC / Apple Remote
//  Desktop authentication, VeNCrypt (TLS) encryption, macOS Screen Sharing's
//  RSA login and encryption, and Raw, CopyRect and ZRLE framebuffer updates.
//  The protocol runs on its own thread with blocking socket reads; delegate
//  callbacks arrive on the main queue.
//

import Foundation
import CoreGraphics
import zlib
import CryptoKit

enum VNCError: LocalizedError {
    case connectionFailed(String)
    case protocolError(String)
    case authenticationFailed(String)
    case unsupportedSecurity([UInt8])
    case cancelled

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason): return reason
        case .protocolError(let reason): return "VNC protocol error: \(reason)"
        case .authenticationFailed(let reason): return reason.isEmpty ? "Authentication failed." : reason
        case .unsupportedSecurity(let types):
            return "This server asks for a login type Moonbeam doesn't support yet (security types: \(types.map(String.init).joined(separator: ", ")))."
        case .cancelled: return "Cancelled."
        }
    }
}

struct VNCCredentials {
    var username: String
    var password: String
}

protocol VNCClientDelegate: AnyObject {
    /// Ask the user for a password (and a username when `needsUsername`).
    /// Call `completion(nil)` to cancel.
    func vncClient(_ client: VNCClient, needsCredentialsWithUsername needsUsername: Bool,
                   completion: @escaping (VNCCredentials?) -> Void)
    func vncClient(_ client: VNCClient, didConnectWithName name: String, width: Int, height: Int)
    func vncClient(_ client: VNCClient, didUpdateFramebuffer image: CGImage)
    func vncClient(_ client: VNCClient, didDisconnectWithError error: Error?)
    /// Text the computer copied (ServerCutText).
    func vncClient(_ client: VNCClient, didReceiveClipboard text: String)
    /// The server's TLS certificate (VeNCrypt X509 types): decide whether to
    /// trust it. Call `completion(false)` to cancel.
    func vncClient(_ client: VNCClient, shouldTrustCertificateWithFingerprint fingerprint: String,
                   completion: @escaping (Bool) -> Void)
    /// A login that sends the real password (macOS user login, or user +
    /// password inside anonymous TLS) is about to start: decide whether to
    /// send it to this server. Call `completion(false)` to cancel.
    func vncClient(_ client: VNCClient, shouldSendLoginTo server: VNCLoginServer,
                   completion: @escaping (Bool) -> Void)
}

/// How sure we are of who gets a password login.
enum VNCLoginServer {
    /// macOS Screen Sharing's RSA login: the Mac's RSA key (SHA-256 of its
    /// DER encoding, hex) identifies it, so it can be checked like a certificate.
    case macKey(fingerprint: String)
    /// Nothing identifies the server (ARD's Diffie-Hellman login, VeNCrypt
    /// over anonymous TLS): anyone in the middle of the connection would get
    /// the password.
    case unverified
}

final class VNCClient {
    weak var delegate: VNCClientDelegate?

    /// Largest desktop we accept (the server picks the size). Keeps a hostile
    /// or broken server from making us allocate gigabytes.
    private static let maxDimension = 8192
    private static let maxPixels = 8192 * 4608
    private static let closedReason = "The server closed the connection."
    private static let sendFailedReason = "Couldn't send to the server."

    private let host: String
    private let port: UInt16
    /// Credentials to try first (e.g. from the Keychain).
    private var savedCredentials: VNCCredentials?
    /// Credentials that authenticated, so the caller can save them.
    private(set) var usedCredentials: VNCCredentials?
    /// Keysym sent for each held hardware key (HID usage), main thread only.
    var pressedKeysyms: [Int: UInt32] = [:]

    private var socketFD: Int32 = -1
    private let socketLock = NSLock()
    private var cancelled = false
    /// While set, no framebuffer updates are requested (the connection idles).
    private var updatesPaused = false
    /// Set once the server has accepted the login.
    private var authenticated = false
    /// Set once the handshake is done (pixel format and encodings sent).
    /// Input before then would land in the middle of the handshake, and
    /// macOS drops the connection (and may count it as a failed login).
    private var ready = false
    /// Set while waiting for the user to answer a prompt; disconnect() signals it.
    private var credentialSemaphore: DispatchSemaphore?
    /// Set once VeNCrypt has started TLS; all I/O goes through it from then on.
    private var tls: VNCTLS?
    /// Whether the session is encrypted (VeNCrypt or a Mac's own). Read after didConnect.
    private(set) var isEncrypted = false
    /// Use a Mac's RSA login and encryption when offered (Mac Encryption setting).
    private let macEncryption: Bool
    /// The AES key the Mac RSA login sent; it unwraps the first encryption key.
    private var macWrapKey: Data?
    /// Mac encryption state: reads switch to records when the key arrives,
    /// writes once the server has been told.
    private var macCipher: VNCMacCipher?
    private var macReads = false
    private var macWrites = false
    /// Bytes already read from the socket when reads switched to records.
    private var macRaw: [UInt8] = []
    /// The current record's decrypted body, not yet consumed.
    private var macPlain: [UInt8] = []
    private var macPlainStart = 0
    /// Apple viewer mode (ClientInit 0xC1) swaps the middle and right button
    /// bits: 2 is right, 4 is middle.
    private var thread: Thread?
    private let sendQueue = DispatchQueue(label: "moonbeam.vnc.send")

    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readStart = 0
    private var readEnd = 0

    private(set) var framebufferWidth = 0
    private(set) var framebufferHeight = 0
    /// BGRX pixels, one UInt32 per pixel (0xFFRRGGBB in memory order B, G, R, X).
    private var framebuffer: [UInt32] = []
    private var zStream = z_stream()
    private var zStreamReady = false

    /// 16-bit colour (RGB565): 2 bytes a pixel instead of 3 or 4.
    private let fewerColors: Bool

    init(host: String, port: UInt16, credentials: VNCCredentials?, fewerColors: Bool = false, macEncryption: Bool = false) {
        self.host = host
        self.port = port
        self.savedCredentials = credentials
        self.fewerColors = fewerColors
        self.macEncryption = macEncryption
    }

    deinit {
        if zStreamReady {
            inflateEnd(&zStream)
        }
    }

    // MARK: - Lifecycle

    func connect() {
        let thread = Thread { [weak self] in
            self?.run()
        }
        thread.name = "VNCClient"
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    func disconnect() {
        socketLock.lock()
        cancelled = true
        if socketFD >= 0 {
            shutdown(socketFD, SHUT_RDWR)
        }
        let waitingForCredentials = credentialSemaphore
        socketLock.unlock()
        waitingForCredentials?.signal()
    }

    /// Keeps the connection open without asking for any more screen updates,
    /// e.g. so a Mac unlocked over VNC stays unlocked while Sunshine streams.
    func pauseUpdates() {
        socketLock.lock()
        updatesPaused = true
        socketLock.unlock()
    }

    private func run() {
        var failure: Error?
        do {
            try openSocket()
            try handshake()
            try messageLoop()
        } catch {
            failure = error
        }
        socketLock.lock()
        let wasCancelled = cancelled
        let wasAuthenticated = authenticated
        // A server that hangs up before the login finishes is usually refusing
        // this device: macOS does that for a few minutes after failed logins.
        if !wasAuthenticated, case .connectionFailed(let reason)? = failure as? VNCError,
           reason == Self.closedReason || reason == Self.sendFailedReason {
            failure = VNCError.connectionFailed("The computer closed the connection before logging in. After several failed logins, a Mac refuses a device for a few minutes; wait and try again.")
        }
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }
        tls = nil
        socketLock.unlock()
        let reported: Error? = wasCancelled ? nil : failure
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.vncClient(self, didDisconnectWithError: reported)
        }
    }

    // MARK: - Socket I/O

    private func openSocket() throws {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &results) == 0, let first = results else {
            throw VNCError.connectionFailed("Couldn't find \(host).")
        }
        defer { freeaddrinfo(results) }

        var lastError = "Couldn't connect to \(host):\(port)."
        var info: UnsafeMutablePointer<addrinfo>? = first
        while let ai = info {
            info = ai.pointee.ai_next
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd < 0 { continue }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            if connectWithTimeout(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen, seconds: 10) {
                socketLock.lock()
                if cancelled {
                    socketLock.unlock()
                    close(fd)
                    throw VNCError.cancelled
                }
                socketFD = fd
                socketLock.unlock()
                return
            }
            lastError = "Couldn't connect to \(host):\(port) (\(String(cString: strerror(errno))))."
            close(fd)
        }
        throw VNCError.connectionFailed(lastError)
    }

    /// connect() with a timeout; a plain blocking connect can hang for over a minute.
    private func connectWithTimeout(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t, seconds: Int) -> Bool {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, flags) }
        if Darwin.connect(fd, address, length) == 0 {
            return true
        }
        guard errno == EINPROGRESS else { return false }
        var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pollFD, 1, Int32(seconds * 1000)) == 1 else {
            errno = ETIMEDOUT
            return false
        }
        var error: Int32 = 0
        var errorLength = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &errorLength) == 0, error == 0 else {
            errno = error
            return false
        }
        return true
    }

    /// recv(), or a TLS read once VeNCrypt has started, or decrypted Mac records.
    private func receive(_ destination: UnsafeMutableRawPointer, _ count: Int) throws -> Int {
        if macReads {
            return try receiveMacRecords(destination, count)
        }
        if let tls {
            return tls.read(into: destination, length: count)
        }
        return recv(socketFD, destination, count, 0)
    }

    /// Copies out decrypted bytes, reading the next record when needed. A
    /// large message can span records; their bodies form one byte stream.
    private func receiveMacRecords(_ destination: UnsafeMutableRawPointer, _ count: Int) throws -> Int {
        while macPlainStart == macPlain.count {
            let header = try readMacRaw(2)
            let length = Int(header[0]) << 8 | Int(header[1])
            guard length > 0, length % 16 == 0 else { throw VNCError.protocolError("bad encrypted record length \(length)") }
            let ciphertext = try readMacRaw(length)
            guard let cipher = macCipher, let body = cipher.decryptRecord(Data(ciphertext)) else {
                throw VNCError.protocolError("couldn't decrypt a message from the Mac")
            }
            macPlain = [UInt8](body)
            macPlainStart = 0
        }
        let n = min(count, macPlain.count - macPlainStart)
        macPlain.withUnsafeBufferPointer { buffer in
            _ = memcpy(destination, buffer.baseAddress! + macPlainStart, n)
        }
        macPlainStart += n
        return n
    }

    /// Exactly `count` encrypted bytes from the socket (after any left over
    /// from before the switch).
    private func readMacRaw(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        var copied = min(count, macRaw.count)
        if copied > 0 {
            bytes.replaceSubrange(0..<copied, with: macRaw[0..<copied])
            macRaw.removeFirst(copied)
        }
        while copied < count {
            let n = bytes.withUnsafeMutableBytes { buffer in
                recv(socketFD, buffer.baseAddress! + copied, count - copied, 0)
            }
            if n <= 0 {
                try throwClosed()
            }
            copied += n
        }
        return bytes
    }

    private func throwClosed() throws -> Never {
        socketLock.lock()
        let wasCancelled = cancelled
        socketLock.unlock()
        throw wasCancelled ? VNCError.cancelled : VNCError.connectionFailed(Self.closedReason)
    }

    private func fillBuffer() throws {
        if readStart == readEnd {
            readStart = 0
            readEnd = 0
        } else if readEnd == readBuffer.count {
            // Move the unread bytes to the front to make room.
            readBuffer.withUnsafeMutableBufferPointer { buffer in
                let base = buffer.baseAddress!
                memmove(base, base + readStart, readEnd - readStart)
            }
            readEnd -= readStart
            readStart = 0
        }
        let count = try readBuffer.withUnsafeMutableBufferPointer { buffer in
            try receive(buffer.baseAddress! + readEnd, buffer.count - readEnd)
        }
        if count <= 0 {
            try throwClosed()
        }
        readEnd += count
    }

    /// Reads exactly `count` bytes into `destination`.
    private func read(into destination: UnsafeMutableRawPointer, count: Int) throws {
        var copied = 0
        while copied < count {
            if readStart == readEnd {
                // Large reads go straight to the destination.
                let remaining = count - copied
                if remaining >= readBuffer.count / 2 {
                    let n = try receive(destination + copied, remaining)
                    if n <= 0 {
                        try throwClosed()
                    }
                    copied += n
                    continue
                }
                try fillBuffer()
            }
            let n = min(count - copied, readEnd - readStart)
            readBuffer.withUnsafeBufferPointer { buffer in
                _ = memcpy(destination + copied, buffer.baseAddress! + readStart, n)
            }
            readStart += n
            copied += n
        }
    }

    private func readBytes(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        if count > 0 {
            try bytes.withUnsafeMutableBytes { try read(into: $0.baseAddress!, count: count) }
        }
        return bytes
    }

    private func readU8() throws -> UInt8 { try readBytes(1)[0] }

    private func readU16() throws -> UInt16 {
        let b = try readBytes(2)
        return UInt16(b[0]) << 8 | UInt16(b[1])
    }

    private func readU32() throws -> UInt32 {
        let b = try readBytes(4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    private func skip(_ count: Int) throws {
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, 64 * 1024)
            _ = try readBytes(chunk)
            remaining -= chunk
        }
    }

    private func readReason() throws -> String {
        let length = Int(try readU32())
        guard length < 64 * 1024 else { throw VNCError.protocolError("reason string too long") }
        return String(decoding: try readBytes(length), as: UTF8.self)
    }

    /// Sends during the handshake (on the protocol thread).
    private func sendNow(_ bytes: [UInt8]) throws {
        if macWrites {
            guard let record = macCipher?.encryptRecord(Data(bytes)) else {
                throw VNCError.protocolError("couldn't encrypt a message")
            }
            return try sendRaw(Array(record))
        }
        try sendRaw(bytes)
    }

    private func sendRaw(_ bytes: [UInt8]) throws {
        if let tls {
            let ok = bytes.withUnsafeBytes { tls.writeBytes($0.baseAddress!, length: bytes.count, timeout: 10) }
            guard ok else { throw VNCError.connectionFailed(Self.sendFailedReason) }
            return
        }
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { buffer in
                send(socketFD, buffer.baseAddress! + sent, bytes.count - sent, 0)
            }
            if n <= 0 {
                throw VNCError.connectionFailed(Self.sendFailedReason)
            }
            sent += n
        }
    }

    /// Sends from any thread once connected (dropped before then). Errors
    /// close the connection via the read loop.
    private func enqueueSend(_ bytes: [UInt8]) {
        sendQueue.async { [weak self] in
            guard let self else { return }
            self.socketLock.lock()
            let fd = self.socketFD
            let stop = self.cancelled
            let ready = self.ready
            let tls = self.tls
            let macCipher = self.macWrites ? self.macCipher : nil
            self.socketLock.unlock()
            guard fd >= 0, !stop, ready else { return }
            var bytes = bytes
            if let macCipher {
                // One message per record. This serial queue keeps records
                // in sequence-number order on the wire.
                guard let record = macCipher.encryptRecord(Data(bytes)) else { return }
                bytes = Array(record)
            }
            if let tls {
                // A failure shows up as a closed connection in the read loop.
                _ = bytes.withUnsafeBytes { tls.writeBytes($0.baseAddress!, length: bytes.count, timeout: 10) }
                return
            }
            var sent = 0
            while sent < bytes.count {
                let n = bytes.withUnsafeBytes { buffer in
                    send(fd, buffer.baseAddress! + sent, bytes.count - sent, 0)
                }
                if n <= 0 { return }
                sent += n
            }
        }
    }

    // MARK: - Handshake

    private func handshake() throws {
        let versionBytes = try readBytes(12)
        guard let version = String(bytes: versionBytes, encoding: .ascii), version.hasPrefix("RFB "),
              let major = Int(version.dropFirst(4).prefix(3)), let minor = Int(version.dropFirst(8).prefix(3)) else {
            throw VNCError.protocolError("not a VNC server")
        }
        // macOS reports 003.889; anything 3.8 or newer speaks 3.8.
        let clientMinor: Int
        if major > 3 || minor >= 8 {
            clientMinor = 8
        } else if minor == 7 {
            clientMinor = 7
        } else {
            clientMinor = 3
        }
        NSLog("VNC: server version %@, using 3.%d", version.trimmingCharacters(in: .whitespacesAndNewlines), clientMinor)
        try sendNow(Array(String(format: "RFB 003.%03d\n", clientMinor).utf8))

        let securityType: UInt8
        if clientMinor == 3 {
            let type = try readU32()
            if type == 0 {
                throw VNCError.authenticationFailed(try readReason())
            }
            securityType = UInt8(truncatingIfNeeded: type)
        } else {
            let count = Int(try readU8())
            if count == 0 {
                throw VNCError.authenticationFailed(try readReason())
            }
            let offered = try readBytes(count)
            NSLog("VNC: server offers security types %@", offered.map(String.init).joined(separator: ","))
            // Prefer encryption (VeNCrypt, or a Mac's own when that setting
            // is on), then no auth, then a VNC password, then a macOS user login.
            let preference: [UInt8] = macEncryption ? [19, 33, 1, 2, 30] : [19, 1, 2, 30]
            guard let chosen = preference.first(where: offered.contains) else {
                throw VNCError.unsupportedSecurity(offered)
            }
            securityType = chosen
            try sendNow([chosen])
        }

        switch securityType {
        case 1:
            if clientMinor == 8 {
                try readSecurityResult(clientMinor: clientMinor)
            }
        case 2:
            try vncPasswordAuth()
            try readSecurityResult(clientMinor: clientMinor)
        case 19:
            try veNCrypt(clientMinor: clientMinor)
        case 33 where macEncryption:
            try macRSALogin()
        case 30:
            let generator = try readU16()
            let keyLength = Int(try readU16())
            guard keyLength > 0, keyLength <= 1024 else { throw VNCError.protocolError("bad ARD key length") }
            let prime = try readBytes(keyLength)
            let serverKey = try readBytes(keyLength)
            try confirmLogin(to: .unverified)
            let credentials = try obtainCredentials(needsUsername: true)
            guard let response = VNCCrypto.ardResponse(withGenerator: generator, prime: Data(prime), serverKey: Data(serverKey),
                                                       username: credentials.username, password: credentials.password) else {
                throw VNCError.protocolError("couldn't compute the macOS login response")
            }
            try sendNow(Array(response))
            try readSecurityResult(clientMinor: clientMinor)
            usedCredentials = credentials
        default:
            throw VNCError.unsupportedSecurity([securityType])
        }

        socketLock.lock()
        authenticated = true
        socketLock.unlock()

        // ClientInit: share the desktop with other viewers. Apple's viewers
        // also set 0x80 and 0x40, which the encrypted handshake follows.
        try sendNow([macWrapKey == nil ? 1 : 0xC1])

        // ServerInit
        let width = Int(try readU16())
        let height = Int(try readU16())
        try skip(16) // server pixel format; we set our own below
        let nameLength = Int(try readU32())
        guard nameLength < 64 * 1024 else { throw VNCError.protocolError("desktop name too long") }
        let name = String(decoding: try readBytes(nameLength), as: UTF8.self)
        try resizeFramebuffer(width: width, height: height)

        if let wrapKey = macWrapKey {
            try startMacEncryption(wrapKey: wrapKey)
            macWrapKey = nil
        }

        if fewerColors {
            // SetPixelFormat: 16bpp, depth 16, little-endian true colour, RGB565.
            try sendNow([0, 0, 0, 0,
                         16, 16, 0, 1,
                         0, 31, 0, 63, 0, 31,
                         11, 5, 0,
                         0, 0, 0])
        } else {
            // SetPixelFormat: 32bpp, depth 24, little-endian true colour, R<<16 G<<8 B.
            try sendNow([0, 0, 0, 0,
                         32, 24, 0, 1,
                         0, 255, 0, 255, 0, 255,
                         16, 8, 0,
                         0, 0, 0])
        }

        // SetEncodings: ZRLE, CopyRect, Raw, DesktopSize, LastRect.
        let encodings: [Int32] = [16, 1, 0, -223, -224]
        var message: [UInt8] = [2, 0]
        message += be16(UInt16(encodings.count))
        for encoding in encodings {
            message += be32(UInt32(bitPattern: encoding))
        }
        try sendNow(message)
        try sendNow(updateRequest(incremental: false))
        socketLock.lock()
        ready = true
        socketLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.vncClient(self, didConnectWithName: name, width: width, height: height)
        }
    }

    /// VNC Authentication: answer the server's 16-byte challenge with the password.
    private func vncPasswordAuth() throws {
        let challenge = try readBytes(16)
        let credentials = try obtainCredentials(needsUsername: false)
        guard let response = VNCCrypto.vncAuthResponse(forChallenge: Data(challenge), password: credentials.password) else {
            throw VNCError.protocolError("couldn't compute the VNC password response")
        }
        try sendNow(Array(response))
        usedCredentials = credentials
    }

    // MARK: - VeNCrypt

    private enum VeNCryptSubtype: UInt32 {
        case plain = 256
        case tlsNone = 257, tlsVnc = 258, tlsPlain = 259
        case x509None = 260, x509Vnc = 261, x509Plain = 262

        var usesCertificate: Bool { rawValue >= 260 }
    }

    /// VeNCrypt (security type 19): agree on a subtype, start TLS on the
    /// socket, then log in inside it. The rest of the session stays in TLS.
    private func veNCrypt(clientMinor: Int) throws {
        let major = try readU8()
        let minor = try readU8()
        guard major == 0, minor >= 2 else {
            try? sendNow([0, 0])
            throw VNCError.protocolError("unsupported VeNCrypt version \(major).\(minor)")
        }
        try sendNow([0, 2])
        guard try readU8() == 0 else { throw VNCError.protocolError("the server refused VeNCrypt 0.2") }

        let count = Int(try readU8())
        guard count > 0 else { throw VNCError.protocolError("the server offers no VeNCrypt types") }
        var offered: [UInt32] = []
        for _ in 0..<count {
            offered.append(try readU32())
        }
        NSLog("VNC: server offers VeNCrypt types %@", offered.map(String.init).joined(separator: ","))
        // A checked certificate first, then anonymous TLS; within each, the
        // password-only login, then user + password, then none. Never Plain
        // (256): it sends the password unencrypted.
        let preference: [VeNCryptSubtype] = [.x509Vnc, .x509Plain, .x509None, .tlsVnc, .tlsPlain, .tlsNone]
        guard let subtype = preference.first(where: { offered.contains($0.rawValue) }) else {
            throw VNCError.unsupportedSecurity([19])
        }
        try sendNow(be32(subtype.rawValue))
        // VeNCrypt 0.2 acknowledges the TLS subtypes with 1.
        guard try readU8() == 1 else { throw VNCError.protocolError("the server refused VeNCrypt type \(subtype.rawValue)") }

        try startTLS(checkCertificate: subtype.usesCertificate)

        switch subtype {
        case .tlsNone, .x509None:
            break
        case .tlsVnc, .x509Vnc:
            try vncPasswordAuth()
        case .tlsPlain, .x509Plain:
            if subtype == .tlsPlain {
                try confirmLogin(to: .unverified)
            }
            let credentials = try obtainCredentials(needsUsername: true)
            let user = Array(credentials.username.utf8), password = Array(credentials.password.utf8)
            try sendNow(be32(UInt32(user.count)) + be32(UInt32(password.count)) + user + password)
            usedCredentials = credentials
        case .plain:
            break
        }
        // VeNCrypt servers send a result even for no login, in RFB 3.7 too.
        try readSecurityResult(clientMinor: clientMinor)
    }

    private func startTLS(checkCertificate: Bool) throws {
        // The server waits for our ClientHello, so nothing should be buffered.
        guard readStart == readEnd else { throw VNCError.protocolError("unexpected data before TLS") }
        let session = VNCTLS(socket: socketFD, anonymous: !checkCertificate)
        var reason: NSString?
        guard session.handshake(withTimeout: 15, error: &reason) else {
            throw VNCError.connectionFailed(reason as String? ?? "The TLS handshake failed.")
        }
        NSLog("VNC: TLS started (%@)", session.sessionDescription)
        if checkCertificate {
            guard let fingerprint = session.certificateFingerprint else {
                throw VNCError.protocolError("the server sent no certificate")
            }
            guard try askOnMain({ client, delegate, answer in
                delegate.vncClient(client, shouldTrustCertificateWithFingerprint: fingerprint) { answer($0) }
            }) == true else {
                throw VNCError.cancelled
            }
        }
        socketLock.lock()
        tls = session
        isEncrypted = true
        socketLock.unlock()
    }

    // MARK: - macOS Screen Sharing encryption

    /// The Mac's RSA login (security type 33, the non-SRP "RSA1" variant):
    /// fetch the Mac's RSA key, then send the credentials AES-encrypted under
    /// a random key, and that key RSA-encrypted. The random key then unwraps
    /// the Mac's first encryption key.
    private func macRSALogin() throws {
        // RSA1 key request: u32 length, u16 version 0x0100, "RSA1", u16 type 0, u16 0.
        try sendNow([0, 0, 0, 10, 1, 0] + Array("RSA1".utf8) + [0, 0, 0, 0])
        let length = Int(try readU32())
        guard length >= 6, length < 64 * 1024 else { throw VNCError.protocolError("bad RSA key reply") }
        let reply = try readBytes(length)
        // u16, then u32 key length, then the DER public key.
        let keyLength = Int(reply[2]) << 24 | Int(reply[3]) << 16 | Int(reply[4]) << 8 | Int(reply[5])
        guard keyLength > 0, 6 + keyLength <= reply.count else { throw VNCError.protocolError("bad RSA key reply") }
        let publicKey = Data(reply[6..<(6 + keyLength)])
        // The key is the only thing that tells this Mac from someone in the
        // middle, so check it before sending the password.
        let fingerprint = SHA256.hash(data: publicKey).map { String(format: "%02X", $0) }.joined()
        try confirmLogin(to: .macKey(fingerprint: fingerprint))

        let credentials = try obtainCredentials(needsUsername: true)
        var key = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, key.count, &key) == errSecSuccess,
              let packet = VNCCrypto.macRSALogin(withPublicKey: publicKey, aesKey: Data(key),
                                                 username: credentials.username, password: credentials.password) else {
            throw VNCError.protocolError("couldn't compute the macOS login response")
        }
        try sendNow(be32(UInt32(packet.count)) + Array(packet))
        // 4 unused bytes, then the result (0 = success).
        try skip(4)
        guard try readU32() == 0 else {
            throw VNCError.authenticationFailed("The password or user name is wrong.")
        }
        usedCredentials = credentials
        macWrapKey = Data(key)
        NSLog("VNC: Mac RSA login accepted")
    }

    /// Asks the Mac to encrypt the session and switches to its records once
    /// it sends the key. Runs right after ServerInit, before anything else
    /// is sent, so no plaintext message can follow the switch.
    private func startMacEncryption(wrapKey: Data) throws {
        // ViewerInfo: u16 version 1, u32 app, app version 6.1.0, macOS 15.3.0,
        // then a 32-byte feature mask, all zero so the Mac sends no Apple-only
        // messages Moonbeam can't read.
        var viewerInfo: [UInt8] = [0x21, 0] + be16(0x3E) + be16(1) + be32(2)
        for part: UInt32 in [6, 1, 0, 15, 3, 0] {
            viewerInfo += be32(part)
        }
        viewerInfo += [UInt8](repeating: 0, count: 32)
        // SetEncryption, command 1: start, with AES-128 (method 1).
        let startEncryption: [UInt8] = [0x12, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1]
        try sendNow(viewerInfo + startEncryption)

        // The key comes as a FramebufferUpdate rectangle with encoding 1103.
        // Give up after 10 seconds rather than wait forever.
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let started = Date()
        var keyMessage: [UInt8]?
        do {
            while keyMessage == nil {
                let type = try readU8()
                switch type {
                case 0:
                    _ = try readU8()
                    let rectCount = Int(try readU16())
                    for _ in 0..<rectCount {
                        _ = try readU16(); _ = try readU16()
                        let w = Int(try readU16()), h = Int(try readU16())
                        let encoding = Int32(bitPattern: try readU32())
                        switch encoding {
                        case 1103: keyMessage = try readBytes(36)
                        case -223: try resizeFramebuffer(width: w, height: h)
                        default: throw VNCError.protocolError("unexpected encoding \(encoding) before encryption")
                        }
                    }
                case 2: // Bell
                    break
                case 3: // ServerCutText
                    try skip(3)
                    try skip(Int(Int32(bitPattern: try readU32()).magnitude))
                case 0x14: // Apple: the Mac's user session changed (8 bytes)
                    try skip(7)
                default:
                    throw VNCError.protocolError("unexpected message \(type) before encryption")
                }
            }
        } catch VNCError.connectionFailed(let reason) where reason == Self.closedReason && Date().timeIntervalSince(started) >= 9 {
            throw VNCError.connectionFailed("The Mac didn't turn on encryption. Turn off Mac Encryption in the VNC settings and try again.")
        }
        timeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let cipher = VNCMacCipher(wrapKey: wrapKey)
        guard let keyMessage, cipher.installKeyMessage(Data(keyMessage)) else {
            throw VNCError.protocolError("bad encryption key from the Mac")
        }
        // Everything the Mac sends from here on is in records, including any
        // bytes already read into the buffer.
        socketLock.lock()
        macRaw = Array(readBuffer[readStart..<readEnd])
        readStart = 0
        readEnd = 0
        macCipher = cipher
        macReads = true
        socketLock.unlock()
        // SetEncryption, command 2, still in plaintext; then our side switches too.
        try sendNow([0x12, 0, 0, 2, 0, 1, 0, 0])
        socketLock.lock()
        macWrites = true
        isEncrypted = true
        socketLock.unlock()
        NSLog("VNC: Mac encryption on")
    }

    private func readSecurityResult(clientMinor: Int) throws {
        let result = try readU32()
        guard result != 0 else { return }
        let reason = clientMinor == 8 ? (try? readReason()) ?? "" : ""
        throw VNCError.authenticationFailed(reason.isEmpty ? "The password or user name is wrong." : reason)
    }

    private func confirmLogin(to server: VNCLoginServer) throws {
        guard try askOnMain({ client, delegate, answer in
            delegate.vncClient(client, shouldSendLoginTo: server) { answer($0) }
        }) == true else {
            throw VNCError.cancelled
        }
    }

    private func obtainCredentials(needsUsername: Bool) throws -> VNCCredentials {
        if let saved = savedCredentials, !saved.password.isEmpty, !needsUsername || !saved.username.isEmpty {
            savedCredentials = nil
            return saved
        }
        let answer = try askOnMain { client, delegate, answer in
            delegate.vncClient(client, needsCredentialsWithUsername: needsUsername, completion: answer)
        }
        guard let answer else { throw VNCError.cancelled }
        return answer
    }

    /// Asks the delegate on the main queue and waits for its answer (nil when
    /// there's no delegate). Throws `.cancelled` if disconnect() comes first.
    private func askOnMain<T>(_ ask: @escaping (VNCClient, VNCClientDelegate, @escaping (T?) -> Void) -> Void) throws -> T? {
        let semaphore = DispatchSemaphore(value: 0)
        socketLock.lock()
        if cancelled {
            socketLock.unlock()
            throw VNCError.cancelled
        }
        credentialSemaphore = semaphore
        socketLock.unlock()
        var answer: T?
        DispatchQueue.main.async { [weak self] in
            guard let self, let delegate = self.delegate else {
                semaphore.signal()
                return
            }
            ask(self, delegate) { value in
                answer = value
                semaphore.signal()
            }
        }
        semaphore.wait()
        socketLock.lock()
        credentialSemaphore = nil
        let wasCancelled = cancelled
        socketLock.unlock()
        guard !wasCancelled else { throw VNCError.cancelled }
        return answer
    }

    // MARK: - Messages from the server

    private func messageLoop() throws {
        while true {
            let type = try readU8()
            switch type {
            case 0:
                try readFramebufferUpdate()
            case 1: // SetColourMapEntries (unused in true colour)
                _ = try readBytes(1)
                _ = try readU16()
                let count = Int(try readU16())
                try skip(count * 6)
            case 2: // Bell
                break
            case 0x14 where macCipher != nil: // Apple: user session changed
                try skip(7)
            case 3: // ServerCutText (Latin-1)
                try skip(3)
                let length = Int32(bitPattern: try readU32())
                // A negative length is the Extended Clipboard format, which we don't ask for.
                guard length >= 0, length <= 1024 * 1024 else {
                    try skip(Int(length.magnitude))
                    break
                }
                let bytes = try readBytes(Int(length))
                if let text = String(bytes: bytes, encoding: .isoLatin1), !text.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.delegate?.vncClient(self, didReceiveClipboard: text)
                    }
                }
            default:
                throw VNCError.protocolError("unknown message \(type)")
            }
        }
    }

    private func readFramebufferUpdate() throws {
        _ = try readU8()
        let rectCount = Int(try readU16())
        var changed = false
        var requestedNext = false
        for _ in 0..<rectCount {
            let x = Int(try readU16())
            let y = Int(try readU16())
            let w = Int(try readU16())
            let h = Int(try readU16())
            let encoding = Int32(bitPattern: try readU32())
            // Ask for the next update at the first pixel rect, so the server's wait
            // and encoding overlap with our decoding and drawing. Still only one
            // request is outstanding. Not earlier (at the header): some servers
            // answer the first full request with a pseudo-rect-only update and turn
            // the next incremental request into a full one.
            if !requestedNext, encoding == 0 || encoding == 1 || encoding == 16 {
                requestedNext = true
                requestNextUpdate()
            }
            switch encoding {
            case 0:
                try readRaw(x: x, y: y, w: w, h: h)
                changed = true
            case 1:
                try readCopyRect(x: x, y: y, w: w, h: h)
                changed = true
            case 16:
                try readZRLE(x: x, y: y, w: w, h: h)
                changed = true
            case -223: // DesktopSize
                try resizeFramebuffer(width: w, height: h)
                changed = true
            case -224: // LastRect
                break
            case 1103 where macCipher != nil: // Mac encryption: new key and IV
                guard let cipher = macCipher, cipher.installKeyMessage(Data(try readBytes(36))) else {
                    throw VNCError.protocolError("bad encryption key from the Mac")
                }
            default:
                throw VNCError.protocolError("unexpected encoding \(encoding)")
            }
            if encoding == -224 { break }
        }
        if changed, let image = makeImage() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.vncClient(self, didUpdateFramebuffer: image)
            }
        }
        if !requestedNext { requestNextUpdate() }
    }

    private func requestNextUpdate() {
        socketLock.lock()
        let paused = updatesPaused
        socketLock.unlock()
        // Input events also go through sendQueue, so use it here too to keep
        // messages from interleaving on the socket.
        if !paused {
            enqueueSend(updateRequest(incremental: true))
        }
    }

    private func checkBounds(x: Int, y: Int, w: Int, h: Int) throws {
        guard x >= 0, y >= 0, x + w <= framebufferWidth, y + h <= framebufferHeight else {
            throw VNCError.protocolError("rectangle outside the screen")
        }
    }

    private func readRaw(x: Int, y: Int, w: Int, h: Int) throws {
        try checkBounds(x: x, y: y, w: w, h: h)
        guard w > 0, h > 0 else { return }
        let fbWidth = framebufferWidth
        if fewerColors {
            for row in 0..<h {
                let bytes = try readBytes(w * 2)
                let start = (y + row) * fbWidth + x
                for i in 0..<w {
                    framebuffer[start + i] = Self.rgb565(UInt16(bytes[i * 2]) | UInt16(bytes[i * 2 + 1]) << 8)
                }
            }
            return
        }
        if x == 0 && w == fbWidth {
            try framebuffer.withUnsafeMutableBytes { buffer in
                try read(into: buffer.baseAddress! + y * fbWidth * 4, count: w * h * 4)
            }
        } else {
            for row in 0..<h {
                try framebuffer.withUnsafeMutableBytes { buffer in
                    try read(into: buffer.baseAddress! + ((y + row) * fbWidth + x) * 4, count: w * 4)
                }
            }
        }
        // Make sure the unused byte is opaque.
        for row in y..<(y + h) {
            let start = row * fbWidth + x
            for i in start..<(start + w) {
                framebuffer[i] |= 0xFF00_0000
            }
        }
    }

    private func readCopyRect(x: Int, y: Int, w: Int, h: Int) throws {
        let srcX = Int(try readU16())
        let srcY = Int(try readU16())
        try checkBounds(x: x, y: y, w: w, h: h)
        try checkBounds(x: srcX, y: srcY, w: w, h: h)
        guard w > 0, h > 0 else { return }
        let fbWidth = framebufferWidth
        framebuffer.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            // Copy rows in an order that's safe when the areas overlap.
            let rows: [Int] = srcY < y ? Array((0..<h).reversed()) : Array(0..<h)
            for row in rows {
                memmove(base + (y + row) * fbWidth + x, base + (srcY + row) * fbWidth + srcX, w * 4)
            }
        }
    }

    // MARK: - ZRLE

    private func inflateZRLE(_ input: [UInt8], maxOutput: Int) throws -> [UInt8] {
        if !zStreamReady {
            zStream = z_stream()
            guard inflateInit_(&zStream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw VNCError.protocolError("couldn't start zlib")
            }
            zStreamReady = true
        }
        var output = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 256 * 1024)
        var inputCopy = input
        try inputCopy.withUnsafeMutableBufferPointer { inBuffer in
            zStream.next_in = inBuffer.baseAddress
            zStream.avail_in = uInt(inBuffer.count)
            repeat {
                let produced: Int = try chunk.withUnsafeMutableBufferPointer { outBuffer in
                    zStream.next_out = outBuffer.baseAddress
                    zStream.avail_out = uInt(outBuffer.count)
                    let status = inflate(&zStream, Z_SYNC_FLUSH)
                    if status != Z_OK && status != Z_BUF_ERROR && status != Z_STREAM_END {
                        throw VNCError.protocolError("bad ZRLE data (zlib \(status))")
                    }
                    return outBuffer.count - Int(zStream.avail_out)
                }
                output.append(contentsOf: chunk[0..<produced])
                if output.count > maxOutput {
                    throw VNCError.protocolError("ZRLE rectangle decompresses to too much data")
                }
                if produced == 0 && zStream.avail_in == 0 { break }
                if produced < chunk.count && zStream.avail_in == 0 { break }
            } while true
            zStream.next_in = nil
        }
        return output
    }

    private func readZRLE(x: Int, y: Int, w: Int, h: Int) throws {
        try checkBounds(x: x, y: y, w: w, h: h)
        let length = Int(try readU32())
        guard length <= 64 * 1024 * 1024 else { throw VNCError.protocolError("ZRLE rectangle too large") }
        // Worst case per pixel is plain RLE (3-byte pixel + 1 run byte), plus a
        // subencoding byte and up to a 127-colour palette per 64x64 tile.
        let tiles = ((w + 63) / 64) * ((h + 63) / 64)
        let data = try inflateZRLE(try readBytes(length), maxOutput: w * h * 4 + tiles * (1 + 127 * 3) + 1024)
        var reader = ZRLEReader(data: data, fewerColors: fewerColors)
        let fbWidth = framebufferWidth

        try framebuffer.withUnsafeMutableBufferPointer { fb in
            var tileY = 0
            while tileY < h {
                let th = min(64, h - tileY)
                var tileX = 0
                while tileX < w {
                    let tw = min(64, w - tileX)
                    let originX = x + tileX, originY = y + tileY
                    @inline(__always) func put(_ index: Int, _ pixel: UInt32) {
                        fb[(originY + index / tw) * fbWidth + originX + index % tw] = pixel
                    }
                    let subencoding = try reader.u8()
                    let pixelCount = tw * th
                    switch subencoding {
                    case 0: // raw CPIXELs
                        for i in 0..<pixelCount { put(i, try reader.cpixel()) }
                    case 1: // solid
                        let pixel = try reader.cpixel()
                        for i in 0..<pixelCount { put(i, pixel) }
                    case 2...16: // packed palette
                        let paletteSize = Int(subencoding)
                        var palette = [UInt32]()
                        for _ in 0..<paletteSize { palette.append(try reader.cpixel()) }
                        let bits = paletteSize == 2 ? 1 : (paletteSize <= 4 ? 2 : 4)
                        let mask = (1 << bits) - 1
                        for row in 0..<th {
                            var byte = 0, bitsLeft = 0
                            for column in 0..<tw {
                                if bitsLeft == 0 {
                                    byte = Int(try reader.u8())
                                    bitsLeft = 8
                                }
                                bitsLeft -= bits
                                let index = (byte >> bitsLeft) & mask
                                guard index < paletteSize else { throw VNCError.protocolError("bad ZRLE palette index") }
                                put(row * tw + column, palette[index])
                            }
                        }
                    case 128: // plain RLE
                        var i = 0
                        while i < pixelCount {
                            let pixel = try reader.cpixel()
                            let run = try reader.runLength()
                            guard i + run <= pixelCount else { throw VNCError.protocolError("ZRLE run too long") }
                            for j in i..<(i + run) { put(j, pixel) }
                            i += run
                        }
                    case 130...255: // palette RLE
                        let paletteSize = Int(subencoding) - 128
                        var palette = [UInt32]()
                        for _ in 0..<paletteSize { palette.append(try reader.cpixel()) }
                        var i = 0
                        while i < pixelCount {
                            let value = Int(try reader.u8())
                            let index = value & 0x7F
                            guard index < paletteSize else { throw VNCError.protocolError("bad ZRLE palette index") }
                            let run = value & 0x80 != 0 ? try reader.runLength() : 1
                            guard i + run <= pixelCount else { throw VNCError.protocolError("ZRLE run too long") }
                            for j in i..<(i + run) { put(j, palette[index]) }
                            i += run
                        }
                    default:
                        throw VNCError.protocolError("bad ZRLE subencoding \(subencoding)")
                    }
                    tileX += 64
                }
                tileY += 64
            }
        }
    }

    // MARK: - Framebuffer

    private func resizeFramebuffer(width: Int, height: Int) throws {
        guard width <= Self.maxDimension, height <= Self.maxDimension, width * height <= Self.maxPixels else {
            throw VNCError.protocolError("desktop size \(width)x\(height) is too large")
        }
        framebufferWidth = max(0, width)
        framebufferHeight = max(0, height)
        framebuffer = [UInt32](repeating: 0xFF00_0000, count: framebufferWidth * framebufferHeight)
    }

    /// RGB565 to the framebuffer's 0xFFRRGGBB, scaling each channel to 8 bits.
    static func rgb565(_ value: UInt16) -> UInt32 {
        let r = UInt32(value >> 11) & 0x1F, g = UInt32(value >> 5) & 0x3F, b = UInt32(value) & 0x1F
        return 0xFF00_0000 | ((r << 3 | r >> 2) << 16) | ((g << 2 | g >> 4) << 8) | (b << 3 | b >> 2)
    }

    private func makeImage() -> CGImage? {
        guard framebufferWidth > 0, framebufferHeight > 0 else { return nil }
        let data = framebuffer.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: framebufferWidth, height: framebufferHeight,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: framebufferWidth * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Messages to the server

    private func updateRequest(incremental: Bool) -> [UInt8] {
        [3, incremental ? 1 : 0] + be16(0) + be16(0) + be16(UInt16(clamping: framebufferWidth)) + be16(UInt16(clamping: framebufferHeight))
    }

    /// Mouse buttons: 1 left, 2 middle, 4 right, 8/16 wheel up/down.
    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        let clampedX = UInt16(clamping: min(max(x, 0), max(framebufferWidth - 1, 0)))
        let clampedY = UInt16(clamping: min(max(y, 0), max(framebufferHeight - 1, 0)))
        enqueueSend([5, buttons] + be16(clampedX) + be16(clampedY))
    }

    func sendKey(_ keysym: UInt32, down: Bool) {
        enqueueSend([4, down ? 1 : 0, 0, 0] + be32(keysym))
    }

    func sendKeyPress(_ keysym: UInt32) {
        sendKey(keysym, down: true)
        sendKey(keysym, down: false)
    }

    /// ClientCutText: the protocol only carries Latin-1, so other characters become "?".
    func sendClipboard(_ text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let bytes = normalized.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : UInt8(ascii: "?") }
        guard bytes.count <= 1024 * 1024 else { return }
        enqueueSend([6, 0, 0, 0] + be32(UInt32(bytes.count)) + bytes)
    }

    private func be16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    private func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}

/// Reads ZRLE tile data. CPIXELs are 3 bytes (B, G, R) at 32bpp, or one
/// little-endian RGB565 value at 16bpp.
private struct ZRLEReader {
    let data: [UInt8]
    let fewerColors: Bool
    var offset = 0

    init(data: [UInt8], fewerColors: Bool) {
        self.data = data
        self.fewerColors = fewerColors
    }

    mutating func u8() throws -> UInt8 {
        guard offset < data.count else { throw VNCError.protocolError("ZRLE data ended early") }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func cpixel() throws -> UInt32 {
        if fewerColors {
            guard offset + 2 <= data.count else { throw VNCError.protocolError("ZRLE data ended early") }
            defer { offset += 2 }
            return VNCClient.rgb565(UInt16(data[offset]) | UInt16(data[offset + 1]) << 8)
        }
        guard offset + 3 <= data.count else { throw VNCError.protocolError("ZRLE data ended early") }
        defer { offset += 3 }
        return 0xFF00_0000 | UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16
    }

    mutating func runLength() throws -> Int {
        var length = 1
        while true {
            let byte = try u8()
            length += Int(byte)
            if byte != 255 { return length }
        }
    }
}
