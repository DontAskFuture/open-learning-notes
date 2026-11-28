import CoreModels
import Foundation

/// Namespace for the `LLMBackends` module (implemented by `llm-eng`).
/// Owns hardened `CLIProcessRunner`, `ClaudeCodeAdapter`, `AntigravityAdapter`,
/// `DirectAPIAdapter`, warm worker pooling, and the Dual-Lane Concurrency Governor.
public enum LLMBackendsModule {
    public static let moduleName = "LLMBackends"
}
