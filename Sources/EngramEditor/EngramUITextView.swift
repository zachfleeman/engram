#if os(iOS)
import UIKit
import SwiftUI
import EngramCore

/// Pure TextKit 2 `UITextView` subclass providing fluid live Markdown editing on iPhone & iPad:
/// identical Hide/Dim/Show rendering via `EngramTextContentStorageDelegate` & `EngramLayoutFragment`,
/// tappable checkboxes/folds/headings/links, custom keyboard accessory formatting bar,
/// and full iPad hardware keyboard shortcuts.
public final class EngramUITextView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    public let contentDelegate = EngramTextContentStorageDelegate()
    public var typography: TypographySettings = TypographySettings() {
        didSet {
            contentDelegate.typography = typography
            contentDelegate.recomputeHiddenTableFollowers(text: text ?? "", doc: contentDelegate.parsedDocument)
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
            inputAccessoryView = isNoteReadOnly ? nil : accessoryToolbarView
            reloadInputViews()
        }
    }
    public var vimModeEnabled: Bool = false
    public var isAutocompleteOpen: Bool = false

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
    public var onSelectionChanged: ((NSRange) -> Void)?
    public var onActiveHeadingChanged: ((String?) -> Void)?
    public var onCopyHeadingLink: ((String) -> Void)?
    public var onCodeBlockCopied: (() -> Void)?
    public var onAttachFiles: (([URL]) -> Void)?
    public var onAttachImageData: ((Data, String) -> Void)?
    public var onRequestSketch: (() -> Void)?
    public var onRequestAudio: (() -> Void)?
    public var onRequestAttachMedia: (() -> Void)?

    private var previousRevealedRange: NSRange = NSRange(location: 0, length: 0)
    private var lastActiveHeadingID: String? = nil
    private var previousMultilineRanges: [NSRange] = []
    private var previousFoldSectionRanges: [NSRange] = []
    private var isProgrammaticUpdate = false
    private var accessoryToolbarView: UIView?
    private weak var accessoryTopBorder: UIView?
    private weak var accessorySeparator: UIView?
    private var interactiveTapGesture: UITapGestureRecognizer?
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    public var textContentStorage: NSTextContentStorage? {
        textLayoutManager?.textContentManager as? NSTextContentStorage
    }

    public static func makeEditor() -> EngramUITextView {
        // Explicit pure TextKit 2 stack
        let textContentStorage = NSTextContentStorage()
        let textLayoutManager = NSTextLayoutManager()
        let textContainer = NSTextContainer(size: CGSize(width: 680, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textLayoutManager.textContainer = textContainer
        textContentStorage.addTextLayoutManager(textLayoutManager)

        let tv = EngramUITextView(frame: .zero, textContainer: textContainer)
        textContentStorage.delegate = tv.contentDelegate
        textLayoutManager.delegate = tv.contentDelegate
        tv.configureDefaults()
        return tv
    }

    private func configureDefaults() {
        delegate = self
        allowsEditingTextAttributes = false
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .yes
        autocorrectionType = .yes
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapGesture(_:)))
        tap.cancelsTouchesInView = true
        tap.delaysTouchesBegan = false
        tap.delegate = self
        addGestureRecognizer(tap)
        interactiveTapGesture = tap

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
            self.applyTextEdit(TextEdit(
                replaceRange: spanRange,
                replacement: "",
                newSelection: NSRange(location: spanRange.location, length: 0)
            ))
        }

        contentDelegate.onOpenEmbed = { [weak self] title, heading in
            self?.onNavigate?(.openWikiLink(noteTitle: title.isEmpty ? nil : title, heading: heading))
        }

        accessoryToolbarView = buildKeyboardAccessoryBar()
        inputAccessoryView = isNoteReadOnly ? nil : accessoryToolbarView

        applyThemeChrome()
        applyEditorSettings()
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            contentDelegate.isEditorFocused = true
            contentDelegate.activeSelection = selectedRange
            if !isProgrammaticUpdate {
                contentDelegate.recomputeHiddenTableFollowers(text: text ?? "", doc: contentDelegate.parsedDocument)
                refreshDisplayAttributes()
            }
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            contentDelegate.isEditorFocused = false
            if !isProgrammaticUpdate {
                contentDelegate.recomputeHiddenTableFollowers(text: text ?? "", doc: contentDelegate.parsedDocument)
                refreshDisplayAttributes()
            }
        }
        return ok
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateCenteredInsets()
    }

    public func updateCenteredInsets() {
        let w = bounds.width
        guard w > 0 else { return }
        let maxW = CGFloat(typography.maxLineWidth)
        let horizontal = max(w > 540 ? 44 : 34, floor((w - maxW) / 2))
        let bottomPad: CGFloat = max(140, bounds.height * 0.35)
        let desired = UIEdgeInsets(top: 18, left: horizontal, bottom: bottomPad, right: horizontal)
        let leftInsetChanged = abs(contentDelegate.containerLeftInset - horizontal) > 1
        contentDelegate.containerLeftInset = horizontal
        if abs(textContainerInset.left - desired.left) > 1 || abs(textContainerInset.bottom - desired.bottom) > 20 {
            textContainerInset = desired
            if leftInsetChanged {
                refreshDisplayAttributes()
            }
        }
    }

    private func applyThemeChrome() {
        let bg = UIColor.fromHex(theme.palette.editorBg)
        backgroundColor = bg
        tintColor = UIColor.fromHex(theme.palette.accent)
        overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        keyboardAppearance = theme.isDark ? .dark : .light
        typingAttributes = baseStorageAttributes()
        updateAccessoryBarTheme()
    }

    private func updateAccessoryBarTheme() {
        guard let bar = accessoryToolbarView else { return }
        bar.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        bar.backgroundColor = UIColor.fromHex(theme.palette.listBg)
        bar.tintColor = UIColor.fromHex(theme.palette.text)
        let hairline = UIColor.fromHex(theme.palette.hairline)
        accessoryTopBorder?.backgroundColor = hairline
        accessorySeparator?.backgroundColor = hairline
    }

    private func applyEditorSettings() {
        spellCheckingType = typography.spellCheckEnabled ? .yes : .no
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
            .foregroundColor: UIColor.fromHex(theme.palette.text),
            .paragraphStyle: para
        ]
    }

    public func loadDocument(text newText: String, foldedKeys: Set<String> = [], resetUndo: Bool = true) {
        isProgrammaticUpdate = true
        defer { isProgrammaticUpdate = false }

        let priorSelection = selectedRange
        let priorOffset = contentOffset

        let newLen = (newText as NSString).length
        let targetSel: NSRange
        if resetUndo {
            undoManager?.removeAllActions()
            if isFirstResponder {
                resignFirstResponder()
            }
            targetSel = NSRange(location: 0, length: 0)
        } else {
            let loc = min(max(0, priorSelection.location), newLen)
            let len = min(max(0, priorSelection.length), newLen - loc)
            targetSel = NSRange(location: loc, length: len)
        }

        // Update focus & selection BEFORE rebuilding document index so hidden frontmatter/tables
        // are never evaluated against the previous note's selection.
        contentDelegate.isEditorFocused = resetUndo ? false : isFirstResponder
        contentDelegate.activeSelection = targetSel
        previousRevealedRange = targetSel

        contentDelegate.clearAttachmentCache()
        contentDelegate.foldedKeys = foldedKeys
        contentDelegate.rebuildDocumentIndex(from: newText)
        previousMultilineRanges = contentDelegate.multilineBlockSpans.map(\.range)
        previousFoldSectionRanges = contentDelegate.parsedDocument.foldableSections.map(\.headerLineRange)

        let attrs = baseStorageAttributes()
        textContentStorage?.textStorage?.setAttributedString(NSAttributedString(string: newText, attributes: attrs))
        typingAttributes = attrs

        selectedRange = targetSel
        refreshDisplayAttributes()
        updateCenteredInsets()
        if resetUndo {
            setContentOffset(CGPoint(x: 0, y: -adjustedContentInset.top), animated: false)
        } else {
            setContentOffset(priorOffset, animated: false)
        }
        updateActiveHeading(at: targetSel.location)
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
        setNeedsDisplay()
    }

    public func applyTextEdit(_ edit: TextEdit) {
        guard !isNoteReadOnly else { return }
        let current = text ?? ""
        let nsLen = (current as NSString).length
        let safeRange = NSRange(
            location: min(max(0, edit.replaceRange.location), nsLen),
            length: min(max(0, edit.replaceRange.length), max(0, nsLen - min(max(0, edit.replaceRange.location), nsLen)))
        )

        // Register undo cleanly through UITextInput `replace(_:withText:)` when focused;
        // when unfocused (e.g. tapping a checkbox without opening the keyboard), mutate
        // `textContentStorage` directly so toggling never summons the software keyboard.
        if isFirstResponder,
           let startPos = position(from: beginningOfDocument, offset: safeRange.location),
           let endPos = position(from: startPos, offset: safeRange.length),
           let uiRange = textRange(from: startPos, to: endPos) {
            replace(uiRange, withText: edit.replacement)
        } else if let tcs = textContentStorage, let storage = tcs.textStorage {
            let previousText = (storage.string as NSString).substring(with: safeRange)
            let reverseRange = NSRange(location: safeRange.location, length: (edit.replacement as NSString).length)
            tcs.performEditingTransaction {
                storage.replaceCharacters(in: safeRange, with: edit.replacement)
            }
            undoManager?.registerUndo(withTarget: self) { target in
                target.applyTextEdit(TextEdit(
                    replaceRange: reverseRange,
                    replacement: previousText,
                    newSelection: safeRange
                ))
            }
            textViewDidChange(self)
        }

        if isFirstResponder {
            let updatedLen = ((text ?? "") as NSString).length
            let clampedLoc = min(max(0, edit.newSelection.location), updatedLen)
            let clampedLen = min(max(0, edit.newSelection.length), updatedLen - clampedLoc)
            selectedRange = NSRange(location: clampedLoc, length: clampedLen)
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
        let ns = (text ?? "") as NSString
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
        let maxLen = ((text ?? "") as NSString).length
        guard maxLen > 0 else { return }
        let loc = min(max(0, utf16Range.location), maxLen)
        let len = min(utf16Range.length, max(0, maxLen - loc))
        let clamped = NSRange(location: loc, length: len)

        let blockingFolds = contentDelegate.foldKeysContaining(location: clamped.location)
        if !blockingFolds.isEmpty {
            for k in blockingFolds {
                contentDelegate.foldedKeys.remove(k)
                onToggleFold?(k, false)
            }
            contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: text ?? "")
            refreshDisplayAttributes()
        }

        selectedRange = clamped
        scrollRangeToVisible(clamped)
    }

    // MARK: - Formatting Commands

    public func toggleInlineFormat(_ format: InlineFormat) {
        applyTextEdit(TextOperations.toggleInlineFormat(format, in: text ?? "", selection: selectedRange))
    }

    public func applyBlockFormat(_ format: BlockFormat) {
        applyTextEdit(TextOperations.applyBlockFormat(format, in: text ?? "", selection: selectedRange))
    }

    public func toggleTaskOnCurrentLine() {
        applyTextEdit(TextOperations.toggleTask(in: text ?? "", at: selectedRange.location, autoSortCompleted: typography.autoSortCompletedTodos))
    }

    public func toggleAllHeadingFolds(fold: Bool) {
        let keys = contentDelegate.allHeadingFoldKeys()
        for key in keys {
            if fold { contentDelegate.foldedKeys.insert(key) }
            else { contentDelegate.foldedKeys.remove(key) }
            onToggleFold?(key, fold)
        }
        contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: text ?? "")
        refreshDisplayAttributes()
    }

    public func toggleFoldAtSelection() {
        let selLoc = selectedRange.location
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
            contentDelegate.foldedKeys.insert(chosen.key)
        } else {
            contentDelegate.foldedKeys.remove(chosen.key)
        }
        contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: text ?? "")
        refreshDisplayAttributes()
        onToggleFold?(chosen.key, nextFolded)
    }

    public func insertLink() {
        applyTextEdit(TextOperations.insertMarkdownLink(in: text ?? "", selection: selectedRange))
    }

    public func insertWikiLink() {
        applyTextEdit(TextOperations.insertWikiLink(in: text ?? "", selection: selectedRange))
    }

    public func insertFootnote() {
        applyTextEdit(TextOperations.insertFootnote(in: text ?? "", selection: selectedRange, doc: contentDelegate.parsedDocument))
    }

    public func mutateTable(_ mutation: TableOperations.RowColumnMutation) {
        if let edit = TableOperations.mutateTable(doc: contentDelegate.parsedDocument, at: selectedRange.location, mutation: mutation) {
            applyTextEdit(edit)
        }
    }

    // MARK: - iPad Hardware Keyboard Shortcuts

    public override var keyCommands: [UIKeyCommand]? {
        var cmds = super.keyCommands ?? []
        guard !isNoteReadOnly else { return cmds }
        let pairs: [(String, UIKeyModifierFlags, Selector, String)] = [
            ("b", .command, #selector(cmdBold), "Bold"),
            ("i", .command, #selector(cmdItalic), "Italic"),
            ("u", .command, #selector(cmdUnderline), "Underline"),
            ("u", [.command, .shift], #selector(cmdStrike), "Strikethrough"),
            ("m", [.command, .shift], #selector(cmdHighlight), "Highlight"),
            ("c", [.command, .alternate], #selector(cmdInlineCode), "Inline Code"),
            ("k", .command, #selector(cmdLink), "Insert Link"),
            ("d", .command, #selector(cmdWikiLink), "Insert WikiLink"),
            ("t", .command, #selector(cmdTodo), "Todo"),
            (".", .command, #selector(cmdToggleTodo), "Toggle Todo"),
            ("l", .command, #selector(cmdBullet), "Bullet List"),
            ("l", [.command, .shift], #selector(cmdOrdered), "Numbered List"),
            ("'", .command, #selector(cmdToggleFold), "Toggle Fold")
        ]
        for (input, mods, sel, title) in pairs {
            let cmd = UIKeyCommand(input: input, modifierFlags: mods, action: sel)
            cmd.discoverabilityTitle = title
            cmds.append(cmd)
        }
        return cmds
    }

    @objc private func cmdBold() { toggleInlineFormat(.bold) }
    @objc private func cmdItalic() { toggleInlineFormat(.italic) }
    @objc private func cmdUnderline() { toggleInlineFormat(.underline) }
    @objc private func cmdStrike() { toggleInlineFormat(.strikethrough) }
    @objc private func cmdHighlight() { toggleInlineFormat(.highlight(.yellow)) }
    @objc private func cmdInlineCode() { toggleInlineFormat(.inlineCode) }
    @objc private func cmdLink() { insertLink() }
    @objc private func cmdWikiLink() { insertWikiLink() }
    @objc private func cmdTodo() { applyBlockFormat(.todoList) }
    @objc private func cmdToggleTodo() { toggleTaskOnCurrentLine() }
    @objc private func cmdBullet() { applyBlockFormat(.bulletList) }
    @objc private func cmdOrdered() { applyBlockFormat(.orderedList) }
    @objc private func cmdToggleFold() { toggleFoldAtSelection() }

    // MARK: - UITextViewDelegate

    public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard !isProgrammaticUpdate, markedTextRange == nil else { return true }
        // Smart Enter list / checklist continuation
        if replacement == "\n" {
            if let edit = TextOperations.handleReturn(in: text ?? "", selection: range) {
                applyTextEdit(edit)
                return false
            }
        }
        // Smart Tab indent / table cell navigation
        if replacement == "\t" {
            if let tableEdit = TableOperations.navigateCell(in: text ?? "", doc: contentDelegate.parsedDocument, at: range.location, backwards: false) {
                applyTextEdit(tableEdit)
                return false
            }
            applyTextEdit(TextOperations.indentLines(in: text ?? "", selection: range, outdent: false))
            return false
        }
        return true
    }

    public func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticUpdate else { return }
        contentDelegate.isMarkedTextActive = (markedTextRange != nil)
        guard markedTextRange == nil else { return }

        let currentText = text ?? ""
        let oldMultiline = previousMultilineRanges
        let oldFolds = previousFoldSectionRanges

        let sel = selectedRange
        contentDelegate.activeSelection = sel
        previousRevealedRange = sel

        contentDelegate.rebuildDocumentIndex(from: currentText)
        let newMultiline = contentDelegate.multilineBlockSpans.map(\.range)
        let newFolds = contentDelegate.parsedDocument.foldableSections.map(\.headerLineRange)
        previousMultilineRanges = newMultiline
        previousFoldSectionRanges = newFolds

        let structuralChange = (oldMultiline.count != newMultiline.count)
            || (oldFolds.count != newFolds.count)
            || !contentDelegate.foldedKeys.isEmpty
        if structuralChange {
            refreshDisplayAttributes()
        } else {
            let ns = currentText as NSString
            if ns.length > 0 {
                let clamped = NSRange(location: min(sel.location, ns.length), length: min(sel.length, max(0, ns.length - min(sel.location, ns.length))))
                var dirty = ns.lineRange(for: clamped)
                for span in contentDelegate.multilineBlockSpans where NSIntersectionRange(span.range, dirty).length > 0 {
                    dirty = NSUnionRange(dirty, span.range)
                }
                refreshDisplayAttributes(in: dirty)
            }
        }

        onTextChanged?(currentText, contentDelegate.parsedDocument)
        onSelectionChanged?(sel)
        updateActiveHeading(at: sel.location)
        evaluateAutocompleteTrigger()
    }

    public func textViewDidChangeSelection(_ textView: UITextView) {
        let sel = selectedRange
        contentDelegate.activeSelection = sel
        contentDelegate.isMarkedTextActive = (markedTextRange != nil)

        let currentText = text ?? ""
        guard !isProgrammaticUpdate,
              markedTextRange == nil,
              (currentText as NSString).length == contentDelegate.indexedUTF16Length else {
            return
        }

        if window != nil {
            contentDelegate.isEditorFocused = isFirstResponder
        }

        let hiddenChanged = contentDelegate.recomputeHiddenTableFollowers(text: currentText, doc: contentDelegate.parsedDocument)
        let blocking = contentDelegate.foldKeysContaining(location: sel.location)
        if !blocking.isEmpty {
            for key in blocking {
                contentDelegate.foldedKeys.remove(key)
                onToggleFold?(key, false)
            }
            contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: currentText)
            refreshDisplayAttributes()
        } else if hiddenChanged {
            refreshDisplayAttributes()
        } else {
            let ns = currentText as NSString
            let maxLen = ns.length
            if maxLen > 0 {
                let oldC = NSRange(location: min(previousRevealedRange.location, maxLen), length: min(previousRevealedRange.length, max(0, maxLen - min(previousRevealedRange.location, maxLen))))
                let newC = NSRange(location: min(sel.location, maxLen), length: min(sel.length, max(0, maxLen - min(sel.location, maxLen))))
                let oldLine = ns.lineRange(for: oldC)
                let newLine = ns.lineRange(for: newC)
                let touchesEmptyLine = (oldLine.length <= 1) || (newLine.length <= 1)
                if typography.markupMode == .hide || touchesEmptyLine {
                    var dirty = NSUnionRange(oldLine, newLine)
                    for span in contentDelegate.multilineBlockSpans {
                        if NSIntersectionRange(span.range, dirty).length > 0 {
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
    }

    private func updateActiveHeading(at utf16Location: Int) {
        var active: String? = nil
        for h in contentDelegate.parsedDocument.headings {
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

    private func evaluateAutocompleteTrigger() {
        let sel = selectedRange
        guard sel.length == 0, !isNoteReadOnly else {
            onAutocompleteChanged?(nil)
            return
        }
        let ns = (text ?? "") as NSString
        guard sel.location <= ns.length else {
            onAutocompleteChanged?(nil)
            return
        }
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let prefix = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))

        if let openRange = prefix.range(of: "[[", options: .backwards) {
            let after = String(prefix[openRange.upperBound...])
            if !after.contains("]]") && !after.contains("\n") {
                let startOffset = lineRange.location + (String(prefix[..<openRange.lowerBound]) as NSString).length
                let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                if let slash = after.firstIndex(of: "/") {
                    let note = String(after[..<slash])
                    let headingQ = String(after[after.index(after: slash)...])
                    onAutocompleteChanged?(AutocompleteTrigger(kind: .wikiHeading(noteTitle: note), query: headingQ, replaceRange: replaceRange, screenRect: .zero))
                } else {
                    onAutocompleteChanged?(AutocompleteTrigger(kind: .wikiNote, query: after, replaceRange: replaceRange, screenRect: .zero))
                }
                return
            }
        }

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
                onAutocompleteChanged?(AutocompleteTrigger(kind: .tag, query: after, replaceRange: replaceRange, screenRect: .zero))
                return
            }
        }

        if let colonIdx = prefix.lastIndex(of: ":") {
            let before = colonIdx > prefix.startIndex ? prefix[prefix.index(before: colonIdx)] : " "
            let after = String(prefix[prefix.index(after: colonIdx)...])
            if (before == " " || before == "\t" || colonIdx == prefix.startIndex) && after.count >= 2 && after.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                let startOffset = lineRange.location + (String(prefix[..<colonIdx]) as NSString).length
                let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                onAutocompleteChanged?(AutocompleteTrigger(kind: .emoji, query: after, replaceRange: replaceRange, screenRect: .zero))
                return
            }
        }

        onAutocompleteChanged?(nil)
    }

    // MARK: - Touch Hit-Testing (Checkboxes, Folds, Code Copy, Links)

    private enum PendingInteractiveTap {
        case toggleTask(lineStart: Int)
        case toggleFold(key: String, nextFolded: Bool)
        case copyCode(contentRange: NSRange)
        case cycleCallout(current: CalloutKind, headerRange: NSRange)
        case navigateSpan(offset: Int)
    }

    private func hitTestInteractiveTap(at pt: CGPoint) -> PendingInteractiveTap? {
        let textPoint = CGPoint(x: pt.x - textContainerInset.left, y: pt.y - textContainerInset.top)

        if let tlm = textLayoutManager {
            var action: PendingInteractiveTap?
            let startLoc = tlm.textViewportLayoutController.viewportRange?.location ?? tlm.documentRange.location
            tlm.enumerateTextLayoutFragments(from: startLoc, options: [.ensuresLayout]) { frag in
                let frame = frag.layoutFragmentFrame
                if frame.minY > textPoint.y + 20 { return false }
                guard let ef = frag as? EngramLayoutFragment else { return true }
                let origin = frame.origin

                if let box = ef.checkboxRect(inFragmentOrigin: origin), box.contains(textPoint),
                   let task = ef.decoration.taskState {
                    action = .toggleTask(lineStart: task.lineStartUTF16)
                    return false
                }
                if let foldRect = ef.foldChevronRect(inFragmentOrigin: origin), foldRect.contains(textPoint),
                   let fold = ef.decoration.foldControl {
                    action = .toggleFold(key: fold.key, nextFolded: !fold.isFolded)
                    return false
                }
                if let badgeRect = ef.headingBadgeRect(inFragmentOrigin: origin), badgeRect.contains(textPoint),
                   let fold = ef.decoration.foldControl {
                    action = .toggleFold(key: fold.key, nextFolded: !fold.isFolded)
                    return false
                }
                if let copyRect = ef.codeCopyButtonRect(inFragmentOrigin: origin), copyRect.contains(textPoint),
                   let range = ef.decoration.codeBlockContentRange {
                    action = .copyCode(contentRange: range)
                    return false
                }
                if let calloutRect = ef.calloutHeaderRect(inFragmentOrigin: origin), calloutRect.contains(textPoint),
                   let kind = ef.decoration.calloutKind,
                   let headerRange = ef.decoration.calloutHeaderRange {
                    action = .cycleCallout(current: kind, headerRange: headerRange)
                    return false
                }
                return frame.maxY < textPoint.y + 20
            }
            if let action { return action }
        }

        // Interactive links / #tags / [[WikiLinks]] / footnotes when not actively editing or read-only
        if isNoteReadOnly || !isFirstResponder {
            if let pos = closestPosition(to: pt) {
                let offset = offset(from: beginningOfDocument, to: pos)
                if hasNavigableSpan(at: offset) {
                    return .navigateSpan(offset: offset)
                }
            }
        }
        return nil
    }

    private func hasNavigableSpan(at utf16Idx: Int) -> Bool {
        let queryRange = NSRange(location: max(0, utf16Idx), length: 1)
        for span in contentDelegate.intersectingSpans(for: queryRange) {
            guard utf16Idx >= span.range.location && utf16Idx <= NSMaxRange(span.range) else { continue }
            switch span.kind {
            case .tag, .wikiLink, .embed, .link, .bareURL, .footnoteReference:
                return true
            default:
                break
            }
        }
        return false
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === interactiveTapGesture {
            return hitTestInteractiveTap(at: gestureRecognizer.location(in: self)) != nil
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === interactiveTapGesture || otherGestureRecognizer === interactiveTapGesture {
            return false
        }
        return false
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === interactiveTapGesture {
            return otherGestureRecognizer is UITapGestureRecognizer
        }
        return false
    }

    @objc private func handleTapGesture(_ gesture: UITapGestureRecognizer) {
        guard let action = hitTestInteractiveTap(at: gesture.location(in: self)) else { return }

        switch action {
        case let .toggleTask(lineStart):
            guard !isNoteReadOnly else { return }
            lightHaptic.impactOccurred()
            let prev = selectedRange
            let edit = TextOperations.toggleTask(in: text ?? "", at: lineStart, autoSortCompleted: typography.autoSortCompletedTodos)
            let delta = (edit.replacement as NSString).length - edit.replaceRange.length
            let nextLoc = prev.location >= NSMaxRange(edit.replaceRange) ? max(0, prev.location + delta) : prev.location
            applyTextEdit(TextEdit(replaceRange: edit.replaceRange, replacement: edit.replacement, newSelection: NSRange(location: nextLoc, length: prev.length)))

        case let .toggleFold(key, nextState):
            lightHaptic.impactOccurred()
            if nextState { contentDelegate.foldedKeys.insert(key) }
            else { contentDelegate.foldedKeys.remove(key) }
            contentDelegate.updateFoldedKeys(contentDelegate.foldedKeys, text: text ?? "")
            refreshDisplayAttributes()
            onToggleFold?(key, nextState)

        case let .copyCode(contentRange):
            let ns = (text ?? "") as NSString
            if contentRange.location >= 0 && NSMaxRange(contentRange) <= ns.length {
                let code = ns.substring(with: contentRange).trimmingCharacters(in: .newlines)
                UIPasteboard.general.string = code
                lightHaptic.impactOccurred()
                onCodeBlockCopied?()
            }

        case let .cycleCallout(current, headerRange):
            guard !isNoteReadOnly else { return }
            let all = CalloutKind.allCases
            if let idx = all.firstIndex(of: current) {
                let next = all[(idx + 1) % all.count]
                if let edit = TextOperations.replaceCalloutKind(in: text ?? "", headerLineRange: headerRange, newKind: next) {
                    lightHaptic.impactOccurred()
                    applyTextEdit(edit)
                }
            }

        case let .navigateSpan(offset):
            handleSpanTap(at: offset)
        }
    }

    @discardableResult
    private func handleSpanTap(at utf16Idx: Int) -> Bool {
        let queryRange = NSRange(location: max(0, utf16Idx), length: 1)
        for span in contentDelegate.intersectingSpans(for: queryRange) {
            guard utf16Idx >= span.range.location && utf16Idx <= NSMaxRange(span.range) else { continue }
            switch span.kind {
            case let .wikiLink(note, heading, _):
                onNavigate?(.openWikiLink(noteTitle: note, heading: heading))
                return true
            case let .embed(targetNote, targetHeading):
                onNavigate?(.openWikiLink(noteTitle: targetNote.isEmpty ? nil : targetNote, heading: targetHeading))
                return true
            case let .tag(path):
                onNavigate?(.openTag(path))
                return true
            case let .link(_, urlStr, _), let .bareURL(urlStr, _):
                if let url = URL(string: urlStr) {
                    onNavigate?(.openURL(url))
                    return true
                }
            case let .footnoteReference(id):
                onNavigate?(.jumpToFootnote(id: id))
                return true
            default:
                break
            }
        }
        return false
    }

    // MARK: - iOS Keyboard Accessory Bar

    private func buildKeyboardAccessoryBar() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 46), inputViewStyle: .keyboard)
        bar.allowsSelfSizing = true
        bar.backgroundColor = UIColor.fromHex(theme.palette.listBg)
        bar.tintColor = UIColor.fromHex(theme.palette.text)
        bar.overrideUserInterfaceStyle = theme.isDark ? .dark : .light

        let topBorder = UIView()
        topBorder.backgroundColor = UIColor.fromHex(theme.palette.hairline)
        topBorder.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(topBorder)
        accessoryTopBorder = topBorder

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        func makeButton(symbol: String, accessibility: String, action: @escaping () -> Void) -> UIButton {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
            config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 9, bottom: 7, trailing: 9)
            let btn = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.lightHaptic.impactOccurred()
                action()
            })
            btn.accessibilityLabel = accessibility
            return btn
        }

        // Undo / Redo first for quick mobile editing ergonomics
        stack.addArrangedSubview(makeButton(symbol: "arrow.uturn.backward", accessibility: "Undo") { [weak self] in
            self?.undoManager?.undo()
        })
        stack.addArrangedSubview(makeButton(symbol: "arrow.uturn.forward", accessibility: "Redo") { [weak self] in
            self?.undoManager?.redo()
        })

        // Heading menu button (H1 / H2 / H3 / Body)
        let headingBtn = UIButton(type: .system)
        var hCfg = UIButton.Configuration.plain()
        hCfg.title = "H"
        hCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
            return out
        }
        hCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        headingBtn.configuration = hCfg
        headingBtn.showsMenuAsPrimaryAction = true
        headingBtn.menu = UIMenu(children: [
            UIAction(title: "Heading 1") { [weak self] _ in self?.applyBlockFormat(.heading(1)) },
            UIAction(title: "Heading 2") { [weak self] _ in self?.applyBlockFormat(.heading(2)) },
            UIAction(title: "Heading 3") { [weak self] _ in self?.applyBlockFormat(.heading(3)) },
            UIAction(title: "Body Text") { [weak self] _ in self?.applyBlockFormat(.heading(0)) }
        ])
        stack.addArrangedSubview(headingBtn)

        let items: [(String, String, () -> Void)] = [
            ("bold", "Bold", { [weak self] in self?.toggleInlineFormat(.bold) }),
            ("italic", "Italic", { [weak self] in self?.toggleInlineFormat(.italic) }),
            ("underline", "Underline", { [weak self] in self?.toggleInlineFormat(.underline) }),
            ("highlighter", "Highlight", { [weak self] in self?.toggleInlineFormat(.highlight(.yellow)) }),
            ("strikethrough", "Strikethrough", { [weak self] in self?.toggleInlineFormat(.strikethrough) }),
            ("checklist", "Todo", { [weak self] in self?.applyBlockFormat(.todoList) }),
            ("list.bullet", "Bullet List", { [weak self] in self?.applyBlockFormat(.bulletList) }),
            ("list.number", "Numbered List", { [weak self] in self?.applyBlockFormat(.orderedList) }),
            ("text.quote", "Quote", { [weak self] in self?.applyBlockFormat(.blockquote) }),
            ("chevron.left.forwardslash.chevron.right", "Inline Code", { [weak self] in self?.toggleInlineFormat(.inlineCode) }),
            ("link", "Link", { [weak self] in self?.insertLink() }),
            ("doc.text.magnifyingglass", "WikiLink", { [weak self] in self?.insertWikiLink() }),
            ("number", "Tag", { [weak self] in
                guard let self else { return }
                let sel = self.selectedRange
                self.applyTextEdit(TextEdit(replaceRange: sel, replacement: "#", newSelection: NSRange(location: sel.location + 1, length: 0)))
            }),
            ("increase.indent", "Indent", { [weak self] in
                guard let self else { return }
                self.applyTextEdit(TextOperations.indentLines(in: self.text ?? "", selection: self.selectedRange, outdent: false))
            }),
            ("decrease.indent", "Outdent", { [weak self] in
                guard let self else { return }
                self.applyTextEdit(TextOperations.indentLines(in: self.text ?? "", selection: self.selectedRange, outdent: true))
            }),
            ("scribble.variable", "Sketch", { [weak self] in self?.onRequestSketch?() }),
            ("mic", "Audio", { [weak self] in self?.onRequestAudio?() }),
            ("paperclip", "Attach", { [weak self] in self?.onRequestAttachMedia?() })
        ]

        for (sym, label, fn) in items {
            stack.addArrangedSubview(makeButton(symbol: sym, accessibility: label, action: fn))
        }

        scroll.addSubview(stack)

        let dismissBtn = makeButton(symbol: "keyboard.chevron.compact.down", accessibility: "Hide Keyboard") { [weak self] in
            self?.resignFirstResponder()
        }
        dismissBtn.translatesAutoresizingMaskIntoConstraints = false

        let sep = UIView()
        sep.backgroundColor = UIColor.fromHex(theme.palette.hairline)
        sep.translatesAutoresizingMaskIntoConstraints = false
        accessorySeparator = sep

        bar.addSubview(scroll)
        bar.addSubview(sep)
        bar.addSubview(dismissBtn)

        NSLayoutConstraint.activate([
            topBorder.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            topBorder.topAnchor.constraint(equalTo: bar.topAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 0.5),

            scroll.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 6),
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: sep.leadingAnchor, constant: -4),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),

            sep.widthAnchor.constraint(equalToConstant: 0.5),
            sep.topAnchor.constraint(equalTo: bar.topAnchor, constant: 9),
            sep.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -9),
            sep.trailingAnchor.constraint(equalTo: dismissBtn.leadingAnchor, constant: -2),

            dismissBtn.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -6),
            dismissBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])

        return bar
    }
}

/// Cross-platform SwiftUI `UIViewRepresentable` matching the macOS `EngramMarkdownEditor` API 1:1.
public struct EngramMarkdownEditor: UIViewRepresentable {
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
    public var onRequestSketch: (() -> Void)?
    public var onRequestAudio: (() -> Void)?
    public var onRequestAttachMedia: (() -> Void)?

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
        onAttachImageData: ((Data, String) -> Void)? = nil,
        onRequestSketch: (() -> Void)? = nil,
        onRequestAudio: (() -> Void)? = nil,
        onRequestAttachMedia: (() -> Void)? = nil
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
        self.onRequestSketch = onRequestSketch
        self.onRequestAudio = onRequestAudio
        self.onRequestAttachMedia = onRequestAttachMedia
    }

    public final class Coordinator {
        var loadedNoteID: String = ""
        var loadedExternalRevision: Int = 0
        weak var textView: EngramUITextView?
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> EngramUITextView {
        let tv = EngramUITextView.makeEditor()
        context.coordinator.textView = tv
        context.coordinator.loadedNoteID = noteID
        context.coordinator.loadedExternalRevision = externalRevision
        editorController.attach(tv)
        wire(tv)
        tv.theme = theme
        tv.typography = typography
        tv.isNoteReadOnly = isReadOnly
        tv.vimModeEnabled = vimModeEnabled
        tv.loadDocument(text: initialText, foldedKeys: initialFoldedKeys, resetUndo: true)
        tv.setSearchHighlights(terms: searchHighlightTerms)
        return tv
    }

    public func updateUIView(_ tv: EngramUITextView, context: Context) {
        editorController.attach(tv)
        wire(tv)
        if tv.theme != theme { tv.theme = theme }
        if tv.typography != typography { tv.typography = typography }
        if tv.isNoteReadOnly != isReadOnly { tv.isNoteReadOnly = isReadOnly }
        if tv.vimModeEnabled != vimModeEnabled { tv.vimModeEnabled = vimModeEnabled }

        if context.coordinator.loadedNoteID != noteID || context.coordinator.loadedExternalRevision != externalRevision {
            let switched = context.coordinator.loadedNoteID != noteID
            context.coordinator.loadedNoteID = noteID
            context.coordinator.loadedExternalRevision = externalRevision
            tv.loadDocument(text: initialText, foldedKeys: initialFoldedKeys, resetUndo: switched)
        }
        tv.setSearchHighlights(terms: searchHighlightTerms)
    }

    private func wire(_ tv: EngramUITextView) {
        tv.attachmentResolver = attachmentResolver
        tv.embedResolver = embedResolver
        tv.onCommitSketchUpdate = onCommitSketchUpdate
        tv.isAutocompleteOpen = isAutocompleteOpen
        tv.onTextChanged = onTextChanged
        tv.onNavigate = onNavigate
        tv.onToggleFold = onToggleFold
        tv.onAutocompleteChanged = onAutocompleteChanged
        tv.onAutocompleteKeyCommand = onAutocompleteKeyCommand
        tv.onActiveHeadingChanged = onActiveHeadingChanged
        tv.onCopyHeadingLink = onCopyHeadingLink
        tv.onCodeBlockCopied = onCodeBlockCopied
        tv.onAttachFiles = onAttachFiles
        tv.onAttachImageData = onAttachImageData
        tv.onRequestSketch = onRequestSketch
        tv.onRequestAudio = onRequestAudio
        tv.onRequestAttachMedia = onRequestAttachMedia
    }
}

/// Imperative controller matching the macOS `EngramEditorController` surface 1:1 on iOS/iPadOS.
@MainActor
public final class EngramEditorController {
    public weak var textView: EngramUITextView?

    public init() {}

    public func attach(_ tv: EngramUITextView) {
        self.textView = tv
    }

    public func toggleInline(_ format: InlineFormat) { textView?.toggleInlineFormat(format) }
    public func applyBlock(_ format: BlockFormat) { textView?.applyBlockFormat(format) }
    public func toggleTask() { textView?.toggleTaskOnCurrentLine() }

    public func insertSnippet(_ snippet: String, caretOffsetFromEnd: Int = 0) {
        guard let tv = textView else { return }
        let sel = tv.selectedRange
        let newLoc = sel.location + (snippet as NSString).length - caretOffsetFromEnd
        tv.applyTextEdit(TextEdit(replaceRange: sel, replacement: snippet, newSelection: NSRange(location: max(0, newLoc), length: 0)))
    }

    public func applyCompletion(replaceRange: NSRange, insertion: String) {
        guard let tv = textView else { return }
        let endLoc = replaceRange.location + (insertion as NSString).length
        tv.applyTextEdit(TextEdit(replaceRange: replaceRange, replacement: insertion, newSelection: NSRange(location: endLoc, length: 0)))
    }

    public func scrollToRange(_ range: NSRange) { textView?.scrollToRange(range) }
    public func foldAllHeadings(_ fold: Bool) { textView?.toggleAllHeadingFolds(fold: fold) }
    public func toggleFoldAtSelection() { textView?.toggleFoldAtSelection() }
    public func insertLink() { textView?.insertLink() }
    public func insertWikiLink() { textView?.insertWikiLink() }
    public func insertFootnote() { textView?.insertFootnote() }
    public func mutateTable(_ mutation: TableOperations.RowColumnMutation) { textView?.mutateTable(mutation) }

    public func shiftIndent(outdent: Bool) {
        guard let tv = textView else { return }
        tv.applyTextEdit(TextOperations.indentLines(in: tv.text ?? "", selection: tv.selectedRange, outdent: outdent))
    }

    public func moveLines(up: Bool) {
        guard let tv = textView,
              let edit = TextOperations.moveLines(in: tv.text ?? "", selection: tv.selectedRange, up: up) else { return }
        tv.applyTextEdit(edit)
    }

    public func openFindBar(replace: Bool = false) {
        textView?.findInteraction?.presentFindNavigator(showingReplace: replace)
    }

    public func focusEditor() {
        guard let tv = textView else { return }
        if tv.becomeFirstResponder(), !tv.contentDelegate.isEditorFocused {
            tv.contentDelegate.isEditorFocused = true
            tv.contentDelegate.recomputeHiddenTableFollowers(text: tv.text ?? "", doc: tv.contentDelegate.parsedDocument)
            tv.refreshDisplayAttributes()
        }
    }
}
#endif
