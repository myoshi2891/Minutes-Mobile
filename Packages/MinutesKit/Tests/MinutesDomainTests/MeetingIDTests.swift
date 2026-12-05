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
}
