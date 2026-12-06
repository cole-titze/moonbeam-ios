//
//  RemoteDesktopInput.swift
//  Moonbeam
//
//  The input side of a VNC or RDP session, so one viewer drives both.
//  VNC sends X11 keysyms; RDP sends PC scancodes.
//

import UIKit

protocol RemoteDesktopInput: AnyObject {
    /// Pointer position in desktop pixels with a button mask:
    /// 1 left, 2 middle, 4 right, 8 wheel up, 16 wheel down.
    func sendPointer(x: Int, y: Int, buttons: UInt8)
    /// A hardware key went down. Returns false if the key isn't sent to the host.
    func pressKey(_ key: UIKey) -> Bool
    /// Returns false if the matching press wasn't sent to the host.
    func releaseKey(_ key: UIKey) -> Bool
    /// Text from the on-screen keyboard.
    func typeText(_ text: String)
    func typeBackspace()
    func disconnect()
}

// MARK: - VNC

extension VNCClient: RemoteDesktopInput {
    func pressKey(_ key: UIKey) -> Bool {
        guard let keysym = Self.keysym(for: key) else { return false }
        // Release with the same keysym even if the modifiers change meanwhile.
        pressedKeysyms[key.keyCode.rawValue] = keysym
        sendKey(keysym, down: true)
        return true
    }

    func releaseKey(_ key: UIKey) -> Bool {
        guard let keysym = pressedKeysyms.removeValue(forKey: key.keyCode.rawValue) else { return false }
        sendKey(keysym, down: false)
        return true
    }

    func typeText(_ text: String) {
        for scalar in text.unicodeScalars {
            sendKeyPress(Self.keysym(for: scalar))
        }
    }

    func typeBackspace() {
        sendKeyPress(0xFF08)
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
}

// MARK: - RDP

extension RDPClient: RemoteDesktopInput {
    func pressKey(_ key: UIKey) -> Bool {
        guard let code = Self.scancodes[key.keyCode.rawValue] else { return false }
        sendScancode(code.scancode, extended: code.extended, down: true)
        return true
    }

    func releaseKey(_ key: UIKey) -> Bool {
        guard let code = Self.scancodes[key.keyCode.rawValue] else { return false }
        sendScancode(code.scancode, extended: code.extended, down: false)
        return true
    }

    func typeText(_ text: String) {
        sendText(text)
    }

    func typeBackspace() {
        sendScancode(0x0E, extended: false, down: true)
        sendScancode(0x0E, extended: false, down: false)
    }

    private struct Scancode {
        let scancode: UInt16
        let extended: Bool
    }

    /// USB HID keyboard usage → PC scancode set 1 (the key's position, so the
    /// host's keyboard layout decides the character).
    private static let scancodes: [Int: Scancode] = {
        var map: [Int: Scancode] = [:]
        func add(_ usage: Int, _ code: UInt16, extended: Bool = false) {
            map[usage] = Scancode(scancode: code, extended: extended)
        }
        // a–z
        let letters: [UInt16] = [0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                                 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C]
        for (i, code) in letters.enumerated() { add(0x04 + i, code) }
        // 1–9, 0
        for i in 0..<10 { add(0x1E + i, UInt16(0x02 + i)) }
        let plain: [(Int, UInt16)] = [
            (0x28, 0x1C), (0x29, 0x01), (0x2A, 0x0E), (0x2B, 0x0F), (0x2C, 0x39), // Return Esc Backspace Tab Space
            (0x2D, 0x0C), (0x2E, 0x0D), (0x2F, 0x1A), (0x30, 0x1B), (0x31, 0x2B), // - = [ ] \
            (0x32, 0x2B), (0x33, 0x27), (0x34, 0x28), (0x35, 0x29), (0x36, 0x33), // non-US # ; ' ` ,
            (0x37, 0x34), (0x38, 0x35), (0x39, 0x3A), // . / CapsLock
            (0x44, 0x57), (0x45, 0x58), (0x47, 0x46), // F11 F12 ScrollLock
            (0x53, 0x45), (0x55, 0x37), (0x56, 0x4A), (0x57, 0x4E), // NumLock, keypad * - +
            (0x59, 0x4F), (0x5A, 0x50), (0x5B, 0x51), (0x5C, 0x4B), (0x5D, 0x4C), // keypad 1–5
            (0x5E, 0x4D), (0x5F, 0x47), (0x60, 0x48), (0x61, 0x49), (0x62, 0x52), (0x63, 0x53), // keypad 6–9 0 .
            (0x64, 0x56), // non-US backslash
            (0xE0, 0x1D), (0xE1, 0x2A), (0xE2, 0x38), (0xE5, 0x36), // left Ctrl Shift Alt, right Shift
        ]
        for (usage, code) in plain { add(usage, code) }
        // F1–F10
        for i in 0..<10 { add(0x3A + i, UInt16(0x3B + i)) }
        let extended: [(Int, UInt16)] = [
            (0x46, 0x37), (0x49, 0x52), (0x4A, 0x47), (0x4B, 0x49), (0x4C, 0x53), // PrintScreen Insert Home PageUp Delete
            (0x4D, 0x4F), (0x4E, 0x51), (0x4F, 0x4D), (0x50, 0x4B), (0x51, 0x50), (0x52, 0x48), // End PageDown → ← ↓ ↑
            (0x54, 0x35), (0x58, 0x1C), (0x65, 0x5D), // keypad / and Enter, Menu
            (0xE3, 0x5B), (0xE4, 0x1D), (0xE6, 0x38), (0xE7, 0x5C), // left Windows (⌘), right Ctrl Alt Windows
        ]
        for (usage, code) in extended { add(usage, code, extended: true) }
        return map
    }()
}
