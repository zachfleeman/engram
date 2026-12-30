#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import EngramCore

public enum EditorNavigationEvent: Sendable {
    case openWikiLink(noteTitle: String?, heading: String?)
    case openWikiLinkInSplit(noteTitle: String?, heading: String?)
    case openTag(String)
    case openURL(URL)
    case jumpToFootnote(id: String)
}

public enum AutocompleteKeyCommand: Sendable {
    case moveUp
    case moveDown
    case accept
    case dismiss
}

public struct AutocompleteTrigger: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case tag       // #query
        case wikiNote  // [[query
        case wikiHeading(noteTitle: String) // [[Note/query
        case emoji     // :query
    }

    public var kind: Kind
    public var query: String
    public var replaceRange: NSRange
    public var screenRect: CGRect
    /// Top-left anchor coordinate inside the editor `NSScrollView` bounds for SwiftUI caret positioning.
    public var anchorPoint: CGPoint

    public init(kind: Kind, query: String, replaceRange: NSRange, screenRect: CGRect, anchorPoint: CGPoint = .zero) {
        self.kind = kind
        self.query = query
        self.replaceRange = replaceRange
        self.screenRect = screenRect
        self.anchorPoint = anchorPoint
    }
}

#if os(macOS)
/// Pure TextKit 2 `NSTextView` subclass providing fluid live Markdown editing,
/// clean canonical Markdown clipboard export, smart keyboard shortcuts, task clicking,
/// gutter fold clicking, typewriter scrolling, and spell-check suppression in code/URLs.
public final class EngramTextView: NSTextView {
    public let contentDelegate = EngramTextContentStorageDelegate()
    public var typography: TypographySettings = TypographySettings() {
        didSet {
            contentDelegate.typography = typography
            contentDelegate.recomputeHiddenTableFollowers(text: string, doc: contentDelegate.parsedDocument)
            applyEditorSettings()
            refreshDisplayAttributes()
        }
    }
    public var theme: EngramTheme = .graphite {
        didSet {
            contentDelegate.theme = theme
            applyThemeChrome()
            refreshDisplayAttributes()
        }
    }
    public var isNoteReadOnly: Bool = false {
        didSet {
            isEditable = !isNoteReadOnly
        }
    }
    public var vimModeEnabled: Bool = false {
        didSet {
            if vimModeEnabled != oldValue {
                vimEngine.reset(to: .normal)
                needsDisplay = true
            }
        }
    }
    public let vimEngine = VimModeEngine()

    public var attachmentResolver: ((String) -> ResolvedInlineAttachment?)? {
        get { contentDelegate.attachmentResolver }
        set { contentDelegate.attachmentResolver = newValue }
    }
    public var embedResolver: ((String, String?) -> (title: String, previewMarkdown: String)?)? {
        get { contentDelegate.embedResolver }
        set { contentDelegate.embedResolver = newValue }
    }
    public var onCommitSketchUpdate: (@MainActor @Sendable (String, SketchDocument) -> Void)? {
        get { contentDelegate.onCommitSketchUpdate }
        set { contentDelegate.onCommitSketchUpdate = newValue }
    }

    public var onTextChanged: ((String, ParsedDocument) -> Void)?
    public var onNavigate: ((EditorNavigationEvent) -> Void)?
    public var onToggleFold: ((String, Bool) -> Void)?
    public var onAutocompleteChanged: ((AutocompleteTrigger?) -> Void)?
    public var onAutocompleteKeyCommand: ((AutocompleteKeyCommand) -> Bool)?
    public var isAutocompleteOpen: Bool = false
    public var onSelectionChanged: ((NSRange) -> Void)?
    public var onActiveHeadingChanged: ((String?) -> Void)?
    public var onCopyHeadingLink: ((String) -> Void)?
    public var onCodeBlockCopied: (() -> Void)?
    public var onAttachFiles: (([URL]) -> Void)?
    public var onAttachImageData: ((Data, String) -> Void)?

    private var previousRevealedRange: NSRange = NSRange(location: 0, length: 0)
    private var lastActiveHeadingID: String? = nil
    private var pendingEditedRange: NSRange? = nil
    private var previousMultilineRanges: [NSRange] = []
    private var previousFoldSectionRanges: [NSRange] = []
    private var isProgrammaticUpdate = false
    private nonisolated(unsafe) var fallbackObserver: NSObjectProtocol?

    public static func makeScrollableEditor() -> (NSScrollView, EngramTextView) {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder

        // Explicit pure TextKit 2 stack — never touch `.layoutManager`!
        let textContentStorage = NSTextContentStorage()
        let textLayoutManager = NSTextLayoutManager()
        let textContainer = NSTextContainer(size: CGSize(width: 720, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textLayoutManager.textContainer = textContainer
        textContentStorage.addTextLayoutManager(textLayoutManager)

        let textView = EngramTextView(frame: .zero, textContainer: textContainer)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textContentStorage.delegate = textView.contentDelegate
        textLayoutManager.delegate = textView.contentDelegate
        textView.configureDefaults()

        scrollView.documentView = textView
        return (scrollView, textView)
    }

    deinit {
        if let fallbackObserver {
            NotificationCenter.default.removeObserver(fallbackObserver)
        }
    }

    private func configureDefaults() {
        isRichText = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        smartInsertDeleteEnabled = true
        usesAdaptiveColorMappingForDarkAppearance = false
        drawsBackground = true
        registerForDraggedTypes([.fileURL, .png, .tiff])

        contentDelegate.onCommitAttachmentWidth = { [weak self] spanRange, newWidth in
            guard let self else { return }
            let ns = self.string as NSString
            guard spanRange.location >= 0 && NSMaxRange(spanRange) <= ns.length else { return }
            // Verify a matching image span still exists at this exact range before editing!
            guard self.contentDelegate.parsedDocument.spans.contains(where: {
                if case .image = $0.kind, $0.range == spanRange { return true }
                return false
            }) else { return }
            let raw = ns.substring(with: spanRange)
            let updated: String
            if let regex = try? NSRegularExpression(pattern: #"\{width=\d+\}$"#) {
                let r = NSRange(location: 0, length: (raw as NSString).length)
                if regex.firstMatch(in: raw, range: r) != nil {
                    updated = regex.stringByReplacingMatches(in: raw, range: r, withTemplate: "{width=\(newWidth)}")
                } else {
                    updated = raw + "{width=\(newWidth)}"
                }
            } else {
                updated = raw + "{width=\(newWidth)}"
            }
            self.applyTextEdit(TextEdit(
                replaceRange: spanRange,
                replacement: updated,
                newSelection: NSRange(location: spanRange.location + (updated as NSString).length, length: 0)
            ))
        }

        contentDelegate.onCommitTableMarkdown = { [weak self] newMarkdown, tableRange in
            guard let self else { return }
            guard self.contentDelegate.parsedDocument.tables.contains(where: { $0.range == tableRange }) else { return }
            self.applyTextEdit(TextEdit(
                replaceRange: tableRange,
                replacement: newMarkdown,
                newSelection: NSRange(location: tableRange.location, length: 0)
            ))
        }

        contentDelegate.onRemoveAttachmentRange = { [weak self] spanRange in
            guard let self else { return }
            guard self.contentDelegate.parsedDocument.spans.contains(where: {
                if case .image = $0.kind, $0.range == spanRange { return true }
                if case .fileAttachment = $0.kind, $0.range == spanRange { return true }
                return false
            }) else { return }
            self.applyTextEdit(TextEdit(
                replaceRange: spanRange,
                replacement: "",
                newSelection: NSRange(location: spanRange.location, length: 0)
            ))
        }

        contentDelegate.onOpenEmbed = { [weak self] title, heading in
            self?.onNavigate?(.openWikiLink(noteTitle: title.isEmpty ? nil : title, heading: heading))
        }

        fallbackObserver = NotificationCenter.default.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification,
            object: self,
            queue: .main
        ) { _ in
            assertionFailure("EngramTextView unexpectedly fell back to TextKit 1!")
        }

        applyThemeChrome()
        applyEditorSettings()
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            contentDelegate.isEditorFocused = true
            if !isProgrammaticUpdate {
                if NSApp.currentEvent?.type != .leftMouseDown {
                    contentDelegate.recomputeHiddenTableFollowers(text: string, doc: contentDelegate.parsedDocument)
                    refreshDisplayAttributes()
                } else {
                    // Defer expansion during a left-mouse click until mouseDown -> setSelectedRanges updates
                    // activeSelection so hidden frontmatter/tables at offset 0 never shift the click target.
                    let selBefore = selectedRange()
                    Task { @MainActor [weak self] in
                        guard let self, self.contentDelegate.isEditorFocused else { return }
                        if self.selectedRange() == selBefore {
                            self.contentDelegate.recomputeHiddenTableFollowers(text: self.string, doc: self.contentDelegate.parsedDocument)
                            self.refreshDisplayAttributes()
                        }
                    }
                }
            }
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            contentDelegate.isEditorFocused = false
            if !isProgrammaticUpdate {
                contentDelegate.recomputeHiddenTableFollowers(text: string, doc: contentDelegate.parsedDocument)
                refreshDisplayAttributes()
            }
        }
        return ok
    }

    public func loadDocument(text: String, foldedKeys: Set<String> = [], resetUndo: Bool = true) {
        isProgrammaticUpdate = true
        defer { isProgrammaticUpdate = false }

        let priorSelection = selectedRange()

        let newLen = (text as NSString).length
        let targetSel: NSRange
        if resetUndo {
            undoManager?.removeAllActions()
            if vimModeEnabled {
                vimEngine.reset(to: .normal)
            }
            if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
            targetSel = NSRange(location: 0, length: 0)
        } else {
            let loc = min(max(0, priorSelection.location), newLen)
            let len = min(max(0, priorSelection.length), newLen - loc)
            targetSel = NSRange(location: loc, length: len)
        }

        // Update focus & selection BEFORE rebuilding document index so hidden frontmatter/tables
        // are never evaluated against the previous note's selection.
        contentDelegate.isEditorFocused = resetUndo ? false : (window?.firstResponder === self)
        contentDelegate.activeSelection = targetSel
        previousRevealedRange = targetSel

        contentDelegate.clearAttachmentCache()
        contentDelegate.foldedKeys = foldedKeys
        contentDelegate.rebuildDocumentIndex(from: text)
        previousMultilineRanges = contentDelegate.multilineBlockSpans.map(\.range)
        previousFoldSectionRanges = contentDelegate.parsedDocument.foldableSections.map(\.headerLineRange)
        pendingEditedRange = nil

        let attrs = baseStorageAttributes()
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        typingAttributes = attrs

        setSelectedRange(targetSel)
        refreshDisplayAttributes()
        updateCenteredInsets()
        if resetUndo {
            if let scrollView = enclosingScrollView {
                let topPoint = NSPoint(x: 0, y: -scrollView.contentInsets.top)
                scrollView.contentView.scroll(to: topPoint)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            } else {
                scroll(.zero)
            }
        }
        updateActiveHeading(at: targetSel.location)
    }

    public func applyTextEdit(_ edit: TextEdit) {
        guard !isNoteReadOnly else { return }
        let safeRange = NSRange(
            location: min(edit.replaceRange.location, (string as NSString).length),
            length: min(edit.replaceRange.length, max(0, (string as NSString).length - edit.replaceRange.location))
        )
        if shouldChangeText(in: safeRange, replacementString: edit.replacement) {
            textStorage?.replaceCharacters(in: safeRange, with: edit.replacement)
            didChangeText()
            let maxLen = (string as NSString).length
            let clampedLoc = min(max(0, edit.newSelection.location), maxLen)
            let clampedLen = min(max(0, edit.newSelection.length), maxLen - clampedLoc)
            setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        }
    }

    public func setSearchHighlights(terms: [String]) {
        guard !terms.isEmpty else {
            if !contentDelegate.searchHighlightRanges.isEmpty {
                contentDelegate.searchHighlightRanges = []
                refreshDisplayAttributes()
            }
            return
        }
        let ns = string as NSString
        var ranges: [NSRange] = []
        for term in terms where !term.isEmpty {
            var searchLoc = 0
            while searchLoc < ns.length {
                let found = ns.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: searchLoc, length: ns.length - searchLoc))
                if found.location == NSNotFound { break }
                ranges.append(found)
                searchLoc = NSMaxRange(found)
            }
        }
        guard ranges != contentDelegate.searchHighlightRanges else { return }
        contentDelegate.searchHighlightRanges = ranges
        refreshDisplayAttributes()
    }

    public func scrollToRange(_ utf16Range: NSRange) {
        let maxLen = (string as NSString).length
        guard maxLen > 0 else { return }
        let clamped = NSRange(location: min(max(0, utf16Range.location), maxLen), length: min(utf16Range.length, max(0, maxLen - utf16Range.location)))

        // Auto-unfold if target sits inside a folded section
        let blockingFolds = contentDelegate.foldKeysContaining(location: clamped.location)
        if !blockingFolds.isEmpty {
            for k in blockingFolds {
                contentDelegate.foldedKeys.remove(k)
                onToggleFold?(k, false)
            }
            contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: string)
            refreshDisplayAttributes()
        }

        setSelectedRange(clamped)
        if let tcs = textContentStorage,
           let tlm = textLayoutManager,
           let loc = tcs.location(tcs.documentRange.location, offsetBy: clamped.location) {
            tlm.ensureLayout(for: NSTextRange(location: loc))
        }
        scrollRangeToVisible(clamped)
    }

    // MARK: - Formatting Commands

    public func toggleInlineFormat(_ format: InlineFormat) {
        let edit = TextOperations.toggleInlineFormat(format, in: string, selection: selectedRange())
        applyTextEdit(edit)
    }

    public func applyBlockFormat(_ format: BlockFormat) {
        let edit = TextOperations.applyBlockFormat(format, in: string, selection: selectedRange())
        applyTextEdit(edit)
    }

    public func toggleTaskOnCurrentLine() {
        let edit = TextOperations.toggleTask(in: string, at: selectedRange().location, autoSortCompleted: typography.autoSortCompletedTodos)
        applyTextEdit(edit)
    }

    public func toggleAllHeadingFolds(fold: Bool) {
        let keys = contentDelegate.allHeadingFoldKeys()
        for key in keys {
            if fold {
                contentDelegate.foldedKeys.insert(key)
            } else {
                contentDelegate.foldedKeys.remove(key)
            }
            onToggleFold?(key, fold)
        }
        contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: string)
        refreshDisplayAttributes()
    }

    /// Toggles folding on the heading or foldable list enclosing the current selection (`⌘'`).
    public func toggleFoldAtSelection() {
        let selLoc = selectedRange().location
        var candidate: (key: String, headerRange: NSRange)? = nil
        var bestDistance = Int.max

        for section in contentDelegate.parsedDocument.foldableSections {
            let fullStart = section.headerLineRange.location
            let fullEnd = NSMaxRange(section.bodyRange)
            if selLoc >= fullStart && selLoc <= fullEnd {
                let dist = selLoc - fullStart
                if dist <= bestDistance, let key = contentDelegate.foldKey(forHeaderLocation: fullStart) {
                    bestDistance = dist
                    candidate = (key, section.headerLineRange)
                }
            }
        }
        guard let chosen = candidate else { return }
        let nextFolded = !contentDelegate.foldedKeys.contains(chosen.key)
        if nextFolded {
            // Move caret to end of header line (excluding trailing \n) before hiding body so caret never lands in hidden text
            let ns = string as NSString
            var headerEnd = NSMaxRange(chosen.headerRange)
            if headerEnd > chosen.headerRange.location && headerEnd <= ns.length && ns.character(at: headerEnd - 1) == 0x0A {
                headerEnd -= 1
            }
            if selectedRange().location > headerEnd {
                setSelectedRange(NSRange(location: headerEnd, length: 0))
            }
            contentDelegate.foldedKeys.insert(chosen.key)
        } else {
            contentDelegate.foldedKeys.remove(chosen.key)
        }
        contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: string)
        refreshDisplayAttributes()
        onToggleFold?(chosen.key, nextFolded)
    }

    public func insertLink() {
        applyTextEdit(TextOperations.insertMarkdownLink(in: string, selection: selectedRange()))
    }

    public func insertWikiLink() {
        applyTextEdit(TextOperations.insertWikiLink(in: string, selection: selectedRange()))
    }

    public func insertFootnote() {
        applyTextEdit(TextOperations.insertFootnote(in: string, selection: selectedRange(), doc: contentDelegate.parsedDocument))
    }

    public func mutateTable(_ mutation: TableOperations.RowColumnMutation) {
        if let edit = TableOperations.mutateTable(doc: contentDelegate.parsedDocument, at: selectedRange().location, mutation: mutation) {
            applyTextEdit(edit)
        }
    }

    // MARK: - Layout & Chrome

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateCenteredInsets()
    }

    public func updateCenteredInsets() {
        guard let scrollWidth = enclosingScrollView?.contentSize.width, scrollWidth > 0 else {
            contentDelegate.containerLeftInset = 44
            textContainerInset = NSSize(width: 44, height: 32)
            return
        }
        let maxW = CGFloat(typography.maxLineWidth)
        let horizontal = max(44, floor((scrollWidth - maxW) / 2))
        let vertical: CGFloat = typography.typewriterMode ? max(40, (enclosingScrollView?.contentSize.height ?? 400) * 0.42) : 36
        contentDelegate.containerLeftInset = horizontal
        if abs(textContainerInset.width - horizontal) > 1 || abs(textContainerInset.height - vertical) > 1 {
            textContainerInset = NSSize(width: horizontal, height: vertical)
        }
    }

    private func applyThemeChrome() {
        let bg = NSColor.fromHex(theme.palette.editorBg)
        backgroundColor = bg
        enclosingScrollView?.backgroundColor = bg
        insertionPointColor = NSColor.fromHex(theme.palette.accent)
        selectedTextAttributes = [
            .backgroundColor: NSColor.fromHex(theme.palette.textSelectionBg)
        ]
        typingAttributes = baseStorageAttributes()
    }

    private func applyEditorSettings() {
        isContinuousSpellCheckingEnabled = typography.spellCheckEnabled
        isGrammarCheckingEnabled = typography.grammarCheckEnabled
        typingAttributes = baseStorageAttributes()
        updateCenteredInsets()
    }

    private func baseStorageAttributes() -> [NSAttributedString.Key: Any] {
        let size = CGFloat(typography.fontSize)
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = CGFloat(typography.lineHeightMultiple)
        para.minimumLineHeight = size * CGFloat(typography.lineHeightMultiple)
        para.paragraphSpacing = CGFloat(typography.paragraphSpacing)
        return [
            .font: EngramFonts.font(named: typography.bodyFontName, size: size),
            .foregroundColor: NSColor.fromHex(theme.palette.text),
            .paragraphStyle: para
        ]
    }

    public func refreshDisplayAttributes(in specificRange: NSRange? = nil) {
        guard let tcs = textContentStorage, let storage = tcs.textStorage else { return }
        let fullLen = storage.length
        guard fullLen >= 0 else { return }
        let target: NSRange
        if let specificRange {
            let loc = min(max(0, specificRange.location), fullLen)
            let len = min(max(0, specificRange.length), fullLen - loc)
            target = NSRange(location: loc, length: len)
        } else {
            target = NSRange(location: 0, length: fullLen)
        }
        tcs.performEditingTransaction {
            storage.edited(.editedAttributes, range: target, changeInLength: 0)
        }
        needsDisplay = true
    }

    // MARK: - Text & Selection Lifecycle

    public override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if allowed {
            let newLen = (replacementString as NSString?)?.length ?? 0
            pendingEditedRange = NSRange(location: affectedCharRange.location, length: newLen)
        }
        return allowed
    }

    public override func didChangeText() {
        super.didChangeText()
        guard !isProgrammaticUpdate else { return }

        contentDelegate.isMarkedTextActive = hasMarkedText()
        if !hasMarkedText() {
            let oldMultiline = previousMultilineRanges
            let oldFolds = previousFoldSectionRanges

            let sel = selectedRange()
            contentDelegate.activeSelection = sel
            previousRevealedRange = sel

            contentDelegate.rebuildDocumentIndex(from: string)
            let newMultiline = contentDelegate.multilineBlockSpans.map(\.range)
            let newFolds = contentDelegate.parsedDocument.foldableSections.map(\.headerLineRange)
            previousMultilineRanges = newMultiline
            previousFoldSectionRanges = newFolds

            // Incremental invalidation: only full-invalidate when multiline blocks/folds structurally changed
            let structuralChange = (oldMultiline.count != newMultiline.count) || (oldFolds.count != newFolds.count) || !contentDelegate.foldedKeys.isEmpty
            if structuralChange {
                refreshDisplayAttributes()
            } else {
                let ns = string as NSString
                let maxLen = ns.length
                if maxLen > 0 {
                    let editBase = pendingEditedRange ?? sel
                    let clamped = NSRange(
                        location: min(max(0, editBase.location), maxLen),
                        length: min(max(0, editBase.length), max(0, maxLen - min(max(0, editBase.location), maxLen)))
                    )
                    var dirty = ns.lineRange(for: clamped)
                    let selClamped = NSRange(location: min(sel.location, maxLen), length: min(sel.length, max(0, maxLen - min(sel.location, maxLen))))
                    dirty = NSUnionRange(dirty, ns.lineRange(for: selClamped))
                    for span in contentDelegate.multilineBlockSpans {
                        if NSIntersectionRange(span.range, dirty).length > 0 {
                            dirty = NSUnionRange(dirty, span.range)
                        }
                    }
                    refreshDisplayAttributes(in: dirty)
                }
            }
            pendingEditedRange = nil

            onTextChanged?(string, contentDelegate.parsedDocument)
            onSelectionChanged?(sel)
            updateActiveHeading(at: sel.location)
            evaluateAutocompleteTrigger()
        }
    }

    public override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)

        let sel = selectedRange()
        contentDelegate.isMouseDragging = stillSelectingFlag
        contentDelegate.activeSelection = sel
        contentDelegate.isMarkedTextActive = hasMarkedText()

        // Skip index-dependent work during programmatic loads or when AppKit updates selection before didChangeText rebuilds index
        guard !isProgrammaticUpdate,
              !stillSelectingFlag,
              !hasMarkedText(),
              (string as NSString).length == contentDelegate.indexedUTF16Length else {
            return
        }

        if let win = window {
            contentDelegate.isEditorFocused = (win.firstResponder === self)
        } else {
            // Headless unit tests place selections directly without an attached NSWindow.
            contentDelegate.isEditorFocused = true
        }

        let hiddenChanged = contentDelegate.recomputeHiddenTableFollowers(text: string, doc: contentDelegate.parsedDocument)
        // Auto-unfold if caret lands inside a folded section
        let blocking = contentDelegate.foldKeysContaining(location: sel.location)
        if !blocking.isEmpty {
            for key in blocking {
                contentDelegate.foldedKeys.remove(key)
                onToggleFold?(key, false)
            }
            contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: string)
            refreshDisplayAttributes()
        } else if hiddenChanged {
            refreshDisplayAttributes()
        } else {
            // Refresh old & new lines PLUS any multi-line blocks (tables, math, mermaid, code, callouts) touched,
            // as well as empty lines whose caret height transitions when the caret enters/leaves.
            let ns = string as NSString
            let maxLen = ns.length
            if maxLen > 0 {
                let oldClamped = NSRange(location: min(previousRevealedRange.location, maxLen), length: min(previousRevealedRange.length, max(0, maxLen - min(previousRevealedRange.location, maxLen))))
                let newClamped = NSRange(location: min(sel.location, maxLen), length: min(sel.length, max(0, maxLen - min(sel.location, maxLen))))
                let oldLine = ns.lineRange(for: oldClamped)
                let newLine = ns.lineRange(for: newClamped)
                let touchesEmptyLine = (oldLine.length <= 1) || (newLine.length <= 1)
                if typography.markupMode == .hide || touchesEmptyLine {
                    var dirty = NSUnionRange(oldLine, newLine)
                    for span in contentDelegate.multilineBlockSpans {
                        if NSIntersectionRange(span.range, oldLine).length > 0
                            || NSIntersectionRange(span.range, newLine).length > 0
                            || (oldClamped.location >= span.range.location && oldClamped.location <= NSMaxRange(span.range))
                            || (newClamped.location >= span.range.location && newClamped.location <= NSMaxRange(span.range)) {
                            dirty = NSUnionRange(dirty, span.range)
                        }
                    }
                    refreshDisplayAttributes(in: dirty)
                }
            }
        }

        previousRevealedRange = sel
        onSelectionChanged?(sel)
        updateActiveHeading(at: sel.location)
        evaluateAutocompleteTrigger()

        if typography.typewriterMode {
            centerCaretVertically()
        }
    }

    private func updateActiveHeading(at utf16Location: Int) {
        let headings = contentDelegate.parsedDocument.headings
        var active: String? = nil
        for h in headings {
            if h.range.location <= utf16Location {
                active = h.id
            } else {
                break
            }
        }
        if active != lastActiveHeadingID {
            lastActiveHeadingID = active
            onActiveHeadingChanged?(active)
        }
    }

    // MARK: - Clean Raw Markdown Clipboard (supports multi-selection Cut/Copy!)

    public func selectedRawMarkdown() -> String {
        let ns = string as NSString
        let maxLen = ns.length
        return selectedRanges
            .map(\.rangeValue)
            .filter { $0.length > 0 && $0.location >= 0 && NSMaxRange($0) <= maxLen }
            .map { ns.substring(with: $0) }
            .joined(separator: "\n")
    }

    public override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let rawMarkdown = selectedRawMarkdown()
        guard !rawMarkdown.isEmpty else {
            return super.writeSelection(to: pboard, types: types)
        }
        pboard.clearContents()
        pboard.setString(rawMarkdown, forType: .string)
        return true
    }

    // MARK: - Vim Block Cursor Rendering (Zero Status Bar Chrome)

    public override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard vimModeEnabled && vimEngine.cursorStyle == .block else {
            super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
            return
        }
        let blockRect = vimBlockCursorRect(for: rect)
        if flag {
            let accent = NSColor.fromHex(theme.palette.accent)
            accent.withAlphaComponent(0.35).setFill()
            let path = NSBezierPath(roundedRect: blockRect, xRadius: 1.5, yRadius: 1.5)
            path.fill()
            accent.withAlphaComponent(0.8).setStroke()
            path.lineWidth = 1.0
            path.stroke()
        } else {
            setNeedsDisplay(blockRect.insetBy(dx: -2, dy: -2), avoidAdditionalLayout: true)
        }
    }

    public override func setNeedsDisplay(_ invalidRect: NSRect, avoidAdditionalLayout flag: Bool) {
        if vimModeEnabled && vimEngine.cursorStyle == .block && invalidRect.width <= 4 {
            let expanded = NSRect(
                x: invalidRect.origin.x - 2,
                y: invalidRect.origin.y - 2,
                width: max(invalidRect.width, 20),
                height: invalidRect.height + 4
            )
            super.setNeedsDisplay(expanded, avoidAdditionalLayout: flag)
        } else {
            super.setNeedsDisplay(invalidRect, avoidAdditionalLayout: flag)
        }
    }

    private func vimBlockCursorRect(for rect: NSRect) -> NSRect {
        let font = EngramFonts.font(named: typography.bodyFontName, size: CGFloat(typography.fontSize))
        let ns = string as NSString
        let loc = selectedRange().location
        var charWidth: CGFloat = ("n" as NSString).size(withAttributes: [.font: font]).width
        if loc >= 0 && loc < ns.length {
            let u = ns.character(at: loc)
            if u != 0x0A && u != 0x0D && u != 0x09 {
                let ch = ns.substring(with: NSRange(location: loc, length: 1))
                let measured = (ch as NSString).size(withAttributes: [.font: font]).width
                if measured > 0 {
                    charWidth = measured
                }
            }
        }
        let blockW = max(8, min(20, ceil(charWidth)))
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: blockW, height: rect.height)
    }

    // MARK: - Image / File / Smart URL / Rich-Text Paste & Drag-Drop

    public override func paste(_ sender: Any?) {
        guard !isNoteReadOnly else { return }
        if handleCustomPaste(from: NSPasteboard.general) {
            return
        }
        super.paste(sender)
    }

    /// Handles Finder file URLs, paste-URL-onto-selection, HTML/RTF → clean Markdown conversion,
    /// and raw image paste from an `NSPasteboard`. Returns `true` when handled, or `false` for plain-text paste.
    @discardableResult
    internal func handleCustomPaste(from pb: NSPasteboard) -> Bool {
        guard !isNoteReadOnly else { return true }
        let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let plainString = pb.string(forType: .string)
        let htmlString = pb.string(forType: .html) ?? pb.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) }
        let rtfData = pb.data(forType: .rtf)
        let image = (plainString == nil && htmlString == nil && rtfData == nil) ? NSImage(pasteboard: pb) : nil
        return handleCustomPaste(
            fileURLs: fileURLs,
            plainString: plainString,
            htmlString: htmlString,
            rtfData: rtfData,
            image: image
        )
    }

    @discardableResult
    internal func handleCustomPaste(
        fileURLs: [URL] = [],
        plainString: String? = nil,
        htmlString: String? = nil,
        rtfData: Data? = nil,
        image: NSImage? = nil
    ) -> Bool {
        guard !isNoteReadOnly else { return true }

        // 1. File URLs pasted from Finder
        if !fileURLs.isEmpty {
            onAttachFiles?(fileURLs)
            return true
        }

        // 2. Paste URL onto non-empty selection -> [selected](url)
        let sel = selectedRange()
        if sel.length > 0,
           let plainString,
           let urlEdit = TextOperations.pasteURLOntoSelection(urlString: plainString, in: string, selection: sel) {
            applyTextEdit(urlEdit)
            return true
        }

        // 3. Rich HTML or RTF -> clean Markdown (leaving Cmd+Shift+V pasteAsPlainText untouched)
        if let richMarkdown = extractRichTextMarkdown(htmlString: htmlString, rtfData: rtfData, plainString: plainString) {
            let newCaret = sel.location + (richMarkdown as NSString).length
            applyTextEdit(TextEdit(
                replaceRange: sel,
                replacement: richMarkdown,
                newSelection: NSRange(location: newCaret, length: 0)
            ))
            return true
        }

        // 4. Raw PNG or TIFF image pasted from screenshot / browser (only if no plain text is preferred)
        if plainString == nil, let img = image {
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                onAttachImageData?(png, "image.png")
                return true
            }
        }

        return false
    }

    private func extractRichTextMarkdown(htmlString: String?, rtfData: Data?, plainString: String?) -> String? {
        // Prefer direct HTML when present with genuine structural/semantic markup
        if let html = htmlString, !html.isEmpty, Self.hasStructuralHTML(html) {
            let converted = TextOperations.richTextToMarkdown(html: html)
            if !converted.isEmpty {
                let normalizedPlain = plainString?.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalizedPlain == nil || converted != normalizedPlain {
                    return converted
                }
            }
        }

        // Fallback to RTF -> semantic HTML -> clean Markdown (e.g. Apple Notes / TextEdit)
        if let rtfData,
           let attr = NSAttributedString(rtf: rtfData, documentAttributes: nil),
           let semanticHTML = Self.semanticHTML(from: attr) {
            let converted = TextOperations.richTextToMarkdown(html: semanticHTML)
            if !converted.isEmpty {
                let normalizedPlain = plainString?.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalizedPlain == nil || converted != normalizedPlain {
                    return converted
                }
            }
        }

        return nil
    }

    private static func hasStructuralHTML(_ html: String) -> Bool {
        let pattern = #"(<(?:h[1-6]|strong|b|em|i|del|s|strike|a|ul|ol|li|blockquote|pre|code|hr)\b|font-weight\s*:\s*(?:bold|[6-9]00)|font-style\s*:\s*italic)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        return regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)) != nil
    }

    private static func semanticHTML(from attr: NSAttributedString) -> String? {
        guard attr.length > 0 else { return nil }
        var hasSemanticFormatting = false
        var out = ""

        func escapeHTML(_ text: String) -> String {
            text
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }

        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
            let rawText = (attr.string as NSString).substring(with: range)
            var chunk = escapeHTML(rawText).replacingOccurrences(of: "\n", with: "<br>")

            if let font = attrs[.font] as? NSFont {
                let traits = NSFontManager.shared.traits(of: font)
                if traits.contains(.boldFontMask) {
                    chunk = "<strong>\(chunk)</strong>"
                    hasSemanticFormatting = true
                }
                if traits.contains(.italicFontMask) {
                    chunk = "<em>\(chunk)</em>"
                    hasSemanticFormatting = true
                }
            }
            if let strike = attrs[.strikethroughStyle] as? Int, strike != 0 {
                chunk = "<del>\(chunk)</del>"
                hasSemanticFormatting = true
            }
            if let linkVal = attrs[.link] {
                let urlStr: String?
                if let u = linkVal as? URL {
                    urlStr = u.absoluteString
                } else if let s = linkVal as? String {
                    urlStr = s
                } else {
                    urlStr = nil
                }
                if let urlStr, !urlStr.isEmpty {
                    chunk = "<a href=\"\(escapeHTML(urlStr))\">\(chunk)</a>"
                    hasSemanticFormatting = true
                }
            }
            out += chunk
        }

        guard hasSemanticFormatting else { return nil }
        return "<p>\(out)</p>"
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !isNoteReadOnly else { return [] }
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !isNoteReadOnly else { return false }
        if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onAttachFiles?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    // MARK: - Keyboard Handling

    public override func keyDown(with event: NSEvent) {
        // Never intercept keys during active IME composition (CJK / dead keys)
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        // Mask ONLY user modifiers (excludes arrow-key .function/.numericPad and .capsLock flags!)
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers

        // 1. Caret-anchored Autocomplete keyboard navigation (↑ / ↓ / Return / Tab / Esc)
        if isAutocompleteOpen && mods.isEmpty {
            switch event.keyCode {
            case 126: // Up arrow
                if onAutocompleteKeyCommand?(.moveUp) == true { return }
            case 125: // Down arrow
                if onAutocompleteKeyCommand?(.moveDown) == true { return }
            case 36, 76, 48: // Return / Enter / Tab
                if onAutocompleteKeyCommand?(.accept) == true { return }
            case 53: // Escape
                if onAutocompleteKeyCommand?(.dismiss) == true { return }
            default:
                break
            }
        }

        // 1b. Vim modal editing engine (non-Command, non-Option, non-IME keys)
        if vimModeEnabled {
            let isEscape = (event.keyCode == 53)
            let hasCmdOrCtrl = mods.contains(.command) || mods.contains(.control)
            let keyStr = event.characters ?? ""
            if isEscape || (!hasCmdOrCtrl && !mods.contains(.option)) {
                let isFunctionKey: Bool = {
                    guard !isEscape, let scalar = keyStr.unicodeScalars.first else { return false }
                    return scalar.value >= 0xF700 && scalar.value <= 0xF8FF
                }()
                if !isFunctionKey {
                    if handleVimKey(keyStr, isEscape: isEscape, hasCommandOrControl: hasCmdOrCtrl) {
                        return
                    }
                }
            }
        }

        // 2. Editor formatting & navigation shortcuts (layout-independent charactersIgnoringModifiers for punctuation)
        // Cmd+. -> Toggle Todo
        if mods == .command && chars == "." {
            toggleTaskOnCurrentLine()
            return
        }

        // Cmd+' -> Toggle Fold at Selection
        if mods == .command && chars == "'" {
            toggleFoldAtSelection()
            return
        }

        // Cmd+Return -> End Editing (or toggle task if on a task line for convenience)
        if mods == .command && (event.keyCode == 36 || event.keyCode == 76) {
            window?.makeFirstResponder(nil)
            return
        }

        // Option+Cmd+Up / Down -> Move Lines
        if mods == [.option, .command] && event.keyCode == 126 {
            if let edit = TextOperations.moveLines(in: string, selection: selectedRange(), up: true) {
                applyTextEdit(edit)
            }
            return
        }
        if mods == [.option, .command] && event.keyCode == 125 {
            if let edit = TextOperations.moveLines(in: string, selection: selectedRange(), up: false) {
                applyTextEdit(edit)
            }
            return
        }

        // Option+Cmd+Right / Left -> Shift Indent
        if mods == [.option, .command] && event.keyCode == 124 {
            applyTextEdit(TextOperations.indentLines(in: string, selection: selectedRange(), outdent: false))
            return
        }
        if mods == [.option, .command] && event.keyCode == 123 {
            applyTextEdit(TextOperations.indentLines(in: string, selection: selectedRange(), outdent: true))
            return
        }

        // Table Row/Column shortcuts: ⌃⌘↓ add row, ⌃⌘→ add col, ⌃⌘⌫ delete row, ⌃⇧⌘⌫ delete col
        if mods == [.control, .command] && event.keyCode == 125 {
            mutateTable(.addRowBelow)
            return
        }
        if mods == [.control, .command] && event.keyCode == 124 {
            mutateTable(.addColumnAfter)
            return
        }
        if mods == [.control, .command] && event.keyCode == 51 {
            mutateTable(.deleteRow)
            return
        }
        if mods == [.control, .shift, .command] && event.keyCode == 51 {
            mutateTable(.deleteColumn)
            return
        }

        // Shift+Return -> Indented soft continuation
        if mods == .shift && (event.keyCode == 36 || event.keyCode == 76) {
            let edit = TextOperations.handleShiftReturn(in: string, selection: selectedRange())
            applyTextEdit(edit)
            return
        }

        super.keyDown(with: event)
    }

    @discardableResult
    public func handleVimKey(
        _ key: String,
        isEscape: Bool = false,
        hasCommandOrControl: Bool = false
    ) -> Bool {
        let action = vimEngine.handleKey(
            key,
            isEscape: isEscape,
            hasCommandOrControl: hasCommandOrControl,
            in: string,
            selection: selectedRange()
        )
        return executeVimAction(action)
    }

    @discardableResult
    private func executeVimAction(_ action: VimAction) -> Bool {
        let maxLen = (string as NSString).length
        switch action {
        case let .moveCursor(range):
            let loc = min(max(0, range.location), maxLen)
            let clamped = NSRange(location: loc, length: 0)
            setSelectedRange(clamped)
            scrollRangeToVisible(clamped)
            needsDisplay = true
            return true

        case let .setSelection(range):
            let loc = min(max(0, range.location), maxLen)
            let len = min(max(0, range.length), maxLen - loc)
            let clamped = NSRange(location: loc, length: len)
            setSelectedRange(clamped)
            scrollRangeToVisible(clamped)
            needsDisplay = true
            return true

        case let .edit(edit):
            if !isNoteReadOnly {
                applyTextEdit(edit)
            }
            needsDisplay = true
            return true

        case let .enterMode(mode):
            if mode == .normal {
                let sel = selectedRange()
                if sel.length > 0 {
                    setSelectedRange(NSRange(location: min(sel.location, maxLen), length: 0))
                }
            }
            needsDisplay = true
            return true

        case let .yank(text):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            let sel = selectedRange()
            if sel.length > 0 {
                setSelectedRange(NSRange(location: min(sel.location, maxLen), length: 0))
            }
            needsDisplay = true
            return true

        case .undo:
            if !isNoteReadOnly {
                undoManager?.undo()
            }
            needsDisplay = true
            return true

        case .openSearch:
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
            return true

        case .none:
            return true

        case .passThrough:
            return false
        }
    }

    public override func insertNewline(_ sender: Any?) {
        if !hasMarkedText(),
           let edit = TextOperations.handleReturn(in: string, selection: selectedRange()) {
            applyTextEdit(edit)
            return
        }
        super.insertNewline(sender)
    }

    public override func insertTab(_ sender: Any?) {
        if !hasMarkedText() {
            if let tableEdit = TableOperations.navigateCell(in: string, doc: contentDelegate.parsedDocument, at: selectedRange().location, backwards: false) {
                applyTextEdit(tableEdit)
                return
            }
            let edit = TextOperations.indentLines(in: string, selection: selectedRange(), outdent: false)
            applyTextEdit(edit)
            return
        }
        super.insertTab(sender)
    }

    public override func insertBacktab(_ sender: Any?) {
        if !hasMarkedText() {
            if let tableEdit = TableOperations.navigateCell(in: string, doc: contentDelegate.parsedDocument, at: selectedRange().location, backwards: true) {
                applyTextEdit(tableEdit)
                return
            }
            let edit = TextOperations.indentLines(in: string, selection: selectedRange(), outdent: true)
            applyTextEdit(edit)
            return
        }
        super.insertBacktab(sender)
    }

    // MARK: - Mouse Clicking (Checkboxes, Fold Chevrons, Links, Tags, Footnotes)

    public override func mouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let textPoint = CGPoint(x: localPoint.x - textContainerOrigin.x, y: localPoint.y - textContainerOrigin.y)

        // 1. Viewport-bounded gutter & block hit testing (mutates AFTER enumeration!)
        if let tlm = textLayoutManager {
            enum PendingClickAction {
                case headingMenu(level: Int, title: String, lineStartUTF16: Int, fold: (key: String, isFolded: Bool)?, anchor: NSPoint)
                case toggleFold(key: String, nextFolded: Bool)
                case toggleTask(lineStartUTF16: Int)
                case copyCodeBlock(contentRange: NSRange)
                case calloutMenu(current: CalloutKind, headerRange: NSRange, anchor: NSPoint)
            }
            var pendingAction: PendingClickAction?
            let startLoc = tlm.textViewportLayoutController.viewportRange?.location ?? tlm.documentRange.location
            tlm.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { frag in
                let frame = frag.layoutFragmentFrame
                if frame.minY > textPoint.y + 8 {
                    return false
                }
                guard let engramFrag = frag as? EngramLayoutFragment else { return true }
                let origin = frame.origin

                if let badgeRect = engramFrag.headingBadgeRect(inFragmentOrigin: origin), badgeRect.contains(textPoint),
                   let heading = engramFrag.decoration.headingBadge {
                    let menuPoint = NSPoint(x: badgeRect.minX + textContainerOrigin.x, y: badgeRect.maxY + textContainerOrigin.y + 2)
                    pendingAction = .headingMenu(
                        level: heading.level,
                        title: heading.title,
                        lineStartUTF16: heading.lineStartUTF16,
                        fold: engramFrag.decoration.foldControl,
                        anchor: menuPoint
                    )
                    return false
                }

                if let foldRect = engramFrag.foldChevronRect(inFragmentOrigin: origin), foldRect.contains(textPoint),
                   let fold = engramFrag.decoration.foldControl {
                    pendingAction = .toggleFold(key: fold.key, nextFolded: !fold.isFolded)
                    return false
                }

                if let boxRect = engramFrag.checkboxRect(inFragmentOrigin: origin), boxRect.contains(textPoint),
                   let task = engramFrag.decoration.taskState {
                    pendingAction = .toggleTask(lineStartUTF16: task.lineStartUTF16)
                    return false
                }

                if let copyRect = engramFrag.codeCopyButtonRect(inFragmentOrigin: origin), copyRect.contains(textPoint),
                   let contentRange = engramFrag.decoration.codeBlockContentRange {
                    pendingAction = .copyCodeBlock(contentRange: contentRange)
                    return false
                }

                if let calloutRect = engramFrag.calloutHeaderRect(inFragmentOrigin: origin), calloutRect.contains(textPoint),
                   let kind = engramFrag.decoration.calloutKind,
                   let headerRange = engramFrag.decoration.calloutHeaderRange {
                    let menuPoint = NSPoint(x: calloutRect.minX + textContainerOrigin.x, y: calloutRect.maxY + textContainerOrigin.y + 2)
                    pendingAction = .calloutMenu(current: kind, headerRange: headerRange, anchor: menuPoint)
                    return false
                }

                return frame.maxY < textPoint.y
            }

            switch pendingAction {
            case let .headingMenu(level, title, lineStart, fold, anchor):
                showHeadingBadgeMenu(level: level, title: title, lineStartUTF16: lineStart, fold: fold, at: anchor)
                return
            case let .toggleFold(key, nextState):
                if nextState {
                    contentDelegate.foldedKeys.insert(key)
                } else {
                    contentDelegate.foldedKeys.remove(key)
                }
                contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: string)
                refreshDisplayAttributes()
                onToggleFold?(key, nextState)
                return
            case let .toggleTask(lineStart):
                let prevSel = selectedRange()
                let edit = TextOperations.toggleTask(in: string, at: lineStart, autoSortCompleted: typography.autoSortCompletedTodos)
                let delta = (edit.replacement as NSString).length - edit.replaceRange.length
                let adjustedLoc: Int
                if prevSel.location >= NSMaxRange(edit.replaceRange) {
                    adjustedLoc = max(0, prevSel.location + delta)
                } else {
                    adjustedLoc = prevSel.location
                }
                let preserved = TextEdit(
                    replaceRange: edit.replaceRange,
                    replacement: edit.replacement,
                    newSelection: NSRange(location: adjustedLoc, length: prevSel.length)
                )
                applyTextEdit(preserved)
                return
            case let .copyCodeBlock(contentRange):
                let ns = string as NSString
                if contentRange.location >= 0 && NSMaxRange(contentRange) <= ns.length {
                    let code = ns.substring(with: contentRange).trimmingCharacters(in: .newlines)
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(code, forType: .string)
                    onCodeBlockCopied?()
                }
                return
            case let .calloutMenu(current, headerRange, anchor):
                showCalloutSwitchMenu(current: current, headerRange: headerRange, at: anchor)
                return
            case nil:
                break
            }
        }

        // 2. Option+click (without Command) opens WikiLinks in a split pane;
        //    Cmd+click (or plain click in Read-Only mode) opens links, wiki links, embeds, tags, footnotes
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.option) && !mods.contains(.command) {
            let charIdx = characterIndexForInsertion(at: localPoint)
            if handleSpanClick(at: charIdx, openWikiInSplit: true) {
                return
            }
        } else if mods.contains(.command) || isNoteReadOnly {
            let charIdx = characterIndexForInsertion(at: localPoint)
            if handleSpanClick(at: charIdx, openWikiInSplit: false) {
                return
            }
        }

        super.mouseDown(with: event)
    }

    private func showHeadingBadgeMenu(
        level: Int,
        title: String,
        lineStartUTF16: Int,
        fold: (key: String, isFolded: Bool)?,
        at point: NSPoint
    ) {
        let menu = NSMenu()
        if let fold {
            let foldItem = NSMenuItem(
                title: fold.isFolded ? "Unfold Section" : "Fold Section",
                action: #selector(handleMenuClosure(_:)),
                keyEquivalent: ""
            )
            foldItem.target = self
            foldItem.representedObject = MenuActionBox { [weak self] in
                guard let self else { return }
                let nextState = !fold.isFolded
                if nextState { self.contentDelegate.foldedKeys.insert(fold.key) }
                else { self.contentDelegate.foldedKeys.remove(fold.key) }
                self.contentDelegate.updateFoldedKeys(self.contentDelegate.foldedKeys, text: self.string)
                self.refreshDisplayAttributes()
                self.onToggleFold?(fold.key, nextState)
            }
            menu.addItem(foldItem)
            menu.addItem(.separator())
        }

        if !isNoteReadOnly {
            for h in 1...6 {
                let item = NSMenuItem(title: "Heading \(h)", action: #selector(handleMenuClosure(_:)), keyEquivalent: "")
                item.state = (h == level) ? .on : .off
                item.target = self
                item.representedObject = MenuActionBox { [weak self] in
                    guard let self else { return }
                    let edit = TextOperations.applyBlockFormat(.heading(h), in: self.string, selection: NSRange(location: lineStartUTF16, length: 0))
                    self.applyTextEdit(edit)
                }
                menu.addItem(item)
            }
            let bodyItem = NSMenuItem(title: "Body Text", action: #selector(handleMenuClosure(_:)), keyEquivalent: "")
            bodyItem.target = self
            bodyItem.representedObject = MenuActionBox { [weak self] in
                guard let self else { return }
                let edit = TextOperations.applyBlockFormat(.heading(0), in: self.string, selection: NSRange(location: lineStartUTF16, length: 0))
                self.applyTextEdit(edit)
            }
            menu.addItem(bodyItem)
            menu.addItem(.separator())
        }

        let linkItem = NSMenuItem(title: "Copy Link to Heading", action: #selector(handleMenuClosure(_:)), keyEquivalent: "")
        linkItem.target = self
        linkItem.representedObject = MenuActionBox { [weak self] in
            self?.onCopyHeadingLink?(title)
        }
        menu.addItem(linkItem)
        menu.popUp(positioning: nil, at: point, in: self)
    }

    private func showCalloutSwitchMenu(current: CalloutKind, headerRange: NSRange, at point: NSPoint) {
        guard !isNoteReadOnly else { return }
        let menu = NSMenu()
        for kind in CalloutKind.allCases {
            let item = NSMenuItem(title: kind.displayTitle, action: #selector(handleMenuClosure(_:)), keyEquivalent: "")
            item.state = (kind == current) ? .on : .off
            item.target = self
            item.representedObject = MenuActionBox { [weak self] in
                guard let self, let edit = TextOperations.replaceCalloutKind(in: self.string, headerLineRange: headerRange, newKind: kind) else { return }
                self.applyTextEdit(edit)
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: point, in: self)
    }

    @objc private func handleMenuClosure(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuActionBox)?.action()
    }

    internal func handleSpanClick(at utf16Idx: Int, openWikiInSplit: Bool = false) -> Bool {
        let queryRange = NSRange(location: max(0, utf16Idx), length: 1)
        for span in contentDelegate.intersectingSpans(for: queryRange) {
            guard utf16Idx >= span.range.location && utf16Idx <= NSMaxRange(span.range) else { continue }
            switch span.kind {
            case let .wikiLink(note, heading, _):
                if openWikiInSplit {
                    onNavigate?(.openWikiLinkInSplit(noteTitle: note, heading: heading))
                } else {
                    onNavigate?(.openWikiLink(noteTitle: note, heading: heading))
                }
                return true
            case let .embed(targetNote, targetHeading):
                let title = targetNote.isEmpty ? nil : targetNote
                if openWikiInSplit {
                    onNavigate?(.openWikiLinkInSplit(noteTitle: title, heading: targetHeading))
                } else {
                    onNavigate?(.openWikiLink(noteTitle: title, heading: targetHeading))
                }
                return true
            case let .tag(path):
                guard !openWikiInSplit else { continue }
                onNavigate?(.openTag(path))
                return true
            case let .link(_, urlStr, _), let .bareURL(urlStr, _):
                guard !openWikiInSplit else { continue }
                if let url = URL(string: urlStr) {
                    onNavigate?(.openURL(url))
                    return true
                }
            case let .footnoteReference(id):
                guard !openWikiInSplit else { continue }
                onNavigate?(.jumpToFootnote(id: id))
                return true
            default:
                break
            }
        }
        return false
    }

    // MARK: - Spell-Check Suppression in Code, URLs & Markers

    public override func setSpellingState(_ value: Int, range charRange: NSRange) {
        for span in contentDelegate.intersectingSpans(for: charRange) {
            switch span.kind {
            case .codeBlock, .mermaidBlock, .inlineCode, .mathBlock, .inlineMath, .bareURL, .tag, .frontMatter:
                return
            default:
                break
            }
        }
        super.setSpellingState(value, range: charRange)
    }

    // MARK: - Typewriter Scrolling & Autocomplete Detection

    private func centerCaretVertically() {
        guard let scrollView = enclosingScrollView,
              let tlm = textLayoutManager,
              let tcs = textContentStorage,
              let loc = tcs.location(tcs.documentRange.location, offsetBy: min(selectedRange().location, (string as NSString).length)) else {
            return
        }
        let range = NSTextRange(location: loc)
        tlm.ensureLayout(for: range)
        if let frag = tlm.textLayoutFragment(for: loc) {
            let caretY = frag.layoutFragmentFrame.midY + textContainerOrigin.y
            let targetY = max(0, caretY - scrollView.contentSize.height * 0.45)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func anchorPointInScrollView(forScreenRect screenRect: CGRect) -> CGPoint {
        guard let window, let scrollView = enclosingScrollView else {
            return CGPoint(x: 48, y: 24)
        }
        let winRect = window.convertFromScreen(screenRect)
        let localRect = scrollView.convert(winRect, from: nil)
        let x = max(12, min(localRect.minX, max(12, scrollView.bounds.width - 276)))
        let yRaw = scrollView.isFlipped ? localRect.maxY + 4 : (scrollView.bounds.height - localRect.minY) + 4
        let y = max(8, min(yRaw, max(8, scrollView.bounds.height - 180)))
        return CGPoint(x: x, y: y)
    }

    private func evaluateAutocompleteTrigger() {
        let sel = selectedRange()
        guard sel.length == 0, !isNoteReadOnly else {
            onAutocompleteChanged?(nil)
            return
        }
        let ns = string as NSString
        guard sel.location <= ns.length else {
            onAutocompleteChanged?(nil)
            return
        }
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let prefixRange = NSRange(location: lineRange.location, length: sel.location - lineRange.location)
        let prefix = ns.substring(with: prefixRange)

        // Check `[[Note/heading` or `[[Note`
        if let openRange = prefix.range(of: "[[", options: .backwards) {
            let after = String(prefix[openRange.upperBound...])
            if !after.contains("]]") && !after.contains("\n") {
                let startOffset = lineRange.location + (String(prefix[..<openRange.lowerBound]) as NSString).length
                let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                let rect = firstRect(forCharacterRange: sel, actualRange: nil)
                let anchor = anchorPointInScrollView(forScreenRect: rect)
                if let slash = after.firstIndex(of: "/") {
                    let note = String(after[..<slash])
                    let headingQ = String(after[after.index(after: slash)...])
                    onAutocompleteChanged?(AutocompleteTrigger(kind: .wikiHeading(noteTitle: note), query: headingQ, replaceRange: replaceRange, screenRect: rect, anchorPoint: anchor))
                } else {
                    onAutocompleteChanged?(AutocompleteTrigger(kind: .wikiNote, query: after, replaceRange: replaceRange, screenRect: rect, anchorPoint: anchor))
                }
                return
            }
        }

        // Check `#tag` at word boundary (require at least 1 non-whitespace character after `#`
        // and never trigger for a line-start heading `# ` prefix)
        if let hashIdx = prefix.lastIndex(of: "#") {
            let before = hashIdx > prefix.startIndex ? prefix[prefix.index(before: hashIdx)] : " "
            let after = String(prefix[prefix.index(after: hashIdx)...])
            let isValidTagBoundary = (before == " " || before == "\t" || hashIdx == prefix.startIndex)
            let isHeadingPrefix = hashIdx == prefix.startIndex && (after.isEmpty || after.first?.isWhitespace == true)
            if isValidTagBoundary
                && !isHeadingPrefix
                && !after.isEmpty
                && !after.contains(where: \.isWhitespace)
                && !after.hasPrefix("#") {
                let startOffset = lineRange.location + (String(prefix[..<hashIdx]) as NSString).length
                let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                let rect = firstRect(forCharacterRange: sel, actualRange: nil)
                let anchor = anchorPointInScrollView(forScreenRect: rect)
                onAutocompleteChanged?(AutocompleteTrigger(kind: .tag, query: after, replaceRange: replaceRange, screenRect: rect, anchorPoint: anchor))
                return
            }
        }

        // Check `:emoji` (at least 2 chars after `:`)
        if let colonIdx = prefix.lastIndex(of: ":") {
            let before = colonIdx > prefix.startIndex ? prefix[prefix.index(before: colonIdx)] : " "
            let after = String(prefix[prefix.index(after: colonIdx)...])
            if (before == " " || before == "\t" || colonIdx == prefix.startIndex) && after.count >= 2 && after.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                let startOffset = lineRange.location + (String(prefix[..<colonIdx]) as NSString).length
                let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                let rect = firstRect(forCharacterRange: sel, actualRange: nil)
                let anchor = anchorPointInScrollView(forScreenRect: rect)
                onAutocompleteChanged?(AutocompleteTrigger(kind: .emoji, query: after, replaceRange: replaceRange, screenRect: rect, anchorPoint: anchor))
                return
            }
        }

        onAutocompleteChanged?(nil)
    }
}

private final class MenuActionBox: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
}

/// SwiftUI `NSViewRepresentable` wrapper around `EngramTextView`.
/// Strictly follows the rule that `updateNSView` NEVER resets text or selection while editing the same note!
public struct EngramMarkdownEditor: NSViewRepresentable {
    public var noteID: String
    public var externalRevision: Int
    public var initialText: String
    public var initialFoldedKeys: Set<String>
    public var theme: EngramTheme
    public var typography: TypographySettings
    public var isReadOnly: Bool
    public var vimModeEnabled: Bool
    public var isAutocompleteOpen: Bool
    public var searchHighlightTerms: [String]
    public var editorController: EngramEditorController
    public var attachmentResolver: ((String) -> ResolvedInlineAttachment?)?
    public var embedResolver: ((String, String?) -> (title: String, previewMarkdown: String)?)?
    public var onCommitSketchUpdate: (@MainActor @Sendable (String, SketchDocument) -> Void)?
    public var onTextChanged: (String, ParsedDocument) -> Void
    public var onNavigate: (EditorNavigationEvent) -> Void
    public var onToggleFold: (String, Bool) -> Void
    public var onAutocompleteChanged: (AutocompleteTrigger?) -> Void
    public var onAutocompleteKeyCommand: ((AutocompleteKeyCommand) -> Bool)?
    public var onActiveHeadingChanged: ((String?) -> Void)?
    public var onCopyHeadingLink: ((String) -> Void)?
    public var onCodeBlockCopied: (() -> Void)?
    public var onAttachFiles: (([URL]) -> Void)?
    public var onAttachImageData: ((Data, String) -> Void)?

    public init(
        noteID: String,
        externalRevision: Int = 0,
        initialText: String,
        initialFoldedKeys: Set<String> = [],
        theme: EngramTheme,
        typography: TypographySettings,
        isReadOnly: Bool,
        vimModeEnabled: Bool = false,
        isAutocompleteOpen: Bool = false,
        searchHighlightTerms: [String] = [],
        editorController: EngramEditorController,
        attachmentResolver: ((String) -> ResolvedInlineAttachment?)? = nil,
        embedResolver: ((String, String?) -> (title: String, previewMarkdown: String)?)? = nil,
        onCommitSketchUpdate: (@MainActor @Sendable (String, SketchDocument) -> Void)? = nil,
        onTextChanged: @escaping (String, ParsedDocument) -> Void,
        onNavigate: @escaping (EditorNavigationEvent) -> Void,
        onToggleFold: @escaping (String, Bool) -> Void,
        onAutocompleteChanged: @escaping (AutocompleteTrigger?) -> Void,
        onAutocompleteKeyCommand: ((AutocompleteKeyCommand) -> Bool)? = nil,
        onActiveHeadingChanged: ((String?) -> Void)? = nil,
        onCopyHeadingLink: ((String) -> Void)? = nil,
        onCodeBlockCopied: (() -> Void)? = nil,
        onAttachFiles: (([URL]) -> Void)? = nil,
        onAttachImageData: ((Data, String) -> Void)? = nil
    ) {
        self.noteID = noteID
        self.externalRevision = externalRevision
        self.initialText = initialText
        self.initialFoldedKeys = initialFoldedKeys
        self.theme = theme
        self.typography = typography
        self.isReadOnly = isReadOnly
        self.vimModeEnabled = vimModeEnabled
        self.isAutocompleteOpen = isAutocompleteOpen
        self.searchHighlightTerms = searchHighlightTerms
        self.editorController = editorController
        self.attachmentResolver = attachmentResolver
        self.embedResolver = embedResolver
        self.onCommitSketchUpdate = onCommitSketchUpdate
        self.onTextChanged = onTextChanged
        self.onNavigate = onNavigate
        self.onToggleFold = onToggleFold
        self.onAutocompleteChanged = onAutocompleteChanged
        self.onAutocompleteKeyCommand = onAutocompleteKeyCommand
        self.onActiveHeadingChanged = onActiveHeadingChanged
        self.onCopyHeadingLink = onCopyHeadingLink
        self.onCodeBlockCopied = onCodeBlockCopied
        self.onAttachFiles = onAttachFiles
        self.onAttachImageData = onAttachImageData
    }

    public final class Coordinator {
        var loadedNoteID: String = ""
        var loadedExternalRevision: Int = 0
        weak var textView: EngramTextView?
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let (scrollView, textView) = EngramTextView.makeScrollableEditor()
        context.coordinator.textView = textView
        context.coordinator.loadedNoteID = noteID
        context.coordinator.loadedExternalRevision = externalRevision
        editorController.attach(textView)

        textView.attachmentResolver = attachmentResolver
        textView.embedResolver = embedResolver
        textView.onCommitSketchUpdate = onCommitSketchUpdate
        textView.theme = theme
        textView.typography = typography
        textView.isNoteReadOnly = isReadOnly
        textView.vimModeEnabled = vimModeEnabled
        textView.isAutocompleteOpen = isAutocompleteOpen
        textView.onTextChanged = onTextChanged
        textView.onNavigate = onNavigate
        textView.onToggleFold = onToggleFold
        textView.onAutocompleteChanged = onAutocompleteChanged
        textView.onAutocompleteKeyCommand = onAutocompleteKeyCommand
        textView.onActiveHeadingChanged = onActiveHeadingChanged
        textView.onCopyHeadingLink = onCopyHeadingLink
        textView.onCodeBlockCopied = onCodeBlockCopied
        textView.onAttachFiles = onAttachFiles
        textView.onAttachImageData = onAttachImageData
        textView.loadDocument(text: initialText, foldedKeys: initialFoldedKeys, resetUndo: true)
        textView.setSearchHighlights(terms: searchHighlightTerms)
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        editorController.attach(textView)
        textView.attachmentResolver = attachmentResolver
        textView.embedResolver = embedResolver
        textView.onCommitSketchUpdate = onCommitSketchUpdate
        textView.isAutocompleteOpen = isAutocompleteOpen
        textView.onTextChanged = onTextChanged
        textView.onNavigate = onNavigate
        textView.onToggleFold = onToggleFold
        textView.onAutocompleteChanged = onAutocompleteChanged
        textView.onAutocompleteKeyCommand = onAutocompleteKeyCommand
        textView.onActiveHeadingChanged = onActiveHeadingChanged
        textView.onCopyHeadingLink = onCopyHeadingLink
        textView.onCodeBlockCopied = onCodeBlockCopied
        textView.onAttachFiles = onAttachFiles
        textView.onAttachImageData = onAttachImageData

        if textView.theme != theme {
            textView.theme = theme
        }
        if textView.typography != typography {
            textView.typography = typography
        }
        if textView.isNoteReadOnly != isReadOnly {
            textView.isNoteReadOnly = isReadOnly
        }
        if textView.vimModeEnabled != vimModeEnabled {
            textView.vimModeEnabled = vimModeEnabled
        }
        if context.coordinator.loadedNoteID != noteID || context.coordinator.loadedExternalRevision != externalRevision {
            let switchedNote = context.coordinator.loadedNoteID != noteID
            context.coordinator.loadedNoteID = noteID
            context.coordinator.loadedExternalRevision = externalRevision
            textView.loadDocument(text: initialText, foldedKeys: initialFoldedKeys, resetUndo: switchedNote)
        }
        textView.setSearchHighlights(terms: searchHighlightTerms)
    }
}

/// Imperative controller allowing SwiftUI toolbars, menus, TOC, and autocomplete popovers
/// to send formatting & navigation commands to the active `EngramTextView` without breaking state ownership.
@MainActor
public final class EngramEditorController {
    public weak var textView: EngramTextView?

    public init() {}

    public func attach(_ tv: EngramTextView) {
        self.textView = tv
    }

    public func toggleInline(_ format: InlineFormat) {
        textView?.toggleInlineFormat(format)
    }

    public func applyBlock(_ format: BlockFormat) {
        textView?.applyBlockFormat(format)
    }

    public func toggleTask() {
        textView?.toggleTaskOnCurrentLine()
    }

    public func insertSnippet(_ text: String, caretOffsetFromEnd: Int = 0) {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        let newLoc = sel.location + (text as NSString).length - caretOffsetFromEnd
        tv.applyTextEdit(TextEdit(replaceRange: sel, replacement: text, newSelection: NSRange(location: max(0, newLoc), length: 0)))
    }

    public func applyCompletion(replaceRange: NSRange, insertion: String) {
        guard let tv = textView else { return }
        let endLoc = replaceRange.location + (insertion as NSString).length
        tv.applyTextEdit(TextEdit(replaceRange: replaceRange, replacement: insertion, newSelection: NSRange(location: endLoc, length: 0)))
    }

    public func scrollToRange(_ range: NSRange) {
        textView?.scrollToRange(range)
    }

    public func foldAllHeadings(_ fold: Bool) {
        textView?.toggleAllHeadingFolds(fold: fold)
    }

    public func toggleFoldAtSelection() {
        textView?.toggleFoldAtSelection()
    }

    public func insertLink() {
        textView?.insertLink()
    }

    public func insertWikiLink() {
        textView?.insertWikiLink()
    }

    public func insertFootnote() {
        textView?.insertFootnote()
    }

    public func mutateTable(_ mutation: TableOperations.RowColumnMutation) {
        textView?.mutateTable(mutation)
    }

    public func shiftIndent(outdent: Bool) {
        guard let tv = textView else { return }
        tv.applyTextEdit(TextOperations.indentLines(in: tv.string, selection: tv.selectedRange(), outdent: outdent))
    }

    public func moveLines(up: Bool) {
        guard let tv = textView,
              let edit = TextOperations.moveLines(in: tv.string, selection: tv.selectedRange(), up: up) else { return }
        tv.applyTextEdit(edit)
    }

    public func openFindBar(replace: Bool = false) {
        guard let tv = textView else { return }
        let item = NSMenuItem()
        item.tag = replace ? NSTextFinder.Action.showReplaceInterface.rawValue : NSTextFinder.Action.showFindInterface.rawValue
        tv.performTextFinderAction(item)
    }

    public func focusEditor() {
        guard let tv = textView else { return }
        if tv.window?.makeFirstResponder(tv) == true && !tv.contentDelegate.isEditorFocused {
            tv.contentDelegate.isEditorFocused = true
            tv.contentDelegate.recomputeHiddenTableFollowers(text: tv.string, doc: tv.contentDelegate.parsedDocument)
            tv.refreshDisplayAttributes()
        }
    }
}
#endif
