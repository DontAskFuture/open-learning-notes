import StorageEngine
import Testing

@Suite("StorageEngine Module Scaffold")
struct StorageEnginePlaceholderTests {
    @Test("Module links cleanly")
    func moduleLinks() {
        #expect(StorageEngineModule.moduleName == "StorageEngine")
    }
}
