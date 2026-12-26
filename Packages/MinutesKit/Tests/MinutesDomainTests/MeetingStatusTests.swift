import Foundation
import MinutesDomain
import Testing

@Suite("会議の状態・停止理由・確定方式の表記（SEC-INP-03）")
struct MeetingStatusTests {
    /// 復号する列挙型と、失敗したときに示す項目
    enum Target: CaseIterable, Sendable {
        case status
        case stopReason
        case finalizationMode

        var field: PersistedField {
            switch self {
            case .status: .status
            case .stopReason: .stopReason
            case .finalizationMode: .finalizationMode
            }
        }

        func decode(_ data: Data) throws {
            switch self {
            case .status: _ = try JSONDecoder().decode([MeetingStatus].self, from: data)
            case .stopReason: _ = try JSONDecoder().decode([StopReason].self, from: data)
            case .finalizationMode: _ = try JSONDecoder().decode([FinalizationMode].self, from: data)
            }
        }
    }

    @Test("FR-FIN-03 会議の状態は決めた 6 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03）")
    func statusNotation() throws {
        // Arrange
        let statuses = MeetingStatus.allCases
        // Act
        let data = try JSONEncoder().encode(statuses)
        let texts = try JSONDecoder().decode([String].self, from: data)
        let decoded = try JSONDecoder().decode([MeetingStatus].self, from: data)
        // Assert
        #expect(texts == ["recording", "stop_requested", "finalizing", "finalized", "transcribing", "transcribed"])
        #expect(decoded == statuses)
    }

    @Test("FR-INT-05 停止理由は決めた 6 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03）")
    func stopReasonNotation() throws {
        // Arrange
        let reasons = StopReason.allCases
        // Act
        let data = try JSONEncoder().encode(reasons)
        let texts = try JSONDecoder().decode([String].self, from: data)
        let decoded = try JSONDecoder().decode([StopReason].self, from: data)
        // Assert
        #expect(
            texts == ["manual", "interruption_unresumed", "no_input", "disk_full", "write_failed", "terminated"],
        )
        #expect(decoded == reasons)
    }

    @Test("FR-FIN-02 確定方式は決めた 2 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03）")
    func finalizationModeNotation() throws {
        // Arrange
        let modes = FinalizationMode.allCases
        // Act
        let data = try JSONEncoder().encode(modes)
        let texts = try JSONDecoder().decode([String].self, from: data)
        let decoded = try JSONDecoder().decode([FinalizationMode].self, from: data)
        // Assert
        #expect(texts == ["barrier", "acknowledged_loss"])
        #expect(decoded == modes)
    }

    @Test(
        "TST-RCV-04 未知の状態・停止理由・確定方式を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）",
        arguments: Target.allCases, ["summarizing", "completed", "Recording", "stopRequested", ""],
    )
    func rejectsUnknownText(target: Target, text: String) throws {
        // Arrange
        let data = try JSONEncoder().encode([text])
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: target.field)) {
            try target.decode(data)
        }
    }

    @Test(
        "TST-RCV-04 文字列でない状態・停止理由・確定方式（数値・null・真偽値・オブジェクト）を含む永続データも PersistedDataError になる（SEC-INP-03）",
        arguments: Target.allCases, ["[123]", "[null]", "[true]", "[{}]"],
    )
    func rejectsNonStringValue(target: Target, json: String) {
        // Arrange
        let data = Data(json.utf8)
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: target.field)) {
            try target.decode(data)
        }
    }
}
