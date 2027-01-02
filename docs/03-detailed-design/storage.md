# MinutesMobile 詳細設計書 ── 保存・確定・復旧

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-11-16（技術情報の確認日 2026-11-16） |
| 満たす要件 ID | FR-CNS-02、FR-SAV-01〜05、FR-FIN-01〜03、FR-RCV-01・02・04、FR-MTG-03、NFR-REL-04、NFR-CAP-01・02、NFR-MNT-05、SEC-DAT-01〜05、SEC-INP-01・03、SEC-INT-01・02、INV-04・05・10 |
| 関係する制約 | CON-04・09 |
| 対応する基本設計 | [../02-basic-design/storage.md](../02-basic-design/storage.md)（設計決定 BD-STO-01〜09 を引用する） |
| 関連文書 | [architecture.md](architecture.md)・[recording.md](recording.md)・[transcription.md](transcription.md)・[ui.md](ui.md)・[export.md](export.md) |

本書は、Chunk とメタデータをファイルと SQLite に保存する方法、停止から確定までの手順、起動時の復旧、削除を、型とアルゴリズムの単位で定める。Chunk を作るまでは [recording.md](recording.md)、文字起こしのジョブと版は [transcription.md](transcription.md) にある。

**本書のコード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（§12.3）。その後に変えた・足したコード片はビルドしていない（「断定しない事項」の表に挙げる）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. 位置づけと範囲

満たす要件: FR-SAV-01・02、NFR-MNT-02・04、INV-10 ／ 決定: BD-STO-01・02、UD-10

| 本書で決めること | 節 | 置き場所（[architecture.md](architecture.md) §2） |
| --- | --- | --- |
| パスの組み立て、保存ルート、属性 | §2 | `MinutesDomain/Storage/StorageLayout.swift`、`MinutesStorage/Storage/StorageRoot.swift` |
| `meeting.json`・ハッシュの記録・削除要求の形式、表の定義、移行 | §3 | 型は Domain、DDL と移行は `MinutesStorage/SQLite/` |
| ファイル操作、SQLite のラッパー、Chunk の保存の手順 | §4 | protocol と判定は Domain、実装は `MinutesStorage/Files/`・`SQLite/`・`Chunks/`・`Meetings/` |
| 状態の保存の順序と、失敗したときの扱い | §5 | `MinutesStorage/Meetings/MeetingStore.swift` |
| Finalization Barrier、確定の手順 | §6 | 判定は Domain、手順は `MinutesApplication/FinalizationService` |
| 空き容量の縮退、未保存の Chunk の保持 | §7 | 判定は Domain、手順は `RecordingService` |
| 保護クラスの切り替え、バックアップ除外 | §8 | 判定は Domain、属性の操作は `StorageRoot.swift` |
| 起動時の復旧（照合） | §9 | `MinutesApplication/RecoveryService` |
| 削除、データ使用量 | §10 | `MinutesApplication/DeletionService` |

基本設計の決定（BD-STO-01〜09）は変えていない。基本設計を書いた後に分かったことと、本書で細部を決めたことは次のとおりである。

| 事項 | 内容 | 節 |
| --- | --- | --- |
| バックアップ除外の読み出し | 親のディレクトリが除外されていると、配下も「除外」と読める（Mac 上で確認）。起動時の検証で意味を持つのは保存ルートの属性である。また、`URL` は属性の値をキャッシュするので、検証では読む前にキャッシュを捨てる | §2.3 |
| 保護クラスの付け方 | 新しいファイルは、作った直後に必ず「最初のロック解除まで」の保護クラスを明示して付ける（ディレクトリからの引き継ぎに頼らない） | §4.1 |
| 記録のない Chunk と内容の異なる Chunk | 同じ連番の正式名のファイルがあり、ハッシュの記録がなく、内容が新しい Chunk と異なる場合は、記録を作らない（基本設計 §4 に同じ内容を追記した） | §4.4 |
| 保護データを読めない間の起動 | 端末の再起動後・最初のロック解除の前は DB を開けない。この間の失敗を「壊れた DB」として扱わない | §3.5 |

---

## 2. ファイル配置と保存ルート

満たす要件: FR-SAV-02、SEC-DAT-03・04、SEC-INP-01、TST-GEN-02 ／ 決定: BD-STO-05・06

### 2.1 パスの組み立て

配置は基本設計 §2 のとおりである。パスを組み立てるのは `StorageLayout` だけで、部品は会議 ID・連番・版・実行番号・書き出し ID に限る（BD-STO-06）。

```swift
import Foundation

/// 保存ルートの下のパス（FR-SAV-02）。部品は会議 ID・連番・版・実行番号だけで、利用者の入力を受け取らない（BD-STO-06）
public struct StorageLayout: Equatable, Sendable {
    /// 保存ルート（{Application Support}/MinutesMobile）
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public var databaseDirectory: URL {
        root.appendingPathComponent("db", isDirectory: true)
    }

    public var database: URL {
        databaseDirectory.appendingPathComponent("minutes.sqlite")
    }

    public var rebuildPending: URL {
        databaseDirectory.appendingPathComponent("rebuild-pending")
    }

    /// 移行の前に作る DB の複製（1 世代だけ残す）
    public var migrationBackup: URL {
        databaseDirectory.appendingPathComponent("minutes.sqlite.premigration")
    }

    public var recordings: URL {
        root.appendingPathComponent("recordings", isDirectory: true)
    }

    public var databaseQuarantine: URL {
        root.appendingPathComponent("quarantine", isDirectory: true)
    }

    /// 壊れた DB の退避先。名前に退避の時刻（経過ミリ秒）を入れる
    public func quarantinedDatabase(at time: Timestamp) -> URL {
        databaseQuarantine.appendingPathComponent("minutes-\(time.milliseconds).sqlite")
    }

    public var tombstones: URL {
        root.appendingPathComponent("tombstones", isDirectory: true)
    }

    public var exportRoot: URL {
        root.appendingPathComponent("tmp/export", isDirectory: true)
    }

    public func meetingDirectory(_ meeting: MeetingID) -> URL {
        recordings.appendingPathComponent(meeting.description, isDirectory: true)
    }

    public func meetingFile(_ meeting: MeetingID) -> URL {
        meetingDirectory(meeting).appendingPathComponent("meeting.json")
    }

    public func chunkDirectory(_ meeting: MeetingID) -> URL {
        meetingDirectory(meeting).appendingPathComponent("mic", isDirectory: true)
    }

    public func chunk(_ meeting: MeetingID, _ sequence: ChunkSequence) -> URL {
        chunkDirectory(meeting).appendingPathComponent("\(sequence.fileStem).wav")
    }

    public func partFile(_ meeting: MeetingID, _ sequence: ChunkSequence) -> URL {
        chunkDirectory(meeting).appendingPathComponent("\(sequence.fileStem).wav.part")
    }

    public func hashRecord(_ meeting: MeetingID, _ sequence: ChunkSequence) -> URL {
        chunkDirectory(meeting).appendingPathComponent("\(sequence.fileStem).sha256.json")
    }

    public func meetingQuarantine(_ meeting: MeetingID) -> URL {
        meetingDirectory(meeting).appendingPathComponent("quarantine", isDirectory: true)
    }

    /// 救済できなかった書きかけの退避先。ファイル名に連番を残す
    public func quarantinedPart(_ meeting: MeetingID, _ sequence: ChunkSequence) -> URL {
        meetingQuarantine(meeting).appendingPathComponent("part-\(sequence.fileStem).wav.part")
    }

    /// 同じ連番で内容が異なる Chunk（競合の版）の退避先。digestPrefix は SHA-256 の先頭 16 桁
    public func conflictingChunk(_ meeting: MeetingID, _ sequence: ChunkSequence, digestPrefix: String) -> URL? {
        guard digestPrefix.utf8.count == 16, digestPrefix.utf8.allSatisfy(Self.isLowerHex) else { return nil }
        return meetingQuarantine(meeting).appendingPathComponent("conflict-\(sequence.fileStem)-\(digestPrefix).wav")
    }

    public func tombstone(_ meeting: MeetingID) -> URL {
        tombstones.appendingPathComponent(meeting.description)
    }

    public func exportDirectory(_ meeting: MeetingID) -> URL {
        exportRoot.appendingPathComponent(meeting.description, isDirectory: true)
    }

    public func exportDirectory(_ meeting: MeetingID, export: UUID) -> URL {
        exportDirectory(meeting).appendingPathComponent(export.uuidString.lowercased(), isDirectory: true)
    }

    /// 実行番号・版は 1〜9,999（ファイル名は 4 桁）
    public func runDirectory(_ meeting: MeetingID, run: Int) -> URL? {
        guard let stem = Self.fourDigits(run) else { return nil }
        return meetingDirectory(meeting).appendingPathComponent("stt/run-\(stem)", isDirectory: true)
    }

    public func transcriptVersion(_ meeting: MeetingID, version: Int) -> URL? {
        guard let stem = Self.fourDigits(version) else { return nil }
        return meetingDirectory(meeting).appendingPathComponent("transcript/v\(stem).json")
    }

    public func transcriptHashRecord(_ meeting: MeetingID, version: Int) -> URL? {
        guard let stem = Self.fourDigits(version) else { return nil }
        return meetingDirectory(meeting).appendingPathComponent("transcript/v\(stem).sha256.json")
    }

    private static func fourDigits(_ value: Int) -> String? {
        guard (1 ... 9999).contains(value) else { return nil }
        let digits = String(value)
        return String(repeating: "0", count: 4 - digits.count) + digits
    }

    private static func isLowerHex(_ byte: UInt8) -> Bool {
        (48 ... 57).contains(byte) || (97 ... 102).contains(byte)
    }
}
```

- `StorageLayout` は文字列を引数に取らない。会議 ID は `MeetingID`（UUID の形式を検証済み）、連番は `ChunkSequence`（0〜999,999）で受け取る（[architecture.md](architecture.md) §3）。`../` や `/` を含む値は、これらの型を作る時点で拒否される（SEC-INP-01、TST-SEC-06）。
- 版・実行番号は 1〜9,999 の整数で、範囲の外なら `nil` を返す。呼び出し側は `StorageFailure`（種類 `invalid_path`）に写す。
- 競合の版のファイル名は `conflict-{連番 6 桁}-{SHA-256 の先頭 16 桁}.wav`、救済できなかった書きかけは `part-{連番 6 桁}.wav.part` とする。どちらも会議の `quarantine/` に置き、連番を名前に残す（DB を作り直したときに、どの連番の隔離かを復元するため。§9）。
- ディレクトリの中身を一覧するときは、名前を上の形式に照らして解釈する。形式に合わない名前のファイルは、会議のデータとして扱わない（削除もしない）。

### 2.2 保存ルート

ディレクトリを作るのは `StorageRoot` だけである（BD-STO-05。静的解析の `no_direct_directory_access` の例外の場所。[architecture.md](architecture.md) §2.4）。`FileSystem`（§4.1）にはディレクトリを作る操作がない。

```swift
/// 保存ルート。**ディレクトリを作ってよいのはこの型だけ**で、作るときに保護クラスとバックアップ除外を付ける
/// （BD-STO-05。.swiftlint.yml の no_direct_directory_access の例外）
public struct StorageRoot: Sendable {
    public let layout: StorageLayout

    /// base は {Application Support}。テストでは一時ディレクトリを渡す
    public init(base: URL) {
        layout = StorageLayout(root: base.appendingPathComponent("MinutesMobile", isDirectory: true))
    }

    /// 本番の保存先（Application Support）。Documents は使わない（SEC-DAT-04）
    public static func applicationSupport() throws(StorageFailure) -> URL {
        do {
            return try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true,
            )
        } catch {
            throw FileAttributes.failure(error, .createDirectory)
        }
    }

    /// 起動のたびに呼ぶ。足りないディレクトリを作り、属性を検証して、外れていれば付け直す。
    /// 戻り値は付け直した数（0 でなければ storage_attributes_repaired を記録する。TST-SEC-04）
    public func prepare() throws(StorageFailure) -> Int {
        var repaired = 0
        let fixed = [layout.root, layout.databaseDirectory, layout.recordings, layout.databaseQuarantine]
        for directory in fixed + [layout.tombstones, layout.exportRoot] {
            let existed = FileManager.default.fileExists(atPath: directory.path)
            try ensureDirectory(directory)
            if existed, try repairAttributes(of: directory) {
                repaired += 1
            }
        }
        return repaired
    }

    /// 会議ディレクトリと、その下の mic・stt・transcript・quarantine を作る
    public func createMeetingDirectories(_ meeting: MeetingID) throws(StorageFailure) {
        let base = layout.meetingDirectory(meeting)
        let names = ["mic", "stt", "transcript", "quarantine"]
        let children = names.map { base.appendingPathComponent($0, isDirectory: true) }
        for directory in [base] + children {
            try ensureDirectory(directory)
        }
    }

    /// 文字起こしの実行番号のディレクトリ（transcription.md §5）。番号が範囲の外なら invalidPath
    public func createRunDirectory(_ meeting: MeetingID, run: Int) throws(StorageFailure) {
        guard let directory = layout.runDirectory(meeting, run: run) else {
            throw StorageFailure(kind: .invalidPath, stage: .createDirectory)
        }
        try ensureDirectory(directory)
    }

    /// 書き出しの一時ディレクトリ（export.md §6）
    public func createExportDirectory(_ meeting: MeetingID, export: UUID) throws(StorageFailure) {
        try ensureDirectory(layout.exportDirectory(meeting, export: export))
    }

    private func ensureDirectory(_ url: URL) throws(StorageFailure) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true,
                attributes: [.protectionKey: ProtectionLevel.untilFirstUnlock.fileProtection],
            )
        } catch {
            throw FileAttributes.failure(error, .createDirectory)
        }
        try FileAttributes.setExcludedFromBackup(url)
    }

    /// 付け直したら真
    private func repairAttributes(of url: URL) throws(StorageFailure) -> Bool {
        var repaired = false
        if !FileAttributes.isExcludedFromBackup(url) {
            try FileAttributes.setExcludedFromBackup(url)
            repaired = true
        }
        // 保護クラスを読める環境（実機）でだけ検証する
        let expected = ProtectionLevel.untilFirstUnlock.fileProtection
        if let current = FileAttributes.protection(of: url), current != expected {
            try FileAttributes.setProtection(.untilFirstUnlock, at: url)
            repaired = true
        }
        return repaired
    }
}
```

| ディレクトリ | 作る時点 | 作る関数 |
| --- | --- | --- |
| 保存ルート、`db/`、`recordings/`、`quarantine/`、`tombstones/`、`tmp/export/` | 起動のたび（なければ） | `prepare()` |
| `recordings/{meetingId}/` と、その下の `mic/`・`stt/`・`transcript/`・`quarantine/` | 会議の作成（[recording.md](recording.md) §3.4 の手順 5） | `createMeetingDirectories(_:)` |
| `stt/run-{実行番号}/` | 実行番号の発番の直後（[transcription.md](transcription.md) §5） | `createRunDirectory(_:run:)` |
| `tmp/export/{meetingId}/{exportId}/` | 書き出しの開始（[export.md](export.md) §6） | `createExportDirectory(_:export:)` |

- 本番の保存先は `StorageRoot.applicationSupport()`（Application Support）で、`Documents` と一時領域（`NSTemporaryDirectory`）は使わない（SEC-DAT-04）。テストは `TemporaryDirectory` の URL を `StorageRoot(base:)` に渡す（TST-GEN-02）。
- **墓標のある会議にはディレクトリを作らない。** `createMeetingDirectories`・`createRunDirectory`・`createExportDirectory` を呼ぶ `MeetingStore` の入口が、会議に削除要求がないことを先に確かめる（§10）。

### 2.3 属性（保護クラスとバックアップ除外）

属性の読み書きは、`StorageRoot.swift` の `FileAttributes` に集める（保護クラスの設定と読み出し、バックアップ除外の設定と読み出しの 4 つ）。

| 項目 | 設計 |
| --- | --- |
| 作成時 | ディレクトリは、保護クラス「最初のロック解除まで」（`completeUntilFirstUserAuthentication`）を指定して作り、続けてバックアップ除外を付ける |
| 起動時の検証 | `prepare()` が、すでにあったディレクトリの属性を読み、外れていれば付け直す。付け直した数を返し、0 でなければログ `storage_attributes_repaired` を出す（TST-SEC-04） |
| 除外の読み出し | `isExcludedFromBackup` は、**親のディレクトリが除外されていると配下も真になる**（Mac 上で確かめた）。そのため、検証で外れを検出できるのは保存ルートだけである。配下にも付けるのは、保存ルートの属性だけが外れた場合の備えである |
| 値のキャッシュ | `URL` は属性の値をキャッシュする。検証では、読む前に `removeAllCachedResourceValues()` でキャッシュを捨てる（捨てないと、同じプロセスの中で古い値が返ることを確かめた） |
| 保護クラスの読み出し | 読めない環境（シミュレータなど）では検証を飛ばす。この Mac（Apple シリコン）では読み書きできたが、ロックで実際に読めなくなることは実機でしか確かめられない（§15） |

---

## 3. 永続データの形式

満たす要件: FR-CNS-02、NFR-MNT-05、SEC-INP-03、SEC-DAT-05、INV-04・10 ／ 決定: BD-STO-01・02・09

### 3.1 `meeting.json`（形式の版 1）

会議のメタデータの原本である。DB の `meetings`・`recording_gaps`・`route_events`・`unsaved_chunks`・`loss_entries` の行は、ここから作り直せる（BD-STO-02）。

```swift
/// meeting.json（形式の版 1）。会議のメタデータの原本で、DB の行はここから作り直せる（BD-STO-02）
public struct MeetingDocument: Equatable, Sendable, Codable {
    public static let currentFormatVersion = 1
    public static let maxTitleLength = 100

    public var formatVersion: Int
    public var meetingId: MeetingID
    public var title: String
    public var status: MeetingStatus
    public var consentConfirmedAt: Timestamp
    public var startedAt: Timestamp
    public var totalSamples: Int64
    public var stop: StopRecord?
    public var finalization: FinalizationRecord?
    public var lossRecord: LossRecord?
    /// 例外確定の意図（基本設計 §5.2 の「例外確定と遅れた登録」②(a)）。DB の取引の前に書き、(c) の置き換えで除く。
    /// 意図が残っている間の書き換えは、ほかの理由のものも意図を含める。起動時は §9 の照合 a2 で解決する
    public var finalizationIntent: FinalizationIntentRecord?
    public var gaps: [GapRecord]
    /// 開始位置が未確定の割り込みの記録（依頼の順。識別子ごとに、その空白区間を足す同じ書き換えで除く。recording.md §5.4）。
    /// 後の記録で先の記録を置き換えない（先の記録の空白区間がまだ保存されていなければ、置き換えると記録が失われる）
    public var pendingInterruptions: [PendingInterruptionRecord]
    public var routes: [RouteRecord]
    public var unsavedChunks: [UnsavedChunkRecord]
    public var quarantinedSequences: [ChunkSequence]
    /// 承認前の、長さが不明な欠落（interruption_drain。§9 の照合 g が作る。基本設計 §8）。DB には置かず
    /// （pendingInterruptions と同じ）、起動時の照合で保存の actor の状態に読み込む。例外確定で lossRecord へ移す
    public var unknownLengthLosses: [UnknownLengthLossRecord]
    public var transcription: TranscriptionRecord
    public var updatedAt: Timestamp

    public struct StopRecord: Equatable, Sendable, Codable {
        public var reason: StopReason
        public var detectedAt: Timestamp
    }

    public struct FinalizationRecord: Equatable, Sendable, Codable {
        public var mode: FinalizationMode
        public var finalizedAt: Timestamp
        /// 例外確定の試行の識別子（acknowledged_loss のときだけ。barrier では null）
        public var attemptId: UUID?
    }

    /// 例外確定の意図。利用者が承認した内容（lossRecord の全体・承認の日時・確定方式・試行の識別子）をそのまま持つ
    public struct FinalizationIntentRecord: Equatable, Sendable, Codable {
        public var attemptId: UUID
        /// 常に acknowledged_loss
        public var mode: FinalizationMode
        /// 承認した lossRecord（attemptId は上と同じ値）
        public var lossRecord: LossRecord
        /// 承認で作る・閉じる空白区間（長さが分からない中断の解消。§6.3、recording.md §5.4、UD-11）。長さと終了時刻は null、
        /// interruptionId は記録の識別子。resumed は承認の後に残る音声で決める（位置より後に保存済みの Chunk の音声があれば true、
        /// なければ false。§6.3 の①）。中断がなければ空。(c) で、ⓓ-2 の空白区間は新しい gapNo で足し、ⓑの空白区間は
        /// 同じ gapNo の既存の空白区間を置き換え、同じ識別子の記録を除く（§3.1 の表の「欠落と例外確定の意図」）
        public var interruptionGaps: [GapRecord]
    }

    /// 長さが不明な欠落の記録（割り込みの記録から作る。interruptionId で 1 件にする）
    public struct UnknownLengthLossRecord: Equatable, Sendable, Codable {
        public var interruptionId: UUID
        /// 欠落を置いた位置（救済・登録した後の音声の末尾。ⓓでは同じ割り込みの空白区間の位置。ⓑの再構築の空白区間の位置とは限らない。
        /// ⓑで記録を残す場合は、待つ再構築の空白区間の位置より前に始まる音声の末尾（空白区間の位置で頭打ち。§9 の照合 g）
        public var position: Int64
        /// 欠落の直後に来る Chunk の連番（照合の時点の音声の末尾の連番 + 1。末尾がなければ 0。ⓑで記録を残す場合は、position を
        /// 決めた音声の連番 + 1。空白区間の位置で頭打ちにした音声は、その音声の連番）
        public var followingSequence: ChunkSequence
    }

    public struct GapRecord: Equatable, Sendable, Codable {
        public var gapNo: Int
        /// 空白の直後に来るサンプルの番号
        public var position: Int64
        /// 長さが分からない空白は null（強制終了で開いたままになった空白と、承認で作る長さが分からない中断の空白。§6.3）
        public var durationMs: Int64?
        public var reason: GapReason
        public var startedAt: Timestamp
        public var endedAt: Timestamp?
        /// 開いている間は null
        public var resumed: Bool?
        /// 割り込みの記録から置き換えた空白区間、または再構築の途中の割り込みの記録を関連付けた空白区間（理由は再構築のまま。
        /// recording.md §5.4）なら、その記録の識別子（それ以外は null）
        public var interruptionId: UUID?
        /// 再構築の空白区間に関連付けた割り込みの理由と事象時刻（記録から写す。関連付けで interruptionId と同じ書き込みで入れる）。
        /// それ以外は null（割り込みから置き換えた空白区間では reason・startedAt がその値）。記録を除いても理由と時刻を失わない
        public var interruptionReason: GapReason?
        public var interruptionEventAt: Timestamp?
        /// 再構築の始まりの openGap で開いた空白区間なら、その再構築の世代（Generation の値。会議の中で一意）。それ以外は null。
        /// 再構築の途中の割り込みの関連付けが終わる前に終了した場合に、起動時の復旧がこの値で空白区間を探す（recording.md §5.4）
        public var rebuildGeneration: UInt64?
        /// 閉じた時刻が、バッファの届いた時刻による上限（recording.md §4.1 の「取り込みの時刻」の④）なら true。
        /// 長さと閉じた時刻は実際より長い・遅いことがあり、直後の音声と時間軸の上で重なりうる。それ以外・開いている間は null
        public var endIsArrivalBound: Bool?
    }

    /// 割り込みの開始の直後に書く記録（recording.md §5.4）。開始位置は排出が終わるまで決まらないので持たない
    public struct PendingInterruptionRecord: Equatable, Sendable, Codable {
        public var interruptionId: UUID
        /// 割り込みの通知を受け取った時刻（壁時計。事象時刻）
        public var eventAt: Timestamp
        public var reason: GapReason
        /// 再構築の途中の割り込み（recording.md §5.4）なら、関連付けを待つ再構築の空白区間の世代（GapRecord.rebuildGeneration と照合
        /// する）。それ以外は null。復旧（§9 の照合 g）は、同じ会議にこの世代の空白区間があれば関連付け、新しい空白区間を作らない
        public var awaitedRebuildGeneration: UInt64?
        /// 排出の完了の印（recording.md §5.4。足すときは false）。§9 の照合 g は、false の記録にだけ長さが不明な欠落を作る
        public var drainFinished: Bool
        /// 排出の完了の位置（recording.md §5.4）。印を付けたときの音声の末尾（割り込みの前に受け付けた音声の終わりで、
        /// 空白区間の開始位置になる値）。印と同じ世代で書く（印が true なら必ず値がある）。印のない間は null。
        /// §9 の照合 g は、印のある記録の空白区間を音声の末尾ではなくこの位置に置き、この位置より後に音声があれば記録を残す
        public var drainedAtSample: Int64?
    }

    public struct RouteRecord: Equatable, Sendable, Codable {
        public var samplePosition: Int64
        public var kind: InputRouteKind
        public var sampleRate: Int
        public var channelCount: Int
        public var reason: RouteEventReason
    }

    public struct UnsavedChunkRecord: Equatable, Sendable, Codable {
        public var sequenceNo: ChunkSequence
        /// 元の範囲。書き換えない
        public var original: SampleRange
        /// original の終わりが確かめられていない（起動時の救済が .part に残っていた分から作った記録。§4.4 の③）。次の連番の開始に使わない（§9）
        public var originalEndUnconfirmed: Bool
        /// original が、食い違う DB と meeting.json の記録の両方を含む範囲である（§9 の手順 1）。実際の Chunk より広いことがある
        public var originalRangeConflicted: Bool
        /// 救済済みのサンプル数。位置は登録済みの WAV の開始サンプルで決める（§9 の「未保存の記録」）。なければ null
        public var salvagedCount: Int64?
        public var heldSince: Timestamp
        public var cause: StorageFailureKind
    }

    public struct LossRecord: Equatable, Sendable, Codable {
        /// 例外確定の試行の識別子（FinalizationRecord・FinalizationIntentRecord と同じ値）
        public var attemptId: UUID
        public var acknowledgedAt: Timestamp
        public var entries: [LossEntry]
        /// 確定時に破棄した、メモリ上の未保存の Chunk の連番（件数はこの数）。entries の lost_unsaved のうち、
        /// 一部を救済した連番の残りの欠落などはここに入れない。遅れた登録の拒否と、照合で隔離する対象はこの連番だけ（§6.3）
        public var discardedUnsavedSequences: [ChunkSequence]
    }

    public struct LossEntry: Equatable, Sendable, Codable {
        public var kind: LossKind
        public var sequenceNo: ChunkSequence
        /// 範囲が分かる場合だけ（未保存の記録に元の範囲がある場合。ただし同じ連番に開始位置が不明な WAV のファイルが残っているか、記録の終わりが確かめられておらず欠落の有無が決まらなければ null。§6.2）
        public var range: SampleRange?
        /// 同じ連番の WAV の開始位置が不明（行の start_sample が NULL）で、未保存の記録が残っていた場合の、その記録の元の範囲（§9 の手順 1 の和集合。分かっている値）。range とは別の値で、失われたサンプルの位置と数を表さない。範囲を決めない lost_unsaved と、その連番の WAV の行の項目（invalid_header・missing_file・hash_mismatch）が同じ値で持つ（§6.2）。終わりが確かめられていない記録（originalEndUnconfirmed）を開始の分かる行がすべて覆う場合は、lost_unsaved だけが持つ（§6.2）。開始の分かる WAV が元の範囲の外にはみ出す連番（inconsistent）では、invalid_header が range（行の範囲）と並べて持つ（§6.2）。ほかは null
        public var unsavedRange: SampleRange?
        /// UnsavedChunkRecord.originalRangeConflicted の写し。unsavedRange と組で、ない項目は false。書き出しの lossCertain が使う（§6.2）
        public var unsavedRangeConflicted: Bool
        /// UnsavedChunkRecord.originalEndUnconfirmed の写し。true は lost_unsaved の項目（range の有無によらない）と、range と unsavedRange の両方を持つ invalid_header だけ。書き出しが末尾の長さの分からない欠落を決める（§6.2）
        public var originalEndUnconfirmed: Bool
        /// 分かっている終わりから直後の連番の開始までの、確かな欠落の区間。承認の時に分かった場合だけ、originalEndUnconfirmed が true の lost_unsaved の項目が、連番ごとに 1 項目だけ持つ（range には含めない。§6.2）。ほかは null
        public var confirmedGap: SampleRange?
        /// 長さが不明な欠落（interruption_drain）を置いた位置（UnknownLengthLossRecord.position を写す。書き出しの目録の unknownLengthLosses の元。export.md §4.2）。ほかの種類は null
        public var position: Int64?
    }

    public struct TranscriptionRecord: Equatable, Sendable, Codable {
        public var currentVersion: Int?
        public var currentRun: Int?
        /// 失敗区間の再試行の実行番号（transcription.md §7）
        public var retryRun: Int?
        /// 失敗区間の再試行の記録（基本設計 transcription.md §7 の「再試行の実行番号の記録」）。retryRun と組で、
        /// DB の取引の前に書く。再試行ごとに発行する識別子・選んだ連番・選ばなかった失敗区間の連番・元にした版
        public var retryID: UUID?
        public var retrySelected: [ChunkSequence]
        public var retryUnselected: [ChunkSequence]
        public var retryBaseVersion: Int?
    }

    /// 型と範囲の検証（SEC-INP-03）。各欄の型は復号の時点で検証済みなので、ここでは欄をまたぐ整合を見る
    public func validated() throws(PersistedDataError) -> MeetingDocument {
        guard formatVersion == Self.currentFormatVersion else { throw .unsupportedFormatVersion(found: formatVersion) }
        guard title.count <= Self.maxTitleLength, !title.unicodeScalars.contains(where: Self.isControl) else {
            throw .invalidValue(field: .title)
        }
        guard totalSamples >= 0 else { throw .invalidValue(field: .sampleRange) }
        guard Self.validGaps(gaps, totalSamples: totalSamples) else { throw .invalidValue(field: .gap) }
        // 例外確定の意図の空白区間は、§6.3 の (c)（起動時は §9 の照合 a2）で gaps に入れた後も同じ規則を満たすこと（検証に
        // 通らない空白区間を meeting.json へ書かない）。意図の中の番号は重複しない。既存と同じ番号はⓑの置き換え（同じ再構築の世代・同じ位置で、
        // 既存に割り込みの識別子があれば同じ識別子の空白区間）だけで、既存にない番号はⓓ-2 の新しい空白区間として足した形で確かめる（ⓑの再構築の空白区間は
        // DB にだけあることがあるので、meeting.json の gaps にあることは求めない）
        let intended = finalizationIntent?.interruptionGaps ?? []
        let validReplacements = intended.allSatisfy { gap in
            // 既存にない番号はⓓ-2 の新しい空白区間か、DB にだけあるⓑの再構築の空白区間。世代と割り込みの識別子の重複は入れた後の一覧（applied）で validGaps が確かめる（既存の空白区間との重複も、gaps が空のときの意図の中どうしの重複も拒否する。世代は会議の中で一意）
            guard let existing = gaps.first(where: { $0.gapNo == gap.gapNo }) else { return true }
            return gap.rebuildGeneration != nil && existing.rebuildGeneration == gap.rebuildGeneration
                && existing.position == gap.position && (existing.interruptionId == nil || existing.interruptionId == gap.interruptionId)
        }
        // 承認で作る・閉じる空白区間の長さと終了時刻は常に「不明」（null。推定値を書かない。§6.3 の①）で、再開したかは①で必ず決まる（null は開いたままの空白区間で、照合 a2 が確定済みの会議に戻してしまう）。記録の識別子も必ず持つ（(c) がこの値で記録を除く）。新しい番号でも置き換えでも同じ
        let closedAsUnknown = intended.allSatisfy { $0.durationMs == nil && $0.endedAt == nil && $0.resumed != nil && $0.interruptionId != nil }
        let intendedNumbers = Set(intended.map(\.gapNo))
        let applied = gaps.filter { !intendedNumbers.contains($0.gapNo) } + intended
        guard closedAsUnknown, intendedNumbers.count == intended.count, validReplacements, Self.validGaps(applied, totalSamples: totalSamples) else {
            throw .invalidValue(field: .gap)
        }
        let validRoutes = routes.allSatisfy { route in
            let format = InputFormat(sampleRate: route.sampleRate, channelCount: route.channelCount)
            return route.samplePosition >= 0 && format != nil
        }
        guard validRoutes else { throw .invalidValue(field: .route) }
        // 排出の完了の印と位置は組で持つ（印が true なら位置がある。印のない間は null）。記録は将来の空白区間なので .gap とする
        let validDrains = pendingInterruptions.allSatisfy { record in
            record.drainFinished == (record.drainedAtSample != nil) && (record.drainedAtSample ?? 0) >= 0
        }
        guard validDrains else { throw .invalidValue(field: .gap) }
        // 欠落の位置は interruption_drain の項目だけが持つ（0 以上）。意図の lossRecord も同じ（LossKind の宣言は保存の実装で書く）
        let validLossPositions = ([lossRecord, finalizationIntent?.lossRecord].compactMap(\.self).flatMap(\.entries)).allSatisfy { entry in
            (entry.kind == .interruptionDrain) == (entry.position != nil) && (entry.position ?? 0) >= 0
        }
        // 未保存の記録の元の範囲は、範囲（range）を持たない lost_unsaved と WAV の行の項目と、行の範囲と並べて持つ invalid_header（inconsistent の連番）だけが持つ（§6.2）。食い違いの印は元の範囲と組。終わりの印は lost_unsaved と、その invalid_header だけ。確かな欠落の区間は lost_unsaved の終わりの印と組で、空でなく、分かっている範囲（range か unsavedRange。どちらもなければ拒否する）の後にある
        let validUnsavedRanges = ([lossRecord, finalizationIntent?.lossRecord].compactMap(\.self).flatMap(\.entries)).allSatisfy { entry in
            let validGap = entry.confirmedGap.map { gap in entry.kind == .lostUnsaved && entry.originalEndUnconfirmed && gap.count > 0 && ((entry.range ?? entry.unsavedRange).map { gap.start >= $0.end } ?? false) } ?? true
            guard validGap, entry.kind == .lostUnsaved || (entry.range != nil && entry.unsavedRange != nil) || !entry.originalEndUnconfirmed else { return false }
            return entry.unsavedRange == nil ? !entry.unsavedRangeConflicted : (entry.range == nil ? [.lostUnsaved, .invalidHeader, .missingFile, .hashMismatch] : [.invalidHeader]).contains(entry.kind)
        }
        // 承認前の長さが不明な欠落の位置も 0 以上（承認で LossEntry.position に写すので、写した後に拒否される値を入口で拒否する）
        guard validLossPositions, validUnsavedRanges, unknownLengthLosses.allSatisfy({ $0.position >= 0 }) else { throw .invalidValue(field: .sampleRange) }
        let runs = [transcription.currentVersion, transcription.currentRun, transcription.retryRun].compactMap(\.self)
        guard runs.allSatisfy({ (1 ... 9999).contains($0) }) else { throw .invalidValue(field: .status) }
        return self
    }

    /// 空白区間の一覧の規則: 番号が 0 以上（DB の gap_no と同じ範囲）で重複せず、位置が総サンプル数の中にあり、長さ（あれば）が
    /// 0 以上で、再構築の世代が Int64.max 以下（DB の列は符号つき 64 ビット）、世代・割り込みの識別子（null は除く）がそれぞれ重複しない（番号の違う 2 つに同じ値を持たせない）。gaps と意図を入れた後の一覧の両方に使う
    private static func validGaps(_ gaps: [GapRecord], totalSamples: Int64) -> Bool {
        let (generations, interruptions) = (gaps.compactMap(\.rebuildGeneration), gaps.compactMap(\.interruptionId))
        return Set(gaps.map(\.gapNo)).count == gaps.count && Set(generations).count == generations.count && Set(interruptions).count == interruptions.count
            && gaps.allSatisfy { $0.gapNo >= 0 && (0 ... totalSamples).contains($0.position) && ($0.durationMs ?? 0) >= 0 && ($0.rebuildGeneration ?? 0) <= UInt64(Int64.max) }
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control
    }
}
```

| 項目 | 規則 |
| --- | --- |
| 日時 | すべて UTC の経過ミリ秒（整数）。`Timestamp` は 2000-01-01〜2100-01-01 の外の値を拒否する。壁時計の値で、表示と記録にだけ使う（INV-08） |
| 空白区間の長さ | 開いている間と、長さが分からない空白（強制終了で開いたままになったもの（§9）と、承認で作る・閉じる長さが分からない中断の空白（§6.3、UD-11））は `null`。推定値で埋めない |
| 経路 | 種別・sample rate・チャンネル数・理由だけ。機器の名前は持たない（[recording.md](recording.md) §8） |
| 未保存の記録 | 元の範囲（`original`）は書き換えない。救済済みのサンプル数（`salvagedCount`）を並べて持つ（§9）。`originalEndUnconfirmed` は元の範囲と組の印で、起動時の救済が `.part` に残っていた分から作った記録だけが true（録音中の `recordUnsaved`・`seal` が書く記録は、Chunk の全体の範囲なので false）。元の範囲と同じく書き換えず、DB と `meeting.json` の間で写すときも範囲とともに写す。突き合わせでは、この印のある範囲の終わりを下限として扱う（§9 の未保存の記録の手順 3。2026-12-28）。`originalRangeConflicted` も元の範囲と組の印で、起動時の照合が、食い違う 2 つの記録の両方を含む範囲を元の範囲にしたとき（§9 の手順 1）だけ true にし、一度付けたら外さない。録音中に書く記録は false。2026-12-25（`originalEndUnconfirmed`）と 2026-12-27（`originalRangeConflicted`）に足した欄で、版 1 のファイルはまだないので、形式の版は上げずに版 1 の定義を変えた |
| 欠落と例外確定の意図 | `LossEntry.position` は `interruption_drain` の項目だけが持ち（0 以上。`validated()` で確かめる）、ほかの種類は `null`。`LossEntry.unsavedRange`（未保存の記録の元の範囲。§6.2）は、`range` が `null` の `lost_unsaved`・`invalid_header`・`missing_file`・`hash_mismatch` の項目と、`range`（行の範囲）と並べて持つ `invalid_header` の項目（`inconsistent` の連番。§6.2。2027-01-02）だけが持つ（`validated()` で確かめる。2026-12-22 に足した欄で、形式の版は上げずに版 1 の定義を変えた）。`LossEntry.unsavedRangeConflicted` が true なのは `unsavedRange` を持つ項目だけである（同じく `validated()` で確かめる。2026-12-27 に足した欄で、版の扱いも同じ）。`LossEntry.originalEndUnconfirmed`（未保存の記録の同名の印の写し。§6.2）が true なのは、`lost_unsaved` の項目と、`range` と `unsavedRange` の両方を持つ `invalid_header` の項目だけである（同じく `validated()` で確かめる。2027-01-01 に足した欄で、版の扱いも同じ）。`LossEntry.confirmedGap`（直後の連番の開始までの、確かな欠落の区間。§6.2）は、`originalEndUnconfirmed` が true の `lost_unsaved` の項目だけが持ち、1 サンプル以上で、`range`（なければ `unsavedRange`）の終わり以後に始まる。どちらの範囲もなければ、比べる終わりがないので拒否する（同じく `validated()` で確かめる。2027-01-02 に足した欄で、版の扱いも同じ）。1 つの連番では 1 項目だけに書く（組み立ての規則。§6.2）。`FinalizationIntentRecord.interruptionGaps` は §6.3 の (c) で、ⓓ-2 の空白区間を新しい `gapNo`（既存の最大の番号の次から、記録の列の順。番号は、同じ位置にある既存の空白区間との発生の順を表さない。時刻の扱いは [export.md](export.md) §8 の「割り込みの行と空白区間の前後」）で足し、ⓑの空白区間は同じ `gapNo`・`rebuildGeneration` の既存の空白区間を置き換える（`gapNo` を重複させない）。**`validated()` は、意図の空白区間を (c) のとおり入れた後の空白区間の一覧も、`gaps` と同じ規則（番号が 0 以上（DB の `gap_no` の `CHECK` と同じ範囲）、位置が総サンプル数の中、長さが 0 以上、再構築の世代が `Int64.max` 以下（DB の `rebuild_generation` は符号つき 64 ビットの整数で、超える値は書けない。2026-12-28）、番号の重複なし、再構築の世代の重複なし、割り込みの識別子（`interruptionId`）の重複なし）で確かめ、意図の中の番号の重複と、既存と同じ番号で再構築の世代か位置が違う空白区間と、入れた後の一覧で番号の違う空白区間と同じ再構築の世代を持つ空白区間（既存の空白区間との重複も、`gaps` が空のときの意図の中どうしの重複も）を拒否する**（起動時の照合 a2 が (c) の続きで、検証に通らない空白区間を `meeting.json` に書かない。2026-12-19。番号の範囲と、意図の中どうしの世代の重複は 2026-12-20）。割り込みの識別子の重複は、番号・位置・世代が違っても、意図のない `gaps` でも拒否する（1 つの割り込みに空白区間は 1 つだけ。[recording.md](recording.md) §5.4。識別子が `null` の空白区間は複数あってよい。2026-12-27）。**既存の空白区間が割り込みの識別子を持つなら、同じ番号の意図の識別子がそれと違うものも拒否する**（(c) は既存の空白区間を意図で置き換えるので、先に関連付いた割り込みとの関連が失われる。重複の検査だけでは見つからない。既存の識別子が `null`（関連付けの前）なら、意図の識別子を問わない。2026-12-28）。**意図の空白区間は、新しい番号のものも既存を置き換えるものも、長さ（`durationMs`）か終了時刻（`endedAt`）が `null` でなければ拒否する**（承認で作る・閉じる空白区間は長さ「不明」だけで、推定値を書かない。§6.3 の①。2026-12-23）。**再開したか（`resumed`）が `null` の意図の空白区間も、新しい番号・置き換えの両方で拒否する**（①で「はい」か「いいえ」に決まる。`null` は開いたままの空白区間で、照合 a2 が DB を作り直して意図から復元すると、確定済みの会議に開いた空白区間が残る。2026-12-24）。**割り込みの記録の識別子（`interruptionId`）が `null` の意図の空白区間も、同じく両方で拒否する**（①は常に記録の識別子を入れる。(c) と照合 a2 はこの識別子で割り込みの記録を除くので、`null` だと、空白区間ができた後も記録が残る。2026-12-27）。承認前の長さが不明な欠落（`unknownLengthLosses`）の `position` も 0 以上を `validated()` で確かめる（承認で `LossEntry.position` に写すので、写した後に拒否される値を入口で拒否し、読めない会議として扱う。2026-12-19）。どちらも 2026-12-13 に足した欄で、版 1 のファイルはまだないので、形式の版は上げずに版 1 の定義を変えた |
| 文字起こし | 現在の版・現在の実行番号・失敗区間の再試行の実行番号（[transcription.md](transcription.md) §7） |
| 割り込みの記録 | `pendingInterruptions` は、空白区間がまだ保存されていない記録を依頼の順に並べて持つ（識別子は重複しない）。保存の actor は、`recordPendingInterruption` の依頼を届いた順に処理し、列の末尾に足す。**後の依頼で先の記録を置き換えない。** 記録を列から除くのは、同じ識別子の空白区間を足す（または再構築の空白区間に関連付ける）書き換えの中だけで、記録の削除と空白区間が 1 つの `meeting.json` の置き換えで同時に永続化される（空白区間がまだ永続化されていない記録は列に残る）。例外として、欠落 `interruption_drain` を作る解消（§9 の照合 g、[recording.md](recording.md) §5.4 の「停止と確定での扱い」のⓒ）では、欠落と空白区間を記録を残したまま先に書き、DB の取引の後に記録だけを除く世代を書く（欠落より先に記録を除かない。§9 の照合 g）。記録を足す前に、同じ識別子の空白区間がすでに永続化済み（その空白区間を含む `meeting.json` の世代を書き終えた。DB の取引が確定しただけでは数えない。DB を作り直すときは `meeting.json` から戻すため。§5）なら、記録を足さない（空白区間が記録を表している）。保存が届いてメモリ上にあるだけ・DB の取引だけが確定した空白区間では足し、その空白区間を含む `meeting.json` の世代の書き込みの完了（最初の試行・再試行のどちらでも）で除いて `meeting.json` の新しい世代を書く。停止の後は、記録が残る間は確定（Barrier の評価）にも例外確定にも進めず、停止の保存の失敗と同じ契機で再試行する（[recording.md](recording.md) §5.4 の「停止と確定での扱い」）。ただし、解消の判定で解消せずに残すと決まった記録（長さが分からない中断）だけが残る場合は、Barrier の不成立の理由にして承認を求め、承認による例外確定で空白区間に置き換えて除く（§6.1・§6.3、UD-11）。再構築の空白区間への関連付けでは、記録を、待つ空白区間の世代（`awaitedRebuildGeneration`）とともに先に列に足して `meeting.json` に書き、その書き込みが済んでから DB の関連付けの取引を行い、取引が確定し、かつ排出の完了の印（`drainFinished`）を含む `meeting.json` の世代を書き終えた後にだけ除く（再構築の空白区間は割り込みより前に開くので、関連付けだけでは排出が済んだことを表さない。印の前に除くと、排出の途中で終了したときに照合 g が欠落 `interruption_drain` を作れない。[recording.md](recording.md) §5.4 の「再構築の途中の割り込み」の③）。録音パイプラインは依頼を 1 本の順序つきの経路で渡す（1 つの消費側が順に `await` する。依頼ごとに独立した `Task` を作らない）ので、届いた順は依頼した順である（[recording.md](recording.md) §5.4 の「書く時点」と同じ規則）。排出の完了の印（`drainFinished`）は、同じ経路で届く `markInterruptionDrained` の依頼で、同じ識別子の記録が列にあるときだけ true にし、その状態の全体から `meeting.json` の新しい世代を書く（それまでに加えた未保存の記録も同じ世代に入る。記録は除かず、置き換えの取引まで、関連付けでは取引の確定と印を含む世代の書き込みの両方が済むまで残す。[recording.md](recording.md) §5.4 の「排出の完了の印」）。2026-12-08 に足した欄で、版 1 のファイルはまだないので、形式の版は上げずに版 1 の定義を変えた。1 件の `pendingInterruption` から列に変えたのは 2026-12-03 で、実装前で版 1 のファイルはまだないので、形式の版は上げずに版 1 の定義を変えた |
| 書き方 | 欄の順序を固定して符号化し（`PersistedJSON.encode`）、世代ごとの一時ファイル（`meeting.json.g{世代 10 桁}.tmp`）に書いて媒体まで同期してから、公開の文脈が世代の順序を確かめて rename で置き換える（§5.1 の「`meeting.json` の世代」。`FileSystem.replaceAtomically` は使わない。§4.1） |
| 読み方 | `PersistedJSON.decode` の後に `validated()` を呼ぶ。欄ごとの型（会議 ID・連番・状態・停止理由・確定方式・日時・範囲）は復号の時点で検証し、`validated()` が欄をまたぐ整合（形式の版、タイトルの長さと制御文字、空白区間の位置が総サンプル数の中にあること、番号の重複、例外確定の意図の空白区間を入れた後の空白区間の一覧も同じ規則を満たすことと、意図の空白区間の長さと終了時刻が null で、再開したかが null でないこと（上の「欠落と例外確定の意図」）、欠落の位置（`lossRecord`・意図の `lossRecord`・`unknownLengthLosses`）が 0 以上であること、割り込みの記録の排出の完了の印と位置が組であること（印が true なら位置があり 0 以上、false なら位置が null））を見る |
| 検証に通らない | `PersistedDataError` を返す。会議は「読めない会議」として一覧に出し、ファイルは削除も上書きもしない（TST-RCV-04。[architecture.md](architecture.md) §8.2 の `unreadable_meeting`） |
| 形式の版 | 知らない版（1 以外）は `unsupportedFormatVersion` で拒否する。欄を足す・意味を変えるときは版を上げ、古い版を読んで新しい版へ書き直す変換を、同じ作業で足す |

書き換える時点は、基本設計 §3.1 のとおり、会議の作成・空白区間の開閉・経路の変更・未保存の記録の追加と解消・停止・確定・文字起こしの開始と完了である（Chunk ごとには書かない）。順序は §5 にある。

### 3.2 ハッシュの記録と削除要求

どちらも DB の外の独立した記録で、**作ったら書き換えない**。形式の版は 1 で、`PersistedJSON` で読み書きする。

| ファイル | 型 | 内容（例） |
| --- | --- | --- |
| `mic/{連番}.sha256.json` | `ChunkHashRecord` | `{"formatVersion":1,"sampleCount":480000,"sequenceNo":7,"sha256":"（小文字の 16 進 64 桁）","startSample":3360000}` |
| `tombstones/{meetingId}` | `Tombstone` | `{"formatVersion":1,"meetingId":"（UUID）","requestedAt":1800000000000}` |

- ハッシュは、WAV ファイル全体（44 バイトのヘッダ + PCM）の SHA-256 である。`SHA256Digest` は小文字の 16 進 64 桁だけを受け付ける。
- ハッシュの記録は、一時ファイル（`{連番}.sha256.json.tmp`）に書いて媒体まで同期し、置換しない rename（§4.1）で公開する。一時ファイルは記録として扱わない。
- **`startSample` は、その Chunk の開始サンプル（会議全体の位置）である。** 記録は WAV とは別のファイルなので、WAV が失われても残る。DB を作り直すとき・DB に行のない WAV を登録するときは、各 Chunk の開始サンプルをこの値で戻す（前の Chunk のファイルから求めない。割り込みの境界の短い Chunk や欠番があると、前の Chunk の終わりは開始位置と一致しない。§9 の照合 d）。実装前なので、形式の版は 1 のまま項目を足した。
- 記録を読むときは、形式の版が 1 で、連番がファイル名と一致することを確かめる。合わない・読めない記録は「読めない記録」として扱い、その Chunk を `invalid` にする。**再計算した値で記録を作り直さない**（基本設計 §3.1）。
- 削除要求は、ファイル名の会議 ID と中身の会議 ID が一致することを確かめる。読めない削除要求は削除せず、ファイル名の会議 ID の削除要求として扱う（消し残しより、削除の続行を優先する。§10）。
- 文字起こしの版のハッシュの記録（`transcript/v{版}.sha256.json`）は [transcription.md](transcription.md) §6 にある。

### 3.3 SQLite の表（移行 1）

移行 1 の表（`Schema.initial`。`CREATE TABLE` の全文）のコード片は、分冊 [storage-sqlite.md](storage-sqlite.md) §2 にある（本書が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう移した。2026-11-29）。決めたことと表ごとの補足は次の表のとおり。

| 決めたこと | 理由 |
| --- | --- |
| すべての表を `STRICT` にする | 列の型に合わない値を SQLite が拒否する（文字列を整数の列に入れられない。Mac 上で確かめた） |
| 日時は整数（UTC の経過ミリ秒） | `meeting.json` と同じ表現にして、作り直しで値が変わらないようにする |
| 列挙型の値（`status`・`file_state`・`reason` など）の一覧を `CHECK` に書かない | 値を足すたびに表を作り直す移行が要るため。値の検証は、読むときに Swift の列挙型への変換で行う（未知の値は `PersistedDataError`） |
| 範囲は `CHECK` に書く（連番・サンプル数・版・実行番号・真偽値） | 型（`ChunkSequence` など）と同じ範囲を、DB の側でも守る |
| `meetings` に、`status = 'recording'` の行だけを対象にした一意索引を置く | 録音中の会議を 2 件にできない（FR-REC-07）。2 件目の登録は一意制約の違反（拡張コード 2067）として返る |
| 子の表は `ON DELETE CASCADE` | 会議の行を消すと、Chunk・競合・未保存・空白区間・経路・欠落・ジョブ・版・計測値の行が同じ取引で消える（§10） |
| 主キーが複合の表は `WITHOUT ROWID` | 主キーの索引がそのまま表になる（追加の索引が要らない） |
| `processing_jobs.sequence_no` は、`merge_transcript` では −1 | 一意キー（会議 ID・実行番号・種類・連番）に `NULL` を入れると、一意にならないため |
| ジョブの「次の実行時刻」の列を持たない | 待ち時間はメモリ上だけで持つ。再起動の後はすぐ実行できる（[transcription.md](transcription.md) §5） |
| 本文（D1・D2）の列がない | 文字起こしの本文はファイルに置く（BD-STO-02、SEC-DAT-07）。`SQLValue` も BLOB と実数を扱わない（§4.2） |

表ごとの補足:

| 表 | 補足 |
| --- | --- |
| `meetings` | `waiting_reason` は文字起こしを待っている理由（[transcription.md](transcription.md) §8）。値 `rebuild_hold` は DB の作り直しの保留（基本設計 §3.1・§8 の手順 2）で、§9 の照合 a が付け、外すのは利用者の再開の指示だけである（[transcription.md](transcription.md) §8.1）。開始条件の評価はこの値を上書きしない。`deletion_requested_at` が DB の中の墓標（§10）。`protection_state` は §8 |
| `audio_chunks` | `sha256` は保存時の値（ハッシュの記録と同じ値）。隔離した書きかけ（`quarantined`）の行は `sha256` が `NULL`、サンプル数が 0。`vad_permille` は VAD の割合を 1,000 倍した整数。`start_sample` が `NULL` の行は開始位置が不明で、登録の時点の `file_state` は `invalid` である（DB に行のない WAV を、開始サンプルを読めるハッシュの記録なしで登録した行。§9 の照合 d と、§4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`）。**その後の起動で WAV がなくなっていれば、照合 e が `start_sample` を `NULL` のまま `file_state` を `missing` にする**（位置の分からない録音のファイルが失われた状態。開始位置を推定で埋めず、`sample_count` は登録の時の値を残す）。行を消さないので、位置の分からない録音があったことと、そのファイルが失われたことの両方が残る。どちらの状態も総サンプル数の計算に使わない |
| `chunk_conflicts` | `kind` は `different_content`（同じ連番で内容の異なる Chunk）・`record_mismatch`（既存のハッシュの記録と合わない。SHA-256 が同じで開始サンプルだけが違う場合を含む。§4.4）・`record_unreadable`（既存の記録が読めない）・`record_missing`（正式名の WAV があり、記録がない）。主キーにより、同じ競合を何度記録しても 1 行である。`incoming_start_sample` は来た Chunk の開始サンプル（`ChunkRow.startSample`。分からない競合は `NULL`）で、調べるための値である。**既存の WAV の位置には使わない**（`incoming_sha256` が WAV と一致しても、来た Chunk の開始サンプルは既存の WAV を元に公開したときの位置の証拠にならない。§4.4 の「開始サンプルの食い違い」。2026-12-20 に、照合 d がこの値で登録する規則をやめた。§9 の d） |
| `unsaved_chunks` | 書き込めずにメモリへ保持した Chunk（§7）。保存に成功したら、Chunk の登録と同じ取引で消す（既存の WAV を開始位置不明で登録した連番では消さず、`.part` を動かす・消す前の取引と、登録の取引の行の挿入の前に、元の範囲を書いて残す（動かす・消す前には `meeting.json` にも書き終える）。§4.4 の「位置の分からない WAV の登録」の③）。`original_end_unconfirmed`・`original_range_conflicted` は §3.1 の `originalEndUnconfirmed`・`originalRangeConflicted` と同じ値で、範囲と同じ取引で書く。`attempt_no` は actor がその記録の書き込みごとに発行する試行の連番で、範囲の更新は `INSERT … ON CONFLICT DO UPDATE … WHERE excluded.attempt_no > unsaved_chunks.attempt_no` で行う（後から完了した古い試行が、新しい範囲を戻さない。§5.1）。**登録で行を消した後も古い試行を拒否するため、試行ごとの接続で並行に行う書き込み（§5.1 の `UnsavedRecordWriter`）は、記録を新しく作るのを、同じ取引の中でその連番の `audio_chunks` の行（登録と同じ取引で作られ、消えない境界）がないときに限る。記録が既にあれば、行があっても更新する**（`INSERT … SELECT … WHERE NOT EXISTS (SELECT 1 FROM audio_chunks WHERE meeting_id = ?1 AND sequence_no = ?2) OR EXISTS (SELECT 1 FROM unsaved_chunks WHERE meeting_id = ?1 AND sequence_no = ?2) ON CONFLICT …`。更新の可否は上の `attempt_no` の比較だけで決まる）。**起動時の照合 f（§9）の書き込みは、`audio_chunks` の条件を付けない別の入口**とし、`MeetingStore` の接続で、手順 2 の書き込みと手順 3 の削除を連番ごとに 1 取引で行う（`attempt_no` の比較は同じ）。c・d の登録で行が先にできているので、条件を付けると、救済済みのサンプル数と印を書けず、`meeting.json` にだけ残る記録（DB を作り直した場合など）を DB に作れない。照合 f は録音を始められるようになる前に行い、前のプロセスの試行は残っていない。**`attempt_no` は、起動の後も DB に残る値より大きい番号から発行する**（照合の c より前に、その会議の記録の最大の値を読んで引き継ぐ。0 から数え直すと、照合の更新も古い試行として拒否される）。2026-12-27 に、SQLite でこの形の更新・挿入・拒否を確かめた |
| `route_events`・`loss_entries` | 番号（`event_no`・`entry_no`）は `meeting.json` の配列の位置。作り直しても同じ行になる。長さが不明な欠落（`interruption_drain`）の行は、`sequence_no` に欠落の直後に来る Chunk の連番（`UnknownLengthLossRecord.followingSequence`）を、`position` に欠落を置いた位置（`UnknownLengthLossRecord.position`）を入れ、範囲を `NULL` にする（ほかの種類の行の `position` は `NULL`）。例外確定で記録を `lossRecord` へ移しても、書き出しの目録が位置を失わない（[export.md](export.md) §4.2）。`unsaved_range_start`・`unsaved_range_count` は `LossEntry.unsavedRange`（§6.2。ない項目は `NULL`）、`unsaved_range_conflicted` は `LossEntry.unsavedRangeConflicted`（ない項目は 0）、`original_end_unconfirmed` は `LossEntry.originalEndUnconfirmed`（ない項目は 0）、`confirmed_gap_start`・`confirmed_gap_count` は `LossEntry.confirmedGap`（ない項目は `NULL`） |
| `discarded_unsaved_chunks` | 例外確定で破棄した未保存 Chunk の連番（`lossRecord.discardedUnsavedSequences`）。例外確定の取引（§6.3 の (b)）で書き、Chunk の登録の取引は、確定済みの会議でこの表にある連番を登録しない（§6.3 の ③）。DB を作り直したときは `meeting.json` の `lossRecord`・`finalizationIntent` から戻す。`loss_entries` の `lost_unsaved`（一部を救済した連番の残りの欠落を含む）とは別に持ち、照合で隔離するのはこの表の連番だけである |
| `meetings` の `finalization_attempt_id`・`finalization_document_pending` | 例外確定の試行の識別子と、取引の後に `meeting.json` の置き換えが済んでいない印（§6.3）。照合 a2 は、DB が残っていれば、この識別子が `meeting.json` の意図と同じかで取引の成否を決める |
| `transcript_versions` | `integrity` は `valid`・`corrupt`・`invalid`（[transcription.md](transcription.md) §6）。`engine` はエンジンの識別名（本文ではない） |
| `usage_metrics` | 計測値の名前は閉じた列挙型で、値は整数（ミリ秒・件数・割合の 1,000 倍）。会議を消すと一緒に消える |

### 3.4 接続と移行

`Migrator`（版の読み取りと移行の適用）のコード片は、分冊 [storage-sqlite.md](storage-sqlite.md) §4 にある（本書が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう移した。2026-12-13）。決めたことは次の表のとおり。

| 項目 | 設計 |
| --- | --- |
| 接続 | 1 本だけ。`MeetingStore`（actor）が持つ（§4.2）。読み取り専用の別の接続は作らない（削除の後の切り詰めを、ほかの接続に妨げられないため。§10） |
| 開くときのフラグ | `READWRITE`・`CREATE`・`FULLMUTEX`・`EXRESCODE`（拡張コードを返す）・`FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION` |
| PRAGMA | `journal_mode = WAL`、`foreign_keys = ON`、`synchronous = FULL`、`fullfsync = ON`、`secure_delete = ON`（開いた直後に毎回設定する） |
| 取引の耐久性 | WAL の `synchronous = FULL` は、コミットのたびに WAL を同期する（電源断でも確定済みの取引を失わない）。`fullfsync = ON` で、その同期を `F_FULLFSYNC` にする（既定は off。off の `fsync` は媒体まで書き出すとは限らず、`F_FULLFSYNC` で置き換える `meeting.json` より弱い）。`fullfsync` が on なら `checkpoint_fullfsync` は意味を持たない。こうして §5 の「①DB の取引 → ②`meeting.json`」の順で、②を公開した時点で①は媒体にある（電源断の後に `meeting.json` が DB より新しくなり、§9 の手順 4 が新しい `meeting.json` を古い DB の状態で書き直すことを防ぐ）。出典: [SQLite: PRAGMA synchronous・fullfsync・checkpoint_fullfsync](https://sqlite.org/pragma.html)（確認日 2026-11-29） |
| 版の記録 | `schema_version`（適用済みの番号と適用日時）。`PRAGMA user_version` は使わない |
| 番号 | 1 から連番。**いちど出荷した移行の中身は変えない。** 変更は新しい番号の移行として足す |
| 適用 | 番号順に、1 つの移行を 1 取引で適用する。途中で失敗したら、その移行は取り消される |
| 移行の前の複製 | 既存の DB（版が 1 以上）に移行を当てる直前に、`SQLiteConnection.backup(to:)`（オンラインバックアップ API）で `db/minutes.sqlite.premigration`（`StorageLayout.migrationBackup`）を作る。古い複製があれば先に消す（1 世代だけ残す。NFR-MNT-05）。`sqlite3_backup_step` が `SQLITE_DONE` を返し、`sqlite3_backup_finish` が成功したことを確かめてから移行を始める |
| 知らない新しい版 | DB の版がアプリの知る最新より新しければ、`database_corrupt` を返す。呼び出し側は §3.5 の「壊れた DB」と同じく退避して作り直す（古いビルドを入れ直した場合。ファイルから作り直せる。INV-10） |

### 3.5 壊れた DB

| 順 | 処理 |
| --- | --- |
| 1 | **保護データを読めるかを先に確かめる**（`DeviceConditionsProviding.current()`）。読めない間（端末の再起動後・最初のロック解除の前）は DB を開かず、読めるようになった通知を待ってから手順 2 へ進む。**この間の失敗で DB を退避しない** |
| 2 | DB を開く。開けたら `PRAGMA quick_check` を実行する（`passesQuickCheck()`） |
| 3 | 開けない・検査に通らない・移行が `database_corrupt` を返した場合は、基本設計 §3.3 の順で退避する: ①`db/rebuild-pending` を原子的に作り、ファイルと `db/` を同期する → ②DB と `-wal`・`-shm` を `quarantine/` へ移す（名前は `minutes-{退避の時刻の経過ミリ秒}.sqlite`。`StorageLayout.quarantinedDatabase(at:)`。置換しない rename） → ③新しい DB を作って移行 1 を適用する |
| 4 | §9 の照合で、全会議を作り直す。完了したら印を消す（条件は §9 の手順 2） |

- 開けない理由が容量不足（`disk_full`）・権限（`permission_denied`）の場合は退避しない。DB は壊れていないので、理由を表示して起動を止める（退避しても新しい DB を作れない）。退避するのは、種類が `database_corrupt` の場合と、検査に通らない場合だけである。
- 退避した DB には D3 が入っている。保存ルートの下に置き、会議を削除するときにファイルごと消す（§10 の手順 5）。

---

## 4. ファイル操作・SQLite ラッパー・Chunk の保存

満たす要件: FR-SAV-01・03、NFR-REL-04、SEC-INT-01、SEC-INP-03、SEC-LOG-04、TST-GEN-04 ／ 決定: BD-STO-01・03・07

### 4.1 ファイル操作

```swift
/// ファイル操作（注入点）。本番は PosixFileSystem、テストは FaultInjectingFileSystem（指定した段で失敗させる）。
/// どの操作も、失敗を StorageFailure（分類・段・errno）で返す。パスと OS の説明文は返さない
public protocol FileSystem: Sendable {
    /// 新しいファイルを作って書く。すでにあれば alreadyExists
    func create(_ url: URL, contents: [UInt8], stage: StorageStage) throws(StorageFailure)
    /// 末尾に追記する
    func append(_ bytes: [UInt8], to url: URL) throws(StorageFailure)
    /// offset の位置から上書きする（WAV ヘッダの書き換え）
    func overwrite(_ bytes: [UInt8], at offset: Int64, in url: URL) throws(StorageFailure)
    func truncate(_ url: URL, to size: Int64) throws(StorageFailure)
    /// ファイルの内容を記憶域まで書き出す。durable が真なら媒体まで（F_FULLFSYNC）
    func synchronize(_ url: URL, durable: Bool) throws(StorageFailure)
    func synchronizeDirectory(_ url: URL) throws(StorageFailure)
    func read(_ url: URL) throws(StorageFailure) -> [UInt8]
    func size(of url: URL) throws(StorageFailure) -> Int64
    /// 移動先がすでにあれば失敗する rename（alreadyExists）。置き換えない
    func renameExclusive(from source: URL, to destination: URL) throws(StorageFailure)
    /// 移動先があれば原子的に置き換える rename（rename(2)）。段階 3 の再試行の .part.new で .part を置き換えるときだけ使う
    func renameReplacing(from source: URL, to destination: URL) throws(StorageFailure)
    /// 一時ファイルに書いて同期し、rename で置き換える（meeting.json 用）
    func replaceAtomically(_ url: URL, contents: [UInt8]) throws(StorageFailure)
    func remove(_ url: URL) throws(StorageFailure)
    func exists(_ url: URL) -> Bool
    /// ディレクトリの直下の名前（昇順）。なければ空
    func names(in directory: URL) throws(StorageFailure) -> [String]
}

public enum ErrnoMapping {
    /// errno から保存の失敗の分類へ（値は Darwin の errno.h のもの）
    public static func kind(for code: Int32) -> StorageFailureKind {
        switch code {
        case 28, 69: .diskFull // ENOSPC・EDQUOT
        case 1, 13: .permissionDenied // EPERM・EACCES
        case 17: .alreadyExists // EEXIST
        case 2: .notFound // ENOENT
        default: .ioError
        }
    }
}
```

本番の実装（`MinutesStorage/Files/PosixFileSystem.swift`）は POSIX の呼び出しだけを使い、状態を持たない（操作のたびに開いて閉じる）。要点は次の 4 つである。

```swift
    public func create(_ url: URL, contents: [UInt8], stage: StorageStage) throws(StorageFailure) {
        let descriptor = try open(url, O_WRONLY | O_CREAT | O_EXCL, stage)
        defer { Darwin.close(descriptor) }
        // 新しいファイルは必ず「最初のロック解除まで」の保護クラスにする（保管への切り替えは §8）
        try FileAttributes.setProtection(.untilFirstUnlock, at: url)
        try write(contents, to: descriptor, at: nil, stage)
    }
```

```swift
    public func synchronize(_ url: URL, durable: Bool) throws(StorageFailure) {
        let descriptor = try open(url, O_RDONLY, .sync)
        defer { Darwin.close(descriptor) }
        // durable: 媒体まで書き出す（F_FULLFSYNC）。そうでなければ fsync
        let result = durable ? fcntl(descriptor, F_FULLFSYNC) : fsync(descriptor)
        guard result != -1 else { throw Self.failure(.sync) }
    }
```

```swift
    public func renameExclusive(from source: URL, to destination: URL) throws(StorageFailure) {
        // RENAME_EXCL: 移動先があれば EEXIST で失敗し、何も変えない
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw Self.failure(.rename) }
    }

    public func replaceAtomically(_ url: URL, contents: [UInt8]) throws(StorageFailure) {
        let temporary = url.appendingPathExtension("tmp")
        // 前回の途中で残った一時ファイルは、ここで消してから作り直す
        if exists(temporary) {
            try remove(temporary)
        }
        try create(temporary, contents: contents, stage: .writeMeetingJSON)
        try synchronize(temporary, durable: true)
        guard rename(temporary.path, url.path) == 0 else { throw Self.failure(.rename) }
        try synchronizeDirectory(url.deletingLastPathComponent())
    }
```

| 決めたこと | 内容 |
| --- | --- |
| 置換しない rename | `renamex_np` の `RENAME_EXCL` を使う。移動先があれば `EEXIST` で失敗し、どちらのファイルも変えない（Mac 上で確かめた）。`FileManager` の移動は使わない（失敗を errno で分類できないため） |
| 新しいファイルの作成 | `O_CREAT` と `O_EXCL` を付けて作る（既存のファイルを上書きしない）。作った直後に保護クラス「最初のロック解除まで」を付けてから、中身を書く。新しいファイルを作るのは処理中（`open`）の会議と、DB・墓標・書き出しの一時領域だけなので、作成時の保護クラスは常にこの 1 つである（保管への切り替えは §8） |
| 開き方 | すべて `O_NOFOLLOW`（シンボリックリンクをたどらない）と `O_CLOEXEC` を付ける。権限は `0600` |
| 同期 | `synchronize(_:durable:)` の `durable` が偽なら `fsync`、真なら `F_FULLFSYNC`（媒体まで書き出す）。ディレクトリは `fsync` |
| 原子的な置き換え | `replaceAtomically` は、`{名前}.tmp` に書いて `F_FULLFSYNC` し、`rename` で置き換え、ディレクトリを同期する（`db/rebuild-pending`・削除要求に使う）。`meeting.json` には使わない（一時ファイルの名前が世代ごとに別で、公開の文脈が世代の順序を守るため。§5.1 の「`meeting.json` の世代」）。前回の途中で残った一時ファイルは、作る前に消す |
| 書きかけの扱い | `.part` は追記のたびに開いて閉じる。ファイルの記述子を持ち続けない（保存の actor が持つ状態を減らし、ロックや強制終了の後に開いたままの記述子を残さない） |
| 失敗の値 | `StorageFailure`（種類・段・errno）。パスと OS の説明文は持たない（SEC-LOG-04） |

errno から種類への写像（`ErrnoMapping`）:

| errno | 種類（`StorageFailureKind`） |
| --- | --- |
| `ENOSPC`（28）・`EDQUOT`（69） | `disk_full` |
| `EPERM`（1）・`EACCES`（13） | `permission_denied`。保護データを読めない間（`isProtectedDataAvailable` が偽）に起きたものは、`MeetingStore` が `protected_data_unavailable` に読み替える |
| `EEXIST`（17） | `already_exists` |
| `ENOENT`（2） | `not_found` |
| そのほか | `io_error` |

### 4.2 SQLite のラッパー

`SQLiteConnection` のコード片（接続・束縛・取引・結果コードの分類）は、分冊 [storage-sqlite.md](storage-sqlite.md) §1 にある（本書が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう移した。2026-11-29）。決めたことは次の表のとおり。

| 決めたこと | 内容 |
| --- | --- |
| SQL の引数は `StaticString` | 実行時に作った文字列を SQL として渡せない（ビルドできない）。値は `SQLValue` の束縛でしか渡せないので、文字列の連結で SQL を作る余地がない（SEC-INP-03） |
| 値の型 | 整数・文字列・`NULL` の 3 つ。BLOB と実数は扱わない（本文と音声を DB に入れる経路を作らない） |
| 文字列の寿命 | 束縛は `SQLITE_TRANSIENT`（SQLite が複製する）。Swift の文字列の寿命に依存しない |
| 取引 | `transaction` は `BEGIN IMMEDIATE` で始め、中の処理が失敗したら取り消して、その失敗をそのまま返す |
| エラー | 拡張コードを `osCode` に入れ、下位 8 bit で種類に分ける。**`sqlite3_errmsg` は読まない**（制約の違反の説明に値が含まれうる） |
| 並行性 | `SQLiteConnection` は `Sendable` ではない。`MeetingStore`（actor）が作って持ち、外へ渡さない。`@unchecked Sendable` は付けていない（Swift 6 の検査で、actor の外へ渡すコードはビルドできない） |
| そのほかの操作 | `passesQuickCheck()`（起動時の検査）、`checkpointTruncate()`（削除の後の WAL の切り詰め。§10）、`backup(to:)`（移行の前の複製。§3.4） |

結果コードの写像: `SQLITE_CONSTRAINT` → `constraint_violation`、`SQLITE_BUSY`・`SQLITE_LOCKED` → `database_busy`、`SQLITE_CORRUPT`・`SQLITE_NOTADB` → `database_corrupt`、`SQLITE_FULL` → `disk_full`、`SQLITE_PERM`・`SQLITE_AUTH`・`SQLITE_READONLY` → `permission_denied`、そのほか → `io_error`。

### 4.3 保存の入口と同期の周期

手順（`MinutesApplication`）は `MinutesStorage` を参照できないので、保存の入口は Domain の protocol として切る（[architecture.md](architecture.md) §2.1）。録音が使う入口は次の `ChunkStoring` である。

```swift
/// 書きかけファイルの同期の周期（BD-STO-07）。追記したサンプル数で数え、タイマーを使わない（INV-08）。
/// 書きかけファイル（会議と連番）ごとに 1 つ持つ（§4.4 の MeetingStore.cadences）
public struct SyncCadence: Equatable, Sendable {
    /// 80,000 サンプル = 5 秒分（設計値）
    public let intervalSamples: Int
    private var sinceLastSync = 0

    public init(intervalSamples: Int = 80000) {
        self.intervalSamples = max(1, intervalSamples)
    }

    /// 追記のたびに呼ぶ。真を返したら同期する
    public mutating func shouldSynchronize(afterAppending sampleCount: Int) -> Bool {
        sinceLastSync += sampleCount
        guard sinceLastSync >= intervalSamples else { return false }
        sinceLastSync = 0
        return true
    }
}

/// 録音パイプラインと確定の手順が使う、Chunk の保存の入口（注入点）。
/// 本番は MeetingStore（MinutesStorage）、テストは InMemoryChunkStore
public protocol ChunkStoring: Sendable {
    /// 書きかけファイルへ追記する。なければ仮のヘッダを書いて作る。appendNumber は Chunk ごとに呼んだ順の番号（0 から。§4.4 の「追記と確定の順序」）。
    /// 先に届いて控えた番号も、自分の番号の書き込みの結果が決まるまで戻らず、その番号の結果を返す（ほかの番号の結果を返さない）
    func appendPart(meeting: MeetingID, sequence: ChunkSequence, appendNumber: Int, samples: [Int16]) async throws(StorageFailure)
    /// Chunk を確定する。同じ Chunk を何度渡しても、保存される結果は 1 つである。lastAppendNumber までの追記の処理を待つ（同じ節）
    func seal(meeting: MeetingID, chunk: AssembledChunk, voice: VADResult, lastAppendNumber: Int?) async throws(StorageFailure) -> SealOutcome
    /// 書き込めずにメモリへ保持し始めた Chunk を、未保存の記録に残す
    func recordUnsaved(
        meeting: MeetingID, chunk: AssembledChunk, cause: StorageFailureKind,
    ) async throws(StorageFailure)
}
```

| protocol（Domain） | 使う手順 | 内容 | 定義 |
| --- | --- | --- | --- |
| `ChunkStoring` | 録音・確定 | 書きかけへの追記、Chunk の確定、未保存の記録 | 上のコード |
| `MeetingRecordStoring` | 録音・確定・復旧・削除 | 会議の作成、状態の保存、空白区間・経路・確定の記録、Chunk の検査、一覧 | §5 の表（シグネチャは保存の実装で確定する） |
| `JobStoring`・`TranscriptStoring` | 文字起こし | ジョブの状態、結果ファイル、版 | [transcription.md](transcription.md) §5・§6 |
| `ExportSource` | 書き出し | 書き出す Chunk と版の読み出し | [export.md](export.md) §3 |

本番の実装はすべて `MeetingStore`（1 つの actor）で、テストの差し替えは `MinutesTestSupport` のメモリ上の実装（`InMemoryChunkStore` など）である。`MinutesStorageTests` は、本物の `MeetingStore` を一時ディレクトリで動かす。

| 項目 | 設計値 | 根拠 |
| --- | --- | --- |
| 追記 | 取り出しのたび（約 100 ms 分。[architecture.md](architecture.md) §7.2） | プロセスの終了（強制終了・クラッシュ）で失うのを、リングバッファと取り出し 1 回分に抑える（BD-STO-03） |
| 途中の同期 | 80,000 サンプル（5 秒分）を追記するたびに `fsync` | 電源断・OS のクラッシュで失うのを約 5 秒に抑える。**サンプル数で数え、タイマーを使わない**（BD-STO-07、INV-08） |
| 確定時の同期 | ヘッダの書き換えの後に `F_FULLFSYNC`。ハッシュの記録も `F_FULLFSYNC` | 正式名で公開する前に、媒体まで書き出す |

損失の上限は目標であり、保証値ではない（基本設計 §4。要件の上限は 1 Chunk = 30 秒のまま。TST-RCV-01・TST-DEV-05 で実測する）。

### 4.4 Chunk の確定

同じ連番の既存のファイルとの突き合わせは、純粋関数 `SealDecision.decide` で決める。

```swift
/// 同じ連番のハッシュの記録の状態
public enum ExistingHashRecord: Equatable, Sendable {
    case none
    /// 記録の SHA-256 と開始サンプル（§3.2。位置は記録の値を正とする）
    case readable(SHA256Digest, startSample: Int64)
    /// 形式の検証に通らない・読めない。書き換えない（再計算した値で作り直さない）
    case unreadable

    public var digest: SHA256Digest? {
        if case let .readable(digest, _) = self { digest } else { nil }
    }

    public var startSample: Int64? {
        if case let .readable(_, startSample) = self { startSample } else { nil }
    }
}

/// 確定しようとする Chunk と、同じ連番の既存のファイルの突き合わせ（FR-SAV-03）。純粋関数で、I/O を持たない
public enum SealDecision: Equatable, Sendable {
    /// 正式名へ置換しない rename をして登録する。writeHashRecord が真なら、先にハッシュの記録を作る
    case publish(writeHashRecord: Bool)
    /// 既存のハッシュの記録と合わない。記録は書き換えず、rename して hash_mismatch として登録し、競合を記録する
    case publishAsMismatch
    /// 正式名の WAV がなく、記録が読めない。記録は書き換えず、rename して invalid として登録し、競合を記録する
    case publishAsUnverifiable
    /// 同じ内容の正式名の WAV と、読める記録がある。DB に行がなければ既存を（記録の開始サンプルで）登録し、新しい方を破棄する
    case discardDuplicate(registerExisting: Bool)
    /// 同じ内容の正式名の WAV があり、記録が読めない。記録も WAV も書き換えない。
    /// DB に行がなければ既存を invalid で登録し（あれば行を変えない）、競合を記録して新しい方を破棄する
    case discardDuplicateUnverifiable(registerExisting: Bool)
    /// 正式名の WAV があり、記録がない。.part から記録を作らない。既存を invalid にし、新しい方を競合の版として隔離する
    case quarantineWithoutRecord
    /// 内容の異なる正式名の WAV と、記録（読める・読めない）がある。既存を残し、新しい方を競合の版として隔離する
    case quarantineConflict

    /// incoming: 書きかけファイルを読み直して計算した値
    /// record: 同じ連番のハッシュの記録の状態
    /// existingChunk: 同じ連番の正式名のファイルを読み直して計算した値（なければ nil）
    public static func decide(
        incoming: SHA256Digest,
        record: ExistingHashRecord,
        existingChunk: SHA256Digest?,
        hasRow: Bool,
    ) -> SealDecision {
        guard let existingChunk else {
            switch record {
            case .none: return .publish(writeHashRecord: true)
            case let .readable(digest, _): return digest == incoming ? .publish(writeHashRecord: false) : .publishAsMismatch
            case .unreadable: return .publishAsUnverifiable
            }
        }
        switch record {
        case .none:
            return .quarantineWithoutRecord
        case .readable:
            return existingChunk == incoming ? .discardDuplicate(registerExisting: !hasRow) : .quarantineConflict
        case .unreadable:
            return existingChunk == incoming ? .discardDuplicateUnverifiable(registerExisting: !hasRow) : .quarantineConflict
        }
    }
}
```

| 正式名の WAV | ハッシュの記録 | 判定 | 結果 |
| --- | --- | --- | --- |
| ない | ない | 記録を作る → 公開 → 登録（`present`） | `saved` |
| ない | ある・一致 | 記録の作成を省く → 公開 → 登録（`present`。開始サンプルは記録の値） | `saved`（開始サンプルの食い違いは `saved_with_mismatch`） |
| ない | ある・不一致 | 記録を書き換えない → 公開 → 登録（`hash_mismatch`）→ 競合 `record_mismatch` を記録 | `saved_with_mismatch` |
| ない | ある・読めない | 記録を書き換えない → 公開 → 登録（`invalid`）→ 競合 `record_unreadable` を記録 | `saved_with_mismatch` |
| ある（内容によらない） | ない | **`.part` から記録を作らない**（作ると、照合できない既存の WAV の連番に `.part` の記録が付く）。DB に行がなければ来た Chunk の元の範囲を未保存の記録に残し、同じ取引で競合 `record_missing` を記録（元の範囲は下の「位置の分からない WAV の登録」の③のとおり、`meeting.json` にも書き終えてから隔離へ進む。来た Chunk の開始サンプルを `incoming_start_sample` に残す（調べるための値で、既存の WAV の位置には使わない）。隔離の rename より前）→ 新しい方を `quarantine/conflict-…` へ移す（隔離の中でも同じ競合を記録する。主キーで 1 行）→ 既存の WAV を `invalid` にする（DB に行がなければ開始位置を不明（`start_sample` が `NULL`）として `invalid` で登録し、あれば `invalid` に更新する。登録する行のサンプル数・ハッシュは来た Chunk ではなく残った WAV の値で、同じ連番の未保存の記録は消さずに残す（下の「位置の分からない WAV の登録」）。隔離が済んでから行い、隔離に失敗したら登録・保留をせずに失敗を返す。そのときも確定は止まる: 行があれば既存の WAV は Barrier の順 4（記録がない）で `invalid` として数えられ、行がなければ `seal` の失敗で PCM が未保存として残るので Barrier は通らず、再起動の後は照合 d が `invalid` で登録する。基本設計 §4 の「既存のハッシュの記録」①）。**競合の記録の後・登録の前に終了した・失敗した場合**（隔離の rename の後で、隔離の中の競合の記録の前を含む）も、照合 d は開始位置を不明として登録し、照合 f は先に残した元の範囲を `positionUnverified` とする（終了しなかった場合と同じ位置・同じ元の範囲。既存の WAV が来た Chunk と同じ内容でも、来た Chunk の開始サンプルは既存の WAV を元に公開したときの位置の証拠にならない（同じ内容で位置だけが違う再試行がありうる。下の「開始サンプルの食い違い」）） | `conflict_quarantined` |
| ある・同じ内容 | ある・読める | 新しい方を破棄 → DB に行がなければ既存を**記録の開始サンプルで**登録（状態は、既存のハッシュと記録の照合で決める: 一致なら `present`、不一致なら `hash_mismatch`） | `saved`（開始サンプルの食い違いは `saved_with_mismatch`） |
| ある・同じ内容 | ある・読めない | **記録も既存の WAV も書き換えない**（公開しない）。DB に行がなければ来た Chunk の元の範囲を未保存の記録に残し（下の③。`meeting.json` にも書き終えてから破棄へ進む）、同じ取引で競合 `record_unreadable` を記録（来た Chunk の開始サンプルを `incoming_start_sample` に残す。調べるための値で、位置には使わない）→ 新しい方を破棄（同じ内容なので、音声を失わない）→ DB に行がなければ既存を開始位置不明（`start_sample` が `NULL`）・`invalid` で登録し（同じ内容でも元の公開の位置は分からない。この前に終了しても照合 d が同じ行を作る。同じ連番の未保存の記録は消さずに残す。下の「位置の分からない WAV の登録」）、行があれば変えない（登録した時点で照合済みの行で、記録の破損は読むときの検証と Barrier の検査で検出する） | `saved_with_mismatch` |
| ある・異なる内容 | ある（読める・読めない） | **記録を作らない・書き換えない。** 既存を残す → 新しい方を `quarantine/conflict-…` へ移す → 競合 `different_content` を記録 | `conflict_quarantined` |

**開始サンプルの食い違い**（記録が読めて SHA-256 が来た Chunk と同じで、記録の `startSample` だけが来た Chunk の開始サンプルと違う）: 位置は記録の値を正とする。記録は最初の確定で作って書き換えない独立の記録で（NS-S-04）、DB を作り直すときも記録の位置で戻すので（照合の d）、来た Chunk の値で登録すると、DB と記録の位置が食い違う。そこで、記録・既存の WAV は変えず、行は記録の開始サンプルで登録し（行があれば変えない）、競合 `record_mismatch`（既存の記録の SHA-256 を添える）を記録して `saved_with_mismatch` を返す。音声は同じ内容なので失わない。記録・WAV・行の位置はそろっているので、Barrier の不成立の理由にはしない（食い違いは競合の記録とログで調べる）。SHA-256 が違う場合は、位置によらず上の表の「不一致」の扱いになる。

`saved_with_mismatch` と `conflict_quarantined` でも、書き込み自体は成功している。メモリ上の PCM は解放し、未保存の件数に数えない（基本設計 §4）。既存の WAV を開始位置不明で登録した場合も同じだが、未保存の記録は残る（下の「位置の分からない WAV の登録」）。**ただし、例外確定の①の後で登録を保留した場合は、どの行でも上の結果ではなく `registration_held` を返し、PCM を解放しない**（§4.4 の「登録の保留」・§6.3 の (b)）。`hash_mismatch`・`invalid` の行は Barrier の不成立の理由になり、確定待ちで利用者に示す（§6）。

手順（`MeetingStore`）:

```swift
    public func appendPart(meeting: MeetingID, sequence: ChunkSequence, appendNumber: Int, samples: [Int16]) async throws(StorageFailure) {
        let key = ChunkKey(meeting: meeting, sequence: sequence)
        let part = layout.partFile(meeting, sequence)
        // .part へは番号の順にだけ書く（表の後の「追記と確定の順序」）。admitAppend は、捨てる番号では .discarded、先に届いた後の
        // 番号では PCM を控えて .waiting、上端の次の番号では自分の番号を先頭に、控えのうち続いてそろった番号を順に .ready で返す。
        // 書き込みを止めた後の番号は .stopped（止めた原因の失敗。書かない）
        switch admitAppend(key, appendNumber, samples) {
        case .discarded:
            return
        case let .stopped(failure):
            throw failure
        case .waiting:
            // 控えただけで成功として戻らない。自分の番号が書けた・失敗した・書かずに済んだものに数えられるまで待ち、その結果を返す
            try await awaitOwnAppend(key, appendNumber).get()
        case let .ready(run):
            for (number, pcm) in run {
                let result: Result<Void, StorageFailure>
                do {
                    if !files.exists(part) { try files.create(part, contents: WAVHeader.provisional(), stage: .createFile) }
                    try files.append(ChunkHasher.bytes(of: pcm), to: part)
                    // 周期は書きかけファイルごとに数える（下の cadences）
                    if cadences[key, default: SyncCadence()].shouldSynchronize(afterAppending: pcm.count) { try files.synchronize(part, durable: false) }
                    result = .success(())
                } catch {
                    result = .failure(error)
                }
                // 処理済みに数えて待つ確定を再開し、控えの番号ならその呼び出しの待ちをこの結果で再開する。失敗なら .part への
                // 書き込みを止め、残りの控えを書かずに同じ失敗で再開する（endAppend）
                endAppend(key, number, result: result)
                if number == appendNumber { try result.get() }
                if case .failure = result { break }
            }
        }
    }

    /// 確定中の印の鍵（会議と連番）
    struct ChunkKey: Hashable, Sendable {
        let meeting: MeetingID
        let sequence: ChunkSequence
    }

    /// 確定のファイル操作（actor の外で動く。下の ChunkFileWork）。files と同じ FileSystem を持つ
    private let work: ChunkFileWork

    /// 確定中の Chunk（会議と連番）。同じ連番の確定を重ねない（下の seal の冒頭と endSealing）。追記の番号の状態と admitAppend・endAppend・awaitAppends は §4.4 の表の後の「追記と確定の順序」（保存の実装で書く）
    private var sealing: Set<ChunkKey> = []
    /// 同じ連番の確定の待ち。取り消された待ちだけを外せるよう、nextSealWaiter から順に発行した番号を付ける（下の waitForSeal）
    private var sealWaiters: [ChunkKey: [(token: Int, continuation: CheckedContinuation<Void, Never>)]] = [:]
    private var nextSealWaiter = 0

    /// 書きかけファイルごとの同期の周期（§4.3）。確定では、その連番の分だけを外す（下の seal）。
    /// 1 つを共有して確定で数え直すと、古い連番の確定（重複した確定の待ち明けを含む）が、次の連番の追記で
    /// たまった数を 0 に戻し、次の同期が約 80,000 サンプルより遅れるため
    private var cadences: [ChunkKey: SyncCadence] = [:]

    /// 削除中の会議（メモリ上の削除中の印。§10 の手順 0 で付ける）。会議ごとの発行済みの I/O の一覧（基本設計 §9）は
    /// beginIssuedIO・endIssuedIO で出し入れし、§10 の手順 1 は一覧が空になるまで待つ
    private var deletingMeetings: Set<MeetingID> = []
    /// 削除中の印の、actor の外の I/O から読める写し。deletingMeetings と同じメソッドの中（中断点を挟まない）で立て・外す
    private let deletionGate = DeletionGate()
    /// 例外確定の①で固定してから (b) の成否が決まるまでの会議ごとの保留した登録（§6.3）。①で空の列を入れ、(c)・(d) で外す
    private var heldRegistrations: [MeetingID: [ChunkRegistration]] = [:]

    /// retainingUnsavedRecord: 起動時の書きかけの救済（§9）では true。どの分岐でも同じ連番の未保存の記録を消さない
    /// （照合の f が、救済した範囲を元の範囲と比べてから消す）。下の register(_:conflict:existing:) もこの値を
    /// ChunkTable.register へ渡す。
    /// ファイルの書き込み・同期・読み直し・rename（work の @concurrent の関数）は actor の外で行い、await の間に
    /// actor はほかのメッセージ（追記・未保存の記録・空白区間・割り込みの記録・スナップショット）を処理する。
    /// 判定・SQLite・メモリ上の状態は actor の中で行う（表の後の「actor の外の I/O」）
    public func seal(
        meeting: MeetingID, chunk: AssembledChunk, voice: VADResult, lastAppendNumber: Int?, retainingUnsavedRecord: Bool = false,
    ) async throws(StorageFailure) -> SealOutcome {
        let key = ChunkKey(meeting: meeting, sequence: chunk.sequence)
        // 同じ連番の確定が進行中なら、その完了（成功・失敗）を待ってから、判定を最初からやり直す。待ちの間に Task が取り消されたら、
        // 前の確定の完了を待たずに失敗を返す（確定中の印と発行済みの I/O を立てず、awaitAppends に進まない。下の waitForSeal）
        while sealing.contains(key) {
            try await waitForSeal(key)
        }
        sealing.insert(key)
        defer { endSealing(key) }
        // 確定の全体（最初のファイル操作から登録・後始末まで）を、会議の発行済みの I/O の一覧に 1 件として載せる。
        // 削除（§10 の手順 1）はこの 1 件が外れるまで手順 2 へ進まないので、確定の途中のファイル操作と削除の消去が重ならない
        let issued = beginIssuedIO(meeting)
        defer { endIssuedIO(issued) }
        // 削除中を確かめ、捨てる上限を立ててから lastAppendNumber までの追記を待ち、待ち明けに確かめ直す。その後に、この連番の周期だけを外す（ほかの連番の周期には触れない）。待ちは上限（appendSettleTimeoutMs）か Task の取り消しで打ち切って失敗を返す。上の defer が確定中の印と発行済みの I/O を外し、呼び出し側は PCM を未保存として保持する（表の後の「追記と確定の順序」）
        try await awaitAppends(key, through: lastAppendNumber, meeting: meeting)
        cadences[key] = nil
        let part = layout.partFile(meeting, chunk.sequence)
        let published = layout.chunk(meeting, chunk.sequence)
        // 印の確認から actor の外の I/O が始まるまでにも削除が始まりうる。work の I/O（completePart・publishRecord・publish・remove）は始める時点で deletionGate を確かめる
        let incoming = try await work.completePart(part, samples: chunk.samples, meeting: meeting, gate: deletionGate)
        // await の間に削除が始まりうる。戻るたびに、次のファイル操作・登録を始める前に削除中の印を確かめ直す（以下同じ）
        try rejectIfDeleting(meeting)
        var row = ChunkRow(
            meeting: meeting, sequence: chunk.sequence, startSample: chunk.startSample,
            sampleCount: chunk.samples.count, byteCount: Int64(WAVHeader.byteCount + chunk.samples.count * 2),
            digest: incoming, voice: voice, fileState: .present,
        )
        // 既存の WAV を開始位置不明で登録するときに残す元の範囲。同じ連番の未保存の記録がない場合だけ使う（記録があればその範囲を残す）。
        // .part を動かす・消す前の書き込み（recordConflictPreservingRange）には、起動時の救済でも渡す（救済では、終わりが確かめられていない印を付ける）。登録には救済では渡さない（照合の f が扱う）
        let originalRange = SampleRange(start: row.startSample, count: Int64(row.sampleCount))
        let registeredRange = retainingUnsavedRecord ? nil : originalRange
        let record = try await work.readRecord(layout, meeting, chunk.sequence)
        try rejectIfDeleting(meeting)
        // 正式名の WAV の有無を、記録の状態によらず先に確かめる（読めない記録でも、既存の WAV を置き換えない）
        let existingChunk = try await work.inspectIfExists(published)
        try rejectIfDeleting(meeting)
        // ここから actor の中: DB の行を読んで判定する（同じ連番の確定は重ならないので、判定と rename の間に割り込まない）
        let decision = try SealDecision.decide(
            incoming: incoming, record: record, existingChunk: existingChunk?.digest, hasRow: hasRow(row),
        )
        // 位置は記録の開始サンプルを正とする（§3.2。記録は書き換えない）。同じ内容の記録と位置だけが違えば、記録の位置で登録して
        // 競合 record_mismatch を残す（下の表の「開始サンプルの食い違い」）
        let startConflict = record.digest == incoming && record.startSample != row.startSample
        if startConflict, let recorded = record.startSample { row.startSample = recorded }
        switch decision {
        case let .publish(writeHashRecord):
            if writeHashRecord {
                try await work.publishRecord(layout, row, digest: incoming, gate: deletionGate)
                try rejectIfDeleting(meeting)
            }
            try await work.publish(part, as: published, meeting: meeting, gate: deletionGate)
            try rejectIfDeleting(meeting)
            return try register(row, conflict: startConflict ? .recordMismatch : nil, existing: startConflict ? record.digest : nil)
        case .publishAsMismatch:
            try await work.publish(part, as: published, meeting: meeting, gate: deletionGate)
            try rejectIfDeleting(meeting)
            row.fileState = .hashMismatch
            return try register(row, conflict: .recordMismatch, existing: record.digest)
        case .publishAsUnverifiable:
            // 読めない記録は書き換えない。正式名の WAV はないので公開し、照合できないものとして invalid にする
            try await work.publish(part, as: published, meeting: meeting, gate: deletionGate)
            try rejectIfDeleting(meeting)
            row.fileState = .invalid
            return try register(row, conflict: .recordUnreadable, existing: nil)
        case let .discardDuplicateUnverifiable(registerExisting):
            // 記録も既存の WAV も書き換えない。競合を記録して新しい方を破棄してから、行がなければ既存を開始位置不明・invalid で登録する（行が
            // あれば変えない）。同じ内容でも、来た Chunk の開始サンプルは既存の WAV の元の公開の位置の証拠にならない（照合 d（§9）と同じ行）
            row.fileState = .invalid
            let now = Timestamp(clock.now())
            // .part を消す前に、元の範囲（行がない場合だけ）と競合を DB の 1 取引で残し、範囲を含む meeting.json の公開の完了まで待つ
            // （消した後・登録の前に終了し、次の起動で DB を作り直しても範囲を失わない。表の後の「位置の分からない WAV の登録」の③）
            try await recordConflictPreservingRange(row, kind: .recordUnreadable, existing: nil, range: registerExisting ? originalRange : nil, endUnconfirmed: retainingUnsavedRecord, at: now)
            try rejectIfDeleting(meeting)
            try await work.remove(part, meeting: meeting, gate: deletionGate)
            try rejectIfDeleting(meeting)
            // 未保存の記録は消さず、記録の元の範囲（なければ registeredRange）を同じ取引で残す（表の後の「位置の分からない WAV の登録」）。
            // 直接 ChunkTable.register を呼ばない。registerOrHold は分岐の最後に置き、後に await も失敗しうる処理も置かない（§4.4 の「登録の保留」）
            let held = registerExisting
                ? try registerOrHold(.registerWithUnknownStart(row, preserving: registeredRange), at: now) == .held
                : false
            return held ? .registrationHeld : .savedWithMismatch
        case .quarantineWithoutRecord:
            // .part から記録を作らない。新しい方の隔離（競合の記録まで）が済んでから、既存の WAV を invalid にする（行がなければ開始位置不明で登録）
            // 隔離の rename の前に、元の範囲（行がない場合だけ）と競合 record_missing を DB に、範囲は meeting.json にも残す（隔離した後は救済の対象に
            // ならず、登録の前に終了すると範囲を失うため。quarantine の中の競合の記録は主キーで同じ 1 行）。来た Chunk の開始サンプルは
            // 既存の WAV の位置に使わない（内容が同じでも元の公開の位置の証拠にならない。隔離の後・登録の前に終了しても照合 d（§9）と同じ行）
            row.fileState = .invalid
            let range = try hasRow(row) ? nil : originalRange
            try await recordConflictPreservingRange(
                row, kind: .recordMissing, existing: existingChunk?.digest, range: range, endUnconfirmed: retainingUnsavedRecord, at: Timestamp(clock.now()),
            )
            try rejectIfDeleting(meeting)
            let outcome = try await quarantine(part, row: row, incoming: incoming, existing: existingChunk?.digest, kind: .recordMissing)
            // 行のサンプル数・バイト数・ハッシュは残った WAV（surviving）の値、総サンプル数は来た Chunk（row）の終わりで決める
            let registration = ChunkRegistration.registerOrMarkInvalid(row, surviving: existingChunk, preserving: registeredRange)
            let held = try registerOrHold(registration, at: Timestamp(clock.now())) == .held
            return held ? .registrationHeld : outcome
        case let .discardDuplicate(registerExisting):
            let now = Timestamp(clock.now())
            if startConflict {
                try ChunkTable.recordConflict(row, kind: .recordMismatch, existing: record.digest, at: now, in: connection)
            }
            try await work.remove(part, meeting: meeting, gate: deletionGate)
            try rejectIfDeleting(meeting)
            var held = false
            if registerExisting {
                // 既存のファイルの状態は、読み直したハッシュと記録の照合で決める。位置は記録の開始サンプル（上で row に入れた）
                row.fileState = record.digest == nil || record.digest == incoming ? .present : .hashMismatch
                held = try registerOrHold(.register(row, retainingUnsavedRecord: retainingUnsavedRecord), at: now) == .held
            } else if !retainingUnsavedRecord {
                // 行があり登録を省く再試行でも、保存は済んでいるので同じ連番の未保存の記録を消す。救済の経路では消さない
                // （行の WAV の範囲と未保存の記録の元の範囲を照合の f で比べ、失われた末尾を求めてから消す）
                try ChunkTable.removeUnsavedRecord(row, in: connection)
            }
            if held { return .registrationHeld }
            return startConflict ? .savedWithMismatch : .saved
        case .quarantineConflict:
            return try await quarantine(part, row: row, incoming: incoming, existing: existingChunk?.digest, kind: .differentContent)
        }
    }

    /// 削除中の印（基本設計 §9。§10 の手順 0 で付け、削除を中止したら外す）があれば、ファイルと DB に触れずに失敗として返す。
    /// seal は冒頭と、actor の外の I/O（await）から戻るたびに呼ぶ。印を確かめてから次の操作を始めるまでの間に await を挟まない
    /// （actor の中では削除の開始と交互に進まないので、確かめた後に始めた操作は削除の開始より前に始まったものになる）
    private func rejectIfDeleting(_ meeting: MeetingID) throws(StorageFailure) {
        if deletingMeetings.contains(meeting) { throw StorageFailure.rejectedForDeletion }
    }

    /// 確定中の印を外し、同じ連番の確定を待っているものを再開する（成功・失敗のどちらでも呼ぶ）
    private func endSealing(_ key: ChunkKey) {
        sealing.remove(key)
        for waiter in sealWaiters.removeValue(forKey: key) ?? [] {
            waiter.continuation.resume()
        }
    }

    /// 同じ連番の確定の完了を待つ（endSealing が再開する）。取り消されたら自分の待ちだけを外して再開し、失敗を返す。
    /// onCancel は actor の外で同期的に呼ばれるので、actor へ移ってから外す（cancelSealWait）。待ちに載せる前に取り消されていれば
    /// 載せずにすぐ再開する。外しと endSealing はどちらも actor の中で一覧から除いてから再開するので、1 つの待ちを 2 回再開しない
    private func waitForSeal(_ key: ChunkKey) async throws(StorageFailure) {
        let token = nextSealWaiter
        nextSealWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { sealWaiters[key, default: []].append((token, continuation)) }
            }
        } onCancel: {
            Task { await self.cancelSealWait(key, token: token) }
        }
        // 待ち明けでも、取り消されていれば次の確定を始めない（awaitAppends の打ち切りと同じ失敗。種類と段は保存の実装で決める。§15）
        if Task.isCancelled { throw StorageFailure.sealAborted }
    }

    /// 取り消された待ちを一覧から外して再開する。endSealing が先に再開して一覧にないなら何もしない
    private func cancelSealWait(_ key: ChunkKey, token: Int) {
        guard let index = sealWaiters[key]?.firstIndex(where: { $0.token == token }) else { return }
        sealWaiters[key]?.remove(at: index).continuation.resume()
    }

    /// 既存の正式名の Chunk を残し、新しい方を競合の版として隔離して記録する
    private func quarantine(
        _ part: URL, row: ChunkRow, incoming: SHA256Digest, existing: SHA256Digest?, kind: ChunkConflictKind,
    ) async throws(StorageFailure) -> SealOutcome {
        let prefix = String(incoming.description.prefix(16))
        guard let destination = layout.conflictingChunk(row.meeting, row.sequence, digestPrefix: prefix) else {
            throw StorageFailure(kind: .invalidPath, stage: .rename)
        }
        // 同じ内容の競合の版をすでに隔離していれば、新しい方を破棄する
        let alreadyQuarantined = await work.exists(destination)
        // 有無の確認の await の間に削除が始まりうる。.part の削除・隔離の rename を始める前に確かめ直す
        try rejectIfDeleting(row.meeting)
        if alreadyQuarantined {
            try await work.remove(part, meeting: row.meeting, gate: deletionGate)
        } else {
            try await work.publish(part, as: destination, meeting: row.meeting, gate: deletionGate)
        }
        try rejectIfDeleting(row.meeting)
        let now = Timestamp(clock.now())
        try ChunkTable.recordConflict(row, kind: kind, existing: existing, at: now, in: connection)
        return .conflictQuarantined
    }
```

```swift
/// 同じ連番の正式名の WAV を読み直した値。その WAV を登録する行には、来た Chunk の値ではなくこの値を入れる
struct ExistingChunk: Equatable, Sendable {
    let digest: SHA256Digest
    let byteCount: Int64
    /// ヘッダが検証（§6.1 の順 3）に通らなければ nil（来た Chunk のサンプル数で補わない。§15）
    let sampleCount: Int?
}

/// Chunk の確定のファイル操作（書き込み・同期・読み直し・rename）。状態を持たず、@concurrent の関数は actor の外
/// （汎用の実行器）で動く。MeetingStore は `work` としてこの値を持ち、判定・SQLite・メモリ上の状態は actor の中に残す。
/// I/O が止まっても、MeetingStore のほかのメッセージを止めない
struct ChunkFileWork: Sendable {
    let files: any FileSystem

    /// 書きかけファイルを完全な Chunk にする: ヘッダを書き直し、媒体まで同期し、読み直してメモリ上の内容と照合する。
    /// 書きかけの PCM がメモリ上の内容と違う（追記に失敗していた・途中までしかない）場合は、既存の .part を切り詰めも
    /// 上書きもせず、メモリ上の PCM から .part.new を作って同期・照合し、できてから .part を置き換える（基本設計 §4）
    @concurrent
    func completePart(
        _ part: URL, samples: [Int16], meeting: MeetingID, gate: DeletionGate,
    ) async throws(StorageFailure) -> SHA256Digest {
        // actor の外で I/O を始める時点で削除中の印を確かめる（削除の開始の後に、ファイルに触れて削除を遅らせない）
        try gate.rejectIfDeleting(meeting)
        let expected = ChunkHasher.fileImage(of: samples)
        let header = AudioConstants.wavHeaderBytes
        if files.exists(part) {
            // 先に PCM を比べる。合うときだけ既存の .part のヘッダ（追記中の仮の値）を書き換える
            if try files.read(part).dropFirst(header).elementsEqual(expected.dropFirst(header)) {
                try files.overwrite(WAVHeader.encode(sampleCount: samples.count), at: 0, in: part)
            } else {
                let replacement = part.appendingPathExtension("new")
                // 前の試行が残した .part.new は、同じ内容で作り直す（.part は残したまま）
                if files.exists(replacement) {
                    try files.remove(replacement)
                }
                try files.create(replacement, contents: expected, stage: .createFile)
                try files.synchronize(replacement, durable: true)
                guard try files.read(replacement) == expected else {
                    throw StorageFailure(kind: .verificationMismatch, stage: .readBack)
                }
                // 完全な .part.new ができてから、rename で .part を原子的に置き換える
                try files.renameReplacing(from: replacement, to: part)
            }
        } else {
            try files.create(part, contents: expected, stage: .createFile)
        }
        try files.synchronize(part, durable: true)
        // ヘッダと PCM を連結した全体で照合する（PCM だけでは照合しない）
        guard try files.read(part) == expected, let digest = ChunkHasher.digest(of: expected) else {
            throw StorageFailure(kind: .verificationMismatch, stage: .readBack)
        }
        return digest
    }

    /// 置換しない rename で公開し、ディレクトリを同期する。I/O を始める時点で削除中の印を確かめる（completePart と同じ）
    @concurrent
    func publish(_ source: URL, as destination: URL, meeting: MeetingID, gate: DeletionGate) async throws(StorageFailure) {
        try gate.rejectIfDeleting(meeting)
        try files.renameExclusive(from: source, to: destination)
        try files.synchronizeDirectory(destination.deletingLastPathComponent())
    }

    /// ファイルがあれば全体を読んで、SHA-256・大きさと、検証に通ったヘッダのサンプル数を返す。なければ nil
    @concurrent
    func inspectIfExists(_ url: URL) async throws(StorageFailure) -> ExistingChunk? {
        guard files.exists(url) else { return nil }
        let image = try files.read(url)
        guard let digest = ChunkHasher.digest(of: image) else { return nil }
        var sampleCount: Int?
        let header = Array(image.prefix(WAVHeader.byteCount))
        if case let .success(count) = WAVHeader.validate(header: header, fileSize: Int64(image.count)) { sampleCount = count }
        return ExistingChunk(digest: digest, byteCount: Int64(image.count), sampleCount: sampleCount)
    }

    @concurrent
    func exists(_ url: URL) async -> Bool {
        files.exists(url)
    }

    @concurrent
    func remove(_ url: URL, meeting: MeetingID, gate: DeletionGate) async throws(StorageFailure) {
        try gate.rejectIfDeleting(meeting)
        try files.remove(url)
    }

    // readRecord（ハッシュの記録の読み取り。§3.2）と publishRecord（表の手順 5。最初の I/O の前に gate.rejectIfDeleting(row.meeting)）も、同じく @concurrent の関数としてここに置く
}
```

Chunk の登録（1 取引）:

`MeetingStore` は、例外確定の①で破棄の対象を固定してから (b) の成否が決まるまで、その会議についてこの取引を発行しない（§6.3 の「①の後の登録」。ファイルの保存の後の登録を保留の一覧に積む）。

`ChunkTable.register`（登録・総サンプル数の更新・未保存の記録の削除の 1 取引）と `ChunkTable.removeUnsavedRecord` のコード片は、分冊 [storage-sqlite.md](storage-sqlite.md) §3 にある（本書が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう移した。2026-12-12）。

| 順 | 処理 | 段（`StorageStage`） | ここで失敗・終了した場合 |
| --- | --- | --- | --- |
| 1 | `.part` の PCM をメモリ上の内容と比べ、合えば `.part` のヘッダを最終のヘッダに書き換える。違う場合は、**既存の `.part` を切り詰めも上書きもせず**、メモリ上の PCM から `.part.new` を作って媒体まで同期し、読み直して照合してから、rename で `.part` を置き換える。`.part` がない場合は、メモリ上の PCM から `.part` を作る | `rewrite_header`・`create_file`・`sync`・`read_back`・`rename` | `.part` が残る（または、ない）。`.part.new` が残っても、`.part` の音声は失われない。再試行で同じ手順をやり直す（残った `.part.new` は作り直す）。再試行の前に終了した場合は、起動時の照合 c が `.part` と `.part.new` を突き合わせる（§9） |
| 2 | `.part` を媒体まで同期する | `sync` | 同上 |
| 3 | `.part` の全体を読み直し、「最終のヘッダ + メモリ上の PCM」と照合する。合わなければ `verification_mismatch` | `read_back` | 同上 |
| 4 | 同じ連番のハッシュの記録・正式名の WAV・DB の行を調べ、`SealDecision.decide` で扱いを決める | `read_back`・`register` | 同上 |
| 5 | （記録を作る場合）一時ファイルに書いて同期し、置換しない rename で公開、ディレクトリを同期。記録には連番・開始サンプル・サンプル数・SHA-256 を書く（§3.2）。**前の試行が rename の前に失敗して `{連番}.sha256.json.tmp` が残っていても、プロセスの中の再試行が一時ファイルの作成で失敗しないようにする:** 作る前に残った一時ファイルを消すか、残ったものと衝突しない名前の一時ファイルを使う（どちらにするかは実装で決める。どちらでも、一時ファイルは記録として扱わず、起動時の照合の b で消す） | `write_hash_record`・`sync`・`rename`・`sync_directory` | `.part` と記録が残る。再試行では「記録あり・一致」になる |
| 6 | `.part` を正式名へ置換しない rename、ディレクトリを同期 | `rename`・`sync_directory` | rename の前なら 5 と同じ。後なら正式名の WAV と記録がある → 再試行では「WAV あり・同じ内容」になる |
| 7 | Chunk の登録・総サンプル数の更新・未保存の記録の削除（1 取引）。起動時の書きかけの救済（§9）では未保存の記録を消さない（`retainingUnsavedRecord: true`）。既存の WAV を開始位置不明で登録する分岐では、どの経路でも消さない（下の「位置の分からない WAV の登録」） | `register` | 正式名の WAV と記録がある。再試行、または起動時の照合（§9）で登録される |

- **正式名のファイルは、常に完全な Chunk である**（FR-SAV-01）。書きかけは `.part` の名前でしか存在しない。手順 1〜7 のどこで失敗しても、正式名のファイルは「ない」か「完全」のどちらかになる（各段で失敗を注入して確かめた。§12.3）。
- 同じ Chunk を何度確定しても、ファイルは 1 つ、行は 1 つである（FR-SAV-03、INV-05）。
- 照合は、ヘッダと PCM を連結した**ファイルの全体**で行う。PCM だけでは照合しない（ヘッダの書き損じを見逃さないため）。
- **actor の外の I/O:** `seal` は、手順 1〜3 と手順 5・6 のファイル操作（書き込み・`F_FULLFSYNC`・読み直し・rename・ディレクトリの同期）と、手順 4 のファイルの読み取りを `ChunkFileWork` の `@concurrent` の関数で actor の外で行う。I/O が止まっても、その `await` の間に actor はほかのメッセージ（`appendPart`・`recordUnsaved`・空白区間と割り込みの記録の永続化・書き出しのスナップショット・確定の評価）を処理する。手順 4 の判定（DB の行を読む）・手順 7 の登録・メモリ上の状態の更新は、I/O から戻った後に actor の中で行う（`appendPart` は、取り出しのたびの小さな追記で、従来どおり actor の中で行う）。
- **重なった確定:** `await` で actor が再入するので、同じ（会議・連番）の確定は確定中の印（`sealing`）で重ねない。後から来た確定は、前の確定の完了（成功・失敗）を待ってから、手順 1 から判定をやり直す（同じ Chunk を何度確定しても結果は 1 つ。前の確定が登録を済ませていれば「行あり」の分岐になる）。待ちの間に後から来た確定の Task が取り消されたら、前の確定の完了を待たずに待ちを外して失敗を返し、確定中の印を立てず新しい確定を始めない（呼び出し側は PCM を未保存として保持する。`waitForSeal`）。これで、同じ連番について手順 4 の判定と手順 6 の rename の間に別の確定が割り込まない。違う連番の確定は、別のファイルと別の行を使うので並んで進んでよい（DB の取引は actor の中で 1 つずつ行う）。それでも rename が `already_exists` で失敗した場合（アプリの外からファイルが置かれたなど）は、最後の防御として失敗を返し、再試行で手順 4 からやり直す。**追記と確定の順序:** 録音パイプラインは、Chunk ごとに `appendPart` を呼ぶ順に 0 から番号（`appendNumber`）を付け、`seal` にはその Chunk で最後に `appendPart` を呼んだ番号（`lastAppendNumber`。1 つも呼んでいなければ `nil`。起動時の救済（§9）も `nil`）を渡す（[recording.md](recording.md) §4.4）。保存の actor は Chunk ごと（会議と連番）に、0 から途切れずに処理し終えた番号の上端（0 番も済んでいなければ -1）と、上端の次より先に届いた番号の控え（番号と PCM）と、確定が受け付けた最後の番号（捨てる上限）と、`.part` への書き込みを止めたかの印を持つ。**`.part` へは番号の順にだけ書く:** `appendPart` の呼び出しが、録音パイプラインの呼んだ順に保存の actor へ届くとは限らない（番号 k より先に k + 1 が届くことがある）。届いた順に書くと `.part` の中で音声の順が入れ替わり、確定の前にプロセスが終わると、起動時の救済（§9）が `.part` を先頭から読んで、入れ替わった順のまま救済する。そこで `admitAppend` は、上端の次でない番号を `.part` に書かずに PCM ごと控えて `.waiting` を返し（済んだものに数えない）、上端の次の番号が届いたら、その番号と、控えのうちそれに続いて途切れずにそろった番号を、番号の順に `.ready` で返す（返した控えは `endAppend` まで控えに残す）。`appendPart` は返された順に書く。**各呼び出しは、自分の番号の書き込みの結果を返す:** 控えた呼び出しは成功として先に戻らず、自分の番号の結果が決まるまで待つ（`awaitOwnAppend`。Chunk と番号ごとの継続を、`sealWaiters` と同じく保存の実装で書く）。その番号を書いた呼び出しが、`endAppend` で書き込みの結果をその待ちへ渡して再開する（ある番号の書き込みの失敗を、別の番号の呼び出しへ投げない）。書き込みを止めた後の控えの番号は止めた原因の失敗で、`awaitAppends` の打ち切りで済んだものに数えた番号と削除で捨てた番号は、それぞれの失敗（種類と段は保存の実装で決める）で、書かずに再開する。待ちは Task の取り消しでは外さない。再開は次のどれかで必ず起きる: 前の番号の呼び出しが届いて書かれる・書き込みを止める、その Chunk の確定の `awaitAppends` が上限で打ち切る、会議を削除する。録音パイプラインは組み立て中の Chunk を境界・割り込み・停止で必ず確定する（[recording.md](recording.md) §4.4）ので、前の番号が届かなくても確定か削除が後に来て、待ちを残さない（プロセスが終われば待ちも消える）。番号を順に `await` して呼ぶ呼び出し側では、控えは起きず待ちもない。**書き込みに失敗したら、その Chunk の `.part` への書き込みを止める:** `endAppend` が印を立てて控えの PCM を捨て、印の後は、控えの番号と後から届く番号を書かずに済んだものに数え、止めた原因の失敗を返す（控えの番号は待ちの再開で、後から届く番号は `admitAppend` の `.stopped` で）（上端は番号が途切れずにそろったところまで進む。`appendPart` が失敗で抜けても、返した残りの番号は控えに残っているので上端は止まらない）。失敗した番号の後に書くと、欠けた分を詰めた音声を、救済が続いた音声として読むためである。これで `.part` は常に、0 番から途切れずに書けた番号の先頭の部分になり、救済は番号の順の音声だけを読む（書き込みを止めた後の分は、確定の前にプロセスが終わると、追記していない音声と同じく失われる。未保存の記録がある連番では、照合の f（§9）が失った末尾を元の範囲から求める。確定ではメモリ上の PCM から書き直す（手順 1）ので、確定までプロセスが続けば音声を失わない）。**追記の完了は番号ごとに数え、処理した最大の番号では判定しない:** 最大の番号で判定すると、k の処理の前に確定が `.part` を読み、その後に k が `.part` を変える。`seal` は、確定中の印を立てて削除中を確かめた後、`cadences` を外す前に、捨てる上限を `lastAppendNumber`（`nil` なら -1）にしてから、`lastAppendNumber` までのすべての番号の追記の処理を待ち（`awaitAppends`。上端が `lastAppendNumber` 以上になるまで）、待ち明けに削除中を確かめ直してから `work.completePart` を呼ぶ。追記の処理は、成功・失敗のどちらでも済んだものに数え、上端を進め、待つ確定を再開する（`endAppend`。順に届けば控えは空のまま。失敗を数えないと、失敗した追記を待って確定が止まり、確定中の印と発行済みの I/O の一覧を持ったまま削除（§10 の手順 1）と Barrier を止める）。**待ちは打ち切る:** `awaitAppends` は、上限（`StorageTuning.appendSettleTimeoutMs`。5 秒の設計値。注入した `Scheduler` で測る）を過ぎた場合と、`seal` を呼んだ Task が取り消された場合に、待ちの一覧からその確定を外し（後で上端が進んでも 2 度再開しない）、上端を `lastAppendNumber` まで進めて、まだ届いていない番号と控えを済んだものに数え（控えの PCM を捨て、`.part` への書き込みを止める）、失敗を返す（種類と段は `rejectedForDeletion` と同じく保存の実装で決める。§15）。`seal` の `defer` が確定中の印と発行済みの I/O の一覧から外すので、同じ連番の再試行と削除（§10 の手順 1）を止めたままにしない。呼び出し側は、ほかの確定の失敗と同じく PCM を未保存として保持し（§7 の段階 3）、再試行は待たずに進んで、メモリ上の PCM から書き直す（手順 1）。`appendPart` は、捨てる上限より大きい番号の追記と、上端以下の番号の追記（打ち切りで済んだものに数えた番号が後から届いた場合）を、`.part` を作らず・書かず・周期にも数えずに捨て、ログに記録して正常に戻る（`admitAppend` の `.discarded`。捨てた番号は済んだ番号に数えない。上限より後・上端以下なので待ちに関わらない。その番号の音声は確定がメモリ上の PCM から書くので、追記の失敗としては返さない）。確定の書き上げ（手順 1〜3）の途中に後の追記が `.part` を変えず、公開（rename）の後に `.part` を作り直して正式名の WAV の隣に孤立した書きかけを残さないためである。捨てる上限は、確定が失敗して後で再試行する場合も公開の後も外さず、その会議の確定か削除まで残す（Chunk ごとに整数 2 つと印 1 つと、順の入れ替わりで先に届いた番号の控え。控えは上端が追いつくと空になる）。
- **確定中の Chunk の見え方:** 手順 7 の登録が済むまで、確定中の Chunk は保存済みに現れない。書き出しのスナップショット（[export.md](export.md) §3.4）と Barrier（§6）では、録音パイプラインがメモリに保持している未登録の Chunk（`inFlight`）として扱う（保存済みと未保存の両方には現れない）。確定中の Chunk の I/O は、削除（§10 の手順 1）が上限まで完了を待つ「発行済みの永続化の I/O」に含める。**確定の全体**（最初のファイル操作から登録・後始末まで）を一覧の 1 件として載せ、`seal` が戻るまで外さない（個々の I/O が戻っても外さない。削除が手順 2 へ進んだ後に、同じ確定の次のファイル操作が始まらないため）。冒頭と、actor の外の I/O（`await`）から戻るたびに、次のファイル操作（ハッシュの記録・正式名への rename・`.part` の削除・隔離）・判定・登録の前に削除中の印を確かめ（`rejectIfDeleting`）、印があれば DB とファイルに触れずに失敗として返す（`await` の間に削除が始まりうるため）。**ファイルを変える `ChunkFileWork` の関数（`completePart`・`publishRecord`・`publish`・`remove`）は、actor の外で I/O を始める時点でも削除中の印を確かめる**（呼び出し側が会議と `DeletionGate` を渡す。`seal` の各分岐（`.publishAsMismatch`・`.publishAsUnverifiable` を含む）と `quarantine` も同じ。`DeletionGate` は `deletingMeetings` の写しで、actor の外から同期的に読めるよう `Synchronization.Mutex` で会議の集合を守る `Sendable` の `final class`。操作は印の設定・解除と `rejectIfDeleting(_:)` だけ。§10 の手順 0 の印の設定・削除の中止での解除と同じメソッドの中で立て・外す）。actor の中の確認の後・作業の開始の前に削除が始まった場合に、`.part`・記録・正式名の WAV に触れず、削除を待たせない。
- **登録の保留:** `seal` のどの分岐の登録（`publish` 系の `register(_:conflict:existing:)`、`discardDuplicate`・`discardDuplicateUnverifiable` の既存の WAV の登録、`quarantineWithoutRecord` の `registerOrMarkInvalid`）も、`await` から戻った後は `registerOrHold` を通す。**`registerOrHold` は各分岐の最後の操作にする:** `.part` の削除・隔離・競合の記録を先に済ませて成功を待ち（`register(_:conflict:existing:)` の中も競合の記録を先にする）、`registerOrHold` の後には `await` も失敗しうる処理も置かない。保留と `registrationHeld` の戻りは actor の同じ実行の中で起き（その間に (c)・(d) が保留を解かない）、保留したまま `seal` が失敗を返すこともない（失敗を返した Chunk の保留が後で解けて通知が届くことがない）。例外確定の①で固定してから (b) の成否が決まるまでは取引を発行せず保留し、(c) で ③ の規則に従って拒否・登録し、(d) で発行する（§6.3）。`registerOrHold(_:at:)` は Chunk の登録の取引（`audio_chunks` への書き込み）の唯一の入口で、`heldRegistrations` にその会議の列があれば（①で空の列を入れ、(c)・(d) で外す）取引を発行せずに列の末尾に積んで `.held` を返し、なければ発行して `.issued` を返す。**保留した場合、`seal` はどの分岐でも（`register(_:conflict:existing:)` を通る `publish` 系、`discardDuplicate`・`discardDuplicateUnverifiable`・`quarantineWithoutRecord`）`saved`・`savedWithMismatch`・`conflictQuarantined` ではなく `registrationHeld` を返す**（ファイルの保存は済んだが、登録の成否は例外確定の (b) の結果まで決まらないことを示す）。呼び出し側（`RecordingService`）の PCM の扱いは結果ごとに次のとおり: ①`saved`・`savedWithMismatch`・`conflictQuarantined` は、上の確定の判定の表の後の規則のとおり、その Chunk のメモリ上の PCM を解放する。②`registrationHeld` は PCM を解放せず、未保存の件数からも外さない（§6.3 の (b) の「決まるまで PCM を解放しない」と同じ）。保留は (c)・(d) で次のとおり解ける: (c) の成功では、§6.3 の (c) が破棄の対象の PCM を解放し、保留した登録を ③ の規則で拒否・登録する（拒否された連番の PCM は破棄として解放し、`discarded_unsaved_chunks` にない連番は登録の取引の成功の後に解放する）。(d) の失敗では、保留した登録の取引を発行し、取引が成功した Chunk の PCM だけを解放する（失敗した Chunk は PCM と未保存の記録を残し、通常の再試行に戻す）。どちらの場合も、`MeetingStore` は解けた連番と結果を、`seal` の戻り値と同じ形（`saved`・`savedWithMismatch`・失敗）で呼び出し側へ通知する（通知の経路は `ChunkStoring` にまだなく、シグネチャは保存の実装で決める。§15）。**届く順:** 通知は `seal` の戻り値と別の経路で届くので、呼び出し側は順を仮定しない。`RecordingService` は通知を会議と連番で対応付け、その連番の `seal` の戻りを待っている間に届いた通知は控えて、`registrationHeld` が戻った後に適用する（戻りの前に通知で PCM を解放しない）。**同じ連番の試行を重ねない（決定）:** `RecordingService` は、ある連番の `seal` が戻るまで（確定の待機を上限で打ち切った後も、遅れた戻りが届くまで）と、`registrationHeld` が戻った後はその連番の通知を適用するまで、その連番の新しい `seal`（段階 3 の再試行を含む）を始めない（その機会には飛ばし、PCM を保持したまま次の機会に回す。基本設計 §4 の、発行済みの書き込みが戻るまで再試行を始めない規則と同じ形）。そのため保留しうる試行は連番ごとにいつも 1 つで、`heldRegistrations` に同じ会議の同じ連番が 2 件入らず、会議と連番で通知とその試行が 1 対 1 に対応する（先の試行の通知が後の試行の結果を変えたり、後の試行の PCM を解放したりしない）。試行ごとの識別子は持たせない（試行を重ねないので要らない。保留した Chunk のファイルは保存済みで、重ねて `seal` を呼んでも登録は保留のままで得るものがない）。通知を適用した後は、結果が失敗なら通常の再試行に戻す。**(c)・(d) は、同じ会議の進行中の `seal` を待たない**（`seal` のファイルの I/O には時間の上限がなく、待つと例外確定が止まる）: 解いた時点で `registerOrHold` に届いていない `seal` は、届いたときに列がないので取引を通常どおり発行し（(c) の後は ③ の規則が取引の中で拒否する）、結果を戻り値で返す（通知しない）。`ChunkRegistration` は、行と取引の種類（`register`（`retainingUnsavedRecord` つき）・`registerWithUnknownStart`・`registerOrMarkInvalid`（この 2 つは未保存の記録として残す元の範囲つき。後者は残った WAV の値も持つ））を持つ値で、`issue(at:in:)` が対応する `ChunkTable` の取引を 1 つ発行する。競合の記録（`recordConflict`・`recordConflictPreservingRange`）は `audio_chunks` に書かないので保留しない。
- **位置の分からない WAV の登録**（`seal` の経路）**:** 正式名の WAV に行もハッシュの記録（読めるもの）もないときに、既存の WAV を登録する経路は 2 つある。`ChunkTable.registerOrMarkInvalid`（`quarantineWithoutRecord`）は、1 取引で、行がなければ開始位置を不明として `invalid` で登録し（`start_sample` は `NULL`）、行があれば `file_state` を `invalid` に更新する。`ChunkRegistration.registerWithUnknownStart`（`discardDuplicateUnverifiable`）は、行がないときだけ同じ行を作る。どちらの行も照合 d（§9）と同じで、来た Chunk の開始サンプルは既存の WAV の位置の証拠にならないので使わない（2026-12-20）。行を作る取引では、次の 3 つを守る（2026-12-23）: ①**総サンプル数は来た Chunk の終わりで上げる**（`MAX`。開始サンプル + 来た Chunk のサンプル数）。総サンプル数は録音した位置の最大値で、来た Chunk の範囲は録音パイプラインが録音した位置なので使える（§5 の「空白区間と総サンプル数」）。残った WAV のサンプル数は使わない。照合 d の経路は総サンプル数を更新しない。 ②**行のサンプル数・バイト数・ハッシュは、残った WAV を読み直した値にする**（`ExistingChunk`。照合 d と同じく、検証に通ったヘッダのサンプル数と、計算し直したハッシュ）。`quarantineWithoutRecord` で内容が違う場合、来た Chunk は隔離した別のファイルなので、そのサンプル数・ハッシュ・VAD の結果を行に入れない（VAD の列は `NULL`）。残った WAV に入りきらない分があるかの判定（`UnsavedReconcile` の `unrecovered`、書き出しの目録の `lossCertain`）は行のサンプル数で比べるので、違うファイルの値を入れると結果が逆になりうる。ヘッダが検証に通らなければ、照合 d と同じ値にする（§15。来た Chunk の値で補わない）。`discardDuplicateUnverifiable` は同じ内容なので、どちらの値も同じである。 ③**同じ連番の未保存の記録を消さず、`.part` を動かす・消す前と、PCM を解放する前に永続化する。** WAV が未保存の音声を含むかは確かめられず、`seal` の成功で PCM を解放すると、元の範囲を示すものがほかに残らないためである。**先に、`.part` の隔離・削除より前に、元の範囲を DB と `meeting.json` の両方へ書き終える**（`recordConflictPreservingRange`。`audio_chunks` に行がない場合だけ）。順は §5 の原則のとおり: 競合を記録する取引で `unsaved_chunks` に書く → その範囲を `unsavedChunks` に含む `meeting.json` の新しい世代を書き、公開の文脈がその世代（後の世代に置き換えられたら、同じ範囲を含むその後の世代）のディレクトリの同期の完了を通知するまで待つ（§6.3 の (a) と同じ待ち） → 削除中の印を確かめ直してから `.part` に触れる。隔離・削除した `.part` は起動時の救済の対象にならないので、その後・登録の前に終了すると、残るのは競合の行の開始サンプルだけで、サンプル数が分からなくなるためである。DB だけに書くと、次の起動で DB が使えず作り直す場合（§3.5）に失われる（照合は `meeting.json` とファイルから戻し、退避した DB も競合の版のファイルも読まない）。どちらかの書き込みが失敗した・上限（§5.1）を過ぎたら、`.part` に触れずに `seal` の失敗を返す。書く範囲は、actor の状態に記録があればその範囲（この場合も、その記録を含む世代の公開の完了を確かめてから `.part` に触れる。前の `recordUnsaved` の書き込みが済んでいるとは限らない）、なければ来た Chunk の範囲で、後者は `unsaved_chunks` に記録がない場合だけ挿入し、既にある記録を変えない（あれば、`meeting.json` にもその記録の範囲を書く）。DB へは、どちらも、書くたびに actor が発行した新しい試行の連番で書く（続く登録の取引は、さらに新しい連番で、§3.3 の形でこの行を更新する）。原因の分類は下と同じで、`discarded_unsaved_chunks` にある連番には、DB にも `meeting.json` にも書かない（競合は記録する）。**この先行の範囲は、actor の未保存の記録の状態には入れず、別の控え（会議と連番ごとの「先行の範囲」）に置く:** 状態に記録がない連番だけを、DB の取引の後・世代を作る前に控えへ入れ、`meeting.json` のどの世代の `unsavedChunks` も「状態の記録 + 控え」から作る（世代は actor の状態の全体から作る（§5.1）ので、控えずに 1 回だけ書くと、確定中に空白区間・経路など別のきっかけで書いた次の世代が範囲を消す）。控えは、未保存の件数・失われた未保存・書き出しのスナップショットの未保存の記録に数えず、§6.1 の `sealing` から連番を除く判定にも使わない（確定中の Chunk は、登録まで確定中のまま見える。状態へ先に入れると、`sealing` から除かれ、未保存の件数にも失われた未保存にも入らないまま、Barrier が確定中の末尾の Chunk を見落とす）。登録の取引が成功したら、中断点を挟まずに控えから状態へ移す。`seal` が失敗を返した場合は、行と控えを残したまま、呼び出し側の `recordUnsaved` が同じ範囲を状態に入れて控えを除く。**控えは、`seal` が戻ったかによらず、`recordUnsaved` がその連番を状態に入れた時に除く**（確定の待機を上限で打ち切ると、`seal` が戻る前に呼ばれる。以後の世代は状態の記録がその範囲を持ち、状態に記録がある連番は控えに入れ直さない）。例外確定の (c)（§6.3）で未保存の記録を消す時と、会議の削除でも、その会議の控えを除く（確定済みの会議の `meeting.json` に、破棄した連番の範囲を残さない。遅れて続く `seal` は、上の `discarded_unsaved_chunks` の確認で控えに入れない）。登録の前に終了した場合は、起動時の照合 f が DB と `meeting.json` の記録（DB を作り直した場合は `meeting.json` の記録）を読む。続いて登録の取引の中で、`audio_chunks` の行を挿入する前に、actor の状態にある記録の元の範囲を `unsaved_chunks` に書く（新しい試行の連番。前の `recordUnsaved` の書き込みが失敗した・まだ済んでいない場合も、ここで残る。行ができた後は、§3.3 の条件で記録を新しく作れない）。状態に記録がなければ（最初の確定で当たった場合）、来た Chunk の範囲を元の範囲とする記録を作る（原因の分類は `already_exists`。`seal` が渡す `preserving` はこの場合だけ使い、状態にある記録の範囲を上書きしない）。この取引も `register` と同じく、先に `discarded_unsaved_chunks` を確かめ、例外確定で破棄した連番なら行も記録も書かない（保留が (c) の後に解けても、確定済みの会議に未保存の記録を残さない）。記録は `MeetingState` にも残し、`meeting.json` の `unsavedChunks` を §5 の順で書き直す。残した記録は、Barrier（§6.1）と起動時の照合 f（§9）が残った WAV と突き合わせ、例外確定が元の範囲を `lossRecord` の `unsavedRange` へ移した後（§6.3 の (c)）にだけ消す。行がすでにある場合は、記録を作りも消しもしない。起動時の救済（`retainingUnsavedRecord: true`）では、登録の取引は記録に触れない（`preserving` は `nil`。照合 f が扱う）が、`.part` を動かす・消す前の書き込みは同じく行う: DB にも `meeting.json` にもその連番の記録がなければ、§9 の規則で決めた開始サンプルと救済したサンプル数を元の範囲として両方に残し（先行の書き込みの前に終了した確定の `.part` を救済が隔離して、範囲を失わないため）、**この記録には印 `originalEndUnconfirmed` を付ける**（`endUnconfirmed: true`。`.part` には元の Chunk の先頭の一部しか残っていないことがあり、救済したサンプル数の終わりは元の Chunk の終わりとは限らない。範囲は失われた録音の証拠として残すが、§9 の救済の③は次の連番の開始に使わない。2026-12-25）。記録があれば範囲も印も変えない。**DB だけに記録があれば（前の起動が DB の取引の後・`meeting.json` の公開の前に終了した場合など）、その範囲を印とともに `meeting.json` にも書き終えてから `.part` に触れる**（控えは、照合 f が記録を状態に読み込む時に除く。2026-12-24）。
- 失敗した Chunk は、`RecordingService` がメモリに保持し、`recordUnsaved` で未保存の記録を残す（§7）。
- ログは、成功で `chunk_sealed`、失敗で `chunk_write_failed`（連番・種類・段・コード）、競合で `chunk_conflict` を出す（[architecture.md](architecture.md) §9.2）。

---

## 5. 状態の保存の順序

満たす要件: FR-FIN-03、FR-INT-05、FR-CNS-02、INV-04・10、NFR-REL-05 ／ 決定: BD-STO-02

[architecture.md](architecture.md) §5 の「状態を保存」（副作用 `persistStatus` など）は、SQLite と `meeting.json` の両方への保存を指す。順序は次のとおりである。

| 規則 | 内容 |
| --- | --- |
| 原則 | **①DB の取引 → ②`meeting.json` の原子的な置き換え**。①の後・②の前に落ちた場合は、次の起動の照合（§9 の手順 4）で、DB の状態を `meeting.json` に書き直す（DB が正しい間は DB を正とする）。①のコミットは戻った時点で媒体まで書き出されている（§3.4 の取引の耐久性）ので、②の後の電源断で①だけが失われ、`meeting.json` が DB より新しくなることはない |
| 例外 1（会議の作成） | ①会議ディレクトリを作る → ②`meeting.json` を書く → ③DB の行を作る。③の前に落ちた場合は、ディレクトリと `meeting.json` だけが残り、起動時の照合が「音声が 1 サンプルもない会議」として片付ける（§9） |
| 例外 2（失敗区間の再試行の実行番号） | DB の取引より前に `meeting.json` へ書く。再文字起こしの開始では、DB の取引より前に `meeting.json` から消す（[transcription.md](transcription.md) §7） |
| 例外 3（削除要求） | DB の外の削除要求（`tombstones/`）を先に作り、続けて DB の墓標を記録する（§10） |
| DB を作り直したとき | `meeting.json` から行を作るので、書き直しは起きない |

何を保存するか:

| きっかけ | DB（1 取引） | `meeting.json` |
| --- | --- | --- |
| 会議の作成 | `meetings` の行（状態 `recording`、同意の時刻、開始日時） | 全体を新しく書く |
| 経路の記録（`recordRoute`） | `route_events` に 1 行 | `routes` に 1 件 |
| 空白区間を開く・閉じる | `recording_gaps` の行を作る・更新する（再構築の始まりの空白区間は、開くときに再構築の世代 `rebuild_generation` を書く。閉じるときは、長さ・終了時刻・再開したかと、録音パイプラインが渡す印 `end_is_arrival_bound` を書く。[recording.md](recording.md) §4.1 の「取り込みの時刻」の④）。同じ取引で `meetings.total_samples` を `MAX(total_samples, 空白区間の位置)` に上げる | `gaps` の該当の件と、`totalSamples`（DB と同じ値） |
| Chunk の確定 | `audio_chunks` の行、`meetings.total_samples`、`unsaved_chunks` の削除（§4.4。既存の WAV を開始位置不明で登録した連番では、削除せずに元の範囲を書いて残す。`.part` を動かす・消す前にも、別の取引で先に DB へ書く） | 書かない（未保存の記録を消した・書いて残した場合だけ、`unsavedChunks` を書き直す。既存の WAV を開始位置不明で登録する連番では、`.part` を動かす・消す前にも、DB の取引の後に、元の範囲を含む世代を書き終える。§4.4 の「位置の分からない WAV の登録」の③） |
| 未保存の記録の追加 | `unsaved_chunks` に 1 行 | `unsavedChunks` に 1 件 |
| 停止（`recording` → `stop_requested`） | `status`、`stop_reason`、`stop_detected_at`、`total_samples` | `status`、`stop`、`totalSamples` |
| 確定の開始・不成立（`finalizing` ↔ `stop_requested`） | `status` | `status` |
| 確定（`finalized`） | `status`、`finalization_mode`、`finalized_at`。例外確定では、加えて `loss_acknowledged_at`・`finalization_attempt_id`・`finalization_document_pending`（1）・`loss_entries`・`discarded_unsaved_chunks`（§6.3 の (b)） | Barrier による確定は `status`、`finalization`。例外確定は、**DB の取引の前に** `finalizationIntent`（状態は `stop_requested` のまま。§6.3 の (a)）、取引の後に `status`・`finalization`・`lossRecord` を持ち意図を除いた内容（(c)。済んだら DB の印を 0 にする） |
| 書きかけの隔離（復旧） | `audio_chunks` に `quarantined` の行 | `quarantinedSequences` |
| 保護の状態の変更 | `protection_state` | 書かない（保護の状態は、ファイルの属性から読み直せる） |
| 文字起こしの開始・完了 | [transcription.md](transcription.md) §7 | `status`、`transcription` |

失敗したときの扱い:

| 場面 | 扱い |
| --- | --- |
| 録音中の記録（経路・空白区間）の保存の失敗 | **録音を止めない**（Recording-First）。録音中の正はメモリ上の値である（[recording.md](recording.md) §6）。次の Chunk の確定のたびに、保存できていない記録をまとめて保存し直す。保存は、同じ番号の行を置き換える形（`INSERT … ON CONFLICT DO UPDATE`）なので、何度行っても結果は同じである |
| 停止の保存の失敗 | メモリ上の状態は `stop_requested` に進め、問題（`chunk_unsaved` と同じ扱いの保存の失敗）を表示する。前面への復帰と、確定の再試行の操作のたびに保存し直す。保存できていない閉じた空白区間（`recording_gaps`）も同じ契機で保存し直し、保存できるまで確定（Barrier の評価）へ進めない（[recording.md](recording.md) §5.3 の `closeGapUnresumed`）。割り込みの記録（`pendingInterruptions`）も同じ契機で再試行し、記録が残る間は確定にも例外確定にも進めない（長さが分からない中断だけが残る場合を除く。§6.1。[recording.md](recording.md) §5.4 の「停止と確定での扱い」）。保存できないままプロセスが終了した場合は、起動時の復旧が `recording` の会議を `stop_requested` にする（停止理由は `terminated` になり、もとの理由は失われる。§9 の手順 5） |
| 確定・例外確定の保存の失敗 | 状態を進めない（`finalizing` のまま、または確定待ちのまま）。理由を表示し、利用者の再試行を待つ。`reduce` が返した遷移を保存できたときにだけ、メモリ上の状態を進める |
| ①は成功・②が失敗 | 失敗を返さず、ログに記録する。次の書き換え、または起動時の照合で `meeting.json` が DB に追いつく |

- 状態の変更は、`MeetingStateMachine.reduce` が返した遷移だけを保存する。保存の側に、状態を直接書き換える入口（`setStatus` のような関数）を作らない（[architecture.md](architecture.md) §5.3）。`MeetingRecordStoring` の関数は、遷移（`MeetingTransition`）と、その遷移に伴う記録（停止理由・確定方式・欠落の記録）を引数に取る。
- ジョブの状態だけは SQLite が唯一の記録である（INV-04）。`meeting.json` には書かない。
- **空白区間と総サンプル数（`meeting.json` の不変条件）:** 空白区間を含む `meeting.json` は、どの世代でも、`totalSamples` が保存したすべての空白区間の位置（開始サンプル）以上である。Chunk の確定は `meeting.json` を書かないので、空白区間を保存する側が総サンプル数を上げる: actor はメモリ上の総サンプル数を `max(現在の値, 空白区間の位置)` に上げてから、①DB の取引（空白区間の行と `total_samples` の更新）→ ②その状態の全体から `meeting.json` を書く（原則の順。§5.1 の世代の規則）。こうして、DB を `meeting.json` から作り直しても、空白区間が総サンプル数の後ろに来ない。総サンプル数は録音した位置の最大値であり、保存した Chunk の合計ではない（足りない範囲は Barrier が欠落として扱う）。

### 5.1 書き込みの I/O と公開の文脈（基本設計 §5.1）

基本設計 §5.1 の「書き込みの I/O の遅れと actor の応答」と「戻らない rename からの回復」の実現方法と値を定める。

| 項目 | 設計 |
| --- | --- |
| I/O を行う実行の文脈（申し送り） | `MeetingStore`（actor）は、未保存の記録・保存済みの Chunk の一覧（連番とファイルの状態）・確定中の Chunk・長さが不明な欠落の記録・総サンプル数をメモリ上の状態として持ち、追加・削除・登録の順序と内容をこの状態の上で 1 件ずつ決める。`unsaved_chunks` と `meeting.json` への書き込みの I/O は、会議ごとの公開の文脈 `MeetingDocumentPublisher`（専用の直列キュー `DispatchSerialQueue` を実行器にした actor。会議ごとに 1 つ）が行う。`MeetingStore` は依頼を待たずに投げ（`Task` で呼び、`await` しない）、完了を `MeetingStore.didComplete(_:)` で受け取る。**`unsaved_chunks` の DB の書き込みは、公開の文脈の直列キューで行わない:** 試行ごとに、並行のキュー（`UnsavedRecordWriter`。直列にしない `DispatchQueue`）の上で、その試行だけが使う接続（同じ DB。WAL。`busy_timeout` 1 秒。試行の終わりに閉じる）を開いて書く。書き込みが戻らないまま時間の上限（下の行）を過ぎても、その試行は実行中のまま残し、再試行は新しい試行の連番で別の実行の経路（別の接続）から始める（止まった書き込みが、再試行を始める実行器を占めない）。後から戻った古い試行は、取引の中の `attempt_no` の比較で新しい範囲を戻さず、その完了も actor が最新の試行でないとして捨てる（下の「試行の連番」）。同時に開く書き込みの接続は会議ごとに 2 本まで（止まった 1 本と再試行の 1 本）とし、止まった試行が 2 本とも戻らない間は、次の再試行を時間の上限ごとに失敗として数える（段階 3 の表示を続ける）。**止まった書き込みは DB 全体の書き込みの錠を持ちうる:** WAL でも、書き込みの取引（`BEGIN IMMEDIATE`）は DB 全体で同時に 1 つだけである。止まった試行が取引の中にいる間は、別の接続の再試行も、ほかの DB の書き込み（`MeetingStore` の接続の Chunk の登録・会議の行、文字起こしのジョブの行など）も、`busy_timeout` の後に `database_busy` になって進まない。そこで、①時間の上限を過ぎた試行の接続に `sqlite3_interrupt` を呼ぶ（ほかのスレッドから呼べる操作。実行中の文を `SQLITE_INTERRUPT` で止め、取引を取り消して錠を放す。戻った試行は失敗として届き、上の `attempt_no` の比較と最新の試行の確かめで捨てる）。**呼び出しの経路:** `SQLiteConnection` は `Sendable` でないので（§4.2）、試行は接続を開くときに、取り消しだけを持つ `SQLiteInterruptHandle`（`final class`。`Synchronization.Mutex` で接続のポインタを持ち、`Sendable`。`@unchecked Sendable` は付けない）を作って actor へ渡す。操作は `interrupt()` だけで、ほかの操作（文の実行・取引）を出さない。**閉じる処理との競合:** 閉じていく接続に `sqlite3_interrupt` を呼ぶのは安全でない（SQLite の説明。確認日 2026-11-30、出典 https://sqlite.org/c3ref/interrupt.html ）ので、試行は接続を閉じる前に同じ Mutex の中でポインタを `nil` にして無効化し、`interrupt()` は同じ Mutex の中で `nil` でないときだけ `sqlite3_interrupt` を呼ぶ（取り消しと閉じる処理が重ならない。閉じた後の `interrupt()` は何もしない）。②錠が放されるまで、再試行は上のとおり時間の上限ごとに失敗として数え、ほかの DB の書き込みは `database_busy` の失敗としてそれぞれの再試行の規則に従う（Chunk のファイルの保存と `meeting.json` の公開は SQLite の錠と関係なく進むので、録音は止めない。Recording-First）。錠が放された後は、次の再試行が新しい試行の連番で範囲を書く。③`sqlite3_interrupt` の後も戻らない（OS の I/O の中で止まり、文の実行に戻らない）場合、プロセスの中から錠を放す手段はない。ログ `unsaved_write_stalled` を出し、②の扱いを続ける。錠はプロセスの終了で OS が放し、次の起動の復旧（§9）が WAL の取り消しの後に DB を `meeting.json` とファイルに合わせる。Barrier の入力の問い合わせと書き出しのスナップショットは、I/O を待たずにメモリ上の状態から答える |
| 未保存の記録の書き込みの時間の上限（申し送り） | **5 秒**（設計値。`StorageTuning.unsavedWriteTimeoutMs`）。注入した `Scheduler` で測り、過ぎたら I/O の完了を待たずに actor の状態で失敗として扱う（段階 3 の表示と再試行の対象。試行の連番を新しくして再試行する） |
| 試行の連番 | actor が対象（会議・連番）ごとに発行する。遅れて届いた完了は、その対象の最新の試行でなければ状態に反映しない。DB の範囲の更新は、取引の中で試行の連番を比べる（`unsaved_chunks.attempt_no`。§3.3）ので、古い試行の書き込みが後から完了しても新しい範囲を DB に戻さない。登録の取引が未保存の記録を消した後に、遅れて完了した古い試行の書き込みが記録を作り直さないよう、書き込みの取引は、その連番の `audio_chunks` の行があって記録がなければ何も書かない（記録があれば、試行の連番が新しい場合だけ更新する。起動時の照合 f は別の入口で書く。§3.3）。既存の WAV を開始位置不明で登録する取引は、行を挿入する前に新しい試行の連番で記録を書くので、この条件に当たらず、遅れて完了した古い試行もその範囲を変えない（§4.4 の「位置の分からない WAV の登録」）。起動の後は、DB に残る `attempt_no` の最大の値の次から発行する（§3.3） |
| `meeting.json` の世代 | actor が会議ごとに単調に増える世代を発行し、内容はその時点の状態の全体（§4.4 の「位置の分からない WAV の登録」の先行の範囲の控えを含む）から作る。一時ファイルの名前は**世代ごとに別**で、`meeting.json.g{世代 10 桁}.tmp`（同じディレクトリ）。一時ファイルへの書き込みと同期は公開の文脈の外で並行してよく、公開済みの世代の確認と rename だけを公開の文脈で直列に行う。**ある世代の rename が成功したら、それより古い世代は後から公開しない**（ディレクトリの同期の成否によらない。rename が成功した時点で、その世代の内容がファイルの名前の上に見えているため）。公開の文脈は、rename が成功した最も新しい世代（以下「rename 済みの世代」）を記録し、rename の前に、公開しようとする世代が rename 済みの世代より新しいことを確かめる。新しくなければ rename せずに一時ファイルを削除し、その世代を「後の世代に置き換えられた」として actor に通知する（失敗として再試行の対象にしない。内容は後の世代が含む）。rename 済みの世代は、ディレクトリの同期が失敗・上限切れになっても戻さない（同期の失敗は、その世代の失敗として通知し、再試行は新しい世代で書く） |
| rename の時間の上限（申し送り） | **5 秒**（設計値。`StorageTuning.documentRenameTimeoutMs`。rename とディレクトリの同期を合わせた時間）。過ぎたら、後の世代を公開する前に取り消す |
| 取り消し（申し送り） | その世代の一時ファイルを削除する（`unlink`）。上限は **5 秒**（`StorageTuning.documentCancelTimeoutMs`）。①削除が成功: その世代を時間の上限による失敗として actor に通知し、次の世代へ進む。②削除が「ない」（`ENOENT`）で失敗: rename は終わっている。公開の文脈は、その世代を rename 済みの世代として記録し（それより古い世代を以後公開しない。同期の成否によらない）、ディレクトリを同期し（上限 5 秒）、成功を確かめてからその世代を公開済み・完了済みに数える。同期が失敗・上限切れなら失敗として通知する（rename 済みの世代の記録は戻さない）。①で取り消した世代は rename 済みの世代として記録しない。③削除の呼び出しも戻らない: 公開の文脈はそのまま止まる（後の世代を公開しない）。actor は時間の上限による失敗として表示と再試行の対象にする |
| 起動時の後始末 | 起動時の照合（§9）で、会議ディレクトリに残った `meeting.json.g*.tmp` を削除する（記録として扱わない）。公開済みの世代は再起動で失われるので、起動後の最初の書き込みは、照合で読んだ内容を基に新しい世代として書く |

- 値はすべて差し替えられる（試験では小さい値と、止まる I/O を注入した `FileSystem` を使う）。実機で I/O が止まる場面は作れないので、値は TST-DEV-06 の結果で見直す。

---

## 6. 停止と確定

満たす要件: FR-FIN-01〜03、FR-SAV-05、SEC-INT-01・02 ／ 決定: BD-ARC-01

### 6.1 Finalization Barrier

```swift
/// Finalization Barrier（FR-FIN-01）。純粋関数で、I/O を持たない
public enum FinalizationBarrier {
    /// 不成立の理由を返す。空なら通過
    public static func evaluate(
        chunks: [ChunkInspection],
        unsavedInMemory: Int,
        lostUnsaved: [ChunkSequence],
        sealing: [ChunkSequence],
        unknownLengthLosses: [MeetingDocument.UnknownLengthLossRecord],
        unresolvedInterruptions: [MeetingDocument.PendingInterruptionRecord],
    ) -> [FinalizationBlocker] {
        let lost = Set(lostUnsaved)
        let known = Set(chunks.map(\.sequence))
        // 確定中で、行も未保存の記録もない連番（基本設計 §5.1。渡す側が未保存の記録のある連番を除く。行があれば除く）
        let inFlight = Set(sealing).subtracting(known).subtracting(lost)
        let last = (chunks.map(\.sequence.value) + lostUnsaved.map(\.value) + inFlight.map(\.value)).max() ?? -1
        // 欠番: 0 から最大の連番までで、行がなく、失われた未保存としても確定中としても記録されていないもの（二重に挙げない）
        let expected = (0 ..< max(0, last + 1)).compactMap(ChunkSequence.init)
        let missing = expected.filter { !known.contains($0) && !lost.contains($0) && !inFlight.contains($0) }
        func sequences(_ state: ChunkFileState) -> [ChunkSequence] {
            chunks.filter { $0.state == state }.map(\.sequence).sorted()
        }
        var blockers: [FinalizationBlocker] = []
        if !missing.isEmpty {
            blockers.append(.missingSequences(missing))
        }
        if !sequences(.missing).isEmpty {
            blockers.append(.missingFiles(sequences(.missing)))
        }
        if !sequences(.invalid).isEmpty {
            blockers.append(.invalidHeaders(sequences(.invalid)))
        }
        if !sequences(.quarantined).isEmpty {
            blockers.append(.quarantined(sequences(.quarantined)))
        }
        if !sequences(.hashMismatch).isEmpty {
            blockers.append(.hashMismatches(sequences(.hashMismatch)))
        }
        if unsavedInMemory > 0 {
            blockers.append(.unsavedInMemory(count: unsavedInMemory))
        }
        if !lost.isEmpty {
            blockers.append(.lostUnsaved(lost.sorted()))
        }
        if !inFlight.isEmpty {
            blockers.append(.sealingInProgress(inFlight.sorted()))
        }
        // 長さが不明な欠落は、Chunk に問題がなくても、欠落を承知した確定までは不成立のまま（基本設計 §5.1）
        if !unknownLengthLosses.isEmpty {
            blockers.append(.unknownLengthLosses(count: unknownLengthLosses.count))
        }
        // 長さが分からない中断も、承認による例外確定までは不成立のまま（UD-11。自動では確定しない）
        if !unresolvedInterruptions.isEmpty {
            blockers.append(.unresolvedInterruptions(count: unresolvedInterruptions.count))
        }
        return blockers
    }
}
```

Barrier は純粋関数で、I/O を持たない。入力（`ChunkInspection` の一覧）は、`MeetingStore` が DB の行ごとにファイルを読み直して作る。

| 順 | 検査（DB の行 1 件につき） | 結果の状態 |
| --- | --- | --- |
| 1 | 行の状態が `quarantined`（復旧時に隔離した書きかけ） | `quarantined`（ファイルを調べない） |
| 2 | 正式名のファイルがない | `missing` |
| 3 | 先頭 44 バイトとファイルの大きさを `WAVHeader.validate` で検証する（[recording.md](recording.md) §4.5）。通らない、またはサンプル数が行と違う | `invalid` |
| 4 | ハッシュの記録がない・読めない | `invalid` |
| 5 | ファイル全体の SHA-256 を計算し、ハッシュの記録と照合する。合わない、または行の `sha256` と記録が食い違う | `hash_mismatch` |
| 6 | 上のどれでもない | `present` |

- 検査の結果は、行の `file_state` に書き戻す（次の表示と、文字起こしの対象の判定に使う）。ファイルと記録は変えない。
- 欠番は、連番 0 から「行の最大の連番」と「失われた未保存の連番」の大きい方までを数え、行がなく、失われた未保存としても記録されていない連番とする。失われた末尾の Chunk は、欠番ではなく「失われた未保存」（`lostUnsaved`）として不成立になる（後に Chunk がないので、欠番では検出できないため。基本設計 §5.1）。
- `unsavedInMemory` は、`RecordingService` がメモリに保持している未保存の Chunk の数である。`lostUnsaved` は、起動時の照合で「失われた」と判定した未保存の記録の連番である（§9。`UnsavedReconcile` の `lost` と、`unrecovered` が 0 より大きい `positionUnverified` と、`coveredEndUnconfirmed`。`coveredEndUnconfirmed` は、元の Chunk の全体が WAV にあることを確かめられないので、承認なしに確定しない（FR-FIN-01 ③。2026-12-28）。残っている開始位置が不明な WAV のサンプルは含めない。行があってもファイルのない連番は、行のサンプル数によらず `lost` で、`missingFiles` と両方に挙がる。2026-12-26）。**起動の後の `seal` が既存の WAV を開始位置不明で登録し、PCM を解放した連番**（§4.4 の「位置の分からない WAV の登録」）も、残した記録を同じ `UnsavedReconcile.compare`（記録の印 `originalEndUnconfirmed` も渡す）で `MeetingStore` が Barrier を呼ぶたびに比べ、`lost` か、`coveredEndUnconfirmed` か、`unrecovered` が 0 より大きければ `lostUnsaved` に入れる（突き合わせの相手は §9 の未保存の記録の手順 2 と同じ規則で、その評価での上の表の検査の結果が `missing` なら `Salvaged.none`。再起動を待たずに、再起動の後の照合と同じ理由になる。PCM をメモリに保持している連番は `unsavedInMemory` で数えるので入れない。2026-12-23）。**範囲の不整合は、ファイルの検査では解消しない。** 残した未保存の記録と登録した WAV の範囲を `UnsavedReconcile.compare` で比べて `inconsistent` になった連番（§9 の未保存の記録の手順 3）は、`MeetingStore` が Barrier を呼ぶたびに記録から求め直し、上の表の検査でヘッダが正しくハッシュが一致しても（順 6 の `present`）、その連番の `ChunkInspection` を `invalid` にして渡し、`file_state` にも `invalid` を書き戻す。Barrier は `invalidHeaders` で不成立になる（記録の不整合は、ファイルの中身からは分からないため）。**開始位置が不明な行も、ファイルの検査では解消しない。** `start_sample` が `NULL` の行は、上の表の検査の結果が順 6 の `present` でも（登録の後にハッシュの記録が読めて一致した場合、記録に `startSample` だけがない場合など）、`MeetingStore` が Barrier を呼ぶたびに、その `ChunkInspection` を `invalid` にして渡し、`file_state` にも `invalid` を書き戻す。同じ連番の未保存の記録の有無にも、`positionUnverified` の `unrecovered` の値にもよらない（0 なら `lostUnsaved` に入らないので、ここで止めなければ、位置の分からない録音のまま確定方式 `barrier` で確定し、未保存の記録の元の範囲（`unsavedRange`。§6.2）も残らない）。`missing`・`hash_mismatch` などほかの結果は、もともと不成立の理由になり、§6.2 の項目の種類を決めるので変えない（`inconsistent` になった連番は、上の範囲の不整合の規則のまま `invalid` にする。2026-12-23）。
- `sealing` は、確定（`.part` への追記の完了・ヘッダ・SHA-256・rename・登録）を始めたが、登録も未保存としての保持もまだの Chunk の連番である。`MeetingStore` が、未保存の件数と同じ問い合わせで同じ状態から読み、未保存の記録（メモリ上の保持を含む）のある連番を除いて渡す（Barrier は未保存を件数でしか受け取らないため。`seal` が `.part` を動かす・消す前に DB と `meeting.json` に書いた元の範囲（§4.4 の「位置の分からない WAV の登録」の③）は、未保存の記録の状態ではなく別の控えにあるので、その連番は除かれず、確定中のまま渡る）。行も未保存の記録もない連番は `sealingInProgress` で不成立になり、欠番には数えない（基本設計 §5.1）。
- `unknownLengthLosses` は、保存の actor の状態にある長さが不明な欠落の記録（§3.1 の `unknownLengthLosses`。照合の g が作る）である。保存済みの Chunk が欠番なく続き、未保存・隔離の Chunk がなくても、記録が 1 件でもあれば `unknownLengthLosses` で不成立になる（欠落を承知した確定まで）。
- `unresolvedInterruptions` は、保存の actor の状態で「長さが分からない中断」とした割り込みの記録（[recording.md](recording.md) §5.4 の解消の判定で、解消せずに残すと決まったもの: ⓓ-2 と、ⓑの例外。§9 の照合 g と停止の後の解消が決める）である。判定は記録・空白区間・保存済みの音声（保存済みの Chunk・未保存の記録の元の範囲）から決まるので永続化せず、起動のたびと停止の後の解消のたびに同じ判定で求める（ⓑの例外は、照合 g のⓑと停止の後の解消の「ⓐ・ⓑの例外」で同じ条件: 待つ再構築の空白区間がどちらの保存先でも開いたままで、その位置より後に保存済みの Chunk か未保存の記録の元の範囲がある。後の音声が未保存の記録の元の範囲だけでも当たり、停止の後の解消が関連付けて記録を除くことはない）。**ⓑの例外のうち `drainFinished` が false の記録は、その識別子の欠落が `meeting.json` の `unknownLengthLosses` に永続化済み（照合 g のⓑの欠落だけの書き込みを書き終えた）のときにだけ数える**。永続化されていなければ下の「それ以外の記録」として Barrier を評価せず、停止の後の解消が欠落だけの書き込みを先に行う（欠落は、その世代を書き終えた後にだけ保存の actor の状態に入れ、失敗したら入れない。状態にある欠落は常に永続化済み。失敗すれば次の契機で再試行する。承認で `lossRecord` に写す欠落が永続化される前に承認を求めない）。ほかに理由がなくても、1 件でもあれば `unresolvedInterruptions` で不成立になり、自動では確定しない（承認による例外確定（§6.3）で解消する。UD-11）。それ以外の記録（空白区間・関連付けの永続化を再試行で待つもの）が 1 件でも残る間は、これまでどおり Barrier を評価しない（[recording.md](recording.md) §5.4 の「停止と確定での扱い」）。
- 120 分の会議で約 220 MiB を読み直す。`MeetingStore` の中で 1 Chunk ずつ読み、Chunk ごとに進み具合（済んだ数 ÷ 全体）を流す。画面は進み具合を表示する（[ui.md](ui.md) §4.5）。1 Chunk を読む間（約 1 MB）だけ actor を占有する。

### 6.2 確定の手順

`FinalizationService`（actor）が、[architecture.md](architecture.md) §5 の遷移の表に沿って進める。

| 順 | 処理 | 事象 |
| --- | --- | --- |
| 1 | 停止の並び（[recording.md](recording.md) §5.2）の最後で、会議が `stop_requested` になる | `stopRequested(理由)` |
| 2 | メモリ上に未保存の Chunk があれば、古い順に保存を再試行する（§4.4 の手順。成功したものは件数から除く） | — |
| 3 | `finalizing` にして保存する。確定の試行の識別子を発行する（[architecture.md](architecture.md) §5.1 の「Barrier の結果の対応付け」） | `finalizationStarted` |
| 4 | 全 Chunk を検査し（§6.1）、Barrier を評価する。**通過させるために未保存の記録を消さない**（残る記録は §6.1 のとおり不成立の理由になる。先に消すと、確定を永続化する前に終了したときに、欠落の可能性を示すものが残らない。2026-12-28）。結果に試行の識別子を持たせ、ログ `barrier_evaluated` に出す。**5a・5b へ進む前に、識別子が現在の試行のものかを確かめ、違えば結果を捨てる**（照合と `reduce` の間に `await` を置かない。保存を待つ間に試行が変わらない理由は [architecture.md](architecture.md) §5.1） | — |
| 5a | 通過: 確定方式 `barrier` を記録して `finalized` にする | `barrierPassed` |
| 5b | 不成立: `stop_requested` に戻し、理由の一覧（`FinalizationBlocker`）を確定待ちの画面へ渡す。`MeetingStore` が Barrier の結果と同じ時点の状態から求めた、承認に示す内容も一緒に渡す: 長さが分からない中断ごとの結果（§6.3 の①の規則。後に使える録音データが残るかを含む）と、`lostUnsaved` の連番ごとの、隔離したファイルの有無・欠落の範囲・確かめられない区間と、`inconsistent` の連番の、元の範囲から求めた欠落の範囲・確かめられない区間（下の `invalidHeaders` の行。2027-01-02）と、`lostUnsaved`・`invalidHeaders`・`hashMismatches` の連番ごとの（`lostUnsaved` がなくても渡す。2027-01-01）、残っている WAV の区分とヘッダの検証に通るかと、終わりの先が足りない可能性があるか（記録の印 `originalEndUnconfirmed` から求め、区分とは別の値で渡す。2027-01-02。どれも下の `lostUnsaved` の行） | `barrierFailed` |
| 6 | （5b の後）利用者が「再試行」を選んだら手順 2 へ戻る。「欠落を承知して確定」を選んだら手順 7 へ | — |
| 7 | 例外確定: **先に、承認の内容が今も正しいことを確かめ直す**（中断の有無によらず、すべての例外確定で行う）: 確認のダイアログの「確定する」の後に、全 Chunk を §6.1 の検査で読み直し（手順 4 と同じく 1 Chunk ずつ、進み具合を流す。会議は `stop_requested` のままで、遷移の保存も確定の試行の識別子の発行もしない）、その結果で Barrier の理由と承認に示す内容（手順 5b）を作り直して、画面に示したものと比べる。理由の種類・連番・件数・範囲、中断ごとの結果、隔離したファイルの有無、欠落の範囲と確かめられない区間（`inconsistent` の連番のものを含む）、残っている WAV の区分、ヘッダの検証に通るか、終わりの先が足りない可能性があるかのどれか 1 つでも違えば §6.3 に進まず、手順 3 から評価し直して、新しい内容で承認を求め直す（手順 4 の検査の結果は評価の時点の値で、承認までの間に失われたファイルが分からない。理由が長さが分からない中断だけの会議で、別の Chunk のファイルが失われても、その欠落を示さず `lossRecord` にも入れないまま確定しないため。2026-12-27）。同じなら §6.3 の手順で行う（破棄の対象の固定 → 意図の記録 → 取引 → `meeting.json` の置き換え）。`lossRecord` を組み立て、確定方式 `acknowledged_loss` を記録して `finalized` にし、メモリ上の未保存の Chunk を破棄する。途中で終了した場合は、起動時の照合 a2（§9）が意図から続きを行う | `lossAcknowledged` |
| 8 | 文字起こしの開始条件を評価し（[transcription.md](transcription.md) §8）、保護クラスを見直す（§8） | — |

`lossRecord` の組み立て（手順 7）:

| 不成立の理由 | `LossEntry` の種類 | 範囲 |
| --- | --- | --- |
| `missingSequences` | `missing_sequence` | なし（前後の Chunk から求められる場合も、推定値を書かない） |
| `missingFiles` | `missing_file` | DB の行の開始サンプルとサンプル数（`range` だけを持つ。同じ連番に未保存の記録が残っていても `unsavedRange` は入れない。`validated()` は両方を持つ項目を拒否する）。`start_sample` が `NULL` の行に限り、`range` はなし（位置を推定しない）で、同じ連番に未保存の記録が残っていれば、突き合わせの結果によらず、`unsavedRange` に記録の元の範囲を入れる（下の `lostUnsaved` の行） |
| `invalidHeaders` | `invalid_header` | DB の行の値（`start_sample` が `NULL` の行は、なし。位置を推定しない。`unsavedRange` は `missing_file` と同じ）。**開始の分かる行が未保存の記録と `inconsistent` になった連番**（§9 の未保存の記録の手順 3）**では、行の範囲の `range` と並べて、`unsavedRange` に記録の元の範囲を、`unsavedRangeConflicted`・`originalEndUnconfirmed` に記録の 2 つの印を写す**（2027-01-02。この連番は `lostUnsaved` に入らず `lost_unsaved` の項目ができないので、写さないと、(c) で未保存の記録を消した後に、元の範囲のうち行の範囲の外が確定した録音に入らないことも、終わりが確かめられていないことも残らない。例: 印のある記録が [50, 150)・WAV が [0, 100) なら、`range` [0, 100)・`unsavedRange` [50, 150)・`originalEndUnconfirmed` true の 1 項目）。`range` と `unsavedRange` の両方を持つのはこの場合だけで、書き出し（[export.md](export.md) §2）はこの形で見分ける。**承認の画面には、元の範囲のうち行の範囲の外も渡す**（2027-01-02。件数だけでは、この部分が確定した録音に入らないことが承認の前に分からない）: 範囲は書き出し（[export.md](export.md) §2 の同じ連番の例外）と同じ規則で求める（行の範囲と元の範囲の間が空くなら、その間も含めて 1 つにする。外がなければ渡さない）。記録に印 `originalRangeConflicted` がなければ欠落の範囲として、あれば**確かめられない区間として**渡す（食い違う記録の両方を含む範囲は実際の Chunk より広いことがあり、その部分がほかの連番の音声で確定した録音に入ることもあるので、確かに欠けたと示さない）。終わりの先の扱いは、下の `lostUnsaved` の行の規則による。例: 記録が [50, 150)・WAV が [0, 100) なら、[100, 150) を、印がなければ欠落の範囲、あれば確かめられない区間として渡す。`confirmedGap` は書かない（会議の印はこの項目で「一部欠落」に決まり、確定の後に直後の連番の行がなくなっても、書き出しでは、間の区間が欠ける連番の項目か長さの分からない欠落として残る。[export.md](export.md) §2） |
| `quarantined` | `quarantined` | なし |
| `hashMismatches` | `hash_mismatch` | DB の行の値（`start_sample` が `NULL` の行は、なし。`unsavedRange` は `missing_file` と同じ） |
| `lostUnsaved` | `lost_unsaved` | 未保存の記録の「元の範囲 − 救済済みの範囲」（§9）。**確かめられない区間**（§9 の未保存の記録の手順 3 の②）は `range` に入れず、`lossRecord` に項目も欄も足さない（印のある記録の元の範囲の終わりと、同じ連番の行の開始サンプルの間として求める。確定の後は `range` の終わりから同じに求まる。`compare` の `unconfirmed` の値は使わない: WAV のファイルがなければ `Salvaged.none` で比べるので nil になるが、行の開始は残る）。画面には欠落の範囲と分けて渡す（手順 5b。2026-12-28）。**この項目が示すのは、確定した録音に入らないことで、端末から失われたことではない:** 同じ音声が、会議の `quarantine/` に隔離したファイル（`quarantineWithoutRecord` の競合の版 `conflict-{連番}-…`、救済できずに隔離した書きかけ `part-{連番}…`）に残っていることがある。画面には、Barrier の評価の時に `quarantine/` のファイルの名前と大きさから求めた、**音声を含みうる**同じ連番のファイルの有無（ある・ない・調べられない）と、**残っている WAV の区分**（「開始位置が不明」: 行の `start_sample` が `NULL` で、同じ評価で WAV のファイルがある（未保存の記録があれば、突き合わせの相手が `Salvaged.unpositioned`）。「終わりが確かめられていない」: 結果が `coveredEndUnconfirmed`。ただし直後の連番の行の開始が分かり、この連番の行の範囲の終わりより後なら、間の区間は確かな欠落なので（[export.md](export.md) §2 の同名の例外と同じ規則）、「どちらでもない」とし、その区間を欠落の範囲として渡す。「どちらでもない」: ほか。§9 の未保存の記録の手順 2 と同じ規則で、WAV のファイルがなければ「どちらでもない」）を連番ごとに渡し、区分が「どちらでもない」で、隔離したファイルも「ない」連番だけを「失われた」と示す（ほかの区分の連番は、隔離したファイルの有無によらず、足りない部分について分かること・分からないことを区分ごとに示す。2026-12-28。[ui.md](ui.md) §4.5。ファイルが元の範囲をすべて含むとも示さない）。**区分は `invalidHeaders` と `hashMismatches` の連番にも、ヘッダの検証（§6.1 の順 3）に通るか（`hash_mismatch` の行は必ず通る）とともに渡す**（未保存の記録がない連番・`unrecovered` が 0 の連番・`inconsistent` の連番は `lostUnsaved` に入らず、`invalidHeaders` だけに挙がるため。`start_sample` が `NULL` の行は、ハッシュの記録が読めて一致しなければ `hash_mismatch` のままで（§6.1）、`hashMismatches` だけに挙がる。渡さないと、ファイルが残っていて位置が分からないことを承認の前に示せない。2026-12-28、`hashMismatches` は 2027-01-01）。**終わりの先が足りない可能性があるかも、この 3 つの理由の連番ごとに、区分とは別の値で渡す**（2027-01-02。区分だけでは、`unrecovered` が 0 で `lostUnsaved` に入らない、元の範囲以上の長さの開始位置が不明な WAV の連番と、元の範囲の一部だけを救済して「どちらでもない」になる連番で、この可能性が画面に届かない）: 未保存の記録に印 `originalEndUnconfirmed` があれば真とする。ただし、区分が「どちらでもない」の連番（行がない連番と、`inconsistent` の連番を含む。2027-01-02）で、直後の連番の行の開始が分かれば、元の Chunk の終わりが決まるので偽とし、分かっている終わり（元の範囲の終わりと行の範囲の終わりの遅い方。[export.md](export.md) §2）からその開始までに間があれば、その区間を確かな欠落として欠落の範囲に加えて渡す（ほかの欠落と切れ目なく続けば 1 つの範囲にする。開始の分かる行の連番と、行がない連番では、書き出しと同じ範囲になる（印 `originalRangeConflicted` のある `inconsistent` の連番だけは、下のとおり 2 つに分けて渡す）。例: 印のある記録が [0, 100)・WAV が [0, 60) で、直後の連番が 150 から始まれば [60, 150)。直後の連番がなければ、範囲は [60, 100) で、値は真）。`inconsistent` の連番では、この区間を、上の `invalidHeaders` の行で渡す範囲に加えて渡す（区間を渡さずに値だけを偽にしない。例: 印のある記録が [50, 150)・WAV が [0, 100) で、直後の連番が 180 から始まれば [100, 180) で偽、直後の連番がなければ [100, 150) で真）。印 `originalRangeConflicted` もある記録では、確かな欠落はこの加えた区間だけで（[150, 180)）、確かめられない区間（[100, 150)）とまとめない。この値は承認の画面にだけ使い、`lossRecord` には書かない。**分かっている終わりから直後の連番の行の開始までの区間（上の区分の規則で渡す、行の範囲がすべて覆う連番の区間と、この加えた区間）は、承認の画面に示した値のまま、その連番の `lost_unsaved` の 1 項目だけに `LossEntry.confirmedGap` として書く**（2027-01-02。この項目のない `inconsistent` の連番では書かない。上の `invalidHeaders` の行。WAV の前と後ろの両方に欠落が残って項目が 2 つになる連番では、`range` が後のものに書く。区間なので、印 `originalEndUnconfirmed` と違って複数の項目に写さない（同じ区間を 2 回数えない）。区間があるときだけで、なければ `null`。`range` は変えず、ほかの欠落とまとめる前の区間を入れる。例: 上の [0, 100)・[0, 60)・150 なら、`range` は [60, 100)、`confirmedGap` は [100, 150)）。行の開始からだけ求めると、確定の後に直後の連番の WAV と読めるハッシュの記録が失われて DB を作り直したときに、直後の連番の行ができず（§9 の照合 d）、承認した確かな欠落が一覧と詳細の印からも書き出しからも消えるためである。確定の後は、印も書き出し（[export.md](export.md) §2）もこの値を使い、行から求め直さない。開始位置が不明な行の連番には書かない（書き出しはその連番を `unverifiedUnsaved` で示して区間を使わず、印は WAV の行の項目で決まる）。「ある」に数えるのは、`conflict-{連番}-…` と、大きさが 46 バイト以上（ヘッダ 44 + 1 サンプル）の `part-{連番}…` だけとする（§9 の `quarantine` は、ヘッダだけ・0 サンプルの書きかけも同じ名前で移すため）。名前か大きさを読めなければ「調べられない」とする。この 2 つは `lossRecord` に書かない（決定。隔離したファイルは会議を削除するまで消さないので、確定の後も、DB を作り直しても、名前と大きさから調べられる。2026-12-26）。**同じ連番の行が `missing`（WAV のファイルがない）なら**、突き合わせは `lost`（元の範囲の全体）になる。開始の分かる行では、元の範囲のうち行の範囲（`missing_file` の項目の `range`）の外だけにする（同じサンプルを 2 つの項目に入れない。外がなければ項目を作らず、`missing_file` だけが範囲を示す。記録に印 `originalEndUnconfirmed` があれば、次の項目を作る）。**印 `originalEndUnconfirmed` のある記録の元の範囲を、開始の分かる行の範囲がすべて覆うなら**（`coveredEndUnconfirmed` と、その WAV のファイルが失われて `lost` になった場合）、`range` はなし（元の Chunk の終わりが分からず、欠落の有無も位置と長さも決まらない）で、`unsavedRange` に記録の元の範囲を残す。WAV の行の項目（`missing_file`・`hash_mismatch` など。WAV が使えれば項目はない）は `range` だけを持ち、`unsavedRange` を持たない（書き出しは、`unsavedRange` を持つ項目が `lost_unsaved` だけであることで、この場合を見分ける。[export.md](export.md) §2）。連番は `discardedUnsavedSequences` に入れない（入れると、§6.3 の ③ が、確定した録音に入る WAV を隔離する。2026-12-28）。**印 `originalEndUnconfirmed` は、その連番の `lost_unsaved` のどの項目にも `LossEntry.originalEndUnconfirmed` に写す**（`range` の有無によらない。2027-01-01）: WAV が元の範囲の一部だけを覆う連番や WAV のファイルがない連番の項目は `range` だけを持つので、写さないと、(c) で未保存の記録を消した後に、終わりが確かめられていないことを示すものが残らない。書き出しが、元の Chunk の終わりの先の欠落を隠さないために、確定の前は記録の印、後はこの写しを使う（[export.md](export.md) §2）。開始の分かる行が `inconsistent` の連番には `lost_unsaved` の項目がないので、`invalid_header` の項目に写す（上の `invalidHeaders` の行）。**`lossRecord` の項目がどれも `range` のない `lost_unsaved` で `unsavedRange` を持ち、かつどの項目にも `confirmedGap` がないなら、その会議の欠落は可能性だけ**とする（一覧と詳細の印が使う。[ui.md](ui.md) §4.4。WAV が使えない連番と開始位置が不明な WAV の連番には必ず WAV の行の項目があるので、項目がこの形だけになるのは `coveredEndUnconfirmed` の連番だけの会議に限る。`lossRecord` だけで決め、行の開始サンプルもファイルの状態も見ないので、確定の後に行がなくなっても変わらない。2026-12-28、2027-01-02）。**開始位置不明の行では、元の範囲の全体をそのまま `range` にする**（元の範囲は分かっていて、覆う WAV が 1 つもないので、行の開始が分からなくても範囲は決まる。`missing_file` の項目は `range` を持たないので、二重に数えない。元の範囲は `missing_file` の項目の `unsavedRange` にも残し、`lost_unsaved` の項目は `unsavedRange` を持たない。2026-12-26）。**開始位置不明の行で WAV のファイルが残っているなら**（§9 の未保存の記録の手順 3 の `positionUnverified`）、`range` はなし（救済できなかったサンプルの位置と数を決めない。WAV の分は、その行の `invalid_header` などに入る）で、**未保存の記録の元の範囲（開始サンプルとサンプル数。分かっている値）を `unsavedRange` に別に残す**（(c) で未保存の記録を消した後も、例外確定した会議の表示（FR-FIN-02）と書き出しの目録（[export.md](export.md) §2・§4.2 の `unverifiedUnsaved`）が使う。確定した録音に入らないのはこの範囲のどこかで、範囲を欠落の値として示さない）。その連番の WAV の行の項目（行の検査の結果の種類。開始位置が不明な行はふつう `invalid_header`、ファイルが失われていれば `missing_file`、後で読めたハッシュの記録と合わなければ `hash_mismatch`。どれも `range` はなし）にも、`unrecovered` によらず同じ `unsavedRange` を入れる（サンプル数が同じで `lost_unsaved` の項目がない場合も、WAV が元の範囲より長い `inconsistent` の場合も、確かめられない未保存の記録があったことを失わない。2026-12-22、2026-12-23）。**`unsavedRange` を入れるどの項目にも、記録の印 `originalRangeConflicted` を `unsavedRangeConflicted` に写す**（食い違う記録の両方を含む範囲は実際の Chunk より広いことがあり、`lost_unsaved` の項目があっても、WAV に入りきらない分があることは確かではない。確定の後も書き出しの `lossCertain` を確定の前と同じ値にするため（[export.md](export.md) §2）。項目を作るかは印によらない。2026-12-27） |
| `unsavedInMemory(count:)` | 連番ごとに `lost_unsaved`（保持していた Chunk の範囲） | 連番を `discardedUnsavedSequences` にも入れる（件数はその数。PCM を解放した後に残した、開始位置が不明な WAV と同じ連番の記録は入れない。入れると、§6.3 の ③ が残った WAV を隔離する） |
| `sealingInProgress` | 入れない（例外確定に進まず、登録か未保存の保持のどちらかになるのを待って Barrier を評価し直す。§6.3 の ①） | — |
| `unknownLengthLosses(count:)` | 記録ごとに `interruption_drain`（連番は `followingSequence`、`position` は記録の `position`） | なし（長さを推定しない） |
| `unresolvedInterruptions(count:)` | 入れない（音声は失われていない。承認で、記録ごとに長さ「不明」の空白区間を作る・閉じる。途中か末尾かは §6.3 の①で決める。§6.3 の `interruptionGaps`） | — |

- 例外確定は、利用者の操作でだけ行う。起動時の復旧や自動の処理は、Barrier を通らない会議を `finalized` にしない（FR-FIN-02）。
- 例外確定の前に、確定した録音に入らない範囲（連番と、分かる場合は時間）を画面で示す（[ui.md](ui.md) §4.5）。
- ハッシュが合わない Chunk・ヘッダが不正な Chunk は削除しない。文字起こしの対象から外し、その区間を「利用できなかった区間」として表示する（[transcription.md](transcription.md) §6.2）。
- 同じ事象が 2 回届いても、2 回目は遷移の表にない組み合わせとして拒否される（例: `finalized` に `barrierPassed`）。

### 6.3 例外確定と遅れた登録

基本設計 §5.2 の「例外確定と遅れた登録」を、本書の形式（§3.1・§3.3）で行う。利用者が承認した `lossRecord` と確定した録音を、承認の後に変えない。

| 順 | 処理 | 失敗・終了した場合 |
| --- | --- | --- |
| ① 破棄の対象の固定 | `MeetingStore` の中断点を含まない 1 つのメソッドで、その時点のメモリ上の未保存 Chunk（再試行で確定中のものを含む）の連番・開始サンプル・サンプル数を固定し、試行の識別子（UUID）を発行して `lossRecord`（承認の日時・`entries`・`discardedUnsavedSequences`）を組み立てる。承認の画面に示した対象と違う場合（その間に登録が完了した・未保存が増えた・`sealingInProgress` がある・対象の連番の登録の取引を発行済みで結果がまだ届いていないなど）は進まず、Barrier を評価し直して承認を求め直す（発行済みの登録の取引は、結果が届いてから評価し直す。①は発行済みの取引の結果を待たずに固定しない）。結果の待ちには、停止の時点の確定中の Chunk の登録と同じ時間の上限（基本設計 [storage.md](../02-basic-design/storage.md) §5.2）を置く。上限を過ぎても戻らない取引は、§5.1 の「止まった書き込み」と同じく `sqlite3_interrupt` で取り消させ、失敗が届けばその Chunk は未保存のまま①を評価し直す（破棄の対象に入る）。取り消しても戻らない間は（DB の書き込みの錠が放されないので (b) も行えない）、例外確定に進めない理由（保存の処理が止まっている）を承認の画面に出し、利用者の再試行で①からやり直す（次の起動の復旧の後は、確定待ちからやり直せる）。固定した時点から、その会議の Chunk の登録の取引を**発行しない**（同じメソッドの中で `heldRegistrations` にその会議の空の列を入れる。§4.4 の「登録の保留」。下の「①の後の登録」）。**長さが分からない中断**（§6.1 の `unresolvedInterruptions`）があれば、同じメソッドで、その記録ごとに承認で作る・閉じる空白区間も固定する: ⓓ-2 の記録は排出の完了の位置（`drainedAtSample`）に新しい空白区間を作り（理由・開始は記録の値、`interruptionId` は記録の識別子）、ⓑの例外の記録は待つ再構築の開いた空白区間を閉じて記録を関連付ける（理由・位置・開始は再構築のまま。記録の理由と事象時刻を `interruptionReason`・`interruptionEventAt` に写す。2 つ目の空白区間は作らない）。どちらも長さと終了時刻は「不明」（`null`）で、長さを推定しない（[recording.md](recording.md) §5.4、UD-11）。**再開したかは、承認の後に残る音声で決める:** その位置より後に保存済みの Chunk の音声があれば（照合 g のⓑ・ⓓ-2 の「位置より後に音声がある」と同じ比べ方: 登録済みで開始サンプルの分かる行の終わり（開始サンプル + サンプル数）がその位置より後。空白区間は Chunk の境目にも途中にもありうるので、開始ではなく終わりで比べる。行のファイルの状態は問わない（承認の後も行と位置が残る）。この承認で破棄しない）「はい」（途中の空白区間）、なければ「いいえ」（末尾の空白区間。割り込み中に終了した会議の末尾の空白区間と同じ形。正確でない時刻の印の起点にはなる: 後の位置に別の空白区間が残れば、その時刻に印が付く。[export.md](export.md) §8。2026-12-27）とする。後の音声がメモリ上の未保存の Chunk（この承認で破棄する）と未保存の記録の元の範囲（失われた未保存。(c) で記録を消す）だけなら「いいえ」になる（照合 g のⓑと停止の後の解消は、未保存の記録だけでも後の音声があるとして記録を残すが、その音声は承認の後に残らない。2026-12-22）。中断ごとの結果（記録の `interruptionId`・空白区間の位置（ⓓ-2 は `drainedAtSample`、ⓑの例外は待つ再構築の空白区間の位置）・途中か末尾か・後に使える録音データが残るか）は、同じ規則で求めて承認の画面に示し（§6.2 の手順 5b、[ui.md](ui.md) §4.5）、①で固定した値と `interruptionId` ごとに比べる。1 件でも違えば（末尾の中断の件数が同じでも）、ほかの対象と同じく承認を求め直す（件数だけでは、どの中断が末尾になるかの違いを見落とす。2026-12-26）。**途中であることは、後の音声のファイルが残ることを示さない**（上のとおり行の位置で決めるので、後の行がどれも `missing` でも途中になる）。そこで「後に使える録音データが残るか」を別の値で持つ: 終わりがその位置より後の行（上と同じ比べ方）のうち、画面に示した Barrier の評価の検査の結果（§6.1）が `present` のものが 1 件でもあれば「残る」、なければ「残らない」とする（末尾の中断は常に「残らない」）。①では、直前の検査し直し（§6.2 の手順 7。全 Chunk を読み直し、画面に示した内容と同じことを確かめる）が書き戻した `file_state` から求めて比べる。その確かめの後に行の一覧か `file_state` が変わっていれば、固定せずに Barrier を評価し直して承認を求め直す。検査し直しで読んだ後に失われたファイルは、①では分からない（確定の後に WAV が失われた場合と同じく、承認した `lossRecord` を変えない）。2026-12-27。この値は承認の画面と①の比較にだけ使い、空白区間にも `lossRecord` にも書かない（使えないファイルは `lossRecord` の項目に残る。2026-12-27）。ⓑの例外の記録で `drainFinished` が false のものは、その識別子の欠落が `unknownLengthLosses` に永続化済みで、組み立てた `lossRecord` の項目に入っていることも確かめる（§6.1 の数え方の条件。満たさなければ進まず、Barrier を評価し直す）。画面に示した中断と違えば、ほかの対象と同じく承認を求め直す | — |
| (a) 意図の記録 | `meeting.json` に `finalizationIntent`（①の内容・`acknowledged_loss`・試行の識別子。①で固定した空白区間は `interruptionGaps`）を入れ、状態は `stop_requested` のまま（割り込みの記録も残したまま）新しい世代で書く（§5.1）。公開の文脈がその世代のディレクトリの同期の完了を通知するまで (b) に進まない | 書けない・上限切れ（rename が戻らない場合を含む）は、取引を始めずに (d) |
| (b) 取引 | 1 つの取引で、`status` を `finalized`、`finalization_mode`・`finalized_at`・`loss_acknowledged_at`・`finalization_attempt_id`、`loss_entries`、`discarded_unsaved_chunks`、`finalization_document_pending = 1` を書く（同期 `FULL`・`fullfsync` `ON`。§3.3）。`interruptionGaps` の空白区間も同じ取引で書く（`recording_gaps` の行の追加、またはⓑの再構築の空白区間の行の長さ・終了・再開と関連付けの 3 列の更新）。①の後にファイルの保存を終えた Chunk の登録は、**DB の取引そのものを発行せずに**、成否が決まるまでメモリ上で保留する（完了の通知だけを遅らせるのではない。`audio_chunks` に書く取引が (b) より前・(b) の結果が分かる前に確定しない） | 成否が分からなければ DB を読み直し、同じ `finalization_attempt_id` の `finalized` があるかで決める。決まるまで PCM を解放しない（保留した登録の Chunk は `seal` が `registrationHeld` を返し、呼び出し側は解放しない。§4.4 の「登録の保留」） |
| (c) 成功 | `meeting.json` を、`finalized`・`finalization`（試行の識別子つき）・`lossRecord`・`interruptionGaps` の空白区間を持ち、意図とその空白区間の割り込みの記録を除いた内容へ 1 回の書き換えで置き換える（空白区間と記録の削除を同じ世代に入れ、空白区間のないまま記録を除かない）。済んだら `finalization_document_pending` を 0 にする。PCM を解放し、未保存の記録を消し、保留した登録（発行していない取引）を ③ で拒否する（同じ会議の進行中の `seal` は待たない。§4.4 の「登録の保留」） | 置き換えに失敗したら再試行する（その間も意図と印は残る） |
| (d) 失敗 | 確定待ちに戻し、意図を除いた `meeting.json` の書き換えの完了（(a) と同じ同期まで）を待ってから、保留した登録の取引を通常どおり発行して Barrier を評価し直す（同じ会議の進行中の `seal` は待たない。§4.4 の「登録の保留」）。割り込みの記録は残り、`interruptionGaps` の空白区間は作らない（長さが分からない中断として、再び承認を求める） | 書き換えに失敗している間は保留を続けて新しい世代で再試行し、確定待ちの再試行・新しい例外確定を始めない。PCM と未保存の記録は残る |
| ③ 拒否 | Chunk の登録の取引は、確定済みの会議で、その連番が `discarded_unsaved_chunks` にあれば登録しない（`lossRecord` は変えない）。遅れた書き込みが残したファイル（`.part`・`.part.new`・正式名の WAV・ハッシュの記録）は、発行済みの書き込みがすべて戻り `meeting.json` にも `lossRecord` を書けた後に、会議の `quarantine/` へ移す（音声は消さない） | 移す前に終了しても、照合 a2（§9）が移す |

- **①の後の登録:** ①で固定してから (b) の成否が決まるまで、`MeetingStore` はその会議の Chunk の登録の取引（`audio_chunks` への書き込み）を発行せず、ファイルの保存を終えた Chunk を保留の一覧（`heldRegistrations`）に積む（ファイルの書き込みと同期は止めない）。`seal` の中断点（`await`）の後に届くどの登録の分岐（`discardDuplicateUnverifiable` の既存の WAV の登録などの直接の登録を含む）も、`registerOrHold` を通して同じく保留する（§4.4 の「登録の保留」）。①の時点で発行済み・結果待ちの取引があれば、①は固定しない（上の表）ので、(b) の前に `audio_chunks` へ書く取引は残らない。(b) が成功したら、保留した登録は ③ の規則で拒否する（`discarded_unsaved_chunks` にない連番は通常どおり登録する）。失敗したら (d) で発行する。
- 破棄の記録（`discardedUnsavedSequences`）は、`lossRecord.entries` の `lost_unsaved`（一部を救済した連番の残りの欠落など）と区別して持つ。③ と照合 a2 が拒否・隔離するのは、この連番だけである。
- 文字起こし・書き出しは、登録済みの Chunk の一覧だけから対象を決める（確定済みの会議のディレクトリを列挙して、登録のないファイルを使わない）。

---

## 7. 空き容量の縮退

満たす要件: FR-SAV-04・05、NFR-CAP-01、NFR-REL-05 ／ 決定: BD-STO-07

```swift
/// 空き容量の設計値（初期値。基本設計 §6）
public struct FreeSpaceTuning: Equatable, Sendable {
    /// DB・文字起こしの結果・書き出しの一時ファイルのために残す
    public var reserveBytes: Int64 = 200_000_000
    /// 1 分あたりの録音のデータ量（16,000 × 2 × 60）
    public var bytesPerMinute: Int64 = 1_920_000
    public var warnAtStartMinutes: Int64 = 120
    public var warnWhileRecordingMinutes: Int64 = 30
    public var criticalMinutes: Int64 = 10
    /// メモリ上に保持する未保存の Chunk の上限
    public var maxUnsavedChunks = 20

    public init() {}
}

public enum FreeSpaceStage: String, Sendable, CaseIterable, Comparable, LogSymbolSource {
    case normal
    /// 段階 1（警告）
    case low
    /// 段階 2（最上位の警告。開始は確認つき）
    case critical

    public static func < (lhs: FreeSpaceStage, rhs: FreeSpaceStage) -> Bool {
        lhs.order < rhs.order
    }

    private var order: Int {
        switch self {
        case .normal: 0
        case .low: 1
        case .critical: 2
        }
    }
}

public enum FreeSpacePolicy {
    /// 録音できる残り時間（分）。予備を引いて、負なら 0
    public static func remainingMinutes(availableBytes: Int64, tuning: FreeSpaceTuning = FreeSpaceTuning()) -> Int64 {
        max(0, availableBytes - tuning.reserveBytes) / max(1, tuning.bytesPerMinute)
    }

    public static func stage(
        availableBytes: Int64, isRecording: Bool, tuning: FreeSpaceTuning = FreeSpaceTuning(),
    ) -> FreeSpaceStage {
        let minutes = remainingMinutes(availableBytes: availableBytes, tuning: tuning)
        if minutes < tuning.criticalMinutes {
            return .critical
        }
        return minutes < (isRecording ? tuning.warnWhileRecordingMinutes : tuning.warnAtStartMinutes) ? .low : .normal
    }
}
```

基本設計 §6 の初期値を、そのまま最終値にする（TST-DEV-06 の結果で見直す）。

| 設計値 | 値 | 意味 |
| --- | --- | --- |
| 予備（`reserveBytes`） | 200 MB | DB・文字起こしの結果・書き出しの一時ファイルのために残す |
| 1 分あたりのデータ量 | 1,920,000 バイト | 16,000 × 2 × 60 |
| 段階 1（開始時） | 残り 120 分未満 | `low`。録音の開始の前に「あと約 N 分録音できます」を表示する |
| 段階 1（録音中） | 残り 30 分未満 | `low`。録音は続ける |
| 段階 2 | 残り 10 分未満 | `critical`。最上位の警告。新しい録音の開始は確認つきにする（[recording.md](recording.md) §3.4 の手順 4） |
| 保持の上限（`maxUnsavedChunks`） | 20 Chunk | メモリ上に保持する未保存の Chunk の上限（約 10 分・約 18 MiB） |

| 項目 | 設計 |
| --- | --- |
| 値の出どころ | `FreeSpaceProviding.availableBytes()`。本番の実装（`VolumeFreeSpace`）は、保存ルートの `volumeAvailableCapacityForImportantUsage` を読む |
| 確かめる時点 | 録音の開始の前と、**Chunk の確定のたび**（タイマーで監視しない。BD-STO-07）。段階が変わったらログ `free_space_stage_changed` を出し、画面へ渡す（[recording.md](recording.md) §9） |
| 値を読めない | 段階を変えない（前の段階のまま）。書き込みの失敗の捕捉（段階 3）が最後の防衛線である |

段階 3（書き込みの失敗）と物理的な限界:

| 順 | 処理 |
| --- | --- |
| 1 | `seal` が失敗したら、`RecordingService` がその Chunk（`AssembledChunk` と VAD の結果）をメモリの保持の列に入れる。**録音は止めない** |
| 2 | `recordUnsaved` で未保存の記録を DB に残し、`meeting.json` にも書く（§5）。記録の書き込みが失敗したら、次の Chunk の確定のたびに再試行する |
| 3 | 問題 `chunk_unsaved` を表示する（保持中の件数と、「アプリが終了するとこの分は失われる」こと。FR-SAV-05） |
| 4 | 次の Chunk の確定のたびに、保持の列を古い順に `seal` し直す。成功したものを列から除く（未保存の記録は、Chunk の登録と同じ取引で消える。既存の WAV を開始位置不明で登録した連番の記録は残る。§4.4）。1 つ失敗したら、それより新しいものは試さない（順序を保つ） |
| 5 | 保持の列が上限（20）に達したら、録音の状態遷移へ `stopRequested(disk_full)` を渡す。保持中の Chunk の失敗の分類がすべて容量の不足（`disk_full`）と判定できない場合（権限・破損・混在・判定できない）は `stopRequested(write_failed)` を渡す（並びは同じ。基本設計 §6 の「停止理由」。[recording.md](recording.md) §5.2）。保持中の Chunk はメモリに残したまま、会議は確定待ちになる（Barrier は `unsavedInMemory` で不成立） |
| 6 | 確定待ちの間は、前面への復帰時と、確定待ちの画面の表示時に空き容量が「保持分のバイト数 + 予備」以上になっていたときに、1 回ずつ自動で再試行する（§6.2 の手順 2）。利用者はいつでも再試行を操作できる |

- 原因は容量に限らない（権限・破損など）。原因によらず同じ動作にし、原因は `StorageFailureKind` として未保存の記録とログに残す。
- 追記（`appendPart`）の失敗は、その Chunk の確定まで保留する。確定のときに、メモリ上の PCM から全体を書き直すので（§4.4 の手順 1）、追記の失敗だけでは音声を失わない。
- 緊急書き出し（[export.md](export.md) §7）は保持分を書き出すだけで、未保存の記録は消さない。
- 上限を置くのは、際限なく貯めると OS にアプリごと終了させられ、保持分をすべて失うためである（NFR-REL-05）。

---

## 8. 保護クラスとバックアップ除外

満たす要件: SEC-DAT-01〜04 ／ 決定: BD-STO-04・05

```swift
/// 会議ディレクトリの保護の状態（基本設計 §7.1）
public enum ProtectionState: String, Sendable, CaseIterable, Codable, LogSymbolSource {
    /// 処理中（completeUntilFirstUserAuthentication）
    case open
    /// 保管に上げたいが、端末がロック中で保留している
    case sealPending = "seal_pending"
    /// 保管（complete）
    case sealed
}

public enum ProtectionAction: Equatable, Sendable {
    case none
    /// 会議ディレクトリの下をすべて complete にする
    case seal
    /// 会議ディレクトリの下をすべて処理中の保護クラスに戻す
    case unseal
}

public enum ProtectionPolicy {
    /// hasUnfinishedWork: 録音中・確定待ち・未完了のジョブ・書き出し中・未保存の Chunk のどれかがある
    /// restoredInThisProcess: このプロセスで、会議ディレクトリの下を処理中の保護クラスに戻し終えた
    /// （保管への切り替えを始めると偽に戻る。再起動の後は偽）
    /// next は、action が全部成功した後に記録する状態（unseal が途中で失敗したら、記録は変えない）
    public static func review(
        current: ProtectionState,
        hasUnfinishedWork: Bool,
        isProtectedDataAvailable: Bool,
        restoredInThisProcess: Bool,
    ) -> (next: ProtectionState, action: ProtectionAction) {
        if hasUnfinishedWork {
            // 保管中の会議を再処理するのは利用者の操作からだけで、そのとき端末はロック解除されている。
            // open・seal_pending でも、保管への切り替えの途中の失敗で一部が complete のことがあり、
            // 記録だけでは見分けられないので、戻し終えたと分かるまで戻す
            if current == .sealed || !restoredInThisProcess {
                return (.open, .unseal)
            }
            return (.open, .none)
        }
        switch current {
        case .sealed: return (.sealed, .none)
        case .open, .sealPending: return isProtectedDataAvailable ? (.sealed, .seal) : (.sealPending, .none)
        }
    }
}
```

| 項目 | 設計 |
| --- | --- |
| 未完了の作業（`hasUnfinishedWork`） | 次のどれかがある: 会議の状態が `recording`・`stop_requested`・`finalizing`・`transcribing`、`pending`・`processing` のジョブ、メモリ上の未保存の Chunk、未保存の記録、進行中の書き出し、進行中の削除 |
| 見直す時点 | すべて `ProtectionCoordinator.review` を通す（下の「持ち主の型」）。副作用 `reviewProtection`（確定・文字起こしの完了。[architecture.md](architecture.md) §5）、書き出しの完了、再文字起こし・失敗区間の再試行・書き出しの開始（処理中へ戻す）、および下の「保留の解消」 |
| 保管への切り替え（`seal`） | 会議ディレクトリの下のファイルを 1 つずつ `complete` にし、最後に各ディレクトリを `complete` にする。全部が成功してから、`protection_state` を `sealed` にする。途中で失敗したら `open` のままにして、次の見直しでやり直す（属性の設定は、何度行っても同じ結果になる） |
| 処理中へ戻す（`unseal`） | 各ディレクトリ、ファイルの順に「最初のロック解除まで」へ戻し、**全部が成功してから** `protection_state` を `open` にする（`seal` と同じく、記録を最後に書く）。途中で失敗・終了したら `sealed` のままにして、次の受け付けで最初から戻し直す（属性の設定は、何度行っても同じ結果になる）。ジョブの作成・書き出しは、戻し終えて受け付けた後にだけ始める。戻せないまま作業を受け付けなかった会議は、一部のファイルが「最初のロック解除まで」のまま `sealed` として残りうる（処理中の会議と同じ保護クラス。次の受け付けで戻し直し、作業の後の見直しで保管に上げる） |
| 新しく作るファイル | 常に「最初のロック解除まで」で作る（§4.1）。保管中の会議にはファイルを作らない（作る前に必ず処理中へ戻す） |
| SQLite | 常に「最初のロック解除まで」（開くときのフラグ。§3.4）。`-wal`・`-shm` と、移行の前の複製も同じ |
| 対象の外 | `db/`・`tombstones/`・`tmp/`・保存ルートの直下の `quarantine/` は、常に「最初のロック解除まで」のままにする |

**持ち主の型（基本設計 §7.1 の申し送り）:** 保管の判定・保護クラスの書き込み・作業の受け付けの順序は、`ProtectionCoordinator`（保存ルートに 1 つの actor。`MeetingStore` とは別の actor）が決める。

```swift
/// 保管の判定・保護クラスの書き込み・作業の受け付けを、会議ごとに直列にする持ち主（基本設計 §7.1）
public protocol ProtectionCoordinating: Sendable {
    /// 作業（文字起こし・再試行・再文字起こし・不足分の作成・起動時の回収・書き出し）を始める前に呼ぶ。
    /// 保管への切り替え中ならその完了を待ち、保管中なら処理中に戻したことを確かめてから受け付ける
    func accept(_ work: ProtectedWork, for meeting: MeetingID) async throws(ProtectionFailure) -> WorkLease
    /// 作業の後始末（完了・失敗・取り消し）が終わったら呼ぶ。最後の作業なら保管を判定し直す
    func release(_ lease: WorkLease) async
    /// 見直しの時点（上の表）・seal_pending の解消・起動時の復旧の手順 9 で呼ぶ
    func review(_ meeting: MeetingID) async
}
```

| 項目 | 設計 |
| --- | --- |
| 会議ごとの状態 | 受け付けた作業の集合（`WorkLease`。受け付けから後始末の終わりまで）と、進行中の操作（なし・保管への切り替え・処理中への戻し。どちらも 1 つの `Task`） |
| 1 つの操作 | 保管の条件の判定（`ProtectionPolicy.review`）から、会議ディレクトリ全体の保護クラスの書き込みと `protection_state` の記録の完了までを 1 つの `Task` にする。**`await` の前に進行中の操作を状態に入れる**ので、待つ間の再入で `accept` が割り込んでも、その操作の完了を待ってから判断する |
| 受け付け（`accept`） | 進行中の操作があればその完了を待つ。会議が `sealed` なら処理中への戻しを同じく 1 つの操作で行い、成功を確かめてから受け付ける（失敗したら受け付けず `ProtectionFailure` を返す。`ProtectionFailure` は、戻しの書き込みで失敗した `StorageFailure` を持つ）。**`open`・`seal_pending` の会議でも、このプロセスで戻し終えたと分かっている場合（下）を除き、受け付けの前に同じ戻しを行う**: 保管への切り替えが途中で失敗・終了すると、記録は `open`（または、その後の見直しで `seal_pending`）のまま一部のファイルだけが `complete` になり、記録だけでは見分けられないため。戻しが全部成功するまで受け付けない。`seal_pending` は取り消して `open` にする。戻し終えた会議は、保管への切り替えを始めるまでメモリ上で「戻し済み」として持ち、次の受け付けで戻しを省く（再起動の後は持たないので、もう一度戻す）。この判断は `ProtectionPolicy.review` の `restoredInThisProcess` で行う（`ProtectionCoordinator` は「戻し済み」の値を渡し、返った `action` に従うだけで、自分では判断しない）。受け付けた作業がある間は保管しない |
| 呼ぶ側 | `TranscriptionService`（開始・再試行・再文字起こし・不足分の作成・起動時の回収）と `ExportService`（開始）は、`accept` が返してから、ジョブを作る・ファイルを開くなどの作業を始める。**書き出しの受け付けは [export.md](export.md) §3.1 の手順 3 の 1 点だけ**で、その前に行うのは要求の検査と `MeetingStore` のメモリ上のスナップショットの取得（ファイルを開かない）だけである。一時のディレクトリの作成も受け付けの後に行う。受け付けに失敗した書き出しは `ExportFailure.storage`（`ProtectionFailure` が持つ `StorageFailure`）を返し、一時のディレクトリを作らない。緊急書き出しは `accept` を通さない（会議ディレクトリを読まず、書くのは `tmp/` かメモリ上のデータだけ。export.md §3.1 の注記）。`seal_pending` の解消と起動時の復旧の手順 9 も `review` を通す |
| 通さないもの | 録音の継続と Chunk の書き込み（録音中・確定前の会議は保管の対象にならない）。`ProtectionCoordinator` は `MeetingStore` を待たせない: 保護クラスの書き込みは `FileSystem` で自分で行い、`protection_state` の記録だけを `MeetingStore` に依頼する |
| 試験 | `ProtectionPolicy.review` を、`current`（3 つ）× `hasUnfinishedWork` × `isProtectedDataAvailable` × `restoredInThisProcess` の 24 通りの表で網羅する（未完了の作業があり、`sealed`、または戻し済みでない `open`・`sealPending` なら `(.open, .unseal)`、戻し済みの `open`・`sealPending` なら `(.open, .none)`。未完了の作業がなければ、`restoredInThisProcess` によらずこれまでの結果）。差し替えの `FileSystem` で保護クラスの書き込みを止め、その間に `accept` を呼ぶ。書き込みの完了まで受け付けが返らず、返った後は会議が `open` で、作業が `complete` の会議で動かないこと。戻しの途中のファイルで失敗させると、`protection_state` が `sealed` のまま受け付けず、次の `accept` で最初から戻し直して全部を戻してから受け付けること。保管への切り替えの途中で失敗させた（`open` のまま一部が `complete`）会議と、再起動を模して `ProtectionCoordinator` を作り直した後の同じ会議で、`accept` が戻しを全部終えてから受け付けること |

**保留（`seal_pending`）を解消するきっかけ**（基本設計の申し送り）は、次の 3 つである。どれも、`ProtectionPolicy.review` を `sealPending` の会議に対して呼び直す。

| きっかけ | 検知の方法 |
| --- | --- |
| 保護データを読めるようになった | `DeviceConditionsProviding.changes()` の `isProtectedDataAvailable` が偽から真になった（アプリ側のアダプタが、保護データの通知を写す。[architecture.md](architecture.md) §6） |
| 前面への復帰 | 画面の Store が、前面に戻ったことを手順へ渡す（[ui.md](ui.md) §5）。前面にいるとき、端末はロック解除されている |
| 起動 | 起動時の復旧の手順 9（§9） |

- 保管中（`sealed`）の会議を再処理するのは、利用者の操作から始まる場合だけである。操作の時点で端末はロック解除されているので、そこで処理中へ戻す（基本設計 §7.1）。
- 原音の再生は、保管中のまま読む（前面でしか行わない）。
- バックアップ除外は §2.3 のとおりである。除外の結果、アプリの削除・端末の復元・Personal Team の失効後の削除で録音はすべて消える。このことを初回説明と設定画面で示す（[ui.md](ui.md) §4.1・§4.6）。
- アプリ独自の暗号化（SEC-DAT-08）は MVP で行わない（基本設計 §7.3）。

---

## 9. 起動時の復旧

満たす要件: FR-RCV-01・02・04、SEC-INP-03、INV-10 ／ 決定: BD-STO-08

`RecoveryService.run()` が、録音を開始できるようになる前に 1 回実行する（[architecture.md](architecture.md) §10.1 の手順 6）。手順は基本設計 §8 の 9 つで、順序を変えない。

| 順 | 処理 | 使うもの |
| --- | --- | --- |
| 1 | 保存ルートの属性を検証する | `StorageRoot.prepare()`（§2.3） |
| 2 | DB を開く。壊れていれば退避して作り直す | §3.5。作り直した・`db/rebuild-pending` が残っている場合は、手順 4 の対象を全会議にする |
| 3 | 削除の続きを行う | `tombstones/` の記録と、DB の墓標のある会議（§10 の手順 2 から）。**照合より先に行う** |
| 4 | 会議を照合する | 下の「照合」。DB の状態が `finalized`・`transcribing`・`transcribed` の会議は、DB が壊れていない通常の起動でも、状態と確定の記録を DB と `meeting.json` で比べ、どちらかが食い違えば、DB の状態と確定の記録（`meetings.finalization_mode`・`finalized_at`・`finalization_attempt_id` から作る `finalization`）を、1 回の書き換え（§5.1 の新しい世代の原子的な置き換え）で `meeting.json` に書き直す。状態だけを書き直して `finalization` を欠いた・古いままにしない（後で DB を作り直すと、`meeting.json` の `finalization` から確定の方式と日時を戻すため。§3.1）（例: DB が `finalized`・`meeting.json` が `transcribing`。文字起こしの開始が失われた会議で、ジョブを作らず、文字起こしを始めない。基本設計 §13 の「開始が失われた会議の状態の書き直し」）。ほかの照合（Chunk など）は行わない。DB を作り直した会議では、加えて版のファイルの索引を戻す（照合の h） |
| 5 | `recording` のまま残っていた会議を `stop_requested` にする | 事象 `stopRequested`。理由は、長さと終了時刻が「不明」で再開しなかった空白区間（照合の g が閉じたもの。`pendingInterruptions` から作ったものを含む）が永続データにあれば `interruption_unresumed`、なければ `terminated`（手順 4 と 5 の間で落ちても、次の起動で同じ理由になる。照合の g が解消せずに残した記録（[recording.md](recording.md) §5.4 のⓓ-2）は空白区間を作らないので数えない）。検出時刻は起動の時刻 |
| 6 | `stop_requested`・`finalizing` の会議の Barrier を評価し、通れば `finalized` にする | §6.2 の手順 3〜5（メモリ上の未保存は 0 件）。通らなければ確定待ちとして残す。`finalizing` のまま残っていた会議は、先に `barrierFailed` で `stop_requested` に戻してから評価する。照合の g の後に残る記録が「長さが分からない中断」（[recording.md](recording.md) §5.4 のⓓ-2 とⓑの例外。§6.1）だけの会議は、Barrier を評価し、その記録を不成立の理由 `unresolvedInterruptions` に加える（**自動では確定しない**。確定待ちで承認を求め、承認による例外確定（§6.3）で解消する。UD-11）。**それ以外の記録が残る会議（照合の g の永続化が失敗したもの。ⓑで残した記録の欠落だけの書き込みが失敗したものを含む）は、Barrier を評価せず確定待ちのまま残す**（同 §5.4 の「停止と確定での扱い」） |
| 7 | `processing` のジョブを回収し、`transcribing` の会議の不足したジョブを作る。作り直しの保留（`rebuild_hold`）のある会議はジョブを作らず、実行もしない | [transcription.md](transcription.md) §5.4 |
| 8 | 書き出しの一時ファイルを削除する | [export.md](export.md) §6 |
| 9 | 保留中の保護クラスの切り替えを行う | §8（保護データを読めるときだけ） |

- 何度実行しても同じ結果になり、途中で落ちても次の起動で続きを行える（各手順が、状態を読んでから必要な分だけを行う）。
- 手順 2 の印（`db/rebuild-pending`）を消す条件は、基本設計 §8 のとおりである: 全会議の照合が完了し、かつ保護データを読めずに照合できなかった会議が残っていないこと。壊れていて読めない `meeting.json` は、「読めない会議」として一覧に出した時点で照合の済んだ会議として数える。
- 復旧の結果（`stop_requested` にした会議の数、救済した Chunk の数、隔離した数、DB を作り直したか、DB を作り直した場合は照合（c・d）でハッシュが合わなかった Chunk の数（`hash_mismatch`）と、ハッシュの記録がない・読めないために照合できなかった Chunk の数（`invalid`）と、作り直した会議で隔離した書きかけの数（`quarantined`。この起動の救済で隔離したものと、`quarantine/` の `part-*.wav.part` から戻したものの両方））を値として返し、起動後に 1 回表示する（[ui.md](ui.md) §4.7）。ログは `recovery_completed`・`part_file_salvaged`・`part_file_quarantined`・`database_quarantined` を出す。

**照合**（会議 1 件について、会議ディレクトリと DB を突き合わせる。BD-STO-08）:

| 順 | 処理 |
| --- | --- |
| a | `meeting.json` を読んで検証する。読めなければ「読めない会議」として記録し、この会議の残りの手順を行わない（ファイルは変えない）。DB に行がなければ、`meeting.json` から行を作る（`tombstones/` に記録がある会議は作らない）。`meeting.json` が `transcribing` を記録していれば、同じ取引で `waiting_reason` を `rebuild_hold` にする（作り直しの保留。照合のやり直しで、既にある行の保留は外さない。基本設計 §3.1・§8 の手順 2） |
| a2 | **例外確定の意図を解決する**（c の救済・登録より前。基本設計 §5.2 の④・§8）。`meeting.json` に `finalizationIntent` があれば: DB が残っていれば DB を正とし、同じ `finalization_attempt_id` の `finalized` の行があれば §6.3 の (c) の続き（意図を除き、`interruptionGaps` の空白区間を入れてその割り込みの記録を除いた `meeting.json` への置き換え → 印を 0）、なければ (d) の続き（意図を除いた書き換え。状態は `stop_requested` のまま）を行う。**DB を作り直す場合**は取引の成否を確かめられないので、意図を成立したものとして、意図の内容から `finalized`・`finalization`・`lossRecord`・`loss_entries`・`discarded_unsaved_chunks` と `interruptionGaps` の空白区間（`recording_gaps`。その割り込みの記録は除く）を新しい DB と `meeting.json` に復元する。意図がなく `lossRecord` がある会議は、`lossRecord` から `loss_entries`・`discarded_unsaved_chunks` を戻す（DB を作り直した場合）。DB の印（`finalization_document_pending = 1`）が残り意図がない場合は、置き換えが済んでいるので印を 0 にする。そのうえで、確定済みの会議の `discardedUnsavedSequences` の連番のファイル（`.part`・`.part.new`・正式名の WAV・ハッシュの記録）を、救済・登録せず会議の `quarantine/` へ移す（`lossRecord` は変えない。ほかの理由の欠落の連番は対象にしない） |
| b | `mic/` を一覧する。`{連番}.sha256.json.tmp` と、会議ディレクトリの `meeting.json.g*.tmp`（§5.1）は削除する（記録として扱わない）。`{連番}.wav.part.new` は削除しない（c で扱う） |
| c | 先に、会議の `quarantine/` の `part-{連番}.wav.part` を一覧し、その連番の行が DB にないものを `quarantined` として登録し、`meeting.json` の `quarantinedSequences` にない連番を足す（DB を作り直した場合と、前の復旧が隔離の rename の後・登録の前に終わった場合の両方。行がある連番は変えない）。そのうえで、書きかけ（`{連番}.wav.part`）を、連番の小さい順に救済する（下の「書きかけの救済」）。段階 3 の再試行の書きかけ（`{連番}.wav.part.new`。§4.4 の `completePart`）が残っている連番は、救済の前に基本設計 §8 の「段階 3 の再試行の書きかけ」の行のとおり `.part` と突き合わせ、救済に使う 1 つを `.part` に決める（選ばなかった方は、先頭が一致すれば消し、一致しなければ競合の版として隔離する）。どちらも Barrier の評価（手順 6）より前に行うので、隔離した連番を欠いたまま確定しない |
| d | 正式名のファイルがあり DB に行がないものを、検査（§6.1 の順 2〜5）のうえで登録する。**開始サンプルは、同じ連番のハッシュの記録の `startSample` を使う**（§3.2。前の Chunk のファイルから求めない）。**記録がない・読めない場合は、同じ連番の競合 `record_unreadable`・`record_missing` の行の `incoming_start_sample` を使わない**（`incoming_sha256` が WAV から計算し直した値と一致しても、来た Chunk の開始サンプルは WAV を元に公開したときの位置の証拠にならない。同じ内容で位置だけが違う再試行がありうる（§4.4 の「開始サンプルの食い違い」）。§4.4 の `discardDuplicateUnverifiable`・`quarantineWithoutRecord` も行がなければ開始位置を不明として登録するので、競合の記録の後・登録の前に終了した場合も、終了しなかった場合と同じ位置になる。2026-12-20）。記録がない・読めない・`startSample` を持たない場合は、開始位置を不明（`start_sample` が `NULL`）として `invalid` で登録し（`register` とは別の入口 `ChunkTable.registerWithUnknownStart`: 1 取引で、`start_sample` を `NULL`・`file_state` を `invalid` にして行を作り、`total_samples` を更新せず、同じ連番の未保存の記録を消さない（照合 f が扱う。`seal` の途中で終了した連番も、元の範囲は `.part` を動かす・消す前に DB と `meeting.json` に書いた記録に残っている（DB を作り直した場合も `meeting.json` から読める）。`seal` の経路の扱いは §4.4 の「位置の分からない WAV の登録」）。`sample_count` には、§6.1 の順 3 の検証（`WAVHeader.validate`。ヘッダとファイルの大きさ）に通ったヘッダのサンプル数を、行を書く前に読んで入れる。行を作る前なので、順 3 の「サンプル数が行と違う」の照合は当てはまらず、このサンプル数と比べる DB の値はほかにない。ヘッダが順 3 の検証に通らない WAV の `sample_count` の値は保存の実装で決める（§15）。`ChunkRow.startSample` は seal の経路では常に分かっているので、`register` は変えない）、その連番を「位置の分からない録音」として復旧の結果に数え（[ui.md](ui.md) §4.7）、Barrier の不成立の理由にする（位置を推定しない）。DB を作り直した場合は、WAV のない連番もハッシュの記録があれば、記録の開始サンプルとサンプル数で行を作って `missing` にする（記録は WAV と別のファイルなので、WAV が失われても失われた音声の位置を示せる） |
| e | DB に行がありファイルがないものを `missing` にする。`start_sample` が `NULL` の行（d または §4.4 の `seal` で登録した位置の分からない録音）も同じく `missing` にし、`start_sample` は `NULL` のまま残す（§3.3 の `audio_chunks` の行。「位置が分からず、ファイルもない」状態） |
| f | 未保存の記録を突き合わせる（下の「未保存の記録」） |
| g | `finalized` の会議の `meeting.json` に割り込みの記録が残っていれば、不整合として、確定の状態・`lossRecord`・空白区間を変えず記録も消さずに、ログと復旧の結果に記録する（[recording.md](recording.md) §5.4 の「停止と確定での扱い」）。それ以外の会議で、`meeting.json` に割り込みの記録（`pendingInterruptions`。§3.1）があれば、先に列の順に 1 件ずつ、[recording.md](recording.md) §5.4 の「起動時の復旧での扱い」の判定ⓐ〜ⓓで空白区間に置き換える。**欠落を作る解消は、①欠落（`meeting.json` の `unknownLengthLosses` に、割り込みの記録の識別子で 1 件だけ。あれば足さない）と空白区間を入れ、記録を残したままの `meeting.json` の新しい世代を書き終える → ②DB の取引（`recording_gaps` の行の追加、または再構築の空白区間の `interruption_id`・`interruption_reason`・`interruption_event_at` の更新）→ ③記録を除いた `meeting.json` の新しい世代、の順で行い、欠落を含む世代より前に記録を除かない**（DB の空白区間だけが残って欠落が失われる途中の状態を作らない）。ⓐ記録の識別子の欠落が `unknownLengthLosses` にあれば、②・③を続ける（空白区間は同じ識別子で 1 つだけ。欠落は足さない）。**ただし、ⓑの記録を残す条件（下）に当たる記録は、欠落があってもⓐで扱わず、ⓑで判定する**（ⓑで記録を残すときに足した欠落を解消の途中と取り違えて、承認なしに関連付けて記録を除かないため）。ⓑ記録に `awaitedRebuildGeneration` があり、同じ会議の DB の `recording_gaps` か `meeting.json` の `gaps` にその世代（`rebuild_generation`・`rebuildGeneration`）の空白区間があれば、先に、その空白区間がどちらでも開いたまま（`resumed` が null。どちらかで閉じていれば閉じた側の値を使う）で、その位置より後に c〜f の後の音声（保存済みの Chunk・未保存の記録の元の範囲）があるかを確かめ、当たれば `drainFinished` によらず記録を残す（関連付け・記録の削除を行わず、済んでいた関連付けは戻さない。長さを推定しない。**`drainFinished` が false なら、長さが不明の欠落 `interruption_drain` を記録の識別子で 1 件、欠落だけの書き込みで永続化する**（欠落だけの書き込み: 欠落だけを足した `meeting.json` の新しい世代を、記録を残したまま書き終える。記録の識別子の欠落がすでに `unknownLengthLosses` にあれば書かない（ⓐのただし書きでⓑへ回した記録。欠落を重ねない）。**この書き込みを書き終えるまでは、記録を「長さが分からない中断」（§6.1）に数えない**（書き込みが失敗したら、記録は永続化を再試行で待つ記録として残り、手順 6 は Barrier を評価せず確定待ちに残す。その後の確定の再試行は、[recording.md](recording.md) §5.4 の「停止と確定での扱い」の「ⓐ・ⓑの例外」で欠落だけの書き込みを先に行い、書き終えてから数える。承認で `lossRecord` に写す欠落が永続化される前に承認を求めない）。上の①と違って空白区間を入れも変えもせず、待つ再構築の空白区間は開いたまま、`interruptionId`・`interruptionReason`・`interruptionEventAt` を写さない（関連付けない）。②の DB の取引と③の記録の削除は行わない。欠落は承認の前は Barrier の `unknownLengthLosses` に、承認の後は `lossRecord` に残り、記録を関連付けても消さない（§6.3 の①）。後の音声の有無によらず、印のない記録の欠落を落とさない。**欠落の位置（`position`）は、待つ再構築の空白区間の位置より前に始まる c〜f の後の音声（開始位置の分かる保存済みの Chunk・未保存の記録の元の範囲）の終わりのうち最も後ろとし、空白区間の位置を超えるものは空白区間の位置で数える（そのような音声がなければ 0）。`followingSequence` は、その位置を決めた音声の連番 + 1（空白区間の位置で数えた音声は、位置の直後の音声もその音声なので、その音声の連番。なければ 0）**（決定。2026-12-18。再構築の空白区間は割り込みより前に開き、再構築の間は音声を受け付けないので、割り込みの前に受け付けた音声は空白区間の位置までにある。再開の後の音声の末尾には置かず、再開の後の音声の連番も使わない。空白区間の位置は開いた時に決まり、DB と `meeting.json` で同じ値。空白区間の位置で数えるのは、再構築の空白区間が Chunk の途中にありうるため（[recording.md](recording.md) §6）。空白区間の位置より後に音声がなければ、この値は下の関連付ける場合の「c〜f の後の音声の末尾」と同じになる。位置は 0 以上なので、承認で `LossEntry.position` に写しても `validated()` を通る）。ⓓの記録を残す場合と同じ扱いで、承認では新しい空白区間を作らず、この開いた空白区間を長さ「不明」で閉じて記録を関連付ける（§6.3 の①）。承認の前の書き出しの目録では、DB に済んでいた関連付けが残っていても、この空白区間を識別子なし・長さ `null` で `gaps` に、記録を `unresolvedInterruptions` に載せる（[export.md](export.md) §3.4・§4.2）。[recording.md](recording.md) §5.4 のⓑ）。当たらなければ、その空白区間の `interruption_id` に記録の識別子を入れ（一方でだけ閉じていれば、閉じた値（長さ・終了時刻・`resumed`・`end_is_arrival_bound`）を他方にも写し、`meeting.json` では記録を除く世代にその値を入れる。開いたままの世代で記録を除かない。新しい空白区間は作らない。空白区間の理由・位置・開始は再構築のまま。記録の理由と事象時刻は空白区間の `interruptionReason`・`interruptionEventAt`（DB の `interruption_reason`・`interruption_event_at`）に写す）、記録の `drainFinished` が false の場合だけ、c〜f の後の音声の末尾に長さが不明の欠落 `interruption_drain` を 1 件作る（排出の完了の印のない記録が残ったまま終了した場合。受け付け済みの音声が保存の前に失われた可能性を、利用者の承認（FR-FIN-02）なしに落とさない。true なら排出は済んでいるので、再構築の空白区間の後に音声がなくても、関連付けて記録を除くだけにする。後の音声の有無では決めない。基本設計 §8）。ⓒ欠落がなく、同じ識別子の空白区間が DB か `meeting.json` にあれば、記録だけを除く（通常の割り込みの置き換えの取引の途中で終了した場合で、排出は済んでいた。空白区間が DB にだけあれば、その空白区間を足した `meeting.json` の世代で記録を除き、空白区間を `meeting.json` に書く前に記録だけを除かない）。ⓓそれ以外は、基本設計 §8 の「開始位置が未確定の割り込みの記録」の規則で空白区間を作る。`drainFinished` が false なら、c〜f の後の音声の末尾に開いた空白区間を作り、長さが不明の欠落 `interruption_drain` も作る。true なら欠落は作らず、空白区間の位置を音声の末尾ではなく記録の `drainedAtSample` にする。その位置より後に c〜f の後の音声（保存済みの Chunk・未保存の記録の元の範囲）がなければ、その位置に開いた空白区間を足して記録を除く。音声があれば（印の後に空白区間の永続化が済まないまま録音が再開した）、空白区間も欠落も作らず、記録を残す（長さを推定しない。[recording.md](recording.md) §5.4 のⓓ）。**ⓑ・ⓓで残した記録は「長さが分からない中断」**（§6.1 の `unresolvedInterruptions`。ⓑで `drainFinished` が false の記録は、欠落だけの書き込みを書き終えた後にだけ）として保存の actor の状態に入れ、Barrier の不成立の理由にする（自動では確定しない。承認による例外確定（§6.3）で、ⓓの記録は排出の完了の位置に長さ「不明」の空白区間を作って除く。UD-11）。そのうえで、DB と `meeting.json` のどちらでも開いたままの空白区間を閉じる: 長さと終了時刻を「不明」（`null`）、再開を「いいえ」にする（基本設計 §8）。一方でだけ閉じた空白区間は「不明」で閉じず、閉じた値を他方に写す（記録の有無によらない）。ただし、ⓑで残した記録が待つ再構築の空白区間は閉じずに開いたまま残す（後に音声があり、再開しなかったとは書けないため。手順 5 の `interruption_unresumed` の条件にも数えない）。単調時計の値はプロセスをまたいで比べられないので、推定値で埋めない（[architecture.md](architecture.md) §6.2） |
| h | 版の索引を戻す: DB を作り直した会議で、`transcript/` の版のファイル（`v{版}.json`）ごとに、`transcript_versions` の行をハッシュの記録（`v{版}.sha256.json`）から作る。記録の値と版のファイルから計算し直した値が合わなければ完全性を `corrupt`、記録がない・読めない・版の番号が合わなければ `invalid` にする（計算し直した値を記録として採用しない。[transcription.md](transcription.md) §6.3）。`meetings.current_version` は `meeting.json` の現在の版を使う。一時ファイル（`v{版}.json.tmp` など）は行にしない |
| i | 音声が 1 サンプルもなく、会議の `quarantine/` が空で、未保存の記録も、Chunk の行（`missing`・`invalid` を含む。d で作った行も数える）も、ハッシュの記録（`mic/{連番}.sha256.json`）も、**欠落の記録（`lossRecord` と、長さが不明な欠落 `unknownLengthLosses`。g が `pendingInterruptions` から作ったものを含む）**もない会議を削除する（§10 の手順で。件数だけ記録する）。隔離したデータ・未保存の記録・Chunk の行・ハッシュの記録・欠落の記録のどれかがあれば、削除せず一覧に残し（Chunk も未保存の記録もなく、長さが不明な欠落だけがある会議も、確定待ち（`stop_requested`）で残して欠落の承認を求める。基本設計 §8）、Chunk の行とハッシュの記録が示す欠落（WAV のない連番は `missing` の行として。d）を Barrier へ渡す（失われた音声の位置を示す記録を、会議ごと消さない） |

**書きかけの救済**（FR-RCV-02）は、ファイルの長さだけから計画を決める。

計画の型（`PartSalvage`）のコード片は、分冊 [storage-recovery.md](storage-recovery.md) §1 にある（2026-12-20 に本書から移した）。

| 計画 | 処理 |
| --- | --- |
| `salvage` | **ファイルを変える前に、開始サンプルを決める**（その連番の読めるハッシュの記録に `startSample` があればその値（§4.4 の表と同じ）。それ以外（記録がない・読めない・`startSample` を持たない）は、この欄の「記録を作る場合の開始サンプル」以下の規則。どちらも記録と行だけから決まり、`.part` の中身は要らない）。その規則で隔離になる場合（決められない・値が食い違う）は、切り詰めから登録までのどの処理も行わず、`.part` のバイト列を変えないまま隔離する（奇数バイトの端数もヘッダもそのまま残る。2026-12-27）。隔離にならない場合だけ、①ファイルを `truncatedSize`（44 + サンプル数 × 2）まで切り詰める（奇数バイトの端数を捨てる）→ ②ヘッダを書き直す → ③媒体まで同期する → ④全体を読み直して SHA-256 を計算する → ⑤§4.4 の判定（`SealDecision`）で公開・登録する。**この登録では、どの判定の分岐でも未保存の記録を消さない**（`seal` と `ChunkTable.register` に `retainingUnsavedRecord: true` を渡す。`seal` の `lastAppendNumber` は `nil`（§4.4 の「追記と確定の順序」）。行がすでにあって登録を省く重複の分岐（`discardDuplicate`）でも `removeUnsavedRecord` を呼ばない）。既存の WAV を開始位置不明で登録する分岐では、その連番の記録がなければ、`.part` を動かす・消す前に、救済した範囲（下の①〜④の開始サンプルと救済したサンプル数）を未保存の記録（DB と `meeting.json` の両方）に残す。DB だけに記録があれば、`meeting.json` にも書き終えてから動かす・消す（§4.4 の「位置の分からない WAV の登録」の③。この記録には印 `originalEndUnconfirmed` を付け、下の③で次の連番の開始に使わない）。記録は、救済したサンプル数をその元の範囲と比べる照合（下の「未保存の記録」の手順 2・3。照合の f）まで残し、比べて `fullySalvaged` のときにだけ消す（短い `.part` の救済で失われた末尾を、元の範囲から求めてから消すかを決める）。記録を作る場合の開始サンプルは、基本設計 §8 の①〜⑤で決める。**①自身の値:** その連番自身の未保存の記録の開始サンプル（DB と `meeting.json` の記録が食い違えば、①では決めない）。**直前の連番からの値:** ②連番 0 は 0（Chunk の位置は会議の開始からの累積サンプル数）。③直前の連番が未保存の記録を持つなら、登録済みの WAV の有無によらず、**その記録の元の範囲の終わり**（`original` の開始 + サンプル数。救済済みのサンプル数 `salvagedCount` も、登録済みの WAV の終わりも使わない。一部だけ救済した連番の WAV は元の範囲より短く、次の連番の開始と一致しないため）。**ただし、その記録に印 `originalEndUnconfirmed` があれば、③でも④でも決めない**（範囲は `.part` に残っていた分で、その終わりは元の Chunk の終わりより前のことがある。使うと、次の連番の正しい①と食い違って隔離するか、①がなければ、実際より前の開始をハッシュの記録に書いて、書き出しで確かな位置として示してしまう。2026-12-25）。④直前の連番が未保存の記録を持たず登録済みなら、そのハッシュの記録の `startSample` + サンプル数。**③は④より先に使う**（直前の連番にハッシュの記録があっても、未保存の記録があれば③）。**決め方:** ①と、②〜④で決まる値の両方があり、食い違う場合は、どちらが正しいかを決めず、推定した記録を作らずに隔離する（下の `quarantine` の行と同じ扱い。競合として復旧の結果に数える）。一致する、または①だけがある場合は①の値で救済する（直前の連番の長さが分からなくてもよい）。①がなければ②〜④で決まった値を使う。**連番 1 以降で、①がなく、②〜④のどれからも決められない場合（直前の連番に未保存の記録がなく、ハッシュの記録もない・読めない・`startSample` を持たない。または、直前の連番の未保存の記録に印 `originalEndUnconfirmed` がある）は、開始位置を推定せず、隔離する（基本設計 §8 の⑤）:** 正式名で公開せず、`ChunkTable.registerWithUnknownStart` でも登録しない。下の `quarantine` の行と同じく、`.part` を削除せずに会議の `quarantine/part-{連番}.wav.part` へ置換しない rename で移し、連番を `audio_chunks` に `quarantined` として登録し、`meeting.json` の `quarantinedSequences` に書く（音声は消さない。Barrier の不成立の理由になる）。ハッシュの記録は作らない。メモリ上の PCM はないので、照合の相手は読み直したファイル自身である。VAD は読み直した PCM から計算し直す |
| `quarantine` | 0 サンプル・44 バイト以下・Chunk の上限（480,000 サンプル）を超える・読めない場合。削除せず、会議の `quarantine/part-{連番}.wav.part` へ置換しない rename で移す。連番を `audio_chunks` に `quarantined` として登録し、`meeting.json` の `quarantinedSequences` にも書く。隔離した連番は Barrier の不成立の理由になる（§6.1）。rename の後・登録の前に終わっても、次の起動の照合の c が `quarantine/` のファイルから登録し直す |

**未保存の記録**（FR-SAV-05）は、毎回もとの範囲から欠落を求める。

突き合わせの型（`UnsavedReconcile`）のコード片は、分冊 [storage-recovery.md](storage-recovery.md) §2 にある（2026-12-20 に本書から移した）。

| 順 | 処理 |
| --- | --- |
| 1 | DB の `unsaved_chunks` と `meeting.json` の `unsavedChunks` を、連番ごとに和集合にする。同じ連番で元の範囲が食い違う場合は、両方を含む範囲を元の範囲とする（欠落を小さく見積もらない）。印 `originalEndUnconfirmed` は、どちらかの記録にあれば付ける。**印 `originalRangeConflicted` は、両方に記録があって元の範囲（開始かサンプル数）が違うか、どちらかの記録に既にあれば付け**、範囲とともに手順 2 の書き込みで両方の記録に残す（`meeting.json` は状態の全体から作る（§5.1）ので、両方を含む範囲を書いた後や DB を作り直した後は、2 つの記録の値から食い違いを求め直せない）。この印は手順 3 の判定も Barrier への渡し方も変えない（欠落を小さく見積もらないまま承認を求める）。使うのは書き出しの `lossCertain` だけで、両方を含む範囲が WAV より長いことを、入っていない音声がある証拠にしない（[export.md](export.md) §2。2026-12-27） |
| 2 | 同じ連番の登録済みの WAV（上の c・d で救済・登録したものを含む）のファイルがあれば、そのサンプル数を「救済済みのサンプル数」として、両方の記録に書く（既にあれば同じ値で上書きする。DB へは §3.3 の照合 f の入口で、c・d が `audio_chunks` の行を作った後でも書く。DB に記録がなく `meeting.json` にだけあれば、DB に作る）。比べるときの WAV の範囲は、サンプル数だけでなく `audio_chunks.start_sample` との組（開始と終わり）で作る（`Salvaged.positioned`）。開始が `NULL` なら範囲は不明で、サンプル数だけを `Salvaged.unpositioned` で渡す（元の範囲の開始で WAV の範囲を作らない）。同じ連番の行がないか、**行があっても WAV のファイルがなければ（d・e で `missing` にした行。開始の分かる行も `NULL` の行も）`Salvaged.none`** とし、「救済済みのサンプル数」は「なし」に戻す（行に残るサンプル数は登録の時の値で、音声が残っている証拠にならない。渡すと、開始の分かる行では `fullySalvaged` になって未保存の記録を消し、`NULL` の行では失われた録音を救済済みに数える。2026-12-26） |
| 3 | `UnsavedReconcile.compare` に記録の印 `originalEndUnconfirmed` も渡して比べる（c の救済の登録は記録を消さないので、比べる元の範囲が残っている）。`fullySalvaged` なら記録を消す。**印 `originalEndUnconfirmed` のある記録では、元の範囲の終わりとサンプル数は下限なので、WAV がそれを越えることを不整合としない**（この欄の後の `inconsistent` のうち、終わりとサンプル数の上限の検査だけを行わない。開始の分かる WAV が元の範囲より前から始まれば、印があっても `inconsistent`。2026-12-28）: ①開始位置が不明な WAV が元の範囲より長ければ、`unrecovered` が 0 の `positionUnverified` にする（下の 0 の扱い）。②開始の分かる WAV では、元の範囲の中で WAV の前に残る区間（元の範囲の開始から、WAV の開始と元の範囲の終わりの早い方まで）と、WAV が元の範囲の終わりより手前で終わる場合の後ろの区間だけを `lost` の欠落にする（WAV が終わりを越えれば後ろの欠落は 0 とし、負の長さを作らない）。WAV が元の範囲の終わりより後から始まるなら、終わりから WAV の開始までは欠落に入れず、**確かめられない区間**（`lost` の `unconfirmed`）として別に渡す（終わりは下限で、元の範囲と重ならない WAV からは、元の Chunk がそこまで続いていたかは決まらない。例: 記録が [0, 100)・WAV が [150, 200) なら、欠落は [0, 100)、確かめられない区間は [100, 150)）。③欠落の区間がなければ（終わりがちょうど同じ場合も）、`fullySalvaged` ではなく **`coveredEndUnconfirmed`** とする: 分かっている範囲はすべて WAV にあるので `invalid` にはしないが、元の Chunk の全体が WAV にあることは確かめられない（記録の終わりは下限なので、WAV がそこまで・その先まで続くことは、全体を覆う証拠にならない）。**記録を消さずに残し、その連番を「失われた未保存」として Barrier へ渡して、承認を求める**（自動では確定しない。範囲は決めず、元の範囲を `lossRecord` の `unsavedRange` に残す。§6.2）。消すのは、例外確定で `lossRecord` を永続化した後（§6.3 の (c)）だけである（先に消すと、確定の前に終了したときに、終わりが確かめられていないことを示すものがなくなる。また、次の起動で次の連番の書きかけを救済するときに、上の `salvage` の③の「印があれば決めない」が働かず、④が WAV の終わりを次の連番の開始として確かな位置に書きうる）。`lost` なら記録を残し（印 `originalEndUnconfirmed` も残す。WAV が元の範囲の一部だけを覆う場合も、元の Chunk の終わりは確かめられないままで、承認で `lossRecord` の項目に写す。§6.2。2027-01-01）、その範囲（確かめられない区間は含めない）を「失われた未保存」として Barrier へ渡す（行があってファイルがない連番は、e の `missing` も `missingFiles` として不成立の理由のまま残り、両方に挙がる。`lossRecord` では同じサンプルを二重に数えない。§6.2）。`positionUnverified`（同じ連番の、ファイルが残っている WAV が開始位置不明の行。§4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord` と、上の d が登録する。`seal` の経路でも記録は残っている。§4.4 の「位置の分からない WAV の登録」）なら記録を残す（WAV が元の範囲のどこにあるかを確かめられないので、救済済みと見なして消さない。次の起動でも同じ判定になる）。**WAV のサンプルは「失われた未保存」に数えない:** WAV の分は WAV の行の状態（d と同じ「位置の分からない録音」の `invalid`）で Barrier の不成立の理由になる（開始の分かる WAV と同じく、WAV の行と未保存の記録で同じサンプルを二重に数えない。残っている WAV を「保存できないまま失われた録音」（[ui.md](ui.md) §4.5 の `lostUnsaved`）として示さない）。 `unrecovered` が 0 より大きければ、その連番を「失われた未保存」として Barrier へ渡すが、範囲は決めない（`lossRecord` の `lost_unsaved` の `range` は `null`。§6.2。救済できなかったサンプルの位置を、WAV を元の範囲の開始（再試行の位置）に置いて求めない。記録の元の範囲は `unsavedRange` に別に残す）。0 なら渡さない（サンプル数の上では足りない分はないが、WAV が未保存の音声を含むかは確かめられない。WAV の行が Barrier の不成立の理由になるので、確定は利用者の承認を通り、元の範囲はその行の項目の `unsavedRange` に残る。§6.2。書き出しの目録では、サンプル数によらず `unverifiedUnsaved` に入る。[export.md](export.md) §2。2026-12-20、2026-12-22 に改めた）。`inconsistent`（救済した WAV が元の範囲の外にはみ出す。元の範囲より前から始まる・元の範囲より後ろまで続く・その両方。開始位置が不明な WAV なら、元の範囲より長い）なら、Chunk を `invalid` にし、記録を消さずに残して、その連番を範囲の不整合として Barrier へ渡す（§6.1。検査の結果によらず `invalid` の `ChunkInspection` にする。例外確定では、記録の元の範囲と印を `invalid_header` の項目に残してから記録を消す。§6.2）。§6.1 の検査でヘッダが正しくハッシュが一致しても `present` に戻さず、不成立のままにする（記録が残るので、Barrier を呼ぶたびと次の起動の照合で、毎回 `inconsistent` と判定し直す）。例: DB の記録が [0, 150)・`meeting.json` の記録が [100, 150) なら元の範囲は和集合の [0, 150) で、救済した WAV が [50, 150) なら欠落は [0, 50) である（サンプル数だけで比べた [100, 150) ではない） |

- 欠落は「元の範囲 − 救済済みの範囲」として毎回求め、前回求めた欠落から差し引かない。同じ WAV を再起動のたびに照合しても、欠落は縮まない（基本設計 §8）。
- MVP の照合の対象は、`recording`・`stop_requested`・`finalizing` の会議である。DB を作り直した場合と印が残っている場合だけ、全会議に広げる。利用者が全件を再構築する機能（FR-RCV-03）は P2 とする。

---

## 10. 削除とデータ使用量

満たす要件: FR-MTG-03、SEC-DAT-05、NFR-CAP-02 ／ 決定: BD-STO-09

`DeletionService.delete(_:)` が、基本設計 §9 の順に行う。

| 順 | 処理 | 途中で落ちた場合 |
| --- | --- | --- |
| 0 | 録音中の会議なら拒否する。その会議の文字起こしの開始・再試行・不足分の作成、新しい書き出しの要求（[export.md](export.md) §3）、録音データと記録の書き込みを拒否し始める（永続化した削除要求がある間は、再起動の後も拒否を続ける）。`MeetingStore` の削除中の印（`deletingMeetings`）と、actor の外の I/O が読む写し（`DeletionGate`。§4.4）を同じメソッドの中で立てる（削除を中止したら同じく両方を外す） | 何も消えていない |
| 1 | 削除要求（`tombstones/{meetingId}`）を原子的に作って同期し、続けて `meetings.deletion_requested_at` を記録する。この時点で一覧から消える。削除要求を作れなければ（`replaceAtomically` が失敗したら）、先に `tombstones/{meetingId}` があるかを確かめる。**あれば**（rename の後のディレクトリの同期で失敗した場合など）、**まだ確定したものとして扱わない:** `tombstones/` のディレクトリの同期をやり直し、成功したときだけ削除要求を確定したものとして削除を続ける（`meetings.deletion_requested_at` の記録・下の中止の待機を経て手順 2 へ）（同期の前に電源が落ちると、rename が失われて削除要求がなくなりうるため）。やり直しの同期も失敗したら、確かめられない場合と同じく、拒否を解除せずに削除を続けず、問題 `deletion_incomplete` を表示する（次の起動で、削除要求の有無で決まる）。確かめられなければ、拒否を解除せずに問題 `deletion_incomplete` を表示する（次の起動で、削除要求の有無で決まる）。**なければ**（一時ファイル `{名前}.tmp` も消してから）、文字起こし・書き出しを中止せずに削除を中止し、手順 0 で始めた拒否（その会議の文字起こしの開始・再試行・不足分の作成、録音データと記録の書き込み、`ExportService.rejectExports(for:)`）を同じプロセスの中で解除する（`ExportService.acceptExports(for:)`。再起動を待たない。拒否が続くのは永続化した削除要求がある間だけ）。**続けて**、文字起こし中・書き出し中なら中止を要求し、中止の完了（エンジンの停止の確認とジョブの完了の処理の終わり。書き出しの後始末の終わり。[transcription.md](transcription.md) §8.3）と、**その会議の発行済みの永続化の I/O の完了**（保存の actor が会議ごとに持つ発行済みの I/O の一覧（基本設計 §9）が空になること。一覧の各操作が、I/O が戻ったか、開始の直前に削除中の印を確かめてファイル・DB に触れずに終わることが確定したかのどちらか。対象は、手順 0 の拒否より前に発行していた書き込み: 未保存の記録（`unsaved_chunks`・`meeting.json`）・Chunk の追記・ヘッダ・同期・rename・ハッシュの記録・登録・`meeting.json` の世代の書き込み・DB の取引と、時間の上限で失敗として扱ったが戻っていない試行。手順 0 の入口の確認は、すでに始まった書き込みを止めないため）を、注入した `Scheduler` で上限 **10 秒**（設計値。`StorageTuning.deletionCancelTimeoutMs`。中止と I/O の両方を同じ 1 回の待機で数え、別の上限を足さない）まで待つ。上限までにどちらかが完了しなければ、削除要求を残したまま手順 2 以降に進まず（削除を止め）、問題 `deletion_incomplete` を表示する（次の起動で手順 2 から続ける。再起動の後には前の起動の I/O は残らない）。文字起こし・書き出しの中止の扱いは変えない | 削除要求があれば、次の起動で手順 2 から続ける（再起動の後には、前の起動のエンジンの実行は残らない） |
| 2 | `tmp/export/{meetingId}/` を丸ごと消す | 同上 |
| 3 | 会議ディレクトリを丸ごと消す | 同上 |
| 4 | DB の行を消し（子の表は連鎖して消える）、`checkpointTruncate()` で WAL を切り詰める | 同上 |
| 5 | 移行の前の複製を開き、`secure_delete = ON` を設定して読み戻しで有効を確かめてから、同じ会議の行を消し、`checkpointTruncate()` で複製の WAL を切り詰める（下の「WAL の切り詰め」と同じ確かめ方。複製の `-wal` の大きさが 0）。**`secure_delete` の有効と WAL の切り詰めの両方を確認できたときだけ**手順 6 へ進む。開けない・どちらかを確認できない場合は、複製を `-wal`・`-shm` ごと消す。消せなければ、削除要求を残したまま手順 6 へ進まず、問題 `deletion_incomplete` を表示する（次の起動で手順 2 から続ける）。`quarantine/` に退避した DB はファイルごと（`-wal`・`-shm` を含めて）消す | 同上 |
| 6 | 削除要求を消す | 削除要求が残る → 次の起動で手順 2 からやり直す（消すものがなければ何もせず、6 まで進む） |

| 項目 | 設計 |
| --- | --- |
| ディレクトリの削除 | 中身を深い方から 1 つずつ消す（`FileSystem.remove`）。途中で落ちても、次の起動で残りを消す |
| WAL の切り詰め | `checkpointTruncate()` が真（busy が 0 で、書き戻したフレーム数が WAL のフレーム数と一致）を返し、`-wal` の大きさが 0 であることを確かめる。偽なら 1 回やり直し、それでも偽なら削除要求を残したまま手順 5 以降へ進まず、問題 `deletion_incomplete` を表示する（次の起動で手順 2 から続ける） |
| 消した行の内容 | `secure_delete = ON` なので、消した行の内容は空き領域に残らない。削除して切り詰めた後の DB ファイルに、会議のタイトルのバイト列がないことを Mac 上で確かめた（§12.3） |
| 中止の後に届いた結果 | 保存しない。`MeetingStore` の、結果ファイル・版のファイル・ディレクトリを書く入口は、会議に削除要求がないことと、会議ディレクトリがあることを先に確かめる（§2.2） |
| 完了の確認 | 削除の後、会議 ID に関わるファイル・行が 0 件であることを自動テストで確かめる（TST-SEC-05）。会議のデータを会議ディレクトリの外に置く変更は、この試験の対象を必ず更新する |
| ログ | 段ごとに `meeting_deleted`（`stage`）を出す |

**データ使用量**（NFR-CAP-02）: 会議ごとの値は `audio_chunks.byte_count` の合計に、会議ディレクトリの下のそのほかのファイル（認識結果・版・`meeting.json`・隔離したデータ）の大きさを足したもの。全体は保存ルートの下の合計である。一覧と設定を開いたときに `MeetingStore` が計算し、常時監視はしない。値は表示にだけ使う（空き容量の判定には使わない）。

---

## 11. セキュリティ

満たす要件: SEC-DAT-01〜05・07、SEC-INT-01・02、SEC-INP-01・03、SEC-LOG-04 ／ 脅威: T-01・02・07・09・12

| 観点 | 設計 | 要件・脅威 |
| --- | --- | --- |
| ロック中の録音と保護の両立 | 処理中は「最初のロック解除まで」、未完了の作業がなくなったら `complete`（§8）。新しいファイルは作った直後に保護クラスを明示して付ける（§4.1） | SEC-DAT-01・02、T-01 |
| D1・D2 の置き場所 | 会議ディレクトリだけ。DB の表に本文の列がなく、`SQLValue` が BLOB と実数を扱わない（§3.3・§4.2） | SEC-DAT-07 |
| バックアップ | 保存ルートと配下のディレクトリに除外を付け、起動のたびに検証して付け直す（§2.3） | SEC-DAT-03、T-02 |
| 外部からの可視性 | Application Support の下だけ。`Documents` と一時領域を使わない（§2.2） | SEC-DAT-04 |
| 完全性 | 保存時に、ファイル全体の SHA-256 を DB の外の記録に残す。確定・文字起こし・書き出しの前に読み直して照合する。不一致は記録して残し、記録を書き換えない（§4.4・§6.1） | SEC-INT-01、T-07 |
| 不正なファイル | WAV ヘッダを読むたびに検証する。通らない Chunk は `invalid` として残し、文字起こしに渡さない（§6.1） | SEC-INT-02 |
| パス | `StorageLayout` だけが組み立てる。部品は検証済みの型（§2.1） | SEC-INP-01、T-09 |
| 永続データの読み込み | `PersistedJSON.decode` と `validated()`。強制キャスト・強制アンラップを使わない（§3.1） | SEC-INP-03 |
| SQL | `StaticString` と束縛だけ（§4.2） | SEC-INP-03 |
| 削除 | 削除要求を先に立て、途中で落ちても続きを行う。DB は `secure_delete` と WAL の切り詰め（§10） | SEC-DAT-05、T-12 |
| エラーとログ | `StorageFailure` は種類・段・コードだけ。パス・SQLite の説明文を持たない | SEC-LOG-04 |

**実装・レビュー時の注意点**（基本設計 [architecture.md](../02-basic-design/architecture.md) §12.2 の NS-02・04・07・09 と、基本設計 §12 の注意点を、本書の型の単位に具体化したもの）:

| No. | 注意点 | 確かめ方 |
| --- | --- | --- |
| NS-S-01 | ディレクトリを作るのは `StorageRoot` だけにする。`FileSystem` にディレクトリを作る操作を足さない | 静的解析（`no_direct_directory_access`）、レビュー |
| NS-S-02 | 新しい種類のファイルを足すときは、①`StorageLayout` にパスを足したか、②会議ディレクトリの下にあるか（削除と保護クラスの切り替えの対象になるか）、③D1・D2 を DB に入れていないか、を確かめる | レビュー。TST-SEC-05 の対象を更新する |
| NS-S-03 | 一時ファイルを `NSTemporaryDirectory` に作らない。保存ルートの `tmp/` を使う | 静的解析（`no_direct_directory_access`） |
| NS-S-04 | ハッシュの記録を書き換える・作り直す処理を書かない。記録を作るのは `publishRecord`（新規作成だけ）の 1 か所にする | レビュー。単体（既存の記録が変わらないこと） |
| NS-S-05 | `SQLiteConnection` の SQL の引数を `String` に変えない。表や列の名前を変数にしたくなったら、文ごとに `StaticString` を書き分ける | ビルド（`String` は渡せない）、レビュー |
| NS-S-06 | `sqlite3_errmsg` と、`NSError` の `localizedDescription`・`userInfo` を読まない | レビュー。単体（[architecture.md](architecture.md) §13.1 のエラーの値の検査） |
| NS-S-07 | 保護データを読めない間の失敗で、DB を退避しない・ファイルを隔離しない・会議を削除しない | 単体（保護データを読めない状態を差し替えて、退避が起きないこと） |
| NS-S-08 | 会議の `quarantine/` と、保存ルートの `quarantine/` の中身も D1・D3 である。削除・保護クラス・バックアップ除外の対象にする | 単体（TST-SEC-05） |
| NS-S-09 | 置換しない rename を、置き換える rename に変えない。`replaceAtomically` を Chunk とハッシュの記録に使わない | レビュー。単体（既存のファイルが変わらないこと） |
| NS-S-10 | 墓標のある会議に、ファイルとディレクトリを作らない。結果を書く入口で確かめる | 単体（中止の後に届いた結果が保存されないこと） |
| NS-S-11 | 復旧と削除の処理に、ファイルを「直す」処理（ハッシュの付け替え、欠落の補間）を足さない。記録して利用者に見せる | レビュー |

---

## 12. テスト観点

満たす要件: TST-SAV-01〜03、TST-FIN-01〜03、TST-RCV-01・02・04、TST-SEC-04〜06、TST-GEN-02・04、TST-DEV-03・05・06・08・10

### 12.1 先に書いて失敗させるテスト（保存・確定・復旧の実装の順）

| 順 | テスト | 確かめること | 要件 |
| --- | --- | --- | --- |
| 1 | パスの組み立て | 連番 7 が `000007.wav`、版 3 が `v0003.json`。範囲の外の版・実行番号が `nil`。どのパスも保存ルートの下にある | TST-SEC-06 |
| 2 | 永続データの検証 | 正しい `meeting.json` を読める。形式の版・未知の状態・不正な会議 ID・型の違い・範囲外の位置・壊れた JSON・排出の完了の印と位置の組が合わない割り込みの記録（印が true で位置が null、false で位置がある、位置が負）と、位置の合わない欠落の項目（`interruption_drain` に位置がない、ほかの種類に位置がある、位置が負。`lossRecord` と意図の `lossRecord` の両方）、規則に合わない `confirmedGap` を持つ欠落の項目（`originalEndUnconfirmed` が false、`range` と `unsavedRange` の両方を持つ `invalid_header`（印は true）、0 サンプル、開始が `range` か `unsavedRange` の終わりより前、`range` も `unsavedRange` もない `lost_unsaved`（開始が 0 のものと 0 より後のもの）のそれぞれ。同じく両方）、位置が負の長さが不明な欠落（`unknownLengthLosses`）、`gapNo` が負の空白区間と、`rebuildGeneration` が `Int64.max` + 1 の空白区間（どちらも、`gaps` と意図の `interruptionGaps` のそれぞれ）、意図のない `gaps` で別々の `gapNo` の 2 つが同じ `rebuildGeneration` を持つもの、入れた後の規則に合わない例外確定の意図の空白区間（`interruptionGaps` の位置が総サンプル数の外、意図の中の `gapNo` の重複、既存の空白区間と同じ `gapNo` で `rebuildGeneration` が null・違う値、または位置が違う、または既存が `interruptionId` を持ち意図の `interruptionId` がそれと違う、既存にない `gapNo` で既存の空白区間と同じ `rebuildGeneration`、`gaps` が空で既存にない別々の `gapNo` の 2 つが同じ `rebuildGeneration`）、番号の違う 2 つの空白区間が同じ `interruptionId` を持つもの（意図の中どうし、既存と既存にない `gapNo` の意図、置き換えの意図と番号の違う既存、置き換えの意図と既存にない `gapNo` の意図、意図のない `gaps` のそれぞれ）、長さか終了時刻が null でない意図の空白区間（`durationMs` だけがあるもの・`endedAt` だけがあるもののそれぞれを、既存にない `gapNo` の空白区間と、ほかは正しい置き換えの空白区間の両方で）、再開したか（`resumed`）が null の意図の空白区間と、割り込みの記録の識別子（`interruptionId`）が null の意図の空白区間（どちらも、ほかは正しい、既存にない `gapNo` の空白区間と、置き換えの空白区間の両方で）が、分類されたエラーになる。意図のない `gaps` の空白区間は、`interruptionId` が null でも（複数あっても）読める。別々の `interruptionId` の空白区間は、同じ位置でも読める。既存と置き換えの意図が、同じ `gapNo` で同じ `interruptionId` を持つもの（済んでいた関連付け）も、既存の `interruptionId` が null のものも読める。`rebuildGeneration` が `Int64.max` の空白区間も読める。印が true で位置がある記録と、印が false で位置が null の記録は読める。意図の空白区間のうち、既存にない `gapNo` の空白区間（ⓓ-2）と、同じ `gapNo`・`rebuildGeneration`・位置の既存の空白区間を置き換える空白区間（ⓑ）と、`gaps` にない `gapNo` の再構築の空白区間（ⓑで DB にだけある場合）を持つ意図は、`resumed` が true・false のどちらでも読める | TST-RCV-04 |
| 3 | Barrier（正常・異常） | 全 Chunk が `present` で通過。欠番・ファイル欠損・不正なヘッダ・隔離・ハッシュ不一致・未保存あり・失われた未保存を 1 つずつ | TST-FIN-01・02 |
| 4 | 確定の判定 | §4.4 の表の全行 | TST-SAV-02 |
| 5 | 空き容量の段階 | 境界の値（120 分・30 分・10 分のちょうどと 1 バイト下） | TST-SAV-03 |
| 6 | 保護クラスの判定・救済の計画・未保存の突き合わせ | §8・§9 の純粋関数の表。未保存の突き合わせは、相手の 3 種（WAV なし・開始の分かる WAV・開始位置が不明な WAV）のそれぞれで確かめる。開始位置が不明な WAV は、元の範囲と同じ・短い・長いサンプル数で `positionUnverified(unrecovered: 0)`・`positionUnverified(unrecovered: 差)`・`inconsistent` になり、元の範囲の開始によらず同じ結果になること（`lost` にならない）。印 `originalEndUnconfirmed` を渡すと、長いサンプル数でも `positionUnverified(unrecovered: 0)` になり、開始の分かる WAV は、元の範囲と同じ・同じ開始で後ろまで続く場合に `coveredEndUnconfirmed`、後ろから始まって後ろまで続くと前の区間だけの `lost`、元の範囲の終わりより後から始まると元の範囲の全体の `lost` と、終わりから WAV の開始までの `unconfirmed`（記録が [0, 100)・WAV が [150, 200) なら [0, 100) と [100, 150)。WAV が [100, 200) なら `unconfirmed` は nil）、手前で終わると後ろの区間の `lost`、前から始まると `inconsistent` になること（`fullySalvaged` にならない）。印がなければ、後ろまで続く WAV は `inconsistent` のままであること。行があってもファイルのない連番（開始の分かる行・`NULL` の行）は、行のサンプル数が元の範囲と同じでも WAV なしとして渡され、`lost`（元の範囲の全体）になること | TST-RCV-02 |
| 7 | 保存ルート | ディレクトリに除外が付く。保存ルートの属性を外すと、次の `prepare()` が付け直す | TST-SEC-04 |
| 8 | ファイル操作 | 置換しない rename が `EEXIST` で失敗する。作成が上書きしない。追記・上書き・切り詰め・原子的な置き換え | TST-SAV-01 |
| 9 | 移行と制約 | 移行が 1 回だけ適用される。録音中の会議 2 件が一意制約の違反になる。`STRICT` が型違いを拒否する。取引が取り消される | NFR-MNT-05 |
| 10 | Chunk の確定（冪等性） | 追記して確定すると完全な Chunk が 1 つできる。同じ Chunk の再確定で増えない。内容の異なる Chunk は隔離される | TST-SAV-02 |
| 11 | Chunk の確定（原子性） | 6 つの段のそれぞれで失敗を注入し、正式名のファイルが「ない」か「完全」であること、再試行で保存できること | TST-SAV-01 |
| 12 | 既存のハッシュの記録 | 記録だけがある状態で確定する。一致なら記録が変わらず登録される。不一致なら記録が変わらず `hash_mismatch` と競合が残る。正式名の WAV と読めない記録がある状態で確定すると、WAV も記録も変わらず（rename しない）、同じ内容なら行のない場合だけ開始位置不明（`start_sample` が `NULL`）の `invalid` で登録されて `record_unreadable` が残り、異なる内容なら隔離されて `different_content` が残ること。正式名の WAV があり記録がない状態では、記録が作られず、既存が `invalid`（行がなければ開始位置不明で登録）、`.part` が隔離されて `record_missing` が残ること。どちらも、来た Chunk の開始サンプルが既存の WAV の行に入らないこと（来た Chunk を同じ内容・違う開始サンプルで確定しても同じ行になること）と、総サンプル数が来た Chunk の終わりまで上がること（`register` と同じ）。既存の WAV が来た Chunk と違うサンプル数（短い・長い）のとき、行のサンプル数・バイト数・ハッシュが既存の WAV の値で、VAD の列が `NULL` で、総サンプル数だけが来た Chunk の終わりになること。どちらの分岐でも、`saved_with_mismatch`・`conflict_quarantined` を返した後に、元の範囲の未保存の記録が `unsaved_chunks` と `meeting.json` に 1 件残ること（先に記録がある再試行、`recordUnsaved` の書き込みを失敗させて DB に記録がない再試行、記録のない最初の確定のそれぞれ）と、止めておいた古い試行の書き込みを後から完了させても、その範囲が変わらないこと。同じ内容で読めない記録・行のない場合に、`.part` の削除の後・登録の前に終了させると（終了を注入する）、照合 d が、競合の行の `incoming_sha256` が WAV と一致して `incoming_start_sample` があっても開始位置不明の `invalid` で登録すること（終了しなかった場合と同じ位置）。正式名の WAV があり記録も行もない状態（`quarantineWithoutRecord`）で、隔離の rename の後・隔離の中の競合の記録の前と、隔離の後・登録の前のそれぞれで終了させると、既存の WAV が来た Chunk と同じ内容でも違う内容でも、照合 d が開始位置不明で登録すること（終了しなかった場合と同じ位置）。**元の範囲を失わないこと:** 未保存の記録のない最初の確定を、2 つの分岐のそれぞれで、①競合を記録する取引の前（`.part` が残る）、②その取引と `meeting.json` の公開の後・隔離や削除の前、③隔離や削除の後・登録の前、④登録の後で終了させて再起動すると、どれでも元の範囲（開始サンプル・サンプル数。来た Chunk と WAV のサンプル数が違う場合も来た Chunk の値）の未保存の記録が 1 件残り、照合 f が `positionUnverified`（WAV が元の範囲より長ければ `inconsistent`）とし、目録の `unverifiedUnsaved` に 1 件入ること（[export.md](export.md) §10.1 の 22）。もう一度再起動しても同じ結果になること。**DB を作り直しても失わないこと:** 2 つの分岐のそれぞれで、②・③・④で終了させてから DB を壊して起動し直すと、残った WAV が照合 d（②では救済）で開始位置不明の `invalid` になり、`meeting.json` の記録から同じ元の範囲で同じ判定になり、`unverifiedUnsaved` に 1 件入ること（もう一度再起動しても、再び DB を作り直しても同じ）。取引の後・`meeting.json` の公開の完了の前で終了させると、`.part` が元の場所に残っていること。`meeting.json` の公開を失敗させる・上限を過ぎさせると（時計を注入する）、`.part` が動かず・消えず、`seal` が失敗を返すこと。隔離・削除を差し替えで止めている間に空白区間を開いて次の世代を書かせても、`meeting.json` の `unsavedChunks` に元の範囲が残ること。DB だけに記録がある `.part` の救済では、`.part` を動かす・消す前に `meeting.json` にも同じ範囲が書かれること。公開を待つ間に会議の削除を始めると、`.part` に触れずに失敗すること。控えが残らないこと: 隔離・削除を差し替えで止めたまま、確定の待機の上限を過ぎさせて `recordUnsaved` を呼ばせ、例外確定を (c) まで済ませると、`meeting.json` の `unsavedChunks` が空で、止めた `seal` を進めて戻らせた後に書かせた世代でも空のままであること。先に範囲の広い未保存の記録（DB だけ・`meeting.json` だけのそれぞれ）がある `.part` の救済で、元の範囲が短くならないこと。その取引を失敗させると、`.part` が動かず・消えず、`seal` が失敗を返すこと。隔離・削除を差し替えで止めている間は、Barrier がその連番を `sealingInProgress` とし（末尾の Chunk でも通過しない）、書き出しのスナップショットでも確定中のまま見えること。DB に行がある連番と、`discarded_unsaved_chunks` にある連番には、記録が作られないこと。開始位置不明の行の会議で、連結した録音が `unknownChunkPosition` になること（[export.md](export.md) §10 の 22） | SEC-INT-01 |
| 13 | 未保存の保持と上限（結合） | 書き込みを失敗させ続ける。録音が止まらず件数が増え、20 件で停止になる（失敗の分類がすべて `ENOSPC`・`EDQUOT` なら `disk_full`、権限などほかの分類や混在なら `write_failed`）。失敗をやめると古い順に保存される | TST-SAV-03 |
| 14 | 確定の手順（結合） | 停止 → Barrier → `finalized`。不成立 → 再試行 → 通過。例外確定で `lossRecord` が保存される。前の確定の試行の Barrier の結果（評価を遅らせて、再試行の `finalizationStarted` の後に届かせる）が捨てられ、状態を変えないこと（[architecture.md](architecture.md) §5.1）。登録の保留と通知（§4.4）: 例外確定の①の後に `discardDuplicate*`・`quarantineWithoutRecord` の `seal` の `.part` の削除・隔離を差し替えで止め、その間に (b)・(c) を済ませると、その `seal` は保留せずに登録の取引を通常どおり発行して結果を戻り値で返す（通知しない）こと。隔離を失敗させると、登録も保留もせずに失敗を返すこと。保留した Chunk の解けた通知を `seal` の戻りより先に届けても（差し替えで順を入れ替える）、`RecordingService` が戻りの後に適用し、PCM を 1 回だけ解放すること。`registrationHeld` が戻った連番に、通知の適用の前に段階 3 の再試行の機会が来ても、その連番の `seal` が呼ばれず（`heldRegistrations` に同じ連番が 2 件入らない）、PCM が保持されること。確定の待機を上限で打ち切った `seal` が戻る前の機会も同じく飛ばすこと。(d) で解けた結果が失敗なら、通知の適用の後の機会に再試行されること。長さが分からない中断（UD-11）: ⓓ-2・ⓑの例外で記録を残した会議の Barrier が `unresolvedInterruptions` で不成立になり、自動で確定しないこと。ⓑの例外は、待つ再構築の空白区間の後の音声が未保存の記録の元の範囲だけの会議でも、起動時の復旧と起動の後の確定の再試行の両方で当たり、確定の再試行が関連付けて記録を除かないこと。承認すると、ⓓ-2 では排出の完了の位置に長さ「不明」・再開「はい」の空白区間が 1 つでき、ⓑでは待つ再構築の空白区間が長さ「不明」で閉じて記録が関連付けられ、どちらも記録が除かれて `acknowledged_loss` になること。後の音声がメモリ上の未保存の Chunk と未保存の記録の元の範囲だけのⓑの会議では、承認の画面がその中断を末尾として示し、空白区間が再開「いいえ」で閉じること（その位置より後に保存済みの Chunk の音声があれば「はい」。空白区間の位置が Chunk の境目（次の Chunk の開始サンプルと同じ）の場合と Chunk の途中の場合の両方で「はい」になること）。途中の中断と末尾の中断が 1 件ずつある会議で、理由とともに渡す一覧が、記録ごとに識別子・位置・途中か末尾かを持ち、承認で作る・閉じる空白区間と一致すること。示した後・①の前に後の保存済みの Chunk の有無を変えると（差し替えで登録を完了させる）、①が進まずに承認を求め直すこと。示した一覧と、末尾の件数は同じで識別子・位置・後に使える録音データが残るかのどれかが違う場合も同じであること。中断の後の行がどれも `missing` の会議（`invalid` だけ・`hash_mismatch` だけの会議も）では、その中断が途中のまま（空白区間は再開「はい」）「後に使える録音データが残らない」と渡り、後の行に `present` が 1 件でもあれば「残る」と渡ること。承認の前の検査し直し（§6.2 の手順 7）: 理由が長さが分からない中断だけの会議で、理由を渡した後・承認の操作の前に、`present` の行の WAV を 1 件だけ消す・1 バイト変えると（中断より前の行、中断の後で終わりが最も後ではない行、終わりが最も後の行のそれぞれ。評価し直しは起こさない）、承認の操作の後に固定せず（`meeting.json` に意図が書かれない）、Barrier を評価し直し、`missingFiles`・`hashMismatches` を加えて承認を求め直すこと。後の `present` の行が 1 件だけの会議でそれを消した場合は「残らない」と渡り直すこと。もともと `missingFiles` のある会議で別の 1 件を消した場合と、中断のない会議でも同じであること。承認し直すと、消した Chunk が `lossRecord` に入ること。ファイルを変えなければ、全件を検査し直した後、`finalizing` への遷移を保存せずにそのまま確定に進むこと。`quarantineWithoutRecord` が来た Chunk を隔離し、短い WAV が残った会議では、`lostUnsaved` の連番に隔離したファイルが「ある」と渡り（再起動・DB の作り直しの後も同じ）、隔離したファイルのない会議と、ヘッダだけの書きかけ（44 バイト）を隔離した会議では「ない」と渡り（大きさが 46 バイトの書きかけなら「ある」）、例外確定の後も隔離したファイルが残ること。`lostUnsaved` の連番に、元の範囲より短い開始位置が不明な WAV が残る会議では、残っている WAV の区分が「開始位置が不明」と渡り（隔離したファイルがある会議とない会議のそれぞれ）、`coveredEndUnconfirmed` の会議では「終わりが確かめられていない」と渡り、どちらも WAV を消して評価し直すと「どちらでもない」と渡ること。`lostUnsaved` に入らず `invalidHeaders` だけに挙がる開始位置が不明な WAV（未保存の記録がない・同じサンプル数・元の範囲より長いのそれぞれ）でも「開始位置が不明」と渡り、その行のハッシュの記録を、読めて一致しないものに置き換えて `hashMismatches` だけに挙がる場合も「開始位置が不明」・検証に通ると渡り（開始の分かる行の `hashMismatches` は「どちらでもない」）、ヘッダが不正な WAV だけが検証に通らないと渡ること。開始位置が不明な WAV と未保存の記録が同じ連番にある会議（サンプル数が同じ・WAV が短い）を例外確定すると、WAV の行の項目（と、短い場合の `lost_unsaved`）が `range` `null`・`unsavedRange` に記録の元の範囲を持ち、(c) で未保存の記録を消した後も、DB を作り直した後も残ること。WAV が元の範囲より長い会議でも、WAV の行の項目が `unsavedRange` を持つこと。再起動せずに、停止の前の `seal`（`discardDuplicateUnverifiable`・`quarantineWithoutRecord`）が既存の WAV を登録した会議でも、Barrier の理由と `unsavedRange` が再起動した場合と同じで、その連番が `discardedUnsavedSequences` に入らず、WAV が隔離されないこと。`unsavedRange` を範囲のある項目（`invalid_header` を除く）・ほかの種類に持たせた `meeting.json` と、`unsavedRange` のない項目の `unsavedRangeConflicted` を true にした `meeting.json` と、`lost_unsaved` でない項目（`range` と `unsavedRange` の両方を持つ `invalid_header` を除く。`range` だけ・`unsavedRange` だけの `invalid_header` は含む）の `originalEndUnconfirmed` を true にした `meeting.json` は、`validated()` が拒否すること。`range` と `unsavedRange` の両方を持つ `invalid_header` は、2 つの印のどの組み合わせでも読めること。(b) の後・(c) の置き換えの前で落として復旧すると（DB を作り直す場合と、(a) の後・(b) の前で落として DB を作り直す場合を含む）、空白区間が 1 つだけで記録が残らないこと。(a) の後・(b) の前で落として DB が残る場合と (d) では、記録が残り空白区間が作られないこと。例外確定した会議の `loss_entries` の `interruption_drain` の行に位置が入り、DB を作り直しても `lossRecord` の位置が戻ること | TST-FIN-01〜03、TST-GEN-05 |
| 15 | 強制終了からの復旧（結合） | 録音の途中でパイプラインを捨て、復旧する。会議が `stop_requested`（理由 `terminated`）になり、書きかけが救済され、失ったサンプル数が追記していない分だけであること | TST-RCV-01 |
| 16 | 書きかけの救済（結合） | 途中まで・奇数バイト・0 バイト・ヘッダだけの `.part`。切り詰めと隔離。末尾の Chunk を隔離した会議が `finalized` にならないこと 隔離の中断: 末尾の `.part` の隔離の rename の後・行の登録の前に落とす（`quarantine/part-{連番}.wav.part` があり、行も `quarantinedSequences` もない）。次の復旧でその連番が `quarantined` として登録され、Barrier が `quarantined` で不成立になること（隔離した Chunk を欠いたまま `finalized` にならない） 開始位置の決まらない書きかけ: 連番 1 以降の `.part` で、その連番自身の未保存の記録がなく、直前の連番に未保存の記録もハッシュの記録もない（読めない・`startSample` を持たないものも）。正式名の WAV もハッシュの記録もできず、`quarantine/part-{連番}.wav.part` に移って中身のバイト列が変わらず（奇数バイトの `.part` でも、端数とヘッダが置いたときのまま）、`quarantined` の行と `quarantinedSequences` の件ができ、`registerWithUnknownStart` の行（開始位置不明の `invalid`）ができないこと 終わりの確かめられていない直前の連番: 連番 N の `.part`（未保存の記録も行もない）と N の正式名の WAV（ハッシュの記録がなく、`.part` は元の Chunk の先頭だけの短いもの。または、記録が読めず、`.part` と同じ内容）と、連番 N + 1 の `.part` を置いて起動する（N 自身の開始が決まるように、N は 0 か、直前の連番に読めるハッシュの記録があるものにする）。N の未保存の記録が、`.part` に残っていた分の範囲と印 `originalEndUnconfirmed` で DB と `meeting.json` の両方に残ること。N + 1 に自身の未保存の記録（N の元の Chunk の終わりから始まる）があれば、その開始で救済されて隔離されないこと。なければ隔離され、N + 1 のハッシュの記録ができず、隔離した中身のバイト列が変わらないこと（N + 1 の `.part` が奇数バイトの場合も）。N の救済の後・N + 1 の救済の前に終了して起動し直しても、そのとき DB を作り直しても、同じ結果になること。対照: 録音中の `seal` が同じ分岐で残した N の記録（来た Chunk の全体の範囲。印は false）では、N + 1 の開始がその範囲の終わりになること | TST-RCV-02 |
| 17 | 未保存の末尾の Chunk の喪失（結合） | 基本設計 §13 の同名の行（記録から失われた連番が検出される、短い `.part` の救済、0 サンプルの会議が残る、DB を作り直しても同じ結果）。短い `.part` の救済の登録の後も未保存の記録が残り、照合で失われた末尾が元の範囲から求まること（救済の登録が記録を消さない） 範囲の不整合: 未保存の記録の元の範囲より前から始まる WAV・後ろまで続く WAV（ヘッダが正しく、ハッシュも一致する）を登録して起動する。照合で `invalid` になり、Barrier を呼んでも `present` に戻らず `invalidHeaders` で不成立になること。再起動しても同じであること。例外確定すると、その連番の項目が `invalid_header` の 1 つだけで、`range` に行の範囲、`unsavedRange` に記録の元の範囲を持ち（記録が [50, 150) で、WAV が [0, 100)・[50, 200)・[0, 200) のそれぞれ）、`originalEndUnconfirmed`・`unsavedRangeConflicted` が記録の印と同じで（印 `originalEndUnconfirmed` のある記録と WAV [0, 100) の会議、食い違う記録の会議でも）、`confirmedGap` が `null` で、可能性だけと判定されず、(c) で記録を消した後も、(b) の後・(c) の前で落として復旧しても、DB を作り直しても同じであること。承認に示す内容（記録が [50, 150)）は、WAV が [0, 100) なら欠落の範囲が [100, 150)、[0, 30) なら [30, 150) で渡り、[50, 200)・[0, 200) なら範囲が渡らないこと。印 `originalEndUnconfirmed` のある記録と WAV [0, 100) では、直後の連番がなければ [100, 150)・終わりの先が足りない可能性が真、150 から始まれば [100, 150)・偽、180 から始まれば [100, 180)・偽で渡ること。元の範囲が同じで印 `originalRangeConflicted` もある記録では、どの場合も [100, 150) が欠落の範囲に入らずに確かめられない区間として渡り、180 から始まる場合だけ [150, 180) が欠落の範囲として渡ること（可能性の値は同じ） 終わりが確かめられていない記録: 印 `originalEndUnconfirmed` のある記録と、同じ開始で記録より後ろまで続く WAV（ヘッダが正しく、ハッシュも一致する）の会議を起動すると、Chunk が `present` のままで、記録が印とともに残り、Barrier が `lostUnsaved` だけで不成立になり（`invalidHeaders` に入らない）、自動で確定しないこと。終わりが記録とちょうど同じ WAV でも、再起動しても、DB を作り直しても同じであること。例外確定すると、`lossRecord` の `lost_unsaved` が `range` `null`・`unsavedRange` に記録の元の範囲を持ち、連番が `discardedUnsavedSequences` に入らず、WAV が隔離されずに `present` のままで、欠落が可能性だけと判定される（DB を作り直しても同じ。ほかの連番の欠番などが 1 つでもあれば、そう判定されない）こと。記録が [0, 100)・WAV が [0, 120) の会議で、直後の連番が 150 から始まると、区分が「どちらでもない」・欠落の範囲が [120, 150) と渡り、承認の後も可能性だけと判定されないこと。その例外確定の `lost_unsaved` が `confirmedGap` [120, 150) を持ち、確定の後に直後の連番の WAV とハッシュの記録を消して DB を作り直すと、直後の連番の行はできないが、`meeting.json` と `loss_entries` の `confirmedGap` は [120, 150) のままで、可能性だけと判定されないこと。直後の連番が 120 から始まる場合と、直後の連番がない場合は、`confirmedGap` が `null` で、可能性だけのままであること。承認の後の (a) の前・(a) の後・(b) の後・(c) の後のそれぞれで落として復旧しても（DB を作り直す場合も）、記録か、その項目を持つ `lossRecord`（意図の中を含む）の少なくとも一方が残ること。確定の前に WAV を消して Barrier を呼び直すと、`missingFiles` と `lostUnsaved` の両方に入り、例外確定の `lossRecord` に、行の範囲の `missing_file` と、同じ形の `lost_unsaved` が入ること。印のある記録が [0, 100)・WAV が [150, 200) の会議では、`lostUnsaved` の範囲と例外確定の `lost_unsaved` の `range` がどちらも [0, 100) で、[100, 150) は確かめられない区間として分けて渡ること（WAV のファイルを消しても同じ）。印のある記録が [0, 100)・WAV が [0, 60) の会議では、記録が印とともに残り、直後の連番がなければ、区分が「どちらでもない」・欠落の範囲が [60, 100)・終わりの先が足りない可能性が真で渡り、直後の連番が 150 から始まれば、欠落の範囲が [60, 150)・可能性が偽で渡ること（例外確定の `range` はどちらも [60, 100) で、`confirmedGap` は前が `null`、後が [100, 150)）。印のある記録が [0, 100)・WAV が [20, 60) で、直後の連番が 150 から始まる会議では、例外確定の `lost_unsaved` が [0, 20) と [60, 100) の 2 項目になり、`confirmedGap` [100, 150) は [60, 100) の項目だけが持つこと（印 `originalEndUnconfirmed` は両方が持つ）。印のある記録が [0, 100) で、開始位置が不明な WAV が 100 サンプル・120 サンプルの会議（ヘッダの検証に通る。ハッシュの記録がない場合と、記録と一致しない場合のそれぞれ）では、`lostUnsaved` に入らず `invalidHeaders` か `hashMismatches` だけで不成立になり、その連番の可能性が真で渡ること（印のない記録では、100 サンプルなら偽）。印のある記録が [0, 100)・WAV が [0, 60) の会議では、例外確定の `lost_unsaved` が `range` [60, 100) と `originalEndUnconfirmed` true を持ち、(c) で記録を消した後も、DB を作り直した後も同じであること（WAV のファイルを消して確定した場合と、`range` が `null` の項目でも true。印のない記録の項目は false） 記録だけが残る会議: 音声が 0 サンプルで、Chunk の行（`missing`）かハッシュの記録だけがある会議が、照合 i で削除されず一覧に残り、Barrier が欠落で不成立になること。どちらもない 0 サンプルの会議は削除されること 開始位置が不明な WAV: 自身の未保存の記録から開始を決める書きかけ（`.part`）と、記録の読めない同じ内容の正式名の WAV（DB に行がない）を置いて起動する。救済が既存の WAV を開始位置不明で登録し、照合が未保存の記録を残すこと。WAV が元の範囲と同じサンプル数なら Barrier が `lostUnsaved` を挙げず（`invalidHeaders` だけ）、短ければ `lostUnsaved` を挙げて、例外確定の `lost_unsaved` の範囲が `null` になること。どちらも、WAV の行の開始が `NULL` のままで、元の範囲の開始（来た Chunk の開始）が WAV の位置に使われないこと。登録の後にハッシュの記録を読めて一致するものに置き換えても（`startSample` のある記録・ない記録のそれぞれ）、Barrier を呼んだときに `present` に戻らず、`file_state` が `invalid` のままで `invalidHeaders` で不成立になり、自動で確定しないこと（§6.1）。同じサンプル数の未保存の記録が残る場合（例外確定の `invalid_header` の項目の `unsavedRange` に元の範囲が残る）と、未保存の記録がない場合の両方で確かめる。記録と合わない・WAV がない場合は、`hash_mismatch`・`missing` のままで不成立になること。再起動しても同じであること 行だけが残る WAV: 未保存の記録と同じサンプル数の WAV を登録し（開始の分かる行・`NULL` の行のそれぞれ）、ファイルを消して起動する。未保存の記録が消えずに「救済済みのサンプル数」が「なし」に戻り、Barrier が `missingFiles` と `lostUnsaved` の両方にその連番を挙げること。`NULL` の行では、起動の後にファイルを消して Barrier を呼び直しても同じであること。例外確定の `lossRecord` は、開始の分かる行では `missing_file` の 1 項目だけ（元の範囲が行より広ければ、外側だけの `lost_unsaved` が加わる）、`NULL` の行では、`lost_unsaved` の `range` が元の範囲の全体（`unsavedRange` なし）、`missing_file` が `range` なし・`unsavedRange` に元の範囲になること（ファイルが残っている `NULL` の行では、これまでどおり `lost_unsaved` の `range` がない） 食い違う記録: 同じ連番の元の範囲が DB で [0, 100)・`meeting.json` で [50, 150)、開始位置が不明な WAV が 100 サンプルの会議を起動すると、元の範囲が [0, 150) になり、両方の記録に印 `originalRangeConflicted` が付き、Barrier が `lostUnsaved` を挙げること。もう一度起動しても、DB を作り直しても印が残り、例外確定の `lossRecord` の `unsavedRange` を持つどの項目も `unsavedRangeConflicted` が true になること。元の範囲が同じ 2 つの記録と、どちらか一方だけの記録（印なし）には付かないこと（書き出しの値は [export.md](export.md) §10.1 の 22） 行がある連番の記録の書き込み（§3.3）: 短い `.part` の救済で `audio_chunks` の行ができた後の照合 f で、DB の記録に救済済みのサンプル数（食い違う記録では、両方を含む範囲と印も）が書かれること（前の起動で書いた `attempt_no` が大きい記録でも）。DB を作り直して記録が `meeting.json` にだけある場合も、行ができた後の照合 f が DB に記録を作ること。録音中の登録で記録を消した後に、止めていた古い試行を戻しても、記録ができないこと。開始位置不明で登録して記録を残した連番では、古い試行を戻しても範囲が変わらないこと | FR-SAV-05、FR-FIN-01、FR-RCV-01 |
| 18 | DB の作り直し（結合） | 壊れた DB を置いて起動する。退避され、全会議が `meeting.json` とファイルから戻る。印の作成の後・退避の後・照合の途中で落としても、次の起動で全会議の照合が行われる 隔離した書きかけ: DB を作り直す会議に、救済できない `.part`（隔離される）と `quarantine/` の `part-*.wav.part` を置き、ほかの Chunk はハッシュが一致し記録も読める状態にする。復旧の結果のハッシュの不一致・記録を読めない数が 0、隔離した書きかけの数が 1 以上になり、`database_rebuilt_damaged` の条件になる（`database_rebuilt` にならない）こと | TST-RCV-04、INV-10、TST-RCV-04、NFR-UX-04 |
| 19 | 復旧の冪等性（結合） | 復旧を 2 回実行して、DB とファイルが変わらないこと。開始が失われた会議の書き直し（基本設計 §13）: DB が `finalized`（確定の方式・日時あり）、`meeting.json` が `transcribing` で `finalization` がない・古い会議で通常の起動をすると、`meeting.json` が状態と `finalization` の両方を DB の値にして 1 回の置き換えで書き直されること。その後に DB を作り直すと、同じ確定の方式と日時で `finalized` に戻ること | FR-RCV-01、INV-10 |
| 20 | 削除（結合） | 各段で落として復旧し、会議 ID に関わるファイル・行・一時ファイルが 0 件。墓標の後に DB を作り直しても会議が復活しない。DB ファイルにタイトルのバイト列が残らない 移行の前の複製: 削除の手順 5 で、複製の行を消した後に `secure_delete` の有効と WAL の切り詰めを確かめること。切り詰めを失敗させると、複製を消して進む・消せなければ削除要求を残して `deletion_incomplete` になること。墓標が消えた後の複製と `-wal` にタイトルのバイト列がないこと。発行済みの I/O: 削除の開始の前に発行した未保存の記録・Chunk の書き込みを戻さずに止めておくと、手順 2 に進まないこと。戻すと手順 2 へ進むこと。戻さないまま時計を注入して `deletionCancelTimeoutMs` を過ぎさせると、削除要求が残り `deletion_incomplete` になり、文字起こし・書き出しの中止の扱いが変わらないこと | TST-SEC-05、TST-SEC-05 |
| 21 | 保護データを読めない起動（結合） | 保護データを読めない状態で起動し、DB が退避されないこと。読めるようになってから復旧が行われること | SEC-DAT-02 |
| 22 | 空白区間と総サンプル数 | 確定していない Chunk の後ろの位置で空白区間を保存し、その `meeting.json` の `totalSamples` が空白区間の位置以上であること。DB を `meeting.json` から作り直しても同じであること | INV-10 |
| 23 | 開始位置の復元（結合） | 割り込みの境界の短い Chunk と欠番を含む会議で DB を作り直す。各 Chunk の開始サンプルがハッシュの記録の値で戻り、WAV のない連番が記録の位置で `missing` になること。記録のない WAV が開始位置不明の `invalid` になり、復旧の結果に数えられること | FR-RCV-01、INV-10 |
| 24 | 書き込みの I/O の遅れ（結合） | 未保存の記録・`meeting.json` の I/O を止めたまま（時計を注入して上限を過ぎさせる）、Barrier の入力と書き出しのスナップショットが待たずに返ること。古い試行・古い世代の完了が新しい範囲・内容を戻さないこと。戻らない rename の取り消しの 3 通り | NFR-REL-05 |
| 25 | 持ち主の直列化（結合） | 保護クラスの書き込みを止めている間の `accept` が完了まで返らず、返った後は会議が `open` であること | SEC-DAT-02 |
| 26 | 確定の I/O を actor の外で行う（結合） | 止めた `FileSystem` の差し替えで `seal` の同期（`F_FULLFSYNC`）を止めている間に、`appendPart`・`recordUnsaved`・空白区間と割り込みの記録の永続化・書き出しのスナップショットが返ること（スナップショットでは確定中の Chunk が保存済みに現れないこと）。止めた同期を進めると登録されること。同じ連番の `seal` を重ねて呼ぶと、後の呼び出しが前の完了を待ってから判定をやり直し、正式名のファイル・ハッシュの記録・行がそれぞれ 1 つになること（前の呼び出しを失敗させた場合も、後の呼び出しで保存されること）。連番 N の確定を止めている間に連番 N + 1 へ追記し、その間に連番 N の重複した確定が待ち明けで動いても、N + 1 の `.part` の途中の同期が、N + 1 への追記の累計で 80,000 サンプルごとに行われること（数え直されないこと）。確定の I/O を止めた会議の削除が、§10 の手順 1 の待機でその I/O を待ち、I/O から戻った確定が削除中の印を見て登録しないこと。actor の中の確認の後・`publishRecord`・`publish`・`remove` の I/O の開始の前に削除を始めると（差し替えで間に削除の開始を挟む。`.publish`・`.publishAsMismatch`・`.publishAsUnverifiable`・`discardDuplicate*`・隔離の各分岐で）、記録・正式名の WAV・`.part`・競合の版に触れずに失敗すること（`completePart` と同じ）。追記と確定の順序（§4.4）: 連番 N の最後の追記（`lastAppendNumber`）の処理を差し替えで止めたまま `seal` を呼ぶと、その追記が処理されるまで `completePart` が呼ばれず、処理の後に、その追記を含む内容で保存されること（その追記を失敗させても、待ちが解けて確定が進むこと）。順の入れ替わり: 連番 N の番号 k の追記を届けずに止めたまま（呼び出しを差し替えで遅らせる）、k + 1（`lastAppendNumber`）の追記を先に届けてから `seal` を呼ぶと、届いた最大の番号が `lastAppendNumber` に達していても k が処理されるまで `completePart` が呼ばれず、k を届けると k と k + 1 を含む内容で保存されること（k を失敗させても待ちが解けて確定が進むこと）。`.part` の番号の順: k を届けずに k + 1 を届けた時点の `.part` が k より前の番号だけの内容で、そこでパイプラインを捨てて救済すると番号の順の音声だけが救済されること。k を届けると `.part` が k、k + 1 の順の内容になること。k の書き込みを失敗させると、k + 1 以降が `.part` に書かれないこと。番号ごとの結果: k を届けずに k + 1 を届けると、k + 1 の `appendPart` は k の書き込みが終わるまで戻らないこと。k を届けた後、k + 1 の書き込みだけを失敗させると k の呼び出しは成功・k + 1 の呼び出しは失敗を返し、k の書き込みを失敗させると k の呼び出しは失敗・k + 1 の呼び出しも書かれずに失敗を返すこと（成功を返さないこと）。k の失敗の後に届く k + 2 も書かれずに失敗を返すこと。打ち切り・削除のときも、控えた呼び出しが失敗で戻り、待ちが残らないこと。待ちの打ち切り: k を届けないまま注入した時計で上限（`appendSettleTimeoutMs`）を過ぎさせると、`seal` が失敗を返して PCM が未保存として保持され、同じ連番の再試行が待たずに進んでメモリ上の PCM から保存されること。待ちの間に会議の削除を始めた場合は、上限を過ぎた後に削除が §10 の手順 1 の待機から進むこと。その後に k を届けても `.part` に書かれないこと。`seal` を呼んだ Task を取り消した場合も同じであること。連番 N の確定の同期を止めている間に、N への `lastAppendNumber` より後の番号の追記を届けると、`.part` を作らず・書かずに返ること。止めた同期を進めると、正式名の WAV がメモリ上の PCM と一致し、N の `.part` が残らないこと。確定を失敗させた後と、公開の後に届いた N への後の番号の追記も、同じく捨てられること。同じ連番の待ちの取り消し: 連番 N の確定の I/O を止めている間に、同じ N の `seal` を呼んで待たせ、その Task を取り消すと、前の確定の完了を待たずに失敗を返し、PCM が未保存として保持され、確定中の印と発行済みの I/O の一覧が増えず、`awaitAppends`・`completePart` が呼ばれないこと。止めた I/O を進めて前の確定が終わった後も、取り消した呼び出しは確定を始めず、待ちの一覧に残らないこと（待ちに入る前に取り消されていた場合も同じ） | TST-SAV-01・02、NFR-REL-05 |

### 12.2 失敗の注入と差し替え

| 部品（`MinutesTestSupport`） | 内容 |
| --- | --- |
| `TemporaryDirectory` | テストごとに一意のディレクトリ。`StorageRoot(base:)` に渡す。DB のファイルもこの下にできるので、テストの間で共有しない（TST-GEN-02） |
| `FaultInjectingFileSystem` | 本番の `FileSystem` を包み、`fail(_:with:count:)` で指定した段（`StorageStage`）の操作を、指定した回数だけ指定した種類で失敗させる |
| `FixedFreeSpace` | 決めたバイト数を返す。途中で値を変えられる |
| `FakeDeviceConditions` | 保護データを読めるかどうかを切り替える |
| `InMemoryChunkStore` | `ChunkStoring` のメモリ上の実装。`MinutesApplicationTests`（Storage を参照できない）が、録音から確定までの手順を通すのに使う |

注入できる段は、作成（`create_file`・`write_hash_record`・`write_meeting_json`）・追記（`append`）・ヘッダの書き換え（`rewrite_header`）・同期（`sync`・`sync_directory`）・読み直し（`read_back`）・rename（`rename`）・削除（`delete`）である。DB の失敗は、テスト用の別の接続で制約の違反を先に作る・DB ファイルを壊す、のどちらかで起こす。

「途中で落ちた」状態は、失敗を注入して手順を止めたうえで、`MeetingStore` を作り直して復旧を実行することで再現する（プロセスを実際に終了させない）。

### 12.3 実装前に確かめたこと（2026-11-16）

本書のコード片を一時の Package（リポジトリの外）に置き、Mac 上で次を確かめた。

| 項目 | 結果 |
| --- | --- |
| ビルド | Swift 6.4.2・Swift 6 言語モード・警告をエラーとして扱う設定で、`MinutesDomain`・`MinutesStorage`・`MinutesTestSupport` がビルドできた。`SQLiteConnection` に `@unchecked Sendable` を付けずに、actor（`MeetingStore`）の中で持てた |
| テスト | 保存に関わる 28 件が通った（純粋ロジック 11 件、SQLite と移行 7 件、ファイル操作と保存ルート 5 件、Chunk の確定 5 件）。一時の Package の全体では 55 件 |
| 置換しない rename | 移動先があると `StorageFailure`（種類 `already_exists`・コード 17）になり、移動元も移動先も変わらなかった |
| 一意制約 | 録音中の会議の 2 件目は拡張コード 2067（`SQLITE_CONSTRAINT_UNIQUE`）、主キーの重複は 1555（`SQLITE_CONSTRAINT_PRIMARYKEY`）で、どちらも `constraint_violation` に分類された |
| 削除 | 会議の行を消すと子の行が消えた。`checkpointTruncate()` が真を返し、`-wal` の大きさが 0 になり、DB ファイルにタイトルのバイト列が残らなかった |
| 複製 | オンラインバックアップ API の複製に、WAL にだけある行が含まれた |
| Chunk の確定 | 6 つの段（ヘッダの書き換え・同期・読み直し・記録の作成・rename・ディレクトリの同期）のそれぞれで失敗させ、正式名のファイルが「ない」か「完全」で、再試行で 1 つの Chunk として保存できた。追記がすべて失敗していても、メモリ上の PCM から保存でき、未保存の記録が消えた |
| 属性 | バックアップ除外は、親が除外されていると配下も真と読めた。同じプロセスの中では、キャッシュを捨てないと古い値が返った。保護クラスの属性は、この Mac では設定した値を読み戻せた |
| 型名の衝突 | CryptoKit にも `SHA256Digest` という型がある。CryptoKit を import するファイル（`ChunkHasher.swift`）では、`MinutesDomain.SHA256Digest` と修飾して書く |
| 整形・静的解析 | SwiftFormat 0.64.7 で整形済み。SwiftLint 0.65.1 は、複数行の配列の末尾カンマ（[architecture.md](architecture.md) §11.2 の既知の食い違い）を除いて違反なし |

**設計・実装時の注意点:**

- 復旧と削除は、「2 回実行しても同じ結果」と「途中で落ちても続きができる」を必ず試験する。
- 移行の試験は、古い版の DB ファイルを作ってから適用し、既存のデータが残ることを確かめる（移行 2 を足すときに、移行 1 の DB を作る試験を足す）。
- Chunk の確定の試験は、成功だけで終わらせない。各段の失敗と、失敗の後の再試行を確かめる。
- テストで `AssembledChunk` を作るときは、`ChunkAssembler` に合成のサンプルを流して作る（`AssembledChunk` には公開の初期化子がない）。

### 12.4 シミュレータで確かめられないこと

| 事項 | 単体での扱い | 実機での確認 |
| --- | --- | --- |
| 保護クラスで、ロック中に読み書きできる・できない | 判定（`ProtectionPolicy`）を純粋関数として検証する。属性の値を読み戻す | TST-DEV-03（ロック中の録音。属性が設計どおりであること）、TST-DEV-10 |
| 保管への切り替えを、ロック中に行えるか | 行えない前提で保留にする | TST-DEV-03 と合わせて確かめ、結果を記録する |
| 強制終了で失う音声の長さ | パイプラインを捨てて、追記していないサンプル数を数える | TST-DEV-05 |
| 実際に容量の少ない端末での縮退 | 空き容量と書き込みの失敗を差し替える | TST-DEV-06 |
| バックアップから復元しても録音が戻らない | 属性の検証と付け直し | TST-DEV-08 |
| 保護データを読めない状態での起動 | 差し替えで再現する | 端末の再起動の直後（ロック解除の前）に起動する経路があるかを含めて、TST-DEV-03 で確かめる |

---

## 13. 要件 ID ↔ テストの対応表

満たす要件: TST-GEN-03 ／ 決定: UD-06

状態はすべて「未実装」である（実装の作業で、テスト名と状態を書き換える）。

| 要件 | テスト（Suite / 表示名の先頭） | 置き場所 | 状態 |
| --- | --- | --- | --- |
| FR-SAV-01、TST-SAV-01、NFR-REL-05 | Chunk の保存 / TST-SAV-01 確定のどの段で失敗しても…、TST-SAV-01 確定の I/O を止めても保存の actor のほかのメッセージが返り…（§12.1 の 26） | MinutesStorageTests | 未実装 |
| FR-SAV-01 | ファイル操作 / FR-SAV-01 作成は既存のファイルを上書きせず… | MinutesStorageTests | 未実装 |
| FR-SAV-02、SEC-INP-01、TST-SEC-06 | パス / TST-SEC-06 パスは会議 ID と番号だけから組み立てられ… | MinutesDomainTests | 未実装 |
| FR-SAV-03、INV-05、TST-SAV-02 | Chunk の保存 / TST-SAV-02 追記して確定すると…、TST-SAV-02 同じ連番で内容の異なる Chunk は…、TST-SAV-02 同じ連番の確定を重ねても、ファイルと行は 1 つずつ…（§12.1 の 26） | MinutesStorageTests | 未実装 |
| FR-SAV-03 | 確定の判定 / TST-SAV-02 同じ連番のファイルと記録の有無で… | MinutesDomainTests | 未実装 |
| FR-SAV-04、NFR-CAP-01、TST-SAV-03 | 空き容量 / TST-SAV-03 残り時間と段階は… | MinutesDomainTests | 未実装 |
| FR-SAV-04・05、NFR-REL-05、TST-SAV-03 | 未保存の保持 / TST-SAV-03 書き込みに失敗しても録音が止まらず… | MinutesApplicationTests | 未実装 |
| FR-SAV-05 | Chunk の保存 / FR-SAV-05 追記がすべて失敗していても…。復旧 / FR-SAV-05 失われた末尾の Chunk は… | MinutesStorageTests | 未実装 |
| FR-FIN-01、TST-FIN-01 | Finalization Barrier / TST-FIN-01 欠番・未保存がなく… | MinutesDomainTests | 未実装 |
| FR-FIN-01・02、TST-FIN-02 | Finalization Barrier / TST-FIN-02 不成立の理由を 1 つずつ返す | MinutesDomainTests | 未実装 |
| FR-FIN-02 | 確定の手順 / FR-FIN-02 欠落を承知した確定で lossRecord が保存される | MinutesApplicationTests | 未実装 |
| FR-FIN-03、TST-FIN-03 | 会議の状態遷移（[architecture.md](architecture.md) §14）。確定の手順 / TST-FIN-03 不成立の後に再試行で確定できる | MinutesDomainTests・MinutesApplicationTests | 未実装 |
| FR-RCV-01、NFR-REL-04、TST-RCV-01 | 復旧 / TST-RCV-01 録音の途中で終了した会議が検出され… | MinutesStorageTests | 未実装 |
| FR-RCV-02、TST-RCV-02 | 復旧 / TST-RCV-02 書きかけファイルの救済は…（純粋関数と結合の両方） | MinutesDomainTests・MinutesStorageTests | 未実装 |
| FR-RCV-04 | 復旧の手順 7（[transcription.md](transcription.md) §11 の TST-RCV-03） | MinutesStorageTests | 未実装 |
| SEC-INP-03、TST-RCV-04 | 永続データの検証 / TST-RCV-04 壊れた meeting.json は…。復旧 / TST-RCV-04 壊れた DB は退避され… | MinutesDomainTests・MinutesStorageTests | 未実装 |
| INV-10 | 復旧 / INV-10 DB を作り直しても、会議と Chunk がファイルから戻る | MinutesStorageTests | 未実装 |
| FR-MTG-03、SEC-DAT-05、TST-SEC-05 | 削除 / TST-SEC-05 削除の後に会議 ID に関わるものが 0 件である | MinutesStorageTests | 未実装 |
| SEC-DAT-03、TST-SEC-04 | 保存ルート / TST-SEC-04 保存ルートはバックアップ除外つきで作られ… | MinutesStorageTests | 未実装 |
| SEC-DAT-02 | 保護クラスの判定 / SEC-DAT-02 保管への切り替えは…。復旧 / SEC-DAT-02 保護データを読めない間は DB を退避しない | MinutesDomainTests・MinutesStorageTests | 未実装 |
| SEC-INT-01 | Chunk の保存 / SEC-INT-01 既存のハッシュの記録と合わない Chunk は… | MinutesStorageTests | 未実装 |
| SEC-INT-02 | 確定 / SEC-INT-02 ヘッダの不正な Chunk は invalid として残る（ヘッダの検証は [recording.md](recording.md) §12） | MinutesStorageTests | 未実装 |
| NFR-MNT-05 | SQLite / NFR-MNT-05 移行は番号順に 1 回だけ適用され… | MinutesStorageTests | 未実装 |
| FR-REC-07 | SQLite / FR-REC-07 録音中の会議を 2 件にすると… | MinutesStorageTests | 未実装 |
| FR-CNS-02 | 会議の作成 / FR-CNS-02 同意の時刻が meeting.json と DB に残る（[recording.md](recording.md) §12 と対） | MinutesStorageTests | 未実装 |
| NFR-CAP-02 | データ使用量 / NFR-CAP-02 会議ごとの値が Chunk と付随ファイルの合計になる | MinutesStorageTests | 未実装 |
| TST-GEN-02 | 各結合テストが `TemporaryDirectory` を使う（§12.2） | MinutesStorageTests | 未実装 |
| TST-GEN-04 | `FileSystem`・`FreeSpaceProviding`・`DeviceConditionsProviding` の差し替え（§12.2） | MinutesStorageTests | 未実装 |
| SEC-DAT-01・02 | 実機試験 TST-DEV-03・10 | 実機 | 未実施 |
| FR-RCV-01、NFR-REL-04 | 実機試験 TST-DEV-05 | 実機 | 未実施 |
| FR-SAV-04 | 実機試験 TST-DEV-06 | 実機 | 未実施 |
| SEC-DAT-03 | 実機試験 TST-DEV-08 | 実機 | 未実施 |
| SEC-DAT-04 | 設定の検査（[dev-environment.md](dev-environment.md) §8） | 静的解析 | 作業単位 2 の後 |

---

## 14. 基本設計の申し送りの解決

満たす要件: NFR-MNT-04

基本設計 [storage.md](../02-basic-design/storage.md) §14 の 10 項目。

| 申し送り | 解決 | 節 |
| --- | --- | --- |
| 表の列・索引・制約、移行の番号付け | 10 の表と `schema_version` を、移行 1 として定義した。すべて `STRICT`、録音中は 1 件の部分一意索引、子の表は連鎖削除。番号は 1 からの連番で、1 つの移行を 1 取引で適用する | §3.3・§3.4 |
| `meeting.json`・ハッシュの記録・DB の外の削除要求の項目と形式の版 | 3 つとも形式の版 1。`MeetingDocument`・`ChunkHashRecord`・`Tombstone` として型と検証を定義した。日時は UTC の経過ミリ秒 | §3.1・§3.2 |
| 置換しない rename の実現方法（`FileManager` の移動か `renamex_np` か）と、競合の版のファイル名 | `renamex_np` の `RENAME_EXCL`。競合の版は `quarantine/conflict-{連番}-{SHA-256 の先頭 16 桁}.wav` | §2.1・§4.1 |
| SQLite ラッパーの API（束縛・取引・エラー） | SQL は `StaticString`、値は 3 種の `SQLValue` の束縛、取引は `transaction`、エラーは拡張コードから `StorageFailure` に分類する | §4.2 |
| 同期の方式と周期（§4）、段階ごとの閾値の最終値（§6） | 追記は取り出しのたび、途中の同期は 80,000 サンプルごとに `fsync`、確定時は `F_FULLFSYNC`。DB の取引は `synchronous = FULL`・`fullfsync = ON`（§3.4）。閾値は基本設計の初期値のまま（予備 200 MB、120 分・30 分・10 分、保持 20 Chunk） | §4.3・§7 |
| `seal_pending` の解消を起こすきっかけ（ロック解除の通知・前面復帰） | 保護データを読めるようになった通知、前面への復帰、起動時の復旧の手順 9 の 3 つ。どれも `ProtectionCoordinator.review` を通す | §8 |
| 保管の判定・保護クラスの書き込み・作業の受け付けの順序を決める持ち主の型（§7.1） | `ProtectionCoordinator`（保存ルートに 1 つの actor。protocol は `ProtectionCoordinating`）。判定から書き込みと記録の完了までを 1 つの `Task` にし、`await` の前に状態に入れて再入の割り込みを防ぐ。作業は `accept` の後に始める | §8 |
| 会議の削除で文字起こしの中止の完了を待つ時間の上限の値（§9） | 10 秒（`deletionCancelTimeoutMs`）。書き出しの中止の完了と、その会議の発行済みの永続化の I/O の完了（基本設計 §9 の「発行済みの I/O の一覧」）も、同じ 1 回の待機で同じ上限。削除要求を永続化した後に待ち、過ぎたら手順 2 に進まず `deletion_incomplete` を表示して、次の起動で手順 2 から続ける | §10 |
| 未保存の記録の書き込みの時間の上限の値と、I/O を行う実行の文脈（§5.1 の「書き込みの I/O の遅れと actor の応答」） | 5 秒（`unsavedWriteTimeoutMs`）。`meeting.json` の公開は会議ごとの公開の文脈 `MeetingDocumentPublisher`（専用の直列キューの actor）が行う。`unsaved_chunks` の DB の書き込みは、公開の文脈の直列キューとは別に、試行ごとの接続で並行のキュー（`UnsavedRecordWriter`）が行う（止まった書き込みが再試行を止めない）。`MeetingStore` はどちらも待たない。範囲の更新は `attempt_no` で古い試行を DB に反映しない。止まった試行は DB 全体の書き込みの錠を持ちうるので、上限を過ぎたら `sqlite3_interrupt` で取り消させ、放されるまで再試行とほかの書き込みは `database_busy` の失敗として扱う（戻らなければプロセスの終了まで続き、次の起動の復旧で合わせる） | §5.1・§3.3 |
| `meeting.json` の rename の呼び出しの時間の上限の値と、世代ごとの一時ファイルの名前・取り消し（削除）の時間の上限（§5.1 の「戻らない rename からの回復」） | rename とディレクトリの同期で 5 秒（`documentRenameTimeoutMs`）。一時ファイルは `meeting.json.g{世代 10 桁}.tmp`。取り消しの削除は 5 秒（`documentCancelTimeoutMs`）。結果の 3 通りの扱いは §5.1 | §5.1 |

---

## 15. 断定しない事項・確かめていない事項

満たす要件: SEC-DAT-01・02、NFR-REL-04、FR-SAV-04・05 ／ 制約: CON-02

| 事項 | 状態 | 確かめる時期・方法 |
| --- | --- | --- |
| 「最初のロック解除まで」の保護クラスで、ロック中に Chunk と DB を書ける | 属性を読み書きできることだけを Mac 上で確かめた | TST-DEV-03。この結果で BD-STO-04 を確定する |
| ロック中に文字起こしがファイルを読める | 確かめていない | TST-DEV-10 |
| 保管への切り替えをロック中に行えるか | 確かめていない。行えない前提で保留にする | 実機で確かめて記録する |
| 新しいファイルに保護クラスを付ける操作が、ロック中にも成功する | 確かめていない。失敗する場合は、その失敗が Chunk の書き込みの失敗（§7 の段階 3）になる | TST-DEV-03。失敗するなら、ディレクトリからの引き継ぎに切り替える（そのときは引き継がれることを先に確かめる） |
| `isExcludedFromBackup` が、iOS の実機でも配下で真になる・キャッシュされる | Mac 上でだけ確かめた | 保存の実装（シミュレータ）と TST-DEV-08 |
| 強制終了で失う音声が約 1 秒に収まる | 設計上の目標。OS の書き込みの扱いに依存する | TST-RCV-01・TST-DEV-05 で実測する |
| 取り出しのたびに開いて追記する方式で、録音の処理が遅れない | 確かめていない | 録音の実装（計測値）、TST-DEV-01。遅れるなら、追記をまとめる・記述子を保持する方式に改める |
| 5 秒ごとの `fsync`・確定時の `F_FULLFSYNC`・DB の取引ごとの `F_FULLFSYNC`（`synchronous = FULL`・`fullfsync = ON`。§3.4。録音中は約 30 秒ごとの Chunk の登録と、空白区間・経路の記録のたび）が、電池と性能に影響しない | 確かめていない | TST-DEV-01（電池消費の記録）。影響が大きければ、Chunk の登録だけの取引（`meeting.json` を書かない）を `NORMAL` に戻すかを検討する |
| 書き込みに失敗する状況で、未保存の記録を書ける | 予備（200 MB）を残すが、容量の枯渇では DB の書き込みも失敗しうる | TST-DEV-06。書けなかった末尾の Chunk は再起動後に検出できないので、段階 3 の表示で「終了すると失われる」と示す |
| 空き容量の値が、実際の書き込みの可否と一致する | OS の推定値である | 書き込みの失敗の捕捉を最後の防衛線にする |
| `PRAGMA quick_check` で、壊れた DB を検出できる範囲 | 全ページの検査ではない | 壊れた DB の試験（§12.1 の 18）。読み書きの途中で `database_corrupt` が返った場合も、次の起動で退避する |
| 保護データを読めない状態でアプリが起動される経路があるか | 分からない（録音・継続処理タスクは前面から始める設計） | TST-DEV-03。経路がなくても、退避しない規則（§3.5）は残す |
| 2026-11-27〜2027-01-02 に変えた・足したコード片（2027-01-02 に足した §3.1 の `LossEntry.confirmedGap` と `validated()` の検証（比べる範囲がどちらもない項目を拒否する形に同日に直した）、同日に変えた `validated()` の検証（`inconsistent` の連番の `invalid_header` が、`range` と並べて `unsavedRange` と終わりの印を持てるようにした）、分冊 [storage-sqlite.md](storage-sqlite.md) §2 の `loss_entries` の `confirmed_gap_start`・`confirmed_gap_count`、2027-01-01 に足した §3.1 の `LossEntry.originalEndUnconfirmed` と `validated()` の検証（`lost_unsaved` の項目だけが true）、分冊 [storage-sqlite.md](storage-sqlite.md) §2 の `loss_entries.original_end_unconfirmed`、12-28 に変えた §3.1 の `validated()`・`validGaps`（置き換える既存の空白区間の `interruptionId` の一致と、`rebuildGeneration` が `Int64.max` 以下であることの検証）、12-28 に変えた §9 の `UnsavedReconcile`（storage-recovery.md §2。`compare` が印 `originalEndUnconfirmed` を受け取り、結果 `coveredEndUnconfirmed` と、`lost` の `unconfirmed` を足した）、12-28 に説明だけを変えた §3.1 の `LossEntry.range`・`unsavedRange`、12-27 に足した §3.1 の `UnsavedChunkRecord.originalRangeConflicted`・`LossEntry.unsavedRangeConflicted` と、分冊 [storage-sqlite.md](storage-sqlite.md) §2 の `unsaved_chunks.original_range_conflicted`・`loss_entries.unsaved_range_conflicted`、12-27 に変えた §3.1 の `validated()`（意図の空白区間の `interruptionId` が null でないことと、`validGaps` で `interruptionId` が重複しないことと、`unsavedRangeConflicted` が `unsavedRange` と組であることの検証。`.sampleRange` を返す 3 つの検証を 1 つの `guard` にまとめた）、12-25 に足した §3.1 の `UnsavedChunkRecord.originalEndUnconfirmed`・分冊 [storage-sqlite.md](storage-sqlite.md) §2 の `unsaved_chunks.original_end_unconfirmed` と、§4.4 の `seal` が `recordConflictPreservingRange` に渡す `endUnconfirmed`、12-24 に変えた §3.1 の `validated()`（意図の空白区間の再開したかが null でないことの検証）、12-24 に変えた §4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`（`.part` を動かす・消す前に、元の範囲と競合を DB の 1 取引で残し、元の範囲を含む `meeting.json` の公開の完了を待つ。`MeetingStore.recordConflictPreservingRange(_:kind:existing:range:endUnconfirmed:at:)`（`async`）の宣言と本体、先行の範囲の控えは保存の実装で書く）、12-23 に変えた §3.1 の `validated()`（意図の空白区間の長さと終了時刻が null かの検証）と、§4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`（未保存の記録を残し、残った WAV の値で登録する。`ChunkRegistration` の `registerWithUnknownStart(_:preserving:)`・`registerOrMarkInvalid(_:surviving:preserving:)` の宣言は保存の実装で書く）・`ExistingChunk`・`ChunkFileWork.inspectIfExists`、12-22 に足した §3.1 の `LossEntry.unsavedRange` と `validated()` の `validUnsavedRanges`（12-26 に `LossEntry.range` の説明だけを変えた）、分冊 [storage-sqlite.md](storage-sqlite.md) §2 の `loss_entries` の `unsaved_range_start`・`unsaved_range_count`（§6.2。`LossKind` の宣言は保存の実装で書く）、12-20 に変えた §9 の `UnsavedReconcile`（突き合わせの相手を `Salvaged` で受け、開始位置が不明な WAV を `positionUnverified` にする。同日に `PartSalvage` とともに分冊 [storage-recovery.md](storage-recovery.md) へ移し、12-26 に `Salvaged.none` の説明だけを変えた）、12-20 に変えた §3.1 の `validated()`・`validGaps`（番号が 0 以上、再構築の世代の重複を入れた後の一覧で拒否）と §4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`（行がなければ開始位置不明で登録。`ChunkRegistration.registerWithUnknownStart` の宣言は保存の実装で書く）、12-19 に変えた §3.1 の `validated()`（例外確定の意図の空白区間を入れた後の空白区間の一覧の検証、`unknownLengthLosses` の位置の検証、空白区間の規則を `validGaps` にまとめた）、12-19 に変えた §4.4 の `seal` の `quarantineWithoutRecord` の分岐（隔離の前に競合 `record_missing` を記録する）、12-15 に足した storage-sqlite.md の `chunk_conflicts.incoming_start_sample`（`recordConflict` が来た Chunk の開始サンプルを入れる。`recordConflict` の本体は保存の実装で書く）、12-13 に変えた §4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`・`discardDuplicate` の分岐の順（`.part` の削除・隔離・競合の記録の後に `registerOrHold` を置く）、12-13 に足した §3.1 の `LossEntry.position`・`FinalizationIntentRecord.interruptionGaps`・`validated()` の欠落の位置の検証（`LossKind.interruptionDrain` を使う。`LossKind` の宣言は保存の実装で書く）と storage-sqlite.md の `loss_entries.position`、12-13 に足した §6.1 の `FinalizationBarrier.evaluate` の `unresolvedInterruptions`（`FinalizationBlocker.unresolvedInterruptions` の定義は保存の実装で書く）、12-13 に変えた §4.4 の `ChunkFileWork.publish`・`remove`（会議と `DeletionGate` を受け取り、I/O の開始時に削除中の印を確かめる。`publishRecord` も同じ）とその呼び出し（`seal`・`quarantine`）、12-12 に足した §3.1 の `GapRecord.interruptionReason`・`interruptionEventAt` と storage-sqlite.md の `recording_gaps` の 2 列、12-12 に変えた §3.1 の `validated()` の排出の完了の印と位置の組の検証、12-12 に変えた §4.4 の `seal` の同じ連番の待ち（`sealWaiters` に番号を付け、`waitForSeal`・`cancelSealWait` で Task の取り消しの時に自分の待ちだけを外して再開し、確定中の印を立てずに `StorageFailure.sealAborted` を返す。`awaitAppends` の打ち切り（上限・取り消し）も同じ失敗を返す。種類と段は `rejectedForDeletion` と同じく保存の実装で決める）、12-12 に足した §3.1 の `PendingInterruptionRecord.drainedAtSample`、12-12 に変えた §4.4 の `appendPart`（`async` にし、控えた番号の呼び出しは自分の番号の書き込みの結果を待って返す。`admitAppend` の結果の型と `awaitOwnAppend`・`endAppend(_:_:result:)` は保存の実装で書く）、12-10 に変えた §4.4 の `appendPart`（番号の順にだけ `.part` へ書き、書き込みの失敗の後は書かない。控えと印の状態は保存の実装で書く）と `seal` の待ちの打ち切り（`awaitAppends` の上限 `StorageTuning.appendSettleTimeoutMs`。打ち切りの失敗の種類と段は `rejectedForDeletion` と同じく保存の実装で決める）、12-08 に足した §3.1 の `PendingInterruptionRecord.drainFinished`、12-08 に変えた §4.3 の `ChunkStoring` と §4.4 の `appendPart`・`seal` の追記の番号（`appendNumber`・`lastAppendNumber`。番号の状態と `admitAppend`・`endAppend`・`awaitAppends` は保存の実装で書く）、12-06 に変えた §4.4 の `seal` の `discardDuplicateUnverifiable`・`quarantineWithoutRecord`・`discardDuplicate` の分岐（`registerOrHold` の結果 `.held`・`.issued` を見て `SealOutcome.registrationHeld` を返す。`SealOutcome` の定義と `registrationHeld` の場合分け、保留が解けたことを呼び出し側へ知らせる通知のシグネチャは保存の実装で書く）、12-05 に足した §3.1 の `GapRecord.rebuildGeneration`・`PendingInterruptionRecord.awaitedRebuildGeneration` と storage-sqlite.md の `recording_gaps.rebuild_generation`、12-03 に変えた §4.3 の `SyncCadence`（`reset` を外し、書きかけファイルごとに持つ）と §4.4 の `appendPart`・`cadences`、12-01 に変えた §4.4 の `seal`（`async`・確定中の印・`ChunkFileWork` の `@concurrent` の関数で actor の外の I/O・発行済みの I/O の一覧への登録と `await` の後の削除中の確認。`rejectIfDeleting` が返す `StorageFailure.rejectedForDeletion` の種類と段は未定で、実装の作業で architecture.md §8 の `StorageFailureKind` と合わせて決める）・`quarantine`・`ChunkFileWork`、§3.1 の `UnsavedChunkRecord`・`GapRecord.endIsArrivalBound`（11-30）、§4.4 の `ExistingHashRecord`・`SealDecision`・`seal`、storage-sqlite.md §3 の `ChunkTable.removeUnsavedRecord`、§8 の `ProtectionCoordinating`、§9 の `UnsavedReconcile`（storage-recovery.md §2））がビルドできる | ビルドしていない（§12.3 の確認は、それより前の版のもの） | 保存の実装の最初にビルドとテストで確かめ、本書を直す |
| `MeetingRecordStoring` などの protocol のシグネチャ（登録の保留が解けたことを知らせる通知の経路を含む。届く順は §4.4 の「登録の保留」のとおり仮定しない） | `ChunkStoring` だけをビルドして確かめた（12-08 に追記の番号を足した版はビルドしていない。上の行） | 保存の実装で確定し、本書に追記する |
| 照合 g のⓑで記録を残し、`drainFinished` が false の記録に作る欠落 `interruption_drain` の位置（`LossEntry.position` は必須。後に音声があるので、関連付ける場合の「c〜f の後の音声の末尾」は再開の後の音声の後ろになる） | 決めた（2026-12-18 のレビュー対応 80 回目）: 待つ再構築の空白区間の位置より前に始まる音声の末尾（空白区間の位置で頭打ち。なければ 0）と、その音声の連番 + 1（頭打ちにした音声はその音声の連番）（§9 の照合 g、基本設計 storage.md §8、[recording.md](recording.md) §5.4 のⓑ） | 復旧の実装（§1 の 8）で、[recording.md](recording.md) §11.1 の 20 の試験で確かめる |
| 照合 d（§9）で、DB に行のない WAV のヘッダが §6.1 の順 3 の検証に通らず、開始サンプルも読めない場合に、`registerWithUnknownStart` が `sample_count`（`NOT NULL`）に入れる値（§4.4 の `registerOrMarkInvalid` で、残った WAV のヘッダが検証に通らない場合も同じ値にする） | 決めていない（来た Chunk のサンプル数は使わない。ヘッダからはサンプル数を読めず、比べる DB の値もない。書き出しの目録の欠落（[export.md](export.md) §2 の「開始位置が不明な Chunk」）に現れる値と合わせて決める。§9 の未保存の記録の突き合わせも、この値を `Salvaged.unpositioned` のサンプル数として使うので、救済できなかったサンプル数（`positionUnverified` の `unrecovered`）とも合わせて決める。2026-12-20） | 保存の実装で決め、本書の照合 d・未保存の記録と export.md を直す |
| 120 分の会議の Barrier（約 220 MiB の読み直し）にかかる時間（例外確定では、承認の操作の後の検査し直しでも同じ量を読む。§6.2 の手順 7） | 測っていない | 保存の実装（計測値）。進み具合を表示する |

---

## 16. 出典

満たす要件: —（出典の一覧。満たす要件はない）

確認日 2026-11-16。

- iOS 27.2 SDK の `sqlite3.h`（SQLite 3.54.0。`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`・`SQLITE_OPEN_EXRESCODE`、拡張コード `SQLITE_CONSTRAINT_UNIQUE`・`SQLITE_CONSTRAINT_PRIMARYKEY`、`sqlite3_backup_init`・`_step`・`_finish`、`sqlite3_wal_checkpoint_v2` と `SQLITE_CHECKPOINT_TRUNCATE`）
- iOS 27.2 SDK の `sys/stdio.h`（`renamex_np`・`RENAME_EXCL`）、`sys/fcntl.h`（`F_FULLFSYNC`・`O_NOFOLLOW`・`O_CLOEXEC`）
- iOS 27.2 SDK の `Foundation.swiftinterface`・`NSFileManager.h`・`NSURL.h`（保護クラスの属性、バックアップ除外、重要用途向けの空き容量、属性のキャッシュの破棄）
- Xcode 27.2（27B52）・Swift 6.4.2 の `swift build`・`swift test`（一時の Package で実行。§12.3 の結果はこの実行による。`STRICT` の表・`secure_delete`・WAL の切り詰め・オンラインバックアップ・属性の挙動は、macOS 同梱の SQLite と macOS のファイルシステムで動かして確かめたもの）
- Minutes `docs/design-local-phase1.md` §3.4・§11・§13・§16・§21〜§23・§26、`docs/design-local-phase2.md` §8（別リポジトリ・読み取り専用。本作業では参照できず、基本設計の記述に基づいた）
- [SQLite Release 3.54.0](https://sqlite.org/releaselog/3_54_0.html)（上流の 3.54.0 の公開記録。SDK に同梱された版の根拠は `sqlite3.h` の `SQLITE_VERSION`。確認日 2026-11-18）、[Apple: FileProtectionType](https://developer.apple.com/documentation/foundation/fileprotectiontype)（ページの存在を確認。確認日 2026-11-20）
- **出典の URL について（確認日 2026-11-27）:** 上の SDK のヘッダ・`.swiftinterface` は、Xcode に同梱されたローカルのファイルで、公開の URL はない。版の根拠は、SDK の版（iOS 27.2）は `xcodebuild -showsdks`、Xcode 27.2（27B52）は `xcodebuild -version`、Swift 6.4.2 は `swift --version`、各 API の対応 OS は SDK の宣言（`@available`・`API_AVAILABLE`）で確かめたものである（[dev-environment.md](dev-environment.md) §2）。Apple の文書のページは、本文が JavaScript で描かれ、対応 OS の記述を取得できないので、版の根拠にしない
