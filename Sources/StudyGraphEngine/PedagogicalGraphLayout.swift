import CoreModels
import Foundation

// MARK: - Graph Layout Configuration

/// Geometric spacing parameters for deterministic pedagogical knowledge graph layouts.
public struct GraphLayoutConfiguration: Codable, Sendable, Hashable {
    public var layerSpacing: Double
    public var nodeSpacing: Double
    public var padding: Double
    public var egoHorizontalRingSpacing: Double
    public var egoVerticalRingSpacing: Double
    public var crossingReductionSweeps: Int

    public static let `default` = GraphLayoutConfiguration()

    public init(
        layerSpacing: Double = 240.0,
        nodeSpacing: Double = 130.0,
        padding: Double = 80.0,
        egoHorizontalRingSpacing: Double = 240.0,
        egoVerticalRingSpacing: Double = 180.0,
        crossingReductionSweeps: Int = 4
    ) {
        self.layerSpacing = max(60.0, layerSpacing)
        self.nodeSpacing = max(40.0, nodeSpacing)
        self.padding = max(20.0, padding)
        self.egoHorizontalRingSpacing = max(80.0, egoHorizontalRingSpacing)
        self.egoVerticalRingSpacing = max(80.0, egoVerticalRingSpacing)
        self.crossingReductionSweeps = max(1, crossingReductionSweeps)
    }
}

// MARK: - PedagogicalGraphLayout (GraphLayoutProtocol)

/// Deterministic pedagogical knowledge graph layout & bottleneck analyzer (PRD FR-5.2, FR-5.3, FR-5.4).
///
/// Strictly enforces the **4-node ontology**: `StudyItem`s are ALWAYS collapsed into their parent
/// `Concept`'s `activeItemCount`/`dueItemCount` badges and NEVER emitted as loose graph nodes.
public struct PedagogicalGraphLayout: GraphLayoutProtocol, Sendable, Hashable {
    public let configuration: GraphLayoutConfiguration

    public init(configuration: GraphLayoutConfiguration = .default) {
        self.configuration = configuration
    }

    // MARK: 1. Layered Topological Prerequisite DAG (Sugiyama-Style)

    /// Computes a deterministic Sugiyama-style layered topological layout over `prerequisite_of` edges:
    /// 1. Strict 4-node ontology filter (emits only non-rejected `Concept` nodes; zero `StudyItem` nodes).
    /// 2. Cycle breaking via deterministic DFS back-edge reversal.
    /// 3. Longest-path topological layer assignment (`layer(prereq) < layer(dependent)`).
    /// 4. Alternating barycenter crossing reduction sweeps.
    /// 5. Deterministic 2D coordinates & optional goal-bottleneck dimming (`highlightedGoalID`).
    public func layoutPrerequisiteDAG(
        concepts: [Concept],
        edges: [GraphEdge],
        highlightedGoalID: ULID? = nil
    ) -> GraphLayoutResult {
        let visibleConcepts = concepts
            .filter { $0.status != .rejected }
            .sorted { $0.id < $1.id }

        guard !visibleConcepts.isEmpty else {
            return GraphLayoutResult()
        }

        let conceptByID = Dictionary(uniqueKeysWithValues: visibleConcepts.map { ($0.id, $0) })
        let conceptIDs = visibleConcepts.map(\.id)
        let conceptIDSet = Set(conceptIDs)

        // Filter to non-rejected concept-to-concept edges (never emit StudyItem endpoints or self-loops)
        let visibleEdges = edges
            .filter { edge in
                edge.status != .rejected &&
                edge.from.kind == .concept &&
                edge.to.kind == .concept &&
                edge.from.id != edge.to.id &&
                conceptIDSet.contains(edge.from.id) &&
                conceptIDSet.contains(edge.to.id)
            }
            .sorted { $0.id < $1.id }

        // Build prerequisite adjacency list
        var rawPrereqAdj: [ULID: [ULID]] = Dictionary(uniqueKeysWithValues: conceptIDs.map { ($0, []) })
        for edge in visibleEdges where edge.edgeType == .prerequisiteOf {
            if !rawPrereqAdj[edge.from.id, default: []].contains(edge.to.id) {
                rawPrereqAdj[edge.from.id, default: []].append(edge.to.id)
            }
        }
        for key in rawPrereqAdj.keys {
            rawPrereqAdj[key]?.sort()
        }

        // Stage A: Cycle breaking via deterministic DFS back-edge reversal
        let acyclicAdj = breakCyclesWithDFSBackEdgeReversal(nodes: conceptIDs, adjacency: rawPrereqAdj)

        // Stage B: Longest-path topological layer assignment
        let layerByID = assignLongestPathLayers(nodes: conceptIDs, acyclicAdjacency: acyclicAdj)
        let maxLayer = layerByID.values.max() ?? 0

        var layers = [[ULID]](repeating: [], count: maxLayer + 1)
        for id in conceptIDs {
            layers[layerByID[id] ?? 0].append(id)
        }
        for l in layers.indices {
            layers[l].sort()
        }

        // Build undirected neighbor lookup across adjacent layers for barycenter crossing reduction
        var outgoingByID: [ULID: [ULID]] = [:]
        var incomingByID: [ULID: [ULID]] = [:]
        for (u, targets) in acyclicAdj {
            for v in targets {
                outgoingByID[u, default: []].append(v)
                incomingByID[v, default: []].append(u)
            }
        }

        // Stage C: Barycenter crossing reduction (alternating forward & backward sweeps)
        if layers.count > 1 {
            for _ in 0..<configuration.crossingReductionSweeps {
                // Forward sweep: order layer l by parents in layer l - 1
                for l in 1..<layers.count {
                    let prevPositions = Dictionary(
                        uniqueKeysWithValues: layers[l - 1].enumerated().map { ($0.element, Double($0.offset)) }
                    )
                    sortLayerByBarycenter(
                        &layers[l],
                        neighborLookup: { incomingByID[$0] ?? [] },
                        adjacentPositions: prevPositions
                    )
                }
                // Backward sweep: order layer l by children in layer l + 1
                for l in stride(from: layers.count - 2, through: 0, by: -1) {
                    let nextPositions = Dictionary(
                        uniqueKeysWithValues: layers[l + 1].enumerated().map { ($0.element, Double($0.offset)) }
                    )
                    sortLayerByBarycenter(
                        &layers[l],
                        neighborLookup: { outgoingByID[$0] ?? [] },
                        adjacentPositions: nextPositions
                    )
                }
            }
        }

        // Stage D: Deterministic 2D coordinate assignment (left-to-right prerequisite flow)
        let maxNodesInAnyLayer = layers.map(\.count).max() ?? 1
        let maxLayerHeight = Double(max(0, maxNodesInAnyLayer - 1)) * configuration.nodeSpacing

        // Optional goal bottleneck illumination (PRD FR-5.4)
        let illuminatedIDs: Set<ULID>?
        if let goalID = highlightedGoalID, conceptIDSet.contains(goalID) {
            let bottlenecks = findPrerequisiteBottlenecks(
                goalConceptID: goalID,
                concepts: visibleConcepts,
                edges: visibleEdges
            )
            illuminatedIDs = Set(bottlenecks).union([goalID])
        } else {
            illuminatedIDs = nil
        }

        var positionByID: [ULID: GraphPoint] = [:]
        var layoutNodes: [GraphLayoutNode] = []
        layoutNodes.reserveCapacity(visibleConcepts.count)

        for (layerIndex, layerIDs) in layers.enumerated() {
            let x = configuration.padding + Double(layerIndex) * configuration.layerSpacing
            let layerHeight = Double(max(0, layerIDs.count - 1)) * configuration.nodeSpacing
            let startY = configuration.padding + (maxLayerHeight - layerHeight) / 2.0

            for (rowIndex, id) in layerIDs.enumerated() {
                guard let concept = conceptByID[id] else { continue }
                let y = startY + Double(rowIndex) * configuration.nodeSpacing
                let pos = GraphPoint(x: x, y: y)
                positionByID[id] = pos

                let isDimmed: Bool
                if let illuminatedIDs {
                    isDimmed = !illuminatedIDs.contains(id)
                } else {
                    isDimmed = false
                }

                layoutNodes.append(
                    GraphLayoutNode(
                        ref: GraphNodeRef(kind: .concept, id: concept.id),
                        title: concept.canonicalName,
                        position: pos,
                        layer: layerIndex,
                        masteryState: concept.cachedMasteryState,
                        hasStaleRing: concept.hasStaleAnchors,
                        activeItemCount: concept.activeItemCount,
                        dueItemCount: concept.dueItemCount,
                        isDimmed: isDimmed
                    )
                )
            }
        }

        // Build smooth deterministic edge paths preserving original edge directions
        let layoutEdges: [GraphLayoutEdge] = visibleEdges.compactMap { edge in
            guard let fromPos = positionByID[edge.from.id],
                  let toPos = positionByID[edge.to.id] else { return nil }
            let controlPoints = buildEdgeControlPoints(from: fromPos, to: toPos)
            return GraphLayoutEdge(
                edgeID: edge.id,
                from: edge.from,
                to: edge.to,
                edgeType: edge.edgeType,
                status: edge.status,
                isDashed: edge.status == .suggested,
                controlPoints: controlPoints
            )
        }

        let boundsWidth = configuration.padding * 2.0 + Double(max(0, layers.count - 1)) * configuration.layerSpacing
        let boundsHeight = configuration.padding * 2.0 + maxLayerHeight

        return GraphLayoutResult(
            nodes: layoutNodes,
            edges: layoutEdges,
            boundsWidth: boundsWidth,
            boundsHeight: boundsHeight
        )
    }

    // MARK: 2. Local 2-Hop Ego View Layout (PRD FR-5.3)

    /// Computes a semantic radial/quadrant 1-to-2 hop Ego View centered on an active `Concept` or `Note`:
    /// - Center: active `Concept` or `Note` (`layer == 0`)
    /// - Left (`x < center.x`): prerequisites
    /// - Right (`x > center.x`): dependents & linked notes
    /// - Above (`y < center.y`): `contrasts_with` / `contradicts` concepts
    /// - Below (`y > center.y`): cited `Source`s
    /// Strictly enforces 4-node ontology (never emits `.studyItem` nodes).
    public func layoutEgoView(
        center: GraphNodeRef,
        concepts: [Concept],
        notes: [Note],
        sources: [Source],
        edges: [GraphEdge],
        maxHops: Int = 2
    ) -> GraphLayoutResult {
        // StudyItems are always collapsed into parent Concept badges, never standalone ego nodes.
        guard center.kind != .studyItem else { return GraphLayoutResult() }

        let conceptByID = Dictionary(
            concepts.filter { $0.status != .rejected }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let noteByID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sourceByID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        guard nodeExists(center, concepts: conceptByID, notes: noteByID, sources: sourceByID) else {
            return GraphLayoutResult()
        }

        let clampedHops = max(0, min(maxHops, 2))
        let validEdges = edges
            .filter { edge in
                edge.status != .rejected &&
                edge.from.kind != .studyItem &&
                edge.to.kind != .studyItem &&
                edge.from != edge.to &&
                nodeExists(edge.from, concepts: conceptByID, notes: noteByID, sources: sourceByID) &&
                nodeExists(edge.to, concepts: conceptByID, notes: noteByID, sources: sourceByID)
            }
            .sorted { $0.id < $1.id }

        enum EgoZone: Hashable {
            case center
            case left      // prerequisites
            case right     // dependents / outgoing links
            case above     // contrasts_with / contradicts
            case below     // cited sources
        }

        struct EgoPlacement {
            let ref: GraphNodeRef
            let zone: EgoZone
            let hop: Int
        }

        var placements: [GraphNodeRef: EgoPlacement] = [
            center: EgoPlacement(ref: center, zone: .center, hop: 0)
        ]

        // BFS up to clampedHops hops from center
        var frontier: [GraphNodeRef] = [center]
        for hop in 1...max(1, clampedHops) where hop <= clampedHops {
            var nextFrontier: [GraphNodeRef] = []

            for current in frontier {
                let currentZone = placements[current]?.zone ?? .center

                for edge in validEdges {
                    let neighbor: GraphNodeRef
                    let isOutgoing: Bool
                    if edge.from == current {
                        neighbor = edge.to
                        isOutgoing = true
                    } else if edge.to == current {
                        neighbor = edge.from
                        isOutgoing = false
                    } else {
                        continue
                    }

                    guard placements[neighbor] == nil else { continue }

                    let assignedZone: EgoZone
                    if neighbor.kind == .source || edge.edgeType == .citedIn {
                        assignedZone = .below
                    } else if edge.edgeType == .contrastsWith || edge.edgeType == .contradicts {
                        assignedZone = .above
                    } else if edge.edgeType == .prerequisiteOf {
                        // `neighbor --prerequisite_of--> current` => neighbor is prerequisite (left)
                        // `current --prerequisite_of--> neighbor` => neighbor is dependent (right)
                        assignedZone = isOutgoing ? .right : .left
                    } else if currentZone != .center {
                        // Inherit parent branch zone at hop 2 for structural continuity
                        assignedZone = currentZone
                    } else {
                        assignedZone = isOutgoing ? .right : .left
                    }

                    placements[neighbor] = EgoPlacement(ref: neighbor, zone: assignedZone, hop: hop)
                    nextFrontier.append(neighbor)
                }
            }

            // Deterministic BFS ordering
            nextFrontier.sort { lhs, rhs in
                if lhs.kind.rawValue != rhs.kind.rawValue { return lhs.kind.rawValue < rhs.kind.rawValue }
                return lhs.id < rhs.id
            }
            frontier = nextFrontier
            if frontier.isEmpty { break }
        }

        // Compute unshifted coordinates centered around (0, 0)
        var rawPositions: [GraphNodeRef: GraphPoint] = [center: GraphPoint(x: 0.0, y: 0.0)]
        var layerMap: [GraphNodeRef: Int] = [center: 0]

        let sortedNonCenter = placements.values
            .filter { $0.zone != .center }
            .sorted { lhs, rhs in
                if lhs.hop != rhs.hop { return lhs.hop < rhs.hop }
                if lhs.ref.kind.rawValue != rhs.ref.kind.rawValue { return lhs.ref.kind.rawValue < rhs.ref.kind.rawValue }
                return lhs.ref.id < rhs.ref.id
            }

        // Group by (zone, hop) for clean non-overlapping row/column layout
        for hop in 1...max(1, clampedHops) where hop <= clampedHops {
            let leftGroup = sortedNonCenter.filter { $0.zone == .left && $0.hop == hop }
            for (idx, item) in leftGroup.enumerated() {
                let y = centeredOffset(index: idx, count: leftGroup.count, spacing: configuration.nodeSpacing)
                rawPositions[item.ref] = GraphPoint(
                    x: -Double(hop) * configuration.egoHorizontalRingSpacing,
                    y: y
                )
                layerMap[item.ref] = -hop
            }

            let rightGroup = sortedNonCenter.filter { $0.zone == .right && $0.hop == hop }
            for (idx, item) in rightGroup.enumerated() {
                let y = centeredOffset(index: idx, count: rightGroup.count, spacing: configuration.nodeSpacing)
                rawPositions[item.ref] = GraphPoint(
                    x: Double(hop) * configuration.egoHorizontalRingSpacing,
                    y: y
                )
                layerMap[item.ref] = hop
            }

            let aboveGroup = sortedNonCenter.filter { $0.zone == .above && $0.hop == hop }
            for (idx, item) in aboveGroup.enumerated() {
                let x = centeredOffset(index: idx, count: aboveGroup.count, spacing: configuration.egoHorizontalRingSpacing * 0.85)
                rawPositions[item.ref] = GraphPoint(
                    x: x,
                    y: -Double(hop) * configuration.egoVerticalRingSpacing
                )
                layerMap[item.ref] = 0
            }

            let belowGroup = sortedNonCenter.filter { $0.zone == .below && $0.hop == hop }
            for (idx, item) in belowGroup.enumerated() {
                let x = centeredOffset(index: idx, count: belowGroup.count, spacing: configuration.egoHorizontalRingSpacing * 0.85)
                rawPositions[item.ref] = GraphPoint(
                    x: x,
                    y: Double(hop) * configuration.egoVerticalRingSpacing
                )
                layerMap[item.ref] = 0
            }
        }

        // Normalize into positive canvas coordinates with uniform padding
        let allPoints = Array(rawPositions.values)
        let minX = allPoints.map(\.x).min() ?? 0.0
        let maxX = allPoints.map(\.x).max() ?? 0.0
        let minY = allPoints.map(\.y).min() ?? 0.0
        let maxY = allPoints.map(\.y).max() ?? 0.0

        let shiftX = configuration.padding - minX
        let shiftY = configuration.padding - minY

        let shiftedPositions = rawPositions.mapValues { pt in
            GraphPoint(x: pt.x + shiftX, y: pt.y + shiftY)
        }

        let orderedRefs = [center] + sortedNonCenter.map(\.ref)
        let layoutNodes: [GraphLayoutNode] = orderedRefs.compactMap { ref in
            guard let pos = shiftedPositions[ref] else { return nil }
            let layer = layerMap[ref] ?? 0
            switch ref.kind {
            case .concept:
                guard let concept = conceptByID[ref.id] else { return nil }
                return GraphLayoutNode(
                    ref: ref,
                    title: concept.canonicalName,
                    position: pos,
                    layer: layer,
                    masteryState: concept.cachedMasteryState,
                    hasStaleRing: concept.hasStaleAnchors,
                    activeItemCount: concept.activeItemCount,
                    dueItemCount: concept.dueItemCount,
                    isDimmed: false
                )
            case .note:
                guard let note = noteByID[ref.id] else { return nil }
                return GraphLayoutNode(
                    ref: ref,
                    title: note.title,
                    position: pos,
                    layer: layer,
                    masteryState: nil,
                    hasStaleRing: note.stalenessStatus.requiresReview,
                    activeItemCount: 0,
                    dueItemCount: 0,
                    isDimmed: false
                )
            case .source:
                guard let source = sourceByID[ref.id] else { return nil }
                return GraphLayoutNode(
                    ref: ref,
                    title: source.title,
                    position: pos,
                    layer: layer,
                    masteryState: nil,
                    hasStaleRing: source.status == .unreachable,
                    activeItemCount: 0,
                    dueItemCount: 0,
                    isDimmed: false
                )
            case .studyItem:
                return nil
            }
        }

        let includedRefs = Set(orderedRefs)
        let layoutEdges: [GraphLayoutEdge] = validEdges.compactMap { edge in
            guard includedRefs.contains(edge.from),
                  includedRefs.contains(edge.to),
                  let fromPos = shiftedPositions[edge.from],
                  let toPos = shiftedPositions[edge.to] else { return nil }
            return GraphLayoutEdge(
                edgeID: edge.id,
                from: edge.from,
                to: edge.to,
                edgeType: edge.edgeType,
                status: edge.status,
                isDashed: edge.status == .suggested,
                controlPoints: buildEdgeControlPoints(from: fromPos, to: toPos)
            )
        }

        let boundsWidth = (maxX - minX) + configuration.padding * 2.0
        let boundsHeight = (maxY - minY) + configuration.padding * 2.0

        return GraphLayoutResult(
            nodes: layoutNodes,
            edges: layoutEdges,
            boundsWidth: boundsWidth,
            boundsHeight: boundsHeight
        )
    }

    // MARK: 3. Weak-Prerequisite Bottleneck BFS (<20 ms, PRD FR-5.4)

    /// Performs upstream BFS over verified `prerequisite_of` edges starting from `goalConceptID`,
    /// returning fragile, unexplored, or stale blocking ancestors ordered from deepest foundational
    /// root cause toward the goal.
    public func findPrerequisiteBottlenecks(
        goalConceptID: ULID,
        concepts: [Concept],
        edges: [GraphEdge]
    ) -> [ULID] {
        let conceptByID = Dictionary(
            concepts.filter { $0.status != .rejected }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard conceptByID[goalConceptID] != nil else { return [] }

        // Reverse adjacency: `dependent -> [prerequisites]` where `prereq --prerequisite_of--> dependent`
        var upstreamByDependent: [ULID: [ULID]] = [:]
        for edge in edges where
            edge.edgeType == .prerequisiteOf &&
            edge.status == .verified &&
            edge.from.kind == .concept &&
            edge.to.kind == .concept &&
            edge.from.id != edge.to.id &&
            conceptByID[edge.from.id] != nil &&
            conceptByID[edge.to.id] != nil {
            upstreamByDependent[edge.to.id, default: []].append(edge.from.id)
        }
        for key in upstreamByDependent.keys {
            upstreamByDependent[key]?.sort()
        }

        // Standard O(V + E) cycle-safe BFS using head index
        var visited: Set<ULID> = [goalConceptID]
        var queue: [(id: ULID, depth: Int)] = [(goalConceptID, 0)]
        var head = 0
        var bottlenecks: [(id: ULID, depth: Int, concept: Concept)] = []

        while head < queue.count {
            let (currentID, depth) = queue[head]
            head += 1

            for prereqID in upstreamByDependent[currentID] ?? [] {
                guard visited.insert(prereqID).inserted else { continue }
                let nextDepth = depth + 1
                queue.append((prereqID, nextDepth))

                if let concept = conceptByID[prereqID], isBlockingBottleneck(concept) {
                    bottlenecks.append((prereqID, nextDepth, concept))
                }
            }
        }

        // Order deepest foundational bottlenecks first; tie-break by severity & ULID
        bottlenecks.sort { lhs, rhs in
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            let lhsSeverity = bottleneckSeverityRank(lhs.concept)
            let rhsSeverity = bottleneckSeverityRank(rhs.concept)
            if lhsSeverity != rhsSeverity { return lhsSeverity < rhsSeverity }
            return lhs.id < rhs.id
        }

        return bottlenecks.map(\.id)
    }

    // MARK: Private Sugiyama & Helper Algorithms

    /// Deterministic DFS back-edge reversal converting any cyclic directed graph into a strict DAG.
    private func breakCyclesWithDFSBackEdgeReversal(
        nodes: [ULID],
        adjacency: [ULID: [ULID]]
    ) -> [ULID: [ULID]] {
        enum VisitState { case unvisited, visiting, visited }

        var state: [ULID: VisitState] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, .unvisited) })
        var backEdges: Set<DirectedPair> = []

        func dfs(_ u: ULID) {
            state[u] = .visiting
            for v in adjacency[u] ?? [] {
                switch state[v] ?? .unvisited {
                case .unvisited:
                    dfs(v)
                case .visiting:
                    backEdges.insert(DirectedPair(from: u, to: v))
                case .visited:
                    break
                }
            }
            state[u] = .visited
        }

        for node in nodes where state[node] == .unvisited {
            dfs(node)
        }

        var acyclic: [ULID: [ULID]] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, []) })
        for (u, targets) in adjacency {
            for v in targets {
                if backEdges.contains(DirectedPair(from: u, to: v)) {
                    // Reverse back-edge u -> v into v -> u (avoiding duplicate edge)
                    if !acyclic[v, default: []].contains(u) {
                        acyclic[v, default: []].append(u)
                    }
                } else {
                    if !acyclic[u, default: []].contains(v) {
                        acyclic[u, default: []].append(v)
                    }
                }
            }
        }
        for key in acyclic.keys {
            acyclic[key]?.sort()
        }
        return acyclic
    }

    /// Longest-path layering via deterministic Kahn topological sort (`layer[v] = max(layer[u] + 1)`).
    private func assignLongestPathLayers(
        nodes: [ULID],
        acyclicAdjacency: [ULID: [ULID]]
    ) -> [ULID: Int] {
        var inDegree: [ULID: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, 0) })
        for (_, targets) in acyclicAdjacency {
            for v in targets {
                inDegree[v, default: 0] += 1
            }
        }

        var ready = nodes.filter { (inDegree[$0] ?? 0) == 0 }.sorted()
        var layerByID: [ULID: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0, 0) })

        var head = 0
        while head < ready.count {
            let u = ready[head]
            head += 1
            let uLayer = layerByID[u] ?? 0

            for v in acyclicAdjacency[u] ?? [] {
                if uLayer + 1 > (layerByID[v] ?? 0) {
                    layerByID[v] = uLayer + 1
                }
                let nextIn = (inDegree[v] ?? 1) - 1
                inDegree[v] = nextIn
                if nextIn == 0 {
                    ready.append(v)
                }
            }
        }

        return layerByID
    }

    private func sortLayerByBarycenter(
        _ layer: inout [ULID],
        neighborLookup: (ULID) -> [ULID],
        adjacentPositions: [ULID: Double]
    ) {
        let currentIndexByID = Dictionary(uniqueKeysWithValues: layer.enumerated().map { ($0.element, Double($0.offset)) })

        let scored: [(id: ULID, barycenter: Double)] = layer.map { id in
            let neighborPositions = neighborLookup(id).compactMap { adjacentPositions[$0] }
            let barycenter: Double
            if neighborPositions.isEmpty {
                barycenter = currentIndexByID[id] ?? 0.0
            } else {
                barycenter = neighborPositions.reduce(0.0, +) / Double(neighborPositions.count)
            }
            return (id, barycenter)
        }

        layer = scored
            .sorted { lhs, rhs in
                if abs(lhs.barycenter - rhs.barycenter) > 1e-9 {
                    return lhs.barycenter < rhs.barycenter
                }
                return lhs.id < rhs.id
            }
            .map(\.id)
    }

    private func buildEdgeControlPoints(from: GraphPoint, to: GraphPoint) -> [GraphPoint] {
        let midX = (from.x + to.x) / 2.0
        return [
            from,
            GraphPoint(x: midX, y: from.y),
            GraphPoint(x: midX, y: to.y),
            to
        ]
    }

    private func centeredOffset(index: Int, count: Int, spacing: Double) -> Double {
        guard count > 1 else { return 0.0 }
        let span = Double(count - 1) * spacing
        return -span / 2.0 + Double(index) * spacing
    }

    private func nodeExists(
        _ ref: GraphNodeRef,
        concepts: [ULID: Concept],
        notes: [ULID: Note],
        sources: [ULID: Source]
    ) -> Bool {
        switch ref.kind {
        case .concept: return concepts[ref.id] != nil
        case .note: return notes[ref.id] != nil
        case .source: return sources[ref.id] != nil
        case .studyItem: return false
        }
    }

    private func isBlockingBottleneck(_ concept: Concept) -> Bool {
        concept.cachedMasteryState == .fragile ||
        concept.cachedMasteryState == .unexplored ||
        concept.hasStaleAnchors
    }

    private func bottleneckSeverityRank(_ concept: Concept) -> Int {
        if concept.hasStaleAnchors { return 0 }
        switch concept.cachedMasteryState {
        case .fragile: return 1
        case .unexplored: return 2
        case .consolidating: return 3
        case .mastered: return 4
        }
    }

    private struct DirectedPair: Hashable {
        let from: ULID
        let to: ULID
    }
}
