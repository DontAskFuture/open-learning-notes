import Foundation

// MARK: - OpenAI-Strict JSON Schema Contract (PRD Section 4.3, Binding #5)

/// Contract conformed to by all structured LLM generation payloads.
/// Every schema conforms to the Common Lowest-Denominator OpenAI-Strict JSON Schema Profile:
/// - `"additionalProperties": false` on every object recursively
/// - Every declared property listed in `"required"` (optional fields modeled as nullable unions)
/// - Bounded arrays (`maxItems`) to avoid output truncation
public protocol StrictJSONSchemaContract: Codable, Sendable, Hashable {
    static var schemaName: String { get }
    static var schemaVersion: String { get }
    static var jsonSchemaString: String { get }
}

extension StrictJSONSchemaContract {
    public static var jsonSchemaData: Data {
        Data(jsonSchemaString.utf8)
    }
}

// MARK: - 1. FlashcardBatchSchema (PRD FR-4.1)

public struct DraftedFlashcard: Codable, Sendable, Hashable {
    public let itemType: StudyItemType
    public let bloomLevel: BloomLevel
    public let conceptSlug: String
    public let promptMarkdown: String
    public let answerMarkdown: String
    public let chunkID: String
    public let verbatimQuote: String
    public let siblingGroupKey: String?

    public enum CodingKeys: String, CodingKey {
        case itemType = "item_type"
        case bloomLevel = "bloom_level"
        case conceptSlug = "concept_slug"
        case promptMarkdown = "prompt_markdown"
        case answerMarkdown = "answer_markdown"
        case chunkID = "chunk_id"
        case verbatimQuote = "verbatim_quote"
        case siblingGroupKey = "sibling_group_key"
    }

    public init(
        itemType: StudyItemType,
        bloomLevel: BloomLevel,
        conceptSlug: String,
        promptMarkdown: String,
        answerMarkdown: String,
        chunkID: String,
        verbatimQuote: String,
        siblingGroupKey: String? = nil
    ) {
        self.itemType = itemType
        self.bloomLevel = bloomLevel
        self.conceptSlug = conceptSlug
        self.promptMarkdown = promptMarkdown
        self.answerMarkdown = answerMarkdown
        self.chunkID = chunkID
        self.verbatimQuote = verbatimQuote
        self.siblingGroupKey = siblingGroupKey
    }
}

public struct FlashcardBatchSchema: StrictJSONSchemaContract {
    public static let schemaName = "flashcard_batch"
    public static let schemaVersion = "1.0"

    public let cards: [DraftedFlashcard]
    public let skippedReason: String?

    public enum CodingKeys: String, CodingKey {
        case cards
        case skippedReason = "skipped_reason"
    }

    public init(cards: [DraftedFlashcard], skippedReason: String? = nil) {
        self.cards = cards
        self.skippedReason = skippedReason
    }

    public static let jsonSchemaString: String = #"""
{
  "type": "object",
  "additionalProperties": false,
  "required": ["cards", "skipped_reason"],
  "properties": {
    "cards": {
      "type": "array",
      "maxItems": 15,
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "item_type",
          "bloom_level",
          "concept_slug",
          "prompt_markdown",
          "answer_markdown",
          "chunk_id",
          "verbatim_quote",
          "sibling_group_key"
        ],
        "properties": {
          "item_type": {
            "type": "string",
            "enum": ["flashcard_qa", "flashcard_cloze", "contrast_card", "code_prediction"]
          },
          "bloom_level": {
            "type": "string",
            "enum": ["remember", "understand", "apply", "analyze", "evaluate", "create"]
          },
          "concept_slug": { "type": "string" },
          "prompt_markdown": { "type": "string" },
          "answer_markdown": { "type": "string" },
          "chunk_id": { "type": "string" },
          "verbatim_quote": { "type": "string" },
          "sibling_group_key": { "type": ["string", "null"] }
        }
      }
    },
    "skipped_reason": { "type": ["string", "null"] }
  }
}
"""#
}

// MARK: - 2. StaleCardPatchSchema (PRD FR-2.4)

public enum StaleChangeSeverity: String, Codable, Sendable, Hashable, CaseIterable {
    case minorWording = "minor_wording"
    case substantiveChange = "substantive_change"
    case obsoleteArchive = "obsolete_archive"
}

public struct StaleCardPatchSchema: StrictJSONSchemaContract {
    public static let schemaName = "stale_card_patch"
    public static let schemaVersion = "1.0"

    public let studyItemID: String
    public let changeSeverity: StaleChangeSeverity
    public let updatedPromptMarkdown: String
    public let updatedAnswerMarkdown: String
    public let supportingVerbatimQuote: String
    public let changeSummary: String
    public let recommendedSoftReset: Bool

    public enum CodingKeys: String, CodingKey {
        case studyItemID = "study_item_id"
        case changeSeverity = "change_severity"
        case updatedPromptMarkdown = "updated_prompt_markdown"
        case updatedAnswerMarkdown = "updated_answer_markdown"
        case supportingVerbatimQuote = "supporting_verbatim_quote"
        case changeSummary = "change_summary"
        case recommendedSoftReset = "recommended_soft_reset"
    }

    public init(
        studyItemID: String,
        changeSeverity: StaleChangeSeverity,
        updatedPromptMarkdown: String,
        updatedAnswerMarkdown: String,
        supportingVerbatimQuote: String,
        changeSummary: String,
        recommendedSoftReset: Bool
    ) {
        self.studyItemID = studyItemID
        self.changeSeverity = changeSeverity
        self.updatedPromptMarkdown = updatedPromptMarkdown
        self.updatedAnswerMarkdown = updatedAnswerMarkdown
        self.supportingVerbatimQuote = supportingVerbatimQuote
        self.changeSummary = changeSummary
        self.recommendedSoftReset = recommendedSoftReset
    }

    public static let jsonSchemaString: String = #"""
{
  "type": "object",
  "additionalProperties": false,
  "required": [
    "study_item_id",
    "change_severity",
    "updated_prompt_markdown",
    "updated_answer_markdown",
    "supporting_verbatim_quote",
    "change_summary",
    "recommended_soft_reset"
  ],
  "properties": {
    "study_item_id": { "type": "string" },
    "change_severity": {
      "type": "string",
      "enum": ["minor_wording", "substantive_change", "obsolete_archive"]
    },
    "updated_prompt_markdown": { "type": "string" },
    "updated_answer_markdown": { "type": "string" },
    "supporting_verbatim_quote": { "type": "string" },
    "change_summary": { "type": "string" },
    "recommended_soft_reset": { "type": "boolean" }
  }
}
"""#
}

// MARK: - 3. MicroExamSchema (PRD FR-4.4)

public struct MicroExamRubricCriterionDTO: Codable, Sendable, Hashable {
    public let criterionID: String
    public let description: String
    public let weight: Double

    public enum CodingKeys: String, CodingKey {
        case criterionID = "criterion_id"
        case description
        case weight
    }

    public init(criterionID: String, description: String, weight: Double) {
        self.criterionID = criterionID
        self.description = description
        self.weight = weight
    }
}

public struct MicroExamQuestionDTO: Codable, Sendable, Hashable {
    public let questionID: String
    public let questionType: String
    public let bloomLevel: BloomLevel
    public let conceptSlug: String
    public let promptMarkdown: String
    public let choices: [String]?
    public let correctChoiceIndex: Int?
    public let referenceAnswerMarkdown: String
    public let rubricCriteria: [MicroExamRubricCriterionDTO]
    public let chunkID: String
    public let verbatimQuote: String

    public enum CodingKeys: String, CodingKey {
        case questionID = "question_id"
        case questionType = "question_type"
        case bloomLevel = "bloom_level"
        case conceptSlug = "concept_slug"
        case promptMarkdown = "prompt_markdown"
        case choices
        case correctChoiceIndex = "correct_choice_index"
        case referenceAnswerMarkdown = "reference_answer_markdown"
        case rubricCriteria = "rubric_criteria"
        case chunkID = "chunk_id"
        case verbatimQuote = "verbatim_quote"
    }

    public init(
        questionID: String,
        questionType: String,
        bloomLevel: BloomLevel,
        conceptSlug: String,
        promptMarkdown: String,
        choices: [String]? = nil,
        correctChoiceIndex: Int? = nil,
        referenceAnswerMarkdown: String,
        rubricCriteria: [MicroExamRubricCriterionDTO],
        chunkID: String,
        verbatimQuote: String
    ) {
        self.questionID = questionID
        self.questionType = questionType
        self.bloomLevel = bloomLevel
        self.conceptSlug = conceptSlug
        self.promptMarkdown = promptMarkdown
        self.choices = choices
        self.correctChoiceIndex = correctChoiceIndex
        self.referenceAnswerMarkdown = referenceAnswerMarkdown
        self.rubricCriteria = rubricCriteria
        self.chunkID = chunkID
        self.verbatimQuote = verbatimQuote
    }
}

public struct MicroExamSchema: StrictJSONSchemaContract {
    public static let schemaName = "micro_exam"
    public static let schemaVersion = "1.0"

    public let examTitle: String
    public let questions: [MicroExamQuestionDTO]

    public enum CodingKeys: String, CodingKey {
        case examTitle = "exam_title"
        case questions
    }

    public init(examTitle: String, questions: [MicroExamQuestionDTO]) {
        self.examTitle = examTitle
        self.questions = questions
    }

    public static let jsonSchemaString: String = #"""
{
  "type": "object",
  "additionalProperties": false,
  "required": ["exam_title", "questions"],
  "properties": {
    "exam_title": { "type": "string" },
    "questions": {
      "type": "array",
      "maxItems": 10,
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "question_id",
          "question_type",
          "bloom_level",
          "concept_slug",
          "prompt_markdown",
          "choices",
          "correct_choice_index",
          "reference_answer_markdown",
          "rubric_criteria",
          "chunk_id",
          "verbatim_quote"
        ],
        "properties": {
          "question_id": { "type": "string" },
          "question_type": { "type": "string", "enum": ["mcq", "short_answer"] },
          "bloom_level": {
            "type": "string",
            "enum": ["remember", "understand", "apply", "analyze", "evaluate", "create"]
          },
          "concept_slug": { "type": "string" },
          "prompt_markdown": { "type": "string" },
          "choices": {
            "type": ["array", "null"],
            "items": { "type": "string" },
            "maxItems": 6
          },
          "correct_choice_index": { "type": ["integer", "null"] },
          "reference_answer_markdown": { "type": "string" },
          "rubric_criteria": {
            "type": "array",
            "maxItems": 6,
            "items": {
              "type": "object",
              "additionalProperties": false,
              "required": ["criterion_id", "description", "weight"],
              "properties": {
                "criterion_id": { "type": "string" },
                "description": { "type": "string" },
                "weight": { "type": "number" }
              }
            }
          },
          "chunk_id": { "type": "string" },
          "verbatim_quote": { "type": "string" }
        }
      }
    }
  }
}
"""#
}

// MARK: - 4. RubricGradeSchema (PRD FR-4.4)

public struct CriterionGradeResultDTO: Codable, Sendable, Hashable {
    public let criterionID: String
    public let verdict: String
    public let score: Double
    public let explanation: String
    public let citedChunkID: String

    public enum CodingKeys: String, CodingKey {
        case criterionID = "criterion_id"
        case verdict
        case score
        case explanation
        case citedChunkID = "cited_chunk_id"
    }

    public init(
        criterionID: String,
        verdict: String,
        score: Double,
        explanation: String,
        citedChunkID: String
    ) {
        self.criterionID = criterionID
        self.verdict = verdict
        self.score = score
        self.explanation = explanation
        self.citedChunkID = citedChunkID
    }
}

public struct QuestionRubricGradeDTO: Codable, Sendable, Hashable {
    public let questionID: String
    public let overallScore: Double
    public let misconceptionDiagnosis: String?
    public let criterionResults: [CriterionGradeResultDTO]
    public let suggestedRemedialPrompt: String?

    public enum CodingKeys: String, CodingKey {
        case questionID = "question_id"
        case overallScore = "overall_score"
        case misconceptionDiagnosis = "misconception_diagnosis"
        case criterionResults = "criterion_results"
        case suggestedRemedialPrompt = "suggested_remedial_prompt"
    }

    public init(
        questionID: String,
        overallScore: Double,
        misconceptionDiagnosis: String? = nil,
        criterionResults: [CriterionGradeResultDTO],
        suggestedRemedialPrompt: String? = nil
    ) {
        self.questionID = questionID
        self.overallScore = overallScore
        self.misconceptionDiagnosis = misconceptionDiagnosis
        self.criterionResults = criterionResults
        self.suggestedRemedialPrompt = suggestedRemedialPrompt
    }
}

public struct RubricGradeSchema: StrictJSONSchemaContract {
    public static let schemaName = "rubric_grade"
    public static let schemaVersion = "1.0"

    public let questionGrades: [QuestionRubricGradeDTO]

    public enum CodingKeys: String, CodingKey {
        case questionGrades = "question_grades"
    }

    public init(questionGrades: [QuestionRubricGradeDTO]) {
        self.questionGrades = questionGrades
    }

    public static let jsonSchemaString: String = #"""
{
  "type": "object",
  "additionalProperties": false,
  "required": ["question_grades"],
  "properties": {
    "question_grades": {
      "type": "array",
      "maxItems": 10,
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "question_id",
          "overall_score",
          "misconception_diagnosis",
          "criterion_results",
          "suggested_remedial_prompt"
        ],
        "properties": {
          "question_id": { "type": "string" },
          "overall_score": { "type": "number" },
          "misconception_diagnosis": { "type": ["string", "null"] },
          "criterion_results": {
            "type": "array",
            "maxItems": 8,
            "items": {
              "type": "object",
              "additionalProperties": false,
              "required": [
                "criterion_id",
                "verdict",
                "score",
                "explanation",
                "cited_chunk_id"
              ],
              "properties": {
                "criterion_id": { "type": "string" },
                "verdict": { "type": "string", "enum": ["pass", "partial", "fail"] },
                "score": { "type": "number" },
                "explanation": { "type": "string" },
                "cited_chunk_id": { "type": "string" }
              }
            }
          },
          "suggested_remedial_prompt": { "type": ["string", "null"] }
        }
      }
    }
  }
}
"""#
}

// MARK: - 5. GraphSuggestionBatchSchema (PRD FR-5.4)

public struct SuggestedConceptDTO: Codable, Sendable, Hashable {
    public let slug: String
    public let canonicalName: String
    public let aliases: [String]
    public let summary: String
    public let chunkID: String
    public let verbatimQuote: String

    public enum CodingKeys: String, CodingKey {
        case slug
        case canonicalName = "canonical_name"
        case aliases
        case summary
        case chunkID = "chunk_id"
        case verbatimQuote = "verbatim_quote"
    }

    public init(
        slug: String,
        canonicalName: String,
        aliases: [String] = [],
        summary: String,
        chunkID: String,
        verbatimQuote: String
    ) {
        self.slug = slug
        self.canonicalName = canonicalName
        self.aliases = aliases
        self.summary = summary
        self.chunkID = chunkID
        self.verbatimQuote = verbatimQuote
    }
}

public struct SuggestedGraphEdgeDTO: Codable, Sendable, Hashable {
    public let fromConceptSlug: String
    public let toConceptSlug: String
    public let edgeType: GraphEdgeType
    public let confidence: Double
    public let rationale: String
    public let chunkID: String
    public let verbatimQuote: String

    public enum CodingKeys: String, CodingKey {
        case fromConceptSlug = "from_concept_slug"
        case toConceptSlug = "to_concept_slug"
        case edgeType = "edge_type"
        case confidence
        case rationale
        case chunkID = "chunk_id"
        case verbatimQuote = "verbatim_quote"
    }

    public init(
        fromConceptSlug: String,
        toConceptSlug: String,
        edgeType: GraphEdgeType,
        confidence: Double,
        rationale: String,
        chunkID: String,
        verbatimQuote: String
    ) {
        self.fromConceptSlug = fromConceptSlug
        self.toConceptSlug = toConceptSlug
        self.edgeType = edgeType
        self.confidence = confidence
        self.rationale = rationale
        self.chunkID = chunkID
        self.verbatimQuote = verbatimQuote
    }
}

public struct GraphSuggestionBatchSchema: StrictJSONSchemaContract {
    public static let schemaName = "graph_suggestion_batch"
    public static let schemaVersion = "1.0"

    public let concepts: [SuggestedConceptDTO]
    public let edges: [SuggestedGraphEdgeDTO]

    public enum CodingKeys: String, CodingKey {
        case concepts
        case edges
    }

    public init(concepts: [SuggestedConceptDTO], edges: [SuggestedGraphEdgeDTO]) {
        self.concepts = concepts
        self.edges = edges
    }

    public static let jsonSchemaString: String = #"""
{
  "type": "object",
  "additionalProperties": false,
  "required": ["concepts", "edges"],
  "properties": {
    "concepts": {
      "type": "array",
      "maxItems": 20,
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "slug",
          "canonical_name",
          "aliases",
          "summary",
          "chunk_id",
          "verbatim_quote"
        ],
        "properties": {
          "slug": { "type": "string" },
          "canonical_name": { "type": "string" },
          "aliases": {
            "type": "array",
            "maxItems": 8,
            "items": { "type": "string" }
          },
          "summary": { "type": "string" },
          "chunk_id": { "type": "string" },
          "verbatim_quote": { "type": "string" }
        }
      }
    },
    "edges": {
      "type": "array",
      "maxItems": 30,
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "from_concept_slug",
          "to_concept_slug",
          "edge_type",
          "confidence",
          "rationale",
          "chunk_id",
          "verbatim_quote"
        ],
        "properties": {
          "from_concept_slug": { "type": "string" },
          "to_concept_slug": { "type": "string" },
          "edge_type": {
            "type": "string",
            "enum": [
              "prerequisite_of",
              "part_of",
              "implements",
              "contrasts_with",
              "cited_in",
              "links_to",
              "contradicts",
              "encompasses"
            ]
          },
          "confidence": { "type": "number" },
          "rationale": { "type": "string" },
          "chunk_id": { "type": "string" },
          "verbatim_quote": { "type": "string" }
        }
      }
    }
  }
}
"""#
}

// MARK: - Programmatic OpenAI-Strict Schema Compliance Validator

/// Verifies recursively that a JSON Schema conforms to the OpenAI-strict subset required by PRD Section 4.3.
public enum StrictJSONSchemaValidator: Sendable {
    /// Returns an empty list if compliant, or a list of concrete compliance violations.
    public static func validate(schemaData: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: schemaData) as? [String: Any] else {
            return ["Root schema is not a valid JSON object"]
        }
        var issues: [String] = []
        validateNode(root, path: "$", issues: &issues)
        return issues
    }

    public static func validate(schemaString: String) -> [String] {
        validate(schemaData: Data(schemaString.utf8))
    }

    public static func validate<S: StrictJSONSchemaContract>(_ type: S.Type) throws {
        let issues = validate(schemaData: S.jsonSchemaData)
        if !issues.isEmpty {
            throw DomainError.strictSchemaComplianceError(schemaName: S.schemaName, issues: issues)
        }
    }

    private static func validateNode(_ node: [String: Any], path: String, issues: inout [String]) {
        let isObjectType: Bool
        if let typeStr = node["type"] as? String {
            isObjectType = (typeStr == "object")
        } else if let typeArr = node["type"] as? [String] {
            isObjectType = typeArr.contains("object")
        } else {
            isObjectType = false
        }

        if isObjectType {
            if let additional = node["additionalProperties"] as? Bool {
                if additional != false {
                    issues.append("\(path): additionalProperties must be false")
                }
            } else {
                issues.append("\(path): missing boolean additionalProperties: false")
            }

            guard let properties = node["properties"] as? [String: Any] else {
                issues.append("\(path): object node missing properties dictionary")
                return
            }
            guard let required = node["required"] as? [String] else {
                issues.append("\(path): object node missing required array")
                return
            }

            let propKeys = Set(properties.keys)
            let reqKeys = Set(required)
            if propKeys != reqKeys {
                let missingInRequired = propKeys.subtracting(reqKeys).sorted()
                let extraInRequired = reqKeys.subtracting(propKeys).sorted()
                if !missingInRequired.isEmpty {
                    issues.append("\(path): properties missing from required: \(missingInRequired.joined(separator: ", "))")
                }
                if !extraInRequired.isEmpty {
                    issues.append("\(path): unknown keys in required: \(extraInRequired.joined(separator: ", "))")
                }
            }

            for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
                if let child = value as? [String: Any] {
                    validateNode(child, path: "\(path).\(key)", issues: &issues)
                } else {
                    issues.append("\(path).\(key): property schema is not a JSON object")
                }
            }
        }

        if let items = node["items"] as? [String: Any] {
            validateNode(items, path: "\(path)[]", issues: &issues)
        }
    }
}
