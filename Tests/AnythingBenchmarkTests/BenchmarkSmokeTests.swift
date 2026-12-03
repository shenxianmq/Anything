import AnythingCore
import Testing

@Suite("Benchmark Target Smoke Tests")
struct BenchmarkSmokeTests {
    @Test("Benchmark target links AnythingCore cleanly")
    func coreModelsLinkInBenchmarkTarget() {
        let config = SearchConfig.default
        #expect(config.indexedFolders.isEmpty)
        #expect(!config.showHiddenFiles)
    }
}
