import MinutesDomain
import Testing

@Suite("共通の型（TST-GEN-05）")
struct GenerationTests {
    @Test("TST-GEN-05 世代を進めると前の世代と一致しない（NFR-MNT-02・NFR-REL-03）")
    func differsFromEarlierGenerations() {
        // Arrange
        var generation = Generation()
        let initial = generation
        // Act
        _ = generation.advance()
        let first = generation
        _ = generation.advance()
        // Assert
        #expect(first != initial)
        #expect(generation != first)
        #expect(generation != initial)
    }

    @Test("TST-GEN-05 進めた世代は返り値と保持している値の両方に出る（NFR-MNT-02・NFR-REL-03）")
    func returnsTheHeldGeneration() {
        // Arrange
        var generation = Generation()
        // Act
        let returned = generation.advance()
        // Assert
        #expect(returned == generation)
    }
}
