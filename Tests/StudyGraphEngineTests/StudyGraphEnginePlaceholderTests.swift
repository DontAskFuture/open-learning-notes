import StudyGraphEngine
import Testing

@Suite("StudyGraphEngine Module Scaffold")
struct StudyGraphEnginePlaceholderTests {
    @Test("Module links cleanly")
    func moduleLinks() {
        #expect(StudyGraphEngineModule.moduleName == "StudyGraphEngine")
    }
}
