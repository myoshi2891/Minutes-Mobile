import Foundation
import MinutesDomain
import Testing

@Suite("ID と検証 ── 連番（SEC-INP-01）")
struct ChunkSequenceTests {
    @Test("TST-SEC-06 範囲外の連番（−1・1,000,000）は拒否される（SEC-INP-01）", arguments: [-1, 1_000_000])
    func rejectsOutOfRange(value: Int) {
        // Arrange は引数で与える
        // Act
        let sequence = ChunkSequence(value)
        // Assert
        #expect(sequence == nil)
    }

    @Test("TST-SEC-06 境界の 0 と 999,999 は受け付ける（SEC-INP-01）", arguments: [0, 999_999])
    func acceptsBoundary(value: Int) throws {
        // Arrange は引数で与える
        // Act
        let sequence = try #require(ChunkSequence(value))
        // Assert
        #expect(sequence.value == value)
    }

    @Test(
        "TST-SEC-06 ファイル名の部品は 6 桁のゼロ埋めになる（SEC-INP-01）",
        arguments: [(0, "000000"), (7, "000007"), (999_999, "999999")],
    )
    func fileStem(value: Int, expected: String) throws {
        // Arrange
        let sequence = try #require(ChunkSequence(value))
        // Act
        let stem = sequence.fileStem
        // Assert
        #expect(stem == expected)
    }

    @Test("FR-REC-03 連番は文字列の順ではなく数値の大小で並ぶ")
    func ordersNumerically() throws {
        // Arrange
        let sequences = try [10, 2, 7].map { try #require(ChunkSequence($0)) }
        // Act
        let sorted = sequences.sorted()
        // Assert
        #expect(sorted.map(\.value) == [2, 7, 10])
    }

    @Test("TST-RCV-04 範囲外の連番を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）", arguments: [-1, 1_000_000])
    func rejectsOutOfRangePersistedValue(value: Int) throws {
        // Arrange
        let data = try JSONEncoder().encode([value])
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: .sequenceNo)) {
            try JSONDecoder().decode([ChunkSequence].self, from: data)
        }
    }

    @Test(
        "TST-RCV-04 整数でない連番（文字列・null・小数・Int に収まらない数）を含む永続データは PersistedDataError になる（SEC-INP-03）",
        arguments: ["[\"7\"]", "[null]", "[7.5]", "[1e100]"],
    )
    func rejectsNonIntegerPersistedValue(json: String) {
        // Arrange
        let data = Data(json.utf8)
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: .sequenceNo)) {
            try JSONDecoder().decode([ChunkSequence].self, from: data)
        }
    }

    @Test("SEC-INP-03 連番は整数で符号化され、復号すると同じ値に戻る")
    func roundTrip() throws {
        // Arrange
        let sequence = try #require(ChunkSequence(7))
        // Act
        let data = try JSONEncoder().encode([sequence])
        let decoded = try JSONDecoder().decode([ChunkSequence].self, from: data)
        // Assert
        #expect(String(bytes: data, encoding: .utf8) == "[7]")
        #expect(decoded == [sequence])
    }
}
