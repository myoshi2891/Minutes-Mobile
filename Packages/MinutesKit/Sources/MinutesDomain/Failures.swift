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
    case stopReason = "stop_reason"
    case finalizationMode = "finalization_mode"
    case title
    case sampleRange = "sample_range"
    case gap
    case route
}

extension PersistedField {
    /// 永続データの文字列 1 つを、閉じた列挙型の値として読む。未知の文字列も、文字列でない値（数値・null など）も、
    /// この項目の invalidValue にする（SEC-INP-03、TST-RCV-04）。DecodingError だけを写さない: do の中は単一の値の復号だけ
    /// なので、どの失敗もこの項目の値が読めないことを示す（ChunkSequence と同じ）
    func decodeValue<Value: RawRepresentable>(
        from decoder: any Decoder,
    ) throws(PersistedDataError) -> Value where Value.RawValue == String {
        let text: String
        do {
            text = try decoder.singleValueContainer().decode(String.self)
        } catch {
            throw .invalidValue(field: self)
        }
        guard let value = Value(rawValue: text) else {
            throw .invalidValue(field: self)
        }
        return value
    }
}
