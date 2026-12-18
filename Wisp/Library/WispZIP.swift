import Foundation
import zlib

/// A store-only ZIP for already compressed documents. Names are always relative leaf names.
enum WispZIP {
    static func archive(_ entries: [(String, Data)]) throws -> Data {
        guard !entries.isEmpty, entries.count < Int(UInt16.max) else { throw LibraryError.archive }
        var output = Data(), directory = Data()
        var names = Set<String>()
        for (index, entry) in entries.enumerated() {
            let original = entry.0 as NSString
            let ext = String(original.pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(10))
            let base = original.deletingPathExtension.safeLabel
            let stem = base.isEmpty ? "Document \(index + 1)" : base
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            var name = stem + suffix, number = 2
            while !names.insert(name.lowercased()).inserted {
                name = "\(stem) (\(number))\(suffix)"
                number += 1
            }
            let bytes = Data(name.utf8)
            let data = entry.1
            guard output.count + data.count + bytes.count + 30 < Int(UInt32.max) else { throw LibraryError.archive }
            let crc = data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                UInt32(truncatingIfNeeded: crc32(0, buffer.bindMemory(to: UInt8.self).baseAddress, UInt32(buffer.count)))
            }
            let offset = UInt32(output.count)
            var header = Data()
            header.short(20); header.short(0x0800); header.short(0); header.short(0); header.short(33)
            header.long(crc); header.long(UInt32(data.count)); header.long(UInt32(data.count))
            header.short(UInt16(bytes.count)); header.short(0)
            output.long(0x04034b50); output.append(header); output.append(bytes); output.append(data)
            directory.long(0x02014b50); directory.short(20); directory.append(header)
            directory.short(0); directory.short(0); directory.short(0); directory.long(0); directory.long(offset)
            directory.append(bytes)
        }
        guard directory.count + output.count < Int(UInt32.max) else { throw LibraryError.archive }
        let start = UInt32(output.count)
        output.append(directory)
        output.long(0x06054b50); output.short(0); output.short(0)
        output.short(UInt16(entries.count)); output.short(UInt16(entries.count))
        output.long(UInt32(directory.count)); output.long(start); output.short(0)
        return output
    }
}

private extension Data {
    mutating func short(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
    mutating func long(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
