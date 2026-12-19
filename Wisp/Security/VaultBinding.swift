import CryptoKit
import Foundation

/// Only the device binding carries the PIN verifier and retry state. The entire record
/// is authenticated with the vault key, including the marker distinguishing it from legacy slots.
struct VaultBinding {
    private static let marker = Data("PIN1".utf8)
    private static let slotSize = 36
    private static let tagSize = 32
    static let legacySize = slotSize + tagSize
    private static let pinSize = marker.count + legacySize + tagSize + 1 + 8

    let slot: UUID
    private let verifier: Data?
    private var failures: UInt8 = 0
    private var retryAfter: UInt64 = 0
    var requiresPIN: Bool { verifier != nil }

    private static func message(_ pin: String?, slot: UUID) throws -> Data {
        guard let pin, pin.utf8.count == 4, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw VaultError.pinRequired
        }
        return Data(slot.uuidString.utf8) + Data(pin.utf8)
    }

    init(keys: VaultSecrets, pin: String?) throws {
        let slot = UUID()
        self.slot = slot
        if let pin {
            let message = try Self.message(pin, slot: slot)
            verifier = Data(HMAC<SHA256>.authenticationCode(for: message, using: keys.derive("device-pin")))
        } else {
            verifier = nil
        }
    }

    private init(slot: UUID, payload: Data) throws {
        self.slot = slot
        if payload.isEmpty {
            verifier = nil
        } else {
            verifier = Data(payload.prefix(Self.tagSize))
            failures = payload[payload.startIndex + Self.tagSize]
            retryAfter = try UInt64(vaultBytes: payload.suffix(8))
        }
    }

    static func load(from url: URL, using keysForSlot: (UUID) throws -> VaultSecrets) throws
        -> (binding: Self, keys: VaultSecrets) {
        guard let data = try? VaultFiles.read(url, limit: UInt64(pinSize)) else {
            throw VaultError.keyUnavailable
        }
        let legacy = data.count == legacySize
        guard legacy || (data.count == pinSize && data.starts(with: marker)) else { throw VaultError.damaged }
        let content = data.dropLast(tagSize)
        let record = content.dropFirst(legacy ? 0 : marker.count)
        guard let slot = UUID(uuidString: String(decoding: record.prefix(slotSize), as: UTF8.self)) else {
            throw VaultError.damaged
        }
        let keys = try keysForSlot(slot)
        guard HMAC<SHA256>.isValidAuthenticationCode(
            data.suffix(tagSize), authenticating: content, using: keys.derive("binding")
        ) else { throw VaultError.damaged }
        return (try Self(slot: slot, payload: Data(record.dropFirst(slotSize))), keys)
    }

    func save(to url: URL, keys: VaultSecrets) throws {
        var content = Data(slot.uuidString.utf8)
        if let verifier {
            content = Self.marker + content + verifier
            content.append(failures)
            content.append(retryAfter.vaultBytes)
        }
        let tag = HMAC<SHA256>.authenticationCode(for: content, using: keys.derive("binding"))
        try VaultFiles.write(content + Data(tag), to: url, replacing: true)
    }

    func check(_ pin: String?, keys: VaultSecrets, at url: URL, now: Date = .now) throws {
        guard let verifier else { return }
        let message = try Self.message(pin, slot: slot)
        let timestamp = UInt64(max(0, now.timeIntervalSince1970))
        if retryAfter > timestamp { throw VaultError.pinCooldown(Int(clamping: retryAfter - timestamp)) }
        var update = self
        guard HMAC<SHA256>.isValidAuthenticationCode(
            verifier, authenticating: message, using: keys.derive("device-pin")
        ) else {
            // Five misses start a 30-second delay. Further misses double it up to 15 minutes.
            update.failures = min(failures, 9) + 1
            let delay = update.failures < 5 ? 0 : min(900, 30 << Int(update.failures - 5))
            update.retryAfter = delay > 0 ? timestamp + UInt64(delay) : 0
            try update.save(to: url, keys: keys)
            if delay > 0 { throw VaultError.pinCooldown(delay) }
            throw VaultError.incorrectPIN
        }
        if failures != 0 {
            update.failures = 0
            update.retryAfter = 0
            try update.save(to: url, keys: keys)
        }
    }
}
