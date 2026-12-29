import AppKit
import UniformTypeIdentifiers
import EngramCore

/// Native macOS Share Extension accepting URLs, plain text, and images from the macOS Share Sheet,
/// saving directly into Engram's shared library via `EngramEngine`.
@MainActor
public final class ShareViewController: NSViewController {
    private struct SharedImage: Sendable {
        let filename: String
        let mimeType: String
        let data: Data
        let width: Int?
        let height: Int?
    }

    private struct SharedPayload: Sendable {
        var urls: [URL] = []
        var textBlocks: [String] = []
        var images: [SharedImage] = []
    }

    private let titleField = NSTextField()
    private let tagsField = NSTextField()
    private let bodyTextView = NSTextView()
    private let attachmentsLabel = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var sharedImages: [SharedImage] = []
    private var isSaving = false

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 324))
        self.view = root
        self.preferredContentSize = NSSize(width: 420, height: 324)
        configureUI(in: root)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        Task { [weak self] in
            await self?.extractSharedContent()
        }
    }

    // MARK: - UI Setup

    private func configureUI(in root: NSView) {
        let headerLabel = NSTextField(labelWithString: "Save to Engram")
        headerLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.textColor = .labelColor

        let accentBadge = NSView()
        accentBadge.wantsLayer = true
        accentBadge.layer?.backgroundColor = NSColor(srgbRed: 0.784, green: 0.294, blue: 0.192, alpha: 1.0).cgColor
        accentBadge.layer?.cornerRadius = 3
        accentBadge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            accentBadge.widthAnchor.constraint(equalToConstant: 6),
            accentBadge.heightAnchor.constraint(equalToConstant: 16),
        ])

        let headerRow = NSStackView(views: [accentBadge, headerLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        titleField.placeholderString = "Note title"
        titleField.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleField.bezelStyle = .roundedBezel
        titleField.usesSingleLineMode = true

        tagsField.placeholderString = "Tags (comma-separated, e.g. inbox, reading)"
        tagsField.font = NSFont.systemFont(ofSize: 12)
        tagsField.bezelStyle = .roundedBezel
        tagsField.usesSingleLineMode = true

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        bodyTextView.isRichText = false
        bodyTextView.allowsUndo = true
        bodyTextView.font = NSFont.systemFont(ofSize: 12.5)
        bodyTextView.textColor = .labelColor
        bodyTextView.backgroundColor = .textBackgroundColor
        bodyTextView.textContainerInset = NSSize(width: 6, height: 6)
        bodyTextView.isVerticallyResizable = true
        bodyTextView.isHorizontallyResizable = false
        bodyTextView.autoresizingMask = [.width]
        bodyTextView.textContainer?.widthTracksTextView = true
        scrollView.documentView = bodyTextView

        attachmentsLabel.font = NSFont.systemFont(ofSize: 11.5)
        attachmentsLabel.textColor = .secondaryLabelColor
        attachmentsLabel.isHidden = true

        errorLabel.font = NSFont.systemFont(ofSize: 11.5)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 2
        errorLabel.isHidden = true

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded

        saveButton.target = self
        saveButton.action = #selector(saveTapped)
        saveButton.keyEquivalent = "\r"
        saveButton.bezelStyle = .rounded
        saveButton.bezelColor = NSColor(srgbRed: 0.784, green: 0.294, blue: 0.192, alpha: 1.0)

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerRow = NSStackView(views: [progressIndicator, footerSpacer, cancelButton, saveButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8

        let stack = NSStackView(views: [
            headerRow,
            titleField,
            tagsField,
            scrollView,
            attachmentsLabel,
            errorLabel,
            footerRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),

            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            titleField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tagsField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            attachmentsLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    // MARK: - Extraction from NSExtensionContext

    private func extractSharedContent() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem], !items.isEmpty else {
            return
        }

        var payload = SharedPayload()
        var suggestedTitle: String?

        for item in items {
            if suggestedTitle == nil,
               let attributed = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attributed.isEmpty {
                suggestedTitle = attributed
            }

            let providers = item.attachments ?? []
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let img = await Self.loadImage(from: provider, fallbackIndex: payload.images.count + 1) {
                        payload.images.append(img)
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(from: provider) {
                        if url.isFileURL, let img = Self.imageFromFileURL(url) {
                            payload.images.append(img)
                        } else {
                            payload.urls.append(url)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await Self.loadText(from: provider) {
                        payload.textBlocks.append(text)
                    }
                }
            }

            if payload.textBlocks.isEmpty,
               let contentText = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !contentText.isEmpty {
                payload.textBlocks.append(contentText)
            }
        }

        self.sharedImages = payload.images
        populatePreview(payload: payload, suggestedTitle: suggestedTitle)
    }

    private func populatePreview(payload: SharedPayload, suggestedTitle: String?) {
        var title = suggestedTitle ?? ""
        var sections: [String] = []

        if !payload.urls.isEmpty {
            if title.isEmpty, let first = payload.urls.first {
                title = first.host ?? first.lastPathComponent
            }
            let linkLines = payload.urls.map { url -> String in
                let label = url.host ?? url.absoluteString
                return "[\(label)](\(url.absoluteString))"
            }
            sections.append(linkLines.joined(separator: "\n"))
        }

        if !payload.textBlocks.isEmpty {
            let joinedText = payload.textBlocks.joined(separator: "\n\n")
            if title.isEmpty {
                let firstLine = joinedText
                    .components(separatedBy: .newlines)
                    .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                let stripped = firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                title = String(stripped.prefix(80))
            }
            sections.append(joinedText)
        }

        if !payload.images.isEmpty {
            if title.isEmpty {
                let stem = (payload.images[0].filename as NSString).deletingPathExtension
                title = stem.isEmpty ? "Shared Image" : stem
            }
            let count = payload.images.count
            attachmentsLabel.stringValue = count == 1
                ? "1 image attached (\(payload.images[0].filename))"
                : "\(count) images attached"
            attachmentsLabel.isHidden = false
        }

        titleField.stringValue = title
        bodyTextView.string = sections.joined(separator: "\n\n")
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        extensionContext?.cancelRequest(withError: error)
    }

    @objc private func saveTapped() {
        guard !isSaving else { return }
        isSaving = true
        saveButton.isEnabled = false
        cancelButton.isEnabled = false
        errorLabel.isHidden = true
        progressIndicator.startAnimation(nil)

        let rawTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBody = bodyTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTags = tagsField.stringValue
        let imagesToSave = sharedImages

        Task { [weak self] in
            do {
                try await Self.persistNote(
                    title: rawTitle,
                    body: rawBody,
                    tagsText: rawTags,
                    images: imagesToSave
                )
                self?.finishSuccessfully()
            } catch {
                self?.showSaveError(error.localizedDescription)
            }
        }
    }

    private func finishSuccessfully() {
        progressIndicator.stopAnimation(nil)
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func showSaveError(_ message: String) {
        isSaving = false
        progressIndicator.stopAnimation(nil)
        saveButton.isEnabled = true
        cancelButton.isEnabled = true
        errorLabel.stringValue = "Could not save note: \(message)"
        errorLabel.isHidden = false
    }

    // MARK: - Persistence

    private nonisolated static func persistNote(
        title: String,
        body: String,
        tagsText: String,
        images: [SharedImage]
    ) async throws {
        let engine = try EngramEngine(
            dataDirectory: EngramEngine.defaultDataDirectory(),
            origin: "share-extension"
        )

        var parts: [String] = []
        if !title.isEmpty && !body.hasPrefix("# ") {
            parts.append("# \(title)")
        }
        if !body.isEmpty {
            parts.append(body)
        }

        var usedNames = Set<String>()
        var preparedImages: [(image: SharedImage, safeName: String)] = []
        for img in images {
            let safeName = BlobStore.sanitizeFilename(img.filename, existingNames: usedNames)
            usedNames.insert(safeName)
            preparedImages.append((img, safeName))
            parts.append("![\(safeName)](\(safeName))")
        }

        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")) }
            .filter { !$0.isEmpty }
        if !tags.isEmpty {
            let tagLine = tags
                .map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }
                .joined(separator: " ")
            parts.append(tagLine)
        }

        let finalBody = parts.joined(separator: "\n\n")
        let note = try await engine.writer.createNote(body: finalBody)

        for entry in preparedImages {
            let (hash, size) = try engine.blobStore.store(entry.image.data)
            _ = try await engine.writer.registerAttachment(
                noteID: note.id,
                blobHash: hash,
                filename: entry.safeName,
                mimeType: entry.image.mimeType,
                size: size,
                width: entry.image.width,
                height: entry.image.height
            )
        }
    }

    // MARK: - Sendable Item Loaders

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let str = String(data: data, encoding: .utf8),
                          let url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    continuation.resume(returning: url)
                } else if let str = item as? String,
                          let url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider, fallbackIndex: Int) async -> SharedImage? {
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let url = item as? URL, let img = imageFromFileURL(url) {
                    continuation.resume(returning: img)
                    return
                }
                if let data = item as? Data {
                    let dims = imageDimensions(from: data)
                    let name = suggestedName.map { "\($0).png" } ?? "shared-image-\(fallbackIndex).png"
                    continuation.resume(returning: SharedImage(
                        filename: name,
                        mimeType: BlobStore.mimeType(forFilename: name),
                        data: data,
                        width: dims?.width,
                        height: dims?.height
                    ))
                    return
                }
                if let nsImage = item as? NSImage,
                   let tiff = nsImage.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    let name = suggestedName.map { "\($0).png" } ?? "shared-image-\(fallbackIndex).png"
                    continuation.resume(returning: SharedImage(
                        filename: name,
                        mimeType: "image/png",
                        data: png,
                        width: rep.pixelsWide,
                        height: rep.pixelsHigh
                    ))
                    return
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private nonisolated static func imageFromFileURL(_ url: URL) -> SharedImage? {
        let kind = AttachmentKind.from(filename: url.lastPathComponent)
        guard kind == .image || kind == .gif,
              let data = try? Data(contentsOf: url),
              !data.isEmpty else {
            return nil
        }
        let dims = imageDimensions(from: data)
        return SharedImage(
            filename: url.lastPathComponent,
            mimeType: BlobStore.mimeType(forFilename: url.lastPathComponent),
            data: data,
            width: dims?.width,
            height: dims?.height
        )
    }

    private nonisolated static func imageDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return nil
        }
        return (rep.pixelsWide, rep.pixelsHigh)
    }
}
