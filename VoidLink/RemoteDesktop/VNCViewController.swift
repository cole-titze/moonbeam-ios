//
//  VNCViewController.swift
//  Moonbeam
//
//  Full-screen VNC session. Touch works like a touch screen: tap to click,
//  drag to drag, two-finger tap to right-click, two-finger drag to scroll.
//  Hardware keyboards and the on-screen keyboard send keys to the host.
//

import UIKit

@objcMembers
final class VNCViewController: UIViewController, VNCClientDelegate, UIKeyInput, UIGestureRecognizerDelegate {
    /// Called after the session ends and the view is dismissed.
    var onClose: (() -> Void)?

    private let host: TemporaryHost
    private var client: VNCClient?
    private let screenView = UIView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let controls = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    private var framebufferSize = CGSize.zero
    private var lastPointer = CGPoint.zero
    private var buttons: UInt8 = 0
    private var scrollRemainder: CGFloat = 0
    private var pressedKeys: [UIKeyboardHIDUsage: UInt32] = [:]
    private var closing = false
    private var showingKeyboard = false

    @objc(initWithHost:)
    init(host: TemporaryHost) {
        self.host = host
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
        view.addSubview(screenView)
        addGestures()

        spinner.color = .white
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = .white
        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        statusLabel.text = String(format: LocalizationHelper.localizedString(forKey: "Connecting to %@…"), host.name)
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
        guard client == nil, !closing else { return }
        let address = Utils.addressPortString(toAddress: host.activeAddress ?? host.address ?? "") ?? ""
        let client = VNCClient(host: address, port: host.remoteDesktopPort,
                               credentials: RemoteDesktopCredentialStore.load(hostUUID: host.uuid))
        client.delegate = self
        self.client = client
        client.connect()
        becomeFirstResponder()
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
        let stack = UIStackView(arrangedSubviews: [
            makeButton("keyboard", "Keyboard", #selector(toggleKeyboard)),
            makeButton("xmark", "Disconnect", #selector(disconnectTapped)),
        ])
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

    @objc private func disconnectTapped() {
        close()
    }

    private func close() {
        guard !closing else { return }
        closing = true
        client?.disconnect()
        client?.delegate = nil
        client = nil
        dismiss(animated: true) { [onClose] in
            onClose?()
        }
    }

    // MARK: - VNCClientDelegate

    func vncClient(_ client: VNCClient, needsCredentialsWithUsername needsUsername: Bool,
                   completion: @escaping (VNCCredentials?) -> Void) {
        let alert = UIAlertController(title: host.name,
                                      message: LocalizationHelper.localizedString(forKey: needsUsername
                                          ? "Enter the user name and password for this Mac."
                                          : "Enter the VNC password."),
                                      preferredStyle: .alert)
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
        framebufferSize = CGSize(width: width, height: height)
        spinner.stopAnimating()
        statusLabel.isHidden = true
        if let credentials = client.usedCredentials {
            RemoteDesktopCredentialStore.save(credentials, hostUUID: host.uuid)
        }
    }

    func vncClient(_ client: VNCClient, didUpdateFramebuffer image: CGImage) {
        framebufferSize = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenView.layer.contents = image
        CATransaction.commit()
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
        }
        spinner.stopAnimating()
        let alert = UIAlertController(title: LocalizationHelper.localizedString(forKey: "Disconnected"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Ok"), style: .default) { [weak self] _ in
            self?.close()
        })
        if presentedViewController != nil {
            dismiss(animated: false) { [weak self] in self?.present(alert, animated: true) }
        } else {
            present(alert, animated: true)
        }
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
        client?.sendPointer(x: Int(point.x), y: Int(point.y), buttons: buttons)
    }

    private func addGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        screenView.addGestureRecognizer(tap)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        screenView.addGestureRecognizer(twoFingerTap)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.maximumNumberOfTouches = 1
        drag.delegate = self
        screenView.addGestureRecognizer(drag)

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.allowedScrollTypesMask = .continuous
        screenView.addGestureRecognizer(scroll)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        screenView.addGestureRecognizer(hover)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = remotePoint(for: gesture.location(in: screenView))
        sendPointer(at: point, buttons: 0)
        sendPointer(at: point, buttons: 1)
        sendPointer(at: point, buttons: 0)
    }

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        let point = remotePoint(for: gesture.location(in: screenView))
        sendPointer(at: point, buttons: 0)
        sendPointer(at: point, buttons: 4)
        sendPointer(at: point, buttons: 0)
    }

    @objc private func handleDrag(_ gesture: UIPanGestureRecognizer) {
        let point = remotePoint(for: gesture.location(in: screenView))
        switch gesture.state {
        case .began:
            // Start at the finger's first position, not where the pan was recognized.
            let start = remotePoint(for: CGPoint(x: gesture.location(in: screenView).x - gesture.translation(in: screenView).x,
                                                 y: gesture.location(in: screenView).y - gesture.translation(in: screenView).y))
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
            lastPointer = remotePoint(for: gesture.location(in: screenView))
        }
        scrollRemainder += gesture.translation(in: screenView).y
        gesture.setTranslation(.zero, in: screenView)
        let step: CGFloat = 24
        while abs(scrollRemainder) >= step {
            // Natural scrolling: fingers up scrolls the content up (wheel down).
            let button: UInt8 = scrollRemainder < 0 ? 16 : 8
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
        for scalar in text.unicodeScalars {
            client?.sendKeyPress(Self.keysym(for: scalar))
        }
    }

    func deleteBackward() {
        client?.sendKeyPress(0xFF08)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let keysym = Self.keysym(for: key) else {
                unhandled.insert(press)
                continue
            }
            pressedKeys[key.keyCode] = keysym
            client?.sendKey(keysym, down: true)
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys(presses, event: event, cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys(presses, event: event, cancelled: true)
    }

    private func releaseKeys(_ presses: Set<UIPress>, event: UIPressesEvent?, cancelled: Bool) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let keysym = pressedKeys.removeValue(forKey: key.keyCode) else {
                unhandled.insert(press)
                continue
            }
            client?.sendKey(keysym, down: false)
        }
        if !unhandled.isEmpty {
            if cancelled {
                super.pressesCancelled(unhandled, with: event)
            } else {
                super.pressesEnded(unhandled, with: event)
            }
        }
    }

    /// X11 keysym for a character: Latin-1 maps directly, other Unicode uses 0x01000000 + code point.
    private static func keysym(for scalar: Unicode.Scalar) -> UInt32 {
        switch scalar.value {
        case 0x0A, 0x0D: return 0xFF0D // Return
        case 0x09: return 0xFF09 // Tab
        case 0x08, 0x7F: return 0xFF08 // BackSpace
        case 0x1B: return 0xFF1B // Escape
        case 0x20...0x7E, 0xA0...0xFF: return scalar.value
        default: return 0x0100_0000 + scalar.value
        }
    }

    private static let specialKeys: [UIKeyboardHIDUsage: UInt32] = [
        .keyboardReturnOrEnter: 0xFF0D, .keypadEnter: 0xFF8D, .keyboardEscape: 0xFF1B,
        .keyboardDeleteOrBackspace: 0xFF08, .keyboardDeleteForward: 0xFFFF, .keyboardTab: 0xFF09,
        .keyboardSpacebar: 0x20,
        .keyboardLeftArrow: 0xFF51, .keyboardUpArrow: 0xFF52, .keyboardRightArrow: 0xFF53, .keyboardDownArrow: 0xFF54,
        .keyboardHome: 0xFF50, .keyboardEnd: 0xFF57, .keyboardPageUp: 0xFF55, .keyboardPageDown: 0xFF56,
        .keyboardInsert: 0xFF63,
        .keyboardLeftShift: 0xFFE1, .keyboardRightShift: 0xFFE2,
        .keyboardLeftControl: 0xFFE3, .keyboardRightControl: 0xFFE4,
        .keyboardCapsLock: 0xFFE5,
        .keyboardLeftAlt: 0xFFE9, .keyboardRightAlt: 0xFFEA,
        .keyboardLeftGUI: 0xFFEB, .keyboardRightGUI: 0xFFEC,
        .keyboardF1: 0xFFBE, .keyboardF2: 0xFFBF, .keyboardF3: 0xFFC0, .keyboardF4: 0xFFC1,
        .keyboardF5: 0xFFC2, .keyboardF6: 0xFFC3, .keyboardF7: 0xFFC4, .keyboardF8: 0xFFC5,
        .keyboardF9: 0xFFC6, .keyboardF10: 0xFFC7, .keyboardF11: 0xFFC8, .keyboardF12: 0xFFC9,
    ]

    private static func keysym(for key: UIKey) -> UInt32? {
        if let special = specialKeys[key.keyCode] {
            return special
        }
        // With Control/Command held, `characters` can be a control code, so
        // use the unmodified character and let the modifier keys do the rest.
        let useUnmodified = key.modifierFlags.contains(.control) || key.modifierFlags.contains(.command)
            || key.modifierFlags.contains(.alternate)
        let text = useUnmodified ? key.charactersIgnoringModifiers : key.characters
        guard let scalar = text.unicodeScalars.first, scalar.value >= 0x20 else {
            return nil
        }
        return keysym(for: scalar)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }
}
