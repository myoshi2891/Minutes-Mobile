import Foundation
import MinutesDomain
import Testing

@Suite("ID と検証（SEC-INP-01）")
struct MeetingIDTests {
    static let lowercase = "e621e1f8-c36c-495a-93fc-0c247a3e6e5f"

    static let invalid = [
        "../",
        "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
        "e621e1f8-c36c-495a-93fc-0c247a3e6e5",
        "",
    ]

    @Test("TST-SEC-06 UUID の形式でない文字列は拒否される（SEC-INP-01）", arguments: invalid)
    func rejectsInvalidText(text: String) {
        // Arrange は引数で与える
        // Act
        let meetingID = MeetingID(validating: text)
        // Assert
        #expect(meetingID == nil)
    }

    @Test("TST-SEC-06 小文字の UUID は受け付け、同じ表記に戻る（SEC-INP-01）")
    func acceptsLowercaseUUID() throws {
        // Arrange
        let text = Self.lowercase
        // Act
        let meetingID = try #require(MeetingID(validating: text))
        // Assert
        #expect(meetingID.description == text)
    }

    @Test("TST-RCV-04 不正な会議 ID を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）", arguments: invalid)
    func rejectsInvalidPersistedText(text: String) throws {
        // Arrange
        let data = try JSONEncoder().encode([text])
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: .meetingID)) {
            try JSONDecoder().decode([MeetingID].self, from: data)
        }
    }

    @Test(
        "TST-RCV-04 文字列でない会議 ID（数値・null・真偽値・オブジェクト）を含む永続データは PersistedDataError になる（SEC-INP-03）",
        arguments: ["[123]", "[null]", "[true]", "[{}]"],
    )
    func rejectsNonStringPersistedValue(json: String) {
        // Arrange
        let data = Data(json.utf8)
        // Act と Assert
        #expect(throws: PersistedDataError.invalidValue(field: .meetingID)) {
            try JSONDecoder().decode([MeetingID].self, from: data)
        }
    }

    @Test("SEC-INP-03 会議 ID は小文字の文字列で符号化され、復号すると同じ値に戻る")
    func roundTrip() throws {
        // Arrange
        let uuid = try #require(UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"))
        let meetingID = MeetingID(uuid)
        // Act
        let data = try JSONEncoder().encode([meetingID])
        let decoded = try JSONDecoder().decode([MeetingID].self, from: data)
        // Assert
        #expect(String(bytes: data, encoding: .utf8) == "[\"\(Self.lowercase)\"]")
        #expect(decoded == [meetingID])
    }
}
