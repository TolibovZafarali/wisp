import Foundation
import Darwin

enum VaultError: LocalizedError, Equatable {
    case authentication, keychain, keyUnavailable, recoveryKey, locked, alreadyExists
    case pinRequired, incorrectPIN, pinCooldown(Int)
    case damaged, unsupported, noSpace, fileExists, storage, changed, cloudDisabled
    case cloudUnavailable, cloudEmpty, cloudDifferent, cloudAccount, cloudFull

    var errorDescription: String? {
        switch self {
        case .authentication: "Authenticate with your device to continue. Set up a passcode or password if needed."
        case .keychain: "Could not secure the vault key. Check your device passcode and app signing."
        case .keyUnavailable: "This device no longer has the vault key. Use your recovery key."
        case .recoveryKey: "Check the recovery key and the selected vault or backup."
        case .pinRequired: "Enter a four-digit Wisp PIN."
        case .incorrectPIN: "Incorrect PIN. Try again."
        case .pinCooldown(let seconds): "Too many incorrect PINs. Try again in \(seconds) \(seconds == 1 ? "second" : "seconds") or use your recovery key."
        case .locked: "Unlock Wisp to continue."
        case .alreadyExists: "This device already has a vault. Restore on a new installation to keep both libraries safe."
        case .damaged: "The vault or backup is incomplete or failed an integrity check. Keep the original and check a separate backup."
        case .unsupported: "This vault format requires a compatible version of Wisp."
        case .noSpace: "There is too little space to complete this operation. Free space and try again."
        case .fileExists: "A file already exists here. Choose a different name."
        case .storage: "The file could not be read or saved. Check storage and file access."
        case .changed: "The library changed during this operation. Try again."
        case .cloudDisabled: "This build does not have iCloud configured."
        case .cloudUnavailable: "Check iCloud sign-in and connectivity. Your local changes are saved."
        case .cloudEmpty: "No Wisp vault was found in this iCloud account."
        case .cloudDifferent: "iCloud holds a different vault. Join it with its recovery key from a new installation."
        case .cloudAccount: "Sign back into the original iCloud account to synchronize this vault."
        case .cloudFull: "iCloud does not have enough available storage. Your local changes are saved."
        }
    }

    static func safe(_ error: Error) -> Error {
        if error is Self || error is CancellationError { return error }
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError
            || failure.domain == NSPOSIXErrorDomain && failure.code == ENOSPC {
            return Self.noSpace
        }
        return Self.storage
    }
}

struct VaultFiles: Sendable {
    let directory: URL
    var catalog: URL { directory.appendingPathComponent("catalog") }
    var binding: URL { directory.appendingPathComponent("binding") }
    var checkpoint: URL { directory.appendingPathComponent("checkpoint") }
    var restoreMarker: URL { directory.appendingPathComponent("restored") }
    var restoredAt: Date? {
        try? restoreMarker.resourceValues(forKeys: [.creationDateKey]).creationDate
    }
    var objects: URL { directory.appendingPathComponent("objects", isDirectory: true) }
    var exists: Bool { FileManager.default.fileExists(atPath: directory.path) }

    func object(_ id: UUID) -> URL {
        objects.appendingPathComponent(id.uuidString)
    }

    func checkObjectsDirectory() throws {
        var info = stat()
        guard Darwin.lstat(objects.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw VaultError.damaged
        }
    }

    static func createDirectory(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
    }

    func staging() throws -> Self {
        let parent = directory.deletingLastPathComponent()
        try Self.createDirectory(parent)
        let staging = Self(directory: parent.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true))
        try Self.createDirectory(staging.objects)
        var url = staging.directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try url.setResourceValues(attributes)
        return staging
    }

    static func availableSpace(for url: URL, needed: UInt64) throws {
        let root = url.deletingLastPathComponent()
        if let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free >= 0, UInt64(free) < needed {
            throw VaultError.noSpace
        }
    }

    // A new file lives next to the destination and becomes visible only after a complete, synced write.
    static func write(_ url: URL, replacing: Bool = false, plaintextExport: Bool = false,
                      body: (FileHandle) throws -> Void) throws {
        guard url.isFileURL else { throw VaultError.storage }
        // A force-quit can bypass defer. Make incomplete user-selected cleartext exports visible.
        let prefix = plaintextExport ? "Wisp unfinished export - " : ".partial-"
        let temporary = url.deletingLastPathComponent().appendingPathComponent(prefix + UUID().uuidString)
        let fd = Darwin.open(temporary.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == ENOSPC ? VaultError.noSpace : VaultError.storage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporary.path)
            #endif
            try body(handle)
            try handle.synchronize()
            try handle.close()
            try Task.checkCancellation()
            try publish(temporary, at: url, replacing: replacing)
        } catch {
            try? handle.close()
            throw VaultError.safe(error)
        }
    }

    static func publish(_ source: URL, at url: URL, replacing: Bool = false) throws {
        let flags = replacing ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(source.path, url.path, flags) == 0 else {
            if errno == EEXIST { throw VaultError.fileExists }
            throw errno == ENOSPC ? VaultError.noSpace : VaultError.storage
        }
        // Some file providers do not support fsync on a directory.
        let fd = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd >= 0 { _ = fsync(fd); _ = close(fd) }
    }

    static func write(_ data: Data, to url: URL, replacing: Bool = false) throws {
        try write(url, replacing: replacing) { try $0.write(contentsOf: data) }
    }

    static func length(_ url: URL) throws -> UInt64 {
        guard url.isFileURL else { throw VaultError.storage }
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw VaultError.damaged
        }
        return UInt64(info.st_size)
    }

    static func read(_ url: URL, limit: UInt64) throws -> Data {
        let size = try length(url)
        guard size <= limit, size <= Int.max else { throw VaultError.damaged }
        let input = try FileHandle(vaultReading: url)
        defer { try? input.close() }
        let data = try input.vaultRead(Int(size))
        try input.vaultRequireEnd()
        return data
    }

    func storageBytes() -> Int64 {
        let names: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let contents = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(names))
        var bytes: Int64 = 0
        while let item = contents?.nextObject() as? URL {
            if let info = try? item.resourceValues(forKeys: names), info.isRegularFile == true {
                bytes += Int64(info.fileSize ?? 0)
            }
        }
        return bytes
    }
}

extension FileHandle {
    /// Check the opened descriptor, so a symlink substitution between stat and open fails closed.
    convenience init(vaultReading url: URL) throws {
        guard url.isFileURL else { throw VaultError.storage }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw errno == ELOOP ? VaultError.damaged : VaultError.storage }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            _ = Darwin.close(fd)
            throw VaultError.damaged
        }
        self.init(fileDescriptor: fd, closeOnDealloc: true)
    }

    func vaultRead(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            // FileHandle can return autoreleased buffers. A long actor operation may otherwise
            // keep every chunk alive until the outer task yields.
            let chunk = try autoreleasepool { try read(upToCount: min(1_048_576, count - data.count)) }
            guard let bytes = chunk, !bytes.isEmpty else {
                throw VaultError.damaged
            }
            if bytes.count == count { return bytes }
            data.append(bytes)
        }
        return data
    }

    func vaultRequireEnd() throws {
        guard try read(upToCount: 1)?.isEmpty != false else { throw VaultError.damaged }
    }
}

extension UInt64 {
    var vaultBytes: Data {
        withUnsafeBytes(of: self.bigEndian) { Data($0) }
    }

    init(vaultBytes: Data) throws {
        guard vaultBytes.count == MemoryLayout<Self>.size else { throw VaultError.damaged }
        self = vaultBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    }
}
