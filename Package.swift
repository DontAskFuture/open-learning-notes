// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "open-learning-notes",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "CoreModels", targets: ["CoreModels"]),
        .library(name: "StorageEngine", targets: ["StorageEngine"]),
        .library(name: "LLMBackends", targets: ["LLMBackends"]),
        .library(name: "IngestionEngine", targets: ["IngestionEngine"]),
        .library(name: "StudyGraphEngine", targets: ["StudyGraphEngine"]),
        .library(name: "CoreEngine", targets: ["CoreEngine"]),
        .executable(name: "OpenLearningNotesApp", targets: ["OpenLearningNotesApp"])
    ],
    dependencies: [
        // Intentionally zero external SPM dependencies for deterministic, offline-safe,
        // sub-3-second Swift 6 CLT builds on Apple Silicon macOS 15+.
        // Uses native macOS 15 system frameworks:
        // - SQLite3 (WAL + ENABLE_FTS5 built into macOS 15 libsqlite3)
        // - Accelerate / vDSP (ARM64 NEON/AMX SIMD vector search)
        // - Pure Swift 6 FSRS-6 DSR math & W3C fuzzy re-anchoring
        // - CryptoKit, CoreML, NaturalLanguage, PDFKit, Vision, JavaScriptCore, SwiftUI, AppKit
    ],
    targets: [
        // MARK: - Shared Domain Models, Schemas, Contracts & /api/v1 DTOs (Zero UI/SQLite Deps)
        .target(
            name: "CoreModels",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // MARK: - Wave 2 Parallel Engine Modules
        .target(
            name: "StorageEngine",
            dependencies: ["CoreModels"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Accelerate")
            ]
        ),
        .target(
            name: "LLMBackends",
            dependencies: ["CoreModels"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "IngestionEngine",
            dependencies: ["CoreModels"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Vision"),
                .linkedFramework("JavaScriptCore")
            ]
        ),
        .target(
            name: "StudyGraphEngine",
            dependencies: ["CoreModels"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Accelerate")
            ]
        ),

        // MARK: - Headless CoreEngine Facade (Zero SwiftUI / AppKit Imports per FR-6.1)
        .target(
            name: "CoreEngine",
            dependencies: [
                "CoreModels",
                "StorageEngine",
                "LLMBackends",
                "IngestionEngine",
                "StudyGraphEngine"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),

        // MARK: - Native macOS 15 App Shell (SwiftUI + AppKit TextKit 2 + PDFView + Canvas)
        .executableTarget(
            name: "OpenLearningNotesApp",
            dependencies: [
                "CoreModels",
                "CoreEngine",
                "StorageEngine",
                "LLMBackends",
                "IngestionEngine",
                "StudyGraphEngine"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation")
            ]
        ),

        // MARK: - Swift Testing Targets (CLT-Native `import Testing`, Zero XCTest Dependency)
        .testTarget(
            name: "CoreModelsTests",
            dependencies: ["CoreModels"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Accelerate")
            ]
        ),
        .testTarget(
            name: "StorageEngineTests",
            dependencies: ["CoreModels", "StorageEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Accelerate")
            ]
        ),
        .testTarget(
            name: "LLMBackendsTests",
            dependencies: ["CoreModels", "LLMBackends"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "IngestionEngineTests",
            dependencies: ["CoreModels", "IngestionEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "StudyGraphEngineTests",
            dependencies: ["CoreModels", "StudyGraphEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "CoreEngineTests",
            dependencies: [
                "CoreModels",
                "CoreEngine",
                "StorageEngine",
                "LLMBackends",
                "IngestionEngine",
                "StudyGraphEngine"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
