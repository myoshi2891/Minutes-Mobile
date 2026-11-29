# MinutesMobile 詳細設計書 ── 保存・確定・復旧（SQLite のラッパーのコード片）

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-11-29（[storage.md](storage.md) §4.2 から移した） |
| 満たす要件 ID | SEC-INP-03、SEC-LOG-04 |
| 位置づけ | [storage.md](storage.md) の分冊。本文が 2,000 行の上限（[../README.md](../README.md) §3）を超えないよう、SQLite のラッパーのコード片だけを置く。設計の説明（決めたこと・結果コードの写像）・セキュリティ・テスト観点・申し送りの解決は本冊にある |

**コード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（[storage.md](storage.md) §12.3）。本書へ移したときに中身は変えていない。2026-11-29 に、開くときの PRAGMA を `synchronous = FULL`・`fullfsync = ON` に変えた（storage.md §3.4。この変更はビルドしていない）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. SQLite のラッパー（`SQLiteConnection`）

満たす要件: SEC-INP-03、SEC-LOG-04 ／ 決定: BD-STO-01

説明は [storage.md](storage.md) §4.2。

```swift
/// SQLite の薄いラッパー（BD-STO-01）。**MeetingStore（actor）の中だけで持ち、外へ渡さない**（Sendable ではない）。
/// SQL は StaticString でしか受け取らない。実行時の文字列から SQL を組み立てられず、値は束縛でしか渡せない
public final class SQLiteConnection {
    private let handle: OpaquePointer

    /// 開いて、WAL・外部キー・同期 FULL と fullfsync・secure_delete を設定する。保護クラスは「最初のロック解除まで」。
    /// 同期 FULL と fullfsync は、コミットを媒体まで書き出してから戻す（meeting.json を公開する前に取引を確定させる。storage.md §3.4）
    public init(path: String) throws(StorageFailure) {
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_EXRESCODE
            | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        let code = sqlite3_open_v2(path, &opened, flags, nil)
        guard code == SQLITE_OK, let opened else {
            sqlite3_close_v2(opened)
            throw Self.failure(code, .query)
        }
        handle = opened
        for pragma: StaticString in [
            "PRAGMA journal_mode = WAL", "PRAGMA foreign_keys = ON",
            "PRAGMA synchronous = FULL", "PRAGMA fullfsync = ON", "PRAGMA secure_delete = ON",
        ] {
            _ = try query(pragma)
        }
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// 結果を返さない文（INSERT・UPDATE・DELETE・DDL）。戻り値は変更した行数
    @discardableResult
    public func execute(
        _ sql: StaticString, _ values: [SQLValue] = [], stage: StorageStage = .query,
    ) throws(StorageFailure) -> Int {
        _ = try query(sql, values, stage: stage)
        return Int(sqlite3_changes(handle))
    }

    /// 行を返す文。列は左から順に SQLValue にする
    public func query(
        _ sql: StaticString, _ values: [SQLValue] = [], stage: StorageStage = .query,
    ) throws(StorageFailure) -> [[SQLValue]] {
        var prepared: OpaquePointer?
        let code = sql.withUTF8Buffer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { text in
                sqlite3_prepare_v2(handle, text.baseAddress, Int32(text.count), &prepared, nil)
            }
        }
        guard code == SQLITE_OK, let statement = prepared else {
            sqlite3_finalize(prepared)
            throw Self.failure(code, stage)
        }
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement, stage)
        var rows: [[SQLValue]] = []
        while true {
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW else {
                guard step == SQLITE_DONE else { throw Self.failure(step, stage) }
                return rows
            }
            rows.append((0 ..< sqlite3_column_count(statement)).map { Self.column(statement, $0) })
        }
    }

    /// 1 つの取引にまとめる。body が失敗したら取り消して、その失敗をそのまま返す
    public func transaction<Value>(_ body: () throws(StorageFailure) -> Value) throws(StorageFailure) -> Value {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            // SQLite が自動で取り消していなければ取り消す。取り消しの結果ではなく、元の失敗を返す
            if sqlite3_get_autocommit(handle) == 0 {
                _ = sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            }
            throw error
        }
    }
```

```swift
    /// SQLite の結果コードを分類する。説明文（sqlite3_errmsg）は値を含みうるので読まない
    static func failure(_ code: Int32, _ stage: StorageStage) -> StorageFailure {
        let kind: StorageFailureKind = switch code & 0xFF {
        case SQLITE_CONSTRAINT: .constraintViolation
        case SQLITE_BUSY, SQLITE_LOCKED: .databaseBusy
        case SQLITE_CORRUPT, SQLITE_NOTADB: .databaseCorrupt
        case SQLITE_FULL: .diskFull
        case SQLITE_PERM, SQLITE_AUTH, SQLITE_READONLY: .permissionDenied
        default: .ioError
        }
        return StorageFailure(kind: kind, stage: stage, osCode: code)
    }
}
```
