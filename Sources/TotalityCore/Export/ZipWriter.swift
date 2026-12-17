import Foundation

/// Writes a zip in memory, for a Word file. Entries are stored, not compressed: Word reads either, and
/// storing needs nothing but a checksum.
public struct ZipWriter {
    private var data = Data()
    private var directory = Data()
    private var count = 0

    public init() {}

    public mutating func add(_ name: String, _ contents: Data) {
        let crc = ZipFormat.crc32(contents)
        let offset = UInt32(data.count)
        data.append(ZipFormat.localHeader(name: name, crc: crc, size: UInt32(contents.count)))
        data.append(contents)
        directory.append(ZipFormat.centralEntry(name: name, crc: crc, size: UInt32(contents.count), offset: offset))
        count += 1
    }

    public func finished() -> Data {
        var result = data
        let start = UInt32(result.count)
        result.append(directory)
        result.append(ZipFormat.end(count: count, directorySize: directory.count, directoryStart: start))
        return result
    }

    public static func crc32(_ data: Data) -> UInt32 { ZipFormat.crc32(data) }
}

/// Writes a zip straight to a file, a piece at a time, so a large export never sits in memory whole.
/// Entries are stored, not compressed. Zips over 4 GB aren't supported and throw.
public final class ZipFileWriter {
    public enum Failure: Error { case tooLarge }

    private let handle: FileHandle
    private var directory = Data()
    private var count = 0
    private var offset: UInt64 = 0
    private var names = Set<String>()

    public init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
    }

    deinit { try? handle.close() }

    /// A name not used yet in this zip, ignoring case so nothing overwrites on unzipping:
    /// "Notes.md" becomes "Notes 2.md" the second time.
    public func uniqueName(_ name: String) -> String {
        guard names.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var index = 2
        func candidate() -> String { ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)" }
        while names.contains(candidate().lowercased()) { index += 1 }
        return candidate()
    }

    public func add(_ name: String, _ contents: Data) throws {
        try addEntry(name, size: UInt64(contents.count), crc: ZipFormat.crc32(contents)) {
            try handle.write(contentsOf: contents)
        }
    }

    /// Adds a file from disk, read twice in 1 MB pieces: once for its checksum, once to copy it.
    public func add(_ name: String, file: URL) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value ?? 0
        var crc: UInt32 = 0xFFFF_FFFF
        try Self.read(file) { crc = ZipFormat.update(crc, $0) }
        try addEntry(name, size: size, crc: crc ^ 0xFFFF_FFFF) {
            try Self.read(file) { try handle.write(contentsOf: $0) }
        }
    }

    public func finish() throws {
        guard offset <= UInt64(UInt32.max), UInt64(directory.count) + offset <= UInt64(UInt32.max) else { throw Failure.tooLarge }
        try handle.write(contentsOf: directory)
        try handle.write(contentsOf: ZipFormat.end(count: count, directorySize: directory.count, directoryStart: UInt32(offset)))
        try handle.close()
    }

    private func addEntry(_ name: String, size: UInt64, crc: UInt32, body: () throws -> Void) throws {
        let header = ZipFormat.localHeader(name: name, crc: crc, size: UInt32(clamping: size))
        guard offset + UInt64(header.count) + size <= UInt64(UInt32.max), count < Int(UInt16.max) else { throw Failure.tooLarge }
        let start = UInt32(offset)
        try handle.write(contentsOf: header)
        try body()
        offset += UInt64(header.count) + size
        directory.append(ZipFormat.centralEntry(name: name, crc: crc, size: UInt32(size), offset: start))
        names.insert(name.lowercased())
        count += 1
    }

    private static func read(_ file: URL, _ chunk: (Data) throws -> Void) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let piece = try input.read(upToCount: 1 << 20), !piece.isEmpty {
            try Task.checkCancellation()
            try chunk(piece)
        }
    }
}

/// The parts of a stored zip both writers share.
enum ZipFormat {
    /// A fixed time, 1 January 2001, so the same input always gives the same bytes.
    static let dosTime: UInt16 = 0
    static let dosDate: UInt16 = UInt16((2001 - 1980) << 9 | 1 << 5 | 1)

    static func localHeader(name: String, crc: UInt32, size: UInt32) -> Data {
        let nameBytes = Data(name.utf8)
        var local = Data()
        local.append(le32: 0x0403_4B50)
        local.append(le16: 20)          // version needed
        local.append(le16: 0x0800)      // names are UTF-8
        local.append(le16: 0)           // stored
        local.append(le16: dosTime)
        local.append(le16: dosDate)
        local.append(le32: crc)
        local.append(le32: size)
        local.append(le32: size)
        local.append(le16: UInt16(nameBytes.count))
        local.append(le16: 0)
        local.append(nameBytes)
        return local
    }

    static func centralEntry(name: String, crc: UInt32, size: UInt32, offset: UInt32) -> Data {
        let nameBytes = Data(name.utf8)
        var directory = Data()
        directory.append(le32: 0x0201_4B50)
        directory.append(le16: 20)      // made by
        directory.append(le16: 20)
        directory.append(le16: 0x0800)
        directory.append(le16: 0)
        directory.append(le16: dosTime)
        directory.append(le16: dosDate)
        directory.append(le32: crc)
        directory.append(le32: size)
        directory.append(le32: size)
        directory.append(le16: UInt16(nameBytes.count))
        directory.append(le16: 0)       // extra
        directory.append(le16: 0)       // comment
        directory.append(le16: 0)       // disk
        directory.append(le16: 0)       // internal attributes
        directory.append(le32: 0)       // external attributes
        directory.append(le32: offset)
        directory.append(nameBytes)
        return directory
    }

    static func end(count: Int, directorySize: Int, directoryStart: UInt32) -> Data {
        var result = Data()
        result.append(le32: 0x0605_4B50)
        result.append(le16: 0)
        result.append(le16: 0)
        result.append(le16: UInt16(count))
        result.append(le16: UInt16(count))
        result.append(le32: UInt32(directorySize))
        result.append(le32: directoryStart)
        result.append(le16: 0)
        return result
    }

    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var crc = crc
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc
    }

    static func crc32(_ data: Data) -> UInt32 {
        update(0xFFFF_FFFF, data) ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    mutating func append(le32 value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)])
    }
}
