import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct OCRWordBox: Codable, Sendable, Equatable {
    public var text: String
    /// Normalized 0...1 coordinates in top-left image space.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Content-addressed SHA-256 blob store (`<dataDir>/blobs/<2hex>/<sha256>`).
/// Immutable once written; safe for deduplication across notes, encryption sealing, and sync.
public final class BlobStore: Sendable {
    public let blobsDirectory: URL

    public init(dataDirectory: URL) throws {
        self.blobsDirectory = dataDirectory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func url(forHash hash: String) -> URL {
        let clean = hash.lowercased()
        let prefix = String(clean.prefix(2))
        return blobsDirectory
            .appendingPathComponent(prefix, isDirectory: true)
            .appendingPathComponent(clean, isDirectory: false)
    }

    public func exists(hash: String) -> Bool {
        FileManager.default.fileExists(atPath: url(forHash: hash).path)
    }

    /// Writes `data` atomically under its SHA-256 digest and returns `(hash, size)`.
    @discardableResult
    public func store(_ data: Data) throws -> (hash: String, size: Int64) {
        let hash = Self.sha256Hex(data)
        let dest = url(forHash: hash)
        let parent = dest.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try data.write(to: dest, options: [.atomic])
        }
        return (hash, Int64(data.count))
    }

    public func read(hash: String) throws -> Data {
        let fileURL = url(forHash: hash)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw EngramError.attachmentNotFound(hash)
        }
        return try Data(contentsOf: fileURL)
    }

    public func delete(hash: String) throws {
        let fileURL = url(forHash: hash)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    /// Removes blob files not present in `referencedHashes`.
    @discardableResult
    public func collectOrphans(keeping referencedHashes: Set<String>) throws -> Int {
        let fm = FileManager.default
        guard let prefixes = try? fm.contentsOfDirectory(at: blobsDirectory, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for dir in prefixes {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files {
                let hash = file.lastPathComponent.lowercased()
                if !referencedHashes.contains(hash) {
                    try? fm.removeItem(at: file)
                    removed += 1
                }
            }
        }
        return removed
    }

    /// Generates a safe, path-traversal-proof filename unique within a note's existing filenames.
    public static func sanitizeFilename(_ raw: String, existingNames: Set<String> = []) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        var base = (normalized as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (base.isEmpty || base == "." || base == ".." || base.contains("..")) ? "attachment.bin" : base
        if !existingNames.contains(safe) { return safe }

        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            if !existingNames.contains(candidate) { return candidate }
            n += 1
        }
    }

    public static func mimeType(forFilename filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "m4a": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "aac": return "audio/aac"
        case "ogg": return "audio/ogg"
        case "flac": return "audio/flac"
        case "caf": return "audio/x-caf"
        case "engramsketch": return "application/vnd.engram.sketch"
        case "txt": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "html", "htm": return "text/html"
        case "json": return "application/json"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }
}
