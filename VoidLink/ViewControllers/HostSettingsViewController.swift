//
//  HostSettingsViewController.swift
//  Moonbeam
//
//  Per-host settings that work with stock Sunshine: custom resolutions,
//  the addresses Moonbeam tries for the host, the Sunshine web UI, and
//  quitting the running app. Opened from the app list (iOS only).
//

import UIKit
import SwiftUI

#if os(iOS)

/// Objective-C entry point (MainFrameViewController's Host Settings button).
@objc(HostSettingsViewController)
final class HostSettingsViewController: NSObject {
    @objc(presentForHost:from:)
    static func present(for host: TemporaryHost, from presenter: MainFrameViewController) {
        let controller = HostSettingsHostingController(host: host, mainFrame: presenter)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .formSheet
        navigation.navigationBar.tintColor = ThemeManager.appPrimaryColor
        presenter.present(navigation, animated: true)
    }
}

private final class HostSettingsHostingController: UIHostingController<HostSettingsView> {
    private let model: HostSettingsModel

    init(host: TemporaryHost, mainFrame: MainFrameViewController) {
        model = HostSettingsModel(host: host, mainFrame: mainFrame)
        super.init(rootView: HostSettingsView(model: model))
        model.controller = self
        title = host.name
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
    }

    @MainActor required dynamic init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeManager.menuBackgroundColor
    }

    @objc private func done() {
        dismiss(animated: true)
    }
}

final class HostSettingsModel: ObservableObject {
    let host: TemporaryHost
    weak var mainFrame: MainFrameViewController?
    weak var controller: UIViewController?

    @Published private(set) var resolutions: HostResolutionStore.Record
    @Published private(set) var addresses: [String]
    @Published private(set) var runningApp: TemporaryApp?

    init(host: TemporaryHost, mainFrame: MainFrameViewController) {
        self.host = host
        self.mainFrame = mainFrame
        resolutions = HostResolutionStore.load(hostUUID: host.uuid)
        addresses = []
        runningApp = mainFrame.findRunningApp(host)
        addresses = sortedAddresses(host.addressPoolDisplaySnapshot())
    }

    var hostName: String { host.name }
    var isOnline: Bool { host.state == .online }

    // MARK: Resolutions

    func selectResolution(_ index: Int?) {
        resolutions.selectedIndex = index
        HostResolutionStore.save(resolutions, hostUUID: host.uuid)
    }

    func removeResolution(at index: Int) {
        guard resolutions.resolutions.indices.contains(index) else { return }
        resolutions.resolutions.remove(at: index)
        if let selected = resolutions.selectedIndex {
            if selected == index { resolutions.selectedIndex = nil }
            else if selected > index { resolutions.selectedIndex = selected - 1 }
        }
        HostResolutionStore.save(resolutions, hostUUID: host.uuid)
    }

    func promptForResolution() {
        let alert = UIAlertController(title: "Add Resolution".localized,
                                      message: "Even numbers between 256 and 7680.".localized,
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Width".localized; $0.keyboardType = .numberPad }
        alert.addTextField { $0.placeholder = "Height".localized; $0.keyboardType = .numberPad }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "Add".localized, style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields, fields.count == 2 else { return }
            let resolution = HostResolution(width: Int(fields[0].text ?? "") ?? 0,
                                            height: Int(fields[1].text ?? "") ?? 0)
            self.addResolution(resolution)
        })
        controller?.present(alert, animated: true)
    }

    private func addResolution(_ resolution: HostResolution) {
        guard resolution.isValid else {
            showMessage("Enter an even width and height between 256 and 7680.".localized)
            return
        }
        if let existing = resolutions.resolutions.firstIndex(of: resolution) {
            selectResolution(existing)
            return
        }
        resolutions.resolutions.append(resolution)
        // Pick the new one; that's almost always why it was added
        selectResolution(resolutions.resolutions.count - 1)
    }

    // MARK: Addresses

    func isActive(_ address: String) -> Bool { host.isActiveAddress(address) }

    func removeAddress(_ address: String) {
        guard !isActive(address) else { return }
        DataManager().saveHostAddressPool(for: host, adding: [], removing: [address])
        addresses = sortedAddresses(host.addressPoolDisplaySnapshot())
    }

    func promptForAddress() {
        let alert = UIAlertController(title: "Add IP Address".localized,
                                      message: "An IP address or hostname Moonbeam can also try for this host, like a VPN address. No port needed.".localized,
                                      preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "IP Address".localized
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "Add".localized, style: .default) { [weak self, weak alert] _ in
            self?.addAddress(alert?.textFields?.first?.text ?? "")
        })
        controller?.present(alert, animated: true)
    }

    private func addAddress(_ input: String) {
        let entry = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let ip = Self.addressWithoutPort(entry).lowercased()
        guard !ip.isEmpty, !ip.contains(" "), !ip.contains("/") else {
            showMessage("Enter an IP address or hostname.".localized)
            return
        }
        guard !addresses.contains(ip) else { return }
        DataManager().saveHostAddressPool(for: host, adding: [entry], removing: [])
        addresses = sortedAddresses(host.addressPoolDisplaySnapshot())
    }

    /// "1.2.3.4:47989" -> "1.2.3.4", "[fe80::1]:47989" -> "fe80::1"; bare IPv6 stays as is.
    static func addressWithoutPort(_ address: String) -> String {
        if address.hasPrefix("["), let end = address.firstIndex(of: "]") {
            return String(address[address.index(after: address.startIndex)..<end])
        }
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 2 ? String(parts[0]) : address
    }

    private func sortedAddresses(_ pool: Set<String>) -> [String] {
        pool.sorted {
            let firstActive = host.isActiveAddress($0), secondActive = host.isActiveAddress($1)
            if firstActive != secondActive { return firstActive }
            return $0 < $1
        }
    }

    // MARK: Host actions

    var webUIURL: String? {
        guard let address = host.activeAddress, !address.isEmpty else { return nil }
        // activeAddress carries the GameStream HTTP port; Sunshine's web UI is on the next port
        let ip = Self.addressWithoutPort(address)
        var port = 47989
        if address.hasPrefix("["), let end = address.firstIndex(of: "]"),
           address[end...].hasPrefix("]:"), let parsed = Int(address[address.index(end, offsetBy: 2)...]) {
            port = parsed
        } else if address.split(separator: ":").count == 2, let parsed = Int(address.split(separator: ":")[1]) {
            port = parsed
        }
        let authority = ip.contains(":") ? "[\(ip)]" : ip
        return "https://\(authority):\(port + 1)"
    }

    func openWebUI() {
        guard let url = webUIURL else { return }
        PublicUtils.openUrl(url)
    }

    func confirmQuitApp() {
        guard let app = runningApp else { return }
        let alert = UIAlertController(title: LocalizationHelper.localizedString(forKey: "Quit %@?", app.name ?? ""),
                                      message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "Quit App".localized, style: .destructive) { [weak self] _ in
            guard let self, let mainFrame = self.mainFrame else { return }
            self.controller?.dismiss(animated: true) {
                mainFrame.quitApp(app) { _ in }
            }
        })
        controller?.present(alert, animated: true)
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Ok".localized, style: .default))
        controller?.present(alert, animated: true)
    }
}

// MARK: - View

struct HostSettingsView: View {
    @ObservedObject var model: HostSettingsModel

    private var accent: Color { Color(ThemeManager.appPrimaryColor) }
    private var labelColor: Color { Color(ThemeManager.textColor) }
    private var secondaryColor: Color { Color(ThemeManager.textColorGray) }
    private let rowFont = Font.system(size: 17)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                resolutionSection
                addressSection
                hostSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(Color(ThemeManager.menuBackgroundColor).ignoresSafeArea())
        .accentColor(accent)
    }

    // MARK: Sections

    private var resolutionSection: some View {
        section("Resolution", footer: "Streams to this host use the selected resolution instead of the one in Settings.") {
            selectableRow(title: "Use Stream Settings".localized,
                          isSelected: model.resolutions.selected == nil) {
                model.selectResolution(nil)
            }
            ForEach(Array(model.resolutions.resolutions.enumerated()), id: \.element) { index, resolution in
                selectableRow(title: resolution.title,
                              isSelected: model.resolutions.selectedIndex == index,
                              onRemove: { model.removeResolution(at: index) }) {
                    model.selectResolution(index)
                }
            }
            addRow("Add Resolution", action: model.promptForResolution)
        }
    }

    private var addressSection: some View {
        section("Host IPs", footer: "Moonbeam tries these addresses to find the host. The connected one can't be removed.") {
            ForEach(model.addresses, id: \.self) { address in
                let active = model.isActive(address)
                HStack(spacing: 10) {
                    Text(address).font(rowFont).foregroundColor(labelColor)
                    Spacer(minLength: 8)
                    if active {
                        Text("Connected".localized).font(.system(size: 15)).foregroundColor(secondaryColor)
                    } else {
                        removeButton { model.removeAddress(address) }
                    }
                }
                .frame(minHeight: 40)
            }
            addRow("Add IP Address", action: model.promptForAddress)
        }
    }

    private var hostSection: some View {
        section("Host", footer: nil) {
            if model.isOnline, model.webUIURL != nil {
                actionRow("Open Sunshine Web UI", systemImage: "safari", color: accent, action: model.openWebUI)
            }
            if let app = model.runningApp {
                actionRow(LocalizationHelper.localizedString(forKey: "Quit %@", app.name ?? ""), systemImage: "xmark.circle",
                          color: Color(UIColor.systemRed), action: model.confirmQuitApp)
            }
            if !(model.isOnline && model.webUIURL != nil) && model.runningApp == nil {
                Text("Connect to the host to open its web UI or quit apps.".localized)
                    .font(.system(size: 15)).foregroundColor(secondaryColor)
                    .frame(minHeight: 40)
            }
        }
    }

    // MARK: Building blocks (match the Settings screen: section title, rows, separator)

    private func section<Content: View>(_ title: String, footer: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.localized)
                .font(.system(size: 19.5, weight: .medium))
                .foregroundColor(Color(ThemeManager.sectionLabelTextColor))
                .padding(.top, 18)
                .padding(.bottom, 6)
            content()
            if let footer {
                Text(footer.localized)
                    .font(.system(size: 13))
                    .foregroundColor(secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            Rectangle()
                .fill(Color(ThemeManager.separatorColor))
                .frame(height: GenericUtils.menuSectionSeparatorWidth)
                .padding(.top, 14)
        }
    }

    private func selectableRow(title: String, isSelected: Bool, onRemove: (() -> Void)? = nil,
                               action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundColor(isSelected ? accent : secondaryColor)
                    Text(title).font(rowFont).foregroundColor(labelColor)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            if let onRemove { removeButton(action: onRemove) }
        }
        .frame(minHeight: 40)
    }

    private func addRow(_ title: String, action: @escaping () -> Void) -> some View {
        actionRow(title, systemImage: "plus.circle", color: accent, action: action)
    }

    private func actionRow(_ title: String, systemImage: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage).font(.system(size: 20))
                Text(title.localized).font(rowFont)
                Spacer()
            }
            .foregroundColor(color)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func removeButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(Color(UIColor.systemRed))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("Remove".localized)
    }
}

#endif
