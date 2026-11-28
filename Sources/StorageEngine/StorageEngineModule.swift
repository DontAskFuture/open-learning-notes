import CoreModels
import Foundation

/// Namespace for the `StorageEngine` module (implemented by `storage-eng`).
/// Owns canonical `state/knowledge.sqlite`, disposable `.cache/search-index.sqlite`
/// (`SQLite3` WAL + `FTS5` + `Accelerate`/`vDSP` SIMD RRF), local embeddings, and Markdown vault sync.
public enum StorageEngineModule {
    public static let moduleName = "StorageEngine"
}
