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

    /// Posted by the Sunshine settings sidebar's mode switcher; `userInfo`
    /// "protocol" is the HostProtocol raw value to show.
    @objc static let showSettingsNotification = Notification.Name("MBShowRemoteDesktopSettings")

    /// The VNC or RDP settings page with Done. Its mode switcher can show the
    /// other one; picking Sunshine closes it and calls `showSunshine`.
    @objc(settingsViewControllerForProtocol:showSunshine:)
    static func settingsViewController(for hostProtocol: HostProtocol, showSunshine: @escaping () -> Void) -> UIViewController {
        weak var controller: UIViewController?
        let view = RemoteDesktopSettingsPage(initialProtocol: hostProtocol,
                                             onDone: { controller?.dismiss(animated: true) },
                                             onShowSunshine: { controller?.dismiss(animated: true, completion: showSunshine) })
        let hosting = UIHostingController(rootView: view)
        controller = hosting
        return hosting
    }
}

/// The same Sunshine | VNC | RDP choice as the Hosts screen's tab bar, for
/// the top of each mode's settings.
struct SettingsModePicker: View {
    @Binding var selection: Int

    var body: some View {
        Picker("Mode".localized, selection: $selection) {
            Text("Sunshine").tag(Int(HostProtocol.sunshine.rawValue))
            Text("VNC").tag(Int(HostProtocol.VNC.rawValue))
            Text("RDP").tag(Int(HostProtocol.RDP.rawValue))
        }
        .pickerStyle(.segmented)
    }
}

/// Top of the Sunshine settings sidebar: picking VNC or RDP opens that page.
struct SunshineSettingsModeHeader: View {
    var body: some View {
        SettingsModePicker(selection: Binding(
            get: { Int(HostProtocol.sunshine.rawValue) },
            set: { value in
                guard value != Int(HostProtocol.sunshine.rawValue) else { return }
                NotificationCenter.default.post(name: RemoteDesktopSettings.showSettingsNotification, object: nil,
                                                userInfo: ["protocol": value])
            }))
    }
}

struct RemoteDesktopSettingsPage: View {
    let onDone: () -> Void
    let onShowSunshine: () -> Void
    @State private var selection: Int

    init(initialProtocol: HostProtocol, onDone: @escaping () -> Void, onShowSunshine: @escaping () -> Void) {
        self.onDone = onDone
        self.onShowSunshine = onShowSunshine
        _selection = State(initialValue: Int(initialProtocol.rawValue))
    }

    private var hostProtocol: HostProtocol { selection == Int(HostProtocol.RDP.rawValue) ? .RDP : .VNC }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                SettingsModePicker(selection: Binding(
                    get: { selection },
                    set: { value in
                        if value == Int(HostProtocol.sunshine.rawValue) { onShowSunshine() } else { selection = value }
                    }))
                .padding(.horizontal)
                .padding(.vertical, 8)
                RemoteDesktopSettingsView(hostProtocol: hostProtocol).id(selection)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(LocalizationHelper.localizedString(forKey: "%@ Settings", hostProtocol == .RDP ? "RDP" : "VNC"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done".localized, action: onDone)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct RemoteDesktopSettingsView: View {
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
        Form {
            Section(footer: Text(touchMode == RemoteDesktopSettings.TouchMode.trackpad.rawValue
                                 ? "Drag to move the pointer, tap to click, two-finger tap to right-click. Touch and hold, then drag, to drag.".localized
                                 : "Tap where you touch to click, two-finger tap to right-click, drag to drag.".localized)) {
                Picker("Touch Mode".localized, selection: $touchMode) {
                    Text("Direct".localized).tag(RemoteDesktopSettings.TouchMode.direct.rawValue)
                    Text("Trackpad".localized).tag(RemoteDesktopSettings.TouchMode.trackpad.rawValue)
                }
            }
            Section(footer: Text("Off: the content follows your fingers, as on iPhone and iPad.".localized)) {
                Toggle("Reverse Scrolling".localized, isOn: $reverseScrolling)
            }
            if hostProtocol == .RDP {
                Section(footer: Text("Used the next time you connect.".localized)) {
                    Picker("Desktop Size".localized, selection: $desktopSize) {
                        Text("Fit Screen".localized).tag(RemoteDesktopSettings.DesktopSize.fitScreen.rawValue)
                        Text("1920 × 1080").tag(RemoteDesktopSettings.DesktopSize.hd1080.rawValue)
                        Text("2560 × 1440").tag(RemoteDesktopSettings.DesktopSize.qhd1440.rawValue)
                    }
                }
            }
        }
    }
}
