import CoreEngine
import CoreModels
import SwiftUI

struct MasteryGraphView: View {
    @Bindable var appState: AppState

    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var hasFittedInitialViewport: Bool = false
    @State private var viewportSize: CGSize = CGSize(width: 960, height: 680)

    private let nodeWidth: CGFloat = 224
    private let nodeHeight: CGFloat = 78
    private let worldSpreadX: CGFloat = 1.42
    private let worldSpreadY: CGFloat = 1.18

    private var selectedConcept: Concept? {
        guard let id = appState.selectedGraphNodeID else { return nil }
        return appState.concepts.first(where: { $0.id == id })
    }

    private var selectedNote: Note? {
        guard let id = appState.selectedGraphNodeID else { return nil }
        return appState.notes.first(where: { $0.id == id })
    }

    private var selectedSource: SourceDTO? {
        guard let id = appState.selectedGraphNodeID else { return nil }
        return appState.sources.first(where: { $0.id == id })
    }

    private var hasAnyStaleNode: Bool {
        appState.graphLayout.nodes.contains(where: \.hasStaleRing)
    }

    var body: some View {
        VStack(spacing: 0) {
            graphToolbar
            Divider()

            HSplitView {
                ZStack {
                    graphCanvasContainer
                    legendOverlay
                }
                .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                .background(OLNTheme.editorBackground)

                if appState.selectedGraphNodeID != nil {
                    nodeInspectorDrawer
                        .frame(minWidth: 290, idealWidth: 330, maxWidth: 380)
                }
            }
        }
        .onAppear {
            fitToView()
        }
        .onChange(of: appState.graphLayout.nodes.count) { _, _ in
            fitToView()
        }
        .onChange(of: appState.graphViewMode) { _, _ in
            fitToView()
        }
    }

    // MARK: - Top Graph Control Bar

    private var graphToolbar: some View {
        HStack(spacing: 12) {
            Picker("Graph View", selection: Binding(
                get: { appState.graphViewMode },
                set: { mode in
                    Task { await appState.setGraphMode(mode) }
                }
            )) {
                ForEach(GraphViewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)

            if appState.graphViewMode == .egoView {
                Menu {
                    Section("Concepts") {
                        ForEach(appState.concepts) { concept in
                            Button(concept.canonicalName) {
                                Task {
                                    await appState.focusEgoGraph(on: GraphNodeRef(kind: .concept, id: concept.id))
                                }
                            }
                        }
                    }
                    Section("Notes") {
                        ForEach(appState.notes) { note in
                            Button(note.title) {
                                Task {
                                    await appState.focusEgoGraph(on: GraphNodeRef(kind: .note, id: note.id))
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "scope")
                        Text(egoCenterTitle)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(OLNTheme.windowBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                    )
                }
                .menuStyle(.borderlessButton)
            }

            if appState.bottleneckGoalConceptID != nil {
                Button {
                    Task { await appState.highlightBottlenecks(for: nil) }
                } label: {
                    PillBadge(
                        text: "Bottleneck Mode Active (\(appState.bottleneckConceptIDs.count)) · Clear",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: OLNTheme.fragileCoral,
                        filled: true
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            PillBadge(
                text: "\(appState.graphLayout.nodes.count) nodes · \(appState.graphLayout.edges.count) edges · 0 loose cards",
                tint: OLNTheme.unexploredSlate
            )

            // Zoom Controls
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        scale = max(0.35, scale / 1.2)
                    }
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("\(Int((scale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 44)

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        scale = min(2.4, scale * 1.2)
                    }
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Fit") {
                    withAnimation(.easeOut(duration: 0.22)) {
                        fitToView()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OLNTheme.cardBackground)
    }

    private var egoCenterTitle: String {
        guard let ref = appState.egoCenterRef else { return "Pick Center Node" }
        switch ref.kind {
        case .concept:
            return appState.concepts.first(where: { $0.id == ref.id })?.canonicalName ?? "Concept"
        case .note:
            return appState.notes.first(where: { $0.id == ref.id })?.title ?? "Note"
        case .source:
            return appState.sources.first(where: { $0.id == ref.id })?.title ?? "Source"
        case .studyItem:
            return "Item"
        }
    }

    // MARK: - High-FPS SwiftUI Canvas Graph

    private var graphCanvasContainer: some View {
        GeometryReader { geo in
            Group {
                if hasAnyStaleNode {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        let phase = timeline.date.timeIntervalSinceReferenceDate
                        graphCanvas(pulsePhase: phase, size: geo.size)
                    }
                } else {
                    graphCanvas(pulsePhase: 0.0, size: geo.size)
                }
            }
            .onAppear {
                viewportSize = geo.size
                fitToView(for: geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                viewportSize = newSize
                if !hasFittedInitialViewport || !isDragging {
                    fitToView(for: newSize)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            dragStartOffset = offset
                        }
                        offset = CGSize(
                            width: dragStartOffset.width + value.translation.width,
                            height: dragStartOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { mag in
                        let clamped = min(max(scale * mag, 0.35), 2.4)
                        scale = clamped
                    }
            )
            .onTapGesture { location in
                handleCanvasTap(at: location)
            }
        }
    }

    private func graphCanvas(pulsePhase: TimeInterval, size: CGSize) -> some View {
        let layout = appState.graphLayout
        let selectedID = appState.selectedGraphNodeID
        let bottleneckSet = Set(appState.bottleneckConceptIDs)
        let goalID = appState.bottleneckGoalConceptID
        let pulse = 0.5 + 0.5 * sin(pulsePhase * 3.4)

        return Canvas { context, canvasSize in
            // Subtle architectural dot grid
            drawDotGrid(in: &context, size: canvasSize)

            // Apply world -> screen transform
            let tx = offset.width
            let ty = offset.height
            let s = scale

            func toScreen(_ pt: GraphPoint) -> CGPoint {
                CGPoint(
                    x: CGFloat(pt.x) * worldSpreadX * s + tx,
                    y: CGFloat(pt.y) * worldSpreadY * s + ty
                )
            }

            struct PendingEdgeLabel {
                let pos: CGPoint
                let text: String
                let color: Color
            }

            let nodeByRef = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.ref, $0) })
            let halfW = (nodeWidth * s) / 2.0
            let halfH = (nodeHeight * s) / 2.0
            var pendingLabels: [PendingEdgeLabel] = []

            // 1. Pass 1 — Draw ALL Typed Directed Edges & Arrowheads
            for edge in layout.edges {
                guard let fromNode = nodeByRef[edge.from],
                      let toNode = nodeByRef[edge.to] else { continue }

                let dimmed = fromNode.isDimmed && toNode.isDimmed
                let edgeColor = colorForEdge(edge.edgeType).opacity(dimmed ? 0.16 : 0.82)
                let start = toScreen(fromNode.position)
                let end = toScreen(toNode.position)

                // Compute smooth monotonic anchor ports & Bezier control points (zero overshoot!)
                let p0: CGPoint
                let p3: CGPoint
                let c1: CGPoint
                let c2: CGPoint
                let isNearVertical = abs(end.x - start.x) < halfW * 0.75

                if isNearVertical {
                    // Vertical stack connection (top-center <-> bottom-center)
                    let goingDown = end.y >= start.y
                    p0 = CGPoint(x: start.x, y: start.y + (goingDown ? halfH + 3 * s : -(halfH + 3 * s)))
                    p3 = CGPoint(x: end.x, y: end.y + (goingDown ? -(halfH + 4 * s) : halfH + 4 * s))
                    let dy = abs(p3.y - p0.y) * 0.45
                    c1 = CGPoint(x: p0.x, y: p0.y + (goingDown ? dy : -dy))
                    c2 = CGPoint(x: p3.x, y: p3.y + (goingDown ? -dy : dy))
                } else if end.x >= start.x {
                    // Forward left-to-right flow (e.g. prerequisite_of): exact right-center -> left-center
                    p0 = CGPoint(x: start.x + halfW + 2 * s, y: start.y)
                    p3 = CGPoint(x: end.x - halfW - 4 * s, y: end.y)
                    let dx = max(32 * s, abs(p3.x - p0.x) * 0.45)
                    c1 = CGPoint(x: p0.x + dx, y: p0.y)
                    c2 = CGPoint(x: p3.x - dx, y: p3.y)
                } else {
                    // Backward right-to-left flow (e.g. contrasts_with across layers): left-center -> right-center
                    p0 = CGPoint(x: start.x - halfW - 2 * s, y: start.y)
                    p3 = CGPoint(x: end.x + halfW + 4 * s, y: end.y)
                    let dx = max(32 * s, abs(p3.x - p0.x) * 0.45)
                    c1 = CGPoint(x: p0.x - dx, y: p0.y)
                    c2 = CGPoint(x: p3.x + dx, y: p3.y)
                }

                var path = Path()
                path.move(to: p0)
                path.addCurve(to: p3, control1: c1, control2: c2)

                let dash: [CGFloat] = (edge.isDashed || edge.edgeType == .contrastsWith || edge.edgeType == .contradicts)
                    ? [6 * s, 4 * s]
                    : []

                context.stroke(
                    path,
                    with: .color(edgeColor),
                    style: StrokeStyle(lineWidth: max(1.3, 2.0 * s), lineCap: .round, dash: dash)
                )

                // Arrowhead aligned smoothly with incoming tangent (c2 -> p3)
                drawArrowhead(in: &context, tip: p3, from: c2, color: edgeColor, scale: s)

                if s >= 0.72 && !dimmed {
                    let t: CGFloat = isNearVertical ? 0.50 : ((edge.edgeType == .contrastsWith || edge.edgeType == .contradicts) ? 0.66 : 0.46)
                    let pt = cubicBezierPoint(p0: p0, c1: c1, c2: c2, p3: p3, t: t)
                    let labelPos = CGPoint(x: pt.x, y: isNearVertical ? pt.y : pt.y - 10 * s)
                    pendingLabels.append(
                        PendingEdgeLabel(
                            pos: labelPos,
                            text: OLNTheme.label(for: edge.edgeType),
                            color: edgeColor
                        )
                    )
                }
            }

            // 1b. Pass 2 — Draw ALL Edge Label Pills ON TOP of all stroked edges (zero edge crossings over labels!)
            for label in pendingLabels {
                let resolvedLabel = context.resolve(
                    Text(label.text)
                        .font(.system(size: max(8.5, 9.5 * s), weight: .semibold))
                        .foregroundStyle(label.color)
                )
                let textSize = resolvedLabel.measure(in: CGSize(width: 150, height: 24))
                let pillRect = CGRect(
                    x: label.pos.x - textSize.width / 2.0 - 5,
                    y: label.pos.y - textSize.height / 2.0 - 2,
                    width: textSize.width + 10,
                    height: textSize.height + 4
                )
                let pillPath = Path(roundedRect: pillRect, cornerRadius: 4.5)
                context.fill(pillPath, with: .color(OLNTheme.editorBackground))
                context.stroke(
                    pillPath,
                    with: .color(label.color.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 0.75)
                )
                context.draw(resolvedLabel, at: label.pos, anchor: .center)
            }

            // 2. Draw Disciplined 4-Node Ontology Cards (Zero Loose Flashcard Dots!)
            for node in layout.nodes {
                let center = toScreen(node.position)
                let w = nodeWidth * s
                let h = nodeHeight * s
                let rect = CGRect(x: center.x - w / 2.0, y: center.y - h / 2.0, width: w, height: h)

                // Viewport culling for 60-120 FPS performance
                let expandedViewport = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -w, dy: -h)
                guard expandedViewport.intersects(rect) else { continue }

                let opacity: Double = node.isDimmed ? 0.25 : 1.0
                let isSelected = (selectedID == node.id)
                let isBottleneck = bottleneckSet.contains(node.id)
                let isGoal = (goalID == node.id)
                let accent = accentColor(for: node)
                let cornerRadius: CGFloat = node.ref.kind == .concept ? 13 * s : (node.ref.kind == .note ? 8 * s : 6 * s)
                let roundedPath = Path(roundedRect: rect, cornerRadius: cornerRadius)

                // Pulsing Indigo Stale Upstream Halo (#6366F1)
                if node.hasStaleRing {
                    let expand = (5.0 + 4.5 * pulse) * s
                    let haloRect = rect.insetBy(dx: -expand, dy: -expand)
                    let haloPath = Path(roundedRect: haloRect, cornerRadius: cornerRadius + expand * 0.6)
                    context.stroke(
                        haloPath,
                        with: .color(OLNTheme.staleIndigo.opacity((0.35 + 0.50 * pulse) * opacity)),
                        style: StrokeStyle(lineWidth: max(2.0, 3.2 * s))
                    )
                }

                // Bottleneck Highlight Glow
                if isBottleneck {
                    let bRect = rect.insetBy(dx: -4 * s, dy: -4 * s)
                    let bPath = Path(roundedRect: bRect, cornerRadius: cornerRadius + 3 * s)
                    context.stroke(
                        bPath,
                        with: .color(OLNTheme.fragileCoral.opacity(0.85)),
                        style: StrokeStyle(lineWidth: max(2.2, 3.0 * s), dash: [5 * s, 3 * s])
                    )
                }

                // Card Fill
                context.fill(
                    roundedPath,
                    with: .color(Color(nsColor: .controlBackgroundColor).opacity(opacity))
                )

                // Left Mastery Accent Bar
                let barRect = CGRect(x: rect.minX, y: rect.minY, width: 7 * s, height: rect.height)
                var barClip = context
                barClip.clip(to: roundedPath)
                barClip.fill(Path(barRect), with: .color(accent.opacity(opacity)))

                // Border
                let borderColor: Color = isSelected
                    ? Color.accentColor
                    : (isGoal ? OLNTheme.pinnedTierBlue : accent.opacity(0.65))
                context.stroke(
                    roundedPath,
                    with: .color(borderColor.opacity(opacity)),
                    style: StrokeStyle(lineWidth: isSelected || isGoal ? max(2.0, 2.5 * s) : max(1.0, 1.4 * s))
                )

                // Node Text & Active/Due Item Count Badges (zoom-gated and clipped strictly inside card!)
                if s >= 0.42 {
                    let rightInset: CGFloat = node.dueItemCount > 0 ? 32 * s : 12 * s
                    let titleRect = CGRect(
                        x: rect.minX + 15 * s,
                        y: rect.minY + 10 * s,
                        width: max(20, rect.width - 15 * s - rightInset),
                        height: 36 * s
                    )
                    let resolvedTitle = context.resolve(
                        Text(node.title)
                            .font(.system(size: max(9, 12 * s), weight: .bold))
                            .foregroundStyle(Color.primary.opacity(opacity))
                    )
                    context.draw(resolvedTitle, in: titleRect)

                    let subtitle: String
                    if node.ref.kind == .concept {
                        let masteryLabel = node.masteryState.map(OLNTheme.label(for:)) ?? "Concept"
                        let dueStr = node.dueItemCount > 0 ? " · \(node.dueItemCount) due" : ""
                        subtitle = "\(masteryLabel) · \(node.activeItemCount) card\(node.activeItemCount == 1 ? "" : "s")\(dueStr)"
                    } else if node.ref.kind == .note {
                        subtitle = "Markdown Note"
                    } else {
                        subtitle = "Pinned Source"
                    }

                    let subRect = CGRect(
                        x: rect.minX + 15 * s,
                        y: rect.maxY - 24 * s,
                        width: max(20, rect.width - 26 * s),
                        height: 16 * s
                    )
                    let resolvedSub = context.resolve(
                        Text(subtitle)
                            .font(.system(size: max(8, 10 * s), weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent.opacity(opacity))
                    )
                    context.draw(resolvedSub, in: subRect)
                }

                // Due badge pill at top-right if due > 0
                if node.dueItemCount > 0 && s >= 0.50 {
                    let badgeRadius = 10 * s
                    let badgeCenter = CGPoint(x: rect.maxX - 15 * s, y: rect.minY + 16 * s)
                    let badgeCircle = Path(ellipseIn: CGRect(
                        x: badgeCenter.x - badgeRadius,
                        y: badgeCenter.y - badgeRadius,
                        width: badgeRadius * 2,
                        height: badgeRadius * 2
                    ))
                    context.fill(badgeCircle, with: .color(OLNTheme.consolidatingAmber.opacity(opacity)))
                    let numText = Text("\(node.dueItemCount)")
                        .font(.system(size: max(8, 10 * s), weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(opacity))
                    context.draw(numText, at: badgeCenter, anchor: .center)
                }
            }
        }
    }

    private func drawDotGrid(in context: inout GraphicsContext, size: CGSize) {
        let spacing: CGFloat = max(22, 28 * scale)
        let startX = offset.width.truncatingRemainder(dividingBy: spacing)
        let startY = offset.height.truncatingRemainder(dividingBy: spacing)
        let dotColor = Color(nsColor: .separatorColor).opacity(0.32)

        var x = startX
        while x < size.width {
            var y = startY
            while y < size.height {
                let rect = CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
                context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                y += spacing
            }
            x += spacing
        }
    }

    private func cubicBezierPoint(p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1.0 - t
        let tt = t * t
        let uu = u * u
        let uuu = uu * u
        let ttt = tt * t
        let x = uuu * p0.x + 3 * uu * t * c1.x + 3 * u * tt * c2.x + ttt * p3.x
        let y = uuu * p0.y + 3 * uu * t * c1.y + 3 * u * tt * c2.y + ttt * p3.y
        return CGPoint(x: x, y: y)
    }

    private func drawArrowhead(
        in context: inout GraphicsContext,
        tip: CGPoint,
        from origin: CGPoint,
        color: Color,
        scale s: CGFloat
    ) {
        let angle = atan2(tip.y - origin.y, tip.x - origin.x)
        let len: CGFloat = max(7.0, 9.0 * s)
        let spread: CGFloat = 0.45

        let p1 = CGPoint(
            x: tip.x - len * cos(angle - spread),
            y: tip.y - len * sin(angle - spread)
        )
        let p2 = CGPoint(
            x: tip.x - len * cos(angle + spread),
            y: tip.y - len * sin(angle + spread)
        )

        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: p1)
        arrow.addLine(to: p2)
        arrow.closeSubpath()
        context.fill(arrow, with: .color(color))
    }

    private func accentColor(for node: GraphLayoutNode) -> Color {
        switch node.ref.kind {
        case .concept:
            return OLNTheme.color(for: node.masteryState ?? .unexplored)
        case .note:
            return OLNTheme.userNotePurple
        case .source:
            return OLNTheme.pinnedTierBlue
        case .studyItem:
            return OLNTheme.unexploredSlate
        }
    }

    private func colorForEdge(_ type: GraphEdgeType) -> Color {
        switch type {
        case .prerequisiteOf: return OLNTheme.pinnedTierBlue
        case .contrastsWith: return OLNTheme.consolidatingAmber
        case .contradicts: return OLNTheme.fragileCoral
        case .citedIn: return OLNTheme.supplementalTeal
        default: return OLNTheme.unexploredSlate
        }
    }

    private func handleCanvasTap(at location: CGPoint) {
        let w = nodeWidth * scale
        let h = nodeHeight * scale
        for node in appState.graphLayout.nodes.reversed() {
            let cx = CGFloat(node.position.x) * worldSpreadX * scale + offset.width
            let cy = CGFloat(node.position.y) * worldSpreadY * scale + offset.height
            let rect = CGRect(x: cx - w / 2.0, y: cy - h / 2.0, width: w, height: h)
            if rect.contains(location) {
                appState.selectedGraphNodeID = node.id
                appState.selectedGraphNodeKind = node.ref.kind
                return
            }
        }
        appState.selectedGraphNodeID = nil
        appState.selectedGraphNodeKind = nil
    }

    private func fitToView(for explicitSize: CGSize? = nil) {
        let size = explicitSize ?? viewportSize
        let layout = appState.graphLayout
        guard !layout.nodes.isEmpty, size.width > 120, size.height > 120 else {
            scale = 1.0
            offset = .zero
            return
        }

        let xs = layout.nodes.map { $0.position.x * Double(worldSpreadX) }
        let ys = layout.nodes.map { $0.position.y * Double(worldSpreadY) }
        let minX = (xs.min() ?? 0) - Double(nodeWidth) * 0.65
        let maxX = (xs.max() ?? 0) + Double(nodeWidth) * 0.65
        let minY = (ys.min() ?? 0) - Double(nodeHeight) * 0.85
        let maxY = (ys.max() ?? 0) + Double(nodeHeight) * 0.85

        let contentW = max(260, maxX - minX)
        let contentH = max(200, maxY - minY)
        let availW = max(260, Double(size.width) - 80)
        let availH = max(200, Double(size.height) - 120)

        let fitScale = min(1.08, max(0.55, min(availW / contentW, availH / contentH)))
        let midX = (minX + maxX) / 2.0
        let midY = (minY + maxY) / 2.0

        scale = CGFloat(fitScale)
        offset = CGSize(
            width: Double(size.width) / 2.0 - midX * fitScale,
            height: Double(size.height) / 2.0 - midY * fitScale - 10.0
        )
        hasFittedInitialViewport = true
    }

    // MARK: - Bottom-Left Mastery Heatmap Legend

    private var legendOverlay: some View {
        VStack {
            Spacer()
            HStack {
                HStack(spacing: 12) {
                    legendSwatch(OLNTheme.masteredEmerald, "Mastered")
                    legendSwatch(OLNTheme.consolidatingAmber, "Consolidating")
                    legendSwatch(OLNTheme.fragileCoral, "Fragile")
                    legendSwatch(OLNTheme.unexploredSlate, "Unexplored")
                    HStack(spacing: 5) {
                        Circle()
                            .strokeBorder(OLNTheme.staleIndigo, lineWidth: 2)
                            .frame(width: 10, height: 10)
                        Text("Stale Ring")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
                )
                .padding(14)
                Spacer()
            }
        }
        .allowsHitTesting(false)
    }

    private func legendSwatch(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
        }
    }

    // MARK: - Right Node Inspector Drawer

    private var nodeInspectorDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Node Inspector")
                        .font(.system(size: 13.5, weight: .bold))
                    Spacer()
                    Button {
                        appState.selectedGraphNodeID = nil
                        appState.selectedGraphNodeKind = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if let concept = selectedConcept {
                    conceptInspectorBody(concept)
                } else if let note = selectedNote {
                    VStack(alignment: .leading, spacing: 10) {
                        PillBadge(text: "Markdown Note", tint: OLNTheme.userNotePurple)
                        Text(note.title)
                            .font(.system(size: 16, weight: .bold))
                        Button("Open in Notes Editor") {
                            appState.selectedSection = .notes
                            Task { await appState.selectNote(note.id) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if let source = selectedSource {
                    VStack(alignment: .leading, spacing: 10) {
                        PillBadge(text: OLNTheme.badgeTitle(for: source.trustTier), tint: OLNTheme.pinnedTierBlue)
                        Text(source.title)
                            .font(.system(size: 16, weight: .bold))
                        Button("Open in Source Reader") {
                            appState.selectedSection = .sources
                            Task { await appState.loadSourceReader(sourceID: source.id) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(16)
        }
        .background(OLNTheme.windowBackground)
    }

    private func conceptInspectorBody(_ concept: Concept) -> some View {
        let isGoalHighlighted = appState.bottleneckGoalConceptID == concept.id
        let masteryColor = OLNTheme.color(for: concept.cachedMasteryState)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    PillBadge(text: OLNTheme.label(for: concept.cachedMasteryState), tint: masteryColor, filled: true)
                    if concept.hasStaleAnchors {
                        PillBadge(text: "Stale Upstream", systemImage: "exclamationmark.triangle.fill", tint: OLNTheme.staleIndigo, filled: true)
                    }
                }
                Text(concept.canonicalName)
                    .font(.system(size: 17, weight: .bold))
                if !concept.summary.isEmpty {
                    Text(concept.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            // Metrics Grid
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                metricBox("Retrievability R", OLNFormatters.percentage(concept.cachedRetrievability), masteryColor)
                metricBox("Median Stability S", String(format: "%.1fd", concept.cachedMedianStability), OLNTheme.pinnedTierBlue)
                metricBox("Active Cards", "\(concept.activeItemCount)", OLNTheme.unexploredSlate)
                metricBox("Due / Leeches", "\(concept.dueItemCount) / \(concept.leechItemCount)", concept.dueItemCount > 0 ? OLNTheme.consolidatingAmber : OLNTheme.unexploredSlate)
            }

            // Weak-Prerequisite Bottleneck Finder Toggle (PRD FR-5.4)
            Button {
                Task { await appState.highlightBottlenecks(for: concept.id) }
            } label: {
                HStack {
                    Image(systemName: isGoalHighlighted ? "eye.slash.fill" : "exclamationmark.triangle.fill")
                    Text(isGoalHighlighted ? "Clear Bottleneck Highlight" : "Highlight Weak-Prerequisite Bottlenecks")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isGoalHighlighted ? OLNTheme.unexploredSlate : OLNTheme.fragileCoral)
            .controlSize(.regular)

            if isGoalHighlighted {
                if appState.bottleneckConceptIDs.isEmpty {
                    Text("All upstream prerequisites for this concept are mastered and fresh!")
                        .font(.caption)
                        .foregroundStyle(OLNTheme.masteredEmerald)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ROOT-CAUSE BOTTLENECKS (\(appState.bottleneckConceptIDs.count))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLNTheme.fragileCoral)
                        ForEach(appState.bottleneckConceptIDs, id: \.self) { bid in
                            if let bConcept = appState.concepts.first(where: { $0.id == bid }) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(OLNTheme.color(for: bConcept.cachedMasteryState))
                                        .frame(width: 8, height: 8)
                                    Text(bConcept.canonicalName)
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    Text(OLNTheme.label(for: bConcept.cachedMasteryState))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(OLNTheme.fragileCoral.opacity(0.08))
                    )
                }
            }

            Divider()

            // Quick Actions
            VStack(spacing: 8) {
                Button {
                    Task {
                        await appState.focusEgoGraph(on: GraphNodeRef(kind: .concept, id: concept.id))
                    }
                } label: {
                    Label("Focus in 2-Hop Ego View", systemImage: "scope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                if concept.hasStaleAnchors {
                    Button {
                        appState.selectedSection = .diffs
                    } label: {
                        Label("Inspect Upstream Diff", systemImage: "exclamationmark.triangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(OLNTheme.staleIndigo)
                }

                if concept.dueItemCount > 0 {
                    Button {
                        appState.selectedSection = .study
                        appState.selectedStudyTab = .dailyReview
                    } label: {
                        Label("Review Due Cards (\(concept.dueItemCount))", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else if concept.activeItemCount == 0, let firstSource = appState.sources.first {
                    Button {
                        Task {
                            await appState.draftFlashcards(
                                sourceID: firstSource.id,
                                targetCardCount: 4,
                                conceptID: concept.id
                            )
                        }
                    } label: {
                        Label("Draft Starter Cards", systemImage: "rectangle.stack.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func metricBox(_ label: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(OLNTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(OLNTheme.subtleBorder, lineWidth: 0.75)
        )
    }
}
