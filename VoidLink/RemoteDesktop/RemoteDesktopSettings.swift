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

    /// Posted by the settings sidebar's mode switcher; `userInfo` "protocol"
    /// is the HostProtocol raw value. The Hosts screen switches to that mode
    /// (and the sidebar follows, since both read "MBHostMode").
    @objc static let hostModeRequestedNotification = Notification.Name("MBHostModeRequested")
    static let hostModeKey = "MBHostMode"
}

/// The same Sunshine | VNC | RDP choice as the Hosts screen's tab bar, at
/// the top of the settings sidebar.
struct SettingsModeHeader: View {
    @AppStorage(RemoteDesktopSettings.hostModeKey) private var hostMode = 0

    var body: some View {
        Picker("Mode".localized, selection: Binding(
            get: { hostMode },
            set: { value in
                NotificationCenter.default.post(name: RemoteDesktopSettings.hostModeRequestedNotification, object: nil,
                                                userInfo: ["protocol": value])
            })) {
            Text("Sunshine").tag(Int(HostProtocol.sunshine.rawValue))
            Text("VNC").tag(Int(HostProtocol.VNC.rawValue))
            Text("RDP").tag(Int(HostProtocol.RDP.rawValue))
        }
        .pickerStyle(.segmented)
    }
}

/// VNC or RDP settings, shown in the settings sidebar in place of the
/// Sunshine ones.
struct RemoteDesktopSidebarSettings: View {
    let hostProtocol: HostProtocol
    @AppStorage private var touchMode: Int
    @AppStorage private var reverseScrolling: Bool
    @AppStorage private var desktopSize: Int

    init(hostProtocol: HostProtocol) {
        self.hostProtocol = hostProtocol
        _touchMode = AppStorage(wrappedValue: 0, RemoteDesktopSettings.key("touchMode", hostProtocol))
        _reverseScrolling = AppStorage(wrappedValue: false, RemoteDesktopSettings.key("reverseScrolling", hostProtocol))
        _desktopSize = AppStorage(wrappedValue: 0, RemoteDesktopSettings.key("desktopSize", .RDP))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(LocalizationHelper.localizedString(forKey: "%@ Settings", hostProtocol == .RDP ? "RDP" : "VNC"))
                .font(.headline)
                .padding(.horizontal, 4)
            card(footer: touchMode == RemoteDesktopSettings.TouchMode.trackpad.rawValue
                 ? "Drag to move the pointer, tap to click, two-finger tap to right-click. Touch and hold, then drag, to drag."
                 : "Tap where you touch to click, two-finger tap to right-click, drag to drag.") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Touch Mode".localized)
                    Picker("Touch Mode".localized, selection: $touchMode) {
                        Text("Direct".localized).tag(RemoteDesktopSettings.TouchMode.direct.rawValue)
                        Text("Trackpad".localized).tag(RemoteDesktopSettings.TouchMode.trackpad.rawValue)
                    }
                    .pickerStyle(.segmented)
                }
            }
            card(footer: "Off: the content follows your fingers, as on iPhone and iPad.") {
                Toggle("Reverse Scrolling".localized, isOn: $reverseScrolling)
            }
            if hostProtocol == .RDP {
                card(footer: "Used the next time you connect.") {
                    HStack {
                        Text("Desktop Size".localized)
                        Spacer(minLength: 8)
                        Picker("Desktop Size".localized, selection: $desktopSize) {
                            Text("Fit Screen".localized).tag(RemoteDesktopSettings.DesktopSize.fitScreen.rawValue)
                            Text("1920 × 1080").tag(RemoteDesktopSettings.DesktopSize.hd1080.rawValue)
                            Text("2560 × 1440").tag(RemoteDesktopSettings.DesktopSize.qhd1440.rawValue)
                        }
                        .pickerStyle(.menu)
                    }
                }
            }
        }
    }

    private func card<Content: View>(footer: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
            Text(footer.localized)
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }
}
