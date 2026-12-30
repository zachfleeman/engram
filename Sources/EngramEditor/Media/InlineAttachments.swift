#if os(macOS)
import AppKit
import QuickLookUI
#else
import UIKit
import QuickLook
#endif
import SwiftUI
import PDFKit
import AVKit
import LinkPresentation
import EngramCore

/// Inline interactive attachment views & Quick Look support for `EngramEditor`.
public enum InlineAttachmentPayload: Sendable {
    case image(url: URL, filename: String, caption: String? = nil, preferredWidth: CGFloat?, ocrHighlightBoxes: [OCRWordBox])
    case pdf(url: URL, filename: String)
    case video(url: URL, filename: String)
    case audio(url: URL, filename: String, transcript: String?)
    case sketch(url: URL, filename: String, document: SketchDocument)
    case embed(title: String, targetHeading: String?, previewMarkdown: String)
    case file(url: URL, filename: String, size: Int64)
    case table(model: TableOperations.TableModel, sourceRange: NSRange)
    case linkPreview(url: URL)
    case mathBlock(source: String)
    case mermaidBlock(source: String)
}

/// Custom `NSTextAttachment` carrying a stable `blockID` so TextKit 2 preserves embedded view identity
/// (table focus, video playback, resize drags) across document reparses.
public final class EngramBlockAttachment: NSTextAttachment {
    public let blockID: String
    public var payload: InlineAttachmentPayload
    public var theme: EngramTheme
    public var onCommitWidth: (@MainActor @Sendable (Int) -> Void)?
    public var onCommitTableMarkdown: (@MainActor @Sendable (String, NSRange) -> Void)?
    public var onQuickLook: (@MainActor @Sendable (URL) -> Void)?
    public var onRemoveAttachment: (@MainActor @Sendable () -> Void)?
    public var onOpenEmbed: (@MainActor @Sendable (String, String?) -> Void)?
    public var onCommitSketchUpdate: (@MainActor @Sendable (String, SketchDocument) -> Void)?
    internal var isAudioTranscriptExpanded: Bool = false

    public init(blockID: String, payload: InlineAttachmentPayload, theme: EngramTheme) {
        self.blockID = blockID
        self.payload = payload
        self.theme = theme
        super.init(data: nil, ofType: "com.zfleeman.engram.block")
        self.allowsTextAttachmentView = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func image(
        for bounds: CGRect,
        attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> PlatformImage? {
        nil
    }

    #if os(macOS)
    public override func image(
        forBounds imageBounds: CGRect,
        textContainer: NSTextContainer?,
        characterIndex charIndex: Int
    ) -> NSImage? {
        nil
    }
    #endif

    public override func viewProvider(
        for parentView: PlatformView?,
        location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> NSTextAttachmentViewProvider? {
        guard let textLayoutManager = textContainer?.textLayoutManager else { return nil }
        return EngramAttachmentViewProvider(
            textAttachment: self,
            parentView: parentView,
            textLayoutManager: textLayoutManager,
            location: location
        )
    }

    public static func registerViewProvider() {
        NSTextAttachment.registerViewProviderClass(EngramAttachmentViewProvider.self, forFileType: "com.zfleeman.engram.block")
        NSTextAttachment.registerViewProviderClass(EngramAttachmentViewProvider.self, forFileType: "public.data")
    }
}

#if os(iOS)
private final class HostingControllerRetainer: @unchecked Sendable {
    var controller: AnyObject?
}
#endif

/// Thread-safe bridge coordinating dynamic TextKit 2 attachment heights and layout invalidation
/// across SwiftUI hosted views (audio transcript expand/collapse, multi-line wrapped tables, PDF collapse).
private final class AttachmentLayoutCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    weak var textLayoutManager: NSTextLayoutManager?
    weak var hostedView: PlatformView?
    weak var blockAttachment: EngramBlockAttachment?
    let location: any NSTextLocation

    private var audioTranscriptExpanded: Bool
    private var audioCachedWidth: CGFloat = 0
    private var audioCachedExpanded: Bool = false
    private var audioMeasuredHeight: CGFloat? = nil

    private var tableCachedWidth: CGFloat = 0
    private var tableCachedModel: TableOperations.TableModel? = nil
    private var tableCachedThemeID: String = ""
    private var tableMeasuredHeight: CGFloat? = nil

    private var pdfCollapsed: Bool = false

    init(
        textLayoutManager: NSTextLayoutManager?,
        blockAttachment: EngramBlockAttachment?,
        location: any NSTextLocation
    ) {
        self.textLayoutManager = textLayoutManager
        self.blockAttachment = blockAttachment
        self.location = location
        self.audioTranscriptExpanded = blockAttachment?.isAudioTranscriptExpanded ?? false
    }

    var isAudioExpanded: Bool {
        lock.withLock { audioTranscriptExpanded }
    }

    func setAudioExpanded(_ expanded: Bool) -> Bool {
        let changed: Bool = lock.withLock {
            let diff = audioTranscriptExpanded != expanded
            audioTranscriptExpanded = expanded
            if diff {
                audioMeasuredHeight = nil
            }
            return diff
        }
        blockAttachment?.isAudioTranscriptExpanded = expanded
        return changed
    }

    func readAudioHeight(width: CGFloat, expanded: Bool) -> CGFloat? {
        lock.withLock {
            guard let h = audioMeasuredHeight,
                  abs(audioCachedWidth - width) < 1.0,
                  audioCachedExpanded == expanded else {
                return nil
            }
            return h
        }
    }

    func storeAudioHeight(_ height: CGFloat, width: CGFloat, expanded: Bool) {
        lock.withLock {
            audioMeasuredHeight = height
            audioCachedWidth = width
            audioCachedExpanded = expanded
        }
    }

    func updateLiveAudioSize(_ size: CGSize) -> Bool {
        lock.withLock {
            let heightChanged = audioMeasuredHeight == nil
                || abs((audioMeasuredHeight ?? 0) - size.height) >= 1.5
                || audioCachedExpanded != audioTranscriptExpanded
            if heightChanged {
                audioMeasuredHeight = size.height
                if audioCachedWidth <= 0 {
                    audioCachedWidth = size.width
                }
                audioCachedExpanded = audioTranscriptExpanded
            }
            return heightChanged
        }
    }

    func readTableHeight(width: CGFloat, model: TableOperations.TableModel, themeID: String) -> CGFloat? {
        lock.withLock {
            guard let h = tableMeasuredHeight,
                  abs(tableCachedWidth - width) < 1.0,
                  tableCachedModel == model,
                  tableCachedThemeID == themeID else {
                return nil
            }
            return h
        }
    }

    func storeTableHeight(_ height: CGFloat, width: CGFloat, model: TableOperations.TableModel, themeID: String) {
        lock.withLock {
            tableMeasuredHeight = height
            tableCachedWidth = width
            tableCachedModel = model
            tableCachedThemeID = themeID
        }
    }

    func updateLiveTableSize(_ size: CGSize, model: TableOperations.TableModel, themeID: String) -> Bool {
        lock.withLock {
            let heightChanged = tableMeasuredHeight == nil
                || abs((tableMeasuredHeight ?? 0) - size.height) >= 1.5
            if heightChanged {
                tableMeasuredHeight = size.height
                if tableCachedWidth <= 0 {
                    tableCachedWidth = size.width
                }
                tableCachedModel = model
                tableCachedThemeID = themeID
            }
            return heightChanged
        }
    }

    var isPDFCollapsed: Bool {
        lock.withLock { pdfCollapsed }
    }

    func setPDFCollapsed(_ collapsed: Bool) -> Bool {
        lock.withLock {
            let diff = pdfCollapsed != collapsed
            pdfCollapsed = collapsed
            return diff
        }
    }

    @MainActor
    func invalidateLayout() {
        guard let tlm = textLayoutManager,
              let tcm = tlm.textContentManager else { return }
        let startLoc = location
        let endLoc = tcm.location(startLoc, offsetBy: 1) ?? startLoc
        if let range = NSTextRange(location: startLoc, end: endLoc) {
            tlm.invalidateLayout(for: range)
        } else {
            tlm.invalidateLayout(for: tcm.documentRange)
        }
        #if os(macOS)
        hostedView?.superview?.needsLayout = true
        #else
        hostedView?.superview?.setNeedsLayout()
        #endif
    }

    @MainActor
    static func measureHostedHeight<V: View>(_ content: V, width: CGFloat, theme: EngramTheme) -> CGFloat {
        let wrapped = AnyView(
            content
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color(engramHex: theme.palette.text))
                .environment(\.colorScheme, theme.isDark ? .dark : .light)
        )
        #if os(iOS)
        let hc = UIHostingController(rootView: wrapped)
        hc.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        let size = hc.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return size.height
        #else
        let hv = NSHostingView(rootView: wrapped)
        hv.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        hv.translatesAutoresizingMaskIntoConstraints = false
        let widthConstraint = hv.widthAnchor.constraint(equalToConstant: width)
        widthConstraint.isActive = true
        hv.layoutSubtreeIfNeeded()
        let size = hv.fittingSize
        widthConstraint.isActive = false
        return size.height
        #endif
    }
}

public final class EngramAttachmentViewProvider: NSTextAttachmentViewProvider {
    #if os(iOS)
    private let hostingRetainer = HostingControllerRetainer()
    #endif
    private let layoutCoordinator: AttachmentLayoutCoordinator

    public override init(
        textAttachment: NSTextAttachment,
        parentView: PlatformView?,
        textLayoutManager: NSTextLayoutManager?,
        location: any NSTextLocation
    ) {
        self.layoutCoordinator = AttachmentLayoutCoordinator(
            textLayoutManager: textLayoutManager,
            blockAttachment: textAttachment as? EngramBlockAttachment,
            location: location
        )
        super.init(
            textAttachment: textAttachment,
            parentView: parentView,
            textLayoutManager: textLayoutManager,
            location: location
        )
        self.tracksTextAttachmentViewBounds = true
    }
    public override func loadView() {
        guard let block = textAttachment as? EngramBlockAttachment else {
            self.view = MainActor.assumeIsolated { PlatformView() }
            return
        }
        let payload = block.payload
        let theme = block.theme
        let onCommitWidth = block.onCommitWidth
        let onQuickLook = block.onQuickLook
        let onRemove = block.onRemoveAttachment
        let onCommitTable = block.onCommitTableMarkdown
        let onOpenEmbed = block.onOpenEmbed
        let onCommitSketchUpdate = block.onCommitSketchUpdate
        let coordinator = self.layoutCoordinator
        #if os(iOS)
        let hostingRetainer = self.hostingRetainer
        #endif

        self.view = MainActor.assumeIsolated {
            @MainActor
            func host<V: View>(_ content: V) -> PlatformView {
                let wrapped = AnyView(
                    content
                        .foregroundStyle(Color(engramHex: theme.palette.text))
                        .environment(\.colorScheme, theme.isDark ? .dark : .light)
                )
                #if os(macOS)
                let hv = NSHostingView(rootView: wrapped)
                hv.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
                hv.wantsLayer = true
                hv.layer?.backgroundColor = NSColor.clear.cgColor
                coordinator.hostedView = hv
                return hv
                #else
                let hc = UIHostingController(rootView: wrapped)
                hc.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
                hc.view.backgroundColor = .clear
                hostingRetainer.controller = hc
                coordinator.hostedView = hc.view
                return hc.view
                #endif
            }

            switch payload {
            case let .image(url, filename, caption, preferredWidth, boxes):
                #if os(macOS)
                let iv = ResizableInlineImageView(
                    url: url,
                    filename: filename,
                    caption: caption,
                    initialWidth: preferredWidth,
                    ocrHighlightBoxes: boxes,
                    theme: theme,
                    onCommitWidth: onCommitWidth,
                    onQuickLook: onQuickLook,
                    onRemove: onRemove
                )
                coordinator.hostedView = iv
                return iv
                #else
                return host(InlineIOSImageCardView(
                    url: url,
                    filename: filename,
                    caption: caption,
                    ocrHighlightBoxes: boxes,
                    theme: theme,
                    onRemove: onRemove
                ))
                #endif

            case let .pdf(url, filename):
                return host(InlinePDFCardView(
                    url: url,
                    filename: filename,
                    theme: theme,
                    onQuickLook: {
                        if let onQuickLook {
                            onQuickLook(url)
                        } else {
                            #if os(iOS)
                            EngramIOSQuickLookCoordinator.shared.preview(url: url)
                            #else
                            EngramQuickLookCoordinator.shared.preview(url: url)
                            #endif
                        }
                    },
                    onRemove: onRemove,
                    onTogglePreview: { isExpanded in
                        if coordinator.setPDFCollapsed(!isExpanded) {
                            coordinator.invalidateLayout()
                        }
                    }
                ))

            case let .video(url, filename):
                return host(InlineVideoCardView(url: url, filename: filename, theme: theme))

            case let .audio(url, filename, transcript):
                return host(
                    InlineAudioCardView(
                        url: url,
                        filename: filename,
                        transcript: transcript,
                        theme: theme,
                        initialShowTranscript: coordinator.isAudioExpanded,
                        onToggleTranscript: { expanded in
                            if coordinator.setAudioExpanded(expanded) {
                                coordinator.invalidateLayout()
                            }
                        }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { proxy in
                        proxy.size
                    } action: { newSize in
                        guard newSize.width.isFinite, newSize.height.isFinite,
                              newSize.width > 20, newSize.height > 20, newSize.height < 10_000 else { return }
                        if coordinator.updateLiveAudioSize(newSize) {
                            Task { @MainActor in
                                coordinator.invalidateLayout()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                )

            case let .sketch(_, filename, document):
                return host(InlineSketchCardView(
                    document: document,
                    previewPNGData: nil,
                    theme: theme,
                    onUpdate: { updatedDoc, _ in
                        onCommitSketchUpdate?(filename, updatedDoc)
                    }
                ))

            case let .embed(title, targetHeading, previewMarkdown):
                return host(InlineEmbedCardView(
                    title: title,
                    targetHeading: targetHeading,
                    previewMarkdown: previewMarkdown,
                    theme: theme,
                    onOpen: {
                        onOpenEmbed?(title, targetHeading)
                    }
                ))

            case let .file(url, filename, size):
                return host(InlineFileCardView(
                    url: url,
                    filename: filename,
                    size: size,
                    theme: theme,
                    onQuickLook: {
                        if let onQuickLook {
                            onQuickLook(url)
                        } else {
                            #if os(iOS)
                            EngramIOSQuickLookCoordinator.shared.preview(url: url)
                            #else
                            EngramQuickLookCoordinator.shared.preview(url: url)
                            #endif
                        }
                    },
                    onRemove: onRemove
                ))

            case let .table(model, range):
                return host(
                    InlineGridTableView(
                        initialModel: model,
                        theme: theme,
                        onCommit: { newMarkdown in
                            onCommitTable?(newMarkdown, range)
                        }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { proxy in
                        proxy.size
                    } action: { newSize in
                        guard newSize.width.isFinite, newSize.height.isFinite,
                              newSize.width > 20, newSize.height > 20, newSize.height < 10_000 else { return }
                        if coordinator.updateLiveTableSize(newSize, model: model, themeID: theme.id) {
                            Task { @MainActor in
                                coordinator.invalidateLayout()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                )

            case let .linkPreview(url):
                return host(InlineLinkPreviewCardView(url: url, theme: theme))

            case let .mathBlock(source):
                return host(InlineMathCardView(source: source, theme: theme))

            case let .mermaidBlock(source):
                return host(InlineMermaidCardView(source: source, theme: theme))
            }
        }
    }

    public override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let maxW = max(240, (textContainer?.size.width ?? 640) - 10)
        let lineW: CGFloat = {
            if proposedLineFragment.width > 40,
               proposedLineFragment.width.isFinite,
               proposedLineFragment.width < 100_000 {
                return proposedLineFragment.width
            }
            return maxW
        }()
        guard let block = textAttachment as? EngramBlockAttachment else {
            return CGRect(x: 0, y: 0, width: maxW, height: 60)
        }
        switch block.payload {
        case let .image(url, _, caption, preferredWidth, _):
            #if os(macOS)
            let imgSize = NSImage(contentsOf: url)?.size ?? CGSize(width: 400, height: 260)
            #else
            let imgSize = UIImage(contentsOfFile: url.path)?.size ?? CGSize(width: 400, height: 260)
            #endif
            let targetW = min(maxW, preferredWidth ?? min(maxW, imgSize.width))
            let ratio = imgSize.width > 0 ? (imgSize.height / imgSize.width) : 0.65
            let hasCaption = !(caption?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let captionExtra: CGFloat = hasCaption ? 24 : 0
            return CGRect(x: 0, y: 0, width: max(80, targetW), height: max(48, targetW * ratio) + captionExtra)
        case .pdf:
            return CGRect(x: 0, y: 0, width: min(maxW, 560), height: layoutCoordinator.isPDFCollapsed ? 44 : 260)
        case .video:
            return CGRect(x: 0, y: 0, width: min(maxW, 560), height: 320)
        case let .audio(url, filename, transcript):
            let targetW = min(lineW, 540)
            let expanded = layoutCoordinator.isAudioExpanded
            let fallbackH: CGFloat = expanded ? 136 : 68
            if let cached = layoutCoordinator.readAudioHeight(width: targetW, expanded: expanded),
               cached.isFinite, cached > 20, cached < 10_000 {
                return CGRect(x: 0, y: 0, width: targetW, height: max(56, ceil(cached) + 2))
            }
            if Thread.isMainThread {
                let theme = block.theme
                let measured = MainActor.assumeIsolated {
                    AttachmentLayoutCoordinator.measureHostedHeight(
                        InlineAudioCardView(
                            url: url,
                            filename: filename,
                            transcript: transcript,
                            theme: theme,
                            initialShowTranscript: expanded
                        ),
                        width: targetW,
                        theme: theme
                    )
                }
                if measured.isFinite, measured > 20, measured < 10_000 {
                    layoutCoordinator.storeAudioHeight(measured, width: targetW, expanded: expanded)
                    return CGRect(x: 0, y: 0, width: targetW, height: max(56, ceil(measured) + 2))
                }
            }
            return CGRect(x: 0, y: 0, width: targetW, height: fallbackH)
        case .sketch:
            return CGRect(x: 0, y: 0, width: min(maxW, 560), height: 220)
        case let .embed(_, _, previewMarkdown):
            let lineCount = max(1, min(5, InlineEmbedCardView.renderedPreviewLines(from: previewMarkdown).count))
            let height = min(168, max(78, CGFloat(lineCount) * 19 + 52))
            return CGRect(x: 0, y: 0, width: maxW, height: height)
        case .file:
            return CGRect(x: 0, y: 0, width: min(maxW, 420), height: 58)
        case let .table(model, _):
            let targetW = lineW
            let floorHeight = CGFloat(max(2, model.rowCount)) * 34 + 34
            if let cached = layoutCoordinator.readTableHeight(width: targetW, model: model, themeID: block.theme.id),
               cached.isFinite, cached > 20, cached < 10_000 {
                return CGRect(x: 0, y: 0, width: targetW, height: max(floorHeight, ceil(cached) + 4))
            }
            if Thread.isMainThread {
                let theme = block.theme
                let measured = MainActor.assumeIsolated {
                    AttachmentLayoutCoordinator.measureHostedHeight(
                        InlineGridTableView(
                            initialModel: model,
                            theme: theme,
                            onCommit: { _ in }
                        ),
                        width: targetW,
                        theme: theme
                    )
                }
                if measured.isFinite, measured > 20, measured < 10_000 {
                    layoutCoordinator.storeTableHeight(measured, width: targetW, model: model, themeID: theme.id)
                    return CGRect(x: 0, y: 0, width: targetW, height: max(floorHeight, ceil(measured) + 4))
                }
            }
            return CGRect(x: 0, y: 0, width: targetW, height: floorHeight)
        case .linkPreview:
            return CGRect(x: 0, y: 0, width: min(maxW, 520), height: 96)
        case let .mathBlock(source):
            let formatted = MathPrettyFormatter.format(source)
            let lines = max(1, formatted.split(separator: "\n", omittingEmptySubsequences: false).count)
            return CGRect(x: 0, y: 0, width: maxW, height: max(62, CGFloat(lines) * 28 + 34))
        case .mermaidBlock:
            return CGRect(x: 0, y: 0, width: maxW, height: 196)
        }
    }
}

// MARK: - Resizable Inline Image View with OCR Match Overlays & Optional Caption

#if os(macOS)
public final class ResizableInlineImageView: NSView {
    private let url: URL
    private let filename: String
    private let caption: String?
    private let imageView = NSImageView()
    private let overlayView = ImageOverlayView()
    private var captionLabel: NSTextField?
    private let ocrBoxes: [OCRWordBox]
    private let theme: EngramTheme
    private var currentWidth: CGFloat
    private var dragStartX: CGFloat = 0
    private var dragStartWidth: CGFloat = 0
    private var isResizing = false
    private var isHovering = false
    private var hoverTrackingArea: NSTrackingArea?

    private let onCommitWidth: ((Int) -> Void)?
    private let onQuickLook: ((URL) -> Void)?
    private let onRemove: (() -> Void)?

    public init(
        url: URL,
        filename: String,
        caption: String? = nil,
        initialWidth: CGFloat?,
        ocrHighlightBoxes: [OCRWordBox],
        theme: EngramTheme,
        onCommitWidth: ((Int) -> Void)?,
        onQuickLook: ((URL) -> Void)?,
        onRemove: (() -> Void)?
    ) {
        self.url = url
        self.filename = filename
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.caption = (trimmedCaption?.isEmpty == false) ? trimmedCaption : nil
        self.ocrBoxes = ocrHighlightBoxes
        self.theme = theme
        let img = NSImage(contentsOf: url)
        self.currentWidth = initialWidth ?? min(560, img?.size.width ?? 360)
        self.onCommitWidth = onCommitWidth
        self.onQuickLook = onQuickLook
        self.onRemove = onRemove
        super.init(frame: .zero)

        wantsLayer = true

        imageView.image = img
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true // GIF support!
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        overlayView.ocrBoxes = ocrHighlightBoxes
        overlayView.theme = theme
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlayView)

        if let captionText = self.caption {
            let label = NSTextField(labelWithString: captionText)
            label.alignment = .center
            label.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            label.textColor = NSColor.fromHex(theme.palette.dimText)
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.isSelectable = false
            label.isEditable = false
            label.drawsBackground = false
            label.isBezeled = false
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            self.captionLabel = label

            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -4),

                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                label.bottomAnchor.constraint(equalTo: bottomAnchor),
                label.heightAnchor.constraint(equalToConstant: 18)
            ])
        } else {
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }

        NSLayoutConstraint.activate([
            overlayView.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: imageView.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: imageView.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovering = true
        overlayView.showResizeGrip = true
        overlayView.needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovering = false
        overlayView.showResizeGrip = isResizing
        overlayView.needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let imgFrame = imageView.frame.isEmpty ? bounds : imageView.frame
        let grip = CGRect(x: imgFrame.maxX - 22, y: imgFrame.minY, width: 22, height: 22)
        if grip.contains(p) {
            isResizing = true
            dragStartX = event.locationInWindow.x
            dragStartWidth = bounds.width
            overlayView.showResizeGrip = true
            overlayView.needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            onQuickLook?(url)
            return
        }
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isResizing else { super.mouseDragged(with: event); return }
        let dx = event.locationInWindow.x - dragStartX
        currentWidth = max(80, min(900, dragStartWidth + dx))
        overlayView.needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        guard isResizing else { super.mouseUp(with: event); return }
        isResizing = false
        overlayView.showResizeGrip = isHovering
        overlayView.needsDisplay = true
        onCommitWidth?(Int(round(currentWidth)))
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Quick Look", action: #selector(handleQuickLook), keyEquivalent: "").target = self
        m.addItem(withTitle: "Open with Default App", action: #selector(handleOpenExternal), keyEquivalent: "").target = self
        m.addItem(withTitle: "Copy Image", action: #selector(handleCopyImage), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Remove Attachment", action: #selector(handleRemove), keyEquivalent: "").target = self
        return m
    }

    @objc private func handleQuickLook() { onQuickLook?(url) }
    @objc private func handleOpenExternal() { NSWorkspace.shared.open(url) }
    @objc private func handleCopyImage() {
        if let img = imageView.image {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([img])
        }
    }
    @objc private func handleRemove() { onRemove?() }
}

/// Transparent non-interactive overlay drawing Vision OCR match boxes and the hover resize grip
/// directly above `NSImageView` without obscuring the optional caption below.
private final class ImageOverlayView: NSView {
    var ocrBoxes: [OCRWordBox] = []
    var theme: EngramTheme = .graphite
    var showResizeGrip = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if !ocrBoxes.isEmpty {
            NSColor.fromHex(theme.palette.warning).withAlphaComponent(0.38).setFill()
            for box in ocrBoxes {
                let rect = CGRect(
                    x: box.x * bounds.width,
                    y: (1.0 - box.y - box.height) * bounds.height,
                    width: box.width * bounds.width,
                    height: box.height * bounds.height
                )
                NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            }
        }
        if showResizeGrip {
            let handle = CGRect(x: bounds.width - 14, y: 4, width: 10, height: 10)
            NSColor.fromHex(theme.palette.accent).withAlphaComponent(0.75).setFill()
            NSBezierPath(ovalIn: handle).fill()
        }
    }
}
#else
@MainActor
private struct InlineIOSImageCardView: View {
    let url: URL
    let filename: String
    let caption: String?
    let ocrHighlightBoxes: [OCRWordBox]
    let theme: EngramTheme
    let onRemove: (@MainActor () -> Void)?

    var body: some View {
        VStack(spacing: 4) {
            if let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        if !ocrHighlightBoxes.isEmpty {
                            GeometryReader { geo in
                                ForEach(Array(ocrHighlightBoxes.enumerated()), id: \.offset) { _, box in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color(engramHex: theme.palette.warning).opacity(0.35))
                                        .frame(width: box.width * geo.size.width, height: box.height * geo.size.height)
                                        .position(
                                            x: (box.x + box.width * 0.5) * geo.size.width,
                                            y: (box.y + box.height * 0.5) * geo.size.height
                                        )
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .contextMenu {
                        Button("Copy Image") {
                            UIPasteboard.general.image = img
                        }
                        if let onRemove {
                            Button("Remove Attachment", role: .destructive) { onRemove() }
                        }
                    }
            }
            if let caption, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(caption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(engramHex: theme.palette.dimText))
                    .lineLimit(1)
            }
        }
    }
}
#endif

// MARK: - Inline Note Embed (Transclusion) Card

/// Quiet bordered transclusion card showing a referenced note's title, optional target heading,
/// and read-only plain-text preview lines. Clicking opens the source note.
@MainActor
public struct InlineEmbedCardView: View {
    public let title: String
    public let targetHeading: String?
    public let previewMarkdown: String
    public let theme: EngramTheme
    public let onOpen: (@MainActor () -> Void)?

    @State private var isHovering = false

    public init(
        title: String,
        targetHeading: String? = nil,
        previewMarkdown: String,
        theme: EngramTheme = .graphite,
        onOpen: (@MainActor () -> Void)? = nil
    ) {
        self.title = title
        self.targetHeading = targetHeading
        self.previewMarkdown = previewMarkdown
        self.theme = theme
        self.onOpen = onOpen
    }

    public var body: some View {
        let accent = Color(engramHex: theme.palette.accent)
        let headingCol = Color(engramHex: theme.palette.heading)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let bgCol = Color(engramHex: theme.palette.codeBg)
        let hairline = Color(engramHex: theme.palette.hairline)
        let lines = Self.renderedPreviewLines(from: previewMarkdown)

        Button {
            onOpen?()
        } label: {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(accent.opacity(isHovering ? 0.85 : 0.45))
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                            .foregroundStyle(accent.opacity(0.85))
                        Text(title.isEmpty ? "Untitled" : title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(headingCol)
                            .lineLimit(1)
                        if let heading = targetHeading, !heading.isEmpty {
                            Text("› \(heading)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(dimCol)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        #if os(iOS)
                        let showOpenIcon = true
                        #else
                        let showOpenIcon = isHovering
                        #endif
                        if showOpenIcon {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(dimCol)
                        }
                    }

                    if lines.isEmpty {
                        Text("Empty note")
                            .font(.system(size: 12).italic())
                            .foregroundStyle(dimCol)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(textCol.opacity(0.85))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(bgCol.opacity(isHovering ? 0.95 : 0.7))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isHovering ? accent.opacity(0.45) : hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Open \(title)")
    }

    /// Converts raw Markdown excerpt into quiet, readable plain-text preview lines.
    public nonisolated static func renderedPreviewLines(from markdown: String, maxLines: Int = 5) -> [String] {
        var rawLines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        // Strip leading YAML frontmatter if present
        if rawLines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            if let endIdx = rawLines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                rawLines = Array(rawLines.dropFirst(endIdx + 1))
            }
        }

        var result: [String] = []
        result.reserveCapacity(maxLines)
        for line in rawLines {
            var trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "---" || trimmed.hasPrefix("```") {
                continue
            }
            // Strip heading prefix
            while trimmed.hasPrefix("#") {
                trimmed.removeFirst()
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
            // Strip blockquote prefix
            while trimmed.hasPrefix(">") {
                trimmed.removeFirst()
                trimmed = trimmed.trimmingCharacters(in: .whitespaces)
            }
            // Prettify task checkboxes
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                trimmed = "☑ " + trimmed.dropFirst(6)
            } else if trimmed.hasPrefix("- [ ] ") {
                trimmed = "☐ " + trimmed.dropFirst(6)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                trimmed = "• " + trimmed.dropFirst(2)
            }
            // Convert markdown links [label](url) -> label
            trimmed = replacePattern(trimmed, #"\[([^\]]+)\]\([^)]+\)"#, "$1")
            // Convert wiki links [[Note|Alias]] -> Alias and [[Note]] -> Note
            trimmed = replacePattern(trimmed, #"\[\[[^\]|]+\|([^\]]+)\]\]"#, "$1")
            trimmed = replacePattern(trimmed, #"\[\[([^\]]+)\]\]"#, "$1")
            // Strip emphasis / highlight / code delimiters
            for token in ["**", "__", "~~", "==", "`"] {
                trimmed = trimmed.replacingOccurrences(of: token, with: "")
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                result.append(trimmed)
                if result.count >= maxLines { break }
            }
        }
        return result
    }

    private nonisolated static func replacePattern(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return s }
        return regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }
}

// MARK: - Inline PDF, Video, File, Link Preview & Interactive Grid Table Views

@MainActor
private struct InlinePDFCardView: View {
    let url: URL
    let filename: String
    let theme: EngramTheme
    let onQuickLook: @MainActor () -> Void
    let onRemove: (@MainActor () -> Void)?
    let onTogglePreview: (@MainActor (Bool) -> Void)?
    @State private var showPreview = true
    @State private var isHovering = false

    var body: some View {
        #if os(iOS)
        let showActions = true
        #else
        let showActions = isHovering
        #endif

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .foregroundStyle(Color(engramHex: theme.palette.dimText))
                Text(filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if showActions {
                    Button {
                        showPreview.toggle()
                        onTogglePreview?(showPreview)
                    } label: {
                        #if os(iOS)
                        Image(systemName: showPreview ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(minWidth: 24, minHeight: 24)
                            .contentShape(Rectangle())
                        #else
                        Text(showPreview ? "Collapse" : "Expand")
                        #endif
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(showPreview ? "Collapse" : "Expand")

                    Button("Quick Look", action: onQuickLook)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(engramHex: theme.palette.accent))

                    Button("Open") {
                        #if os(iOS)
                        if url.isFileURL {
                            onQuickLook()
                        } else {
                            PlatformURLOpener.open(url)
                        }
                        #else
                        PlatformURLOpener.open(url)
                        #endif
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    if let onRemove {
                        Button(role: .destructive, action: onRemove) {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(engramHex: theme.palette.danger))
                                .frame(minWidth: 22, minHeight: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(engramHex: theme.palette.codeBg))

            if showPreview, let doc = PDFDocument(url: url), let page = doc.page(at: 0) {
                Image(platformImage: page.thumbnail(of: CGSize(width: 520, height: 220), for: .mediaBox))
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 210)
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(engramHex: theme.palette.hairline), lineWidth: 1))
        .onHover { isHovering = $0 }
    }
}

private struct InlineVideoCardView: View {
    let url: URL
    let filename: String
    let theme: EngramTheme
    @State private var player: AVPlayer? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let player {
                VideoPlayer(player: player)
                    .frame(height: 270)
            } else {
                ZStack {
                    Color.black.opacity(0.85)
                    Button {
                        player = AVPlayer(url: url)
                        player?.play()
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 270)
            }
            HStack {
                Image(systemName: "film")
                Text(filename).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                Button("Open") { PlatformURLOpener.open(url) }.controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(engramHex: theme.palette.codeBg))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
private struct InlineFileCardView: View {
    let url: URL
    let filename: String
    let size: Int64
    let theme: EngramTheme
    let onQuickLook: @MainActor () -> Void
    let onRemove: (@MainActor () -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 28, height: 28)
            #else
            Image(systemName: "doc.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color(engramHex: theme.palette.accent))
                .frame(width: 28, height: 28)
            #endif
            VStack(alignment: .leading, spacing: 2) {
                Text(filename)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button("Quick Look", action: onQuickLook)
                .controlSize(.small)
            Button("Open") {
                #if os(iOS)
                if url.isFileURL {
                    onQuickLook()
                } else {
                    PlatformURLOpener.open(url)
                }
                #else
                PlatformURLOpener.open(url)
                #endif
            }
            .controlSize(.small)
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(engramHex: theme.palette.danger))
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(engramHex: theme.palette.codeBg)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(engramHex: theme.palette.hairline), lineWidth: 1))
    }
}

private struct InlineLinkPreviewCardView: View {
    let url: URL
    let theme: EngramTheme
    @State private var title: String = ""
    @State private var icon: PlatformImage? = nil

    var body: some View {
        Button {
            PlatformURLOpener.open(url)
        } label: {
            HStack(spacing: 12) {
                if let icon {
                    Image(platformImage: icon).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 24))
                        .frame(width: 52, height: 52)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.isEmpty ? (url.host ?? url.absoluteString) : title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(engramHex: theme.palette.codeBg)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(engramHex: theme.palette.hairline), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .task {
            let provider = LPMetadataProvider()
            if let meta = try? await provider.startFetchingMetadata(for: url) {
                title = meta.title ?? ""
                if let imgProvider = meta.imageProvider {
                    imgProvider.loadObject(ofClass: PlatformImage.self) { obj, _ in
                        if let img = obj as? PlatformImage {
                            Task { @MainActor in self.icon = img }
                        }
                    }
                }
            }
        }
    }
}

/// Interactive native Grid Table view: styled cells, bold shaded header, column alignment,
/// keyboard in-cell navigation (`Tab` / `Shift+Tab` / `Return`), add/delete rows & columns,
/// and copy as CSV / HTML / Markdown, committing edits cleanly as one `TextEdit`.
@MainActor
public struct InlineGridTableView: View {
    private struct CellCoord: Hashable {
        let row: Int
        let col: Int
    }

    @State private var model: TableOperations.TableModel
    @State private var isHovering = false
    @State private var lastActiveCell = CellCoord(row: 0, col: 0)
    @State private var hasPendingEdits = false
    @FocusState private var focusedCell: CellCoord?
    let theme: EngramTheme
    let onCommit: @MainActor (String) -> Void

    public init(
        initialModel: TableOperations.TableModel,
        theme: EngramTheme,
        onCommit: @escaping @MainActor (String) -> Void
    ) {
        _model = State(initialValue: initialModel)
        self.theme = theme
        self.onCommit = onCommit
    }

    private var activeCell: CellCoord {
        let raw = focusedCell ?? lastActiveCell
        let clampedRow = min(max(0, raw.row), max(0, model.rowCount - 1))
        let clampedCol = min(max(0, raw.col), max(0, model.columnCount - 1))
        return CellCoord(row: clampedRow, col: clampedCol)
    }

    public var body: some View {
        let accent = Color(engramHex: theme.palette.accent)
        let hairline = Color(engramHex: theme.palette.hairline)
        let headerBg = Color(engramHex: theme.palette.codeBg)
        let bodyBg = Color(engramHex: theme.palette.editorBg)
        let textCol = Color(engramHex: theme.palette.text)
        let headingCol = Color(engramHex: theme.palette.heading)

        VStack(alignment: .leading, spacing: 4) {
            VStack(spacing: 0) {
                ForEach(0..<model.rowCount, id: \.self) { rowIdx in
                    HStack(spacing: 0) {
                        ForEach(0..<model.columnCount, id: \.self) { colIdx in
                            let coord = CellCoord(row: rowIdx, col: colIdx)
                            let isFocused = (focusedCell == coord)
                            let align = colIdx < model.alignments.count ? model.alignments[colIdx] : .none
                            let cellValue = (rowIdx < model.rows.count && colIdx < model.rows[rowIdx].count)
                                ? model.rows[rowIdx][colIdx]
                                : ""

                            Group {
                                if isFocused {
                                    TextField("", text: Binding(
                                        get: { cellValue },
                                        set: { newValue in
                                            model.setCell(row: rowIdx, column: colIdx, value: newValue)
                                            hasPendingEdits = true
                                        }
                                    ))
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13.5, weight: rowIdx == 0 ? .semibold : .regular))
                                    .foregroundStyle(rowIdx == 0 ? headingCol : textCol)
                                    .multilineTextAlignment(swiftAlignment(align))
                                    .focused($focusedCell, equals: coord)
                                    .onSubmit {
                                        commitIfDirty()
                                        if rowIdx + 1 < model.rowCount {
                                            focusedCell = CellCoord(row: rowIdx + 1, col: colIdx)
                                        } else {
                                            focusedCell = nil
                                        }
                                    }
                                    .onKeyPress(keys: [.tab], phases: .down) { press in
                                        let backwards = press.modifiers.contains(.shift)
                                        advanceFocus(from: coord, backwards: backwards)
                                        return .handled
                                    }
                                } else {
                                    Text(cellValue.isEmpty ? " " : cellValue)
                                        .font(.system(size: 13.5, weight: rowIdx == 0 ? .semibold : .regular))
                                        .foregroundStyle(rowIdx == 0 ? headingCol : textCol)
                                        .multilineTextAlignment(swiftAlignment(align))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: frameAlignment(align))
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            focusedCell = coord
                                        }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, minHeight: 33)
                            .background(
                                isFocused
                                    ? accent.opacity(0.09)
                                    : (rowIdx == 0 ? headerBg : bodyBg)
                            )

                            if colIdx + 1 < model.columnCount {
                                Rectangle()
                                    .fill(hairline)
                                    .frame(width: 0.75)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    if rowIdx + 1 < model.rowCount {
                        Rectangle()
                            .fill(hairline)
                            .frame(height: 0.75)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(hairline, lineWidth: 0.75))

            HStack(spacing: 8) {
                #if os(macOS)
                let showTableControls = isHovering
                #else
                let showTableControls = true
                #endif
                if showTableControls {
                    let col = activeCell.col
                    let currentAlign = col < model.alignments.count ? model.alignments[col] : .none

                    Button("+ Row") {
                        model.addRow(at: model.rowCount)
                        commitNow()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Button("+ Column") {
                        model.addColumn(at: model.columnCount)
                        commitNow()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Divider().frame(height: 11)

                    // Subtle hover-only column alignment controls for the active column
                    HStack(spacing: 4) {
                        alignmentButton(.left, symbol: "text.alignleft", label: "Align Left", current: currentAlign, accent: accent, column: col)
                        alignmentButton(.center, symbol: "text.aligncenter", label: "Align Center", current: currentAlign, accent: accent, column: col)
                        alignmentButton(.right, symbol: "text.alignright", label: "Align Right", current: currentAlign, accent: accent, column: col)
                    }

                    Spacer()

                    Menu("…") {
                        Button("Align Column Left") {
                            model.setAlignment(.left, forColumn: col)
                            commitNow()
                        }
                        Button("Align Column Center") {
                            model.setAlignment(.center, forColumn: col)
                            commitNow()
                        }
                        Button("Align Column Right") {
                            model.setAlignment(.right, forColumn: col)
                            commitNow()
                        }
                        Divider()
                        Button("Delete Row", role: .destructive) {
                            let targetRow = activeCell.row > 0 ? activeCell.row : max(1, model.rowCount - 1)
                            model.deleteRow(at: targetRow)
                            commitNow()
                        }
                        .disabled(model.rowCount <= 2)
                        Button("Delete Column", role: .destructive) {
                            model.deleteColumn(at: col)
                            commitNow()
                        }
                        .disabled(model.columnCount <= 1)
                    }
                    .fixedSize()
                    .font(.system(size: 11))

                    Menu("Copy") {
                        Button("Markdown") { copyText(model.toMarkdown()) }
                        Button("CSV") { copyText(model.toCSV()) }
                        Button("HTML") { copyText(model.toHTML()) }
                    }
                    .fixedSize()
                    .font(.system(size: 11))
                }
            }
            .frame(height: 18)
        }
        .padding(.vertical, 4)
        .onHover { isHovering = $0 }
        .onChange(of: focusedCell) { oldValue, newValue in
            if let newValue {
                lastActiveCell = newValue
            }
            if oldValue != nil && oldValue != newValue {
                commitIfDirty()
            }
        }
    }

    @ViewBuilder
    private func alignmentButton(
        _ target: EngramCore.TableColumnAlignment,
        symbol: String,
        label: String,
        current: EngramCore.TableColumnAlignment,
        accent: Color,
        column: Int
    ) -> some View {
        let isActive = (current == target) || (target == .left && current == .none)
        Button {
            model.setAlignment(target, forColumn: column)
            commitNow()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(isActive ? accent : Color.secondary)
                .frame(width: 18, height: 16)
        }
        .buttonStyle(.plain)
        .help(label)
    }

    private func advanceFocus(from coord: CellCoord, backwards: Bool) {
        commitIfDirty()
        if backwards {
            if coord.col > 0 {
                focusedCell = CellCoord(row: coord.row, col: coord.col - 1)
            } else if coord.row > 0 {
                focusedCell = CellCoord(row: coord.row - 1, col: max(0, model.columnCount - 1))
            } else {
                focusedCell = nil
            }
        } else {
            if coord.col + 1 < model.columnCount {
                focusedCell = CellCoord(row: coord.row, col: coord.col + 1)
            } else if coord.row + 1 < model.rowCount {
                focusedCell = CellCoord(row: coord.row + 1, col: 0)
            } else {
                model.addRow(at: model.rowCount)
                commitNow()
                focusedCell = CellCoord(row: model.rowCount - 1, col: 0)
            }
        }
    }

    private func commitIfDirty() {
        guard hasPendingEdits else { return }
        commitNow()
    }

    private func commitNow() {
        hasPendingEdits = false
        onCommit(model.toMarkdown())
    }

    private func swiftAlignment(_ a: EngramCore.TableColumnAlignment) -> TextAlignment {
        switch a {
        case .center: .center
        case .right: .trailing
        case .left, .none: .leading
        }
    }

    private func frameAlignment(_ a: EngramCore.TableColumnAlignment) -> Alignment {
        switch a {
        case .center: .center
        case .right: .trailing
        case .left, .none: .leading
        }
    }

    private func copyText(_ s: String) {
        PlatformPasteboard.copyString(s)
    }
}

#if os(macOS)
/// Quick Look Preview helper so pressing `Space` or clicking Quick Look opens native `QLPreviewPanel`.
@MainActor
public final class EngramQuickLookCoordinator: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = EngramQuickLookCoordinator()
    private var previewURL: URL?

    public func preview(url: URL) {
        self.previewURL = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}
#else
@MainActor
private final class EngramIOSQuickLookCoordinator: NSObject, @preconcurrency QLPreviewControllerDataSource {
    static let shared = EngramIOSQuickLookCoordinator()
    private var previewURL: URL?

    func preview(url: URL) {
        self.previewURL = url
        guard let presenter = Self.topViewController() else {
            PlatformURLOpener.open(url)
            return
        }
        let controller = QLPreviewController()
        controller.dataSource = self
        presenter.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        var current = keyWindow?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        (previewURL as NSURL?) ?? NSURL()
    }
}
#endif
