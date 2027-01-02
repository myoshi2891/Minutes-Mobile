# MinutesMobile 詳細設計書 ── 保存・確定・復旧（SQLite のラッパーと表のコード片）

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-11-29（[storage.md](storage.md) §4.2 から移した） |
| 満たす要件 ID | SEC-INP-03、SEC-LOG-04、NFR-MNT-05、INV-10、FR-SAV-03、INV-05 |
| 位置づけ | [storage.md](storage.md) の分冊。本文が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう、SQLite のラッパー（§1）と移行 1 の表（§2。2026-11-29 に storage.md §3.3 から移した）と Chunk の登録の取引（§3。2026-12-12 に storage.md §4.4 から移した）と接続と移行（§4。2026-12-13 に storage.md §3.4 から移した）のコード片だけを置く。設計の説明（決めたこと・結果コードの写像）・セキュリティ・テスト観点・申し送りの解決は本冊にある |

**コード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（[storage.md](storage.md) §12.3）。本書へ移したときに中身は変えていない（§3・§4 も同じ。§3 のうちビルドしていない部分は storage.md §15 の表にある）。2026-11-29 に、開くときの PRAGMA を `synchronous = FULL`・`fullfsync = ON` に変えた（storage.md §3.4。この変更はビルドしていない）。2026-12-22 に、§2 の `loss_entries` に `unsaved_range_start`・`unsaved_range_count`（未保存の記録の元の範囲。storage.md §6.2）を足した（ビルドしていない。storage.md §15 の表）。2026-12-25 に、§2 の `unsaved_chunks` に `original_end_unconfirmed`（元の範囲の終わりが確かめられていない印。storage.md §3.1・§9）を足した（同じくビルドしていない）。2026-12-27 に、§2 の `unsaved_chunks` に `original_range_conflicted`、`loss_entries` に `unsaved_range_conflicted`（元の範囲が、食い違う DB と `meeting.json` の記録の両方を含む範囲である印。storage.md §3.1・§6.2・§9）を足した（同じくビルドしていない）。2027-01-01 に、§2 の `loss_entries` に `original_end_unconfirmed`（未保存の記録の同名の印の写し。storage.md §6.2）を足した（同じくビルドしていない）。2027-01-02 に、§2 の `loss_entries` に `confirmed_gap_start`・`confirmed_gap_count`（直後の連番の開始までの、確かな欠落の区間。storage.md §6.2）を足した（同じくビルドしていない）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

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

---

## 2. 移行 1 の表（`Schema.initial`）

満たす要件: NFR-MNT-05、SEC-INP-03、INV-10 ／ 決定: BD-STO-01・02

説明（決めたこと・表ごとの補足）は [storage.md](storage.md) §3.3。2026-11-29 に本冊から移した。移したときに、例外確定の意図の列（`meetings.finalization_attempt_id`・`finalization_document_pending`）と表 `discarded_unsaved_chunks` を足し、`meetings.discarded_unsaved_count` を除いた（storage.md §6.3。この変更はビルドしていない）。2026-11-30 に `recording_gaps.end_is_arrival_bound` を足した（[recording.md](recording.md) §4.1 の「取り込みの時刻」の④。この変更もビルドしていない）。2026-12-05 に `recording_gaps.rebuild_generation` を足した（[recording.md](recording.md) §5.4 の「再構築の途中の割り込み」。起動時の復旧が関連付けを待つ空白区間を探す。この変更もビルドしていない）。2026-12-12 に `recording_gaps.interruption_reason`・`interruption_event_at` を足した（再構築の空白区間に関連付けた割り込みの理由と事象時刻。記録を除いた後も残す。DB を作り直すときは `meeting.json` の `gaps` から戻す。この変更もビルドしていない）。

```swift
    /// 移行 1（MVP の表）。日時は UTC の経過ミリ秒。列挙型の値は Swift の側で検証する
    private static let initial: [StaticString] = [
        """
        CREATE TABLE meetings (
            meeting_id TEXT PRIMARY KEY CHECK (length(meeting_id) = 36),
            title TEXT NOT NULL CHECK (length(title) <= 100),
            status TEXT NOT NULL,
            consent_confirmed_at INTEGER NOT NULL,
            started_at INTEGER NOT NULL,
            total_samples INTEGER NOT NULL DEFAULT 0 CHECK (total_samples >= 0),
            stop_reason TEXT,
            stop_detected_at INTEGER,
            finalization_mode TEXT,
            finalized_at INTEGER,
            loss_acknowledged_at INTEGER,
            finalization_attempt_id TEXT CHECK (finalization_attempt_id IS NULL OR length(finalization_attempt_id) = 36),
            -- 例外確定の取引の後、meeting.json の置き換え（意図を除く）が済んでいない印（§6.3 の (b)・(c)）
            finalization_document_pending INTEGER NOT NULL DEFAULT 0 CHECK (finalization_document_pending IN (0, 1)),
            protection_state TEXT NOT NULL DEFAULT 'open',
            current_version INTEGER CHECK (current_version BETWEEN 1 AND 9999),
            current_run INTEGER CHECK (current_run BETWEEN 1 AND 9999),
            waiting_reason TEXT,
            deletion_requested_at INTEGER,
            updated_at INTEGER NOT NULL
        ) STRICT
        """,
        // 録音中の会議は 1 件だけ（FR-REC-07）
        "CREATE UNIQUE INDEX meetings_single_recording ON meetings (status) WHERE status = 'recording'",
        "CREATE INDEX meetings_by_start ON meetings (started_at)",
        """
        CREATE TABLE audio_chunks (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN 0 AND 999999),
            start_sample INTEGER CHECK (start_sample IS NULL OR start_sample >= 0),
            sample_count INTEGER NOT NULL CHECK (sample_count BETWEEN 0 AND 480000),
            byte_count INTEGER NOT NULL CHECK (byte_count >= 0),
            sha256 TEXT CHECK (sha256 IS NULL OR length(sha256) = 64),
            vad_permille INTEGER CHECK (vad_permille BETWEEN 0 AND 1000),
            has_voice INTEGER CHECK (has_voice IN (0, 1)),
            file_state TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (meeting_id, sequence_no)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE chunk_conflicts (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN 0 AND 999999),
            kind TEXT NOT NULL,
            incoming_sha256 TEXT NOT NULL CHECK (length(incoming_sha256) = 64),
            existing_sha256 TEXT CHECK (existing_sha256 IS NULL OR length(existing_sha256) = 64),
            incoming_start_sample INTEGER CHECK (incoming_start_sample IS NULL OR incoming_start_sample >= 0),
            detected_at INTEGER NOT NULL,
            PRIMARY KEY (meeting_id, sequence_no, kind, incoming_sha256)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE unsaved_chunks (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN 0 AND 999999),
            original_start INTEGER NOT NULL CHECK (original_start >= 0),
            original_count INTEGER NOT NULL CHECK (original_count >= 0),
            -- 元の範囲の終わりが確かめられていない印（起動時の救済が .part に残っていた分から作った記録。§4.4 の③・§9）
            original_end_unconfirmed INTEGER NOT NULL DEFAULT 0 CHECK (original_end_unconfirmed IN (0, 1)),
            -- 元の範囲が、食い違う DB と meeting.json の記録の両方を含む範囲である印（storage.md §9 の手順 1）
            original_range_conflicted INTEGER NOT NULL DEFAULT 0 CHECK (original_range_conflicted IN (0, 1)),
            salvaged_count INTEGER CHECK (salvaged_count >= 0),
            held_since INTEGER NOT NULL,
            cause TEXT NOT NULL,
            attempt_no INTEGER NOT NULL CHECK (attempt_no >= 0),
            PRIMARY KEY (meeting_id, sequence_no)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE recording_gaps (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            gap_no INTEGER NOT NULL CHECK (gap_no >= 0),
            position_sample INTEGER NOT NULL CHECK (position_sample >= 0),
            duration_ms INTEGER CHECK (duration_ms >= 0),
            reason TEXT NOT NULL,
            started_at INTEGER NOT NULL,
            ended_at INTEGER,
            resumed INTEGER CHECK (resumed IN (0, 1)),
            interruption_id TEXT CHECK (interruption_id IS NULL OR length(interruption_id) = 36),
            interruption_reason TEXT,
            interruption_event_at INTEGER,
            end_is_arrival_bound INTEGER CHECK (end_is_arrival_bound IN (0, 1)),
            rebuild_generation INTEGER CHECK (rebuild_generation IS NULL OR rebuild_generation >= 0),
            PRIMARY KEY (meeting_id, gap_no)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE route_events (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            event_no INTEGER NOT NULL CHECK (event_no >= 0),
            sample_position INTEGER NOT NULL CHECK (sample_position >= 0),
            kind TEXT NOT NULL,
            sample_rate INTEGER NOT NULL CHECK (sample_rate BETWEEN 8000 AND 384000),
            channel_count INTEGER NOT NULL CHECK (channel_count BETWEEN 1 AND 32),
            reason TEXT NOT NULL,
            PRIMARY KEY (meeting_id, event_no)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE loss_entries (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            entry_no INTEGER NOT NULL CHECK (entry_no >= 0),
            kind TEXT NOT NULL,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN 0 AND 999999),
            range_start INTEGER CHECK (range_start >= 0),
            range_count INTEGER CHECK (range_count >= 0),
            position INTEGER CHECK (position >= 0),
            unsaved_range_start INTEGER CHECK (unsaved_range_start >= 0),
            unsaved_range_count INTEGER CHECK (unsaved_range_count >= 0),
            unsaved_range_conflicted INTEGER NOT NULL DEFAULT 0 CHECK (unsaved_range_conflicted IN (0, 1)),
            original_end_unconfirmed INTEGER NOT NULL DEFAULT 0 CHECK (original_end_unconfirmed IN (0, 1)),
            confirmed_gap_start INTEGER CHECK (confirmed_gap_start >= 0),
            confirmed_gap_count INTEGER CHECK (confirmed_gap_count > 0),
            PRIMARY KEY (meeting_id, entry_no)
        ) STRICT, WITHOUT ROWID
        """,
        // 例外確定で破棄した未保存 Chunk の連番（lossRecord.discardedUnsavedSequences）。登録の取引がここを見て拒否する
        """
        CREATE TABLE discarded_unsaved_chunks (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN 0 AND 999999),
            PRIMARY KEY (meeting_id, sequence_no)
        ) STRICT, WITHOUT ROWID
        """,
        // 連番は transcribe_chunk では Chunk の連番、merge_transcript では −1（一意キーに NULL を入れない）
        """
        CREATE TABLE processing_jobs (
            job_id INTEGER PRIMARY KEY,
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            run_no INTEGER NOT NULL CHECK (run_no BETWEEN 1 AND 9999),
            kind TEXT NOT NULL,
            sequence_no INTEGER NOT NULL CHECK (sequence_no BETWEEN -1 AND 999999),
            state TEXT NOT NULL,
            attempt_count INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
            execution_generation TEXT CHECK (execution_generation IS NULL OR length(execution_generation) = 36),
            failure_class TEXT,
            reuse_rejection TEXT,
            updated_at INTEGER NOT NULL,
            UNIQUE (meeting_id, run_no, kind, sequence_no)
        ) STRICT
        """,
        "CREATE INDEX processing_jobs_by_state ON processing_jobs (state, meeting_id, run_no, sequence_no)",
        """
        CREATE TABLE transcript_versions (
            meeting_id TEXT NOT NULL REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            version INTEGER NOT NULL CHECK (version BETWEEN 1 AND 9999),
            run_no INTEGER NOT NULL CHECK (run_no BETWEEN 1 AND 9999),
            sha256 TEXT CHECK (sha256 IS NULL OR length(sha256) = 64),
            integrity TEXT NOT NULL,
            segment_count INTEGER NOT NULL CHECK (segment_count >= 0),
            excluded_count INTEGER NOT NULL CHECK (excluded_count >= 0),
            failed_chunk_count INTEGER NOT NULL CHECK (failed_chunk_count >= 0),
            engine TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (meeting_id, version)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE usage_metrics (
            metric_id INTEGER PRIMARY KEY,
            meeting_id TEXT REFERENCES meetings (meeting_id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            value INTEGER NOT NULL,
            run_no INTEGER,
            sequence_no INTEGER,
            recorded_at INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX usage_metrics_by_meeting ON usage_metrics (meeting_id, name)",
    ]
```

---

## 3. Chunk の登録の取引（`ChunkTable.register`）

満たす要件: FR-SAV-03、INV-05 ／ 決定: BD-STO-01

説明（確定の手順の手順 7・登録の保留・例外確定で破棄した連番の拒否・起動時の救済の `retainingUnsavedRecord`）は [storage.md](storage.md) §4.4・§6.3・§9。既存の WAV を開始位置不明で登録する別の入口（`registerWithUnknownStart`・`registerOrMarkInvalid`）は、ここの `register` と違い、同じ連番の未保存の記録を消さず、行の挿入の前に元の範囲を書いて残す。元の範囲は、その前の `.part` を動かす・消す前にも、競合の記録と同じ取引で書き、続けて `meeting.json` にも書き終える（`recordConflictPreservingRange`。storage.md §4.4 の「位置の分からない WAV の登録」。コード片は保存の実装で書く）。2026-12-12 に本冊の §4.4 から移した（中身は変えていない）。

```swift
    /// Chunk の登録・総サンプル数の更新・未保存の記録の削除を 1 取引で行う。何度呼んでも結果は同じ。
    /// 結果は inserted・duplicate・conflict・discarded（例外確定で破棄した連番。登録しない）
    /// 起動時の書きかけの救済（§9）は retainingUnsavedRecord に true を渡し、未保存の記録を消さない
    /// （救済したサンプル数を記録の元の範囲と比べる前に消すと、失われた末尾を求められなくなる）
    static func register(
        _ row: ChunkRow, at now: Timestamp, retainingUnsavedRecord: Bool = false, in connection: SQLiteConnection,
    ) throws(StorageFailure) -> ChunkRegistration {
        let key: [SQLValue] = [.text(row.meeting.description), .integer(Int64(row.sequence.value))]
        let incoming: SQLValue = row.digest.map { .text($0.description) } ?? .null
        return try connection.transaction { () throws(StorageFailure) in
            // 例外確定で破棄した連番は登録しない（§6.3 の ③。表に行があるのは例外確定の取引が成立した会議だけ）。
            // 行の有無と同じ取引で確かめ、挿入より前に拒否する。結果 discarded の呼び出し側は lossRecord を変えず、
            // 残ったファイルを §6.3 の ③ のとおり隔離する
            let discarded = try connection.query(
                "SELECT 1 FROM discarded_unsaved_chunks WHERE meeting_id = ?1 AND sequence_no = ?2", key, stage: .register,
            )
            if !discarded.isEmpty {
                return .discarded
            }
            let existing = try connection.query(
                "SELECT sha256 FROM audio_chunks WHERE meeting_id = ?1 AND sequence_no = ?2", key, stage: .register,
            )
            if let found = existing.first?.first {
                guard found != incoming, case .text = incoming else { return .duplicate }
                let stored = found.textValue.flatMap(SHA256Digest.init(hex:))
                try recordConflict(row, kind: .differentContent, existing: stored, at: now, in: connection)
                return .conflict
            }
            let voice: [SQLValue] = row.voice.map {
                [.integer(Int64(($0.score * 1000).rounded())), .integer($0.hasVoice ? 1 : 0)]
            } ?? [.null, .null]
            let sampleCount = Int64(row.sampleCount)
            let sizes: [SQLValue] = [.integer(row.startSample), .integer(sampleCount), .integer(row.byteCount)]
            try connection.execute(
                """
                INSERT INTO audio_chunks
                    (meeting_id, sequence_no, start_sample, sample_count, byte_count, sha256,
                     vad_permille, has_voice, file_state, created_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                """,
                key + sizes + [incoming] + voice + [.text(row.fileState.rawValue), .integer(now.milliseconds)],
                stage: .register,
            )
            try connection.execute(
                "UPDATE meetings SET total_samples = MAX(total_samples, ?2), updated_at = ?3 WHERE meeting_id = ?1",
                [key[0], .integer(row.startSample + sampleCount), .integer(now.milliseconds)], stage: .register,
            )
            // 保存できたので、同じ連番の未保存の記録を消す（基本設計 §5.1）。
            // 救済の経路では消さない（§9 の照合 f が、元の範囲と比べてから消す）
            if !retainingUnsavedRecord {
                try connection.execute(
                    "DELETE FROM unsaved_chunks WHERE meeting_id = ?1 AND sequence_no = ?2", key, stage: .register,
                )
            }
            return .inserted
        }
    }

    /// 同じ連番の未保存の記録を消す（register の削除と同じ文。行があって登録を省いた重複の確定で使う）
    static func removeUnsavedRecord(_ row: ChunkRow, in connection: SQLiteConnection) throws(StorageFailure) {
        let key: [SQLValue] = [.text(row.meeting.description), .integer(Int64(row.sequence.value))]
        try connection.execute(
            "DELETE FROM unsaved_chunks WHERE meeting_id = ?1 AND sequence_no = ?2", key, stage: .register,
        )
    }
```

---

## 4. 接続と移行（`Migrator`）

満たす要件: NFR-MNT-05、INV-10 ／ 決定: BD-STO-01・02

説明（版の記録・番号・適用・移行の前の複製・知らない新しい版）は [storage.md](storage.md) §3.4。2026-12-13 に本冊の §3.4 から移した（中身は変えていない）。

```swift
public enum Migrator {
    /// アプリが知っている最新の版
    public static var latestVersion: Int {
        Schema.migrations.map(\.version).max() ?? 0
    }

    /// 適用済みの最大の番号。schema_version の表がなければ作る
    public static func currentVersion(of connection: SQLiteConnection) throws(StorageFailure) -> Int {
        try connection.execute(
            """
            CREATE TABLE IF NOT EXISTS schema_version (
                version INTEGER PRIMARY KEY CHECK (version >= 1),
                applied_at INTEGER NOT NULL
            ) STRICT
            """,
            stage: .migrate,
        )
        let rows = try connection.query("SELECT COALESCE(MAX(version), 0) FROM schema_version", stage: .migrate)
        return Int(rows.first?.first?.integerValue ?? 0)
    }

    /// 未適用の移行を番号順に、1 つの移行を 1 取引で適用する。適用した番号を返す。
    /// backup は、既存の DB（版が 1 以上）に移行を当てる直前に 1 回だけ呼ぶ（複製を 1 世代残す。NFR-MNT-05）。
    /// DB の版がアプリの知る最新より新しければ databaseCorrupt を返す（呼び出し側が退避して作り直す）
    public static func migrate(
        _ connection: SQLiteConnection,
        now: Timestamp,
        backup: () throws(StorageFailure) -> Void,
    ) throws(StorageFailure) -> [Int] {
        let current = try currentVersion(of: connection)
        guard current <= latestVersion else { throw StorageFailure(kind: .databaseCorrupt, stage: .migrate) }
        let pending = Schema.migrations.filter { $0.version > current }.sorted { $0.version < $1.version }
        guard !pending.isEmpty else { return [] }
        if current > 0 {
            try backup()
        }
        for migration in pending {
            try connection.transaction { () throws(StorageFailure) in
                for statement in migration.statements {
                    try connection.execute(statement, stage: .migrate)
                }
                try connection.execute(
                    "INSERT INTO schema_version (version, applied_at) VALUES (?1, ?2)",
                    [.integer(Int64(migration.version)), .integer(now.milliseconds)],
                    stage: .migrate,
                )
            }
        }
        return pending.map(\.version)
    }
}
```
