import CoreEngine
import Testing

@Suite("CoreEngine Module Scaffold")
struct CoreEnginePlaceholderTests {
    @Test("Headless CoreEngine module links cleanly without UI dependencies")
    func moduleLinks() {
        #expect(CoreEngineModule.moduleName == "CoreEngine")
        #expect(CoreEngineModule.apiVersion == "v1")
    }
}
