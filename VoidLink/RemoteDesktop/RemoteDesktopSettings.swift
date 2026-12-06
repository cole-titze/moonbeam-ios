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

    /// The VNC or RDP settings page, in a navigation controller with Done.
    @objc(settingsViewControllerForProtocol:)
    static func settingsViewController(for hostProtocol: HostProtocol) -> UIViewController {
        var controller: UIViewController?
        let view = RemoteDesktopSettingsView(hostProtocol: hostProtocol) { controller?.dismiss(animated: true) }
        let hosting = UIHostingController(rootView: view)
        controller = hosting
        return hosting
    }
}

struct RemoteDesktopSettingsView: View {
    let hostProtocol: HostProtocol
    let onDone: () -> Void
    @AppStorage private var touchMode: Int
    @AppStorage private var reverseScrolling: Bool
    @AppStorage private var desktopSize: Int

    init(hostProtocol: HostProtocol, onDone: @escaping () -> Void) {
        self.hostProtocol = hostProtocol
        self.onDone = onDone
        _touchMode = AppStorage(wrappedValue: 0, RemoteDesktopSettings.key("touchMode", hostProtocol))
        _reverseScrolling = AppStorage(wrappedValue: false, RemoteDesktopSettings.key("reverseScrolling", hostProtocol))
        _desktopSize = AppStorage(wrappedValue: 0, RemoteDesktopSettings.key("desktopSize", .RDP))
    }

    private var protocolName: String { hostProtocol == .RDP ? "RDP" : "VNC" }

    var body: some View {
        NavigationView {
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
            .navigationTitle(LocalizationHelper.localizedString(forKey: "%@ Settings", protocolName))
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
