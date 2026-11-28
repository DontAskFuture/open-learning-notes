import IngestionEngine
import Testing

@Suite("IngestionEngine Module Scaffold")
struct IngestionEnginePlaceholderTests {
    @Test("Module links cleanly")
    func moduleLinks() {
        #expect(IngestionEngineModule.moduleName == "IngestionEngine")
    }
}
