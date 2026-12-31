import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import EngramCore

// MARK: - Open JSON Canvas Spec v1.0 Models

public enum CanvasNodeType: String, Codable, Sendable, Equatable {
    case text
    case file
    case link
    case group
}

public enum CanvasSide: String, Codable, Sendable, Equatable, CaseIterable {
    case top
    case right
    case bottom
    case left
}

public enum CanvasEdgeEnd: String, Codable, Sendable, Equatable {
    case none
    case arrow
}

/// JSON Canvas Spec v1.0 Node supporting `.text`, `.file`, `.link` (and optional `.group`).
public struct CanvasNode: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var type: CanvasNodeType
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var color: String?

    // Type-specific fields per JSON Canvas v1.0
    public var text: String?
    public var file: String?
    public var subpath: String?
    public var url: String?
    public var label: String?

    public init(
        id: String = UUID().uuidString,
        type: CanvasNodeType,
        x: Double,
        y: Double,
        width: Double = 240,
        height: Double = 140,
        color: String? = nil,
        text: String? = nil,
        file: String? = nil,
        subpath: String? = nil,
        url: String? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.type = type
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.color = color
        self.text = text
        self.file = file
        self.subpath = subpath
        self.url = url
        self.label = label
    }

    public static func textNode(
        id: String = UUID().uuidString,
        x: Double,
        y: Double,
        width: Double = 240,
        height: Double = 130,
        text: String,
        color: String? = nil
    ) -> CanvasNode {
        CanvasNode(id: id, type: .text, x: x, y: y, width: width, height: height, color: color, text: text)
    }

    public static func fileNode(
        id: String = UUID().uuidString,
        x: Double,
        y: Double,
        width: Double = 250,
        height: Double = 130,
        file: String,
        subpath: String? = nil,
        color: String? = nil
    ) -> CanvasNode {
        CanvasNode(id: id, type: .file, x: x, y: y, width: width, height: height, color: color, file: file, subpath: subpath)
    }

    public static func linkNode(
        id: String = UUID().uuidString,
        x: Double,
        y: Double,
        width: Double = 240,
        height: Double = 96,
        url: String,
        color: String? = nil
    ) -> CanvasNode {
        CanvasNode(id: id, type: .link, x: x, y: y, width: width, height: height, color: color, url: url)
    }
}

/// JSON Canvas Spec v1.0 Edge connecting two nodes.
public struct CanvasEdge: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var fromNode: String
    public var fromSide: CanvasSide?
    public var fromEnd: CanvasEdgeEnd?
    public var toNode: String
    public var toSide: CanvasSide?
    public var toEnd: CanvasEdgeEnd?
    public var color: String?
    public var label: String?

    public init(
        id: String = UUID().uuidString,
        fromNode: String,
        fromSide: CanvasSide? = nil,
        fromEnd: CanvasEdgeEnd? = nil,
        toNode: String,
        toSide: CanvasSide? = nil,
        toEnd: CanvasEdgeEnd? = .arrow,
        color: String? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.fromNode = fromNode
        self.fromSide = fromSide
        self.fromEnd = fromEnd
        self.toNode = toNode
        self.toSide = toSide
        self.toEnd = toEnd
        self.color = color
        self.label = label
    }
}

/// Open JSON Canvas Spec v1.0 top-level document.
public struct CanvasDocument: Codable, Sendable, Equatable {
    public var nodes: [CanvasNode]
    public var edges: [CanvasEdge]

    public init(nodes: [CanvasNode] = [], edges: [CanvasEdge] = []) {
        self.nodes = nodes
        self.edges = edges
    }

    private enum CodingKeys: String, CodingKey {
        case nodes
        case edges
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.nodes = try container.decodeIfPresent([CanvasNode].self, forKey: .nodes) ?? []
        self.edges = try container.decodeIfPresent([CanvasEdge].self, forKey: .edges) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(nodes, forKey: .nodes)
        try container.encode(edges, forKey: .edges)
    }

    public func encodedJSON(prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decodedJSON(_ data: Data) throws -> CanvasDocument {
        try JSONDecoder().decode(CanvasDocument.self, from: data)
    }
}

/// Lightweight note descriptor passed to `SpatialCanvasView` for picking note cards.
public struct CanvasNoteItem: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var filePath: String
    public var preview: String

    public init(id: String, title: String, filePath: String, preview: String = "") {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.preview = preview
    }
}

// MARK: - Spatial Infinite 2D Canvas View

/// Infinite pannable/zoomable 2D board implementing JSON Canvas Spec v1.0 for arranging
/// note cards, text cards, links, and directed edges.
@MainActor
public struct SpatialCanvasView: View {
    public let availableNotes: [CanvasNoteItem]
    public let theme: EngramTheme
    public let onOpenNote: (@MainActor (String) -> Void)?
    public let onSave: @MainActor (CanvasDocument) -> Void

    private let initialDocument: CanvasDocument

    @State private var document: CanvasDocument
    @State private var panOffset: CGSize = .zero
    @State private var dragStartPan: CGSize = .zero
    @State private var zoomScale: CGFloat = 1.0
    @State private var gestureBaseZoom: CGFloat = 1.0

    @State private var hoveredNodeID: String? = nil
    @State private var selectedNodeID: String? = nil
    @State private var draggingNodeID: String? = nil
    @State private var dragNodeOrigin: CGPoint = .zero

    @State private var pendingEdgeStart: (nodeID: String, side: CanvasSide)? = nil
    @State private var pendingEdgePointerWorld: CGPoint? = nil
    @State private var connectingFromNodeID: String? = nil

    @State private var creationWorldPoint: CGPoint? = nil
    @State private var isShowingNotePicker = false
    @State private var isCanvasHovering = false

    public init(
        document: CanvasDocument,
        availableNotes: [CanvasNoteItem] = [],
        theme: EngramTheme = .graphite,
        onOpenNote: (@MainActor (String) -> Void)? = nil,
        onSave: @escaping @MainActor (CanvasDocument) -> Void
    ) {
        self.initialDocument = document
        self.availableNotes = availableNotes
        self.theme = theme
        self.onOpenNote = onOpenNote
        self.onSave = onSave
        _document = State(initialValue: document)
    }

    public var body: some View {
        let editorBg = Color(engramHex: theme.palette.editorBg)
        let hairline = Color(engramHex: theme.palette.hairline)
        let accent = Color(engramHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let codeBg = Color(engramHex: theme.palette.codeBg)

        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Dot grid + edges layer
                Canvas { ctx, size in
                    drawDotGrid(in: &ctx, size: size, color: hairline)
                    drawEdges(in: &ctx, size: size, accent: accent, textCol: textCol, codeBg: codeBg)
                    if let pending = pendingEdgeStart,
                       let targetWorld = pendingEdgePointerWorld,
                       let sourceNode = document.nodes.first(where: { $0.id == pending.nodeID }) {
                        let startWorld = anchorPoint(for: sourceNode, side: pending.side)
                        let p1 = worldToScreen(startWorld, in: size)
                        let p2 = worldToScreen(targetWorld, in: size)
                        var wire = Path()
                        wire.move(to: p1)
                        wire.addLine(to: p2)
                        ctx.stroke(wire, with: .color(accent), style: StrokeStyle(lineWidth: 1.8, dash: [5, 4]))
                    }
                }
                .background(editorBg)
                .contentShape(Rectangle())
                .onHover { isCanvasHovering = $0 }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            panOffset = CGSize(
                                width: dragStartPan.width + value.translation.width,
                                height: dragStartPan.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            dragStartPan = panOffset
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            zoomScale = max(0.3, min(2.5, gestureBaseZoom * scale))
                        }
                        .onEnded { _ in
                            gestureBaseZoom = zoomScale
                        }
                )
                .onTapGesture(count: 2) { location in
                    let worldPt = screenToWorld(location, in: geo.size)
                    if availableNotes.isEmpty {
                        insertTextCard(at: worldPt)
                    } else {
                        creationWorldPoint = worldPt
                        isShowingNotePicker = true
                    }
                }
                .onTapGesture {
                    selectedNodeID = nil
                    connectingFromNodeID = nil
                }

                // Interactive cards layer
                ForEach(document.nodes) { node in
                    cardView(for: node, viewportSize: geo.size)
                }

                // Board controls (hover-only on macOS, always accessible on iOS)
                #if os(iOS)
                let showBoardControls = true
                #else
                let showBoardControls = isCanvasHovering || connectingFromNodeID != nil
                #endif
                if showBoardControls {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 6) {
                            if connectingFromNodeID != nil {
                                Text("Tap target card")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.95)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(accent, lineWidth: 1))

                                Button("Cancel") {
                                    connectingFromNodeID = nil
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(textCol)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.95)))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                            } else {
                                Button("+ Text") {
                                    let centerWorld = screenToWorld(
                                        CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5),
                                        in: geo.size
                                    )
                                    insertTextCard(at: centerWorld)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(textCol)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))

                                if !availableNotes.isEmpty {
                                    Button("+ Note") {
                                        creationWorldPoint = screenToWorld(
                                            CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5),
                                            in: geo.size
                                        )
                                        isShowingNotePicker = true
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(textCol)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                                }

                                if panOffset != .zero || abs(zoomScale - 1.0) > 0.02 {
                                    Button("1:1") {
                                        panOffset = .zero
                                        dragStartPan = .zero
                                        zoomScale = 1.0
                                        gestureBaseZoom = 1.0
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(dimCol)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                                }
                            }
                        }

                        #if os(iOS)
                        if connectingFromNodeID == nil,
                           let selID = selectedNodeID,
                           let selectedNode = document.nodes.first(where: { $0.id == selID }) {
                            HStack(spacing: 6) {
                                if selectedNode.type == .file, let file = selectedNode.file, onOpenNote != nil {
                                    Button {
                                        openFileCard(file)
                                    } label: {
                                        Label("Open", systemImage: "arrow.up.right.square")
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                                } else if selectedNode.type == .link,
                                          let raw = selectedNode.url,
                                          let url = URL(string: raw) {
                                    Button {
                                        PlatformURLOpener.openExternalLink(url)
                                    } label: {
                                        Label("Open", systemImage: "safari")
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                                }

                                if document.nodes.count > 1 {
                                    Button {
                                        connectingFromNodeID = selectedNode.id
                                    } label: {
                                        Label("Connect", systemImage: "arrow.right.circle")
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(textCol)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                                }

                                Button(role: .destructive) {
                                    removeNode(id: selectedNode.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color(engramHex: theme.palette.danger))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(codeBg.opacity(0.94)))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                            }
                        }
                        #endif
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(12)
                }
            }
            .coordinateSpace(name: "canvas")
            .onChange(of: initialDocument) { _, newDocument in
                guard document != newDocument else { return }
                document = newDocument
                let validIDs = Set(newDocument.nodes.map(\.id))
                if let sel = selectedNodeID, !validIDs.contains(sel) {
                    selectedNodeID = nil
                }
                if let hov = hoveredNodeID, !validIDs.contains(hov) {
                    hoveredNodeID = nil
                }
                if let drag = draggingNodeID, !validIDs.contains(drag) {
                    draggingNodeID = nil
                }
                if let pending = pendingEdgeStart, !validIDs.contains(pending.nodeID) {
                    pendingEdgeStart = nil
                    pendingEdgePointerWorld = nil
                }
                if let connecting = connectingFromNodeID, !validIDs.contains(connecting) {
                    connectingFromNodeID = nil
                }
            }
            .popover(isPresented: $isShowingNotePicker) {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if let pt = creationWorldPoint {
                            insertTextCard(at: pt)
                        }
                        isShowingNotePicker = false
                    } label: {
                        Label("New Text Card", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)

                    if !availableNotes.isEmpty {
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(availableNotes) { note in
                                    Button {
                                        if let pt = creationWorldPoint {
                                            insertFileCard(note: note, at: pt)
                                        }
                                        isShowingNotePicker = false
                                    } label: {
                                        Label(note.title, systemImage: "doc.text")
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                    }
                }
                .padding(10)
                #if os(macOS)
                .frame(width: 220)
                #else
                .frame(minWidth: 220)
                .presentationDetents([.medium])
                #endif
            }
        }
    }

    // MARK: - Card Rendering & Interaction

    @ViewBuilder
    private func cardView(for node: CanvasNode, viewportSize: CGSize) -> some View {
        let isHovered = hoveredNodeID == node.id
        let isSelected = selectedNodeID == node.id
        let isConnectingSource = connectingFromNodeID == node.id
        #if os(iOS)
        let showCardControls = isHovered || isSelected
        #else
        let showCardControls = isHovered
        #endif
        let borderColor = isConnectingSource
            ? Color(engramHex: theme.palette.accent)
            : (resolveNodeColor(node.color)
                ?? Color(engramHex: isSelected ? theme.palette.accent : theme.palette.hairline))
        let bgCol = Color(engramHex: theme.palette.codeBg)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let accent = Color(engramHex: theme.palette.accent)

        let screenCenter = worldToScreen(
            CGPoint(x: node.x + node.width * 0.5, y: node.y + node.height * 0.5),
            in: viewportSize
        )
        let scaledW = max(80, CGFloat(node.width) * zoomScale)
        let scaledH = max(56, CGFloat(node.height) * zoomScale)

        ZStack {
            VStack(alignment: .leading, spacing: 6) {
                switch node.type {
                case .text:
                    TextEditor(text: bindingForText(nodeID: node.id))
                        .font(.system(size: max(10, 12.5 * zoomScale)))
                        .foregroundStyle(textCol)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .allowsHitTesting(connectingFromNodeID == nil)

                case .file:
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text")
                                .font(.system(size: max(10, 12 * zoomScale)))
                                .foregroundStyle(accent)
                            Text(displayName(forFile: node.file ?? ""))
                                .font(.system(size: max(10, 12.5 * zoomScale), weight: .semibold))
                                .foregroundStyle(textCol)
                                .lineLimit(1)
                            Spacer()
                            #if os(iOS)
                            if onOpenNote != nil, let file = node.file {
                                Button {
                                    openFileCard(file)
                                } label: {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.system(size: max(11, 13 * zoomScale)))
                                        .foregroundStyle(accent)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open Note")
                            }
                            #endif
                        }
                        if let file = node.file,
                           let note = resolveNote(forFile: file),
                           !note.preview.isEmpty {
                            Text(note.preview)
                                .font(.system(size: max(9, 11 * zoomScale)))
                                .foregroundStyle(dimCol)
                                .lineLimit(4)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if let file = node.file {
                            openFileCard(file)
                        }
                    }

                case .link:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                                .font(.system(size: max(10, 12 * zoomScale)))
                                .foregroundStyle(accent)
                            Text(URL(string: node.url ?? "")?.host ?? (node.url ?? ""))
                                .font(.system(size: max(10, 12 * zoomScale), weight: .semibold))
                                .foregroundStyle(textCol)
                                .lineLimit(1)
                        }
                        Text(node.url ?? "")
                            .font(.system(size: max(9, 10.5 * zoomScale)))
                            .foregroundStyle(dimCol)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if let raw = node.url, let url = URL(string: raw) {
                            PlatformURLOpener.openExternalLink(url)
                        }
                    }

                case .group:
                    VStack(alignment: .leading) {
                        Text(node.label ?? "")
                            .font(.system(size: max(10, 12 * zoomScale), weight: .semibold))
                            .foregroundStyle(dimCol)
                            .padding(8)
                        Spacer()
                    }
                }
            }
            .frame(width: scaledW, height: scaledH)
            .background(RoundedRectangle(cornerRadius: 8).fill(bgCol))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor, lineWidth: (isSelected || isConnectingSource) ? 1.8 : 1.0)
            )
            .shadow(color: Color.black.opacity(theme.isDark ? 0.28 : 0.08), radius: 5, y: 2)
            .simultaneousGesture(
                TapGesture().onEnded {
                    handleCardTap(node: node)
                }
            )
            .contextMenu {
                if node.type == .file, let file = node.file, onOpenNote != nil {
                    Button {
                        openFileCard(file)
                    } label: {
                        Label("Open Note", systemImage: "doc.text")
                    }
                }
                if node.type == .link, let raw = node.url, let url = URL(string: raw) {
                    Button {
                        PlatformURLOpener.openExternalLink(url)
                    } label: {
                        Label("Open Link", systemImage: "safari")
                    }
                }
                if document.nodes.count > 1 {
                    Button {
                        selectedNodeID = node.id
                        connectingFromNodeID = node.id
                    } label: {
                        Label("Connect to Card…", systemImage: "arrow.right.circle")
                    }
                }
                Button(role: .destructive) {
                    removeNode(id: node.id)
                } label: {
                    Label("Delete Card", systemImage: "trash")
                }
            }

            // Delete button and 4 side connection ports (hover on macOS; hover or selected on iOS)
            if showCardControls {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            removeNode(id: node.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(dimCol)
                                #if os(iOS)
                                .frame(width: 24, height: 24)
                                #else
                                .frame(width: 18, height: 18)
                                #endif
                                .background(Circle().fill(bgCol))
                                .overlay(Circle().stroke(borderColor, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete Card")
                        .offset(x: 6, y: -6)
                    }
                    Spacer()
                }
                .frame(width: scaledW, height: scaledH)

                ForEach(CanvasSide.allCases, id: \.self) { side in
                    portHandle(for: node, side: side, scaledW: scaledW, scaledH: scaledH, viewportSize: viewportSize, accent: accent)
                }
            }
        }
        .position(screenCenter)
        .onHover { hovering in
            if hovering {
                hoveredNodeID = node.id
            } else if hoveredNodeID == node.id {
                hoveredNodeID = nil
            }
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    if draggingNodeID != node.id {
                        draggingNodeID = node.id
                        selectedNodeID = node.id
                        dragNodeOrigin = CGPoint(x: node.x, y: node.y)
                    }
                    if let idx = document.nodes.firstIndex(where: { $0.id == node.id }) {
                        document.nodes[idx].x = (dragNodeOrigin.x + Double(value.translation.width / zoomScale)).rounded()
                        document.nodes[idx].y = (dragNodeOrigin.y + Double(value.translation.height / zoomScale)).rounded()
                    }
                }
                .onEnded { _ in
                    draggingNodeID = nil
                    onSave(document)
                }
        )
    }

    private func portHandle(
        for node: CanvasNode,
        side: CanvasSide,
        scaledW: CGFloat,
        scaledH: CGFloat,
        viewportSize: CGSize,
        accent: Color
    ) -> some View {
        let offset: CGSize = switch side {
        case .top: CGSize(width: 0, height: -scaledH * 0.5)
        case .right: CGSize(width: scaledW * 0.5, height: 0)
        case .bottom: CGSize(width: 0, height: scaledH * 0.5)
        case .left: CGSize(width: -scaledW * 0.5, height: 0)
        }

        return ZStack {
            #if os(iOS)
            Circle()
                .fill(Color.clear)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
            Circle()
                .fill(accent)
                .frame(width: 11, height: 11)
            #else
            Circle()
                .fill(accent)
                .frame(width: 9, height: 9)
            #endif
        }
        .offset(offset)
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas"))
                .onChanged { value in
                    pendingEdgeStart = (node.id, side)
                    let originWorld = anchorPoint(for: node, side: side)
                    pendingEdgePointerWorld = CGPoint(
                        x: originWorld.x + value.translation.width / zoomScale,
                        y: originWorld.y + value.translation.height / zoomScale
                    )
                }
                .onEnded { _ in
                    if let start = pendingEdgeStart,
                       let dropWorld = pendingEdgePointerWorld,
                       let targetNode = document.nodes.first(where: {
                           $0.id != start.nodeID && nodeRect($0).insetBy(dx: -16, dy: -16).contains(dropWorld)
                       }) {
                        let targetSide = nearestSide(on: targetNode, to: dropWorld)
                        let edge = CanvasEdge(
                            fromNode: start.nodeID,
                            fromSide: start.side,
                            toNode: targetNode.id,
                            toSide: targetSide,
                            toEnd: .arrow
                        )
                        document.edges.append(edge)
                        onSave(document)
                    }
                    pendingEdgeStart = nil
                    pendingEdgePointerWorld = nil
                }
        )
    }

    // MARK: - Canvas Background & Edges

    private func drawDotGrid(in ctx: inout GraphicsContext, size: CGSize, color: Color) {
        let spacing = max(12.0, 24.0 * zoomScale)
        let offsetX = (panOffset.width + size.width * 0.5).truncatingRemainder(dividingBy: spacing)
        let offsetY = (panOffset.height + size.height * 0.5).truncatingRemainder(dividingBy: spacing)
        let dotColor = color.opacity(0.65)
        var x = offsetX - spacing
        while x < size.width + spacing {
            var y = offsetY - spacing
            while y < size.height + spacing {
                let rect = CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)
                ctx.fill(Path(ellipseIn: rect), with: .color(dotColor))
                y += spacing
            }
            x += spacing
        }
    }

    private func drawEdges(
        in ctx: inout GraphicsContext,
        size: CGSize,
        accent: Color,
        textCol: Color,
        codeBg: Color
    ) {
        let nodeByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })

        for edge in document.edges {
            guard let fromNode = nodeByID[edge.fromNode],
                  let toNode = nodeByID[edge.toNode] else { continue }

            let fromCenter = CGPoint(x: fromNode.x + fromNode.width * 0.5, y: fromNode.y + fromNode.height * 0.5)
            let toCenter = CGPoint(x: toNode.x + toNode.width * 0.5, y: toNode.y + toNode.height * 0.5)
            let fromSide = edge.fromSide ?? nearestSide(on: fromNode, to: toCenter)
            let toSide = edge.toSide ?? nearestSide(on: toNode, to: fromCenter)

            let p1 = worldToScreen(anchorPoint(for: fromNode, side: fromSide), in: size)
            let p2 = worldToScreen(anchorPoint(for: toNode, side: toSide), in: size)

            let tangentDist = max(28.0, min(110.0, hypot(p2.x - p1.x, p2.y - p1.y) * 0.38))
            let c1 = offsetPoint(p1, along: fromSide, distance: tangentDist)
            let c2 = offsetPoint(p2, along: toSide, distance: tangentDist)

            let edgeColor = resolveNodeColor(edge.color) ?? accent.opacity(0.75)
            var curve = Path()
            curve.move(to: p1)
            curve.addCurve(to: p2, control1: c1, control2: c2)
            ctx.stroke(curve, with: .color(edgeColor), lineWidth: 1.6)

            // Arrowhead at target end (defaults to `.arrow` per JSON Canvas Spec v1.0)
            if (edge.toEnd ?? .arrow) == .arrow {
                drawArrowhead(in: &ctx, tip: p2, from: c2, color: edgeColor)
            }
            if edge.fromEnd == .arrow {
                drawArrowhead(in: &ctx, tip: p1, from: c1, color: edgeColor)
            }

            if let label = edge.label, !label.isEmpty {
                let mid = CGPoint(
                    x: 0.125 * p1.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * p2.x,
                    y: 0.125 * p1.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * p2.y
                )
                let pill = CGRect(x: mid.x - 36, y: mid.y - 10, width: 72, height: 20)
                ctx.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(codeBg.opacity(0.92)))
                ctx.draw(Text(label).font(.system(size: 10.5)).foregroundStyle(textCol), at: mid)
            }
        }
    }

    private func drawArrowhead(in ctx: inout GraphicsContext, tip: CGPoint, from control: CGPoint, color: Color) {
        let angle = atan2(tip.y - control.y, tip.x - control.x)
        let len: CGFloat = 8.0
        let spread: CGFloat = 0.45
        let pLeft = CGPoint(x: tip.x - len * cos(angle - spread), y: tip.y - len * sin(angle - spread))
        let pRight = CGPoint(x: tip.x - len * cos(angle + spread), y: tip.y - len * sin(angle + spread))
        var head = Path()
        head.move(to: tip)
        head.addLine(to: pLeft)
        head.addLine(to: pRight)
        head.closeSubpath()
        ctx.fill(head, with: .color(color))
    }

    // MARK: - Mutations & Geometry Helpers

    private func bindingForText(nodeID: String) -> Binding<String> {
        Binding(
            get: {
                document.nodes.first(where: { $0.id == nodeID })?.text ?? ""
            },
            set: { newValue in
                if let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) {
                    document.nodes[idx].text = newValue
                    onSave(document)
                }
            }
        )
    }

    private func insertTextCard(at worldPoint: CGPoint) {
        let node = CanvasNode.textNode(
            x: (worldPoint.x - 120).rounded(),
            y: (worldPoint.y - 65).rounded(),
            text: ""
        )
        document.nodes.append(node)
        selectedNodeID = node.id
        onSave(document)
    }

    private func insertFileCard(note: CanvasNoteItem, at worldPoint: CGPoint) {
        let node = CanvasNode.fileNode(
            x: (worldPoint.x - 125).rounded(),
            y: (worldPoint.y - 65).rounded(),
            file: note.filePath
        )
        document.nodes.append(node)
        selectedNodeID = node.id
        onSave(document)
    }

    private func removeNode(id: String) {
        document.nodes.removeAll { $0.id == id }
        document.edges.removeAll { $0.fromNode == id || $0.toNode == id }
        if selectedNodeID == id { selectedNodeID = nil }
        if hoveredNodeID == id { hoveredNodeID = nil }
        if connectingFromNodeID == id { connectingFromNodeID = nil }
        onSave(document)
    }

    private func handleCardTap(node: CanvasNode) {
        if let sourceID = connectingFromNodeID {
            connectingFromNodeID = nil
            guard sourceID != node.id,
                  let sourceNode = document.nodes.first(where: { $0.id == sourceID }) else {
                selectedNodeID = node.id
                return
            }
            let sourceCenter = CGPoint(x: sourceNode.x + sourceNode.width * 0.5, y: sourceNode.y + sourceNode.height * 0.5)
            let targetCenter = CGPoint(x: node.x + node.width * 0.5, y: node.y + node.height * 0.5)
            let edge = CanvasEdge(
                fromNode: sourceNode.id,
                fromSide: nearestSide(on: sourceNode, to: targetCenter),
                toNode: node.id,
                toSide: nearestSide(on: node, to: sourceCenter),
                toEnd: .arrow
            )
            document.edges.append(edge)
            selectedNodeID = node.id
            onSave(document)
            return
        }
        selectedNodeID = node.id
    }

    private func resolveNote(forFile file: String) -> CanvasNoteItem? {
        let displayTitle = displayName(forFile: file)
        return availableNotes.first { note in
            note.filePath == file
                || note.id == file
                || note.title == file
                || note.title == displayTitle
                || note.filePath.caseInsensitiveCompare(file) == .orderedSame
                || note.title.caseInsensitiveCompare(displayTitle) == .orderedSame
        }
    }

    private func openFileCard(_ file: String) {
        let resolvedID = resolveNote(forFile: file)?.id ?? file
        onOpenNote?(resolvedID)
    }

    private func worldToScreen(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: point.x * zoomScale + size.width * 0.5 + panOffset.width,
            y: point.y * zoomScale + size.height * 0.5 + panOffset.height
        )
    }

    private func screenToWorld(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: (point.x - size.width * 0.5 - panOffset.width) / zoomScale,
            y: (point.y - size.height * 0.5 - panOffset.height) / zoomScale
        )
    }

    private func nodeRect(_ node: CanvasNode) -> CGRect {
        CGRect(x: node.x, y: node.y, width: node.width, height: node.height)
    }

    private func anchorPoint(for node: CanvasNode, side: CanvasSide) -> CGPoint {
        switch side {
        case .top: CGPoint(x: node.x + node.width * 0.5, y: node.y)
        case .right: CGPoint(x: node.x + node.width, y: node.y + node.height * 0.5)
        case .bottom: CGPoint(x: node.x + node.width * 0.5, y: node.y + node.height)
        case .left: CGPoint(x: node.x, y: node.y + node.height * 0.5)
        }
    }

    private func offsetPoint(_ p: CGPoint, along side: CanvasSide, distance: CGFloat) -> CGPoint {
        switch side {
        case .top: CGPoint(x: p.x, y: p.y - distance)
        case .right: CGPoint(x: p.x + distance, y: p.y)
        case .bottom: CGPoint(x: p.x, y: p.y + distance)
        case .left: CGPoint(x: p.x - distance, y: p.y)
        }
    }

    private func nearestSide(on node: CanvasNode, to point: CGPoint) -> CanvasSide {
        var best: CanvasSide = .right
        var bestDist = CGFloat.greatestFiniteMagnitude
        for side in CanvasSide.allCases {
            let a = anchorPoint(for: node, side: side)
            let d = hypot(a.x - point.x, a.y - point.y)
            if d < bestDist {
                bestDist = d
                best = side
            }
        }
        return best
    }

    private func displayName(forFile path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.hasSuffix(".md") ? String(last.dropLast(3)) : last
    }

    private func resolveNodeColor(_ raw: String?) -> Color? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw {
        case "1": return Color(engramHex: "#D94343") // Red
        case "2": return Color(engramHex: "#D97706") // Orange
        case "3": return Color(engramHex: "#CA8A04") // Yellow
        case "4": return Color(engramHex: "#1E8E5A") // Green
        case "5": return Color(engramHex: "#0891B2") // Cyan
        case "6": return Color(engramHex: "#7C3AED") // Purple
        default:
            if raw.hasPrefix("#") {
                return Color(engramHex: raw)
            }
            return nil
        }
    }
}
