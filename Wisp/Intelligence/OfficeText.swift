import Compression
import Foundation
import zlib

/// Reads text-bearing parts only. No archive member is ever written to disk.
enum OfficeText {
    static func extract(_ data: Data, ext: String) throws -> [String] {
        if data.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) {
            guard ext == "doc" || ext == "xls" else { throw ExtractionError.locked }
            return try LegacyOffice.extract(data, ext: ext)
        }
        let archive = try Package(data: data)
        if ext == "docx" || ext == "doc" {
            let body = try Part.parse(archive.xml("word/document.xml"), kind: .word)
            return try DocumentProcessor.plainPages(body.text)
        }

        let sharedPath = "xl/sharedStrings.xml"
        let shared = archive.names.contains(sharedPath)
            ? try Part.parse(archive.xml(sharedPath), kind: .shared).strings : []
        let sheets = archive.names.filter {
            $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml")
        }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
        guard !sheets.isEmpty else { throw ExtractionError.unreadable }
        var remaining = 16 * 1024 * 1024
        return try sheets.map { path in
            try Task.checkCancellation()
            let result = try Part.parse(archive.xml(path), kind: .sheet, shared: shared).text
            remaining -= result.utf8.count
            guard remaining >= 0 else { throw ExtractionError.tooLarge }
            return result
        }
    }

    private struct Package {
        private let data: Data
        private var entries: [String: Int] = [:]

        var names: Dictionary<String, Int>.Keys { entries.keys }

        init(data: Data) throws {
            self.data = data
            guard data.count >= 22,
                  let end = data.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards,
                                       in: max(data.startIndex, data.endIndex - 65557)..<data.endIndex)
            else { throw ExtractionError.unreadable }
            let directory = end.lowerBound - data.startIndex
            let count = try data.word(at: directory + 10)
            var offset = try data.dword(at: directory + 16)
            guard count <= 10_000 else { throw ExtractionError.tooLarge }
            var xmlSize = 0
            for _ in 0..<count {
                guard try data.dword(at: offset) == 0x02014b50 else { throw ExtractionError.unreadable }
                let nameLength = try data.word(at: offset + 28)
                guard nameLength <= 1024,
                      let name = String(data: try data.part(at: offset + 46, size: nameLength), encoding: .utf8)
                else { throw ExtractionError.unreadable }
                if name == "word/document.xml" || name == "xl/sharedStrings.xml" ||
                    (name.hasPrefix("xl/worksheets/sheet") && name.hasSuffix(".xml")) {
                    guard entries[name] == nil else { throw ExtractionError.unreadable }
                    xmlSize += try data.dword(at: offset + 24)
                    guard xmlSize <= 32 * 1024 * 1024 else { throw ExtractionError.tooLarge }
                    entries[name] = offset
                }
                let extras = try data.word(at: offset + 30) + data.word(at: offset + 32)
                offset += 46 + nameLength + extras
                guard offset <= directory else { throw ExtractionError.unreadable }
            }
        }

        func xml(_ name: String) throws -> Data {
            guard let offset = entries[name] else { throw ExtractionError.unreadable }
            guard try data.word(at: offset + 8) & 1 == 0 else { throw ExtractionError.locked }
            let method = try data.word(at: offset + 10)
            let size = try data.dword(at: offset + 24)
            let compressedSize = try data.dword(at: offset + 20)
            let local = try data.dword(at: offset + 42)
            guard try data.dword(at: local) == 0x04034b50, size > 0, compressedSize > 0,
                  compressedSize <= 32 * 1024 * 1024 else { throw ExtractionError.unreadable }
            let start = try local + 30 + data.word(at: local + 26) + data.word(at: local + 28)
            let input = try data.part(at: start, size: compressedSize)
            let xml: Data
            switch method {
            case 0:
                guard input.count == size else { throw ExtractionError.unreadable }
                xml = input
            case 8:
                var output = Data(count: size + 1)
                let decoded = output.withUnsafeMutableBytes { buffer in
                    input.withUnsafeBytes { source -> Int in
                        guard let dest = buffer.bindMemory(to: UInt8.self).baseAddress,
                              let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                        return compression_decode_buffer(dest, size + 1, src, input.count, nil, COMPRESSION_ZLIB)
                    }
                }
                guard decoded == size else { throw ExtractionError.unreadable }
                output.removeLast()
                xml = output
            default: throw ExtractionError.unsupported
            }
            let checksum = xml.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(xml.count)) }
            guard try Int(checksum) == data.dword(at: offset + 16) else { throw ExtractionError.unreadable }
            return xml
        }
    }

    private final class Part: NSObject, XMLParserDelegate {
        enum Kind { case word, shared, sheet }
        private let kind: Kind
        private var field = ""
        private var reading = false
        private var isShared = false
        private var remaining = 16 * 1024 * 1024
        private(set) var strings: [String]
        private(set) var text = ""

        private init(kind: Kind, strings: [String]) {
            self.kind = kind
            self.strings = strings
        }

        static func parse(_ data: Data, kind: Kind, shared: [String] = []) throws -> Part {
            guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil else {
                throw ExtractionError.unreadable
            }
            let reader = Part(kind: kind, strings: shared)
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = reader
            guard parser.parse(), parser.parserError == nil else { throw ExtractionError.unreadable }
            return reader
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if Task.isCancelled { parser.abortParsing(); return }
            switch (kind, name) {
            case (.word, "br"):
                append(attributes["w:type"] == "page" ? "\u{c}" : "\n", to: parser)
            case (.word, "tab"):
                append("\t", to: parser)
            case (.sheet, "c"):
                isShared = attributes["t"] == "s"
                field = ""
            case (_, "t"), (.sheet, "v"):
                reading = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard reading else { return }
            if kind == .word { append(string, to: parser) }
            else { field += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch (kind, name) {
            case (_, "t"), (.sheet, "v"):
                reading = false
            case (.word, "p"), (.sheet, "row"):
                append("\n", to: parser)
            case (.shared, "si"):
                guard strings.count < 500_000 else { parser.abortParsing(); return }
                strings.append(field)
                field = ""
            case (.sheet, "c"):
                if isShared {
                    guard let index = Int(field), strings.indices.contains(index) else { parser.abortParsing(); return }
                    append(strings[index], to: parser)
                } else {
                    append(field, to: parser)
                }
                append("\t", to: parser)
                field = ""
            default: break
            }
        }

        private func append(_ string: String, to parser: XMLParser) {
            remaining -= string.utf8.count
            guard remaining >= 0 else { parser.abortParsing(); return }
            text += string
        }
    }
}

extension Data {
    func part(at offset: Int, size: Int) throws -> Data {
        guard offset >= 0, size >= 0, offset <= count - size else { throw ExtractionError.unreadable }
        return subdata(in: startIndex + offset..<startIndex + offset + size)
    }

    func word(at offset: Int) throws -> Int {
        guard offset >= 0, offset <= count - 2 else { throw ExtractionError.unreadable }
        return withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }

    func dword(at offset: Int) throws -> Int {
        guard offset >= 0, offset <= count - 4 else { throw ExtractionError.unreadable }
        return withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}
