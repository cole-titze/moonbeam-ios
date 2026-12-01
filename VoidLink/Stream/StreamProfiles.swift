//
//  StreamProfiles.swift
//  Moonbeam
//
//  Named sets of stream settings (resolution, frame rate, bitrate, codec,
//  HDR) and an Auto mode that picks one before each stream:
//  - network type (wired / Wi-Fi / cellular) from NWPathMonitor
//  - latency to the host, from a TCP connect timed when its app list opens
//  - learning: if a stream keeps reporting a poor connection, Auto starts
//    below that bitrate on the same network type for a week
//  Hosts have no bandwidth test, so this can't measure real throughput.
//
//  Stored in UserDefaults to avoid a database schema change.
//

import Foundation
import Network

struct StreamProfile: Codable, Equatable {
    enum NetworkRule: Int, Codable, CaseIterable {
        case any = 0
        case wifiOrWired = 1
        case cellular = 2
    }

    var id: UUID = UUID()
    var name: String
    var width: Int
    var height: Int
    var framerate: Int
    var bitrateKbps: Int
    var preferredCodec: Int32
    var enableHdr: Bool
    var network: NetworkRule = .any
    var maxLatencyMs: Int = 0 // 0 = any
}

@objc class StreamProfileManager: NSObject {
    @objc static let shared = StreamProfileManager()

    // Selection values for the settings picker; profiles use their index + profileBase.
    @objc static let selectionManual = 0
    @objc static let selectionAuto = 1
    @objc static let profileBase = 2

    enum NetworkKind: String { case wired, wifi, cellular, other }

    private static let profilesKey = "streamProfiles"
    private static let selectionKey = "streamProfileSelection" // "manual", "auto" or a profile UUID
    private static let ceilingKeyPrefix = "streamProfilePoorBitrate." // + NetworkKind
    private static let latencyFreshness: TimeInterval = 10 * 60
    private static let learningLifetime: TimeInterval = 7 * 24 * 3600
    // Poor-connection reports within this window that count as a bad session.
    private static let poorWindow: TimeInterval = 60
    private static let poorReportsToLearn = 3

    private let defaults = UserDefaults.standard
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var currentPath: NWPath?
    private var latencies: [String: (ms: Int, date: Date)] = [:]

    // The profile chosen when the current stream started (nil = manual settings).
    private(set) var sessionProfile: StreamProfile?
    private var sessionNetwork: NetworkKind = .other
    private var poorReports: [Date] = []
    private var poorSince: Date?
    private var learnedThisSession = false
    private var latencyMeasuredAt: [String: Date] = [:]

    private override init() {
        super.init()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.lock.lock()
            self?.currentPath = path
            self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "com.half-built.moonbeam.network-path"))
    }

    // MARK: - Storage

    var profiles: [StreamProfile] {
        get {
            guard let data = defaults.data(forKey: Self.profilesKey),
                  let list = try? JSONDecoder().decode([StreamProfile].self, from: data) else { return [] }
            return list
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.profilesKey)
            // Drop a selection that points at a deleted profile.
            if case .profile(let id) = selection, !newValue.contains(where: { $0.id == id }) {
                selection = .manual
            }
        }
    }

    enum Selection: Equatable {
        case manual, auto, profile(UUID)
    }

    var selection: Selection {
        get {
            switch defaults.string(forKey: Self.selectionKey) {
            case "auto": return .manual // Auto is hidden for now (#83)
            case let value?: return UUID(uuidString: value).map { .profile($0) } ?? .manual
            case nil: return .manual
            }
        }
        set {
            switch newValue {
            case .manual: defaults.set("manual", forKey: Self.selectionKey)
            case .auto: defaults.set("auto", forKey: Self.selectionKey)
            case .profile(let id): defaults.set(id.uuidString, forKey: Self.selectionKey)
            }
        }
    }

    /// Picker value for the current selection.
    var selectionValue: Int {
        get {
            switch selection {
            case .manual: return Self.selectionManual
            case .auto: return Self.selectionAuto
            case .profile(let id):
                return profiles.firstIndex { $0.id == id }.map { $0 + Self.profileBase } ?? Self.selectionManual
            }
        }
        set {
            let list = profiles
            if newValue == Self.selectionAuto {
                selection = .auto
            } else if newValue >= Self.profileBase, newValue - Self.profileBase < list.count {
                selection = .profile(list[newValue - Self.profileBase].id)
            } else {
                selection = .manual
            }
        }
    }

    // MARK: - Network and latency

    var currentNetwork: NetworkKind {
        lock.lock()
        defer { lock.unlock() }
        guard let path = currentPath, path.status == .satisfied else { return .other }
        if path.usesInterfaceType(.wiredEthernet) { return .wired }
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        return .other
    }

    /// Times a TCP connect to the host (best of 3) and caches it for Auto.
    @objc func measureLatency(hostKey: String, address: String, port: UInt16) {
        guard let hostname = Self.hostname(from: address), let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        // The app list refreshes often; check at most once a minute per host.
        lock.lock()
        let recent = latencyMeasuredAt[hostKey].map { Date().timeIntervalSince($0) < 60 } ?? false
        if !recent { latencyMeasuredAt[hostKey] = Date() }
        lock.unlock()
        if recent { return }
        let queue = DispatchQueue(label: "com.half-built.moonbeam.latency")
        var best = Int.max
        func attempt(_ remaining: Int) {
            guard remaining > 0 else {
                if best != Int.max { self.storeLatency(best, for: hostKey) }
                return
            }
            let connection = NWConnection(host: NWEndpoint.Host(hostname), port: nwPort, using: .tcp)
            let start = DispatchTime.now()
            var finished = false
            let finish: (Bool) -> Void = { connected in
                guard !finished else { return }
                finished = true
                if connected {
                    let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
                    best = min(best, ms)
                }
                connection.cancel()
                attempt(remaining - 1)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .waiting: finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { finish(false) }
        }
        queue.async { attempt(3) }
    }

    private func storeLatency(_ ms: Int, for hostKey: String) {
        lock.lock()
        latencies[hostKey] = (ms, Date())
        lock.unlock()
    }

    private func freshLatency(for hostKey: String?) -> Int? {
        guard let hostKey else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = latencies[hostKey], Date().timeIntervalSince(entry.date) < Self.latencyFreshness else { return nil }
        return entry.ms
    }

    // "1.2.3.4", "host:47989", "[fe80::1]:47989" or "fe80::1" -> hostname
    static func hostname(from address: String) -> String? {
        var host = address.trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            host = String(host[host.index(after: host.startIndex)..<end])
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host.isEmpty ? nil : host
    }

    // MARK: - Choosing a profile

    private func ceilingKey(_ network: NetworkKind) -> String { Self.ceilingKeyPrefix + network.rawValue }

    /// Bitrate Auto should stay under on this network type, learned from a poor stream.
    func learnedCeiling(for network: NetworkKind) -> Int? {
        guard let entry = defaults.dictionary(forKey: ceilingKey(network)),
              let kbps = entry["kbps"] as? Int, let time = entry["date"] as? TimeInterval,
              Date().timeIntervalSince1970 - time < Self.learningLifetime else { return nil }
        return kbps
    }

    private func matches(_ profile: StreamProfile, network: NetworkKind, latency: Int?) -> Bool {
        switch profile.network {
        case .any: break
        case .wifiOrWired: if network != .wifi && network != .wired { return false }
        case .cellular: if network != .cellular { return false }
        }
        // Unknown latency doesn't rule a profile out.
        if profile.maxLatencyMs > 0, let latency, latency > profile.maxLatencyMs { return false }
        return true
    }

    /// The profile Auto would use now, or nil for the manual settings.
    func autoProfile(hostKey: String?, network: NetworkKind) -> StreamProfile? {
        let latency = freshLatency(for: hostKey)
        var candidates = profiles.filter { matches($0, network: network, latency: latency) }
        if let ceiling = learnedCeiling(for: network) {
            let below = candidates.filter { $0.bitrateKbps < ceiling }
            // If nothing fits under what struggled, use the lowest that matches.
            candidates = below.isEmpty ? Array(candidates.sorted { $0.bitrateKbps < $1.bitrateKbps }.prefix(1)) : below
        }
        return candidates.max { $0.bitrateKbps < $1.bitrateKbps }
    }

    /// Picks the profile for a new stream. Returns its name, or nil for manual settings.
    @objc func beginStream(hostKey: String?, usesUSBTunnel: Bool) -> String? {
        let network: NetworkKind = usesUSBTunnel ? .wired : currentNetwork
        sessionNetwork = network
        poorReports.removeAll()
        poorSince = nil
        learnedThisSession = false
        switch selection {
        case .manual: sessionProfile = nil
        case .profile(let id): sessionProfile = profiles.first { $0.id == id }
        case .auto: sessionProfile = autoProfile(hostKey: hostKey, network: network)
        }
        return sessionProfile?.name
    }

    /// Overrides the stream's video settings with the session's profile, if any.
    @objc func apply(to settings: TemporarySettings) {
        guard let profile = sessionProfile else { return }
        settings.width = NSNumber(value: profile.width)
        settings.height = NSNumber(value: profile.height)
        settings.framerate = NSNumber(value: profile.framerate)
        settings.bitrate = NSNumber(value: profile.bitrateKbps)
        settings.preferredCodec = profile.preferredCodec
        settings.enableHdr = profile.enableHdr
    }

    // MARK: - Learning during a stream

    /// Call on each poor-connection report. Returns a message to show once the
    /// stream has struggled enough to learn from, else nil.
    @objc func notePoorConnection(bitrateKbps: Int) -> String? {
        let now = Date()
        if poorSince == nil { poorSince = now }
        poorReports.append(now)
        poorReports.removeAll { now.timeIntervalSince($0) > Self.poorWindow }
        guard poorReports.count >= Self.poorReportsToLearn else { return nil }
        return learn(bitrateKbps: bitrateKbps)
    }

    /// Call ~20 s after a poor report: learns if the connection has stayed poor since.
    @objc func noteSustainedPoorConnection(bitrateKbps: Int) -> String? {
        guard let since = poorSince, Date().timeIntervalSince(since) >= 19 else { return nil }
        return learn(bitrateKbps: bitrateKbps)
    }

    @objc func noteConnectionOkay() {
        poorSince = nil
    }

    /// Clears what Auto learned from poor streams.
    func resetLearning() {
        for kind in [NetworkKind.wired, .wifi, .cellular, .other] {
            defaults.removeObject(forKey: ceilingKey(kind))
        }
    }

    private func learn(bitrateKbps: Int) -> String? {
        guard !learnedThisSession else { return nil }
        learnedThisSession = true
        let now = Date()

        let existing = learnedCeiling(for: sessionNetwork)
        let ceiling = min(existing ?? Int.max, bitrateKbps)
        defaults.set(["kbps": ceiling, "date": now.timeIntervalSince1970], forKey: ceilingKey(sessionNetwork))

        let lower = profiles.filter { $0.bitrateKbps < bitrateKbps }.max { $0.bitrateKbps < $1.bitrateKbps }
        if let lower {
            return String(format: "Poor connection. Try the \"%@\" profile; Auto will start lower next time on this network.".localized, lower.name)
        }
        return "Poor connection. Auto will start lower next time on this network.".localized
    }

    // MARK: - Editing

    func makeProfile(name: String, width: Int, height: Int, framerate: Int, bitrateKbps: Int,
                     preferredCodec: Int32, enableHdr: Bool) -> StreamProfile {
        StreamProfile(name: name, width: width, height: height, framerate: framerate,
                      bitrateKbps: bitrateKbps, preferredCodec: preferredCodec, enableHdr: enableHdr)
    }

    func add(_ profile: StreamProfile) {
        profiles = profiles + [profile]
    }

    func update(_ profile: StreamProfile) {
        profiles = profiles.map { $0.id == profile.id ? profile : $0 }
    }

    func delete(id: UUID) {
        profiles = profiles.filter { $0.id != id }
    }

    /// One-line summary, e.g. "2560×1440 · 120 fps · 80 Mbps · Wi-Fi/wired · ≤20 ms".
    static func summary(_ profile: StreamProfile) -> String {
        var parts = ["\(profile.width)×\(profile.height)", "\(profile.framerate) fps",
                     String(format: "%g Mbps", Double(profile.bitrateKbps) / 1000)]
        if profile.enableHdr { parts.append("HDR") }
        switch profile.network {
        case .any: break
        case .wifiOrWired: parts.append("Wi-Fi/wired".localized)
        case .cellular: parts.append("Cellular".localized)
        }
        if profile.maxLatencyMs > 0 { parts.append("≤\(profile.maxLatencyMs) ms") }
        return parts.joined(separator: " · ")
    }
}
