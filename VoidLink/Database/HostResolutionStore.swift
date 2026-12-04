//
//  HostResolutionStore.swift
//  Moonbeam
//
//  Per-host custom resolutions, kept in UserDefaults (keyed by host UUID)
//  so the Core Data model doesn't change.
//

import Foundation
import CoreGraphics

struct HostResolution: Codable, Hashable {
    var width: Int
    var height: Int

    var title: String { "\(width) × \(height)" }

    /// Video encoders want even dimensions; Sunshine rejects anything else.
    static let validRange = 256...7680
    var isValid: Bool {
        Self.validRange.contains(width) && Self.validRange.contains(height)
            && width % 2 == 0 && height % 2 == 0
    }
}

@objc(HostResolutionStore)
final class HostResolutionStore: NSObject {
    struct Record: Codable, Equatable {
        var resolutions: [HostResolution] = []
        /// Index into `resolutions`, or nil to use the stream settings resolution.
        var selectedIndex: Int?

        var selected: HostResolution? {
            selectedIndex.flatMap { resolutions.indices.contains($0) ? resolutions[$0] : nil }
        }
    }

    private static func key(_ hostUUID: String) -> String { "moonbeam.hostResolutions.\(hostUUID)" }

    static func load(hostUUID: String?) -> Record {
        guard let hostUUID, !hostUUID.isEmpty,
              let data = UserDefaults.standard.data(forKey: key(hostUUID)),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return Record() }
        return record
    }

    static func save(_ record: Record, hostUUID: String?) {
        guard let hostUUID, !hostUUID.isEmpty else { return }
        if record == Record() {
            UserDefaults.standard.removeObject(forKey: key(hostUUID))
        } else if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: key(hostUUID))
        }
    }

    /// The resolution picked for this host, or .zero to use the stream settings resolution.
    @objc static func selectedResolution(forHostUUID hostUUID: String?) -> CGSize {
        guard let selected = load(hostUUID: hostUUID).selected, selected.isValid else { return .zero }
        return CGSize(width: selected.width, height: selected.height)
    }

    @objc static func removeAll(forHostUUID hostUUID: String?) {
        guard let hostUUID, !hostUUID.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: key(hostUUID))
    }
}
