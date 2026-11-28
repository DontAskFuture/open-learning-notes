import CoreEngine
import CoreModels
import SwiftUI

struct MasteryGraphView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var hasFittedInitialViewport: Bool = false
    @State private var viewportSize: CGSize = CGSize(width: 960, height: 680)

    private let nodeWidth: CGFloat = 228
    private let nodeHeight: CGFloat = 78
    private let worldSpreadX: CGFloat = 1.44
    private let worldSpreadY: CGFloat = 1.20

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
        let theme = ThemePalette.resolve(colorScheme)

        HSplitView {
            ZStack {
                graphCanvasContainer(theme: theme)

                // Contextual top floating chips (2-Hop center picker or active Bottleneck banner)
                topFloatingOverlay(theme: theme)

                // Understated Floating Bottom Control Pill (Mode + Minimal Legend + Zoom/Fit)
                bottomFloatingControlPill(theme: theme)
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)

            if appState.selectedGraphNodeID != nil {
                nodeInspectorDrawer(theme: theme)
                    .frame(minWidth: 280, idealWidth: 315, maxWidth: 360)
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

    // MARK: - Top Contextual Floating Overlay

    private func topFloatingOverlay(theme: ThemePalette) -> some View {
        VStack {
            HStack(spacing: 10) {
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
                        HStack(spacing: 6) {
                            Image(systemName: "scope")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(theme.accent)
                            Text(egoCenterTitle)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.inkPrimary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(theme.inkTertiary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.card)
                                .shadow(color: theme.floatingShadow, radius: 10, y: 3)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 0.75)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                if appState.bottleneckGoalConceptID != nil {
                    Button {
                        Task { await appState.highlightBottlenecks(for: nil) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(OLNTheme.fragileCoral)
                                .frame(width: 7, height: 7)
                            Text("Bottlenecks (\(appState.bottleneckConceptIDs.count))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.coralInk)
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(theme.coralInk)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.coralBg)
                                .shadow(color: theme.floatingShadow, radius: 10, y: 3)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(theme.coralInk.opacity(0.3), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }
            .padding(16)
            Spacer()
        }
    }

    private var egoCenterTitle: String {
        guard let ref = appState.egoCenterRef else { return "Choose Focus Node" }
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

    // MARK: - Understated Floating Bottom Control Pill

    private func bottomFloatingControlPill(theme: ThemePalette) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                // Mode Toggle: Prerequisite DAG | 2-Hop Focus
                HStack(spacing: 2) {
                    ForEach(GraphViewMode.allCases) { mode in
                        let isActive = appState.graphViewMode == mode
                        Button {
                            Task { await appState.setGraphMode(mode) }
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? theme.inkPrimary : theme.inkSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isActive ? theme.cardMuted : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Rectangle()
                    .fill(theme.border)
                    .frame(width: 1, height: 16)

                // Minimal Legend Dots
                HStack(spacing: 9) {
                    legendDot(OLNTheme.masteredEmerald, "Mastered", theme: theme)
                    legendDot(OLNTheme.consolidatingAmber, "Consolidating", theme: theme)
                    legendDot(OLNTheme.fragileCoral, "Fragile", theme: theme)
                    legendDot(OLNTheme.unexploredSlate, "New", theme: theme)
                    HStack(spacing: 4) {
                        Circle()
                            .strokeBorder(OLNTheme.staleIndigo, lineWidth: 1.8)
                            .frame(width: 8, height: 8)
                        Text("Stale")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkSecondary)
                    }
                }

                Rectangle()
                    .fill(theme.border)
                    .frame(width: 1, height: 16)

                // Zoom & Fit Controls
                HStack(spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            scale = max(0.35, scale / 1.18)
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Text("\(Int((scale * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 36)

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            scale = min(2.4, scale * 1.18)
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button("Fit") {
                        withAnimation(.easeOut(duration: 0.2)) {
                            fitToView()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.card.opacity(theme.isDark ? 0.94 : 0.96))
                    .shadow(color: theme.floatingShadow, radius: 16, y: 6)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(theme.borderStrong, lineWidth: 0.75)
            )
            .padding(.bottom, 16)
        }
    }

    private func legendDot(_ color: Color, _ label: String, theme: ThemePalette) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7.5, height: 7.5)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(theme.inkSecondary)
        }
    }

    // MARK: - Adaptive Light/Dark SwiftUI Canvas

    private func graphCanvasContainer(theme: ThemePalette) -> some View {
        GeometryReader { geo in
            Group {
                if hasAnyStaleNode {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        let phase = timeline.date.timeIntervalSinceReferenceDate
                        graphCanvas(pulsePhase: phase, size: geo.size, theme: theme)
                    }
                } else {
                    graphCanvas(pulsePhase: 0.0, size: geo.size, theme: theme)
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
                        scale = min(max(scale * mag, 0.35), 2.4)
                    }
            )
            .onTapGesture { location in
                handleCanvasTap(at: location)
            }
        }
    }

    private func graphCanvas(pulsePhase: TimeInterval, size: CGSize, theme: ThemePalette) -> some View {
        let layout = appState.graphLayout
        let selectedID = appState.selectedGraphNodeID
        let bottleneckSet = Set(appState.bottleneckConceptIDs)
        let goalID = appState.bottleneckGoalConceptID
        let pulse = 0.5 + 0.5 * sin(pulsePhase * 3.0)

        return Canvas { context, canvasSize in
            // 0. Adaptive Canvas Background & Dot Grid
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(theme.canvas))
            drawDotGrid(in: &context, size: canvasSize, theme: theme)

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

            // 1. Pass 1 — Monotonic Smooth Bezier Edges & Arrowheads
            for edge in layout.edges {
                guard let fromNode = nodeByRef[edge.from],
                      let toNode = nodeByRef[edge.to] else { continue }

                let dimmed = fromNode.isDimmed && toNode.isDimmed
                let baseEdgeColor = colorForEdge(edge.edgeType, theme: theme)
                let edgeColor = baseEdgeColor.opacity(dimmed ? 0.16 : (theme.isDark ? 0.72 : 0.78))
                let start = toScreen(fromNode.position)
                let end = toScreen(toNode.position)

                let p0: CGPoint
                let p3: CGPoint
                let c1: CGPoint
                let c2: CGPoint
                let isNearVertical = abs(end.x - start.x) < halfW * 0.75

                if isNearVertical {
                    let goingDown = end.y >= start.y
                    p0 = CGPoint(x: start.x, y: start.y + (goingDown ? halfH + 3 * s : -(halfH + 3 * s)))
                    p3 = CGPoint(x: end.x, y: end.y + (goingDown ? -(halfH + 4 * s) : halfH + 4 * s))
                    let dy = abs(p3.y - p0.y) * 0.45
                    c1 = CGPoint(x: p0.x, y: p0.y + (goingDown ? dy : -dy))
                    c2 = CGPoint(x: p3.x, y: p3.y + (goingDown ? -dy : dy))
                } else if end.x >= start.x {
                    p0 = CGPoint(x: start.x + halfW + 2 * s, y: start.y)
                    p3 = CGPoint(x: end.x - halfW - 4 * s, y: end.y)
                    let dx = max(32 * s, abs(p3.x - p0.x) * 0.45)
                    c1 = CGPoint(x: p0.x + dx, y: p0.y)
                    c2 = CGPoint(x: p3.x - dx, y: p3.y)
                } else {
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
                    ? [5.5 * s, 4 * s]
                    : []

                context.stroke(
                    path,
                    with: .color(edgeColor),
                    style: StrokeStyle(lineWidth: max(1.2, 1.75 * s), lineCap: .round, dash: dash)
                )

                drawArrowhead(in: &context, tip: p3, from: c2, color: edgeColor, scale: s)

                if s >= 0.72 && !dimmed {
                    let t: CGFloat = isNearVertical ? 0.50 : ((edge.edgeType == .contrastsWith || edge.edgeType == .contradicts) ? 0.66 : 0.46)
                    let pt = cubicBezierPoint(p0: p0, c1: c1, c2: c2, p3: p3, t: t)
                    let labelPos = CGPoint(x: pt.x, y: isNearVertical ? pt.y : pt.y - 10 * s)
                    pendingLabels.append(
                        PendingEdgeLabel(
                            pos: labelPos,
                            text: OLNTheme.label(for: edge.edgeType),
                            color: baseEdgeColor
                        )
                    )
                }
            }

            // 1b. Pass 2 — Opaque Edge Label Pills ON TOP of all curves (zero crossings over text!)
            for label in pendingLabels {
                let resolvedLabel = context.resolve(
                    Text(label.text)
                        .font(.system(size: max(8.5, 9.5 * s), weight: .medium))
                        .foregroundStyle(label.color)
                )
                let textSize = resolvedLabel.measure(in: CGSize(width: 150, height: 24))
                let pillRect = CGRect(
                    x: label.pos.x - textSize.width / 2.0 - 6,
                    y: label.pos.y - textSize.height / 2.0 - 2.5,
                    width: textSize.width + 12,
                    height: textSize.height + 5
                )
                let pillPath = Path(roundedRect: pillRect, cornerRadius: 5)
                context.fill(pillPath, with: .color(theme.canvas))
                context.stroke(
                    pillPath,
                    with: .color(theme.borderStrong),
                    style: StrokeStyle(lineWidth: 0.75)
                )
                context.draw(resolvedLabel, at: label.pos, anchor: .center)
            }

            // 2. Adaptive Soft-Shadow Rounded Node Cards
            for node in layout.nodes {
                let center = toScreen(node.position)
                let w = nodeWidth * s
                let h = nodeHeight * s
                let rect = CGRect(x: center.x - w / 2.0, y: center.y - h / 2.0, width: w, height: h)

                let expandedViewport = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -w, dy: -h)
                guard expandedViewport.intersects(rect) else { continue }

                let opacity: Double = node.isDimmed ? 0.26 : 1.0
                let isSelected = (selectedID == node.id)
                let isBottleneck = bottleneckSet.contains(node.id)
                let isGoal = (goalID == node.id)
                let accent = accentColors(for: node, theme: theme)
                let cornerRadius: CGFloat = node.ref.kind == .concept ? 13 * s : 9 * s
                let roundedPath = Path(roundedRect: rect, cornerRadius: cornerRadius)

                // Soft Elevation Shadow
                context.drawLayer { shadowCtx in
                    shadowCtx.addFilter(
                        .shadow(
                            color: theme.isDark ? Color.black.opacity(0.42 * opacity) : Color.black.opacity(0.08 * opacity),
                            radius: (isSelected ? 14 : 9) * s,
                            x: 0,
                            y: 3 * s
                        )
                    )
                    shadowCtx.fill(roundedPath, with: .color(theme.card.opacity(opacity)))
                }

                // Pulsing Indigo Stale Ring
                if node.hasStaleRing {
                    let expand = (4.5 + 3.5 * pulse) * s
                    let haloRect = rect.insetBy(dx: -expand, dy: -expand)
                    let haloPath = Path(roundedRect: haloRect, cornerRadius: cornerRadius + expand * 0.55)
                    context.stroke(
                        haloPath,
                        with: .color(OLNTheme.staleIndigo.opacity((0.28 + 0.42 * pulse) * opacity)),
                        style: StrokeStyle(lineWidth: max(1.8, 2.6 * s))
                    )
                }

                // Bottleneck Highlight Ring
                if isBottleneck {
                    let bRect = rect.insetBy(dx: -4 * s, dy: -4 * s)
                    let bPath = Path(roundedRect: bRect, cornerRadius: cornerRadius + 3 * s)
                    context.stroke(
                        bPath,
                        with: .color(OLNTheme.fragileCoral.opacity(0.82)),
                        style: StrokeStyle(lineWidth: max(2.0, 2.5 * s), dash: [5 * s, 3 * s])
                    )
                }

                // Crisp Card Fill
                context.fill(roundedPath, with: .color(theme.card.opacity(opacity)))

                // Refined Left Mastery Accent Strip
                let barRect = CGRect(x: rect.minX, y: rect.minY, width: 5.5 * s, height: rect.height)
                var barClip = context
                barClip.clip(to: roundedPath)
                barClip.fill(Path(barRect), with: .color(accent.dot.opacity(opacity)))

                // Adaptive Hairline Border
                let borderColor: Color = isSelected
                    ? theme.accent
                    : (isGoal ? theme.blueInk : theme.borderStrong)
                context.stroke(
                    roundedPath,
                    with: .color(borderColor.opacity(opacity)),
                    style: StrokeStyle(lineWidth: isSelected || isGoal ? max(1.6, 2.0 * s) : max(0.8, 1.0 * s))
                )

                // Typography (Zoom-Gated & Clipped Strictly Inside Card)
                if s >= 0.42 {
                    let rightInset: CGFloat = node.dueItemCount > 0 ? 34 * s : 13 * s
                    let titleRect = CGRect(
                        x: rect.minX + 15 * s,
                        y: rect.minY + 11 * s,
                        width: max(20, rect.width - 15 * s - rightInset),
                        height: 36 * s
                    )
                    let resolvedTitle = context.resolve(
                        Text(node.title)
                            .font(.system(size: max(9, 12.2 * s), weight: .semibold))
                            .foregroundStyle(theme.inkPrimary.opacity(opacity))
                    )
                    context.draw(resolvedTitle, in: titleRect)

                    let subtitle: String
                    if node.ref.kind == .concept {
                        let masteryLabel = node.masteryState.map(OLNTheme.label(for:)) ?? "Concept"
                        subtitle = "\(masteryLabel) · \(node.activeItemCount) card\(node.activeItemCount == 1 ? "" : "s")"
                    } else if node.ref.kind == .note {
                        subtitle = "Note"
                    } else {
                        subtitle = "Source"
                    }

                    let subRect = CGRect(
                        x: rect.minX + 15 * s,
                        y: rect.maxY - 23 * s,
                        width: max(20, rect.width - 26 * s),
                        height: 16 * s
                    )
                    let resolvedSub = context.resolve(
                        Text(subtitle)
                            .font(.system(size: max(8, 10.2 * s), weight: .medium))
                            .foregroundStyle(accent.ink.opacity(opacity))
                    )
                    context.draw(resolvedSub, in: subRect)
                }

                // Due Count Pill
                if node.dueItemCount > 0 && s >= 0.50 {
                    let badgeRadius = 9.5 * s
                    let badgeCenter = CGPoint(x: rect.maxX - 16 * s, y: rect.minY + 17 * s)
                    let badgeCircle = Path(ellipseIn: CGRect(
                        x: badgeCenter.x - badgeRadius,
                        y: badgeCenter.y - badgeRadius,
                        width: badgeRadius * 2,
                        height: badgeRadius * 2
                    ))
                    context.fill(badgeCircle, with: .color(theme.amberBg.opacity(opacity)))
                    context.stroke(badgeCircle, with: .color(theme.amberInk.opacity(0.35 * opacity)), style: StrokeStyle(lineWidth: 0.8))
                    let numText = Text("\(node.dueItemCount)")
                        .font(.system(size: max(8, 9.8 * s), weight: .bold, design: .rounded))
                        .foregroundStyle(theme.amberInk.opacity(opacity))
                    context.draw(numText, at: badgeCenter, anchor: .center)
                }
            }
        }
    }

    private func drawDotGrid(in context: inout GraphicsContext, size: CGSize, theme: ThemePalette) {
        let spacing: CGFloat = max(22, 28 * scale)
        let startX = offset.width.truncatingRemainder(dividingBy: spacing)
        let startY = offset.height.truncatingRemainder(dividingBy: spacing)
        let dotColor = theme.dotGrid

        var x = startX
        while x < size.width {
            var y = startY
            while y < size.height {
                let rect = CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)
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
        let len: CGFloat = max(6.5, 8.5 * s)
        let spread: CGFloat = 0.44

        let p1 = CGPoint(x: tip.x - len * cos(angle - spread), y: tip.y - len * sin(angle - spread))
        let p2 = CGPoint(x: tip.x - len * cos(angle + spread), y: tip.y - len * sin(angle + spread))

        var arrow = Path()
        arrow.move(to: tip)
        arrow.addLine(to: p1)
        arrow.addLine(to: p2)
        arrow.closeSubpath()
        context.fill(arrow, with: .color(color))
    }

    private func accentColors(for node: GraphLayoutNode, theme: ThemePalette) -> (ink: Color, dot: Color) {
        switch node.ref.kind {
        case .concept:
            let colors = theme.masteryColors(for: node.masteryState ?? .unexplored)
            return (colors.ink, colors.dot)
        case .note:
            return (theme.purpleInk, OLNTheme.userNotePurple)
        case .source:
            return (theme.blueInk, OLNTheme.pinnedTierBlue)
        case .studyItem:
            return (theme.slateInk, OLNTheme.unexploredSlate)
        }
    }

    private func colorForEdge(_ type: GraphEdgeType, theme: ThemePalette) -> Color {
        switch type {
        case .prerequisiteOf: return theme.blueInk
        case .contrastsWith: return theme.amberInk
        case .contradicts: return theme.coralInk
        case .citedIn: return theme.tealInk
        default: return theme.slateInk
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
                withAnimation(.easeOut(duration: 0.16)) {
                    appState.selectedGraphNodeID = node.id
                    appState.selectedGraphNodeKind = node.ref.kind
                }
                return
            }
        }
        withAnimation(.easeOut(duration: 0.16)) {
            appState.selectedGraphNodeID = nil
            appState.selectedGraphNodeKind = nil
        }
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
        let minY = (ys.min() ?? 0) - Double(nodeHeight) * 0.90
        let maxY = (ys.max() ?? 0) + Double(nodeHeight) * 1.15

        let contentW = max(260, maxX - minX)
        let contentH = max(200, maxY - minY)
        let availW = max(260, Double(size.width) - 88)
        let availH = max(200, Double(size.height) - 130)

        let fitScale = min(1.0, max(0.55, min(availW / contentW, availH / contentH)))
        let midX = (minX + maxX) / 2.0
        let midY = (minY + maxY) / 2.0

        scale = CGFloat(fitScale)
        offset = CGSize(
            width: Double(size.width) / 2.0 - midX * fitScale,
            height: Double(size.height) / 2.0 - midY * fitScale - 18.0
        )
        hasFittedInitialViewport = true
    }

    // MARK: - Clean Collapsible Concept Inspector Drawer

    private func nodeInspectorDrawer(theme: ThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Inspector")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.selectedGraphNodeID = nil
                            appState.selectedGraphNodeKind = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(theme.cardMuted))
                    }
                    .buttonStyle(.plain)
                }

                if let concept = selectedConcept {
                    conceptInspectorBody(concept, theme: theme)
                } else if let note = selectedNote {
                    VStack(alignment: .leading, spacing: 10) {
                        SoftBadge(text: "Note", ink: theme.purpleInk, background: theme.purpleBg)
                        Text(note.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Button("Open Note") {
                            appState.selectedSection = .notes
                            Task { await appState.selectNote(note.id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                } else if let source = selectedSource {
                    VStack(alignment: .leading, spacing: 10) {
                        SoftBadge(text: OLNTheme.badgeTitle(for: source.trustTier), ink: theme.blueInk, background: theme.blueBg)
                        Text(source.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Button("Open in Library") {
                            appState.openSourcesTab(.library)
                            Task { await appState.loadSourceReader(sourceID: source.id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
        .background(theme.rail)
    }

    private func conceptInspectorBody(_ concept: Concept, theme: ThemePalette) -> some View {
        let isGoalHighlighted = appState.bottleneckGoalConceptID == concept.id
        let mastery = theme.masteryColors(for: concept.cachedMasteryState)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    SoftBadge(text: OLNTheme.label(for: concept.cachedMasteryState), ink: mastery.ink, background: mastery.bg)
                    if concept.hasStaleAnchors {
                        SoftBadge(text: "Source updated", ink: theme.indigoInk, background: theme.indigoBg)
                    }
                }
                Text(concept.canonicalName)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                if !concept.summary.isEmpty {
                    Text(concept.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.inkSecondary)
                        .lineSpacing(3.5)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                metricBox("Retention", OLNFormatters.percentage(concept.cachedRetrievability), mastery.ink, theme: theme)
                metricBox("Stability", String(format: "%.1fd", concept.cachedMedianStability), theme.blueInk, theme: theme)
                metricBox("Cards", "\(concept.activeItemCount)", theme.inkPrimary, theme: theme)
                metricBox("Due", "\(concept.dueItemCount)", concept.dueItemCount > 0 ? theme.amberInk : theme.inkSecondary, theme: theme)
            }

            Button {
                Task { await appState.highlightBottlenecks(for: concept.id) }
            } label: {
                Text(isGoalHighlighted ? "Clear Bottleneck Highlight" : "Find Prerequisite Bottlenecks")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(isGoalHighlighted ? OLNTheme.unexploredSlate : OLNTheme.fragileCoral)
            .controlSize(.small)

            if isGoalHighlighted {
                if appState.bottleneckConceptIDs.isEmpty {
                    Text("All prerequisites are mastered and fresh.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.emeraldInk)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("BOTTLENECKS (\(appState.bottleneckConceptIDs.count))")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.coralInk)
                        ForEach(appState.bottleneckConceptIDs, id: \.self) { bid in
                            if let bConcept = appState.concepts.first(where: { $0.id == bid }) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(OLNTheme.color(for: bConcept.cachedMasteryState))
                                        .frame(width: 7, height: 7)
                                    Text(bConcept.canonicalName)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(theme.inkPrimary)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.coralBg))
                }
            }

            Divider()
                .overlay(theme.border)

            VStack(spacing: 8) {
                Button {
                    Task {
                        await appState.focusEgoGraph(on: GraphNodeRef(kind: .concept, id: concept.id))
                    }
                } label: {
                    Label("2-Hop Focus", systemImage: "scope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if concept.hasStaleAnchors {
                    Button {
                        appState.openSourcesTab(.updates)
                    } label: {
                        Label("Review Upstream Update", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if concept.dueItemCount > 0 {
                    Button {
                        appState.selectedSection = .study
                        appState.selectedStudyTab = .dailyReview
                    } label: {
                        Label("Review \(concept.dueItemCount) Due Card\(concept.dueItemCount == 1 ? "" : "s")", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
                    .controlSize(.small)
                }
            }
        }
    }

    private func metricBox(_ label: String, _ value: String, _ tint: Color, theme: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(theme.inkTertiary)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 0.75)
        )
    }
}
