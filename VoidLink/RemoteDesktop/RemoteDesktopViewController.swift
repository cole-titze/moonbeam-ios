//
//  RemoteDesktopViewController.swift
//  Moonbeam
//
//  Full-screen VNC or RDP session. Touch works like a touch screen: tap to
//  click, drag to drag, two-finger tap to right-click, two-finger drag to
//  scroll. Hardware keyboards and the on-screen keyboard send keys to the host.
//
//  Also opens a Sunshine host's Mac over Screen Sharing to unlock it (Unlock
//  Mac), then hands the connection to MacUnlockSession while Sunshine streams.
//

import AVFoundation
import LocalAuthentication
import UIKit

/// Holds the VNC connection that unlocked a Mac while Sunshine streams from it.
/// macOS locks the screen again when that connection ends, so it stays open
/// (idle, with no screen updates) until the stream ends.
@objcMembers
final class MacUnlockSession: NSObject {
    private static var client: VNCClient?

    static func keep(_ newClient: VNCClient) {
        end()
        newClient.pauseUpdates()
        client = newClient
    }

    /// Drops the connection; the Mac locks itself again.
    static func end() {
        client?.disconnect()
        client = nil
    }
}

@objcMembers
final class RemoteDesktopViewController: UIViewController, VNCClientDelegate, RDPClientDelegate, UIKeyInput {
    /// Called after the session ends and the view is dismissed.
    var onClose: (() -> Void)?
    /// Unlock Mac: called after Start Stream, once the view is dismissed and
    /// the VNC connection has moved to MacUnlockSession.
    var onStartStream: (() -> Void)?

    /// Unlock Mac mode: a Sunshine host's Screen Sharing (VNC, port 5900),
    /// with Type Password and Start Stream buttons.
    private let unlockingMac: Bool
    /// Unlock Mac: a VNC host for the same Mac. Its saved login (and port) is
    /// used when the Sunshine host has no Mac login of its own.
    @objc var linkedVNCHost: TemporaryHost?
    /// The linked VNC host's login, when this connection borrowed it; it stays
    /// saved under that host only.
    private var borrowedCredentials: VNCCredentials?
    private var connectStarted = false

    private let host: TemporaryHost
    private var session: RemoteDesktopInput?
    /// The login the current RDP attempt uses; saved once it connects.
    private var rdpCredentials: VNCCredentials?
    private let screenView = UIView()
    private let cursorLayer = CALayer()
    private let statusLabel = UILabel()
    private let encryptionBadge = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let controls = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    private var framebufferSize = CGSize.zero
    private var lastPointer = CGPoint.zero
    private var scrollRemainder: CGFloat = 0
    private var cursorImage: CGImage?
    private var cursorHotspot = CGPoint.zero
    private var closing = false
    private var showingKeyboard = false
    /// The mode's settings (VNC for Unlock Mac), read when the viewer opens.
    private lazy var settingsProtocol: HostProtocol = host.hostProtocol == .RDP ? .RDP : .VNC
    private lazy var touchMode = RemoteDesktopSettings.touchMode(for: settingsProtocol)
    private lazy var reversesScrolling = RemoteDesktopSettings.reversesScrolling(for: settingsProtocol)
    /// Changed live from the speedometer button.
    private lazy var pointerSpeed = RemoteDesktopSettings.pointerSpeed(for: settingsProtocol)
    /// VNC View Only: nothing is sent. Not for Unlock Mac, which types the password.
    private lazy var viewOnly = settingsProtocol == .VNC && !unlockingMac && RemoteDesktopSettings.vncViewOnly
    private lazy var syncsClipboard = RemoteDesktopSettings.syncsClipboard(for: settingsProtocol)
    /// The idle timer setting before the viewer opened, restored when it closes.
    private var previousIdleTimerDisabled: Bool?
    /// Set when RDP sound plays here; the audio session is let go on close.
    private var activatedAudioSession = false
    /// Set once a connection succeeds, so a later drop can reconnect.
    private var hasConnected = false
    private var reconnectAttempts = 0
    /// Clears reconnectAttempts once a connection has stayed up a while, so a
    /// connection that fails right after connecting doesn't retry forever.
    private var reconnectResetWork: DispatchWorkItem?
    private static let maxReconnectAttempts = 3
    private var trackpadDragging = false
    private var trackpadLastLocation = CGPoint.zero

    @objc(initWithHost:)
    init(host: TemporaryHost) {
        self.host = host
        unlockingMac = false
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    /// Opens a Sunshine host's Mac over Screen Sharing. The login is saved
    /// under the Sunshine host, and Remove Host deletes it.
    @objc(initForUnlockingMac:)
    init(unlockingMac host: TemporaryHost) {
        self.host = host
        unlockingMac = true
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        screenView.frame = view.bounds
        screenView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        screenView.layer.contentsGravity = .resizeAspect
        screenView.layer.magnificationFilter = .linear
        cursorLayer.anchorPoint = .zero
        cursorLayer.magnificationFilter = .nearest
        cursorLayer.isHidden = true
        screenView.layer.addSublayer(cursorLayer)
        view.addSubview(screenView)
        addGestures()

        spinner.color = .white
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = .white
        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        statusLabel.text = LocalizationHelper.localizedString(forKey: "Connecting to %@…", host.name)
        view.addSubview(statusLabel)

        setUpControls()

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -16),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard session == nil, !closing, !connectStarted else { return }
        connectStarted = true
        if RemoteDesktopSettings.keepsScreenOn(for: settingsProtocol) {
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        if unlockingMac {
            connectToMac()
        } else if host.hostProtocol == .RDP {
            if let saved = RemoteDesktopCredentialStore.load(hostUUID: host.uuid) {
                connectRDP(with: saved)
            } else {
                askForRDPLogin(message: nil)
            }
        } else {
            startVNC(credentials: RemoteDesktopCredentialStore.load(hostUUID: host.uuid))
        }
        becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateCursorLayer()
    }

    /// Unlock Mac: a saved login is the Mac's password, so ask for Face ID
    /// (or the passcode) before using it. Without a saved login, the VNC
    /// login prompt asks for it.
    private func connectToMac() {
        var saved = RemoteDesktopCredentialStore.load(hostUUID: host.uuid)
        // Only a Mac account login (it has a user name); a password-only VNC
        // login isn't the Mac's password.
        if saved == nil, let linked = linkedVNCHost.flatMap({ RemoteDesktopCredentialStore.load(hostUUID: $0.uuid) }),
           !linked.username.isEmpty {
            saved = linked
            borrowedCredentials = linked
        }
        let context = LAContext()
        guard saved != nil, context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            startVNC(credentials: saved)
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: LocalizationHelper.localizedString(forKey: "Use your saved Mac password")) { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self, !self.closing else { return }
                if ok {
                    self.startVNC(credentials: saved)
                } else {
                    self.close()
                }
            }
        }
    }

    private func startVNC(credentials: VNCCredentials?) {
        let port = unlockingMac ? (linkedVNCHost?.remoteDesktopPort ?? host.remoteDesktopPort) : host.remoteDesktopPort
        let client = VNCClient(host: hostAddress, port: port, credentials: credentials,
                               fewerColors: RemoteDesktopSettings.vncFewerColors,
                               macEncryption: RemoteDesktopSettings.vncMacEncryption)
        client.delegate = self
        session = client
        client.connect()
    }

    private var hostAddress: String {
        Utils.addressPortString(toAddress: host.activeAddress ?? host.address ?? "") ?? ""
    }

    private func setUpControls() {
        controls.translatesAutoresizingMaskIntoConstraints = false
        controls.layer.cornerRadius = 22
        controls.clipsToBounds = true
        view.addSubview(controls)

        func makeButton(_ symbol: String, _ label: String, _ action: Selector) -> UIButton {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
            button.tintColor = .white
            button.accessibilityLabel = LocalizationHelper.localizedString(forKey: label)
            button.addTarget(self, action: action, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            return button
        }
        var buttons = [makeButton("keyboard", "Keyboard", #selector(toggleKeyboard))]
        #if !os(tvOS)
        if touchMode == .trackpad {
            buttons.append(makeButton("speedometer", "Pointer Speed", #selector(pointerSpeedTapped(_:))))
        }
        #endif
        if unlockingMac {
            buttons.append(makeButton("key.fill", "Unlock and Stream", #selector(typeMacPasswordTapped)))
            buttons.append(makeButton("play.fill", "Start Stream", #selector(startStreamTapped)))
        }
        buttons.append(makeButton("xmark", "Disconnect", #selector(disconnectTapped)))
        // Shown once a VNC session turns out to be encrypted (VeNCrypt).
        encryptionBadge.image = UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        encryptionBadge.tintColor = UIColor.white.withAlphaComponent(0.7)
        encryptionBadge.contentMode = .center
        encryptionBadge.isAccessibilityElement = true
        encryptionBadge.accessibilityLabel = LocalizationHelper.localizedString(forKey: "Encrypted")
        encryptionBadge.widthAnchor.constraint(equalToConstant: 24).isActive = true
        encryptionBadge.isHidden = true
        let stack = UIStackView(arrangedSubviews: [encryptionBadge] + buttons)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 4
        controls.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            controls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controls.heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: controls.contentView.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: controls.contentView.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: controls.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: controls.contentView.bottomAnchor),
        ])
    }

    @objc private func toggleKeyboard() {
        showingKeyboard.toggle()
        if !isFirstResponder {
            becomeFirstResponder()
        }
        reloadInputViews()
    }

    // Hide the on-screen keyboard unless asked for, while still receiving
    // hardware keyboard presses.
    override var inputView: UIView? { showingKeyboard ? nil : UIView(frame: .zero) }

    #if !os(tvOS)
    /// A slider under the button; the pointer follows the new speed as soon
    /// as it moves, and the sidebar's Pointer Speed row follows too.
    @objc private func pointerSpeedTapped(_ sender: UIButton) {
        let picker = PointerSpeedViewController(speed: pointerSpeed) { [weak self] speed in
            guard let self else { return }
            self.pointerSpeed = speed
            RemoteDesktopSettings.setPointerSpeed(speed, for: self.settingsProtocol)
        }
        picker.modalPresentationStyle = .popover
        if let popover = picker.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
            popover.permittedArrowDirections = [.up]
            popover.delegate = self
        }
        present(picker, animated: true)
    }
    #endif

    @objc private func disconnectTapped() {
        close()
    }

    /// Types the saved Mac password and Return, then starts the stream once the
    /// Mac has had a moment to unlock. Only on the user's tap, once they can
    /// see the lock screen: Moonbeam can't tell whether the Mac is locked, and
    /// otherwise the password would go to whatever app is open.
    @objc private func typeMacPasswordTapped() {
        // A Mac account login has a user name; without one the password is a
        // VNC-only password, and typing it at the lock screen counts as a
        // failed login.
        guard let client = session as? VNCClient, let credentials = client.usedCredentials,
              !credentials.username.isEmpty, !credentials.password.isEmpty else { return }
        let password = credentials.password
        // Move the pointer first: the first key press can be eaten waking the display.
        let center = CGPoint(x: framebufferSize.width / 2, y: framebufferSize.height / 2)
        client.sendPointer(x: Int(center.x) + 1, y: Int(center.y), buttons: 0)
        client.sendPointer(x: Int(center.x), y: Int(center.y), buttons: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak client] in
            guard let self, !self.closing, let client, self.session === client else { return }
            client.typeText(password + "\r")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.startStreamTapped()
            }
        }
    }

    /// Hands the VNC connection to MacUnlockSession (macOS would lock again if
    /// it closed) and starts the Sunshine stream.
    @objc private func startStreamTapped() {
        guard !closing, let client = session as? VNCClient else { return }
        closing = true
        client.delegate = nil
        MacUnlockSession.keep(client)
        session = nil
        dismiss(animated: true) { [onClose, onStartStream] in
            // Start the stream first: onClose then sees it running.
            onStartStream?()
            onClose?()
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        endSession()
        // Not on Start Stream: the stream manages the idle timer from there.
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        }
        if activatedAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        dismiss(animated: true) { [onClose] in
            onClose?()
        }
    }

    private func endSession() {
        session?.disconnect()
        (session as? VNCClient)?.delegate = nil
        (session as? RDPClient)?.delegate = nil
        session = nil
    }

    private func showConnected(width: Int, height: Int) {
        hasConnected = true
        reconnectResetWork?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.reconnectAttempts = 0 }
        reconnectResetWork = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: reset)
        framebufferSize = CGSize(width: width, height: height)
        if touchMode == .trackpad {
            // Trackpad mode moves the pointer from where it is; start it mid-screen.
            lastPointer = CGPoint(x: width / 2, y: height / 2)
        }
        spinner.stopAnimating()
        statusLabel.isHidden = true
    }

    private func showFramebuffer(_ image: CGImage) {
        framebufferSize = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenView.layer.contents = image
        CATransaction.commit()
        updateCursorLayer()
    }

    /// After a dropped connection: try again with the same login, waiting
    /// until the app is in front (a drop often comes from the device sleeping).
    /// Returns false when it won't (setting off, never connected, or tried enough).
    private func reconnectAfterDrop() -> Bool {
        guard !closing, hasConnected, reconnectAttempts < Self.maxReconnectAttempts,
              RemoteDesktopSettings.reconnects(for: settingsProtocol) else { return false }
        reconnectAttempts += 1
        reconnectResetWork?.cancel()
        let vncCredentials = (session as? VNCClient)?.usedCredentials
        let rdpLogin = rdpCredentials
        endSession()
        if presentedViewController != nil {
            dismiss(animated: false)
        }
        spinner.startAnimating()
        statusLabel.text = LocalizationHelper.localizedString(forKey: "Reconnecting to %@…", host.name)
        statusLabel.isHidden = false
        let delay = TimeInterval(1 << (reconnectAttempts - 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.whenActive {
                guard let self, !self.closing, self.session == nil else { return }
                if self.settingsProtocol == .RDP {
                    if let rdpLogin {
                        self.connectRDP(with: rdpLogin)
                    } else {
                        self.askForRDPLogin(message: nil)
                    }
                } else {
                    self.startVNC(credentials: vncCredentials)
                }
            }
        }
        return true
    }

    private func whenActive(_ work: @escaping () -> Void) {
        guard UIApplication.shared.applicationState != .active else {
            work()
            return
        }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                       object: nil, queue: .main) { _ in
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
            work()
        }
    }

    private func showDisconnected(message: String) {
        spinner.stopAnimating()
        let alert = UIAlertController(title: LocalizationHelper.localizedString(forKey: "Disconnected"),
                                      message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Ok"), style: .default) { [weak self] _ in
            self?.close()
        })
        presentReplacingAlert(alert)
    }

    private func presentReplacingAlert(_ alert: UIAlertController) {
        if presentedViewController != nil {
            dismiss(animated: false) { [weak self] in self?.present(alert, animated: true) }
        } else {
            present(alert, animated: true)
        }
    }

    /// A login prompt. In landscape on iPhone the keyboard leaves room for
    /// little more than the fields, so the message is left out there.
    private func loginAlert(title: String, message: String, compactTitle: String? = nil) -> UIAlertController {
        let compact = traitCollection.verticalSizeClass == .compact
        return UIAlertController(title: compact ? (compactTitle ?? title) : title,
                                 message: compact ? nil : message,
                                 preferredStyle: .alert)
    }

    // MARK: - VNCClientDelegate

    func vncClient(_ client: VNCClient, needsCredentialsWithUsername needsUsername: Bool,
                   completion: @escaping (VNCCredentials?) -> Void) {
        let alert = loginAlert(title: host.name,
                               message: LocalizationHelper.localizedString(forKey: needsUsername
                                   ? "Enter the user name and password for this Mac."
                                   : "Enter the VNC password."))
        if needsUsername {
            alert.addTextField { field in
                field.placeholder = LocalizationHelper.localizedString(forKey: "User name")
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
                field.textContentType = .username
            }
        }
        alert.addTextField { field in
            field.placeholder = LocalizationHelper.localizedString(forKey: "Password")
            field.isSecureTextEntry = true
            field.textContentType = .password
        }
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel) { _ in
            completion(nil)
        })
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Connect"), style: .default) { _ in
            let fields = alert.textFields ?? []
            let username = needsUsername ? (fields.first?.text ?? "") : ""
            completion(VNCCredentials(username: username, password: fields.last?.text ?? ""))
        })
        present(alert, animated: true)
    }

    func vncClient(_ client: VNCClient, didConnectWithName name: String, width: Int, height: Int) {
        showConnected(width: width, height: height)
        encryptionBadge.isHidden = !client.isEncrypted
        if let credentials = client.usedCredentials,
           !(credentials.username == borrowedCredentials?.username && credentials.password == borrowedCredentials?.password) {
            RemoteDesktopCredentialStore.save(credentials, hostUUID: host.uuid)
        }
    }

    func vncClient(_ client: VNCClient, shouldTrustCertificateWithFingerprint fingerprint: String,
                   completion: @escaping (Bool) -> Void) {
        askToTrustCertificate(fingerprint: fingerprint, completion: completion)
    }

    func vncClient(_ client: VNCClient, shouldSendLoginTo server: VNCLoginServer,
                   completion: @escaping (Bool) -> Void) {
        switch server {
        case .macKey(let fingerprint):
            // Saved next to RDP and VeNCrypt certificates, marked so a Mac key
            // never matches a certificate fingerprint.
            askToTrustCertificate(fingerprint: fingerprint, savedAs: Self.macKeyPrefix + fingerprint,
                                  thing: "key", completion: completion)
        case .unverified:
            askToSendUnverifiedLogin(completion: completion)
        }
    }

    private static let macKeyPrefix = "mac-rsa:"
    /// Saved instead of a fingerprint once the user agreed to log in to a
    /// computer that can't identify itself.
    private static let unverifiedLoginMark = "unverified-login"

    /// ARD's login and VeNCrypt over anonymous TLS can't tell this computer from
    /// someone in the middle. Ask once per computer; ask every time if it used
    /// to identify itself (a certificate or a Mac key is saved), since that's
    /// what an interception looks like.
    private func askToSendUnverifiedLogin(completion: @escaping (Bool) -> Void) {
        let saved = RemoteDesktopCredentialStore.trustedCertificateFingerprint(hostUUID: host.uuid)
        if saved == Self.unverifiedLoginMark {
            completion(true)
            return
        }
        let format = saved == nil
            ? "%@ uses a login that can't prove which computer you're talking to, so someone else on the network could pretend to be it and get your password. Connect only on a network you trust."
            : "%@ proved who it was last time, but now it's asking for a login that can't. This can mean someone is intercepting the connection. Connect only if you know why it changed."
        let alert = UIAlertController(title: LocalizationHelper.localizedString(forKey: saved == nil ? "Unverified Login" : "Computer Not Verified"),
                                      message: LocalizationHelper.localizedString(forKey: format, host.name),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel) { _ in
            completion(false)
        })
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Connect"), style: .default) { [host] _ in
            // Keep a saved certificate or key: if this was an interception,
            // the real computer must still match next time.
            if saved == nil {
                RemoteDesktopCredentialStore.trustCertificate(fingerprint: Self.unverifiedLoginMark, hostUUID: host.uuid)
            }
            completion(true)
        })
        presentReplacingAlert(alert)
    }

    func vncClient(_ client: VNCClient, didUpdateFramebuffer image: CGImage) {
        showFramebuffer(image)
    }

    func vncClient(_ client: VNCClient, didReceiveClipboard text: String) {
        #if !os(tvOS)
        if syncsClipboard {
            UIPasteboard.general.string = text
        }
        #endif
    }

    func vncClient(_ client: VNCClient, didDisconnectWithError error: Error?) {
        guard !closing else { return }
        guard let error else {
            close()
            return
        }
        if case VNCError.cancelled = error {
            close()
            return
        }
        if case VNCError.authenticationFailed = error {
            // Don't keep retrying a saved password that no longer works.
            RemoteDesktopCredentialStore.delete(hostUUID: host.uuid)
        } else if case VNCError.connectionFailed = error, reconnectAfterDrop() {
            // Only a dropped connection; a protocol error would just repeat.
            return
        }
        showDisconnected(message: error.localizedDescription)
    }

    // MARK: - RDP

    private func askForRDPLogin(message: String?) {
        spinner.stopAnimating()
        // An error (e.g. a wrong password) stays visible in landscape as the title.
        let alert = loginAlert(title: host.name,
                               message: message ?? LocalizationHelper.localizedString(forKey: "Enter the user name and password for this PC."),
                               compactTitle: message)
        alert.addTextField { [rdpCredentials] field in
            field.placeholder = LocalizationHelper.localizedString(forKey: "User name")
            field.text = rdpCredentials?.username
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.textContentType = .username
        }
        alert.addTextField { field in
            field.placeholder = LocalizationHelper.localizedString(forKey: "Password")
            field.isSecureTextEntry = true
            field.textContentType = .password
        }
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel) { [weak self] _ in
            self?.close()
        })
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Connect"), style: .default) { [weak self] _ in
            let fields = alert.textFields ?? []
            self?.connectRDP(with: VNCCredentials(username: fields.first?.text ?? "", password: fields.last?.text ?? ""))
        })
        presentReplacingAlert(alert)
    }

    private func connectRDP(with credentials: VNCCredentials) {
        spinner.startAnimating()
        statusLabel.isHidden = false
        rdpCredentials = credentials
        // The size from RDP settings, or a landscape desktop at up to 2x the
        // view size, whatever the device's orientation.
        let size = view.bounds.size
        let scale = min(view.window?.screen.scale ?? 2, 2)
        let pixels = RemoteDesktopSettings.rdpDesktopSize.pixels
            ?? (Int(max(size.width, size.height) * scale), Int(min(size.width, size.height) * scale))
        let client = RDPClient(host: hostAddress, port: host.remoteDesktopPort,
                               username: credentials.username, password: credentials.password, domain: "",
                               width: pixels.width, height: pixels.height)
        switch RemoteDesktopSettings.rdpDisplayScale {
        // Fit Screen's desktop has the screen's pixels: scale like the screen
        // does, or everything is drawn at half size on Retina.
        case .auto: client.desktopScale = RemoteDesktopSettings.rdpDesktopSize == .fitScreen ? Int(scale * 100) : 0
        case .percent100: client.desktopScale = 100
        case .percent150: client.desktopScale = 150
        case .percent200: client.desktopScale = 200
        }
        let sound = RemoteDesktopSettings.rdpSound
        client.playsSoundOnPC = sound == .onPC
        client.playsSoundHere = sound == .onDevice
        client.syncsClipboard = syncsClipboard
        if sound == .onDevice {
            // Play with the ring/silent switch on silent, like other media.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            activatedAudioSession = true
        }
        client.lowBandwidth = RemoteDesktopSettings.rdpNetwork == .lowBandwidth
        client.delegate = self
        session = client
        client.connect()
    }

    func rdpClient(_ client: RDPClient, shouldTrustCertificateWithFingerprint fingerprint: String,
                   subject: String, issuer: String, completion: @escaping (Bool) -> Void) {
        askToTrustCertificate(fingerprint: fingerprint, completion: completion)
    }

    /// Trust on first use: connects silently when the fingerprint matches the
    /// saved one, otherwise asks (and saves it if the user connects).
    private func askToTrustCertificate(fingerprint: String, savedAs savedValue: String? = nil, thing: String = "certificate",
                                       completion: @escaping (Bool) -> Void) {
        let savedValue = savedValue ?? fingerprint
        var trusted = RemoteDesktopCredentialStore.trustedCertificateFingerprint(hostUUID: host.uuid)
        if trusted?.caseInsensitiveCompare(savedValue) == .orderedSame {
            completion(true)
            return
        }
        // An earlier "connect anyway" to an unverified login is no reason to
        // call a new certificate or key a change.
        if trusted == Self.unverifiedLoginMark {
            trusted = nil
        }
        let format = trusted == nil
            ? "%@ uses a \(thing) Moonbeam hasn't seen before. Connect only if you trust this computer.\n\nSHA-256 fingerprint:\n%@"
            : "The \(thing) for %@ has changed since you last connected. This can mean someone is intercepting the connection. Connect only if you know why it changed.\n\nSHA-256 fingerprint:\n%@"
        let alert = UIAlertController(title: LocalizationHelper.localizedString(forKey: trusted == nil ? "Trust This Computer?" : (thing == "key" ? "Key Changed" : "Certificate Changed")),
                                      message: LocalizationHelper.localizedString(forKey: format, host.name, fingerprint),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel) { _ in
            completion(false)
        })
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Connect"), style: .default) { [host] _ in
            RemoteDesktopCredentialStore.trustCertificate(fingerprint: savedValue, hostUUID: host.uuid)
            completion(true)
        })
        presentReplacingAlert(alert)
    }

    func rdpClient(_ client: RDPClient, didConnectWithWidth width: Int, height: Int) {
        showConnected(width: width, height: height)
        if let rdpCredentials {
            RemoteDesktopCredentialStore.save(rdpCredentials, hostUUID: host.uuid)
        }
    }

    func rdpClient(_ client: RDPClient, didUpdateFramebuffer image: CGImage) {
        showFramebuffer(image)
    }

    func rdpClient(_ client: RDPClient, didChangeCursor image: CGImage?, hotspot: CGPoint, hidden: Bool) {
        if hidden {
            cursorImage = nil
        } else if let image {
            cursorImage = image
            cursorHotspot = hotspot
        } else {
            cursorImage = Self.defaultCursor
            cursorHotspot = CGPoint(x: 1, y: 1)
        }
        updateCursorLayer()
    }

    func rdpClient(_ client: RDPClient, didDisconnectWithError error: Error?) {
        guard !closing, client === session else { return }
        guard let error = error as NSError? else {
            close()
            return
        }
        switch RDPClientError.Code(rawValue: error.code) {
        case .cancelled, .certificateRejected:
            close()
        case .authenticationFailed:
            RemoteDesktopCredentialStore.delete(hostUUID: host.uuid)
            endSession()
            askForRDPLogin(message: error.localizedDescription)
        case .connectionLost where reconnectAfterDrop():
            break
        default:
            showDisconnected(message: error.localizedDescription)
        }
    }

    func rdpClient(_ client: RDPClient, didReceiveClipboard text: String) {
        #if !os(tvOS)
        if syncsClipboard, client === session {
            UIPasteboard.general.string = text
        }
        #endif
    }

    // MARK: - Cursor (RDP; VNC servers draw the cursor into the desktop)

    /// A plain arrow for when the server asks for the default cursor.
    private static let defaultCursor: CGImage? = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 22), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        return renderer.image { _ in
            let arrow = UIBezierPath()
            for (i, point) in [(1, 1), (1, 17), (5, 13.5), (8, 20), (10.5, 19), (7.5, 12.5), (12.5, 12.5)].enumerated() {
                let p = CGPoint(x: point.0, y: point.1)
                if i == 0 { arrow.move(to: p) } else { arrow.addLine(to: p) }
            }
            arrow.close()
            UIColor.white.setFill()
            arrow.fill()
            UIColor.black.setStroke()
            arrow.stroke()
        }.cgImage
    }()

    private func updateCursorLayer() {
        let rect = desktopRect
        guard let image = cursorImage, rect.width > 0 else {
            cursorLayer.isHidden = true
            return
        }
        let scale = rect.width / framebufferSize.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.contents = image
        cursorLayer.frame = CGRect(x: rect.minX + (lastPointer.x - cursorHotspot.x) * scale,
                                   y: rect.minY + (lastPointer.y - cursorHotspot.y) * scale,
                                   width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        cursorLayer.isHidden = false
        CATransaction.commit()
    }

    // MARK: - Pointer

    /// The part of the screen view the remote desktop is drawn in (aspect fit).
    private var desktopRect: CGRect {
        guard framebufferSize.width > 0, framebufferSize.height > 0 else { return .zero }
        let bounds = screenView.bounds
        let scale = min(bounds.width / framebufferSize.width, bounds.height / framebufferSize.height)
        let size = CGSize(width: framebufferSize.width * scale, height: framebufferSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func remotePoint(for location: CGPoint) -> CGPoint {
        let rect = desktopRect
        guard rect.width > 0, rect.height > 0 else { return .zero }
        let x = (location.x - rect.minX) / rect.width * framebufferSize.width
        let y = (location.y - rect.minY) / rect.height * framebufferSize.height
        return CGPoint(x: min(max(x, 0), framebufferSize.width - 1), y: min(max(y, 0), framebufferSize.height - 1))
    }

    private func sendPointer(at point: CGPoint, buttons: UInt8) {
        lastPointer = point
        if !viewOnly {
            session?.sendPointer(x: Int(point.x), y: Int(point.y), buttons: buttons)
        }
        updateCursorLayer()
    }

    private func addGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        screenView.addGestureRecognizer(tap)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        screenView.addGestureRecognizer(twoFingerTap)

        // A trackpad or mouse right-click (e.g. Magic Keyboard) is a
        // secondary-button click, which the taps above never see.
        let secondaryClick = UITapGestureRecognizer(target: self, action: #selector(handleSecondaryClick(_:)))
        secondaryClick.buttonMaskRequired = .secondary
        screenView.addGestureRecognizer(secondaryClick)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.maximumNumberOfTouches = 1
        screenView.addGestureRecognizer(drag)

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.allowedScrollTypesMask = .continuous
        screenView.addGestureRecognizer(scroll)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        screenView.addGestureRecognizer(hover)

        if touchMode == .trackpad {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleTrackpadHold(_:)))
            hold.minimumPressDuration = 0.3
            screenView.addGestureRecognizer(hold)
        }
    }

    /// Trackpad mode moves the pointer by the finger's movement, scaled by
    /// Pointer Speed (1.5× the desktop as drawn by default, so a small screen
    /// can cross a big desktop).
    private func movePointer(by translation: CGPoint, buttons: UInt8) {
        let rect = desktopRect
        guard rect.width > 0 else { return }
        let factor = framebufferSize.width / rect.width * pointerSpeed
        let x = min(max(lastPointer.x + translation.x * factor, 0), framebufferSize.width - 1)
        let y = min(max(lastPointer.y + translation.y * factor, 0), framebufferSize.height - 1)
        sendPointer(at: CGPoint(x: x, y: y), buttons: buttons)
    }

    @objc private func handleTrackpadHold(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: screenView)
        switch gesture.state {
        case .began:
            trackpadDragging = true
            trackpadLastLocation = location
            sendPointer(at: lastPointer, buttons: 1)
        case .changed:
            movePointer(by: CGPoint(x: location.x - trackpadLastLocation.x, y: location.y - trackpadLastLocation.y), buttons: 1)
            trackpadLastLocation = location
        default:
            trackpadDragging = false
            sendPointer(at: lastPointer, buttons: 0)
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = touchMode == .trackpad ? lastPointer : remotePoint(for: gesture.location(in: screenView))
        sendPointer(at: point, buttons: 0)
        sendPointer(at: point, buttons: 1)
        sendPointer(at: point, buttons: 0)
    }

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        let point = touchMode == .trackpad ? lastPointer : remotePoint(for: gesture.location(in: screenView))
        sendPointer(at: point, buttons: 0)
        sendPointer(at: point, buttons: 4)
        sendPointer(at: point, buttons: 0)
    }

    @objc private func handleSecondaryClick(_ gesture: UITapGestureRecognizer) {
        // The pointer's position, in either touch mode.
        let point = remotePoint(for: gesture.location(in: screenView))
        sendPointer(at: point, buttons: 0)
        sendPointer(at: point, buttons: 4)
        sendPointer(at: point, buttons: 0)
    }

    @objc private func handleDrag(_ gesture: UIPanGestureRecognizer) {
        if touchMode == .trackpad {
            // Moves the pointer; touch and hold first to drag (handleTrackpadHold).
            guard !trackpadDragging else { return }
            movePointer(by: gesture.translation(in: screenView), buttons: 0)
            gesture.setTranslation(.zero, in: screenView)
            return
        }
        let location = gesture.location(in: screenView)
        let point = remotePoint(for: location)
        switch gesture.state {
        case .began:
            // Start at the finger's first position, not where the pan was recognized.
            let translation = gesture.translation(in: screenView)
            let start = remotePoint(for: CGPoint(x: location.x - translation.x, y: location.y - translation.y))
            sendPointer(at: start, buttons: 0)
            sendPointer(at: start, buttons: 1)
            sendPointer(at: point, buttons: 1)
        case .changed:
            sendPointer(at: point, buttons: 1)
        default:
            sendPointer(at: point, buttons: 0)
        }
    }

    @objc private func handleScroll(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            scrollRemainder = 0
            if touchMode == .direct {
                lastPointer = remotePoint(for: gesture.location(in: screenView))
            }
        }
        scrollRemainder += gesture.translation(in: screenView).y
        gesture.setTranslation(.zero, in: screenView)
        let step: CGFloat = 24
        while abs(scrollRemainder) >= step {
            // Natural scrolling: fingers up scrolls the content up (wheel down),
            // unless the mode's settings reverse it.
            let fingersUp = scrollRemainder < 0
            let button: UInt8 = fingersUp != reversesScrolling ? 16 : 8
            sendPointer(at: lastPointer, buttons: button)
            sendPointer(at: lastPointer, buttons: 0)
            scrollRemainder += scrollRemainder < 0 ? step : -step
        }
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard gesture.state == .changed || gesture.state == .began else { return }
        sendPointer(at: remotePoint(for: gesture.location(in: screenView)), buttons: 0)
    }

    // MARK: - Keyboard

    var hasText: Bool { true }

    func insertText(_ text: String) {
        if !viewOnly {
            session?.typeText(text)
        }
    }

    func deleteBackward() {
        if !viewOnly {
            session?.typeBackspace()
        }
    }

    private var pasteSendsClipboard: Bool {
        #if os(tvOS)
        false
        #else
        syncsClipboard && !viewOnly && session != nil
        #endif
    }

    #if !os(tvOS)
    /// Clipboard: ⌘V on a hardware keyboard sends this device's clipboard and
    /// pastes it on the computer (⌘V on a Mac, Ctrl+V on Windows). As a paste
    /// command, it reads the clipboard without iOS's Allow Paste prompt.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            return pasteSendsClipboard
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard pasteSendsClipboard else { return }
        let text = UIPasteboard.general.string
        if let client = session as? VNCClient {
            if let text {
                client.sendClipboard(text)
            }
            client.sendKeyPress(0x0076) // v
        } else if let client = session as? RDPClient {
            if let text {
                client.setClipboardText(text)
            }
            // ⌘ is held as the Windows key: press Ctrl first so letting go of
            // Windows doesn't open Start, then Ctrl+V once the PC has the text.
            client.sendScancode(0x1D, extended: false, down: true)
            client.sendScancode(0x5B, extended: true, down: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak client] in
                client?.sendScancode(0x2F, extended: false, down: true)
                client?.sendScancode(0x2F, extended: false, down: false)
                client?.sendScancode(0x1D, extended: false, down: false)
            }
        }
    }
    #endif

    // A prompt shown over the viewer (login, certificate) sits above it in the
    // responder chain: its hardware key presses must reach its text fields.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentedViewController == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        let unhandled = presses.filter { press in
            guard !viewOnly, let key = press.key, let session else { return true }
            // ⌘V is the paste command when Clipboard is on (see paste(_:)).
            if key.charactersIgnoringModifiers == "v", key.modifierFlags.contains(.command),
               pasteSendsClipboard {
                return true
            }
            return !session.pressKey(key)
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentedViewController == nil else {
            // Still let go of keys that went down before the prompt opened.
            _ = releaseKeys(presses)
            super.pressesEnded(presses, with: event)
            return
        }
        let unhandled = releaseKeys(presses)
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentedViewController == nil else {
            // Still let go of keys that went down before the prompt opened.
            _ = releaseKeys(presses)
            super.pressesCancelled(presses, with: event)
            return
        }
        let unhandled = releaseKeys(presses)
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    /// Returns the presses the session didn't take.
    private func releaseKeys(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
            guard let key = press.key, let session else { return true }
            return !session.releaseKey(key)
        }
    }
}

#if !os(tvOS)
extension RemoteDesktopViewController: UIPopoverPresentationControllerDelegate {
    // A popover on iPhone too, so the desktop stays in view while sliding.
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    // Take hardware keyboard presses again.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        becomeFirstResponder()
    }
}

/// The Pointer Speed slider shown from the viewer's speedometer button.
private final class PointerSpeedViewController: UIViewController {
    private let slider = UISlider()
    private let valueLabel = UILabel()
    private let onChange: (Double) -> Void
    private var speed: Double

    init(speed: Double, onChange: @escaping (Double) -> Void) {
        self.speed = speed
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 300, height: 88)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let title = UILabel()
        title.text = LocalizationHelper.localizedString(forKey: "Pointer Speed")
        title.font = .preferredFont(forTextStyle: .headline)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        valueLabel.textColor = .secondaryLabel
        valueLabel.text = RemoteDesktopSettings.pointerSpeedText(speed)
        let header = UIStackView(arrangedSubviews: [title, UIView(), valueLabel])

        let range = RemoteDesktopSettings.pointerSpeedRange
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(speed)
        slider.minimumValueImage = UIImage(systemName: "tortoise")
        slider.maximumValueImage = UIImage(systemName: "hare")
        slider.accessibilityLabel = title.text
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        let stack = UIStackView(arrangedSubviews: [header, slider])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])
    }

    @objc private func sliderChanged() {
        let rounded = RemoteDesktopSettings.roundedPointerSpeed(Double(slider.value))
        guard rounded != speed else { return }
        speed = rounded
        valueLabel.text = RemoteDesktopSettings.pointerSpeedText(rounded)
        onChange(rounded)
    }
}
#endif
