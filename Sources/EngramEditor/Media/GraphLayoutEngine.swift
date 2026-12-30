import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import EngramCore

// MARK: - Knowledge Graph Models

public struct GraphNode: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var tags: [String]
    public var degree: Int
    public var position: CGPoint
    public var velocity: CGPoint

    public init(
        id: String,
        title: String,
        tags: [String] = [],
        degree: Int = 0,
        position: CGPoint = .zero,
        velocity: CGPoint = .zero
    ) {
        self.id = id
        self.title = title
        self.tags = tags
        self.degree = degree
        self.position = position
        self.velocity = velocity
    }
}

public struct GraphEdge: Identifiable, Sendable, Equatable {
    public var id: String
    public var sourceID: String
    public var targetID: String

    public init(id: String? = nil, sourceID: String, targetID: String) {
        self.id = id ?? "\(sourceID)->\(targetID)"
        self.sourceID = sourceID
        self.targetID = targetID
    }
}

// MARK: - Deterministic Force-Directed Layout & Local Subgraph Filtering

public enum GraphSimulation {
    /// Runs a deterministic spring-repulsion + centering force-directed simulation to produce
    /// well-spaced node coordinates inside `size`.
    public static func layout(
        nodes: [GraphNode],
        edges: [GraphEdge],
        iterations: Int = 140,
        size: CGSize = CGSize(width: 800, height: 600)
    ) -> [GraphNode] {
        guard !nodes.isEmpty else { return [] }
        let safeW = max(120, size.width)
        let safeH = max(120, size.height)
        let safeSize = CGSize(width: safeW, height: safeH)

        var working = initializePositions(nodes: nodes, edges: edges, size: safeSize)
        if working.count == 1 {
            working[0].position = CGPoint(x: safeW * 0.5, y: safeH * 0.5)
            working[0].velocity = .zero
            return working
        }

        let steps = max(0, iterations)
        for iter in 0..<steps {
            let cooling = max(0.15, 1.0 - (CGFloat(iter) / CGFloat(max(1, steps))) * 0.72)
            working = step(nodes: working, edges: edges, size: safeSize, cooling: cooling)
        }
        return working
    }

    /// Advances the deterministic physics simulation by one tick (used both by `layout` and live relaxation).
    public static func step(
        nodes: [GraphNode],
        edges: [GraphEdge],
        size: CGSize,
        cooling: CGFloat = 1.0
    ) -> [GraphNode] {
        let count = nodes.count
        guard count > 1 else { return nodes }

        let safeW = max(120, size.width)
        let safeH = max(120, size.height)
        let center = CGPoint(x: safeW * 0.5, y: safeH * 0.5)
        let area = safeW * safeH
        let idealLength = max(48.0, min(140.0, sqrt(area / CGFloat(count)) * 0.55))
        let repulsionK = idealLength * idealLength * 0.42
        let springStiffness: CGFloat = 0.048
        let centerGravity: CGFloat = 0.024
        let damping: CGFloat = 0.80
        let maxDisplacement: CGFloat = max(12.0, min(safeW, safeH) * 0.07) * cooling
        let padding: CGFloat = 28.0

        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(count)
        for i in 0..<count {
            indexByID[nodes[i].id] = i
        }

        var forces = Array(repeating: CGVector.zero, count: count)

        // Pairwise repulsion (deterministic order)
        for i in 0..<(count - 1) {
            let pi = nodes[i].position
            for j in (i + 1)..<count {
                let pj = nodes[j].position
                var dx = pi.x - pj.x
                var dy = pi.y - pj.y
                var distSq = dx * dx + dy * dy
                if distSq < 0.01 {
                    // Deterministic tiny perturbation for coincident nodes
                    let angle = CGFloat((i * 31 + j * 17) % 360) * (.pi / 180.0)
                    dx = cos(angle) * 0.5
                    dy = sin(angle) * 0.5
                    distSq = 0.25
                }
                let dist = sqrt(distSq)
                let repulse = min(repulsionK / max(distSq, 64.0), 32.0)
                let fx = (dx / dist) * repulse
                let fy = (dy / dist) * repulse
                forces[i].dx += fx
                forces[i].dy += fy
                forces[j].dx -= fx
                forces[j].dy -= fy
            }
        }

        // Spring attraction along edges
        for edge in edges {
            guard let u = indexByID[edge.sourceID],
                  let v = indexByID[edge.targetID],
                  u != v else { continue }
            let pu = nodes[u].position
            let pv = nodes[v].position
            let dx = pv.x - pu.x
            let dy = pv.y - pu.y
            let dist = max(0.01, hypot(dx, dy))
            let displacement = dist - idealLength
            let pull = displacement * springStiffness
            let fx = (dx / dist) * pull
            let fy = (dy / dist) * pull
            forces[u].dx += fx
            forces[u].dy += fy
            forces[v].dx -= fx
            forces[v].dy -= fy
        }

        // Centering gravity + integration
        var updated = nodes
        for i in 0..<count {
            let p = updated[i].position
            forces[i].dx += (center.x - p.x) * centerGravity
            forces[i].dy += (center.y - p.y) * centerGravity

            var vx = (updated[i].velocity.x + forces[i].dx) * damping
            var vy = (updated[i].velocity.y + forces[i].dy) * damping

            let speed = hypot(vx, vy)
            if speed > maxDisplacement && speed > 0 {
                let scale = maxDisplacement / speed
                vx *= scale
                vy *= scale
            }

            let nextX = min(safeW - padding, max(padding, p.x + vx))
            let nextY = min(safeH - padding, max(padding, p.y + vy))
            updated[i].position = CGPoint(x: nextX, y: nextY)
            updated[i].velocity = CGPoint(x: vx, y: vy)
        }
        return updated
    }

    /// Computes a deterministic undirected k-hop neighborhood around `centerID` for Local Graph mode.
    public static func localSubgraph(
        around centerID: String,
        depth: Int = 1,
        nodes: [GraphNode],
        edges: [GraphEdge]
    ) -> (nodes: [GraphNode], edges: [GraphEdge]) {
        let validIDs = Set(nodes.map(\.id))
        guard validIDs.contains(centerID) else {
            return ([], [])
        }

        var adjacency: [String: [String]] = [:]
        for edge in edges where validIDs.contains(edge.sourceID) && validIDs.contains(edge.targetID) {
            adjacency[edge.sourceID, default: []].append(edge.targetID)
            adjacency[edge.targetID, default: []].append(edge.sourceID)
        }

        let maxDepth = max(0, depth)
        var visited: Set<String> = [centerID]
        var frontier: [String] = [centerID]

        if maxDepth > 0 {
            for _ in 0..<maxDepth {
                var nextFrontier: [String] = []
                for current in frontier {
                    for neighbor in adjacency[current] ?? [] where !visited.contains(neighbor) {
                        visited.insert(neighbor)
                        nextFrontier.append(neighbor)
                    }
                }
                if nextFrontier.isEmpty { break }
                frontier = nextFrontier
            }
        }

        let subEdges = edges.filter { visited.contains($0.sourceID) && visited.contains($0.targetID) }
        var degreeMap: [String: Int] = [:]
        for edge in subEdges {
            degreeMap[edge.sourceID, default: 0] += 1
            degreeMap[edge.targetID, default: 0] += 1
        }
        let subNodes = nodes.filter { visited.contains($0.id) }.map { node -> GraphNode in
            var copy = node
            copy.degree = degreeMap[node.id] ?? 0
            return copy
        }
        return (subNodes, subEdges)
    }

    /// Assigns deterministic initial coordinates on a golden-angle spiral when input positions are unset.
    public static func initializePositions(
        nodes: [GraphNode],
        edges: [GraphEdge],
        size: CGSize
    ) -> [GraphNode] {
        let validIDs = Set(nodes.map(\.id))
        var degrees: [String: Int] = [:]
        for edge in edges where validIDs.contains(edge.sourceID) && validIDs.contains(edge.targetID) {
            degrees[edge.sourceID, default: 0] += 1
            degrees[edge.targetID, default: 0] += 1
        }

        let allUnset = nodes.allSatisfy { $0.position == .zero }
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let maxR = max(24.0, min(size.width, size.height) * 0.36)
        let goldenAngle: CGFloat = 2.39996322972865332

        return nodes.enumerated().map { idx, node in
            var copy = node
            copy.degree = degrees[node.id] ?? node.degree
            if allUnset {
                let frac = sqrt(CGFloat(idx + 1) / CGFloat(max(1, nodes.count)))
                let r = maxR * frac
                let theta = CGFloat(idx) * goldenAngle
                copy.position = CGPoint(x: center.x + cos(theta) * r, y: center.y + sin(theta) * r)
                copy.velocity = .zero
            }
            return copy
        }
    }
}

// MARK: - Native SwiftUI Knowledge Graph View

public enum KnowledgeGraphScope: String, CaseIterable, Sendable {
    case local = "Local"
    case global = "Global"
}

/// Native SwiftUI `Canvas` knowledge graph with pan/zoom, Local vs. Global toggle,
/// hover neighbor highlighting, click-to-open navigation, and Reduce Motion support.
@MainActor
public struct KnowledgeGraphView: View {
    public let nodes: [GraphNode]
    public let edges: [GraphEdge]
    public let activeNodeID: String?
    public let localDepth: Int
    public let theme: EngramTheme
    public let onSelectNode: @MainActor (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope: KnowledgeGraphScope
    @State private var laidOutNodes: [GraphNode] = []
    @State private var visibleEdges: [GraphEdge] = []
    @State private var hoveredNodeID: String? = nil
    @State private var isCanvasHovering = false
    @State private var panOffset: CGSize = .zero
    @State private var dragStartPan: CGSize = .zero
    @State private var zoomScale: CGFloat = 1.0
    @State private var gestureBaseZoom: CGFloat = 1.0
    @State private var canvasSize: CGSize = CGSize(width: 720, height: 500)
    @State private var settleTask: Task<Void, Never>? = nil

    public init(
        nodes: [GraphNode],
        edges: [GraphEdge],
        activeNodeID: String? = nil,
        initialScope: KnowledgeGraphScope = .global,
        localDepth: Int = 1,
        theme: EngramTheme = .graphite,
        onSelectNode: @escaping @MainActor (String) -> Void
    ) {
        self.nodes = nodes
        self.edges = edges
        self.activeNodeID = activeNodeID
        self.localDepth = max(1, min(2, localDepth))
        self.theme = theme
        self.onSelectNode = onSelectNode
        _scope = State(initialValue: activeNodeID == nil ? .global : initialScope)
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
                Canvas { ctx, size in
                    drawGraph(
                        in: &ctx,
                        size: size,
                        accent: accent,
                        textCol: textCol,
                        dimCol: dimCol,
                        hairline: hairline
                    )
                }
                .background(editorBg)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        isCanvasHovering = true
                        hoveredNodeID = hitTestNode(at: location, in: geo.size)
                    case .ended:
                        isCanvasHovering = false
                        hoveredNodeID = nil
                    }
                }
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
                            zoomScale = max(0.35, min(3.0, gestureBaseZoom * scale))
                        }
                        .onEnded { _ in
                            gestureBaseZoom = zoomScale
                        }
                )
                .onTapGesture { location in
                    if let hitID = hitTestNode(at: location, in: geo.size) {
                        onSelectNode(hitID)
                    }
                }

                // Minimal Local / Global segmented toggle (no physics sliders)
                HStack(spacing: 8) {
                    if activeNodeID != nil {
                        Picker("", selection: $scope) {
                            ForEach(KnowledgeGraphScope.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 136)
                        .controlSize(.small)
                    }

                    Spacer()

                    #if os(iOS)
                    let showResetButton = true
                    #else
                    let showResetButton = isCanvasHovering && (panOffset != .zero || abs(zoomScale - 1.0) > 0.02)
                    #endif
                    if showResetButton {
                        Button("Reset View") {
                            panOffset = .zero
                            dragStartPan = .zero
                            zoomScale = 1.0
                            gestureBaseZoom = 1.0
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(dimCol)
                        #if os(iOS)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        #else
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        #endif
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(codeBg.opacity(0.92))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(hairline, lineWidth: 1))
                        )
                    }
                }
                .padding(12)
            }
            .onAppear {
                canvasSize = geo.size
                recomputeLayout(for: geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                guard abs(newSize.width - canvasSize.width) > 12 || abs(newSize.height - canvasSize.height) > 12 else { return }
                canvasSize = newSize
                recomputeLayout(for: newSize)
            }
            .onChange(of: scope) { _, _ in
                recomputeLayout(for: geo.size)
            }
            .onChange(of: activeNodeID) { _, _ in
                recomputeLayout(for: geo.size)
            }
            .onChange(of: nodes) { _, _ in
                recomputeLayout(for: geo.size)
            }
            .onChange(of: edges) { _, _ in
                recomputeLayout(for: geo.size)
            }
            .onDisappear {
                settleTask?.cancel()
            }
        }
    }

    private func recomputeLayout(for size: CGSize) {
        settleTask?.cancel()
        let safeSize = CGSize(width: max(240, size.width), height: max(200, size.height))

        let filtered: (nodes: [GraphNode], edges: [GraphEdge])
        if scope == .local, let activeNodeID {
            filtered = GraphSimulation.localSubgraph(
                around: activeNodeID,
                depth: localDepth,
                nodes: nodes,
                edges: edges
            )
        } else {
            filtered = (nodes, edges)
        }

        visibleEdges = filtered.edges

        // Respect Accessibility Reduce Motion: compute fully settled layout immediately with zero animation
        if reduceMotion {
            laidOutNodes = GraphSimulation.layout(
                nodes: filtered.nodes,
                edges: filtered.edges,
                iterations: 140,
                size: safeSize
            )
            return
        }

        // Smooth bounded relaxation that settles and stops (zero idle CPU burn)
        var seeded = GraphSimulation.initializePositions(
            nodes: filtered.nodes,
            edges: filtered.edges,
            size: safeSize
        )
        // Run initial warm-up ticks so graph opens cleanly structured
        seeded = GraphSimulation.layout(nodes: seeded, edges: filtered.edges, iterations: 40, size: safeSize)
        laidOutNodes = seeded

        guard seeded.count > 1 else { return }
        let targetEdges = filtered.edges
        settleTask = Task { @MainActor in
            let totalFrames = 45
            var current = seeded
            for frame in 0..<totalFrames {
                if Task.isCancelled { return }
                let cooling = max(0.12, 0.72 * (1.0 - CGFloat(frame) / CGFloat(totalFrames)))
                current = GraphSimulation.step(nodes: current, edges: targetEdges, size: safeSize, cooling: cooling)
                laidOutNodes = current
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func drawGraph(
        in ctx: inout GraphicsContext,
        size: CGSize,
        accent: Color,
        textCol: Color,
        dimCol: Color,
        hairline: Color
    ) {
        let positions = Dictionary(uniqueKeysWithValues: laidOutNodes.map { ($0.id, worldToScreen($0.position, in: size)) })

        var highlightedIDs: Set<String> = []
        if let hoveredNodeID {
            highlightedIDs.insert(hoveredNodeID)
            for edge in visibleEdges {
                if edge.sourceID == hoveredNodeID { highlightedIDs.insert(edge.targetID) }
                if edge.targetID == hoveredNodeID { highlightedIDs.insert(edge.sourceID) }
            }
        }
        let hasHoverFocus = hoveredNodeID != nil

        // Draw edges
        for edge in visibleEdges {
            guard let p1 = positions[edge.sourceID], let p2 = positions[edge.targetID] else { continue }
            let isConnectedToHover = hoveredNodeID != nil
                && (edge.sourceID == hoveredNodeID || edge.targetID == hoveredNodeID)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)

            let color: Color
            let width: CGFloat
            if isConnectedToHover {
                color = accent.opacity(0.75)
                width = 1.6
            } else if hasHoverFocus {
                color = hairline.opacity(0.25)
                width = 0.8
            } else {
                color = dimCol.opacity(0.32)
                width = 1.0
            }
            ctx.stroke(path, with: .color(color), lineWidth: width)
        }

        // Draw nodes and labels
        let showAllLabels = zoomScale >= 0.75 && laidOutNodes.count <= 45
        for node in laidOutNodes {
            guard let center = positions[node.id] else { continue }
            let isHovered = node.id == hoveredNodeID
            let isActive = node.id == activeNodeID
            let isNeighbor = highlightedIDs.contains(node.id)
            let dimmed = hasHoverFocus && !isNeighbor

            let baseRadius = nodeRadius(for: node.degree)
            let radius = baseRadius * max(0.7, min(1.5, zoomScale))
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let fillColor: Color = (isHovered || isActive) ? accent : (isNeighbor ? accent.opacity(0.78) : dimCol.opacity(0.68))

            ctx.fill(Path(ellipseIn: circleRect), with: .color(fillColor.opacity(dimmed ? 0.22 : 1.0)))

            if isActive || isHovered {
                let ringRect = circleRect.insetBy(dx: -3, dy: -3)
                ctx.stroke(Path(ellipseIn: ringRect), with: .color(accent.opacity(0.55)), lineWidth: 1.5)
            }

            if showAllLabels || isNeighbor || isActive {
                let labelColor = textCol.opacity(dimmed ? 0.18 : (isHovered ? 1.0 : 0.85))
                let fontWeight: Font.Weight = (isHovered || isActive) ? .semibold : .regular
                ctx.draw(
                    Text(node.title)
                        .font(.system(size: 11, weight: fontWeight))
                        .foregroundStyle(labelColor),
                    at: CGPoint(x: center.x, y: center.y + radius + 9),
                    anchor: .center
                )
            }
        }
    }

    private func nodeRadius(for degree: Int) -> CGFloat {
        5.5 + min(9.5, CGFloat(sqrt(Double(max(0, degree)))) * 2.2)
    }

    private func worldToScreen(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        return CGPoint(
            x: (point.x - cx) * zoomScale + cx + panOffset.width,
            y: (point.y - cy) * zoomScale + cy + panOffset.height
        )
    }

    private func hitTestNode(at screenPoint: CGPoint, in size: CGSize) -> String? {
        var bestID: String? = nil
        var bestDist = CGFloat.greatestFiniteMagnitude
        #if os(iOS)
        let minHitRadius: CGFloat = 22.0
        #else
        let minHitRadius: CGFloat = 14.0
        #endif
        for node in laidOutNodes {
            let sp = worldToScreen(node.position, in: size)
            let hitRadius = max(minHitRadius, nodeRadius(for: node.degree) * zoomScale + 6.0)
            let dist = hypot(screenPoint.x - sp.x, screenPoint.y - sp.y)
            if dist <= hitRadius && dist < bestDist {
                bestDist = dist
                bestID = node.id
            }
        }
        return bestID
    }
}
