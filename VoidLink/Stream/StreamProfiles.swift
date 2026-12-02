//
//  StreamProfiles.swift
//  Moonbeam
//
//  Named sets of video settings (resolution, frame rate, bitrate, codec,
//  HDR). One profile is always selected; the video rows in Settings show and
//  edit it, and are saved back into it. Stored in UserDefaults to avoid a
//  database schema change.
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
    /// The resolution picker's choice: 0–4 presets, 5 custom. nil for profiles
    /// saved before this existed; those match a preset by size or use custom.
    var resolutionSelection: Int?
}

@objc class StreamProfileManager: NSObject {
    @objc static let shared = StreamProfileManager()

    private static let profilesKey = "streamProfiles"
    private static let selectionKey = "streamProfileSelection" // the selected profile's UUID

    private let defaults = UserDefaults.standard

    private override init() {
        super.init()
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
        }
    }

    /// The saved selection, if it names an existing profile. Older builds stored
    /// "manual" or "auto" here, which name no profile.
    var selectedProfileID: UUID? {
        guard let value = defaults.string(forKey: Self.selectionKey),
              let id = UUID(uuidString: value),
              profiles.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Picker value for the selected profile (its position in the list).
    var selectedIndex: Int {
        let list = profiles
        guard let id = selectedProfileID else { return 0 }
        return list.firstIndex { $0.id == id } ?? 0
    }

    var selectedProfile: StreamProfile? {
        let list = profiles
        guard !list.isEmpty else { return nil }
        return list[min(selectedIndex, list.count - 1)]
    }

    func select(index: Int) {
        let list = profiles
        guard list.indices.contains(index) else { return }
        defaults.set(list[index].id.uuidString, forKey: Self.selectionKey)
    }

    /// Makes sure a valid profile is selected. With no valid selection (first
    /// launch, or a build that had Manual/Auto), a "Default" profile is made from
    /// the current video settings and selected, so nothing changes for the user.
    /// Returns true when it created that profile.
    @discardableResult
    func ensureSelectedProfile(makeDefault: () -> StreamProfile) -> Bool {
        guard selectedProfileID == nil else { return false }
        let profile = makeDefault()
        profiles = profiles + [profile]
        defaults.set(profile.id.uuidString, forKey: Self.selectionKey)
        return true
    }

    // MARK: - Starting a stream

    /// The selected profile's name, for the stream log. The video settings it
    /// holds are already the saved settings, since Settings keeps them in sync.
    @objc func beginStream() -> String? {
        selectedProfile?.name
    }

    // MARK: - Editing

    func makeProfile(name: String, width: Int, height: Int, framerate: Int, bitrateKbps: Int,
                     preferredCodec: Int32, enableHdr: Bool, resolutionSelection: Int?) -> StreamProfile {
        StreamProfile(name: name, width: width, height: height, framerate: framerate,
                      bitrateKbps: bitrateKbps, preferredCodec: preferredCodec, enableHdr: enableHdr,
                      resolutionSelection: resolutionSelection)
    }

    func add(_ profile: StreamProfile) {
        profiles = profiles + [profile]
    }

    func update(_ profile: StreamProfile) {
        profiles = profiles.map { $0.id == profile.id ? profile : $0 }
    }

    /// Deletes a profile unless it's the last one. The selection moves to the
    /// first profile if the deleted one was selected.
    @discardableResult
    func delete(id: UUID) -> Bool {
        let list = profiles
        guard list.count > 1 else { return false }
        let wasSelected = selectedProfileID == id
        profiles = list.filter { $0.id != id }
        if wasSelected { select(index: 0) }
        return true
    }

    /// One-line summary, e.g. "2560×1440 · 120 fps · 80 Mbps · HDR".
    static func summary(_ profile: StreamProfile) -> String {
        var parts = ["\(profile.width)×\(profile.height)", "\(profile.framerate) fps",
                     String(format: "%g Mbps", Double(profile.bitrateKbps) / 1000)]
        if profile.enableHdr { parts.append("HDR") }
        return parts.joined(separator: " · ")
    }
}
