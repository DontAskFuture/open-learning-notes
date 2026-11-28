import CoreEngine
import CoreModels
import SwiftUI

/// Native macOS 15 SwiftUI entry point scaffold for `open-learning-notes`.
@main
struct OpenLearningNotesApp: App {
    var body: some Scene {
        WindowGroup("open-learning-notes") {
            VStack(spacing: 12) {
                Text("open-learning-notes")
                    .font(.title2.bold())
                Text("Native macOS 15 Swift 6 Scaffold • API \(CoreEngineModule.apiVersion)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 480, minHeight: 320)
            .padding()
        }
    }
}
