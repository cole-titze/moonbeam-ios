//
//  RemoteDesktopAddress.swift
//  Moonbeam
//
//  Parses the address typed for a VNC or RDP host: a hostname or IP with an
//  optional port. Foundation only, so the parsing tests (Tests/AddressParsing)
//  can build it on its own.
//
//    10.42.0.50            no port (the protocol's default)
//    10.42.0.50:5901       port 5901
//    [2001:db8::1]:5901    IPv6 needs brackets with a port
//    2001:db8::1           a bare IPv6 address, no port
//    VNC only:
//    10.42.0.50:1          display 1 = port 5901 (numbers below 100 are displays)
//    10.42.0.50::5901      always a port (VNC viewers' double-colon form)
//

import Foundation

@objc(RemoteDesktopAddress)
final class RemoteDesktopAddress: NSObject {
    /// Hostname or IP address, without brackets.
    @objc let host: String
    /// The port, or 0 if none was given (use the protocol's default).
    @objc let port: Int

    @objc static let defaultVNCPort = 5900
    @objc static let defaultRDPPort = 3389
    /// host:N with N below this is a VNC display number (port 5900 + N).
    static let displayNumberLimit = 100

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// Nil if the text isn't a usable address or the port is out of range.
    @objc(parse:vnc:)
    static func parse(_ text: String, vnc: Bool) -> RemoteDesktopAddress? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        let host: Substring
        var rest: Substring
        var bracketed = false
        if input.hasPrefix("[") {
            // [IPv6] or [IPv6]:port
            guard let close = input.firstIndex(of: "]") else { return nil }
            host = input[input.index(after: input.startIndex)..<close]
            guard isIPv6(String(host)) else { return nil }
            rest = input[input.index(after: close)...]
            bracketed = true
        } else if isIPv6(input) {
            return RemoteDesktopAddress(host: input, port: 0)
        } else if let colon = input.firstIndex(of: ":") {
            host = input[..<colon]
            rest = input[colon...]
        } else {
            host = Substring(input)
            rest = ""
        }
        guard bracketed || isValidHost(host) else { return nil }

        if rest.isEmpty {
            return RemoteDesktopAddress(host: String(host), port: 0)
        }
        // ":port", or for VNC "::port" (always a port, never a display).
        var isDisplayForm = vnc
        if vnc, rest.hasPrefix("::") {
            rest = rest.dropFirst(2)
            isDisplayForm = false
        } else if rest.hasPrefix(":") {
            rest = rest.dropFirst()
        } else {
            return nil
        }
        guard let number = parseNumber(rest) else { return nil }
        if isDisplayForm, number < displayNumberLimit {
            return RemoteDesktopAddress(host: String(host), port: defaultVNCPort + number)
        }
        guard (1...65535).contains(number) else { return nil }
        return RemoteDesktopAddress(host: String(host), port: number)
    }

    /// A port typed on its own (Edit Host's port field): blank is the
    /// default (0), otherwise 1-65535. Returns nil if invalid.
    static func parsePort(_ text: String) -> Int? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return 0 }
        guard let number = parseNumber(Substring(input)), (1...65535).contains(number) else { return nil }
        return number
    }

    /// host:port for showing, with brackets for IPv6. For VNC, a port below
    /// 100 uses host::port so parsing it back doesn't read a display number.
    @objc(displayStringForHost:port:vnc:)
    static func displayString(host: String, port: Int, vnc: Bool) -> String {
        let name = host.contains(":") ? "[\(host)]" : host
        let separator = vnc && port < displayNumberLimit ? "::" : ":"
        return name + separator + String(port)
    }

    private static func parseNumber(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 5, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func isIPv6(_ text: String) -> Bool {
        // Allow a zone (fe80::1%en0).
        let address = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var storage = in6_addr()
        return text.contains(":") && inet_pton(AF_INET6, address, &storage) == 1
    }

    private static func isValidHost(_ host: Substring) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]/@?#:"))
        return host.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }
}
