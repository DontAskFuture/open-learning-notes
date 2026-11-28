import CoreModels
import Foundation
import IngestionEngine
import LLMBackends
import StorageEngine
import StudyGraphEngine

/// Namespace for the headless `CoreEngine` module (zero `SwiftUI`/`AppKit` imports per FR-6.1).
/// Orchestrates storage, ingestion, LLM reasoning, and study/graph engines behind `CoreEngineAPIProtocol`.
public enum CoreEngineModule {
    public static let moduleName = "CoreEngine"
    public static let apiVersion = APIVersion.v1
}
