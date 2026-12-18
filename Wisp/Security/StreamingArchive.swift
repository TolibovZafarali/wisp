import Foundation
import zlib

#if !WISP_RECOVERY_TOOL
extension Vault {
    /// Explicit, unencrypted export. The destination must be a new file in the user's selected directory.
    func exportArchive(entries: [(String, UUID)], to url: URL) throws {
        let (keys, catalog) = try unlocked()
        try StreamingArchive.export(entries, files: files, keys: keys, sizes: catalog.sizes, to: url)
    }
}
#endif

struct ArchiveEntryNames {
    private var names: Set<String> = []
    private var nextSuffix: [String: Int] = [:]
    var count: Int { names.count }

    mutating func insert(base: String, suffix: String) -> Data {
        // Common titles can repeat thousands of times. Resume after the last collision,
        // while still checking for explicitly named entries such as "Receipt (2)".
        let name = base + suffix
        let key = name.precomposedStringWithCanonicalMapping.lowercased()
        if names.insert(key).inserted { return Data(name.utf8) }
        var index = nextSuffix[key] ?? 2
        while true {
            let candidate = "\(base) (\(index))\(suffix)"
            index += 1
            if names.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                nextSuffix[key] = index
                return Data(candidate.utf8)
            }
        }
    }
}

/// Store-only ZIP keeps PDF and image bytes unchanged. Only the central directory stays in memory.
struct StreamingArchive {
    static func export(_ entries: [(String, UUID)], files: VaultFiles, keys: VaultSecrets,
                       sizes: [UUID: UInt64], to url: URL) throws {
        guard !entries.isEmpty, url.isFileURL else { throw VaultError.storage }
        do {
            try files.checkObjectsDirectory()
            let parent = url.deletingLastPathComponent()
            let attributes = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw VaultError.storage }
            guard !FileManager.default.fileExists(atPath: url.path) else { throw VaultError.fileExists }
            var needed: UInt64 = 0
            for (_, id) in entries {
                guard let size = sizes[id] else { throw VaultError.damaged }
                guard size <= UInt64.max - 512, needed <= UInt64.max - (size + 512) else { throw VaultError.noSpace }
                needed += size + 512
            }
            try VaultFiles.availableSpace(for: url, needed: needed)
            try VaultFiles.write(url, plaintextExport: true) { output in
                var archive = StreamingArchive(output: output)
                for (name, id) in entries {
                    guard let size = sizes[id] else { throw VaultError.damaged }
                    try archive.append(name, id: id, file: files.object(id), encodedLength: size, keys: keys)
                }
                try archive.finish()
            }
        } catch { throw VaultError.safe(error) }
    }
    let output: FileHandle
    private var directory = Data()
    private var names = ArchiveEntryNames()
    private var needs64 = false

    init(output: FileHandle) { self.output = output }

    private mutating func leaf(_ name: String) -> Data {
        let source = name as NSString
        let ext = String(source.pathExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12))
        let suffix = ext.isEmpty ? "" : "." + ext
        var base = source.deletingPathExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let unsafe = CharacterSet(charactersIn: "/\\:<>|?*\"").union(.controlCharacters)
        if base.isEmpty || base.utf8.count > 140 || base.rangeOfCharacter(from: unsafe) != nil {
            base = "Document"
        }
        #if !WISP_RECOVERY_TOOL
        // The standalone reader generates only numbered labels, including for entries past 9,999.
        // For user-supplied titles, never substitute a stable vault object identifier.
        if UUID(uuidString: base) != nil || base.range(of: #"[0-9]([ .-]?[0-9]){4}"#, options: .regularExpression) != nil {
            base = "Document"
        }
        #endif
        return names.insert(base: base, suffix: suffix)
    }

    mutating func append(_ name: String, id: UUID, file: URL, encodedLength: UInt64, keys: VaultSecrets) throws {
        let bytes = leaf(name)
        let offset = try output.offset()
        guard try VaultFiles.length(file) == encodedLength else { throw VaultError.damaged }
        let source = try FileHandle(vaultReading: file)
        defer { try? source.close() }
        let size = try UInt64(vaultBytes: source.vaultRead(8))
        guard try VaultBlob.encodedSize(size) == encodedLength else { throw VaultError.damaged }
        try source.seek(toOffset: 0)

        let large = size >= UInt32.max
        let far = offset >= UInt32.max
        needs64 = needs64 || large || far
        let version: UInt16 = (large || far) ? 45 : 20
        var local = Data()
        local.zip(UInt32(0x04034b50))
        local.append(Self.common(version: version, size: size, crc: 0))
        let localExtra = Self.extra(size: large ? size : nil, offset: nil)
        local.zip(UInt16(bytes.count))
        local.zip(UInt16(localExtra.count))
        local.append(bytes)
        local.append(localExtra)
        try output.write(contentsOf: local)

        var crc: uLong = 0
        try VaultBlob.process(id: id, secrets: keys, encodedLength: encodedLength, read: source.vaultRead) { block in
            crc = block.withUnsafeBytes { raw in
                crc32(crc, raw.bindMemory(to: UInt8.self).baseAddress, uInt(raw.count))
            }
            try output.write(contentsOf: block)
        }
        try source.vaultRequireEnd()
        let end = try output.offset()
        guard end - offset - UInt64(local.count) == size else { throw VaultError.storage }
        let checksum = UInt32(truncatingIfNeeded: crc)
        var field = Data()
        field.zip(checksum)
        try output.seek(toOffset: offset + 14)
        try output.write(contentsOf: field)
        try output.seek(toOffset: end)

        let extra = Self.extra(size: large ? size : nil, offset: far ? offset : nil)
        directory.zip(UInt32(0x02014b50))
        directory.zip(UInt16(0x032d))
        directory.append(Self.common(version: version, size: size, crc: checksum))
        directory.zip(UInt16(bytes.count))
        directory.zip(UInt16(extra.count))
        directory.zip(UInt16(0)) // file comment
        directory.zip(UInt16(0)) // disk number
        directory.zip(UInt16(0)) // internal attributes
        directory.zip(UInt32(0o100600 << 16))
        directory.zip(UInt32(clamping: offset))
        directory.append(bytes)
        directory.append(extra)
    }

    private static func common(version: UInt16, size: UInt64, crc: UInt32) -> Data {
        var fields = Data()
        fields.zip(version)
        fields.zip(UInt16(0x0800)) // UTF-8, sizes known, no descriptor
        fields.zip(UInt16(0)) // stored
        fields.zip(UInt16(0))
        fields.zip(UInt16(33)) // January 1, 1980, no source timestamps
        fields.zip(crc)
        fields.zip(UInt32(clamping: size))
        fields.zip(UInt32(clamping: size))
        return fields
    }

    private static func extra(size: UInt64?, offset: UInt64?) -> Data {
        var body = Data()
        if let size { body.zip(size); body.zip(size) }
        if let offset { body.zip(offset) }
        guard !body.isEmpty else { return body }
        var fields = Data()
        fields.zip(UInt16(1)) // ZIP64 extra field
        fields.zip(UInt16(body.count))
        fields.append(body)
        return fields
    }

    func finish() throws {
        let offset = try output.offset()
        try output.write(contentsOf: directory)
        var end = Data()
        if needs64 || names.count >= UInt16.max || directory.count >= UInt32.max || offset >= UInt32.max {
            let position = try output.offset()
            end.zip(UInt32(0x06064b50))
            end.zip(UInt64(44))
            end.zip(UInt16(0x032d))
            end.zip(UInt16(45))
            end.zip(UInt32(0))
            end.zip(UInt32(0))
            end.zip(UInt64(names.count))
            end.zip(UInt64(names.count))
            end.zip(UInt64(directory.count))
            end.zip(offset)
            end.zip(UInt32(0x07064b50))
            end.zip(UInt32(0))
            end.zip(position)
            end.zip(UInt32(1))
        }
        end.zip(UInt32(0x06054b50))
        end.zip(UInt16(0))
        end.zip(UInt16(0))
        end.zip(UInt16(clamping: names.count))
        end.zip(UInt16(clamping: names.count))
        end.zip(UInt32(clamping: directory.count))
        end.zip(UInt32(clamping: offset))
        end.zip(UInt16(0))
        try output.write(contentsOf: end)
    }
}

private extension Data {
    mutating func zip<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
