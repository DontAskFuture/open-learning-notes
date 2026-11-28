import CoreModels
import Foundation

/// Namespace for the `IngestionEngine` module (implemented by `ingest-eng`).
/// Owns the 5-tier extraction waterfall (Tiers 0-2 & 4 in v0.1), conditional HTTP Ping
/// watcher with per-heading SHA-256 diffing, and bounded `robots.txt`/SimHash crawling.
public enum IngestionEngineModule {
    public static let moduleName = "IngestionEngine"
}
