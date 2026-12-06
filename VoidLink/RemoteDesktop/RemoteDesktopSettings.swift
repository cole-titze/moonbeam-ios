//
//  RemoteDesktopSettings.swift
//  Moonbeam
//
//  Settings for VNC and RDP hosts, kept apart from the Sunshine stream
//  settings (none of which apply to them). Each mode has its own copy; the
//  viewer reads them when it opens. Unlock Mac uses the VNC settings.
//

import SwiftUI
import UIKit

@objc final class RemoteDesktopSettings: NSObject {
    enum TouchMode: Int {
        /// Tap where you touch; drag to drag.
        case direct = 0
        /// Drag to move the pointer, tap to click, touch and hold then drag to drag.
        case trackpad = 1
    }

    enum DesktopSize: Int {
        /// Landscape, up to 2x the screen's size in points.
        case fitScreen = 0
        case hd1080 = 1
        case qhd1440 = 2

        var pixels: (width: Int, height: Int)? {
            switch self {
            case .fitScreen: return nil
            case .hd1080: return (1920, 1080)
            case .qhd1440: return (2560, 1440)
            }
        }
    }

    fileprivate static func key(_ name: String, _ hostProtocol: HostProtocol) -> String {
        "MBRemoteDesktop.\(hostProtocol == .RDP ? "RDP" : "VNC").\(name)"
    }

    static func touchMode(for hostProtocol: HostProtocol) -> TouchMode {
        TouchMode(rawValue: UserDefaults.standard.integer(forKey: key("touchMode", hostProtocol))) ?? .direct
    }

    static func reversesScrolling(for hostProtocol: HostProtocol) -> Bool {
        UserDefaults.standard.bool(forKey: key("reverseScrolling", hostProtocol))
    }

    static var rdpDesktopSize: DesktopSize {
        DesktopSize(rawValue: UserDefaults.standard.integer(forKey: key("desktopSize", .RDP))) ?? .fitScreen
    }

    /// Posted by the settings sidebar's Mode row; `userInfo` "protocol" is
    /// the HostProtocol raw value. The Hosts screen switches to that mode.
    @objc static let hostModeRequestedNotification = Notification.Name("MBHostModeRequested")
    /// Posted by the Hosts screen after the mode changes, so the sidebar
    /// shows that mode's settings.
    @objc static let hostModeDidChangeNotification = Notification.Name("MBHostModeDidChange")
}
