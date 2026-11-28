import CoreModels
import Foundation
import StudyGraphEngine
import Testing

@Suite("Pedagogical Knowledge Graph Layout, 2-Hop Ego View & Bottleneck BFS")
struct PedagogicalGraphLayoutTests {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    @Test("4-node ontology strictly collapses StudyItems into Concept badges and never emits loose StudyItem nodes")
    func strictFourNodeOntologyEnforcement() {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        let c1 = Concept(
            id: ULID.generate(at: baseDate),
            notebookID: nbID,
            slug: "actors",
            canonicalName: "Swift Actors",
            cachedMasteryState: .consolidating,
            activeItemCount: 24,
            dueItemCount: 5
        )
        let rejectedConcept = Concept(
            id: ULID.generate(at: baseDate.addingTimeInterval(1)),
            notebookID: nbID,
            slug: "noise",
            canonicalName: "Rejected AI Concept",
            status: .rejected
        )
        let looseStudyItemID = ULID.generate(at: baseDate.addingTimeInterval(2))

        let rogueStudyEdge = GraphEdge(
            notebookID: nbID,
            from: GraphNodeRef(kind: .concept, id: c1.id),
            to: GraphNodeRef(kind: .studyItem, id: looseStudyItemID),
            edgeType: .partOf
        )

        let dagResult = layout.layoutPrerequisiteDAG(concepts: [c1, rejectedConcept], edges: [rogueStudyEdge])
        #expect(dagResult.nodes.count == 1)
        #expect(dagResult.nodes[0].ref == GraphNodeRef(kind: .concept, id: c1.id))
        #expect(dagResult.nodes[0].activeItemCount == 24)
        #expect(dagResult.nodes[0].dueItemCount == 5)
        #expect(dagResult.nodes.allSatisfy { $0.ref.kind != .studyItem })
        #expect(dagResult.edges.isEmpty)

        // Ego view centered on a StudyItem refuses to emit loose StudyItem nodes
        let egoStudy = layout.layoutEgoView(
            center: GraphNodeRef(kind: .studyItem, id: looseStudyItemID),
            concepts: [c1],
            notes: [],
            sources: [],
            edges: [rogueStudyEdge]
        )
        #expect(egoStudy.nodes.isEmpty)
    }

    @Test("Sugiyama Prerequisite DAG enforces longest-path topological layering, barycenter reduction, and determinism")
    func sugiyamaTopologicalLayeringAndDeterminism() throws {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        // Diamond + shortcut: A -> B -> D, A -> C -> D, A -> D (longest path places D in layer 2)
        let a = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(1)), notebookID: nbID, slug: "a", canonicalName: "Foundation A", cachedMasteryState: .mastered)
        let b = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(2)), notebookID: nbID, slug: "b", canonicalName: "Middle B", cachedMasteryState: .consolidating)
        let c = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(3)), notebookID: nbID, slug: "c", canonicalName: "Middle C", cachedMasteryState: .fragile)
        let d = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(4)), notebookID: nbID, slug: "d", canonicalName: "Capstone D", cachedMasteryState: .unexplored)

        let edges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: a.id), to: GraphNodeRef(kind: .concept, id: b.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: a.id), to: GraphNodeRef(kind: .concept, id: c.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: b.id), to: GraphNodeRef(kind: .concept, id: d.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: c.id), to: GraphNodeRef(kind: .concept, id: d.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: a.id), to: GraphNodeRef(kind: .concept, id: d.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: b.id), to: GraphNodeRef(kind: .concept, id: c.id), edgeType: .contrastsWith, provenance: .aiSuggested, status: .suggested)
        ]

        let result1 = layout.layoutPrerequisiteDAG(concepts: [d, c, b, a], edges: edges.reversed())
        let result2 = layout.layoutPrerequisiteDAG(concepts: [a, b, c, d], edges: edges)

        // 100% deterministic regardless of input ordering
        #expect(result1 == result2)

        let nodeByID = Dictionary(uniqueKeysWithValues: result1.nodes.map { ($0.id, $0) })
        let nA = try #require(nodeByID[a.id])
        let nB = try #require(nodeByID[b.id])
        let nC = try #require(nodeByID[c.id])
        let nD = try #require(nodeByID[d.id])

        #expect(nA.layer == 0)
        #expect(nB.layer == 1)
        #expect(nC.layer == 1)
        #expect(nD.layer == 2)

        #expect(nA.position.x < nB.position.x)
        #expect(nB.position.x == nC.position.x)
        #expect(nB.position.x < nD.position.x)
        #expect(nB.position.y != nC.position.y)

        // Ghost AI suggestion edge is dashed
        let ghostEdge = try #require(result1.edges.first { $0.edgeType == .contrastsWith })
        #expect(ghostEdge.isDashed == true)
        #expect(ghostEdge.controlPoints.count == 4)
    }

    @Test("Sugiyama layout handles prerequisite cycles cleanly via DFS back-edge reversal without looping")
    func sugiyamaCycleHandling() throws {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        let c1 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(1)), notebookID: nbID, slug: "c1", canonicalName: "C1")
        let c2 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(2)), notebookID: nbID, slug: "c2", canonicalName: "C2")
        let c3 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(3)), notebookID: nbID, slug: "c3", canonicalName: "C3")

        // 3-node cycle: c1 -> c2 -> c3 -> c1
        let cycleEdges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: c1.id), to: GraphNodeRef(kind: .concept, id: c2.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: c2.id), to: GraphNodeRef(kind: .concept, id: c3.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: c3.id), to: GraphNodeRef(kind: .concept, id: c1.id), edgeType: .prerequisiteOf)
        ]

        let result = layout.layoutPrerequisiteDAG(concepts: [c1, c2, c3], edges: cycleEdges)
        #expect(result.nodes.count == 3)
        #expect(result.edges.count == 3)

        // All coordinates are finite and non-overlapping
        for node in result.nodes {
            #expect(node.position.x.isFinite && node.position.y.isFinite)
            #expect(node.position.x >= 0 && node.position.y >= 0)
        }
        let uniquePoints = Set(result.nodes.map(\.position))
        #expect(uniquePoints.count == 3)

        // Back-edge reversal produces layers 0, 1, 2 while preserving original directed edges
        let layers = Set(result.nodes.map(\.layer))
        #expect(layers == Set([0, 1, 2]))
    }

    @Test("Barycenter crossing reduction untangles crossed two-layer prerequisite edges")
    func barycenterCrossingReduction() throws {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        // Layer 0: u0 < u1; Layer 1: v0 < v1; Edges cross initially: u0 -> v1 and u1 -> v0
        let u0 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(1)), notebookID: nbID, slug: "u0", canonicalName: "U0")
        let u1 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(2)), notebookID: nbID, slug: "u1", canonicalName: "U1")
        let v0 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(3)), notebookID: nbID, slug: "v0", canonicalName: "V0")
        let v1 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(4)), notebookID: nbID, slug: "v1", canonicalName: "V1")

        let edges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: u0.id), to: GraphNodeRef(kind: .concept, id: v1.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: u1.id), to: GraphNodeRef(kind: .concept, id: v0.id), edgeType: .prerequisiteOf)
        ]

        let result = layout.layoutPrerequisiteDAG(concepts: [u0, u1, v0, v1], edges: edges)
        let byID = Dictionary(uniqueKeysWithValues: result.nodes.map { ($0.id, $0) })

        let pU0 = try #require(byID[u0.id]).position
        let pU1 = try #require(byID[u1.id]).position
        let pV0 = try #require(byID[v0.id]).position
        let pV1 = try #require(byID[v1.id]).position

        // Untangled: connected pairs share the same relative vertical ordering (zero crossing!)
        let sameOrder = (pU0.y < pU1.y && pV1.y < pV0.y) || (pU0.y > pU1.y && pV1.y > pV0.y)
        #expect(sameOrder)
    }

    @Test("Local 2-Hop Ego View places prerequisites left, dependents right, contrasts above, and sources below")
    func twoHopEgoViewQuadrants() throws {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        let centerConcept = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(1)), notebookID: nbID, slug: "actors", canonicalName: "Actors")
        let prereq1 = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(2)), notebookID: nbID, slug: "sendable", canonicalName: "Sendable")
        let prereq2Hop = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(3)), notebookID: nbID, slug: "value-types", canonicalName: "Value Types")
        let prereq3HopTooFar = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(4)), notebookID: nbID, slug: "memory-model", canonicalName: "Memory Model")
        let dependent = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(5)), notebookID: nbID, slug: "global-actor", canonicalName: "Global Actor")
        let contrasting = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(6)), notebookID: nbID, slug: "mutex", canonicalName: "OSAllocatedUnfairLock / Mutex")
        let source = Source(id: ULID.generate(at: baseDate.addingTimeInterval(7)), notebookID: nbID, canonicalURL: "https://swift.org/actors", title: "SE-0306 Actors", sourceType: .webArticle)

        let edges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: prereq1.id), to: GraphNodeRef(kind: .concept, id: centerConcept.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: prereq2Hop.id), to: GraphNodeRef(kind: .concept, id: prereq1.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: prereq3HopTooFar.id), to: GraphNodeRef(kind: .concept, id: prereq2Hop.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: centerConcept.id), to: GraphNodeRef(kind: .concept, id: dependent.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: centerConcept.id), to: GraphNodeRef(kind: .concept, id: contrasting.id), edgeType: .contrastsWith),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: centerConcept.id), to: GraphNodeRef(kind: .source, id: source.id), edgeType: .citedIn)
        ]

        let ego = layout.layoutEgoView(
            center: GraphNodeRef(kind: .concept, id: centerConcept.id),
            concepts: [centerConcept, prereq1, prereq2Hop, prereq3HopTooFar, dependent, contrasting],
            notes: [],
            sources: [source],
            edges: edges,
            maxHops: 2
        )

        let byID = Dictionary(uniqueKeysWithValues: ego.nodes.map { ($0.id, $0) })
        let nCenter = try #require(byID[centerConcept.id])
        let nPrereq1 = try #require(byID[prereq1.id])
        let nPrereq2 = try #require(byID[prereq2Hop.id])
        let nDependent = try #require(byID[dependent.id])
        let nContrast = try #require(byID[contrasting.id])
        let nSource = try #require(byID[source.id])

        // 3-hop node MUST be excluded by maxHops == 2
        #expect(byID[prereq3HopTooFar.id] == nil)

        // Exact spatial quadrants
        #expect(nCenter.layer == 0)
        #expect(nPrereq2.position.x < nPrereq1.position.x)
        #expect(nPrereq1.position.x < nCenter.position.x) // Prerequisites left
        #expect(nDependent.position.x > nCenter.position.x) // Dependents right
        #expect(nContrast.position.y < nCenter.position.y) // contrasts_with above
        #expect(nSource.position.y > nCenter.position.y) // Cited Sources below

        // Note-centered Ego View places cited Source below and linked Concept cleanly
        let note = Note(id: ULID.generate(at: baseDate.addingTimeInterval(8)), notebookID: nbID, fileRelPath: "notes/actors.md", title: "Actor Notes")
        let noteEdges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .note, id: note.id), to: GraphNodeRef(kind: .source, id: source.id), edgeType: .citedIn),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .note, id: note.id), to: GraphNodeRef(kind: .concept, id: centerConcept.id), edgeType: .linksTo)
        ]
        let noteEgo = layout.layoutEgoView(
            center: GraphNodeRef(kind: .note, id: note.id),
            concepts: [centerConcept],
            notes: [note],
            sources: [source],
            edges: noteEdges,
            maxHops: 2
        )
        let noteMap = Dictionary(uniqueKeysWithValues: noteEgo.nodes.map { ($0.id, $0) })
        let nNoteCenter = try #require(noteMap[note.id])
        let nNoteSource = try #require(noteMap[source.id])
        #expect(nNoteCenter.layer == 0)
        #expect(nNoteSource.position.y > nNoteCenter.position.y)
        #expect(noteEgo.nodes.allSatisfy { $0.ref.kind != .studyItem })
    }

    @Test("Weak-Prerequisite Bottleneck BFS finds deep fragile/unexplored/stale ancestors through mastered parents and dims non-bottlenecks")
    func weakPrerequisiteBottleneckBFSAndDimming() throws {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        // Chain: deepUnexplored -> masteredMid -> goal
        //        stalePrereq -> goal
        //        unrelatedFragile (not upstream of goal!)
        let deepUnexplored = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(1)), notebookID: nbID, slug: "deep", canonicalName: "Deep Foundation", cachedMasteryState: .unexplored)
        let masteredMid = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(2)), notebookID: nbID, slug: "mid", canonicalName: "Mastered Mid", cachedMasteryState: .mastered)
        let stalePrereq = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(3)), notebookID: nbID, slug: "stale", canonicalName: "Stale Mastered Prereq", cachedMasteryState: .mastered, hasStaleAnchors: true)
        let goal = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(4)), notebookID: nbID, slug: "goal", canonicalName: "Goal Concept", cachedMasteryState: .consolidating)
        let unrelatedFragile = Concept(id: ULID.generate(at: baseDate.addingTimeInterval(5)), notebookID: nbID, slug: "other", canonicalName: "Unrelated Fragile", cachedMasteryState: .fragile)

        let edges = [
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: deepUnexplored.id), to: GraphNodeRef(kind: .concept, id: masteredMid.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: masteredMid.id), to: GraphNodeRef(kind: .concept, id: goal.id), edgeType: .prerequisiteOf),
            GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: stalePrereq.id), to: GraphNodeRef(kind: .concept, id: goal.id), edgeType: .prerequisiteOf)
        ]

        let allConcepts = [deepUnexplored, masteredMid, stalePrereq, goal, unrelatedFragile]
        let bottlenecks = layout.findPrerequisiteBottlenecks(
            goalConceptID: goal.id,
            concepts: allConcepts,
            edges: edges
        )

        // Must traverse THROUGH masteredMid to find deepUnexplored, plus stalePrereq; excludes masteredMid & unrelatedFragile
        #expect(bottlenecks.count == 2)
        #expect(bottlenecks[0] == deepUnexplored.id) // Deepest foundation first
        #expect(bottlenecks[1] == stalePrereq.id)

        // Highlighting goal in Prerequisite DAG illuminates goal + bottlenecks and dims mastered & unrelated nodes
        let highlightedDAG = layout.layoutPrerequisiteDAG(concepts: allConcepts, edges: edges, highlightedGoalID: goal.id)
        let byID = Dictionary(uniqueKeysWithValues: highlightedDAG.nodes.map { ($0.id, $0) })

        #expect(try #require(byID[goal.id]).isDimmed == false)
        #expect(try #require(byID[deepUnexplored.id]).isDimmed == false)
        #expect(try #require(byID[stalePrereq.id]).isDimmed == false)
        #expect(try #require(byID[masteredMid.id]).isDimmed == true)
        #expect(try #require(byID[unrelatedFragile.id]).isDimmed == true)
    }

    @Test("Bottleneck BFS executes well under <20 ms on a 500-concept prerequisite graph (PRD FR-5.4)")
    func bottleneckBFSPerformanceBudget() {
        let layout = PedagogicalGraphLayout()
        let nbID = ULID.generate(at: baseDate)

        let concepts: [Concept] = (0..<500).map { i in
            Concept(
                id: ULID.generate(at: baseDate.addingTimeInterval(Double(i))),
                notebookID: nbID,
                slug: "c-\(i)",
                canonicalName: "Concept \(i)",
                cachedMasteryState: (i % 7 == 0) ? .fragile : .mastered
            )
        }

        var edges: [GraphEdge] = []
        edges.reserveCapacity(1_400)
        for i in 1..<concepts.count {
            // Connect to up to 3 earlier prerequisites
            edges.append(GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: concepts[i - 1].id), to: GraphNodeRef(kind: .concept, id: concepts[i].id), edgeType: .prerequisiteOf))
            if i >= 5 {
                edges.append(GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: concepts[i - 5].id), to: GraphNodeRef(kind: .concept, id: concepts[i].id), edgeType: .prerequisiteOf))
            }
            if i >= 13 {
                edges.append(GraphEdge(notebookID: nbID, from: GraphNodeRef(kind: .concept, id: concepts[i - 13].id), to: GraphNodeRef(kind: .concept, id: concepts[i].id), edgeType: .prerequisiteOf))
            }
        }

        let goalID = concepts[499].id
        let start = ContinuousClock.now
        let bottlenecks = layout.findPrerequisiteBottlenecks(goalConceptID: goalID, concepts: concepts, edges: edges)
        let elapsed = ContinuousClock.now - start

        #expect(!bottlenecks.isEmpty)
        #expect(elapsed < .milliseconds(20))
    }
}
