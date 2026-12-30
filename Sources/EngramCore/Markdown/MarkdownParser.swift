import Foundation

/// High-performance, clean-room Markdown + Engram extended-syntax parser operating directly on UTF-16 code units
/// so every emitted `NSRange` maps 1:1 to TextKit 2 / `NSTextStorage` offsets with zero UTF-8 conversion overhead.
public struct MarkdownParser: Sendable {
    public init() {}

    public func parse(_ text: String) -> ParsedDocument {
        let units = Array(text.utf16)
        let n = units.count
        if n == 0 {
            return ParsedDocument()
        }

        let lines = splitLines(units)
        var spans: [MarkdownSpan] = []
        var headings: [ParsedHeading] = []
        var wikiLinks: [ParsedWikiLink] = []
        var embeds: [ParsedWikiLink] = []
        var aliases: [String] = []
        var properties: [NoteProperty] = []
        var attachments: [ParsedAttachmentRef] = []
        var tables: [ParsedTable] = []
        var footnoteRefs: [(id: String, range: NSRange)] = []
        var footnoteDefs: [String: NSRange] = [:]
        var seenTagsLower = Set<String>()
        var orderedTags: [String] = []
        var hasCode = false
        var hasWikilinks = false
        var imageCount = 0
        var fileCount = 0
        var todoOpen = 0
        var todoDone = 0

        // Track block types per line for folding & title/snippet derivation
        struct ListLineInfo {
            let lineIndex: Int
            let depth: Int
            let fullRange: NSRange
            let isItem: Bool
            let isBlank: Bool
        }
        var lineMeta: [ListLineInfo] = []
        lineMeta.reserveCapacity(lines.count)

        var frontMatterEndLine: Int? = nil
        var i = 0

        // Helper to register tags deduplicated case-insensitively
        func recordTag(_ rawPath: String) {
            let key = rawPath.lowercased()
            if seenTagsLower.insert(key).inserted {
                orderedTags.append(rawPath)
            }
        }

        // 1. Optional YAML front matter on line 0
        if !lines.isEmpty && isFrontMatterFence(units, lines[0]) {
            var j = 1
            while j < lines.count {
                if isFrontMatterFence(units, lines[j]) {
                    let fmStart = lines[0].start
                    let fmEnd = lines[j].contentEnd
                    let fmRange = NSRange(location: fmStart, length: fmEnd - fmStart)
                    spans.append(MarkdownSpan(
                        kind: .frontMatter,
                        range: fmRange,
                        contentRange: fmRange,
                        syntaxRanges: [fmRange]
                    ))
                    frontMatterEndLine = j
                    for k in 0...j {
                        lineMeta.append(ListLineInfo(lineIndex: k, depth: 0, fullRange: lines[k].fullRange, isItem: false, isBlank: false))
                    }
                    if let fm = FrontMatterParser.parse(text) {
                        properties = fm.properties
                        aliases = fm.aliases
                        for fmTag in fm.tags {
                            recordTag(fmTag)
                        }
                    }
                    i = j + 1
                    break
                }
                j += 1
            }
        }

        // 2. Main block pass
        while i < lines.count {
            let line = lines[i]
            let contentStart = line.start
            let contentEnd = line.contentEnd
            let trimmedStart = skipWhitespace(units, from: contentStart, limit: contentEnd)
            let isBlank = trimmedStart >= contentEnd

            if isBlank {
                lineMeta.append(ListLineInfo(lineIndex: i, depth: 0, fullRange: line.fullRange, isItem: false, isBlank: true))
                i += 1
                continue
            }

            // 2a. Fenced code block (``` or ~~~)
            if let fence = parseCodeFenceOpen(units, start: trimmedStart, end: contentEnd) {
                hasCode = true
                let openEnd = contentEnd
                var j = i + 1
                var closeLine: LineSlice? = nil
                while j < lines.count {
                    let candidate = lines[j]
                    let cs = skipWhitespace(units, from: candidate.start, limit: candidate.contentEnd)
                    if isCodeFenceClose(units, start: cs, end: candidate.contentEnd, char: fence.char, minLen: fence.length) {
                        closeLine = candidate
                        break
                    }
                    j += 1
                }
                let blockEnd = closeLine?.contentEnd ?? lines[lines.count - 1].contentEnd
                let blockRange = NSRange(location: contentStart, length: blockEnd - contentStart)
                let bodyStart = min(line.end, blockEnd)
                let bodyEnd = closeLine?.start ?? blockEnd
                let bodyRange = NSRange(location: bodyStart, length: max(0, bodyEnd - bodyStart))

                var syntaxRanges = [NSRange(location: contentStart, length: openEnd - contentStart)]
                if let cl = closeLine {
                    syntaxRanges.append(NSRange(location: cl.start, length: cl.contentEnd - cl.start))
                }

                let isMermaid = fence.language?.lowercased() == "mermaid"
                spans.append(MarkdownSpan(
                    kind: isMermaid ? .mermaidBlock : .codeBlock(language: fence.language),
                    range: blockRange,
                    contentRange: bodyRange,
                    syntaxRanges: syntaxRanges
                ))

                let endLineIdx = closeLine != nil ? j : lines.count - 1
                for k in i...endLineIdx {
                    lineMeta.append(ListLineInfo(lineIndex: k, depth: 0, fullRange: lines[k].fullRange, isItem: false, isBlank: false))
                }
                i = endLineIdx + 1
                continue
            }

            // 2b. Block math ($$ ... $$)
            if let mathBlock = parseMathBlock(units, lines: lines, startIndex: i, trimmedStart: trimmedStart) {
                spans.append(mathBlock.span)
                for k in i...mathBlock.endLineIndex {
                    lineMeta.append(ListLineInfo(lineIndex: k, depth: 0, fullRange: lines[k].fullRange, isItem: false, isBlank: false))
                }
                i = mathBlock.endLineIndex + 1
                continue
            }

            // 2c. GFM Table (header line with '|' + alignment separator line)
            if i + 1 < lines.count,
               let parsedTable = parseTableBlock(units, lines: lines, startIndex: i) {
                tables.append(parsedTable.table)
                spans.append(MarkdownSpan(
                    kind: .table,
                    range: parsedTable.table.range,
                    contentRange: parsedTable.table.range,
                    syntaxRanges: []
                ))
                // Parse inline spans inside each cell
                for row in parsedTable.table.rows {
                    for cell in row where cell.innerRange.length > 0 {
                        parseInline(
                            units,
                            start: cell.innerRange.location,
                            end: cell.innerRange.location + cell.innerRange.length,
                            isAloneOnLine: false,
                            spans: &spans,
                            wikiLinks: &wikiLinks,
                            embeds: &embeds,
                            attachments: &attachments,
                            footnoteRefs: &footnoteRefs,
                            recordTag: recordTag,
                            hasCode: &hasCode,
                            hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount,
                            fileCount: &fileCount
                        )
                    }
                }
                for k in i...parsedTable.endLineIndex {
                    lineMeta.append(ListLineInfo(lineIndex: k, depth: 0, fullRange: lines[k].fullRange, isItem: false, isBlank: false))
                }
                i = parsedTable.endLineIndex + 1
                continue
            }

            // 2d. Horizontal rule (---, ***, ___)
            if isHorizontalRule(units, start: trimmedStart, end: contentEnd) {
                let r = NSRange(location: contentStart, length: contentEnd - contentStart)
                spans.append(MarkdownSpan(kind: .horizontalRule, range: r, contentRange: r, syntaxRanges: [r]))
                lineMeta.append(ListLineInfo(lineIndex: i, depth: 0, fullRange: line.fullRange, isItem: false, isBlank: false))
                i += 1
                continue
            }

            // 2e. Heading (# to ######)
            if let heading = parseHeading(units, start: trimmedStart, end: contentEnd, lineStart: contentStart) {
                let range = NSRange(location: contentStart, length: contentEnd - contentStart)
                let contentRange = NSRange(location: heading.contentStart, length: contentEnd - heading.contentStart)
                let syntaxRange = NSRange(location: contentStart, length: heading.contentStart - contentStart)
                spans.append(MarkdownSpan(
                    kind: .heading(level: heading.level),
                    range: range,
                    contentRange: contentRange,
                    syntaxRanges: [syntaxRange]
                ))
                let rawTitle = decodeUTF16(units, heading.contentStart, contentEnd)
                headings.append(ParsedHeading(
                    level: heading.level,
                    text: stripInlineFormatting(rawTitle),
                    range: range,
                    lineIndex: i
                ))
                parseInline(
                    units,
                    start: heading.contentStart,
                    end: contentEnd,
                    isAloneOnLine: false,
                    spans: &spans,
                    wikiLinks: &wikiLinks,
                    embeds: &embeds,
                    attachments: &attachments,
                    footnoteRefs: &footnoteRefs,
                    recordTag: recordTag,
                    hasCode: &hasCode,
                    hasWikilinks: &hasWikilinks,
                    imageCount: &imageCount,
                    fileCount: &fileCount
                )
                lineMeta.append(ListLineInfo(lineIndex: i, depth: 0, fullRange: line.fullRange, isItem: false, isBlank: false))
                i += 1
                continue
            }

            // 2f. Callout or Blockquote (> ...)
            if units[trimmedStart] == ASCII.greaterThan {
                if let callout = parseCalloutHeader(units, start: trimmedStart, end: contentEnd) {
                    var j = i + 1
                    var bodyLines: [(contentStart: Int, contentEnd: Int, markerRange: NSRange)] = []
                    while j < lines.count {
                        let cl = lines[j]
                        let cts = skipWhitespace(units, from: cl.start, limit: cl.contentEnd)
                        guard cts < cl.contentEnd && units[cts] == ASCII.greaterThan else { break }
                        var after = cts + 1
                        if after < cl.contentEnd && units[after] == ASCII.space { after += 1 }
                        bodyLines.append((after, cl.contentEnd, NSRange(location: cl.start, length: after - cl.start)))
                        j += 1
                    }
                    let endLineIdx = j - 1
                    let blockEnd = lines[endLineIdx].contentEnd
                    let blockRange = NSRange(location: contentStart, length: blockEnd - contentStart)
                    var syntaxRanges = [NSRange(location: contentStart, length: callout.markerEnd - contentStart)]
                    for bl in bodyLines {
                        syntaxRanges.append(bl.markerRange)
                    }
                    spans.append(MarkdownSpan(
                        kind: .callout(kind: callout.kind, title: callout.title),
                        range: blockRange,
                        contentRange: blockRange,
                        syntaxRanges: syntaxRanges
                    ))
                    for bl in bodyLines {
                        parseInline(
                            units,
                            start: bl.contentStart,
                            end: bl.contentEnd,
                            isAloneOnLine: false,
                            spans: &spans,
                            wikiLinks: &wikiLinks,
                            embeds: &embeds,
                            attachments: &attachments,
                            footnoteRefs: &footnoteRefs,
                            recordTag: recordTag,
                            hasCode: &hasCode,
                            hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount,
                            fileCount: &fileCount
                        )
                    }
                    for k in i...endLineIdx {
                        lineMeta.append(ListLineInfo(lineIndex: k, depth: 0, fullRange: lines[k].fullRange, isItem: false, isBlank: false))
                    }
                    i = endLineIdx + 1
                    continue
                }

                // Regular blockquote line (possibly nested >>)
                var pos = trimmedStart
                var depth = 0
                while pos < contentEnd && units[pos] == ASCII.greaterThan {
                    depth += 1
                    pos += 1
                    if pos < contentEnd && units[pos] == ASCII.space {
                        pos += 1
                    }
                }
                let lineRange = NSRange(location: contentStart, length: contentEnd - contentStart)
                let contentRange = NSRange(location: pos, length: contentEnd - pos)
                let markerRange = NSRange(location: contentStart, length: pos - contentStart)
                spans.append(MarkdownSpan(
                    kind: .blockquote(depth: depth),
                    range: lineRange,
                    contentRange: contentRange,
                    syntaxRanges: [markerRange]
                ))
                parseInline(
                    units,
                    start: pos,
                    end: contentEnd,
                    isAloneOnLine: false,
                    spans: &spans,
                    wikiLinks: &wikiLinks,
                    embeds: &embeds,
                    attachments: &attachments,
                    footnoteRefs: &footnoteRefs,
                    recordTag: recordTag,
                    hasCode: &hasCode,
                    hasWikilinks: &hasWikilinks,
                    imageCount: &imageCount,
                    fileCount: &fileCount
                )
                lineMeta.append(ListLineInfo(lineIndex: i, depth: 0, fullRange: line.fullRange, isItem: false, isBlank: false))
                i += 1
                continue
            }

            // 2g. Footnote definition ([^id]: text)
            if let fnDef = parseFootnoteDefinition(units, start: trimmedStart, end: contentEnd) {
                let lineRange = NSRange(location: contentStart, length: contentEnd - contentStart)
                let contentRange = NSRange(location: fnDef.contentStart, length: contentEnd - fnDef.contentStart)
                let markerRange = NSRange(location: contentStart, length: fnDef.contentStart - contentStart)
                footnoteDefs[fnDef.id] = lineRange
                spans.append(MarkdownSpan(
                    kind: .footnoteDefinition(id: fnDef.id),
                    range: lineRange,
                    contentRange: contentRange,
                    syntaxRanges: [markerRange]
                ))
                parseInline(
                    units,
                    start: fnDef.contentStart,
                    end: contentEnd,
                    isAloneOnLine: false,
                    spans: &spans,
                    wikiLinks: &wikiLinks,
                    embeds: &embeds,
                    attachments: &attachments,
                    footnoteRefs: &footnoteRefs,
                    recordTag: recordTag,
                    hasCode: &hasCode,
                    hasWikilinks: &hasWikilinks,
                    imageCount: &imageCount,
                    fileCount: &fileCount
                )
                lineMeta.append(ListLineInfo(lineIndex: i, depth: 0, fullRange: line.fullRange, isItem: false, isBlank: false))
                i += 1
                continue
            }

            // 2h. Task item, bullet list, or ordered list
            let indentDepth = computeIndentDepth(units, start: contentStart, end: trimmedStart)
            if let listItem = parseListItem(units, start: trimmedStart, end: contentEnd, depth: indentDepth) {
                let lineRange = NSRange(location: contentStart, length: contentEnd - contentStart)
                let contentRange = NSRange(location: listItem.contentStart, length: contentEnd - listItem.contentStart)
                let markerRange = NSRange(location: trimmedStart, length: listItem.contentStart - trimmedStart)
                spans.append(MarkdownSpan(
                    kind: listItem.kind,
                    range: lineRange,
                    contentRange: contentRange,
                    syntaxRanges: [markerRange]
                ))
                if case let .taskItem(_, checked) = listItem.kind {
                    if checked { todoDone += 1 } else { todoOpen += 1 }
                }
                parseInline(
                    units,
                    start: listItem.contentStart,
                    end: contentEnd,
                    isAloneOnLine: false,
                    spans: &spans,
                    wikiLinks: &wikiLinks,
                    embeds: &embeds,
                    attachments: &attachments,
                    footnoteRefs: &footnoteRefs,
                    recordTag: recordTag,
                    hasCode: &hasCode,
                    hasWikilinks: &hasWikilinks,
                    imageCount: &imageCount,
                    fileCount: &fileCount
                )
                lineMeta.append(ListLineInfo(lineIndex: i, depth: indentDepth, fullRange: line.fullRange, isItem: true, isBlank: false))
                i += 1
                continue
            }

            // 2i. Regular paragraph line
            parseInline(
                units,
                start: trimmedStart,
                end: contentEnd,
                isAloneOnLine: true,
                spans: &spans,
                wikiLinks: &wikiLinks,
                embeds: &embeds,
                attachments: &attachments,
                footnoteRefs: &footnoteRefs,
                recordTag: recordTag,
                hasCode: &hasCode,
                hasWikilinks: &hasWikilinks,
                imageCount: &imageCount,
                fileCount: &fileCount
            )
            lineMeta.append(ListLineInfo(lineIndex: i, depth: indentDepth, fullRange: line.fullRange, isItem: false, isBlank: false))
            i += 1
        }

        // 3. Assemble auto-numbered footnotes
        var footnotes: [ParsedFootnote] = []
        var fnIndexByID: [String: Int] = [:]
        for ref in footnoteRefs {
            if let idx = fnIndexByID[ref.id] {
                footnotes[idx].referenceRanges.append(ref.range)
            } else {
                let idx = footnotes.count
                fnIndexByID[ref.id] = idx
                footnotes.append(ParsedFootnote(
                    id: ref.id,
                    number: idx + 1,
                    referenceRanges: [ref.range],
                    definitionRange: footnoteDefs[ref.id]
                ))
            }
        }
        for (id, defRange) in footnoteDefs where fnIndexByID[id] == nil {
            footnotes.append(ParsedFootnote(
                id: id,
                number: footnotes.count + 1,
                referenceRanges: [],
                definitionRange: defRange
            ))
        }

        // 4. Compute foldable sections (headings + nested lists)
        var foldableSections: [FoldableSection] = []
        for (hIdx, h) in headings.enumerated() {
            let headerLine = lines[h.lineIndex]
            var endLineIdx = lines.count - 1
            if hIdx + 1 < headings.count {
                for nextH in headings[(hIdx + 1)...] {
                    if nextH.level <= h.level {
                        endLineIdx = nextH.lineIndex - 1
                        break
                    }
                }
            }
            if endLineIdx > h.lineIndex {
                let bodyStart = headerLine.end
                let bodyEnd = lines[endLineIdx].end
                if bodyEnd > bodyStart {
                    foldableSections.append(FoldableSection(
                        kind: .heading(level: h.level),
                        headerLineRange: headerLine.fullRange,
                        bodyRange: NSRange(location: bodyStart, length: bodyEnd - bodyStart)
                    ))
                }
            }
        }
        // Nested list folding
        for idx in 0..<lineMeta.count {
            let meta = lineMeta[idx]
            guard meta.isItem else { continue }
            var endIdx = idx
            var j = idx + 1
            while j < lineMeta.count {
                let next = lineMeta[j]
                if next.isBlank {
                    // Include blank lines only if followed by a more-indented item
                    var peek = j + 1
                    while peek < lineMeta.count && lineMeta[peek].isBlank { peek += 1 }
                    if peek < lineMeta.count && lineMeta[peek].depth > meta.depth {
                        j += 1
                        continue
                    } else {
                        break
                    }
                }
                if next.depth > meta.depth {
                    endIdx = j
                    j += 1
                } else {
                    break
                }
            }
            if endIdx > idx {
                let headerEnd = lines[idx].end
                let bodyEnd = lines[endIdx].end
                if bodyEnd > headerEnd {
                    foldableSections.append(FoldableSection(
                        kind: .listItem(depth: meta.depth),
                        headerLineRange: lines[idx].fullRange,
                        bodyRange: NSRange(location: headerEnd, length: bodyEnd - headerEnd)
                    ))
                }
            }
        }
        foldableSections.sort { $0.headerLineRange.location < $1.headerLineRange.location }

        // 5. Derive title, snippet, and text statistics
        let (title, snippet) = deriveTitleAndSnippet(units: units, lines: lines, frontMatterEndLine: frontMatterEndLine)
        let stats = computeStats(text: text, frontMatterRange: frontMatterEndLine.map { NSRange(location: 0, length: lines[$0].end) })

        return ParsedDocument(
            textLengthUTF16: n,
            spans: spans,
            title: title,
            snippet: snippet,
            tags: orderedTags,
            headings: headings,
            wikiLinks: wikiLinks,
            embeds: embeds,
            aliases: aliases,
            properties: properties,
            attachments: attachments,
            footnotes: footnotes,
            tables: tables,
            foldableSections: foldableSections,
            wordCount: stats.words,
            charCount: stats.chars,
            paragraphCount: stats.paragraphs,
            hasCode: hasCode,
            hasWikilinks: hasWikilinks,
            imageCount: imageCount,
            fileCount: fileCount,
            todoOpen: todoOpen,
            todoDone: todoDone
        )
    }

    // MARK: - Line Splitting

    private struct LineSlice {
        let start: Int
        let contentEnd: Int // excludes \r and \n
        let end: Int        // includes newline
        var fullRange: NSRange { NSRange(location: start, length: contentEnd - start) }
    }

    private func splitLines(_ units: [UInt16]) -> [LineSlice] {
        var result: [LineSlice] = []
        let n = units.count
        var lineStart = 0
        var i = 0
        while i < n {
            if units[i] == ASCII.newline {
                let cEnd = (i > lineStart && units[i - 1] == ASCII.carriageReturn) ? i - 1 : i
                result.append(LineSlice(start: lineStart, contentEnd: cEnd, end: i + 1))
                lineStart = i + 1
            }
            i += 1
        }
        if lineStart <= n {
            if lineStart < n || result.isEmpty {
                let cEnd = (n > lineStart && units[n - 1] == ASCII.carriageReturn) ? n - 1 : n
                result.append(LineSlice(start: lineStart, contentEnd: cEnd, end: n))
            }
        }
        return result
    }

    // MARK: - Block Parsers

    private func isFrontMatterFence(_ units: [UInt16], _ line: LineSlice) -> Bool {
        let len = line.contentEnd - line.start
        guard len >= 3 else { return false }
        var p = line.start
        var dashes = 0
        while p < line.contentEnd && units[p] == ASCII.minus {
            dashes += 1
            p += 1
        }
        guard dashes == 3 else { return false }
        while p < line.contentEnd {
            if units[p] != ASCII.space && units[p] != ASCII.tab { return false }
            p += 1
        }
        return true
    }

    private func parseCodeFenceOpen(_ units: [UInt16], start: Int, end: Int) -> (char: UInt16, length: Int, language: String?)? {
        guard start < end else { return nil }
        let ch = units[start]
        guard ch == ASCII.backtick || ch == ASCII.tilde else { return nil }
        var p = start
        while p < end && units[p] == ch { p += 1 }
        let len = p - start
        guard len >= 3 else { return nil }
        // Backtick fences cannot contain backticks in info string
        if ch == ASCII.backtick {
            for k in p..<end where units[k] == ASCII.backtick { return nil }
        }
        let infoStart = skipWhitespace(units, from: p, limit: end)
        var infoEnd = infoStart
        while infoEnd < end && units[infoEnd] != ASCII.space && units[infoEnd] != ASCII.tab {
            infoEnd += 1
        }
        let lang = infoEnd > infoStart ? decodeUTF16(units, infoStart, infoEnd) : nil
        return (ch, len, lang)
    }

    private func isCodeFenceClose(_ units: [UInt16], start: Int, end: Int, char: UInt16, minLen: Int) -> Bool {
        guard start < end && units[start] == char else { return false }
        var p = start
        while p < end && units[p] == char { p += 1 }
        guard (p - start) >= minLen else { return false }
        while p < end {
            if units[p] != ASCII.space && units[p] != ASCII.tab { return false }
            p += 1
        }
        return true
    }

    private func parseMathBlock(_ units: [UInt16], lines: [LineSlice], startIndex: Int, trimmedStart: Int) -> (span: MarkdownSpan, endLineIndex: Int)? {
        let line = lines[startIndex]
        guard trimmedStart + 1 < line.contentEnd,
              units[trimmedStart] == ASCII.dollar,
              units[trimmedStart + 1] == ASCII.dollar else {
            return nil
        }

        // Single-line $$formula$$
        let afterOpen = trimmedStart + 2
        if afterOpen < line.contentEnd {
            let trimmedEnd = trimTrailingWhitespace(units, from: afterOpen, end: line.contentEnd)
            if trimmedEnd >= afterOpen + 2 && units[trimmedEnd - 1] == ASCII.dollar && units[trimmedEnd - 2] == ASCII.dollar {
                let range = NSRange(location: line.start, length: line.contentEnd - line.start)
                let contentRange = NSRange(location: afterOpen, length: (trimmedEnd - 2) - afterOpen)
                let syn = [
                    NSRange(location: trimmedStart, length: 2),
                    NSRange(location: trimmedEnd - 2, length: 2)
                ]
                return (MarkdownSpan(kind: .mathBlock, range: range, contentRange: contentRange, syntaxRanges: syn), startIndex)
            }
            // Only treat as opening block delimiter if rest of line is whitespace
            if skipWhitespace(units, from: afterOpen, limit: line.contentEnd) < line.contentEnd {
                return nil
            }
        }

        // Multi-line $$ ... $$
        var j = startIndex + 1
        while j < lines.count {
            let cl = lines[j]
            let cs = skipWhitespace(units, from: cl.start, limit: cl.contentEnd)
            if cs + 1 < cl.contentEnd && units[cs] == ASCII.dollar && units[cs + 1] == ASCII.dollar {
                if skipWhitespace(units, from: cs + 2, limit: cl.contentEnd) >= cl.contentEnd {
                    let blockRange = NSRange(location: line.start, length: cl.contentEnd - line.start)
                    let bodyStart = min(line.end, cl.start)
                    let bodyRange = NSRange(location: bodyStart, length: max(0, cl.start - bodyStart))
                    let syn = [
                        NSRange(location: line.start, length: line.contentEnd - line.start),
                        NSRange(location: cl.start, length: cl.contentEnd - cl.start)
                    ]
                    return (MarkdownSpan(kind: .mathBlock, range: blockRange, contentRange: bodyRange, syntaxRanges: syn), j)
                }
            }
            j += 1
        }
        return nil
    }

    private func parseHeading(_ units: [UInt16], start: Int, end: Int, lineStart: Int) -> (level: Int, contentStart: Int)? {
        guard start < end && units[start] == ASCII.hash else { return nil }
        var p = start
        while p < end && units[p] == ASCII.hash { p += 1 }
        let level = p - start
        guard level >= 1 && level <= 6 else { return nil }
        if p == end {
            return (level, p)
        }
        guard units[p] == ASCII.space || units[p] == ASCII.tab else { return nil }
        while p < end && (units[p] == ASCII.space || units[p] == ASCII.tab) { p += 1 }
        return (level, p)
    }

    private func isHorizontalRule(_ units: [UInt16], start: Int, end: Int) -> Bool {
        guard start < end else { return false }
        let ch = units[start]
        guard ch == ASCII.minus || ch == ASCII.asterisk || ch == ASCII.underscore else { return false }
        var count = 0
        for p in start..<end {
            let u = units[p]
            if u == ch {
                count += 1
            } else if u != ASCII.space && u != ASCII.tab {
                return false
            }
        }
        return count >= 3
    }

    private func parseCalloutHeader(_ units: [UInt16], start: Int, end: Int) -> (kind: CalloutKind, title: String?, markerEnd: Int)? {
        guard start < end && units[start] == ASCII.greaterThan else { return nil }
        var p = start + 1
        if p < end && units[p] == ASCII.space { p += 1 }
        guard p + 3 < end, units[p] == ASCII.lBracket, units[p + 1] == ASCII.bang else { return nil }
        let nameStart = p + 2
        var nameEnd = nameStart
        while nameEnd < end && units[nameEnd] != ASCII.rBracket { nameEnd += 1 }
        guard nameEnd < end && nameEnd > nameStart else { return nil }
        let nameStr = decodeUTF16(units, nameStart, nameEnd).uppercased()
        guard let kind = CalloutKind(rawValue: nameStr) else { return nil }
        let afterBracket = nameEnd + 1
        let titleStart = skipWhitespace(units, from: afterBracket, limit: end)
        let title = titleStart < end ? decodeUTF16(units, titleStart, trimTrailingWhitespace(units, from: titleStart, end: end)) : nil
        return (kind, title, min(end, titleStart))
    }

    private func parseFootnoteDefinition(_ units: [UInt16], start: Int, end: Int) -> (id: String, contentStart: Int)? {
        guard start + 4 <= end, units[start] == ASCII.lBracket, units[start + 1] == ASCII.caret else { return nil }
        var p = start + 2
        while p < end && units[p] != ASCII.rBracket && units[p] != ASCII.space && units[p] != ASCII.tab {
            p += 1
        }
        guard p > start + 2, p + 1 < end, units[p] == ASCII.rBracket, units[p + 1] == ASCII.colon else { return nil }
        let id = decodeUTF16(units, start + 2, p)
        let contentStart = skipWhitespace(units, from: p + 2, limit: end)
        return (id, contentStart)
    }

    private func parseListItem(_ units: [UInt16], start: Int, end: Int, depth: Int) -> (kind: MarkdownSpan.Kind, contentStart: Int)? {
        guard start < end else { return nil }
        let first = units[start]

        // Bullet or Task (- / * / +)
        if first == ASCII.minus || first == ASCII.asterisk || first == ASCII.plus {
            guard start + 1 < end && (units[start + 1] == ASCII.space || units[start + 1] == ASCII.tab) else {
                return nil
            }
            let afterBullet = start + 2
            // Check task checkbox [ ] / [x] / [X]
            if afterBullet + 2 < end,
               units[afterBullet] == ASCII.lBracket,
               units[afterBullet + 2] == ASCII.rBracket {
                let state = units[afterBullet + 1]
                if state == ASCII.space || state == ASCII.lowerX || state == ASCII.upperX {
                    let afterBox = afterBullet + 3
                    if afterBox == end || units[afterBox] == ASCII.space || units[afterBox] == ASCII.tab {
                        let cStart = afterBox < end ? afterBox + 1 : end
                        return (.taskItem(depth: depth, checked: state != ASCII.space), cStart)
                    }
                }
            }
            return (.bulletItem(depth: depth), afterBullet)
        }

        // Ordered list (1. / 1))
        if isDigit(first) {
            var p = start
            var num = 0
            while p < end && isDigit(units[p]) && (p - start) < 9 {
                num = num * 10 + Int(units[p] - ASCII.zero)
                p += 1
            }
            guard p < end, (units[p] == ASCII.period || units[p] == ASCII.rParen) else { return nil }
            p += 1
            guard p < end && (units[p] == ASCII.space || units[p] == ASCII.tab) else { return nil }
            return (.orderedItem(depth: depth, number: num), p + 1)
        }

        return nil
    }

    // MARK: - Table Parser

    private func parseTableBlock(_ units: [UInt16], lines: [LineSlice], startIndex: Int) -> (table: ParsedTable, endLineIndex: Int)? {
        let headerLine = lines[startIndex]
        let sepLine = lines[startIndex + 1]
        guard lineContainsPipe(units, headerLine), lineContainsPipe(units, sepLine) else { return nil }
        guard let alignments = parseTableSeparator(units, sepLine), !alignments.isEmpty else { return nil }
        let headerCells = parseTableRowCells(units, headerLine, columnCount: alignments.count)
        guard !headerCells.isEmpty else { return nil }

        var rows: [[ParsedTable.Cell]] = [headerCells]
        var endIdx = startIndex + 1
        var j = startIndex + 2
        while j < lines.count {
            let rl = lines[j]
            let ts = skipWhitespace(units, from: rl.start, limit: rl.contentEnd)
            if ts >= rl.contentEnd || !lineContainsPipe(units, rl) {
                break
            }
            rows.append(parseTableRowCells(units, rl, columnCount: alignments.count))
            endIdx = j
            j += 1
        }

        let range = NSRange(location: headerLine.start, length: lines[endIdx].contentEnd - headerLine.start)
        return (ParsedTable(range: range, alignments: alignments, rows: rows), endIdx)
    }

    private func lineContainsPipe(_ units: [UInt16], _ line: LineSlice) -> Bool {
        for p in line.start..<line.contentEnd where units[p] == ASCII.pipe {
            return true
        }
        return false
    }

    private func parseTableSeparator(_ units: [UInt16], _ line: LineSlice) -> [TableColumnAlignment]? {
        var s = skipWhitespace(units, from: line.start, limit: line.contentEnd)
        var e = trimTrailingWhitespace(units, from: s, end: line.contentEnd)
        guard s < e else { return nil }
        if units[s] == ASCII.pipe { s += 1 }
        if e > s && units[e - 1] == ASCII.pipe { e -= 1 }
        guard s < e else { return nil }

        var alignments: [TableColumnAlignment] = []
        var cellStart = s
        var p = s
        while p <= e {
            if p == e || units[p] == ASCII.pipe {
                let cs = skipWhitespace(units, from: cellStart, limit: p)
                let ce = trimTrailingWhitespace(units, from: cs, end: p)
                guard cs < ce else { return nil }
                var cur = cs
                let leftColon = units[cur] == ASCII.colon
                if leftColon { cur += 1 }
                var endCur = ce
                let rightColon = endCur > cur && units[endCur - 1] == ASCII.colon
                if rightColon { endCur -= 1 }
                guard endCur > cur else { return nil }
                for k in cur..<endCur where units[k] != ASCII.minus { return nil }
                if leftColon && rightColon {
                    alignments.append(.center)
                } else if leftColon {
                    alignments.append(.left)
                } else if rightColon {
                    alignments.append(.right)
                } else {
                    alignments.append(.none)
                }
                cellStart = p + 1
            }
            p += 1
        }
        return alignments
    }

    private func parseTableRowCells(_ units: [UInt16], _ line: LineSlice, columnCount: Int) -> [ParsedTable.Cell] {
        var s = skipWhitespace(units, from: line.start, limit: line.contentEnd)
        var e = trimTrailingWhitespace(units, from: s, end: line.contentEnd)
        if s < e && units[s] == ASCII.pipe { s += 1 }
        if e > s && units[e - 1] == ASCII.pipe && !(e >= 2 && units[e - 2] == ASCII.backslash) {
            e -= 1
        }

        var cells: [ParsedTable.Cell] = []
        var cellStart = s
        var p = s
        while p <= e {
            let isUnescapedPipe = p < e && units[p] == ASCII.pipe && (p == s || units[p - 1] != ASCII.backslash)
            if p == e || isUnescapedPipe {
                let rawRange = NSRange(location: cellStart, length: p - cellStart)
                let isStart = skipWhitespace(units, from: cellStart, limit: p)
                let isEnd = trimTrailingWhitespace(units, from: isStart, end: p)
                let innerRange = NSRange(location: isStart, length: max(0, isEnd - isStart))
                let text = decodeUTF16(units, isStart, isEnd).replacingOccurrences(of: "\\|", with: "|")
                cells.append(ParsedTable.Cell(text: text, range: rawRange, innerRange: innerRange))
                cellStart = p + 1
            }
            p += 1
        }
        while cells.count < columnCount {
            let endLoc = e
            cells.append(ParsedTable.Cell(text: "", range: NSRange(location: endLoc, length: 0), innerRange: NSRange(location: endLoc, length: 0)))
        }
        if cells.count > columnCount {
            cells = Array(cells.prefix(columnCount))
        }
        return cells
    }

    // MARK: - Inline Parser

    private func parseInline(
        _ units: [UInt16],
        start: Int,
        end: Int,
        isAloneOnLine: Bool,
        spans: inout [MarkdownSpan],
        wikiLinks: inout [ParsedWikiLink],
        embeds: inout [ParsedWikiLink],
        attachments: inout [ParsedAttachmentRef],
        footnoteRefs: inout [(id: String, range: NSRange)],
        recordTag: (String) -> Void,
        hasCode: inout Bool,
        hasWikilinks: inout Bool,
        imageCount: inout Int,
        fileCount: inout Int
    ) {
        var i = start
        while i < end {
            let ch = units[i]

            // 1. Backslash escape
            if ch == ASCII.backslash && i + 1 < end && isASCIIPunctuation(units[i + 1]) {
                spans.append(MarkdownSpan(
                    kind: .escape,
                    range: NSRange(location: i, length: 2),
                    contentRange: NSRange(location: i + 1, length: 1),
                    syntaxRanges: [NSRange(location: i, length: 1)]
                ))
                i += 2
                continue
            }

            // 2. Inline code (`...` or ``...``)
            if ch == ASCII.backtick {
                var ticks = 0
                while i + ticks < end && units[i + ticks] == ASCII.backtick { ticks += 1 }
                if let closeIdx = findClosingTicks(units, from: i + ticks, end: end, count: ticks) {
                    hasCode = true
                    let range = NSRange(location: i, length: (closeIdx + ticks) - i)
                    let contentRange = NSRange(location: i + ticks, length: closeIdx - (i + ticks))
                    spans.append(MarkdownSpan(
                        kind: .inlineCode,
                        range: range,
                        contentRange: contentRange,
                        syntaxRanges: [
                            NSRange(location: i, length: ticks),
                            NSRange(location: closeIdx, length: ticks)
                        ]
                    ))
                    i = closeIdx + ticks
                    continue
                }
                i += ticks
                continue
            }

            // 3. Inline math ($...$)
            if ch == ASCII.dollar && (i + 1 < end && units[i + 1] != ASCII.dollar && units[i + 1] != ASCII.space && units[i + 1] != ASCII.tab) {
                if let closeIdx = findClosingSingleDollar(units, from: i + 1, end: end) {
                    let range = NSRange(location: i, length: (closeIdx + 1) - i)
                    let contentRange = NSRange(location: i + 1, length: closeIdx - (i + 1))
                    spans.append(MarkdownSpan(
                        kind: .inlineMath,
                        range: range,
                        contentRange: contentRange,
                        syntaxRanges: [
                            NSRange(location: i, length: 1),
                            NSRange(location: closeIdx, length: 1)
                        ]
                    ))
                    i = closeIdx + 1
                    continue
                }
            }

            // 4a. Obsidian Embed (![[Note]], ![[Note#Heading]], ![[Note/Heading]], or media ![[photo.png]])
            if ch == ASCII.bang && i + 2 < end && units[i + 1] == ASCII.lBracket && units[i + 2] == ASCII.lBracket {
                if let closeIdx = findDoubleChar(units, from: i + 3, end: end, ch: ASCII.rBracket) {
                    let innerStart = i + 3
                    let innerEnd = closeIdx
                    if innerEnd > innerStart {
                        let innerStr = decodeUTF16(units, innerStart, innerEnd)
                        let range = NSRange(location: i, length: (closeIdx + 2) - i)
                        let contentRange = NSRange(location: innerStart, length: innerEnd - innerStart)
                        let syntaxRanges = [
                            NSRange(location: i, length: 3),
                            NSRange(location: closeIdx, length: 2)
                        ]
                        if let media = parseObsidianMediaEmbed(innerStr) {
                            if media.isImage {
                                spans.append(MarkdownSpan(
                                    kind: .image(alt: media.alt, source: media.filename, width: media.width),
                                    range: range,
                                    contentRange: contentRange,
                                    syntaxRanges: [range]
                                ))
                                attachments.append(ParsedAttachmentRef(
                                    filename: media.filename,
                                    altText: media.alt,
                                    isImageSyntax: true,
                                    width: media.width,
                                    range: range
                                ))
                                imageCount += 1
                            } else {
                                spans.append(MarkdownSpan(
                                    kind: .fileAttachment(label: media.alt.isEmpty ? media.filename : media.alt, source: media.filename),
                                    range: range,
                                    contentRange: contentRange,
                                    syntaxRanges: syntaxRanges
                                ))
                                attachments.append(ParsedAttachmentRef(
                                    filename: media.filename,
                                    altText: media.alt,
                                    isImageSyntax: false,
                                    width: nil,
                                    range: range
                                ))
                                fileCount += 1
                            }
                        } else {
                            let parsed = parseWikiLinkInner(innerStr)
                            let targetNote = parsed.note ?? ""
                            spans.append(MarkdownSpan(
                                kind: .embed(targetNote: targetNote, targetHeading: parsed.heading),
                                range: range,
                                contentRange: contentRange,
                                syntaxRanges: syntaxRanges
                            ))
                            embeds.append(ParsedWikiLink(
                                targetNote: parsed.note,
                                targetHeading: parsed.heading,
                                alias: parsed.alias,
                                range: range
                            ))
                            hasWikilinks = true
                        }
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            // 4b. Image / Attachment (![alt](src){width=N})
            if ch == ASCII.bang && i + 1 < end && units[i + 1] == ASCII.lBracket {
                if let img = parseMarkdownLinkOrImage(units, start: i + 1, end: end, isImage: true, allowPreviewSuffix: false) {
                    let fullStart = i
                    let fullEnd = img.end
                    let range = NSRange(location: fullStart, length: fullEnd - fullStart)
                    let contentRange = NSRange(location: img.labelStart, length: img.labelEnd - img.labelStart)
                    let src = img.destination
                    let alt = decodeUTF16(units, img.labelStart, img.labelEnd)
                    spans.append(MarkdownSpan(
                        kind: .image(alt: alt, source: src, width: img.width),
                        range: range,
                        contentRange: contentRange,
                        syntaxRanges: [range]
                    ))
                    attachments.append(ParsedAttachmentRef(
                        filename: src,
                        altText: alt,
                        isImageSyntax: true,
                        width: img.width,
                        range: range
                    ))
                    let kind = AttachmentKind.from(filename: src)
                    if kind == .image || kind == .gif { imageCount += 1 } else { fileCount += 1 }
                    i = fullEnd
                    continue
                }
            }

            // 5. Wiki link ([[Note]], [[Note|alias]], [[Note/Heading]], [[/Heading]])
            if ch == ASCII.lBracket && i + 1 < end && units[i + 1] == ASCII.lBracket {
                if let closeIdx = findDoubleChar(units, from: i + 2, end: end, ch: ASCII.rBracket) {
                    let innerStart = i + 2
                    let innerEnd = closeIdx
                    if innerEnd > innerStart {
                        let innerStr = decodeUTF16(units, innerStart, innerEnd)
                        let parsed = parseWikiLinkInner(innerStr)
                        let range = NSRange(location: i, length: (closeIdx + 2) - i)
                        // If alias present, displayed content is the alias; otherwise target
                        var contentRange = NSRange(location: innerStart, length: innerEnd - innerStart)
                        var syntaxRanges: [NSRange] = [
                            NSRange(location: i, length: 2),
                            NSRange(location: closeIdx, length: 2)
                        ]
                        if let pipeOffset = findChar(units, from: innerStart, end: innerEnd, ch: ASCII.pipe) {
                            contentRange = NSRange(location: pipeOffset + 1, length: innerEnd - (pipeOffset + 1))
                            syntaxRanges = [
                                NSRange(location: i, length: (pipeOffset + 1) - i),
                                NSRange(location: closeIdx, length: 2)
                            ]
                        }
                        spans.append(MarkdownSpan(
                            kind: .wikiLink(targetNote: parsed.note, targetHeading: parsed.heading, alias: parsed.alias),
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: syntaxRanges
                        ))
                        wikiLinks.append(ParsedWikiLink(
                            targetNote: parsed.note,
                            targetHeading: parsed.heading,
                            alias: parsed.alias,
                            range: range
                        ))
                        hasWikilinks = true
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            // 6. Footnote reference ([^id])
            if ch == ASCII.lBracket && i + 2 < end && units[i + 1] == ASCII.caret {
                var p = i + 2
                while p < end && units[p] != ASCII.rBracket && units[p] != ASCII.space && units[p] != ASCII.tab {
                    p += 1
                }
                if p > i + 2 && p < end && units[p] == ASCII.rBracket && (p + 1 >= end || units[p + 1] != ASCII.colon) {
                    let id = decodeUTF16(units, i + 2, p)
                    let range = NSRange(location: i, length: (p + 1) - i)
                    let contentRange = NSRange(location: i + 2, length: p - (i + 2))
                    spans.append(MarkdownSpan(
                        kind: .footnoteReference(id: id),
                        range: range,
                        contentRange: contentRange,
                        syntaxRanges: [NSRange(location: i, length: 2), NSRange(location: p, length: 1)]
                    ))
                    footnoteRefs.append((id: id, range: range))
                    i = p + 1
                    continue
                }
            }

            // 7. Markdown link or file attachment ([label](dest))
            if ch == ASCII.lBracket {
                if let link = parseMarkdownLinkOrImage(units, start: i, end: end, isImage: false, allowPreviewSuffix: isAloneOnLine && i == start) {
                    let range = NSRange(location: i, length: link.end - i)
                    let contentRange = NSRange(location: link.labelStart, length: link.labelEnd - link.labelStart)
                    let label = decodeUTF16(units, link.labelStart, link.labelEnd)
                    let dest = link.destination
                    let syn = [
                        NSRange(location: i, length: 1),
                        NSRange(location: link.labelEnd, length: link.end - link.labelEnd)
                    ]
                    if isLocalAttachmentRef(dest) {
                        spans.append(MarkdownSpan(
                            kind: .fileAttachment(label: label, source: dest),
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: syn
                        ))
                        attachments.append(ParsedAttachmentRef(
                            filename: dest,
                            altText: label,
                            isImageSyntax: false,
                            width: nil,
                            range: range
                        ))
                        fileCount += 1
                    } else {
                        spans.append(MarkdownSpan(
                            kind: .link(label: label, url: dest, isPreview: link.isPreview),
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: syn
                        ))
                    }
                    i = link.end
                    continue
                }
            }

            // 8. Bare URL (https://, http://, mailto:)
            if (ch == ASCII.lowerH || ch == ASCII.lowerM),
               (i == start || isTagOrURLBoundaryBefore(units[i - 1])),
               let bare = parseBareURL(units, start: i, end: end, allowPreviewSuffix: isAloneOnLine && i == start) {
                let range = NSRange(location: i, length: bare.fullEnd - i)
                let contentRange = NSRange(location: i, length: bare.urlEnd - i)
                var syn: [NSRange] = []
                if bare.fullEnd > bare.urlEnd {
                    syn.append(NSRange(location: bare.urlEnd, length: bare.fullEnd - bare.urlEnd))
                }
                spans.append(MarkdownSpan(
                    kind: .bareURL(url: bare.url, isPreview: bare.isPreview),
                    range: range,
                    contentRange: contentRange,
                    syntaxRanges: syn
                ))
                i = bare.fullEnd
                continue
            }

            // 9. Multi-color Highlighter (==text== or =={color}text==)
            if ch == ASCII.equals && i + 1 < end && units[i + 1] == ASCII.equals {
                if let closeIdx = findDoubleChar(units, from: i + 2, end: end, ch: ASCII.equals), closeIdx > i + 2 {
                    var color: HighlightColor = .yellow
                    var contentStart = i + 2
                    if contentStart < closeIdx && units[contentStart] == ASCII.lBrace,
                       let rBrace = findChar(units, from: contentStart + 1, end: closeIdx, ch: ASCII.rBrace) {
                        let colorStr = decodeUTF16(units, contentStart + 1, rBrace).lowercased()
                        if let parsedColor = HighlightColor(rawValue: colorStr) {
                            color = parsedColor
                            contentStart = rBrace + 1
                        }
                    }
                    if contentStart < closeIdx {
                        let range = NSRange(location: i, length: (closeIdx + 2) - i)
                        let contentRange = NSRange(location: contentStart, length: closeIdx - contentStart)
                        spans.append(MarkdownSpan(
                            kind: .highlight(color: color),
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [
                                NSRange(location: i, length: contentStart - i),
                                NSRange(location: closeIdx, length: 2)
                            ]
                        ))
                        parseInline(
                            units, start: contentStart, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            // 10. Strikethrough (~~text~~) and Underline (~text~)
            if ch == ASCII.tilde {
                if i + 1 < end && units[i + 1] == ASCII.tilde {
                    if let closeIdx = findDoubleChar(units, from: i + 2, end: end, ch: ASCII.tilde), closeIdx > i + 2 {
                        let range = NSRange(location: i, length: (closeIdx + 2) - i)
                        let contentRange = NSRange(location: i + 2, length: closeIdx - (i + 2))
                        spans.append(MarkdownSpan(
                            kind: .strikethrough,
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [NSRange(location: i, length: 2), NSRange(location: closeIdx, length: 2)]
                        ))
                        parseInline(
                            units, start: i + 2, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 2
                        continue
                    }
                } else if i + 1 < end && units[i + 1] != ASCII.space && units[i + 1] != ASCII.tab {
                    if let closeIdx = findSingleDelimiter(units, from: i + 1, end: end, ch: ASCII.tilde), closeIdx > i + 1 {
                        let range = NSRange(location: i, length: (closeIdx + 1) - i)
                        let contentRange = NSRange(location: i + 1, length: closeIdx - (i + 1))
                        spans.append(MarkdownSpan(
                            kind: .underline,
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [NSRange(location: i, length: 1), NSRange(location: closeIdx, length: 1)]
                        ))
                        parseInline(
                            units, start: i + 1, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            // 11. Bold+Italic (***), Bold (** / __), Italic (* / _)
            if ch == ASCII.asterisk || ch == ASCII.underscore {
                let isUnderscore = (ch == ASCII.underscore)
                let prevIsWord = i > start && isWordChar(units[i - 1])
                if !(isUnderscore && prevIsWord) {
                    // ***bold italic***
                    if i + 2 < end && units[i + 1] == ch && units[i + 2] == ch,
                       let closeIdx = findTripleChar(units, from: i + 3, end: end, ch: ch), closeIdx > i + 3 {
                        let range = NSRange(location: i, length: (closeIdx + 3) - i)
                        let contentRange = NSRange(location: i + 3, length: closeIdx - (i + 3))
                        spans.append(MarkdownSpan(
                            kind: .boldItalic,
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [NSRange(location: i, length: 3), NSRange(location: closeIdx, length: 3)]
                        ))
                        parseInline(
                            units, start: i + 3, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 3
                        continue
                    }
                    // **bold** or __bold__
                    if i + 1 < end && units[i + 1] == ch && (i + 2 < end && units[i + 2] != ASCII.space),
                       let closeIdx = findDoubleChar(units, from: i + 2, end: end, ch: ch),
                       closeIdx > i + 2,
                       units[closeIdx - 1] != ASCII.space,
                       !(isUnderscore && closeIdx + 2 < end && isWordChar(units[closeIdx + 2])) {
                        let range = NSRange(location: i, length: (closeIdx + 2) - i)
                        let contentRange = NSRange(location: i + 2, length: closeIdx - (i + 2))
                        spans.append(MarkdownSpan(
                            kind: .bold,
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [NSRange(location: i, length: 2), NSRange(location: closeIdx, length: 2)]
                        ))
                        parseInline(
                            units, start: i + 2, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 2
                        continue
                    }
                    // *italic* or _italic_
                    if i + 1 < end && units[i + 1] != ch && units[i + 1] != ASCII.space,
                       let closeIdx = findSingleDelimiter(units, from: i + 1, end: end, ch: ch),
                       closeIdx > i + 1,
                       units[closeIdx - 1] != ASCII.space,
                       !(isUnderscore && closeIdx + 1 < end && isWordChar(units[closeIdx + 1])) {
                        let range = NSRange(location: i, length: (closeIdx + 1) - i)
                        let contentRange = NSRange(location: i + 1, length: closeIdx - (i + 1))
                        spans.append(MarkdownSpan(
                            kind: .italic,
                            range: range,
                            contentRange: contentRange,
                            syntaxRanges: [NSRange(location: i, length: 1), NSRange(location: closeIdx, length: 1)]
                        ))
                        parseInline(
                            units, start: i + 1, end: closeIdx, isAloneOnLine: false,
                            spans: &spans, wikiLinks: &wikiLinks, embeds: &embeds, attachments: &attachments,
                            footnoteRefs: &footnoteRefs, recordTag: recordTag,
                            hasCode: &hasCode, hasWikilinks: &hasWikilinks,
                            imageCount: &imageCount, fileCount: &fileCount
                        )
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            // 12. Nested Inline Tags (#tag, #nested/tag, #multi word tag#)
            if ch == ASCII.hash && (i == start || isTagOrURLBoundaryBefore(units[i - 1])) {
                if let tag = parseTag(units, start: i, end: end) {
                    let range = NSRange(location: i, length: tag.end - i)
                    let contentRange = NSRange(location: i + 1, length: tag.contentEnd - (i + 1))
                    var syn = [NSRange(location: i, length: 1)]
                    if tag.hasClosingHash {
                        syn.append(NSRange(location: tag.end - 1, length: 1))
                    }
                    spans.append(MarkdownSpan(
                        kind: .tag(path: tag.path),
                        range: range,
                        contentRange: contentRange,
                        syntaxRanges: syn
                    ))
                    recordTag(tag.path)
                    i = tag.end
                    continue
                }
            }

            i += 1
        }
    }

    // MARK: - Inline Sub-Parsers

    private struct ParsedLinkData {
        let labelStart: Int
        let labelEnd: Int
        let destination: String
        let width: Int?
        let isPreview: Bool
        let end: Int
    }

    private func parseMarkdownLinkOrImage(
        _ units: [UInt16],
        start: Int,
        end: Int,
        isImage: Bool,
        allowPreviewSuffix: Bool
    ) -> ParsedLinkData? {
        guard start < end && units[start] == ASCII.lBracket else { return nil }
        var p = start + 1
        var bracketDepth = 1
        while p < end && bracketDepth > 0 {
            if units[p] == ASCII.backslash && p + 1 < end {
                p += 2
                continue
            }
            if units[p] == ASCII.lBracket { bracketDepth += 1 }
            else if units[p] == ASCII.rBracket { bracketDepth -= 1 }
            p += 1
        }
        guard bracketDepth == 0 else { return nil }
        let labelEnd = p - 1
        guard p < end && units[p] == ASCII.lParen else { return nil }
        let destStart = p + 1
        var destEnd = destStart
        var finalParen = -1

        if destStart < end && units[destStart] == ASCII.lessThan {
            // Angle-bracketed destination supporting spaces: [name](<file name.png>)
            var q = destStart + 1
            while q < end && units[q] != ASCII.greaterThan { q += 1 }
            guard q + 1 < end && units[q] == ASCII.greaterThan && units[q + 1] == ASCII.rParen else { return nil }
            destEnd = q
            finalParen = q + 1
        } else {
            var q = destStart
            var parenDepth = 0
            while q < end {
                let u = units[q]
                if u == ASCII.backslash && q + 1 < end {
                    q += 2
                    continue
                }
                if u == ASCII.lParen {
                    parenDepth += 1
                } else if u == ASCII.rParen {
                    if parenDepth == 0 {
                        destEnd = q
                        finalParen = q
                        break
                    }
                    parenDepth -= 1
                }
                q += 1
            }
        }
        guard finalParen >= 0 else { return nil }

        let actualDestStart = (destStart < end && units[destStart] == ASCII.lessThan) ? destStart + 1 : destStart
        let dest = decodeUTF16(units, actualDestStart, destEnd).trimmingCharacters(in: .whitespaces)
        guard !dest.isEmpty else { return nil }

        var finalEnd = finalParen + 1
        var width: Int? = nil
        var isPreview = false

        // Optional {width=320} for images
        if isImage, let attr = parseWidthAttribute(units, start: finalEnd, end: end) {
            width = attr.width
            finalEnd = attr.end
        }

        // Optional {preview} when alone on line
        if allowPreviewSuffix, let previewEnd = parsePreviewAttribute(units, start: finalEnd, end: end) {
            if skipWhitespace(units, from: previewEnd, limit: end) >= end {
                isPreview = true
                finalEnd = previewEnd
            }
        }

        return ParsedLinkData(
            labelStart: start + 1,
            labelEnd: labelEnd,
            destination: dest,
            width: width,
            isPreview: isPreview,
            end: finalEnd
        )
    }

    private func parseWidthAttribute(_ units: [UInt16], start: Int, end: Int) -> (width: Int, end: Int)? {
        guard start < end && units[start] == ASCII.lBrace else { return nil }
        guard let close = findChar(units, from: start + 1, end: end, ch: ASCII.rBrace) else { return nil }
        let body = decodeUTF16(units, start + 1, close).trimmingCharacters(in: .whitespaces)
        guard body.lowercased().hasPrefix("width="),
              let val = Int(body.dropFirst(6)),
              val > 0 else {
            return nil
        }
        return (val, close + 1)
    }

    private func parsePreviewAttribute(_ units: [UInt16], start: Int, end: Int) -> Int? {
        let p = skipWhitespace(units, from: start, limit: end)
        guard p < end && units[p] == ASCII.lBrace else { return nil }
        guard let close = findChar(units, from: p + 1, end: end, ch: ASCII.rBrace) else { return nil }
        let body = decodeUTF16(units, p + 1, close).trimmingCharacters(in: .whitespaces).lowercased()
        guard body == "preview" else { return nil }
        return close + 1
    }

    private func parseBareURL(_ units: [UInt16], start: Int, end: Int, allowPreviewSuffix: Bool) -> (url: String, urlEnd: Int, fullEnd: Int, isPreview: Bool)? {
        let prefixes = ["https://", "http://", "mailto:"]
        var matched = false
        for prefix in prefixes {
            let pu = Array(prefix.utf16)
            if start + pu.count <= end {
                var ok = true
                for k in 0..<pu.count where units[start + k] != pu[k] {
                    ok = false
                    break
                }
                if ok { matched = true; break }
            }
        }
        guard matched else { return nil }

        var p = start
        while p < end && units[p] != ASCII.space && units[p] != ASCII.tab && units[p] != ASCII.lessThan && units[p] != ASCII.greaterThan {
            p += 1
        }
        // Strip trailing sentence punctuation
        while p > start {
            let last = units[p - 1]
            if last == ASCII.period || last == ASCII.comma || last == ASCII.semicolon || last == ASCII.colon || last == ASCII.bang || last == ASCII.question {
                p -= 1
            } else if last == ASCII.rParen {
                // Keep ')' if balanced inside URL
                var opens = 0, closes = 0
                for k in start..<p {
                    if units[k] == ASCII.lParen { opens += 1 }
                    else if units[k] == ASCII.rParen { closes += 1 }
                }
                if closes > opens { p -= 1 } else { break }
            } else {
                break
            }
        }
        guard p > start + 8 else { return nil }
        let url = decodeUTF16(units, start, p)
        var fullEnd = p
        var isPreview = false
        if allowPreviewSuffix, let previewEnd = parsePreviewAttribute(units, start: p, end: end) {
            if skipWhitespace(units, from: previewEnd, limit: end) >= end {
                isPreview = true
                fullEnd = previewEnd
            }
        }
        return (url, p, fullEnd, isPreview)
    }

    private func parseObsidianMediaEmbed(_ raw: String) -> (filename: String, alt: String, width: Int?, isImage: Bool)? {
        let filenamePart: String
        let optionPart: String?
        if let pipe = raw.firstIndex(of: "|") {
            filenamePart = String(raw[..<pipe]).trimmingCharacters(in: .whitespaces)
            let opt = String(raw[raw.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
            optionPart = opt.isEmpty ? nil : opt
        } else {
            filenamePart = raw.trimmingCharacters(in: .whitespaces)
            optionPart = nil
        }
        guard !filenamePart.isEmpty else { return nil }
        let ext = (filenamePart as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "tiff", "tif", "bmp", "avif"]
        let fileExts: Set<String> = ["pdf", "m4a", "mp3", "wav", "mp4", "mov", "aac", "ogg", "flac", "caf", "webm", "m4v", "mkv", "engramsketch"]

        if imageExts.contains(ext) {
            var width: Int? = nil
            var alt = ""
            if let opt = optionPart {
                if let w = Int(opt), w > 0 {
                    width = w
                } else if let xIdx = opt.lowercased().firstIndex(of: "x"),
                          let w = Int(opt[..<xIdx]), w > 0 {
                    width = w
                } else {
                    alt = opt
                }
            }
            return (filenamePart, alt, width, true)
        }
        if fileExts.contains(ext) {
            return (filenamePart, optionPart ?? filenamePart, nil, false)
        }
        return nil
    }

    private func parseWikiLinkInner(_ raw: String) -> (note: String?, heading: String?, alias: String?) {
        let targetPart: String
        let alias: String?
        if let pipe = raw.firstIndex(of: "|") {
            targetPart = String(raw[..<pipe]).trimmingCharacters(in: .whitespaces)
            let a = String(raw[raw.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
            alias = a.isEmpty ? nil : a
        } else {
            targetPart = raw.trimmingCharacters(in: .whitespaces)
            alias = nil
        }

        if targetPart.hasPrefix("#") || targetPart.hasPrefix("/") {
            let heading = String(targetPart.dropFirst()).trimmingCharacters(in: .whitespaces)
            return (nil, heading.isEmpty ? nil : heading, alias)
        }
        if let hash = targetPart.firstIndex(of: "#") {
            let note = String(targetPart[..<hash]).trimmingCharacters(in: .whitespaces)
            let heading = String(targetPart[targetPart.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
            return (note.isEmpty ? nil : note, heading.isEmpty ? nil : heading, alias)
        }
        if let slash = targetPart.firstIndex(of: "/") {
            let note = String(targetPart[..<slash]).trimmingCharacters(in: .whitespaces)
            let heading = String(targetPart[targetPart.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            return (note.isEmpty ? nil : note, heading.isEmpty ? nil : heading, alias)
        }
        return (targetPart.isEmpty ? nil : targetPart, nil, alias)
    }

    private func parseTag(_ units: [UInt16], start: Int, end: Int) -> (path: String, contentEnd: Int, end: Int, hasClosingHash: Bool)? {
        guard start + 1 < end else { return nil }
        let next = units[start + 1]
        // Cannot start with space, tab, or another #
        if next == ASCII.space || next == ASCII.tab || next == ASCII.hash || next == ASCII.slash {
            return nil
        }

        // Check for multi-word tag: #multi word tag#
        // Look ahead on same line for a closing '#' preceded by non-space/non-backslash and followed by boundary.
        var multiClose: Int? = nil
        var sawSpace = false
        var scan = start + 1
        while scan < end {
            let u = units[scan]
            if u == ASCII.backslash {
                break
            }
            if u == ASCII.hash {
                let followedByTagChar = (scan + 1 < end && isTagChar(units[scan + 1]))
                if sawSpace && !followedByTagChar && scan > start + 1 && units[scan - 1] != ASCII.space && units[scan - 1] != ASCII.tab {
                    multiClose = scan
                }
                break
            }
            if u == ASCII.space {
                sawSpace = true
            } else if u == ASCII.tab || u == ASCII.lBracket || u == ASCII.rBracket || u == ASCII.backtick || u == ASCII.bang {
                break
            }
            scan += 1
        }
        if let close = multiClose {
            let raw = normalizeTagPath(decodeUTF16(units, start + 1, close))
            if isValidTagPath(raw) {
                return (raw, close, close + 1, true)
            }
        }

        // Single-word / nested tag: #work/projects/engram
        var p = start + 1
        while p < end && isTagChar(units[p]) {
            p += 1
        }
        // Trim trailing '/' or punctuation
        while p > start + 1 && (units[p - 1] == ASCII.slash || units[p - 1] == ASCII.period || units[p - 1] == ASCII.comma || units[p - 1] == ASCII.minus) {
            p -= 1
        }
        guard p > start + 1 else { return nil }
        let raw = normalizeTagPath(decodeUTF16(units, start + 1, p))
        guard isValidTagPath(raw) else { return nil }
        return (raw, p, p, false)
    }

    private func normalizeTagPath(_ raw: String) -> String {
        raw.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    private func isValidTagPath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        // Reject pure numbers like #123 or #2026
        let nonDigitSlash = path.unicodeScalars.contains { !CharacterSet.decimalDigits.contains($0) && $0 != "/" }
        return nonDigitSlash
    }

    private func isLocalAttachmentRef(_ dest: String) -> Bool {
        let lower = dest.lowercased()
        if lower.contains("://") || lower.hasPrefix("mailto:") || lower.hasPrefix("#") || lower.hasPrefix("engram:") {
            return false
        }
        return !dest.isEmpty
    }

    // MARK: - Title, Snippet & Stats

    private func deriveTitleAndSnippet(units: [UInt16], lines: [LineSlice], frontMatterEndLine: Int?) -> (String, String) {
        let startLine = (frontMatterEndLine ?? -1) + 1
        var title = ""
        var titleLineIdx: Int? = nil

        for idx in startLine..<lines.count {
            let l = lines[idx]
            let s = skipWhitespace(units, from: l.start, limit: l.contentEnd)
            if s >= l.contentEnd { continue }
            if isHorizontalRule(units, start: s, end: l.contentEnd) { continue }
            var textStart = s
            if let h = parseHeading(units, start: s, end: l.contentEnd, lineStart: l.start) {
                textStart = h.contentStart
            }
            let raw = decodeUTF16(units, textStart, l.contentEnd)
            let cleaned = stripInlineFormatting(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                title = cleaned
                titleLineIdx = idx
                break
            }
        }

        var snippetParts: [String] = []
        var snippetLen = 0
        let bodyStart = (titleLineIdx ?? (startLine - 1)) + 1
        if bodyStart < lines.count {
            for idx in bodyStart..<lines.count {
                let l = lines[idx]
                let s = skipWhitespace(units, from: l.start, limit: l.contentEnd)
                if s >= l.contentEnd { continue }
                if isHorizontalRule(units, start: s, end: l.contentEnd) { continue }
                if units[s] == ASCII.backtick || units[s] == ASCII.tilde {
                    if parseCodeFenceOpen(units, start: s, end: l.contentEnd) != nil { continue }
                }
                let raw = decodeUTF16(units, s, l.contentEnd)
                let cleaned = stripInlineFormatting(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty { continue }
                snippetParts.append(cleaned)
                snippetLen += cleaned.count + 1
                if snippetLen >= 220 { break }
            }
        }

        let snippet = String(snippetParts.joined(separator: " ").prefix(220))
        return (title, snippet)
    }

    private func stripInlineFormatting(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)

        // 1. Strip leading blockquote markers (`> `), heading prefixes (`# `..`###### `), and list/task markers
        while s.hasPrefix("> ") {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("#") {
            var hashCount = 0
            var idx = s.startIndex
            while idx < s.endIndex && s[idx] == "#" && hashCount < 6 {
                hashCount += 1
                idx = s.index(after: idx)
            }
            if hashCount >= 1 && hashCount <= 6 && idx < s.endIndex && (s[idx] == " " || s[idx] == "\t") {
                while idx < s.endIndex && (s[idx] == " " || s[idx] == "\t") {
                    idx = s.index(after: idx)
                }
                s = String(s[idx...])
            }
        }
        for prefix in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "* [X] ", "+ [ ] ", "+ [x] ", "+ [X] ", "- ", "* ", "+ "] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
                break
            }
        }

        // 2. Strip image embeds (`![alt](url){width=N}`, `![[image.ext]]`) and unwrap links (`[label](url)` -> `label`)
        s = stripLinksAndImagesForSnippet(s)

        // 3. Strip multi-character inline delimiters
        s = s.replacingOccurrences(of: "***", with: "")
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        s = s.replacingOccurrences(of: "~~", with: "")
        s = s.replacingOccurrences(of: "==", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        s = s.replacingOccurrences(of: "[[", with: "")
        s = s.replacingOccurrences(of: "]]", with: "")

        // 4. Strip paired single `*italic*` and `_italic_` delimiters without breaking snake_case or math (`2 * 3`)
        s = stripPairedSingleEmphasis(s)

        // 5. Collapse excess spaces left behind by removed inline images
        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private func stripLinksAndImagesForSnippet(_ text: String) -> String {
        let units = Array(text.utf16)
        let n = units.count
        guard n > 0 else { return text }

        var out: [UInt16] = []
        out.reserveCapacity(n)
        var i = 0

        while i < n {
            let ch = units[i]

            if ch == ASCII.backslash && i + 1 < n {
                out.append(ch)
                out.append(units[i + 1])
                i += 2
                continue
            }

            // Obsidian media image embed `![[photo.png]]`
            if ch == ASCII.bang && i + 2 < n && units[i + 1] == ASCII.lBracket && units[i + 2] == ASCII.lBracket,
               let closeIdx = findDoubleChar(units, from: i + 3, end: n, ch: ASCII.rBracket),
               closeIdx > i + 3 {
                let innerStr = decodeUTF16(units, i + 3, closeIdx)
                if let media = parseObsidianMediaEmbed(innerStr), media.isImage {
                    i = closeIdx + 2
                    continue
                }
            }

            // Markdown image `![alt](dest)` (+ optional `{width=N}`)
            if ch == ASCII.bang && i + 1 < n && units[i + 1] == ASCII.lBracket,
               let img = parseMarkdownLinkOrImage(units, start: i + 1, end: n, isImage: true, allowPreviewSuffix: false) {
                i = img.end
                continue
            }

            // Markdown link `[label](url)` -> `label` (skip `[[wiki]]` and `[^footnote]`)
            if ch == ASCII.lBracket,
               !(i + 1 < n && (units[i + 1] == ASCII.lBracket || units[i + 1] == ASCII.caret)),
               let link = parseMarkdownLinkOrImage(units, start: i, end: n, isImage: false, allowPreviewSuffix: true) {
                if link.labelEnd > link.labelStart {
                    let label = decodeUTF16(units, link.labelStart, link.labelEnd)
                    if label.contains("[") {
                        out.append(contentsOf: stripLinksAndImagesForSnippet(label).utf16)
                    } else {
                        out.append(contentsOf: units[link.labelStart..<link.labelEnd])
                    }
                }
                i = link.end
                continue
            }

            out.append(ch)
            i += 1
        }

        return String(decoding: out, as: UTF16.self)
    }

    private func stripPairedSingleEmphasis(_ text: String) -> String {
        let units = Array(text.utf16)
        let n = units.count
        guard n >= 3 else { return text }

        func stripRange(_ start: Int, _ end: Int, into out: inout [UInt16]) {
            var i = start
            while i < end {
                let ch = units[i]

                if ch == ASCII.backslash && i + 1 < end {
                    out.append(ch)
                    out.append(units[i + 1])
                    i += 2
                    continue
                }

                if ch == ASCII.asterisk || ch == ASCII.underscore {
                    let isUnderscore = (ch == ASCII.underscore)
                    let prevIsWord = i > start && isWordChar(units[i - 1])
                    let nextIsSpace = (i + 1 >= end) || units[i + 1] == ASCII.space || units[i + 1] == ASCII.tab
                    let nextIsSame = (i + 1 < end) && units[i + 1] == ch
                    let isDigitMathMultiply = !isUnderscore
                        && i > start && isDigit(units[i - 1])
                        && i + 1 < end && isDigit(units[i + 1])

                    if !(isUnderscore && prevIsWord) && !nextIsSpace && !nextIsSame && !isDigitMathMultiply {
                        if let closeIdx = findClosingSingleEmphasis(units, from: i + 1, end: end, ch: ch),
                           closeIdx > i + 1 {
                            stripRange(i + 1, closeIdx, into: &out)
                            i = closeIdx + 1
                            continue
                        }
                    }
                }

                out.append(ch)
                i += 1
            }
        }

        var out: [UInt16] = []
        out.reserveCapacity(n)
        stripRange(0, n, into: &out)
        return String(decoding: out, as: UTF16.self)
    }

    private func findClosingSingleEmphasis(_ units: [UInt16], from: Int, end: Int, ch: UInt16) -> Int? {
        let isUnderscore = (ch == ASCII.underscore)
        var p = from
        while p < end {
            if units[p] == ASCII.backslash && p + 1 < end {
                p += 2
                continue
            }
            if units[p] == ch {
                let nextSame = (p + 1 < end && units[p + 1] == ch)
                let prevSame = (p > from && units[p - 1] == ch)
                let prevIsSpace = (p > from && (units[p - 1] == ASCII.space || units[p - 1] == ASCII.tab))
                let nextIsWord = (p + 1 < end && isWordChar(units[p + 1]))
                let isDigitMathMultiply = !isUnderscore
                    && p > from && isDigit(units[p - 1])
                    && p + 1 < end && isDigit(units[p + 1])

                if !nextSame && !prevSame && !prevIsSpace && !(isUnderscore && nextIsWord) && !isDigitMathMultiply {
                    return p
                }
            }
            p += 1
        }
        return nil
    }

    private func computeStats(text: String, frontMatterRange: NSRange?) -> (words: Int, chars: Int, paragraphs: Int) {
        let body: Substring
        if let fm = frontMatterRange, fm.location == 0, fm.length <= text.utf16.count {
            let idx = text.utf16.index(text.utf16.startIndex, offsetBy: fm.length)
            body = text[idx...]
        } else {
            body = text[...]
        }
        let chars = body.count
        var words = 0
        var inWord = false
        for scalar in body.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord { words += 1; inWord = true }
            } else if scalar != "'" && scalar != "\u{2019}" && scalar != "-" {
                inWord = false
            }
        }
        let paragraphs = body
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
        return (words, chars, paragraphs)
    }

    // MARK: - Delimiter Search & Character Helpers

    private func skipWhitespace(_ units: [UInt16], from: Int, limit: Int) -> Int {
        var p = from
        while p < limit && (units[p] == ASCII.space || units[p] == ASCII.tab) { p += 1 }
        return p
    }

    private func trimTrailingWhitespace(_ units: [UInt16], from: Int, end: Int) -> Int {
        var p = end
        while p > from && (units[p - 1] == ASCII.space || units[p - 1] == ASCII.tab) { p -= 1 }
        return p
    }

    private func computeIndentDepth(_ units: [UInt16], start: Int, end: Int) -> Int {
        var spaces = 0
        for p in start..<end {
            if units[p] == ASCII.tab { spaces += 2 }
            else if units[p] == ASCII.space { spaces += 1 }
        }
        return spaces / 2
    }

    private func findClosingTicks(_ units: [UInt16], from: Int, end: Int, count: Int) -> Int? {
        var p = from
        while p < end {
            if units[p] == ASCII.backtick {
                var run = 0
                while p + run < end && units[p + run] == ASCII.backtick { run += 1 }
                if run == count { return p }
                p += run
            } else {
                p += 1
            }
        }
        return nil
    }

    private func findClosingSingleDollar(_ units: [UInt16], from: Int, end: Int) -> Int? {
        var p = from
        while p < end {
            if units[p] == ASCII.backslash && p + 1 < end {
                p += 2
                continue
            }
            if units[p] == ASCII.dollar {
                let prev = units[p - 1]
                let nextIsDollar = (p + 1 < end && units[p + 1] == ASCII.dollar)
                if prev != ASCII.space && prev != ASCII.tab && !nextIsDollar {
                    return p
                }
            }
            p += 1
        }
        return nil
    }

    private func findChar(_ units: [UInt16], from: Int, end: Int, ch: UInt16) -> Int? {
        var p = from
        while p < end {
            if units[p] == ASCII.backslash && p + 1 < end { p += 2; continue }
            if units[p] == ch { return p }
            p += 1
        }
        return nil
    }

    private func findSingleDelimiter(_ units: [UInt16], from: Int, end: Int, ch: UInt16) -> Int? {
        var p = from
        while p < end {
            if units[p] == ASCII.backslash && p + 1 < end { p += 2; continue }
            if units[p] == ASCII.backtick {
                // Skip inline code
                var ticks = 0
                while p + ticks < end && units[p + ticks] == ASCII.backtick { ticks += 1 }
                if let close = findClosingTicks(units, from: p + ticks, end: end, count: ticks) {
                    p = close + ticks
                    continue
                }
                p += ticks
                continue
            }
            if units[p] == ch {
                let nextSame = (p + 1 < end && units[p + 1] == ch)
                let prevSame = (p > from && units[p - 1] == ch)
                if !nextSame && !prevSame { return p }
            }
            p += 1
        }
        return nil
    }

    private func findDoubleChar(_ units: [UInt16], from: Int, end: Int, ch: UInt16) -> Int? {
        var p = from
        while p + 1 < end {
            if units[p] == ASCII.backslash && p + 1 < end { p += 2; continue }
            if units[p] == ch && units[p + 1] == ch { return p }
            p += 1
        }
        return nil
    }

    private func findTripleChar(_ units: [UInt16], from: Int, end: Int, ch: UInt16) -> Int? {
        var p = from
        while p + 2 < end {
            if units[p] == ASCII.backslash && p + 1 < end { p += 2; continue }
            if units[p] == ch && units[p + 1] == ch && units[p + 2] == ch { return p }
            p += 1
        }
        return nil
    }

    private func decodeUTF16(_ units: [UInt16], _ start: Int, _ end: Int) -> String {
        guard start < end else { return "" }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    private func isDigit(_ u: UInt16) -> Bool { u >= ASCII.zero && u <= ASCII.nine }

    private func isWordChar(_ u: UInt16) -> Bool {
        (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u >= 0x80
    }

    private func isTagChar(_ u: UInt16) -> Bool {
        isWordChar(u) || u == ASCII.underscore || u == ASCII.minus || u == ASCII.slash
    }

    private func isTagOrURLBoundaryBefore(_ u: UInt16) -> Bool {
        u == ASCII.space || u == ASCII.tab || u == ASCII.lParen || u == ASCII.lBracket || u == ASCII.greaterThan || u == ASCII.comma || u == ASCII.semicolon
    }

    private func isASCIIPunctuation(_ u: UInt16) -> Bool {
        (u >= 0x21 && u <= 0x2F) || (u >= 0x3A && u <= 0x40) || (u >= 0x5B && u <= 0x60) || (u >= 0x7B && u <= 0x7E)
    }

    private enum ASCII {
        static let tab: UInt16 = 0x09
        static let newline: UInt16 = 0x0A
        static let carriageReturn: UInt16 = 0x0D
        static let space: UInt16 = 0x20
        static let bang: UInt16 = 0x21
        static let hash: UInt16 = 0x23
        static let dollar: UInt16 = 0x24
        static let lParen: UInt16 = 0x28
        static let rParen: UInt16 = 0x29
        static let asterisk: UInt16 = 0x2A
        static let plus: UInt16 = 0x2B
        static let comma: UInt16 = 0x2C
        static let minus: UInt16 = 0x2D
        static let period: UInt16 = 0x2E
        static let slash: UInt16 = 0x2F
        static let zero: UInt16 = 0x30
        static let nine: UInt16 = 0x39
        static let colon: UInt16 = 0x3A
        static let semicolon: UInt16 = 0x3B
        static let lessThan: UInt16 = 0x3C
        static let equals: UInt16 = 0x3D
        static let greaterThan: UInt16 = 0x3E
        static let question: UInt16 = 0x3F
        static let lBracket: UInt16 = 0x5B
        static let backslash: UInt16 = 0x5C
        static let rBracket: UInt16 = 0x5D
        static let caret: UInt16 = 0x5E
        static let underscore: UInt16 = 0x5F
        static let backtick: UInt16 = 0x60
        static let lowerH: UInt16 = 0x68
        static let lowerM: UInt16 = 0x6D
        static let lowerX: UInt16 = 0x78
        static let upperX: UInt16 = 0x58
        static let lBrace: UInt16 = 0x7B
        static let pipe: UInt16 = 0x7C
        static let rBrace: UInt16 = 0x7D
        static let tilde: UInt16 = 0x7E
    }
}
