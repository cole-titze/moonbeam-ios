//
//  RemoteDesktopCredentialStore.swift
//  Moonbeam
//
//  Saves VNC/RDP logins, and the RDP certificate fingerprint the user
//  trusted, in the Keychain keyed by host UUID. Never in Core Data.
//

import Foundation
import Security

@objcMembers
final class RemoteDesktopCredentialStore: NSObject {
    private static let service = "Moonbeam remote desktop login"
    private static let certificateService = "Moonbeam remote desktop certificate"

    static func load(hostUUID: String) -> VNCCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: hostUUID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        return VNCCredentials(username: stored["username"] ?? "", password: stored["password"] ?? "")
    }

    static func save(_ credentials: VNCCredentials, hostUUID: String) {
        guard let data = try? JSONEncoder().encode(["username": credentials.username, "password": credentials.password]) else { return }
        delete(hostUUID: hostUUID)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: hostUUID,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            NSLog("Couldn't save the remote desktop login to the Keychain (%d)", Int(status))
        }
    }

    /// Forgets the saved login only; the trusted certificate stays.
    static func delete(hostUUID: String) {
        deleteItem(service: service, hostUUID: hostUUID)
    }

    /// Forgets everything saved for a host (when the host is removed).
    @objc(deleteAllForHostUUID:)
    static func deleteAll(hostUUID: String) {
        deleteItem(service: service, hostUUID: hostUUID)
        deleteItem(service: certificateService, hostUUID: hostUUID)
    }

    // MARK: - Trusted RDP certificate (trust on first use)

    static func trustedCertificateFingerprint(hostUUID: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: certificateService,
            kSecAttrAccount as String: hostUUID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func trustCertificate(fingerprint: String, hostUUID: String) {
        deleteItem(service: certificateService, hostUUID: hostUUID)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: certificateService,
            kSecAttrAccount as String: hostUUID,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(fingerprint.utf8),
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            NSLog("Couldn't save the remote desktop certificate to the Keychain (%d)", Int(status))
        }
    }

    private static func deleteItem(service: String, hostUUID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: hostUUID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
