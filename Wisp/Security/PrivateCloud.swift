#if WISP_CLOUD
import Foundation
import CloudKit
import os

/// A client lives for one synchronization. Stop further transfers on any account change,
/// including a sign-out during a long upload. The next run rechecks the pinned account ID.
private final class AccountWatch {
    private let changed = OSAllocatedUnfairLock(initialState: false)
    private let token: NSObjectProtocol

    init() {
        token = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) {
            [changed] _ in changed.withLock { $0 = true }
        }
    }

    deinit { NotificationCenter.default.removeObserver(token) }

    func requireCurrent() throws {
        if changed.withLock({ $0 }) { throw VaultError.cloudAccount }
    }
}

/// Enabled only by an explicitly provisioned build. The default container must be identical on both platforms.
actor PrivateCloud: VaultTransport {
    private let container = CKContainer.default()
    private let accountWatch = AccountWatch()
    private var database: CKDatabase { container.privateCloudDatabase }
    private let root = CKRecord.ID(recordName: "library-v1")
    private var observed: CKRecord?

    func account() async throws -> String {
        try await request {
            guard try await self.container.accountStatus() == .available else { throw VaultError.cloudUnavailable }
            return try await self.container.userRecordID().recordName
        }
    }

    func head() async throws -> VaultRemoteHead? {
        try await request {
            do {
                let record = try await self.database.record(for: self.root)
                guard let tag = record.recordChangeTag, let bytes = record["payload"] as? Data else {
                    throw VaultError.damaged
                }
                self.observed = record
                return VaultRemoteHead(data: bytes, tag: tag)
            } catch let error as CKError where error.code == .unknownItem {
                self.observed = nil
                return nil
            }
        }
    }

    func publish(_ bytes: Data, replacing tag: String?) async throws {
        guard observed?.recordChangeTag == tag else { throw VaultError.changed }
        let record = observed ?? CKRecord(recordType: "WispLibrary", recordID: root)
        record["payload"] = bytes
        try await save(record)
    }

    func fetch(_ name: String) async throws -> Data {
        try await request {
            let record = try await self.database.record(for: CKRecord.ID(recordName: name))
            guard let asset = record["payload"] as? CKAsset, let url = asset.fileURL else { throw VaultError.damaged }
            return try VaultFiles.read(url, limit: 8 * 1_024 * 1_024)
        }
    }

    func insert(_ bytes: Data, name: String) async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try VaultFiles.write(bytes, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let record = CKRecord(recordType: "WispPart", recordID: CKRecord.ID(recordName: name))
        record["payload"] = CKAsset(fileURL: url)
        do {
            try await save(record)
        } catch VaultError.changed {
            // A retry after an ambiguous network failure may find this exact immutable part already saved.
            guard try await fetch(name) == bytes else { throw VaultError.changed }
        }
    }

    private func save(_ record: CKRecord) async throws {
        try await request {
            let response = try await self.database.modifyRecords(
                saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
            )
            guard let saved = response.saveResults[record.recordID] else { throw VaultError.cloudUnavailable }
            _ = try saved.get()
        }
    }

    func retire(_ names: [String]) async throws {
        for start in stride(from: 0, to: names.count, by: 100) {
            let ids = names[start..<min(names.count, start + 100)].map { CKRecord.ID(recordName: $0) }
            try await request {
                let response = try await self.database.modifyRecords(saving: [], deleting: ids, atomically: false)
                for id in ids {
                    guard let deletion = response.deleteResults[id] else { throw VaultError.cloudUnavailable }
                    do { try deletion.get() }
                    catch let error as CKError where error.code == .unknownItem { continue }
                }
            }
        }
    }

    private func request<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        for attempt in 0...2 {
            try Task.checkCancellation()
            try accountWatch.requireCurrent()
            do {
                let result = try await operation()
                try accountWatch.requireCurrent()
                return result
            } catch let error as CKError {
                switch error.code {
                case .serverRecordChanged, .unknownItem:
                    throw VaultError.changed
                case .quotaExceeded:
                    throw VaultError.cloudFull
                case .networkFailure, .networkUnavailable, .serviceUnavailable, .zoneBusy, .requestRateLimited:
                    guard attempt < 2 else { throw VaultError.cloudUnavailable }
                    let delay = max(error.retryAfterSeconds ?? 0, attempt == 0 ? 1 : 3)
                    try await Task.sleep(for: .seconds(delay))
                default:
                    throw VaultError.cloudUnavailable
                }
            }
        }
        throw VaultError.cloudUnavailable
    }
}
#endif
