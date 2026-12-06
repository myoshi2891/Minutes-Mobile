/// 永続データの検証の失敗。値そのものは持たない（SEC-LOG-04、§8）
public enum PersistedDataError: Error, Equatable, Sendable {
    case unsupportedFormatVersion(found: Int)
    case invalidValue(field: PersistedField)
    case missingField(PersistedField)
    case malformed
}

/// 検証に通らなかった項目（閉じた列挙型）。rawValue はログの値の表記（§9）。値そのもの（タイトルや日時）は持たない
public enum PersistedField: String, Sendable, CaseIterable {
    case meetingID = "meeting_id"
    case sequenceNo = "sequence_no"
    case status
    case title
    case sampleRange = "sample_range"
    case gap
    case route
}
