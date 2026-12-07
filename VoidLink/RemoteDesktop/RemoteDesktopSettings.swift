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

    enum DisplayScale: Int {
        /// The screen's own scale at Fit Screen (200% on Retina), else 100%.
        case auto = 0
        case percent100 = 1
        case percent150 = 2
        case percent200 = 3
    }

    enum Sound: Int {
        case off = 0
        /// Sound keeps playing on the PC's own speakers.
        case onPC = 1
        /// The default.
        case onDevice = 2
    }

    enum Network: Int {
        case bestQuality = 0
        /// No wallpaper, themes, font smoothing or animations.
        case lowBandwidth = 1
    }

    private static func flag(_ name: String, _ hostProtocol: HostProtocol, default defaultValue: Bool) -> Bool {
        let flagKey = key(name, hostProtocol)
        return UserDefaults.standard.object(forKey: flagKey) == nil ? defaultValue : UserDefaults.standard.bool(forKey: flagKey)
    }

    static func keepsScreenOn(for hostProtocol: HostProtocol) -> Bool {
        flag("keepScreenOn", hostProtocol, default: true)
    }

    /// Reconnect after the connection drops (not after a failed login).
    static func reconnects(for hostProtocol: HostProtocol) -> Bool {
        flag("reconnect", hostProtocol, default: true)
    }

    static var vncViewOnly: Bool { flag("viewOnly", .VNC, default: false) }
    /// macOS Screen Sharing's own login and encryption (security type 33), for
    /// VNC and Unlock Mac. Also shown in the Sunshine settings (same key).
    static var vncMacEncryption: Bool { flag("macEncryption", .VNC, default: true) }
    static func syncsClipboard(for hostProtocol: HostProtocol) -> Bool {
        flag("clipboard", hostProtocol, default: true)
    }
    /// 16-bit colour: about a third less data.
    static var vncFewerColors: Bool { UserDefaults.standard.integer(forKey: key("pictureQuality", .VNC)) == 1 }

    static var rdpDisplayScale: DisplayScale {
        DisplayScale(rawValue: UserDefaults.standard.integer(forKey: key("displayScale", .RDP))) ?? .auto
    }

    static var rdpSound: Sound {
        let soundKey = key("sound", .RDP)
        guard UserDefaults.standard.object(forKey: soundKey) != nil else { return .onDevice }
        return Sound(rawValue: UserDefaults.standard.integer(forKey: soundKey)) ?? .onDevice
    }

    static var rdpNetwork: Network {
        Network(rawValue: UserDefaults.standard.integer(forKey: key("network", .RDP))) ?? .bestQuality
    }

    /// Trackpad mode: how far the pointer moves for the finger's movement,
    /// relative to the desktop as drawn.
    static let pointerSpeedRange: ClosedRange<Double> = 0.5...4
    static let defaultPointerSpeed = 1.5

    static func pointerSpeed(for hostProtocol: HostProtocol) -> Double {
        let speedKey = key("pointerSpeed", hostProtocol)
        guard UserDefaults.standard.object(forKey: speedKey) != nil else { return defaultPointerSpeed }
        let saved = UserDefaults.standard.double(forKey: speedKey)
        return min(max(saved, pointerSpeedRange.lowerBound), pointerSpeedRange.upperBound)
    }

    /// Saves the speed and tells the sidebar, which can be open in another
    /// window while the viewer changes it.
    static func setPointerSpeed(_ speed: Double, for hostProtocol: HostProtocol) {
        UserDefaults.standard.set(speed, forKey: key("pointerSpeed", hostProtocol))
        NotificationCenter.default.post(name: pointerSpeedDidChangeNotification, object: nil,
                                        userInfo: ["protocol": Int(hostProtocol.rawValue), "speed": speed])
    }

    /// Steps of 0.1, so the label doesn't flicker between values.
    static func roundedPointerSpeed(_ speed: Double) -> Double {
        (min(max(speed, pointerSpeedRange.lowerBound), pointerSpeedRange.upperBound) * 10).rounded() / 10
    }

    static func pointerSpeedText(_ speed: Double) -> String {
        String(format: "%.1f×", speed)
    }

    static let pointerSpeedDidChangeNotification = Notification.Name("MBRemoteDesktopPointerSpeedDidChange")

    /// Posted by the settings sidebar's Mode row; `userInfo` "protocol" is
    /// the HostProtocol raw value. The Hosts screen switches to that mode.
    @objc static let hostModeRequestedNotification = Notification.Name("MBHostModeRequested")
    /// Posted by the Hosts screen after the mode changes, so the sidebar
    /// shows that mode's settings.
    @objc static let hostModeDidChangeNotification = Notification.Name("MBHostModeDidChange")
}
