import Foundation
import Vision
import PDFKit
import ImageIO
import CoreGraphics
import EngramCore

/// Background native Apple OCR & PDF text indexer built on Apple Vision (`VNRecognizeTextRequest`),
/// `ImageIO`, and `PDFKit`. Runs identically on macOS, iPadOS, and iOS.
public actor AttachmentIndexer {
    public static let engineVersion = "apple-vision-v1"

    private let engine: EngramEngine
    private let blobStore: BlobStore
    private var workerTask: Task<Void, Never>?

    public init(engine: EngramEngine, blobStore: BlobStore) {
        self.engine = engine
        self.blobStore = blobStore
    }

    public func startBackgroundIndexing() {
        guard workerTask == nil else { return }
        workerTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let processed = await self.processNextBatch()
                try? await Task.sleep(for: .seconds(processed > 0 ? 1 : 8))
            }
        }
    }

    public func stop() {
        workerTask?.cancel()
        workerTask = nil
    }

    /// Runs a single pass over pending unlocked image/PDF attachments; returns number processed.
    @discardableResult
    public func processNextBatch() async -> Int {
        guard let pending = try? await engine.reader.pendingIndexableBlobs(engineVersion: Self.engineVersion, limit: 10),
              !pending.isEmpty else {
            return 0
        }

        var count = 0
        for item in pending {
            guard blobStore.exists(hash: item.blobHash) else { continue }
            let url = blobStore.url(forHash: item.blobHash)
            do {
                let (text, boxes) = try Self.extractTextAndBoxes(from: url, kind: item.kind)
                try await engine.writer.upsertBlobOCRText(
                    blobHash: item.blobHash,
                    engineVersion: Self.engineVersion,
                    extractedText: text,
                    boxes: boxes
                )
                count += 1
            } catch {
                try? await engine.writer.recordIndexFailure(
                    blobHash: item.blobHash,
                    kind: item.kind.rawValue,
                    error: error.localizedDescription
                )
            }
        }
        return count
    }

    /// Synchronous Vision / PDFKit extraction (also directly callable in unit tests).
    public static func extractTextAndBoxes(from fileURL: URL, kind: AttachmentKind) throws -> (String, [OCRWordBox]) {
        switch kind {
        case .image, .gif:
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return ("", [])
            }
            return try recognizeText(in: cgImage)

        case .pdf:
            guard let doc = PDFDocument(url: fileURL) else { return ("", []) }
            var allText: [String] = []
            var allBoxes: [OCRWordBox] = []
            let maxPages = min(doc.pageCount, 30)

            for pageIdx in 0..<maxPages {
                guard let page = doc.page(at: pageIdx) else { continue }
                let embedded = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !embedded.isEmpty {
                    allText.append(embedded)
                } else {
                    // Scanned PDF page -> rasterize and run Apple Vision OCR
                    let bounds = page.bounds(for: .mediaBox)
                    let scale: CGFloat = 2.0
                    let targetSize = CGSize(width: min(bounds.width * scale, 2400), height: min(bounds.height * scale, 3200))
                    let rendered = page.thumbnail(of: targetSize, for: .mediaBox)
                    #if os(macOS)
                    let cgImage = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    #else
                    let cgImage = rendered.cgImage
                    #endif
                    if let cgImage {
                        let (pageText, pageBoxes) = try recognizeText(in: cgImage)
                        if !pageText.isEmpty { allText.append(pageText) }
                        if pageIdx == 0 { allBoxes = pageBoxes }
                    }
                }
            }
            return (String(allText.joined(separator: "\n\n").prefix(1_000_000)), allBoxes)

        default:
            return ("", [])
        }
    }

    public static func recognizeText(in cgImage: CGImage) throws -> (String, [OCRWordBox]) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observations = request.results else { return ("", []) }
        var lines: [String] = []
        var boxes: [OCRWordBox] = []

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first, candidate.confidence >= 0.35 else { continue }
            lines.append(candidate.string)
            // Vision uses bottom-left origin; flip Y to top-left 0...1 coordinates
            let bb = obs.boundingBox
            boxes.append(OCRWordBox(
                text: candidate.string,
                x: bb.origin.x,
                y: 1.0 - bb.origin.y - bb.size.height,
                width: bb.size.width,
                height: bb.size.height
            ))
        }
        return (lines.joined(separator: "\n"), boxes)
    }
}
