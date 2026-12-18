import Foundation

/// Read-only support for Word 97–2003 text pieces and Excel BIFF8 cell values.
/// Deliberately ignores macros, embedded objects, links and executable formulas.
enum LegacyOffice {
    static func extract(_ data: Data, ext: String) throws -> [String] {
        let file = try CompoundFile(data: data)
        if ext == "xls" {
            return try cells(file.stream(named: "Workbook"))
        }
        let document = try file.stream(named: "WordDocument")
        guard try document.word(at: 0) == 0xa5ec else { throw ExtractionError.unsupported }
        let flags = try document.word(at: 10)
        guard flags & 0x0100 == 0 else { throw ExtractionError.locked }
        let table = try file.stream(named: flags & 0x0200 == 0 ? "0Table" : "1Table")
        let clx = try table.part(at: document.dword(at: 0x1a2), size: document.dword(at: 0x1a6))
        var start = 0
        while start < clx.count, clx[start] == 1 {
            start += try 3 + clx.word(at: start + 1)
        }
        guard start < clx.count, clx[start] == 2 else { throw ExtractionError.unreadable }
        let size = try clx.dword(at: start + 1)
        guard size >= 4, (size - 4) % 12 == 0, size <= clx.count - start - 5 else {
            throw ExtractionError.unreadable
        }
        let count = (size - 4) / 12
        let last = try document.dword(at: 0x4c)
        guard last <= 8 * 1024 * 1024, count <= 100_000 else { throw ExtractionError.tooLarge }
        start += 5
        var text = ""
        for index in 0..<count {
            let cp = try clx.dword(at: start + index * 4)
            if cp >= last { break }
            let end = try min(last, clx.dword(at: start + (index + 1) * 4))
            let address = try clx.dword(at: start + (count + 1) * 4 + index * 8 + 2)
            let narrow = address & 0x40000000 != 0
            let offset = (address & 0x3fffffff) / (narrow ? 2 : 1)
            let bytes = try document.part(at: offset, size: (end - cp) * (narrow ? 1 : 2))
            guard let piece = String(data: bytes, encoding: narrow ? .windowsCP1252 : .utf16LittleEndian) else {
                throw ExtractionError.unreadable
            }
            text += piece
        }
        return try DocumentProcessor.plainPages(text.replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{7}", with: "\t"))
    }

    private static func cells(_ workbook: Data) throws -> [String] {
        var pages: [String] = []
        var strings: [String] = []
        var offset = 0
        var row = -1
        var sheet: String?
        var budget = 16 * 1024 * 1024
        while offset + 4 <= workbook.count {
            try Task.checkCancellation()
            let type = try workbook.word(at: offset)
            let size = try workbook.word(at: offset + 2)
            let record = try workbook.part(at: offset + 4, size: size)
            offset += 4 + size
            switch type {
            case 0x2f: throw ExtractionError.locked
            case 0x809:
                if try record.word(at: 2) == 0x10 { sheet = ""; row = -1 }
            case 0x0a:
                if let sheet { pages.append(sheet) }
                sheet = nil
            case 0xfc:
                var table = StringTable(parts: [record])
                while offset + 4 <= workbook.count, try workbook.word(at: offset) == 0x3c {
                    let length = try workbook.word(at: offset + 2)
                    guard length > 0 else { throw ExtractionError.unreadable }
                    table.parts.append(try workbook.part(at: offset + 4, size: length))
                    offset += 4 + length
                }
                let count = try record.dword(at: 4)
                guard count <= 500_000 else { throw ExtractionError.tooLarge }
                for _ in 0..<count {
                    let string = try table.string()
                    budget -= string.utf8.count
                    guard budget >= 0 else { throw ExtractionError.tooLarge }
                    strings.append(string)
                }
            case 0xfd, 0x203, 0x27e, 0xbd:
                guard sheet != nil else { continue }
                let next = try record.word(at: 0)
                let value: String
                if type == 0xfd {
                    let index = try record.dword(at: 6)
                    guard strings.indices.contains(index) else { throw ExtractionError.unreadable }
                    value = strings[index]
                } else if type == 0x203 {
                    let bits = try UInt64(record.dword(at: 6)) | UInt64(record.dword(at: 10)) << 32
                    value = String(Double(bitPattern: bits))
                } else {
                    let end = type == 0xbd ? size - 2 : size
                    value = try stride(from: 6, to: end, by: 6).map { at in
                        let rk = try record.dword(at: at)
                        let numeric = rk & 2 == 2 ? Double(Int32(truncatingIfNeeded: rk) >> 2)
                            : Double(bitPattern: UInt64(rk & ~3) << 32)
                        return String(numeric / (rk & 1 == 1 ? 100 : 1))
                    }.joined(separator: "\t")
                }
                budget -= value.utf8.count + 1
                guard budget >= 0 else { throw ExtractionError.tooLarge }
                sheet?.append(next == row ? "\t" : "\n")
                sheet?.append(value)
                row = next
            default: break
            }
        }
        guard !pages.isEmpty else { throw ExtractionError.unsupported }
        return pages
    }

    private struct StringTable {
        var parts: [Data]
        var index = 0
        var cursor = 8

        mutating func bytes(_ count: Int) throws -> Data {
            guard count <= 8 * 1024 * 1024 else { throw ExtractionError.tooLarge }
            var result = Data()
            while result.count < count {
                if cursor == parts[index].count { index += 1; cursor = 0 }
                guard index < parts.count else { throw ExtractionError.unreadable }
                let size = min(parts[index].count - cursor, count - result.count)
                guard size > 0 else { throw ExtractionError.unreadable }
                result += try parts[index].part(at: cursor, size: size)
                cursor += size
            }
            return result
        }

        mutating func string() throws -> String {
            var length = try bytes(2).word(at: 0)
            let flags = try bytes(1)[0]
            let runs = flags & 8 == 0 ? 0 : try bytes(2).word(at: 0)
            let extended = flags & 4 == 0 ? 0 : try bytes(4).dword(at: 0)
            var wide = flags & 1 == 1
            var result = ""
            while length > 0 {
                if cursor == parts[index].count { wide = try bytes(1)[0] & 1 == 1 }
                let count = min(length, (parts[index].count - cursor) / (wide ? 2 : 1))
                guard count > 0, let value = try String(data: bytes(count * (wide ? 2 : 1)),
                                                        encoding: wide ? .utf16LittleEndian : .isoLatin1)
                else { throw ExtractionError.unreadable }
                result += value
                length -= count
            }
            _ = try bytes(runs * 4 + extended)
            return result
        }
    }

    private struct CompoundFile {
        let data: Data
        let sectorSize: Int
        let fat: Data
        let directory: Data

        init(data: Data) throws {
            self.data = data
            let shift = try data.word(at: 30)
            guard [9, 12].contains(shift), try data.word(at: 32) == 6 else { throw ExtractionError.unsupported }
            sectorSize = 1 << shift
            let sectors = try data.dword(at: 44)
            guard sectors <= 109 else { throw ExtractionError.tooLarge }
            var allocation = Data()
            for index in 0..<sectors {
                let number = try data.dword(at: 76 + index * 4)
                allocation += try data.part(at: (number + 1) * sectorSize, size: sectorSize)
            }
            fat = allocation
            directory = try Self.read(data, first: data.dword(at: 48), size: nil, unit: sectorSize, table: fat)
        }

        func stream(named name: String) throws -> Data {
            for position in stride(from: 0, to: directory.count, by: 128) {
                let nameLength = try directory.word(at: position + 64)
                guard nameLength >= 2, nameLength <= 64 else { continue }
                let bytes = try directory.part(at: position, size: nameLength - 2)
                guard String(data: bytes, encoding: .utf16LittleEndian) == name else { continue }
                let first = try directory.dword(at: position + 116)
                let length = try directory.dword(at: position + 120)
                guard length < 4096 else {
                    return try Self.read(data, first: first, size: length, unit: sectorSize, table: fat)
                }
                let mini = try Self.read(data, first: data.dword(at: 60), size: nil, unit: sectorSize, table: fat)
                let root = try Self.read(data, first: directory.dword(at: 116),
                                         size: directory.dword(at: 120), unit: sectorSize, table: fat)
                return try Self.read(root, first: first, size: length, unit: 64, table: mini)
            }
            throw ExtractionError.unsupported
        }

        private static func read(_ data: Data, first: Int, size: Int?, unit: Int, table: Data) throws -> Data {
            var seen = Set<Int>()
            var current = first
            var result = Data()
            while current != 0xfffffffe {
                guard seen.insert(current).inserted else { throw ExtractionError.unreadable }
                guard result.count < 16 * 1024 * 1024 else { throw ExtractionError.tooLarge }
                let offset = (current + (unit == 64 ? 0 : 1)) * unit
                result += try data.part(at: offset, size: unit)
                current = try table.dword(at: current * 4)
            }
            guard let size else { return result }
            guard result.count >= size else { throw ExtractionError.unreadable }
            return Data(result.prefix(size))
        }
    }
}
