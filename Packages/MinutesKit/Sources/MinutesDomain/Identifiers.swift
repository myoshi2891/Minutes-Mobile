import Foundation

/// 会議 ID。UUID の形式（小文字・ハイフンつき 36 文字）だけを受け付ける（SEC-INP-01、BD-STO-06）
public struct MeetingID: Hashable, Sendable, CustomStringConvertible {
    public let uuid: UUID

    /// 永続データ・パスの部品から読むときの入口。形式が合わなければ nil（SEC-INP-03）
    public init?(validating text: String) {
        guard text.utf8.count == 36, let uuid = UUID(uuidString: text), uuid.uuidString.lowercased() == text else {
            return nil
        }
        self.uuid = uuid
    }

    /// パスと永続データに使う表記（小文字）
    public var description: String {
        uuid.uuidString.lowercased()
    }
}
