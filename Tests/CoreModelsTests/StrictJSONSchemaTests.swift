import CoreModels
import Foundation
import Testing

@Suite("OpenAI-Strict JSON Schema Compliance & Codable Alignment")
struct StrictJSONSchemaTests {
    @Test("All 5 PRD structured schemas satisfy recursive OpenAI-strict subset rules")
    func allSchemasPassStrictValidator() throws {
        try StrictJSONSchemaValidator.validate(FlashcardBatchSchema.self)
        try StrictJSONSchemaValidator.validate(StaleCardPatchSchema.self)
        try StrictJSONSchemaValidator.validate(MicroExamSchema.self)
        try StrictJSONSchemaValidator.validate(RubricGradeSchema.self)
        try StrictJSONSchemaValidator.validate(GraphSuggestionBatchSchema.self)
    }

    @Test("Validator rejects non-strict schemas (missing additionalProperties or missing required keys)")
    func validatorCatchesViolations() {
        let missingAdditionalProps = #"""
        {
          "type": "object",
          "required": ["a"],
          "properties": { "a": { "type": "string" } }
        }
        """#
        let issues1 = StrictJSONSchemaValidator.validate(schemaString: missingAdditionalProps)
        #expect(!issues1.isEmpty)

        let incompleteRequired = #"""
        {
          "type": "object",
          "additionalProperties": false,
          "required": ["a"],
          "properties": {
            "a": { "type": "string" },
            "b": { "type": ["string", "null"] }
          }
        }
        """#
        let issues2 = StrictJSONSchemaValidator.validate(schemaString: incompleteRequired)
        #expect(issues2.contains { $0.contains("missing from required: b") })
    }

    @Test("All 5 strict schema Swift structs decode directly from snake_case schema-conforming JSON")
    func snakeCaseDecodingAndRoundTrip() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // 1. FlashcardBatchSchema
        let flashcardJSON = #"""
        {
          "cards": [
            {
              "item_type": "contrast_card",
              "bloom_level": "analyze",
              "concept_slug": "actor-reentrancy",
              "prompt_markdown": "Contrast Swift actor reentrancy vs mutex lock holding across await.",
              "answer_markdown": "Actors release isolation at await points; mutexes must never be held across awaits.",
              "chunk_id": "C1",
              "verbatim_quote": "Actor methods may suspend at await points.",
              "sibling_group_key": null
            }
          ],
          "skipped_reason": null
        }
        """#
        let flashcards = try decoder.decode(FlashcardBatchSchema.self, from: Data(flashcardJSON.utf8))
        #expect(flashcards.cards.count == 1)
        #expect(flashcards.cards[0].itemType == .contrastCard)
        #expect(try decoder.decode(FlashcardBatchSchema.self, from: encoder.encode(flashcards)) == flashcards)

        // 2. StaleCardPatchSchema
        let patchJSON = #"""
        {
          "study_item_id": "01J8Z01234ABCDEFGHJKMNPQRS",
          "change_severity": "substantive_change",
          "updated_prompt_markdown": "What is the default isolation in Swift 6.2 approachable concurrency?",
          "updated_answer_markdown": "Opt-in MainActor default isolation per module.",
          "supporting_verbatim_quote": "Modules may opt into MainActor default isolation.",
          "change_summary": "Updated default isolation semantics.",
          "recommended_soft_reset": true
        }
        """#
        let patch = try decoder.decode(StaleCardPatchSchema.self, from: Data(patchJSON.utf8))
        #expect(patch.changeSeverity == .substantiveChange)
        #expect(patch.recommendedSoftReset)
        #expect(try decoder.decode(StaleCardPatchSchema.self, from: encoder.encode(patch)) == patch)

        // 3. MicroExamSchema
        let examJSON = #"""
        {
          "exam_title": "Swift Concurrency Diagnostics",
          "questions": [
            {
              "question_id": "q1",
              "question_type": "short_answer",
              "bloom_level": "evaluate",
              "concept_slug": "actor-reentrancy",
              "prompt_markdown": "Identify the race condition in this actor cache loader.",
              "choices": null,
              "correct_choice_index": null,
              "reference_answer_markdown": "Check cache dictionary again after await to avoid duplicate fetches.",
              "rubric_criteria": [
                {
                  "criterion_id": "r1",
                  "description": "Identifies re-checking cache state after suspension",
                  "weight": 1.0
                }
              ],
              "chunk_id": "C2",
              "verbatim_quote": "Re-verify actor invariants after every await."
            }
          ]
        }
        """#
        let exam = try decoder.decode(MicroExamSchema.self, from: Data(examJSON.utf8))
        #expect(exam.questions.count == 1)
        #expect(exam.questions[0].rubricCriteria.count == 1)
        #expect(try decoder.decode(MicroExamSchema.self, from: encoder.encode(exam)) == exam)

        // 4. RubricGradeSchema
        let gradeJSON = #"""
        {
          "question_grades": [
            {
              "question_id": "q1",
              "overall_score": 0.5,
              "misconception_diagnosis": "Assumed actors serialize entire async method body atomically.",
              "criterion_results": [
                {
                  "criterion_id": "r1",
                  "verdict": "fail",
                  "score": 0.0,
                  "explanation": "Did not mention interleaving during suspension.",
                  "cited_chunk_id": "C2"
                }
              ],
              "suggested_remedial_prompt": "Why can two tasks interleave inside the same Swift actor method?"
            }
          ]
        }
        """#
        let grade = try decoder.decode(RubricGradeSchema.self, from: Data(gradeJSON.utf8))
        #expect(grade.questionGrades.count == 1)
        #expect(grade.questionGrades[0].criterionResults[0].verdict == "fail")
        #expect(try decoder.decode(RubricGradeSchema.self, from: encoder.encode(grade)) == grade)

        // 5. GraphSuggestionBatchSchema
        let graphJSON = #"""
        {
          "concepts": [
            {
              "slug": "sendable",
              "canonical_name": "Sendable",
              "aliases": ["@Sendable"],
              "summary": "Marker protocol for thread-safe value transfer across concurrency domains.",
              "chunk_id": "C1",
              "verbatim_quote": "Types conforming to Sendable can safely cross isolation boundaries."
            }
          ],
          "edges": [
            {
              "from_concept_slug": "sendable",
              "to_concept_slug": "actor-reentrancy",
              "edge_type": "prerequisite_of",
              "confidence": 0.92,
              "rationale": "Isolation boundary safety underpins actor state reasoning.",
              "chunk_id": "C1",
              "verbatim_quote": "Types conforming to Sendable can safely cross isolation boundaries."
            }
          ]
        }
        """#
        let graph = try decoder.decode(GraphSuggestionBatchSchema.self, from: Data(graphJSON.utf8))
        #expect(graph.concepts.count == 1)
        #expect(graph.edges[0].edgeType == .prerequisiteOf)
        #expect(try decoder.decode(GraphSuggestionBatchSchema.self, from: encoder.encode(graph)) == graph)
    }
}
