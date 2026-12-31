import Foundation
#if canImport(Compression)
import Compression
#else
import CZlib
#endif

/// Pure-Swift ZIP archive reader & writer built on Apple's `Compression` framework
/// (zero shelling out, zero external dependencies, strict path-traversal guards).
public enum ZipArchive {
    public struct Entry: Sendable {
        public var path: String
        public var data: Data
        public var storeUncompressed: Bool

        public init(path: String, data: Data, storeUncompressed: Bool = false) {
            self.path = path
            self.data = data
            self.storeUncompressed = storeUncompressed
        }
    }

    /// Writes entries into a standard PKZIP archive.
    public static func create(entries: [Entry]) -> Data {
        var out = Data()
        var centralDir = Data()
        var entryCount: UInt16 = 0

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let uncompressedSize = UInt32(entry.data.count)

            let method: UInt16
            let payload: Data
            if entry.storeUncompressed || entry.data.count < 64 {
                method = 0 // STORED
                payload = entry.data
            } else if let deflated = rawDeflate(entry.data), deflated.count < entry.data.count {
                method = 8 // DEFLATE
                payload = deflated
            } else {
                method = 0
                payload = entry.data
            }

            let compressedSize = UInt32(payload.count)
            let localHeaderOffset = UInt32(out.count)

            // Local file header (signature 0x04034b50)
            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20))             // version needed
            out.appendLE(UInt16(0x0800))         // UTF-8 flag
            out.appendLE(method)
            out.appendLE(UInt16(0))              // mod time
            out.appendLE(UInt16(0))              // mod date
            out.appendLE(crc)
            out.appendLE(compressedSize)
            out.appendLE(uncompressedSize)
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))              // extra len
            out.append(nameData)
            out.append(payload)

            // Central directory header (signature 0x02014b50)
            centralDir.appendLE(UInt32(0x02014b50))
            centralDir.appendLE(UInt16(20))      // version made by
            centralDir.appendLE(UInt16(20))      // version needed
            centralDir.appendLE(UInt16(0x0800))  // UTF-8 flag
            centralDir.appendLE(method)
            centralDir.appendLE(UInt16(0))
            centralDir.appendLE(UInt16(0))
            centralDir.appendLE(crc)
            centralDir.appendLE(compressedSize)
            centralDir.appendLE(uncompressedSize)
            centralDir.appendLE(UInt16(nameData.count))
            centralDir.appendLE(UInt16(0))       // extra len
            centralDir.appendLE(UInt16(0))       // comment len
            centralDir.appendLE(UInt16(0))       // disk start
            centralDir.appendLE(UInt16(0))       // internal attrs
            centralDir.appendLE(UInt32(0))       // external attrs
            centralDir.appendLE(localHeaderOffset)
            centralDir.append(nameData)

            entryCount &+= 1
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        out.append(centralDir)

        // End of central directory record (signature 0x06054b50)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(entryCount)
        out.appendLE(entryCount)
        out.appendLE(cdSize)
        out.appendLE(cdOffset)
        out.appendLE(UInt16(0))

        return out
    }

    /// Lists entry paths from the central directory without inflating entry payloads.
    public static func listEntryPaths(data: Data, maxEntries: Int = 25_000) throws -> [String] {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 22 else { throw EngramError.unsupportedFormat("Invalid ZIP archive") }

        var eocd = -1
        let searchStart = max(0, n - 65_557)
        for i in stride(from: n - 22, through: searchStart, by: -1) {
            if bytes.readLE32(at: i) == 0x06054b50 {
                eocd = i
                break
            }
        }
        guard eocd >= 0 else { throw EngramError.unsupportedFormat("ZIP EOCD not found") }

        let totalEntries = Int(bytes.readLE16(at: eocd + 10))
        guard totalEntries <= maxEntries else {
            throw EngramError.unsupportedFormat("ZIP archive exceeds maximum entry limit (\(maxEntries))")
        }
        var offset = Int(bytes.readLE32(at: eocd + 16))
        var paths: [String] = []
        paths.reserveCapacity(totalEntries)

        for _ in 0..<totalEntries {
            guard offset + 46 <= n, bytes.readLE32(at: offset) == 0x02014b50 else { break }
            let nameLen = Int(bytes.readLE16(at: offset + 28))
            let extraLen = Int(bytes.readLE16(at: offset + 30))
            let commentLen = Int(bytes.readLE16(at: offset + 32))
            guard offset + 46 + nameLen <= n else { break }
            let path = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLen)], as: UTF8.self)
            offset += 46 + nameLen + extraLen + commentLen
            if path.hasSuffix("/") || path.hasPrefix("/") || path.contains("..") || path.contains("\\") {
                continue
            }
            paths.append(path)
        }
        return paths
    }

    /// Reads entries from a standard PKZIP archive, rejecting path-traversal entries and bounding decompression sizes.
    public static func read(
        data: Data,
        maxEntries: Int = 25_000,
        maxEntryBytes: Int = 100 * 1024 * 1024,
        maxTotalBytes: Int = 512 * 1024 * 1024,
        pathFilter: ((String) -> Bool)? = nil
    ) throws -> [Entry] {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 22 else { throw EngramError.unsupportedFormat("Invalid ZIP archive") }

        // Locate End of Central Directory (EOCD)
        var eocd = -1
        let searchStart = max(0, n - 65_557)
        for i in stride(from: n - 22, through: searchStart, by: -1) {
            if bytes.readLE32(at: i) == 0x06054b50 {
                eocd = i
                break
            }
        }
        guard eocd >= 0 else { throw EngramError.unsupportedFormat("ZIP EOCD not found") }

        let totalEntries = Int(bytes.readLE16(at: eocd + 10))
        guard totalEntries <= maxEntries else {
            throw EngramError.unsupportedFormat("ZIP archive exceeds maximum entry limit (\(maxEntries))")
        }
        var offset = Int(bytes.readLE32(at: eocd + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(min(totalEntries, 1024))
        var totalDecodedBytes = 0

        for _ in 0..<totalEntries {
            guard offset + 46 <= n, bytes.readLE32(at: offset) == 0x02014b50 else { break }
            let method = bytes.readLE16(at: offset + 10)
            let compSize = Int(bytes.readLE32(at: offset + 20))
            let uncompSize = Int(bytes.readLE32(at: offset + 24))
            let nameLen = Int(bytes.readLE16(at: offset + 28))
            let extraLen = Int(bytes.readLE16(at: offset + 30))
            let commentLen = Int(bytes.readLE16(at: offset + 32))
            let localOffset = Int(bytes.readLE32(at: offset + 42))

            guard offset + 46 + nameLen <= n else { break }
            let path = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLen)], as: UTF8.self)
            offset += 46 + nameLen + extraLen + commentLen

            // Security guard: skip directory markers & reject path traversal
            if path.hasSuffix("/") || path.hasPrefix("/") || path.contains("..") || path.contains("\\") {
                continue
            }
            if let pathFilter, !pathFilter(path) {
                continue
            }

            let remainingBudget = maxTotalBytes - totalDecodedBytes
            let effectiveLimit = min(maxEntryBytes, remainingBudget)
            guard effectiveLimit >= 0, uncompSize <= effectiveLimit else {
                throw EngramError.unsupportedFormat("ZIP archive exceeds decompression size limit.")
            }

            guard localOffset + 30 <= n, bytes.readLE32(at: localOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(bytes.readLE16(at: localOffset + 26))
            let localExtraLen = Int(bytes.readLE16(at: localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= n else { continue }

            let rawSlice = Data(bytes[dataStart..<(dataStart + compSize)])
            let payload: Data
            if method == 0 {
                guard rawSlice.count <= effectiveLimit else {
                    throw EngramError.unsupportedFormat("ZIP archive exceeds decompression size limit.")
                }
                payload = rawSlice
            } else if method == 8 {
                guard let inflated = rawInflate(
                    rawSlice,
                    expectedSize: min(max(uncompSize, compSize * 4), effectiveLimit),
                    maxSize: effectiveLimit
                ) else {
                    throw EngramError.unsupportedFormat("Failed to inflate ZIP entry \(path) or entry exceeded size limit.")
                }
                payload = inflated
            } else {
                continue
            }
            totalDecodedBytes += payload.count
            guard totalDecodedBytes <= maxTotalBytes else {
                throw EngramError.unsupportedFormat("ZIP archive exceeds total decompression limit.")
            }
            entries.append(Entry(path: path, data: payload))
        }
        return entries
    }

    private static func rawDeflate(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        #if canImport(Compression)
        let dstCapacity = max(input.count + 64, 1024)
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dstBuffer.deallocate() }
        let written = input.withUnsafeBytes { srcPtr -> Int in
            guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(dstBuffer, dstCapacity, base, input.count, nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else { return nil }
        return Data(bytes: dstBuffer, count: written)
        #else
        var stream = z_stream()
        guard engram_deflate_init_raw(&stream) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let dstCapacity = max(input.count + 64, 1024)
        var out = Data(count: dstCapacity)
        let rc: Int32 = input.withUnsafeBytes { srcPtr in
            out.withUnsafeMutableBytes { dstPtr in
                stream.next_in = UnsafeMutablePointer(mutating: srcPtr.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = dstPtr.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(dstCapacity)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard rc == Z_STREAM_END else { return nil }
        out.count = Int(stream.total_out)
        return out
        #endif
    }

    private static func rawInflate(_ input: Data, expectedSize: Int, maxSize: Int) -> Data? {
        guard !input.isEmpty else { return Data() }
        guard maxSize > 0 else { return nil }
        #if canImport(Compression)
        let capLimit = maxSize + 1
        var dstCapacity = min(max(expectedSize + 64, 4096), capLimit)
        for _ in 0..<6 {
            let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
            let written = input.withUnsafeBytes { srcPtr -> Int in
                guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBuffer, dstCapacity, base, input.count, nil, COMPRESSION_ZLIB)
            }
            if written > 0 && written < dstCapacity {
                guard written <= maxSize else {
                    dstBuffer.deallocate()
                    return nil
                }
                let result = Data(bytes: dstBuffer, count: written)
                dstBuffer.deallocate()
                return result
            }
            dstBuffer.deallocate()
            if dstCapacity >= capLimit {
                return nil
            }
            dstCapacity = min(dstCapacity * 4, capLimit)
        }
        return nil
        #else
        var stream = z_stream()
        guard engram_inflate_init_raw(&stream) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(max(expectedSize, input.count * 2), maxSize))
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { srcPtr in
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                let rc: Int32 = chunk.withUnsafeMutableBytes { dstPtr in
                    stream.next_out = dstPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxSize { return false }
                    output.append(contentsOf: chunk[0..<produced])
                }
                if rc == Z_STREAM_END { return true }
                if rc != Z_OK { return false }
            }
        }
        return ok ? output : nil
        #endif
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

private extension Array where Element == UInt8 {
    func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readLE32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
