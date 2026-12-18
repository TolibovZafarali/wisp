import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The recovery key is never written to the keychain. Each installation gets a fresh key slot.
enum VaultAccess {
    private static func access(_ biometrics: Bool) throws -> SecAccessControl {
        let rule: SecAccessControlCreateFlags = biometrics ? .userPresence : .devicePasscode
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, rule, nil
        ) else { throw VaultError.keychain }
        return access
    }

    nonisolated(nonsending) static func authenticate(_ context: LAContext, biometrics: Bool) async throws {
        let reason = "Unlock your private documents."
        context.localizedReason = reason
        do {
            let success: Bool
            if biometrics {
                success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            } else {
                success = try await context.evaluateAccessControl(access(false), operation: .useItem, localizedReason: reason)
            }
            guard success else { throw VaultError.authentication }
        } catch { throw VaultError.authentication }
    }

    private static func item(_ slot: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.wisp.vault.v1",
            kSecAttrAccount as String: slot.uuidString,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func install(_ key: SymmetricKey, slot: UUID, context: LAContext) throws {
        var query = item(slot)
        query[kSecAttrAccessControl as String] = try access(true)
        query[kSecUseAuthenticationContext as String] = context
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw VaultError.keychain }
    }

    static func remove(_ slot: UUID) {
        SecItemDelete(item(slot) as CFDictionary)
    }

    static func read(_ slot: UUID, context: LAContext) throws -> SymmetricKey {
        var query = item(slot)
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw VaultError.keyUnavailable }
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            throw VaultError.authentication
        }
        return SymmetricKey(data: data)
    }
}
