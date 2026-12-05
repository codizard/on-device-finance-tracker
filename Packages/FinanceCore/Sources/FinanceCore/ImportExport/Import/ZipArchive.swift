import Foundation
#if canImport(Compression)
import Compression
#endif

// Import I3, IMP-36: a minimal, strict reader for the zip container of an `.xlsx` workbook — no
// dependency. The central directory is read from the end of the file; an entry is stored (method 0)
// or raw DEFLATE (method 8, inflated with Apple's Compression framework, `COMPRESSION_ZLIB` = raw
// DEFLATE, RFC 1951). Every size is checked before anything is inflated (zip bombs), every offset is
// bounds-checked, the output is exactly the declared size and its CRC-32 must match. Pure; never
// throws past its own API; never crashes on any input (fuzzed).

public enum ZipError: Error, Hashable, Sendable {
    /// Not a zip, damaged, encrypted, ZIP64, an unknown method, a wrong CRC, …
    case malformed
    /// The declared sizes are over the limits (`ZipArchive.Limits`).
    case tooLarge
    /// Compressed far more than any real workbook part (a zip bomb).
    case suspiciousRatio
    /// Raw DEFLATE can't be inflated on this platform (no Compression framework: Linux).
    case unsupported
}

public struct ZipArchive: Sendable {
    public struct Limits: Hashable, Sendable {
        /// Sum of the declared uncompressed sizes of every entry (IMP-36: 100 MB).
        public var maxTotalUncompressed = 100 * 1024 * 1024
        /// At most this many entries.
        public var maxEntries = 10_000
        /// An entry larger than `ratioFloor` may be at most `maxRatio` times its compressed size.
        public var maxRatio = 100
        public var ratioFloor = 1024 * 1024

        public init() {}
    }

    public struct Entry: Hashable, Sendable {
        public var name: String
        var method: UInt16
        var flags: UInt16
        var crc: UInt32
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    let data: [UInt8]
    /// Usable entries by name (names with `..`, a leading `/` or `\`, or a drive letter are ignored).
    public let entries: [String: Entry]
    let limits: Limits

    /// Reads the central directory (nothing is inflated yet).
    public static func open(_ bytes: Data, limits: Limits = Limits()) -> Result<ZipArchive, ZipError> {
        let data = [UInt8](bytes)
        func u16(_ o: Int) -> Int? { o >= 0 && o + 2 <= data.count ? Int(data[o]) | Int(data[o + 1]) << 8 : nil }
        func u32(_ o: Int) -> Int? {
            guard o >= 0, o + 4 <= data.count else { return nil }
            return Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24
        }
        // End of central directory: the last signature within 22 + 65,535 bytes of the end.
        guard data.count >= 22 else { return .failure(.malformed) }
        var eocd: Int?
        var i = data.count - 22
        let stop = max(0, data.count - 22 - 65_535)
        while i >= stop {
            if data[i] == 0x50, data[i + 1] == 0x4B, data[i + 2] == 0x05, data[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard let e = eocd, let count = u16(e + 10), let cdSize = u32(e + 12), let cdOffset = u32(e + 16) else {
            return .failure(.malformed)
        }
        // ZIP64 markers or a directory outside the file: refused.
        guard count != 0xFFFF, cdOffset != 0xFFFF_FFFF, cdSize != 0xFFFF_FFFF, cdOffset + cdSize <= e else { return .failure(.malformed) }
        guard count <= limits.maxEntries else { return .failure(.tooLarge) }
        var entries: [String: Entry] = [:]
        var total = 0
        var p = cdOffset
        for _ in 0..<count {
            guard u32(p) == 0x0201_4B50, let flags = u16(p + 8), let method = u16(p + 10), let crc = u32(p + 16),
                  let compressed = u32(p + 20), let uncompressed = u32(p + 24), let nameLength = u16(p + 28),
                  let extraLength = u16(p + 30), let commentLength = u16(p + 32), let local = u32(p + 42),
                  p + 46 + nameLength <= data.count else { return .failure(.malformed) }
            guard compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF, local != 0xFFFF_FFFF else { return .failure(.malformed) }
            let nameBytes = Array(data[(p + 46)..<(p + 46 + nameLength)])
            let name = String(decoding: nameBytes, as: UTF8.self)
            total += uncompressed
            if total > limits.maxTotalUncompressed { return .failure(.tooLarge) }
            if uncompressed > limits.ratioFloor, uncompressed > max(compressed, 1) * limits.maxRatio {
                return .failure(.suspiciousRatio)
            }
            if isSafe(name), !name.hasSuffix("/") {
                entries[name] = Entry(name: name, method: UInt16(method), flags: UInt16(flags), crc: UInt32(truncatingIfNeeded: crc),
                                      compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: local)
            }
            p += 46 + nameLength + extraLength + commentLength
        }
        return .success(ZipArchive(data: data, entries: entries, limits: limits))
    }

    /// A relative path inside the package: no `..` part, not absolute, no drive letter, no NUL.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.hasPrefix("\\"), !name.contains("\0") else { return false }
        if name.count >= 2, Array(name)[1] == ":" { return false }
        let parts = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return !parts.contains("..")
    }

    /// The entry's bytes, exactly its declared size, CRC checked.
    public func contents(of name: String) -> Result<[UInt8], ZipError> {
        guard let e = entries[name] else { return .failure(.malformed) }
        // Encrypted entries can't be read.
        guard e.flags & 0x1 == 0 else { return .failure(.malformed) }
        let o = e.localHeaderOffset
        guard o >= 0, o + 30 <= data.count, data[o] == 0x50, data[o + 1] == 0x4B, data[o + 2] == 0x03, data[o + 3] == 0x04 else {
            return .failure(.malformed)
        }
        let nameLength = Int(data[o + 26]) | Int(data[o + 27]) << 8
        let extraLength = Int(data[o + 28]) | Int(data[o + 29]) << 8
        let start = o + 30 + nameLength + extraLength
        guard start + e.compressedSize <= data.count else { return .failure(.malformed) }
        let output: [UInt8]
        switch e.method {
        case 0:
            guard e.compressedSize == e.uncompressedSize else { return .failure(.malformed) }
            output = Array(data[start..<(start + e.compressedSize)])
        case 8:
            switch Self.inflate(data, from: start, count: e.compressedSize, expected: e.uncompressedSize) {
            case let .success(bytes): output = bytes
            case let .failure(error): return .failure(error)
            }
        default:
            return .failure(.malformed)
        }
        guard CRC32.checksum(output) == e.crc else { return .failure(.malformed) }
        return .success(output)
    }

    /// Raw DEFLATE → exactly `expected` bytes (a stream that would give more or less is malformed).
    static func inflate(_ data: [UInt8], from start: Int, count: Int, expected: Int) -> Result<[UInt8], ZipError> {
        if expected == 0 { return count <= 2 ? .success([]) : .failure(.malformed) }
        #if canImport(Compression)
        var output = [UInt8](repeating: 0, count: expected + 1)
        let written = data.withUnsafeBufferPointer { src -> Int in
            output.withUnsafeMutableBufferPointer { dst -> Int in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return 0 }
                return compression_decode_buffer(d, expected + 1, s + start, count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { return .failure(.malformed) }
        output.removeLast()
        return .success(output)
        #else
        return .failure(.unsupported)
        #endif
    }
}

/// CRC-32 (IEEE 802.3, as zip uses).
public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
