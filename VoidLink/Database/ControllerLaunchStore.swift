//
//  ControllerLaunchStore.swift
//  Moonbeam
//
//  Per-host "Launch with Controller" app: when a game controller is
//  connected, the host card's Launch button starts this app instead of the
//  first one. Kept in UserDefaults (keyed by host UUID) so the Core Data
//  model doesn't change.
//

import Foundation
import GameController

@objc(ControllerLaunchStore)
final class ControllerLaunchStore: NSObject {
    private static func key(_ hostUUID: String) -> String { "moonbeam.controllerLaunchApp.\(hostUUID)" }

    /// The app ID set for this host, or nil.
    @objc static func appID(hostUUID: String?) -> String? {
        guard let hostUUID, !hostUUID.isEmpty else { return nil }
        return UserDefaults.standard.string(forKey: key(hostUUID))
    }

    /// Sets the host's app (replacing any other), or clears it with nil.
    @objc static func setAppID(_ appID: String?, hostUUID: String?) {
        guard let hostUUID, !hostUUID.isEmpty else { return }
        if let appID, !appID.isEmpty {
            UserDefaults.standard.set(appID, forKey: key(hostUUID))
        } else {
            UserDefaults.standard.removeObject(forKey: key(hostUUID))
        }
    }

    @objc static func isControllerApp(_ app: TemporaryApp) -> Bool {
        guard let id = app.id, !id.isEmpty else { return false }
        return appID(hostUUID: app.host?.uuid) == id
    }

    /// A real gamepad (not on-screen controls or the Siri Remote).
    @objc static var hasConnectedGamepad: Bool {
        GCController.controllers().contains { $0.extendedGamepad != nil }
    }
}
