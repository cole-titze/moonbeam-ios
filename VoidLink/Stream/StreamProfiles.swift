//
//  StreamProfiles.swift
//  Moonbeam
//
//  Named sets of stream settings (resolution, frame rate, bitrate, codec,
//  HDR). Stored in UserDefaults to avoid a database schema change.
//

import Foundation

struct StreamProfile: Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var width: Int
    var height: Int
    var framerate: Int
    var bitrateKbps: Int
    var preferredCodec: Int32
    var enableHdr: Bool
}

@objc class StreamProfileManager: NSObject {
    @objc static let shared = StreamProfileManager()

    // Selection values for the settings picker; profiles use their index + profileBase.
    @objc static let selectionManual = 0
    @objc static let profileBase = 1

    private static let profilesKey = "streamProfiles"
    private static let selectionKey = "streamProfileSelection" // "manual" or a profile UUID

    private let defaults = UserDefaults.standard

    // The profile chosen when the current stream started (nil = manual settings).
    private(set) var sessionProfile: StreamProfile?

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
        case manual, profile(UUID)
    }

    var selection: Selection {
        get {
            switch defaults.string(forKey: Self.selectionKey) {
            case let value?: return UUID(uuidString: value).map { .profile($0) } ?? .manual
            case nil: return .manual
            }
        }
        set {
            switch newValue {
            case .manual: defaults.set("manual", forKey: Self.selectionKey)
            case .profile(let id): defaults.set(id.uuidString, forKey: Self.selectionKey)
            }
        }
    }

    /// Picker value for the current selection.
    var selectionValue: Int {
        get {
            switch selection {
            case .manual: return Self.selectionManual
            case .profile(let id):
                return profiles.firstIndex { $0.id == id }.map { $0 + Self.profileBase } ?? Self.selectionManual
            }
        }
        set {
            let list = profiles
            if newValue >= Self.profileBase, newValue - Self.profileBase < list.count {
                selection = .profile(list[newValue - Self.profileBase].id)
            } else {
                selection = .manual
            }
        }
    }

    // MARK: - Starting a stream

    /// Picks the profile for a new stream. Returns its name, or nil for manual settings.
    @objc func beginStream() -> String? {
        switch selection {
        case .manual: sessionProfile = nil
        case .profile(let id): sessionProfile = profiles.first { $0.id == id }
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

    /// One-line summary, e.g. "2560×1440 · 120 fps · 80 Mbps · HDR".
    static func summary(_ profile: StreamProfile) -> String {
        var parts = ["\(profile.width)×\(profile.height)", "\(profile.framerate) fps",
                     String(format: "%g Mbps", Double(profile.bitrateKbps) / 1000)]
        if profile.enableHdr { parts.append("HDR") }
        return parts.joined(separator: " · ")
    }
}
