import Foundation

/// 会議 ID。UUID の形式（小文字・ハイフンつき 36 文字）だけを受け付ける（SEC-INP-01、BD-STO-06）
public struct MeetingID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let uuid: UUID

    public init(_ uuid: UUID) {
        self.uuid = uuid
    }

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

    /// 文字列でない値（数値・null など）で単一の値の復号が失敗した場合も、形式の検証に通らない値と同じ失敗にする（SEC-INP-03）
    public init(from decoder: any Decoder) throws {
        let text: String
        do {
            text = try decoder.singleValueContainer().decode(String.self)
        } catch {
            throw PersistedDataError.invalidValue(field: .meetingID)
        }
        guard let value = MeetingID(validating: text) else {
            throw PersistedDataError.invalidValue(field: .meetingID)
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Chunk の連番。0〜999,999（ファイル名は 6 桁。storage.md §2）
public struct ChunkSequence: Hashable, Comparable, Sendable, Codable {
    public static let range = 0 ... 999_999
    public let value: Int

    public init?(_ value: Int) {
        guard Self.range.contains(value) else { return nil }
        self.value = value
    }

    /// 永続データは整数 1 つで表す。init(_:) と同じ範囲で検証し、範囲外の値から作らない（fileStem に届かせない）。
    /// 整数でない値（文字列・null・小数・Int に収まらない数）で単一の値の復号が失敗した場合も、範囲外の値と同じ失敗にする
    /// （SEC-INP-03）。DecodingError だけを写さない: JSONDecoder は、Int に収まらない数（7.5・1e100）では DecodingError でない
    /// エラーを投げる（2026-12-12 に Mac で確かめた）。do の中は単一の値の復号だけなので、どの失敗もこの項目の値が読めないことを示す
    public init(from decoder: any Decoder) throws {
        let number: Int
        do {
            number = try decoder.singleValueContainer().decode(Int.self)
        } catch {
            throw PersistedDataError.invalidValue(field: .sequenceNo)
        }
        guard let value = ChunkSequence(number) else {
            throw PersistedDataError.invalidValue(field: .sequenceNo)
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public static func < (lhs: ChunkSequence, rhs: ChunkSequence) -> Bool {
        lhs.value < rhs.value
    }

    /// ファイル名の部品（例: "000007"）
    public var fileStem: String {
        let digits = String(value)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }
}

/// 非同期の応答を要求と対応付ける世代番号（TST-GEN-05）。進めるたびに古い応答は捨てられる
public struct Generation: Hashable, Sendable {
    public private(set) var value: UInt64

    public init() {
        value = 0
    }

    public mutating func advance() -> Generation {
        value += 1
        return self
    }
}
