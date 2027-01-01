# MinutesMobile 詳細設計書 ── アーキテクチャ

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版）。2026-12-06 に UD-10 で再確認し、共通基盤を実装中（§13.1 の 1〜8。5 の時計を進めても経過時間が変わらないことは 9 で確かめる） |
| 作成日 | 2026-11-16（技術情報の確認日 2026-11-16。Xcode・Swift の版は 2026-12-06 に再確認し、Xcode 27.2（27B52）・Swift 6.4.2 のままで §13.3 の確認と同じ SDK） |
| 満たす要件 ID | FR-FIN-03、FR-REC-04・07、NFR-PWR-02、NFR-MNT-01〜05、SEC-NET-01・05・06、SEC-DAT-07、SEC-LOG-01〜05、SEC-PLT-04・05、SEC-INP-01・03、TST-GEN-01〜08、INV-01〜10 |
| 関係する制約 | CON-01・04・07 |
| 対応する基本設計 | [../02-basic-design/architecture.md](../02-basic-design/architecture.md)（設計決定 BD-ARC-01〜08 を引用する） |
| 関連文書 | [dev-environment.md](dev-environment.md)・[recording.md](recording.md)・[storage.md](storage.md)・[transcription.md](transcription.md)・[ui.md](ui.md)・[export.md](export.md) |

本書は、ほかの 5 文書が共通で使う土台（ターゲットの分割、共通の型、状態遷移、注入点、並行性、エラー、ログ、テストの規約）を定める。個別機能の型とアルゴリズムは関連文書にある。

**本書のコード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（§13.3）。その後に変えた・足したコード片はビルドしていない（「断定しない事項」の表に挙げる）。実ファイルを作ったコード片には照合の印（`<!-- file: -->`・`<!-- excerpt: -->`）を付けてある（§2.2 の `Package.swift`、§3.1 と §3.2 の `Identifiers.swift`、§3.2 の `Failures.swift`、§4 の `AudioTimeline.swift`、§5.2 の `MeetingStateMachine.swift`、§11.1 の `MeetingStateMachineTests.swift`）。印のないコード片は、実ファイルがまだない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. 位置づけと範囲

満たす要件: NFR-MNT-02・04 ／ 決定: BD-ARC-01・02、UD-10

| 本書で決めること | 節 |
| --- | --- |
| Package のターゲット分割、ファイルの置き場所、静的解析の例外の場所 | §2 |
| 会議 ID・連番・世代番号などの共通の型と検証 | §3 |
| 2 つの時間軸の変換 | §4 |
| 会議の状態遷移（状態 × 事象 × 副作用） | §5 |
| 依存の注入点（protocol、本番の実装、テストの差し替え） | §6 |
| 実行コンテキストと、録音パイプラインを起こす合図 | §7 |
| エラーの分類と、利用者に見せる問題への写像 | §8 |
| 型付きログのイベント一覧と privacy の指定 | §9 |
| アプリの組み立てと、差し替え用の起動の引数 | §10 |
| テストコードの規約 | §11 |

実装の単位は「共通基盤」（[../../PROGRESS.md](../../PROGRESS.md) §1）で、§2〜§11 の型と、テスト用の差し替え（§6.3）を作る。機能のコードはまだ書かない。

---

## 2. Package とターゲット

満たす要件: NFR-MNT-01・02・03、TST-GEN-04、TST-CI-02 ／ 制約: CON-04 ／ 決定: BD-ARC-02・07、BD-DEV-04

### 2.1 ターゲットの分割

基本設計 §2.3 の 4 つ（Domain・Storage・Audio・Transcription）に、手順を置く `MinutesApplication`、注入用の本番実装を置く `MinutesSystem`、テスト用の差し替えを置く `MinutesTestSupport` を足す。

```mermaid
flowchart TB
    APP["MinutesMobile（アプリ）<br/>View・Store・iOS 固有のアダプタ・組み立て"]
    APPL["MinutesApplication<br/>用途ごとの手順（actor）"]
    STO["MinutesStorage<br/>SQLite・ファイル・SHA-256"]
    AUD["MinutesAudio<br/>リングバッファ・変換・録音パイプライン"]
    TRN["MinutesTranscription<br/>音声認識エンジンのアダプタ"]
    SYS["MinutesSystem<br/>時計・ID・乱数・タイマー・ログ・設定"]
    DOM["MinutesDomain<br/>純粋ロジックと注入点の protocol"]
    TS["MinutesTestSupport<br/>差し替え・一時ディレクトリ・合成音声"]
    APP --> APPL
    APP --> STO
    APP --> AUD
    APP --> TRN
    APP --> SYS
    APPL --> DOM
    STO --> DOM
    AUD --> DOM
    TRN --> DOM
    SYS --> DOM
    TS --> DOM
```

| ターゲット | 置くもの | import してよいもの | 依存 |
| --- | --- | --- | --- |
| `MinutesDomain` | 状態遷移、Barrier、Chunk 分割、WAV の符号化と検証、時間軸、統合、再試行の判定、容量の判定、入力の検証、ZIP のヘッダの組み立て、エラーの型、ログのイベント、**注入点の protocol** | Foundation だけ | なし |
| `MinutesApplication` | 録音・確定・復旧・削除・文字起こし・書き出しの手順（actor）。判断は Domain に委ね、I/O は protocol 越しに行う | Foundation | Domain |
| `MinutesStorage` | 保存ルート、SQLite のラッパー、Chunk とメタデータの保存、アーカイブの書き出し | Foundation・SQLite3・CryptoKit・zlib | Domain |
| `MinutesAudio` | リングバッファ、変換、録音パイプライン、音声入力（AVAudioEngine） | AVFAudio・Synchronization・Dispatch | Domain |
| `MinutesTranscription` | `SpeechAnalyzer` を包むエンジンの実装 | Speech・AVFAudio・CoreMedia | Domain |
| `MinutesSystem` | 時計・UUID・乱数・周期の合図・`os.Logger`・`UserDefaults` の本番実装 | Foundation・os・Dispatch | Domain |
| `MinutesTestSupport` | 手動の時計、連番の ID、固定の乱数、ログの記録、一時ディレクトリ、合成音声、各 protocol の差し替え | Foundation・Synchronization | Domain |

分割の理由:

- **依存の向きをビルドで強制する**（BD-ARC-02 ③）。Storage・Audio・Transcription・System は互いを参照できず、Application は I/O の実装を参照できない。層をまたぐ呼び出しを書くとビルドが通らない。
- **手順（Application）を Mac 上の `swift test` で回せる**。差し替えた protocol だけで録音から確定までを通せる（TST-GEN-04）。
- iOS にしかない API（`AVAudioSession`・UIKit・ActivityKit・BackgroundTasks・UserNotifications）のアダプタはアプリターゲットに置く。macOS でもビルドできる API（AVAudioEngine・AVAudioConverter・Speech・SQLite・CryptoKit・zlib）のアダプタは Package に置き、Mac 上のテストの対象にする。
- `MinutesDomain` が Foundation 以外を import していないことは、ビルドでは強制できない。レビューで確かめる（§12 の NS-A-03）。

### 2.2 `Packages/MinutesKit/Package.swift`

[dev-environment.md](dev-environment.md) §11.1 の内容を、次のとおり確定する（作業単位 2 でこの内容のファイルを作る）。Swift 6.4.2 でビルドとテストが通ることを確かめた。

<!-- file: Packages/MinutesKit/Package.swift -->

```swift
// swift-tools-version: 6.4
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "MinutesKit",
    platforms: [
        .iOS("27.2"),
        .macOS("27.2"),
    ],
    products: [
        .library(
            name: "MinutesKit",
            targets: [
                "MinutesDomain", "MinutesApplication", "MinutesStorage",
                "MinutesAudio", "MinutesTranscription", "MinutesSystem",
            ],
        ),
        .library(name: "MinutesTestSupport", targets: ["MinutesTestSupport"]),
    ],
    targets: [
        .target(name: "MinutesDomain", swiftSettings: strict),
        .target(name: "MinutesApplication", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesStorage", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesAudio", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesTranscription", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesSystem", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .target(name: "MinutesTestSupport", dependencies: ["MinutesDomain"], swiftSettings: strict),
        .testTarget(
            name: "MinutesDomainTests",
            dependencies: ["MinutesDomain", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesApplicationTests",
            dependencies: ["MinutesApplication", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesStorageTests",
            dependencies: ["MinutesStorage", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesAudioTests",
            dependencies: ["MinutesAudio", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
        .testTarget(
            name: "MinutesTranscriptionTests",
            dependencies: ["MinutesTranscription", "MinutesTestSupport"],
            swiftSettings: strict,
        ),
    ],
    swiftLanguageModes: [.v6],
)
```

- 外部の依存は 0 件のままである（BD-ARC-07）。
- `MinutesTestSupport` は製品 `MinutesKit` に含めない。アプリには組み込まれず、テストターゲットだけが使う。
- テストターゲットは 5 つに分かれるが、入れ子の静的解析の設定は `Packages/MinutesKit/Tests/.swiftlint.yml` の 1 つで全部に効く（[dev-environment.md](dev-environment.md) §6.4。変更なし）。

### 2.3 ディレクトリ

```text
Packages/MinutesKit/
  Package.swift
  Sources/
    MinutesDomain/
      Identifiers.swift  AudioTimeline.swift  MeetingStateMachine.swift
      Ports.swift  Failures.swift  Logging.swift          # 本書
      Recording/  Storage/  Transcription/  Export/  Interface/   # 各文書の純粋ロジック
    MinutesApplication/
      RecordingService.swift  FinalizationService.swift  RecoveryService.swift
      DeletionService.swift  TranscriptionService.swift  ExportService.swift
      LaunchConfiguration.swift
    MinutesStorage/
      Storage/StorageRoot.swift                            # ディレクトリを作ってよい唯一の型
      Files/  SQLite/  Chunks/  Meetings/  Jobs/  Archive/
    MinutesAudio/
    MinutesTranscription/
    MinutesSystem/
      SystemDependencies/                                  # 時計・UUID・乱数・タイマーを直接呼んでよい場所
      Logging/AppLogger.swift                              # os.Logger を直接使ってよい唯一のファイル
      Settings/SettingsStore.swift                         # UserDefaults を直接使ってよい唯一のファイル
    MinutesTestSupport/
      TestSupport/TemporaryDirectory.swift                 # テスト用に一時領域と UUID を使ってよい唯一のファイル
  Tests/
    .swiftlint.yml
    MinutesDomainTests/  MinutesApplicationTests/  MinutesStorageTests/
    MinutesAudioTests/  MinutesTranscriptionTests/
MinutesMobile/
  App/            # 起動・組み立て（AppEnvironment）・アプリのデリゲート
  Features/       # 画面ごとの View と Store（ui.md）
  Platform/       # iOS 固有のアダプタ（AVAudioSession・通知・Live Activity・継続処理タスク・端末の状態）
  Clipboard/ClipboardWriter.swift                          # UIPasteboard を直接使ってよい唯一のファイル
```

### 2.4 静的解析の例外の場所（確定）

[dev-environment.md](dev-environment.md) §6.3 の仮のパスを、**変更せずに確定する**。`.swiftlint.yml` の `excluded` と `tools/lint-fixtures/` は変えない。

| 例外の場所 | 確定したパス | 対象の規則 |
| --- | --- | --- |
| ログの型 | `Packages/MinutesKit/Sources/MinutesSystem/Logging/AppLogger.swift` | `no_direct_logger` |
| 設定の型 | `Packages/MinutesKit/Sources/MinutesSystem/Settings/SettingsStore.swift` | `no_direct_user_defaults` |
| 保存ルートの型 | `Packages/MinutesKit/Sources/MinutesStorage/Storage/StorageRoot.swift` | `no_direct_directory_access` |
| コピーの型 | `MinutesMobile/Clipboard/ClipboardWriter.swift` | `no_direct_pasteboard` |
| 注入用の本番実装 | `Packages/MinutesKit/Sources/MinutesSystem/SystemDependencies/` の下 | `no_direct_clock`・`no_direct_uuid`・`no_direct_sleep_timer`・`no_direct_random` |
| テスト用の一時ディレクトリの型 | `Packages/MinutesKit/Sources/MinutesTestSupport/TestSupport/TemporaryDirectory.swift` | `no_direct_directory_access`・`no_direct_uuid` |

例外のパターンはディレクトリ名とファイル名で一致する（`.*/Logging/AppLogger\.swift` など）。同じ名前のファイルを別のターゲットに作ると、そこも例外になってしまう。**上の表以外の場所に、同じディレクトリ名とファイル名の組を作らない**（§12 の NS-A-04）。

---

## 3. 共通の型

満たす要件: SEC-INP-01・03、TST-GEN-05、FR-REC-03 ／ 決定: BD-STO-06

### 3.1 会議 ID と連番

パスの部品になる値は、形式を検証した型でしか作れないようにする。利用者の入力（タイトル）を受け取る入口は持たない（BD-STO-06）。

<!-- excerpt: Packages/MinutesKit/Sources/MinutesDomain/Identifiers.swift -->

```swift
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
```

- `ChunkSequence` の `Codable` も `MeetingID` と同じ形で、範囲外の値を `PersistedDataError.invalidValue(field: .sequenceNo)` で拒否する（自動の合成の `init(from:)` は検証を通らずに値を作るので、使わない）。
- 大文字の UUID は拒否する。同じ会議が大文字と小文字の 2 つのディレクトリに分かれるのを防ぐ（大文字と小文字を区別するファイルシステムを前提にする）。
- 連番の上限 999,999 は約 347 日分に当たり、実用上は届かない。届いた場合は録音を停止する（ファイル名の桁を超えるため）。

### 3.2 世代番号と永続データの検証の失敗

世代番号は `Identifiers.swift`（§3.1 の型の後ろ）に置く。§13.1 の 8 で作った。このファイルのコード片は §3.1 と本節に分かれ、どちらも照合の印が `excerpt:` なので、`--update-snippets` では書き直されない（実ファイルを変えたら手で合わせる）。

<!-- excerpt: Packages/MinutesKit/Sources/MinutesDomain/Identifiers.swift -->

```swift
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
```

永続データの検証の失敗は `Failures.swift`（§8.1 の型と同じファイル）の先頭に置く。§13.1 の 3 で作った（§8.1 の型を足したら、照合の印を `excerpt:` に変える）。

<!-- file: Packages/MinutesKit/Sources/MinutesDomain/Failures.swift -->

```swift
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
```

世代番号を使う場所と、何が古い応答になるかを次に固定する。

| 場所 | 世代を進めるとき | 捨てる応答 |
| --- | --- | --- |
| 録音セッション（[recording.md](recording.md) §5） | 入力の開始・再構築・停止を始めるたび | 前の世代の「最初のバッファ到着」「再構築の完了」「再開の完了」 |
| 文字起こしのジョブ（[transcription.md](transcription.md) §5） | `processing` に入るたび（UUID の実行世代。回数は使わない） | 前の実行の成功・失敗・中止の通知 |
| Store（[ui.md](ui.md) §5） | 画面が要求を出すたび | 前の要求への応答 |
| 書き出し（[export.md](export.md) §3） | 書き出しを始めるたび（書き出し ID） | 中止した書き出しの完了 |

`PersistedField` は、どの項目が不正だったかを示す閉じた列挙型で、ログにも書ける（§9）。値そのもの（タイトルや日時）は持たない。

- 項目は、検証で使う 9 つに確定する（2026-12-06 に 7 つ、2026-12-23 に `stopReason`・`finalizationMode` を足した）。`meetingID`・`sequenceNo` は §3.1、`status` は §5.2 と [storage.md](storage.md) §3.1、`stopReason`・`finalizationMode` は §5.2、`title`・`sampleRange`・`gap`・`route` は [storage.md](storage.md) §3.1 の `MeetingDocument.validated()` で使う。項目を足すときは、本書の列挙を同じ作業で直す。
- rawValue は英小文字と `_` だけにする（ログの欄の値になるため。TST-SEC-07）。
- `decodeValue(from:)` は、rawValue が永続データの表記になる列挙型の `init(from:)` から呼ぶ内部の関数で、§5.2 の `MeetingStatus`・`StopReason`・`FinalizationMode` が使う。自動の合成の `init(from:)` は、未知の値で `DecodingError` を投げ、その説明文に不正な値がそのまま入る（「Cannot initialize … from invalid String value …」。2026-12-23 に Mac で確かめた）ので使わない（SEC-LOG-04、NS-A-10）。`MeetingID`・`ChunkSequence` は §3.1 の検証を持つので、この関数を使わない。
- `LogSymbolSource`（§9.1）への準拠は、ログの型を作る §13.1 の 11 で足す。それまでは宣言に含めない（`LogSymbolSource` がまだないため）。

---

## 4. 2 つの時間軸

満たす要件: FR-REC-04、FR-TRV-03、INV-08 ／ 決定: BD-ARC-04、BD-UI-02

基本設計 §6 の式をそのまま関数にする。入力はサンプル番号と空白区間だけで、時計を読まない。

<!-- file: Packages/MinutesKit/Sources/MinutesDomain/AudioTimeline.swift -->
```swift
/// 音声の固定値（FR-REC-01）
public enum AudioConstants {
    public static let sampleRate = 16000
    public static let chunkSamples = 480_000
    public static let bytesPerSample = 2
    public static let wavHeaderBytes = 44
}

/// 空白区間。位置は「空白の直後に来るサンプルの番号」（基本設計 architecture.md §6）
public struct RecordingGap: Equatable, Sendable {
    public let position: Int64
    /// ミリ秒。長さが分からない空白（割り込み中に終了した会議の末尾）は nil（storage.md §9）
    public let durationMs: Int64?

    public init(position: Int64, durationMs: Int64?) {
        self.position = position
        self.durationMs = durationMs
    }
}

/// 2 つの時間軸の変換（BD-ARC-04、INV-08）。入力はサンプル番号だけで、時計を読まない
public struct AudioTimeline: Equatable, Sendable {
    /// 位置の昇順
    public let gaps: [RecordingGap]

    public init(gaps: [RecordingGap]) {
        self.gaps = gaps.sorted { $0.position < $1.position }
    }

    /// サンプル s から始まる区間の開始時刻（ms）。位置が s 以下の空白を足す
    public func startTimeMs(ofSample sample: Int64) -> Int64 {
        Self.audioMs(sample) + gapTotalMs { $0.position <= sample }
    }

    /// 終了位置 e（e を含まない）の終了時刻（ms）。位置が e 未満の空白を足す
    public func endTimeMs(ofSample end: Int64) -> Int64 {
        Self.audioMs(end) + gapTotalMs { $0.position < end }
    }

    /// 録音中の経過時間（ms）。閉じた空白だけを数える（BD-UI-02）
    public static func elapsedMs(totalSamples: Int64, closedGapTotalMs: Int64) -> Int64 {
        audioMs(totalSamples) + closedGapTotalMs
    }

    /// 16 kHz では 1 ms が 16 サンプル。端数は切り捨てる
    private static func audioMs(_ samples: Int64) -> Int64 {
        samples / Int64(AudioConstants.sampleRate / 1000)
    }

    private func gapTotalMs(where included: (RecordingGap) -> Bool) -> Int64 {
        gaps.reduce(into: Int64(0)) { total, gap in
            if included(gap) {
                total += gap.durationMs ?? 0
            }
        }
    }
}
```

確かめた値（10 秒の位置＝サンプル 160,000 に 120 秒の空白がある場合）:

| 入力 | 結果 | 意味 |
| --- | --- | --- |
| `endTimeMs(ofSample: 160_000)` | 10,000 | 空白の直前で終わる区間には空白を足さない |
| `startTimeMs(ofSample: 160_000)` | 130,000 | 再開後の最初のサンプルから始まる区間には足す |
| `startTimeMs(ofSample: 159_999)` | 9,999 | 空白の前のサンプル |
| `endTimeMs(ofSample: 160_001)` | 130,000 | 空白をまたいで終わる区間 |

- 位置・サンプル数は `Int64` で持つ。120 分は 115,200,000 サンプルで 32 bit にも収まるが、バイト数との積で桁あふれを起こさないよう 64 bit に統一する。
- 長さが分からない空白は 0 として数える。割り込み中に終了した会議の末尾の空白では、どのセグメントの時刻も変わらない（[storage.md](storage.md) §9）。長さが分からない中断を承認して作った途中の空白（UD-11。[recording.md](recording.md) §5.4 のⓓ-2。承認の後に後の保存済みの音声が残らない中断は、再開「いいえ」の末尾の空白になる。[storage.md](storage.md) §6.3 の①）では、その後の時刻はその中断の長さを数えないので正確でなく、画面と書き出しはその後のすべての時刻に印を付ける（ほかの空白区間の誤差（`endIsArrivalBound` の空白区間の長さは上限）と重なるので、ずれの大きさと向きは示さない。基本設計 architecture.md §6。[ui.md](ui.md) §4.4、[export.md](export.md) §8）。**途中か末尾かによらず、長さが分からない空白（`durationMs` が nil）はすべて印の起点にする**（末尾の空白でも、後の位置に別の空白区間が残れば、その時刻は中断の長さの分だけ正確でない。後に音声が残るかでは決めない。後に時刻のある行がなければ、起点にしても印は付かない。`RecordingGap` は再開したかを持たないので、欄を足さずに決まる。2026-12-27）。**印を求める関数（`endIsArrivalBound` の空白区間の後の時刻にも印を返す。`RecordingGap` に印を持たせる）と `RecordingGap.durationMs` の説明の直しはまだで、実装を変えるのでスキル `tdd-implement` で足す**（PROGRESS.md §2）。この関数は、空白区間に加えて、解消していない割り込みの記録（空白区間のないもの。[export.md](export.md) §3.4 の `ExportSnapshot.unresolvedInterruptions`）の位置の一覧と、位置のない記録の有無を、空白区間とは別の入力で受け取り、空白区間による判定によらずに起点にする（記録の位置より後のサンプル位置に印を返し、位置のない記録があればすべての時刻に返す。2026-12-20）。前後はサンプル位置で決め、起点と同じサンプル位置の行の扱い（種類の順、空白区間どうしの `gaps` の並びの順、割り込みの記録と空白区間の前後）は行を並べる側（書き出し・画面）が決める（[export.md](export.md) §8 の「正確でない時刻の印」。画面と書き出しは同じ関数と同じ入力を使う）。
- 空白区間そのものの開始時刻（書き出しと画面の空白区間の行。基本設計 §6 の「空白の開始」）は、上の 2 つの関数では求められない（`startTimeMs(ofSample:)` は自身と同じ位置の後の空白区間の長さも足し、`endTimeMs(ofSample:)` は同じ位置の前の空白区間の長さを足さない）。**空白区間の開始時刻の関数 `startTimeMs(ofGapAt:)` を足す**（未実装。上の印の関数と同じく、実装を変えるのでスキル `tdd-implement` で足す。PROGRESS.md §2。2026-12-25）: `AudioTimeline.gaps`（位置の昇順に並べた後）の中の番号を受け取り、その空白区間の位置の分の時刻に、同じ `AudioTimeline.gaps` でそれより前にある空白区間の長さの合計だけを足す（`null` は 0）。版のファイルの `gaps` の番号を渡さない（承認で作る空白区間（UD-11）は、前の位置に新しい大きな `gapNo` で足されるので、`gapNo` の順は位置の順と限らない）。呼び出し側は、空白区間の行も同じ並べ方（位置の昇順、同じ位置では元の並び）で作り、番号を合わせる。同じ位置の空白区間の前後は、呼び出し側が、版のファイルの `gaps` の並び（`gapNo` の昇順。[transcription.md](transcription.md) §6.2）のまま `init(gaps:)` に渡して伝える（この並びが発生の順とは限らない位置でも、関数は渡した順のまま数え、正確でない時刻の印は行を並べる側が付ける。[export.md](export.md) §8 の「割り込みの行と空白区間の前後」。2026-12-27）。`init` は位置の昇順に並べ、**同じ位置では渡した順を保つ**（関数を足すときに試験で確かめる: 60 秒の位置に 10 秒・5 秒の空白区間をこの順に渡すと、開始時刻が 60,000 ms・70,000 ms、逆の順に渡すと 60,000 ms・65,000 ms になり、どちらも `startTimeMs(ofSample:)` は 75,000 ms になること。120 秒の位置・60 秒の位置の順に渡すと、並べた後の番号 0 が 60 秒の位置の空白区間になること）。
- 画面の時刻表示（`hh:mm:ss`）への整形は UI の関数で、この型は ms までを扱う。

---

## 5. 会議の状態遷移

満たす要件: FR-FIN-02・03、FR-INT-05、FR-STT-05、TST-GEN-06 ／ 決定: BD-ARC-01

### 5.1 遷移の表

要件 §5.5 の図の MVP の範囲を、状態 × 事象の表にする。**この表にない組み合わせはすべて拒否する**（`reduce` が `nil` を返す）。

| 現在の状態 | 事象 | 次の状態 | 副作用の指示（順に実行する） |
| --- | --- | --- | --- |
| `recording` | `stopRequested(理由)` | `stop_requested` | 停止理由と検出時刻を記録 → 状態を保存 → 中断通知を取り消す（通知のキューに並べ、戻っていない予約の呼び出しの後に実行させる。完了は上限まで待ち、上限を過ぎたら取り消しをキューに残して進む。取り消しを確かめられなければ、予約し直さず、同じ枠の中で呼び直す。[recording.md](recording.md) §7 の「停止の経路の取り消し」） → オーディオセッションを無効化 |
| `stop_requested` | `finalizationStarted` | `finalizing` | 状態を保存 → Barrier を評価 |
| `finalizing` | `barrierPassed`（現在の確定の試行の結果だけ。下の「Barrier の結果の対応付け」） | `finalized` | 確定方式 `barrier` を記録 → 状態を保存 → 文字起こしの開始条件を評価 → 保護クラスを見直す |
| `finalizing` | `barrierFailed`（同上。起動時の復旧が出すものを除く） | `stop_requested` | 状態を保存（理由は Barrier の結果として別に保存する） |
| `stop_requested` | `lossAcknowledged` | `finalized` | 確定方式 `acknowledged_loss` を記録 → 状態を保存 → 文字起こしの開始条件を評価 → 保護クラスを見直す |
| `finalized` | `transcriptionStarted(元の版)`（元の版が現在の版と一致する） | `transcribing` | 状態を保存 |
| `transcribed` | `transcriptionStarted(元の版)`（元の版が現在の版と一致する） | `transcribing` | 状態を保存 |
| `transcribing` | `transcriptionPartiallyFailed` | `transcribing` | なし |
| `transcribing` | `transcriptionCompleted` | `transcribed` | 状態を保存 → 保護クラスを見直す |

- `stopRequested` の理由は `manual`・`interruption_unresumed`・`no_input`・`disk_full`・`write_failed`・`terminated`（FR-INT-05）。`write_failed` は保持の上限による停止のうち、原因がすべて容量の不足とは判定できない場合で、停止の手順・保持・再試行・通知の有無は `disk_full` と同じ（違うのは記録する理由と利用者への文言だけ。基本設計 [storage.md](../02-basic-design/storage.md) §6 の「停止理由」）。起動時の復旧で `recording` の会議を止める場合も同じ事象を使う（理由が `terminated` または `interruption_unresumed`）。
- `finalizationStarted` は「末尾の Chunk の保存が終わった」と「確定待ちからの再試行」の両方で使う（どちらも `stop_requested` → `finalizing`）。
- **Barrier の結果の対応付け:** `FinalizationService` は、`finalizationStarted` の遷移を保存するたびに確定の試行の識別子（`IDGenerator` の UUID。メモリ上だけ）を発行し、その試行の Barrier の評価の結果に持たせる。結果から作る `barrierPassed`・`barrierFailed` は、`reduce` に渡す直前に、識別子が現在の試行のものかを確かめ、違えば（前の試行の結果が遅れて届いた）捨てる。照合と `reduce` の間には `await` を置かない。続く保存（`MeetingStore` への `await`）の間に現在の試行は変わらない: 保存が成功するまでメモリ上の状態は `finalizing` のまま（[storage.md](storage.md) §5 の「確定・例外確定の保存の失敗」）なので、その間に届く `finalizationStarted` は `reduce` に拒否され、新しい試行の識別子は発行されない。照合はサービスの側で行い、`reduce` の引数と遷移の表の試験は変えない。起動時の復旧（[storage.md](storage.md) §9 の手順 6）が `finalizing` のまま残った会議を `stop_requested` に戻す `barrierFailed` は、評価の結果ではなく前のプロセスの状態を戻す事象なので、照合の対象にしない（前のプロセスの試行の結果は届かない）
- `transcriptionStarted` は、最初の文字起こし・再文字起こし・失敗区間の再試行で共通に使う。**元の版**（開始を決めた時点で表示していた版。`meetings.current_version`。版がなければ `nil`）を持ち、`reduce` に渡した現在の版と一致するときだけ受け付ける。遅れて届いた重複の開始は、その開始が作った版（または別の開始が作った版）で現在の版が進んでいるので拒否される。失敗区間の再試行は実行番号を変えない（[transcription.md](transcription.md) §7）ので、実行番号では区別しない
- `transcriptionCompleted` は、試行ごとに一意な識別として `merge_transcript` の**実行世代**（`processing` に入るたびに発行する UUID。失敗区間の再試行でも新しく発行する。[transcription.md](transcription.md) §5.3）で対応付ける。`reduce` に渡すのは、版の保存の取引（[transcription.md](transcription.md) §6.3 の手順 5）の中で、通知の実行世代が行の実行世代と一致し、`merge_transcript` を `succeeded` にできたときだけである。遅れて届いた古い試行・重複の完了は、この照合で取引ごと捨てられ、事象として届かない。照合を通らない経路で `transcriptionCompleted` を届けない（NS-T-04）
- 「状態を保存」は、SQLite と `meeting.json` の両方への保存を指す。順序と失敗時の扱いは [storage.md](storage.md) §5 にある。
- P2 の状態（`summarizing`・`completed`）は、この列挙型にまだない。永続データに未知の状態があれば、検証の失敗として「読めない会議」にする（クラッシュも削除もしない。TST-RCV-04）。

### 5.2 コード

<!-- file: Packages/MinutesKit/Sources/MinutesDomain/MeetingStateMachine.swift -->

```swift
/// 会議の状態（FR-FIN-03）。rawValue は永続データの表記
public enum MeetingStatus: String, Sendable, CaseIterable, Codable {
    case recording
    case stopRequested = "stop_requested"
    case finalizing
    case finalized
    case transcribing
    case transcribed

    /// 未知の状態（P2 の summarizing など）と文字列でない値は、DecodingError ではなく PersistedDataError にする（TST-RCV-04）
    public init(from decoder: any Decoder) throws {
        self = try PersistedField.status.decodeValue(from: decoder)
    }
}

/// 停止理由（FR-INT-05）。rawValue は永続データの表記
public enum StopReason: String, Sendable, CaseIterable, Codable {
    /// 利用者の停止操作
    case manual
    /// 中断したまま終了した会議を、起動時の復旧が止めた（storage.md §9）
    case interruptionUnresumed = "interruption_unresumed"
    /// 使える入力がない
    case noInput = "no_input"
    /// 保持の上限に達した。原因はすべて容量の不足
    case diskFull = "disk_full"
    /// 保持の上限に達した。原因がすべて容量の不足とは判定できない
    case writeFailed = "write_failed"
    /// 録音中に終了した会議を、起動時の復旧が止めた（storage.md §9）
    case terminated

    /// 未知の理由と文字列でない値の扱いは MeetingStatus と同じ
    public init(from decoder: any Decoder) throws {
        self = try PersistedField.stopReason.decodeValue(from: decoder)
    }
}

/// 確定方式（FR-FIN-02）。rawValue は永続データの表記
public enum FinalizationMode: String, Sendable, CaseIterable, Codable {
    /// Finalization Barrier を通過した確定
    case barrier
    /// 欠落を承知した例外確定
    case acknowledgedLoss = "acknowledged_loss"

    /// 未知の方式と文字列でない値の扱いは MeetingStatus と同じ
    public init(from decoder: any Decoder) throws {
        self = try PersistedField.finalizationMode.decodeValue(from: decoder)
    }
}

public enum MeetingEvent: Equatable, Sendable {
    /// 停止操作・入力喪失・容量枯渇・起動時の復旧（理由で区別する）
    case stopRequested(StopReason)
    /// 末尾の Chunk の保存が終わった／確定待ちからの再試行
    case finalizationStarted
    case barrierPassed
    case barrierFailed
    case lossAcknowledged
    /// 最初の文字起こし・再文字起こし・失敗区間の再試行。basedOn は開始を決めた時点の版（なければ nil）
    case transcriptionStarted(basedOn: Int?)
    case transcriptionPartiallyFailed
    case transcriptionCompleted
}

/// サービスが実行する副作用の指示。reduce 自身は何も実行しない（BD-ARC-01）
public enum MeetingEffect: Equatable, Sendable {
    case persistStatus(MeetingStatus)
    case recordStopReason(StopReason)
    case cancelInterruptionNotice
    case deactivateAudioSession
    case evaluateBarrier
    case recordFinalization(FinalizationMode)
    case evaluateTranscriptionStart
    case reviewProtection
}

public struct MeetingTransition: Equatable, Sendable {
    public let next: MeetingStatus
    public let effects: [MeetingEffect]
}

public enum MeetingStateMachine {
    /// 許されない遷移は nil を返す。currentVersion は meetings.current_version（版がなければ nil）
    public static func reduce(
        _ state: MeetingStatus, _ event: MeetingEvent, currentVersion: Int?,
    ) -> MeetingTransition? {
        switch (state, event) {
        case let (.recording, .stopRequested(reason)):
            let record: [MeetingEffect] = [.recordStopReason(reason), .persistStatus(.stopRequested)]
            return MeetingTransition(
                next: .stopRequested,
                effects: record + [.cancelInterruptionNotice, .deactivateAudioSession],
            )
        case (.stopRequested, .finalizationStarted):
            return MeetingTransition(next: .finalizing, effects: [.persistStatus(.finalizing), .evaluateBarrier])
        case (.finalizing, .barrierPassed):
            return finalized(.barrier)
        case (.finalizing, .barrierFailed):
            return MeetingTransition(next: .stopRequested, effects: [.persistStatus(.stopRequested)])
        case (.stopRequested, .lossAcknowledged):
            return finalized(.acknowledgedLoss)
        case let (.finalized, .transcriptionStarted(basedOn)), let (.transcribed, .transcriptionStarted(basedOn)):
            // 遅れて届いた重複の開始は、元の版が現在の版と合わないので拒否する（§5.3）
            guard basedOn == currentVersion else { return nil }
            return MeetingTransition(next: .transcribing, effects: [.persistStatus(.transcribing)])
        case (.transcribing, .transcriptionPartiallyFailed):
            return MeetingTransition(next: .transcribing, effects: [])
        case (.transcribing, .transcriptionCompleted):
            return MeetingTransition(next: .transcribed, effects: [.persistStatus(.transcribed), .reviewProtection])
        default:
            return nil
        }
    }

    private static func finalized(_ mode: FinalizationMode) -> MeetingTransition {
        let record: [MeetingEffect] = [.recordFinalization(mode), .persistStatus(.finalized)]
        return MeetingTransition(next: .finalized, effects: record + [.evaluateTranscriptionStart, .reviewProtection])
    }
}
```

- `StopReason`（6 種）と `FinalizationMode`（`barrier`・`acknowledged_loss`）は、`MeetingStatus` と同じ形の列挙型で、rawValue が永続データの表記になる。未知の値は、`meeting.json` では復号の時点で、DB では読むときの変換で `PersistedDataError.invalidValue`（項目は `status`・`stop_reason`・`finalization_mode`）にする（[storage.md](storage.md) §3.3）。
- `LogSymbolSource`（§9.1）への準拠は、ログの型を作る §13.1 の 11 で、ログの欄に出す `MeetingStatus`（`meeting_status_changed` の `state`）と `StopReason`（`recording_stopped` の `reason`）に足す。それまでは宣言に含めない（`LogSymbolSource` がまだないため。§3.2 と同じ）。`FinalizationMode` は欄に出さないので準拠させない。
- `MeetingTransition` に公開の初期化を足さない。`MinutesDomain` の外では `reduce` の戻り値としてしか遷移を得られず、`reduce` が返した遷移だけを保存する決まり（§5.3）を型で支える。

### 5.3 サービスの決まり

- サービスは、**`reduce` が返した遷移だけを保存する**。`nil` が返った事象は捨てて、ログに `meeting_status_changed` を出さない。状態を直接書き換える入口（`setStatus` のような関数）を保存の側に作らない。
- 同じ事象が 2 回届いても、2 回目は表にない組み合わせになって拒否される（例: `finalized` に `barrierPassed`）。冪等性を状態遷移で担保する。`transcribed` から `transcribing` へ戻る `transcriptionStarted` だけは、2 回目も表にある組み合わせになりうるので、元の版の照合（§5.1）で拒否する。
- 録音セッションの状態遷移（プロセス内だけ）は [recording.md](recording.md) §5、ジョブの状態遷移は [transcription.md](transcription.md) §5 にある。どちらも同じ形（状態 + 事象 → 次の状態 + 副作用の指示）で書く。

---

## 6. 依存の注入点

満たす要件: TST-GEN-01・02・04・07、NFR-MNT-02

### 6.1 一覧

基本設計 §7 の仮の名称を確定する。protocol はすべて `MinutesDomain` に置き、本番の実装とテストの差し替えは別のターゲットに置く。

| 注入するもの | protocol | 本番の実装（置き場所） | テストの差し替え | 定義 |
| --- | --- | --- | --- | --- |
| 壁時計 | `WallClock` | `SystemWallClock`（System） | `ManualClock` | §6.2 |
| 単調時計 | `MonotonicClock` | `SystemMonotonicClock`（System） | `ManualClock` | §6.2 |
| ID の生成 | `IDGenerator` | `SystemIDGenerator`（System） | `SequentialIDGenerator` | §6.2 |
| 乱数 | `RandomSource` | `SystemRandomSource`（System） | `FixedRandomSource` | §6.2 |
| ルートディレクトリ | —（`StorageRoot` の初期化に URL を渡す） | Application Support の下 | `TemporaryDirectory` | [storage.md](storage.md) §2 |
| 音声入力 | `AudioInput` | `EngineAudioInput`（Audio） | `ScriptedAudioInput` | [recording.md](recording.md) §3 |
| オーディオセッション | `AudioSessionControlling` | `SystemAudioSession`（アプリ） | `FakeAudioSession` | [recording.md](recording.md) §3 |
| 取り出しの合図 | `DrainSignal` | `TimerDrainSignal`（System） | 合図を使わず `drainOnce()` を直接呼ぶ | §7.2 |
| 待ち合わせ（時間切れ・再試行の間隔） | `Scheduler` | `SystemScheduler`（System） | `ManualScheduler` | §6.2 |
| 音声認識エンジン | `SpeechEngine` | `AnalyzerSpeechEngine`（Transcription） | `ScriptedSpeechEngine` | [transcription.md](transcription.md) §3 |
| 空き容量 | `FreeSpaceProviding` | `VolumeFreeSpace`（Storage） | `FixedFreeSpace` | [storage.md](storage.md) §7 |
| ファイル書き込みの失敗 | `FileSystem` | `PosixFileSystem`（Storage） | `FaultInjectingFileSystem`（本番の実装を包み、指定した段で失敗させる） | [storage.md](storage.md) §4 |
| 温度・低電力・保護データ | `DeviceConditionsProviding` | `SystemDeviceConditions`（アプリ） | `FakeDeviceConditions` | §6.2 |
| バックグラウンド実行 | `BackgroundExecution` | `ContinuedProcessingExecution`（アプリ） | `FakeBackgroundExecution` | [transcription.md](transcription.md) §9 |
| 録音の状態表示 | `RecordingStatusPresenting` | `LiveActivityPresenter`（アプリ） | `StatusPresenterSpy` | [ui.md](ui.md) §8 |
| 中断の通知 | `InterruptionNoticeScheduling` | `LocalNoticeScheduler`（アプリ） | `NoticeSchedulerSpy` | [recording.md](recording.md) §7 |
| ログの出力先 | `LogSink` | `AppLogger`（System） | `RecordingLogSink` | §9 |
| 設定値 | `SettingsStoring` | `SettingsStore`（System） | `InMemorySettings` | [ui.md](ui.md) §4.6 |
| Apple Intelligence の可否 | `SummaryModelAvailabilityProviding` | `SystemSummaryModelAvailability`（アプリ） | `FixedSummaryModelAvailability` | [ui.md](ui.md) §4.6 |
| LLM（P2） | —（P2 の基本設計で決める） | — | — | — |

### 6.2 時計・ID・乱数・端末の状態

```swift
import Foundation

/// 壁時計。表示用の日時と記録にだけ使う（Chunk の位置には使わない。INV-08）
public protocol WallClock: Sendable {
    func now() -> Date
}

/// 単調時計の時刻。起点はプロセスに 1 つで、同じプロセスの中ならどの時計の値とも比べられる。プロセスをまたいでは比べられない
public struct MonotonicInstant: Comparable, Sendable {
    public let nanoseconds: Int64

    public init(nanoseconds: Int64) {
        self.nanoseconds = nanoseconds
    }

    public static func < (lhs: MonotonicInstant, rhs: MonotonicInstant) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }

    public func milliseconds(since earlier: MonotonicInstant) -> Int64 {
        (nanoseconds - earlier.nanoseconds) / 1_000_000
    }
}

/// 単調時計。空白区間の長さと計測値にだけ使う
public protocol MonotonicClock: Sendable {
    func now() -> MonotonicInstant
}

public protocol IDGenerator: Sendable {
    func makeUUID() -> UUID
}

/// 再試行のゆらぎ用。0 以上 1 未満
public protocol RandomSource: Sendable {
    func nextUnit() -> Double
}

/// 待ち合わせ（注入点）。再試行の間隔と時間切れにだけ使う。時刻を数える用途には使わない（INV-08）
public protocol Scheduler: Sendable {
    /// duration だけ待つ。待っている間に Task が取り消されたら CancellationError を投げる
    func sleep(for duration: Duration) async throws
}

/// 温度・低電力・保護データの可否
public protocol DeviceConditionsProviding: Sendable {
    func current() async -> DeviceConditions
    /// 値が変わるたびに最新の値を流す
    func changes() -> AsyncStream<DeviceConditions>
}
```

`DeviceConditions` は、温度（`ThermalLevel`: `nominal`・`fair`・`serious`・`critical`。大小を比べられる）・低電力モード・保護データを読めるか、の 3 つを持つ値型である。

本番の実装（`MinutesSystem/SystemDependencies/SystemClocks.swift`）:

```swift
import Foundation
import MinutesDomain

/// 注入用の本番実装。時計・UUID・乱数を直接呼んでよいのは SystemDependencies/ の下だけ
/// （.swiftlint.yml の no_direct_clock・no_direct_uuid・no_direct_random の例外）
public struct SystemWallClock: WallClock {
    public init() {}

    public func now() -> Date {
        Date()
    }
}

/// スリープ中も進む時計を使う。割り込み中に端末がスリープしても空白区間の長さを測れる
/// 起点はプロセスに 1 つ（型のプロパティ）。別々に作った時計の値どうしも比べられる
public struct SystemMonotonicClock: MonotonicClock {
    private static let origin = ContinuousClock.now

    public init() {}

    public func now() -> MonotonicInstant {
        let elapsed = ContinuousClock.now - Self.origin
        let (seconds, attoseconds) = elapsed.components
        return MonotonicInstant(nanoseconds: seconds * 1_000_000_000 + attoseconds / 1_000_000_000)
    }
}
```

| 決めたこと | 理由 |
| --- | --- |
| 単調時計は `ContinuousClock`（スリープ中も進む）を使う。`SuspendingClock`・`ProcessInfo.systemUptime` は使わない | 割り込み中はアプリがサスペンドされ、端末がスリープしうる。スリープで止まる時計では、空白区間の長さが実際より短くなる |
| 単調時計の起点はプロセスに 1 つにする（`SystemMonotonicClock.origin` は型のプロパティ）。値を永続化しない | 時計をインスタンスごとの起点にすると、別々に作った時計（録音と保存など）の値を比べたときに差が狂う。起点がプロセスごとに違うので、再起動をまたぐと比べられない。強制終了で開いたままになった空白区間の長さは「不明」にする（[storage.md](storage.md) §9） |
| プライバシーマニフェストから「システムの起動時間」（`35F9.1`）の申告を外す | Apple の一覧で対象になっているのは `systemUptime` と `mach_absolute_time()` で、どちらも呼ばない（[dev-environment.md](dev-environment.md) §14.1 を同じ作業で直した）。`no_direct_clock` がこの 2 つを `SystemDependencies/` の外で禁止している |
| 待ち合わせは `Scheduler.sleep(for:)` の 1 つだけ。本番の実装（`SystemScheduler`）は `Task.sleep` を呼ぶ（`no_direct_sleep_timer` の例外の場所に置く） | 最初のバッファの時間切れ（[recording.md](recording.md) §3.4）と、ジョブの再試行の間隔・時間切れ（[transcription.md](transcription.md)）に使う。待った時間を時刻として数えない（INV-08） |
| ID は `makeUUID()` の 1 つだけ | 会議 ID・書き出し ID・ジョブの実行世代のどれも UUID で足りる。用途ごとの型（`MeetingID` など）へは呼び出し側で包む |

### 6.3 テスト用の差し替え（`MinutesTestSupport`）

```swift
import Foundation
import MinutesDomain
import Synchronization

/// 手動で進める時計（TST-GEN-01）。実時間を待たない
public final class ManualClock: WallClock, MonotonicClock, Sendable {
    private struct State {
        var wall: Date
        var monotonicNs: Int64
    }

    private let state: Mutex<State>

    public init(wall: Date = Date(timeIntervalSince1970: 1_800_000_000), monotonicNs: Int64 = 0) {
        state = Mutex(State(wall: wall, monotonicNs: monotonicNs))
    }

    public func now() -> Date {
        state.withLock { $0.wall }
    }

    public func now() -> MonotonicInstant {
        state.withLock { MonotonicInstant(nanoseconds: $0.monotonicNs) }
    }

    /// 両方の時計を同じだけ進める
    public func advance(milliseconds: Int64) {
        state.withLock {
            $0.monotonicNs += milliseconds * 1_000_000
            $0.wall = $0.wall.addingTimeInterval(Double(milliseconds) / 1000)
        }
    }

    /// 壁時計だけを動かす（時刻の変更の再現。TST-AUD-06）
    public func shiftWallClock(seconds: TimeInterval) {
        state.withLock { $0.wall = $0.wall.addingTimeInterval(seconds) }
    }
}
```

| 差し替え | 振る舞い |
| --- | --- |
| `ManualClock` | 壁時計と単調時計の両方に準拠する。`advance` で同時に進め、`shiftWallClock` で壁時計だけを動かす（時刻の変更の再現） |
| `SequentialIDGenerator` | `00000000-0000-4000-8000-000000000001` から 1 ずつ増える UUID を返す |
| `FixedRandomSource` | 決めた値を返す（ゆらぎの上限・下限を検証できる） |
| `ManualScheduler` | `advance(by:)` で進めた分だけ、待っている処理が期限の早い順に起きる。取り消された待ちは `CancellationError` になる。実時間を待たない |
| `RecordingLogSink` | 受け取ったイベントをメモリに貯める（TST-SEC-07） |
| `TemporaryDirectory` | テストごとに一意のディレクトリを作る。後始末は `remove()` |

差し替えは `Mutex`（Synchronization。iOS 18 以降）で状態を守り、`Sendable` にする。テストが並列に走っても、差し替えを共有しない限り干渉しない（TST-GEN-02）。

---

## 7. 並行性と実行コンテキスト

満たす要件: NFR-MNT-01、NFR-PRF-01、NFR-PWR-02、TST-GEN-05、INV-01・08 ／ 制約: CON-04

### 7.1 実行コンテキストと型

| 実行コンテキスト | 型 | 分離の方法 |
| --- | --- | --- |
| 音声コールバック | `CaptureRingBuffer` の書き込み側（[recording.md](recording.md) §4） | actor に入らない。原子操作だけ（`Synchronization.Atomic`） |
| 録音パイプライン | `RecordingPipeline`（Audio） | actor。専用の直列キューを実行器にする（§7.2） |
| 保存 | `MeetingStore`（Storage） | actor。SQLite の書き込みの接続を 1 本だけ持つ |
| 手順 | `RecordingService`・`FinalizationService`・`RecoveryService`・`DeletionService`・`TranscriptionService`・`ExportService`（Application） | actor |
| 音声認識 | `AnalyzerSpeechEngine`（Transcription） | actor |
| 画面 | Store・View（アプリ） | MainActor（アプリターゲットの既定の分離） |

規則:

- actor の間を渡すのは `Sendable` の値型だけにする。`AVAudioPCMBuffer`・`AVAudioFile`・`OpaquePointer`（SQLite の接続）は、それを持つ actor の外へ出さない。
- **録音の経路（コールバック → パイプライン → 保存）は、文字起こしの型を参照しない**（INV-01、BD-ARC-08）。`MinutesAudio` は `MinutesTranscription` に依存できないので、ビルドで担保される。
- actor の中の `await` の前後で状態が変わりうる（再入）。`await` の後は、世代番号（§3.2）か状態を読み直してから続ける。「確かめてから実行する」を `await` をまたいで書かない。
- アプリターゲットは既定の分離が MainActor である。アプリターゲットに置くアダプタ（`Platform/`）は、MainActor で動く必要のないものに `nonisolated` を明示する。
- `Task.detached` と `DispatchQueue.main.async` は使わない。前者は分離を見失い、後者は Swift 6 の検査の外になる。

### 7.2 録音パイプラインを起こす合図

基本設計 §4 の申し送り（合図の方式）を、**周期的な合図（初期値 100 ms）を非同期の列として受け取る**方式に決める。

| 方式 | 判定 | 理由 |
| --- | --- | --- |
| 周期的な合図（タイマー）を列で受け取る | **採用** | コールバックは合図を出さないので、コールバックの中の処理が「コピーとカウンタの更新」だけで済む（NFR-PRF-01）。合図が遅れても、失うのはリングバッファの容量を超えた分だけで、時刻は狂わない |
| コールバックからパイプラインを起こす（セマフォ・`AsyncStream` の `yield`） | 不採用 | コールバックの中でロックやメモリ確保が起きうる |
| 取り出しをタイマーの発火時刻で数える | 不採用 | INV-08 に反する |

```swift
/// 録音パイプラインを起こす合図（注入点）。合図は時計ではない。時刻はサンプル数で数える（INV-08）
public protocol DrainSignal: Sendable {
    /// 合図のたびに要素を 1 つ流す。遅れた合図はまとめてよい（取りこぼしても時刻は狂わない）
    func ticks() -> AsyncStream<Void>
}
```

本番の実装（`MinutesSystem/SystemDependencies/TimerDrainSignal.swift`）:

```swift
import Dispatch
import MinutesDomain

/// 周期的な合図の本番実装。タイマーを直接使ってよいのは SystemDependencies/ の下だけ
/// （.swiftlint.yml の no_direct_sleep_timer の例外）
public struct TimerDrainSignal: DrainSignal {
    private let intervalMs: Int

    public init(intervalMs: Int = 100) {
        self.intervalMs = intervalMs
    }

    public func ticks() -> AsyncStream<Void> {
        // 溜まった合図は 1 つにまとめる（取り出しは 1 回で全部を処理する）
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
            timer.setEventHandler { continuation.yield() }
            continuation.onTermination = { _ in timer.cancel() }
            timer.resume()
        }
    }
}
```

パイプラインの側（骨組み。中身は [recording.md](recording.md) §4）:

```swift
import Dispatch
import MinutesDomain

/// 録音パイプラインの実行コンテキスト。専用の直列キューを actor の実行器にする（基本設計 §4）
public actor RecordingPipelineSkeleton {
    private let queue = DispatchSerialQueue(label: "MinutesMobile.recording-pipeline", qos: .userInitiated)
    private var drainTask: Task<Void, Never>?
    public private(set) var drainCount = 0

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public init() {}

    /// 解放されたら取り出しを止める（弱参照の self が消えても、合図の列を待ち続けて列を握ったままにしない）
    deinit {
        drainTask?.cancel()
    }

    /// 合図のたびに取り出す。テストは合図を使わず drainOnce() を直接呼ぶ
    public func startDraining(with signal: some DrainSignal) {
        drainTask?.cancel()
        let ticks = signal.ticks()
        drainTask = Task { [weak self] in
            for await _ in ticks {
                await self?.drainOnce()
            }
        }
    }

    public func stopDraining() {
        drainTask?.cancel()
        drainTask = nil
    }

    /// リングバッファにあるだけ取り出して変換・組み立てへ渡す（中身は recording.md §4）
    public func drainOnce() {
        drainCount += 1
    }
}
```

- **停止・割り込み・再構築での排出は、合図を待たない。** 手順の側が `drainOnce()` を直接呼び、リングバッファが空になるまで繰り返す（[recording.md](recording.md) §5）。合図はふだんの取り出しにだけ使う。
- テストは合図を差し替えない。`drainOnce()` を 1 回ずつ直接呼ぶので、実時間を待たず、取り出しの回数と順序を決められる（TST-GEN-01）。
- 専用の直列キューを実行器にするのは、取り出し・変換・追記を、ほかの actor の処理に割り込まれない 1 本のスレッドの流れにするためである。優先度は `userInitiated` とし、UI より下・背景の処理より上にする。

---

## 8. エラーの分類と問題への写像

満たす要件: SEC-LOG-04、SEC-INP-03、NFR-UX-04 ／ 決定: BD-UI-09

### 8.1 分類

エラーの値が持ってよいのは、会議 ID・連番・件数・分類名・OS の結果コードだけである。**本文・タイトル・日時・絶対パス・OS のエラーの説明文は持たない**（型に `String` と `URL` の欄を作らない）。

| 領域 | 型 | 内容 | 定義 |
| --- | --- | --- | --- |
| 録音の開始 | `RecordingStartFailure` | 録音中・権限なし・会議の作成の失敗・セッションの有効化の失敗・入力の開始の失敗・最初のバッファの時間切れ | 下のコード |
| 録音中 | `RecordingIssue` | 再開できない・再構築の失敗・入力の喪失・取りこぼし・通知の予約の失敗。**録音を止める理由にしない**（`inputLost` だけは物理的に続けられない） | 下のコード |
| 保存 | `StorageFailure` | 種類（`StorageFailureKind` 11 種）・段（`StorageStage` 16 種）・OS の結果コード | 下のコード |
| 確定 | `FinalizationBlocker` | 欠番・ファイル欠損・不正なヘッダ・隔離・ハッシュ不一致・メモリ上の未保存・失われた未保存・確定中（登録も未保存の記録もない）・長さが不明な欠落・長さが分からない中断（UD-11） | [storage.md](storage.md) §6 |
| 文字起こし | `TranscriptionFailureClass` | 基本設計 transcription.md §4.2 の 7 分類 | [transcription.md](transcription.md) §5 |
| 書き出し | `ExportFailure` | 録音中・削除中・容量不足・上限超過・長さが不明な欠落・位置が不明な Chunk・範囲の不整合・版の破損・中止・保存の失敗 | [export.md](export.md) §3 |
| 永続データ | `PersistedDataError` | 形式の版・不正な値・欠けた項目・壊れた形式 | §3.2 |

```swift
/// 保存の失敗の分類。パスと本文は持たない（§8）
public struct StorageFailure: Error, Equatable, Sendable {
    public let kind: StorageFailureKind
    public let stage: StorageStage
    /// errno または SQLite の結果コード。なければ 0
    public let osCode: Int32

    public init(kind: StorageFailureKind, stage: StorageStage, osCode: Int32 = 0) {
        self.kind = kind
        self.stage = stage
        self.osCode = osCode
    }
}

public enum StorageFailureKind: String, Sendable, CaseIterable, Codable, LogSymbolSource {
    case diskFull = "disk_full"
    case permissionDenied = "permission_denied"
    case protectedDataUnavailable = "protected_data_unavailable"
    case alreadyExists = "already_exists"
    case notFound = "not_found"
    case ioError = "io_error"
    case databaseBusy = "database_busy"
    case databaseCorrupt = "database_corrupt"
    case constraintViolation = "constraint_violation"
    case verificationMismatch = "verification_mismatch"
    case invalidPath = "invalid_path"
}

/// 録音を開始できなかった理由（recording.md §3）
public enum RecordingStartFailure: Error, Equatable, Sendable {
    case alreadyRecording
    case microphoneDenied
    case meetingCreationFailed(StorageFailure)
    case sessionActivationFailed(osCode: Int32)
    case inputStartFailed(osCode: Int32)
    case firstBufferTimedOut
}

/// 録音中に起きた問題。録音は止めずに記録と表示へ回す（Recording-First）
public enum RecordingIssue: Equatable, Sendable {
    case interruptedNotResumed(GapReason)
    case rebuildFailed(GapReason)
    case inputLost
    case samplesDropped(frames: Int64)
    case noticeSchedulingFailed
    /// 入力の閉鎖の手続きで、マイクを閉じたことを上限までに確かめられない（recording.md §5.4）
    case microphoneCloseUnconfirmed
}
```

- OS のエラー（`NSError`・`errno`・SQLite の結果コード）は、境界のアダプタで上の型に写す。**`localizedDescription` と `userInfo` は捨てる**（ファイルのパスや発話が入りうる）。残すのはコードの数値だけにする。
- `errno` から `StorageFailureKind` への写像は [storage.md](storage.md) §4 にある（`ENOSPC`・`EDQUOT` → `disk_full`、`EACCES`・`EPERM` → `permission_denied` など）。
- Swift 6 の型付きの `throws`（`throws(StorageFailure)`）を使い、どの関数がどの分類を返すかを型で示す。`any Error` を上の層へ漏らさない。
- **`StorageStage` の 16 種の名前は、まだ列挙していない**（2026-12-06 の再確認で判明。各文書で使っている名前は `createDirectory`・`createFile`・`migrate`・`readBack`・`register`・`rename`・`writeMeetingJSON`・`query`・`append` など一部だけ）。`StorageFailure` を実装する §13.1 の 12 の前に、本書と [storage.md](storage.md) で確定する。

### 8.2 問題の種類への写像

利用者に見せるときは、エラーを**問題の種類**（`ProblemKind`）に写し、種類ごとに 1 つだけ定義した 3 点の文言（[ui.md](ui.md) §6）で表示する。画面ごとに文言を組み立てない（BD-UI-09）。

| エラー・状態 | 問題の種類 | 録音の安否（ui.md で文言にする） |
| --- | --- | --- |
| `RecordingStartFailure.microphoneDenied` | `microphone_denied` | 録音は始まっていない |
| `RecordingStartFailure.alreadyRecording` | `already_recording` | 進行中の録音は続いている |
| `RecordingStartFailure` のその他 | `recording_start_failed` | 録音は始まっていない |
| `RecordingIssue.interruptedNotResumed`・`rebuildFailed` | `recording_interrupted` | 中断の前までは保存済み。今は録音できていない |
| `RecordingIssue.inputLost` | `input_lost` | 停止した。保存済みの分は無事 |
| `RecordingIssue.samplesDropped` | `audio_dropped` | 一部（長さを示す）を取りこぼした。録音は続いている |
| `RecordingIssue.noticeSchedulingFailed` | `notifications_denied` | 録音に影響はない |
| `RecordingIssue.microphoneCloseUnconfirmed` | `microphone_close_unconfirmed` | 保存済みの分は無事。マイクを閉じたことを確かめられていない（確かめ続ける） |
| 空き容量の段階 1 | `storage_low` | 録音は続いている |
| 空き容量の段階 2 | `storage_critical` | 保存済みの分は無事。あと約 N 分で新しい音声を保存できなくなる（中断中にも出るので、「録音は続いている」と言わない） |
| 空き容量の段階 3（`StorageFailure` で Chunk をメモリに保持） | `chunk_unsaved` | 録音は続いている。保持中の分は終了すると失われる |
| 物理的な限界（`disk_full`・`write_failed` で停止） | `storage_exhausted` | 停止した。保持中の分は終了すると失われる |
| `FinalizationBlocker` が `sealingInProgress` を含まず、`unresolvedInterruptions` 以外を 1 つでも含む | `finalization_blocked` | 欠けている範囲を示す |
| `FinalizationBlocker` が `sealingInProgress` と、`sealingInProgress`・`unresolvedInterruptions` 以外の理由（`missingFiles` など）を 1 つでも含む | `finalization_blocked_saving_in_progress` | 欠けている範囲を示すが、確定を勧めない（保存の途中の録音がある間は確定の操作を出さない。[ui.md](ui.md) §4.5）。保存が終わってから確認し直す |
| `FinalizationBlocker` が `sealingInProgress` だけ、または `sealingInProgress` と `unresolvedInterruptions` だけ | `finalization_saving_in_progress` | 「欠けている」「保存時と一致しない」と言わず、承認を求めない。保存の途中の録音があり、保存が終わってから確認し直す。保存の途中の分を無事とも言わない |
| `FinalizationBlocker` が `unresolvedInterruptions` だけ | `finalization_interruption_unresolved` | 「欠けている」「保存時と一致しない」と言わない（Barrier はほかの理由を見つけていない）。長さが分からない中断があり、確定するとその後の時刻が正確でなくなる |
| `PersistedDataError`（会議の読み込み） | `unreadable_meeting` | 録音のファイルは残っている |
| 復旧で `recording` の会議を検出 | `recovered_after_termination` | 保存済みの分は無事。直近の未保存分は失われた可能性がある |
| 書きかけを隔離 | `part_files_quarantined` | 隔離した分は文字起こしに使えない |
| DB を退避して作り直し、照合でハッシュの合わない Chunk・ハッシュの記録を読めない Chunk・作り直した会議で隔離した書きかけが 3 つとも 0 件 | `database_rebuilt` | ファイルから作り直した。傷んだ Chunk・隔離した書きかけは見つからなかった（欠けている Chunk・ファイルは数えていないので、「録音は無事」と言わない。欠けている範囲は確定待ちの表示で示す） |
| DB を退避して作り直し、照合でハッシュの合わない Chunk・ハッシュの記録を読めない Chunk・作り直した会議で隔離した書きかけのどれかが 1 件以上（件数は復旧の結果の 3 つの数の和。[storage.md](storage.md) §9） | `database_rebuilt_damaged` | 「録音は無事」と言わない。傷んだ Chunk・復元できなかった書きかけ（件数を示す）が見つかった。残りは無事 |
| エンジンの可否が `available` 以外 | `engine_unavailable` | 文字起こしを使えないことは、録音に影響しない（欠落を承知して確定した会議もあるので、「録音は無事」と言わない） |
| 文字起こしの延期（高温・低電力・録音中） | `transcription_deferred` | 文字起こしを見合わせても、録音は変わらない（欠落を承知して確定した会議もあるので、「録音は無事」と言わない） |
| `transcribe_chunk` が `failed` | `transcription_segment_failed` | 文字起こしの失敗は、録音を変えない（欠落を承知して確定した会議もあるので、「録音は無事」と言わない）。その区間は再試行できる |
| `merge_transcript` が `failed` | `merge_failed` | 文字起こしの結果をまとめる失敗は、録音を変えない（欠落を承知して確定した会議もあるので、「録音は無事」と言わない）。以前の版を表示している |
| 版のファイルの照合の失敗・`ExportFailure.transcriptVersionRejected` | `transcript_version_rejected` | 版のファイルが使えないことは、録音を変えない（欠落を承知して確定した会議もあるので、「録音は無事」と言わない）。再文字起こしで作り直せる |
| `ExportFailure.insufficientSpace` | `export_insufficient_space` | 書き出しを始めていないので、アプリの中の録音は変わっていない（欠落のある会議でも起きるので、「録音は無事」と言わない） |
| 書き出し前のハッシュ不一致 | `export_integrity_warning` | 録音の一部が保存時と異なる |
| 書き出し前のハッシュの記録がない・読めない Chunk（[export.md](export.md) §3.1 の手順 6） | `export_unverified_audio` | 「録音は無事」と言わない。保存時と一致するかを確かめられない録音がある。含めない（既定。欠落として記録する）・含める（印を付けて入れる）・やめるを選ぶ。ハッシュの不一致（`export_integrity_warning`）とは別の問題として、件数と選択を分けて示す |
| 録音一式の書き込みで、検証の後に中身が変わった Chunk（[export.md](export.md) §3.1 の手順 9） | `export_changed_during_export` | 「録音は無事」と言わない。検証の後・書き込みまでに録音の一部が変わった。書き出したファイルには書き出すときに読んだ内容（2 回目の読みのバイト列。[export.md](export.md) §3.1 の手順 8）が入り、目録に印を付けた。共有するかを選べる |
| `ExportFailure` の録音中・削除中・上限超過・範囲の不整合 | `export_unavailable` | 書き出しは、アプリの中の録音を変えていない（上限超過・範囲の不整合は一時ファイルの作成（[export.md](export.md) §3.1 の手順 8）の途中でも起きるので、「書き出しを始めていない」と言わない。欠落のある会議でも起きるので、「録音は無事」と言わない） |
| `ExportFailure.unknownLengthLoss` | `export_audio_missing` | 「録音は無事」と言わない。長さの分からない欠落があり、連結した録音にできない。その部分の音声は失われている可能性がある。録音一式なら書き出せる |
| `ExportFailure.unknownChunkPosition` | `export_audio_position_unknown`（`alsoUnknownLengthLoss` が真なら `export_audio_missing` も並べて出す） | 「録音は無事」と言わない。会議の中の位置が分からない録音があり、連結した録音にできない。その録音のファイルが残っているとは言わない（ファイルが失われた位置の分からない録音もある。[storage.md](storage.md) §3.3 の `audio_chunks`）。録音一式なら書き出せる（ファイルが残っていてヘッダの検証に通り、必要な選択（ハッシュの記録がない・読めないものは含める、合わないものは続ける）が済んだものは入る。ファイルが失われたもの・ヘッダが不正なもの・含めないと選んだものは目録の欠落に載る）。`alsoUnknownLengthLoss` が真（長さの分からない欠落も同時にある）なら、その部分の音声が失われている可能性があることも伝える（失われたとは言い切らない。`export_audio_missing` と同じ。[export.md](export.md) §3.1 の手順 6） |
| `ExportFailure.cancelled`・`storage` | `export_failed` | 録音の無事を言わない（欠落のある会議でも起きる）。書き出しの失敗・中止で、アプリの中の録音と文字起こしは書き出しの前から変わっていない |
| 削除の完了を確認できない | `deletion_incomplete` | 次の起動で続きを行う |

写像は、型ごとに網羅する関数（`ProblemMapping.kind(for:)`）で書く。`switch` に `default` を書かないので、エラーの分類を足すと、写像を足すまでビルドが通らない。

```swift
/// エラーから問題の種類への写像（§8.2 の表）。写像のないエラーを作れないよう、型ごとに網羅する
public enum ProblemMapping {
    public static func kind(for failure: RecordingStartFailure) -> ProblemKind {
        switch failure {
        case .alreadyRecording: .alreadyRecording
        case .microphoneDenied: .microphoneDenied
        case .meetingCreationFailed, .sessionActivationFailed: .recordingStartFailed
        case .inputStartFailed, .firstBufferTimedOut: .recordingStartFailed
        }
    }

    public static func kind(for issue: RecordingIssue) -> ProblemKind {
        switch issue {
        case .interruptedNotResumed, .rebuildFailed: .recordingInterrupted
        case .inputLost: .inputLost
        case .samplesDropped: .audioDropped
        case .noticeSchedulingFailed: .notificationsDenied
        case .microphoneCloseUnconfirmed: .microphoneCloseUnconfirmed
        }
    }
}
```

---

## 9. 型付きログ

満たす要件: SEC-LOG-01〜05、TST-SEC-07 ／ 決定: BD-ARC-06

### 9.1 型

ログの入口は `LogSink.record(_:)` の 1 つだけで、受け取るのは `LogEvent` だけである。**`LogEvent` には `String`・`URL`・`Date` を渡せる欄がない。** 欄の値は整数・真偽値・閉じた列挙型の名前の 3 種に限る。本文・タイトル・日時・絶対パスをログへ渡すコードは、型が合わずビルドできない。

```swift
/// ログに書ける名前の出どころ。閉じた列挙型だけが準拠する（BD-ARC-06）。
/// String・URL・Date を値に取る入口を作らないことで、D1〜D3 と絶対パスをログへ渡す経路を型で塞ぐ
public protocol LogSymbolSource: RawRepresentable, CaseIterable, Sendable where RawValue == String {}

public struct LogSymbol: Equatable, Sendable {
    public let text: String

    public init(_ source: some LogSymbolSource) {
        text = source.rawValue
    }
}

public enum LogValue: Equatable, Sendable {
    case integer(Int64)
    case flag(Bool)
    case symbol(LogSymbol)
}

public struct LogField: Equatable, Sendable {
    public let key: LogFieldKey
    public let value: LogValue

    public init(_ key: LogFieldKey, _ value: LogValue) {
        self.key = key
        self.value = value
    }
}

public struct LogEvent: Equatable, Sendable {
    public let category: LogCategory
    public let level: LogLevel
    public let name: LogEventName
    /// 会議 ID は出力時にハッシュで伏せる（§9.3）
    public let meeting: MeetingID?
    public let fields: [LogField]

    public init(
        _ name: LogEventName,
        category: LogCategory,
        level: LogLevel = .info,
        meeting: MeetingID? = nil,
        fields: [LogField] = [],
    ) {
        self.category = category
        self.level = level
        self.name = name
        self.meeting = meeting
        self.fields = fields
    }
}

/// ログの出力先（注入点）。本番は AppLogger、テストは RecordingLogSink
public protocol LogSink: Sendable {
    func record(_ event: LogEvent)
}
```

- `LogCategory` は `app`・`recording`・`storage`・`finalization`・`recovery`・`transcription`・`export`・`interface` の 8 つ。
- `LogFieldKey` は `sequence`・`count`・`samples`・`bytes`・`duration_ms`・`attempt`・`os_code`・`state`・`reason`・`kind`・`stage`・`route`・`sample_rate`・`channels`・`version`・`run`・`resumed` の 17 個。
- `LogSymbolSource` に準拠させてよいのは、`MinutesDomain` の閉じた列挙型だけである。準拠には `CaseIterable` が要るので、任意の文字列を包んだ型は準拠させにくい。新しい準拠を足す PR は、その列挙型の rawValue が D1〜D3 を含みえないことをレビューで確かめる（§12 の NS-A-01）。

### 9.2 イベントの一覧

| イベント名 | 区分 | 水準 | 会議 ID | 欄 |
| --- | --- | --- | --- | --- |
| `app_launched` | app | info | — | `count`（復旧した会議の数） |
| `storage_attributes_repaired` | storage | notice | — | `count`、`kind` |
| `database_quarantined` | storage | error | — | `reason`、`os_code` |
| `migration_applied` | storage | notice | — | `version` |
| `recording_start_requested` | recording | info | あり | — |
| `recording_started` | recording | info | あり | `route`、`sample_rate`、`channels`、`duration_ms`（開始までの時間） |
| `recording_start_failed` | recording | error | あり | `reason`、`os_code` |
| `recording_state_changed` | recording | info | あり | `state` |
| `recording_stopped` | recording | notice | あり | `reason` |
| `gap_opened` | recording | notice | あり | `reason` |
| `gap_closed` | recording | notice | あり | `reason`、`duration_ms`、`resumed` |
| `route_changed` | recording | info | あり | `route`、`sample_rate`、`channels`、`reason` |
| `ring_overrun` | recording | error | あり | `count`（落としたフレーム数） |
| `chunk_sealed` | storage | debug | あり | `sequence`、`samples`、`bytes` |
| `chunk_write_failed` | storage | error | あり | `sequence`、`reason`、`stage`、`os_code` |
| `chunk_conflict` | storage | error | あり | `sequence`、`kind` |
| `unsaved_chunk_held` | storage | error | あり | `sequence`、`count`（保持中の件数） |
| `unsaved_chunk_saved` | storage | notice | あり | `sequence`、`count` |
| `free_space_stage_changed` | storage | notice | — | `stage`、`count`（残りの分数） |
| `meeting_status_changed` | finalization | info | あり | `state` |
| `barrier_evaluated` | finalization | info | あり | `count`（不成立の理由の数）、`kind` |
| `loss_acknowledged` | finalization | notice | あり | `count`（欠落した Chunk の数） |
| `recovery_completed` | recovery | notice | — | `count`、`duration_ms` |
| `part_file_salvaged` | recovery | notice | あり | `sequence`、`samples` |
| `part_file_quarantined` | recovery | error | あり | `sequence`、`reason` |
| `protection_changed` | storage | info | あり | `state` |
| `meeting_deleted` | storage | notice | あり | `stage` |
| `transcription_deferred` | transcription | info | あり | `reason` |
| `transcription_run_started` | transcription | info | あり | `run`、`count`（ジョブの数） |
| `job_finished` | transcription | info | あり | `sequence`、`state`、`reason`、`attempt`、`duration_ms` |
| `job_reclaimed` | transcription | notice | あり | `sequence`、`state`、`attempt` |
| `stale_completion_dropped` | transcription | notice | あり | `sequence`、`kind` |
| `engine_stop_unconfirmed` | transcription | error | あり | `run`、`sequence`（停止を待つ上限を過ぎた。[transcription.md](transcription.md) §5.2・§8.3） |
| `engine_stop_confirmed` | transcription | notice | あり | `run`、`sequence`、`duration_ms`（中止の指示から停止の確認まで） |
| `transcript_merged` | transcription | info | あり | `version`、`run`、`count`（採用した件数） |
| `transcript_version_rejected` | transcription | error | あり | `version`、`reason` |
| `background_task_changed` | transcription | info | — | `state` |
| `export_started` | export | info | あり | `kind` |
| `export_finished` | export | info | あり | `kind`、`state`、`bytes` |
| `export_cleaned` | export | info | — | `count` |
| `problem_presented` | interface | info | — | `kind`（`ProblemKind`） |

- **イベントを足すときは、この表と `LogEventName` を同じ作業で直す**（NFR-MNT-04）。
- 欄 `bytes`・`samples`・`duration_ms` は大きさと長さで、内容ではない。**会議の長さ（D3）と録音の中の位置を直接表す値は欄にしない**（SEC-LOG-02）: 累積のサンプル数（録音の中の位置・会議の全体の長さ）は出さない。`recording_stopped`・`gap_opened` に `samples` を置かないのはこのためである（`recording_stopped` の `count` も、停止のイベントに会議の大きさを添えないために外した）。SEC-LOG-02 が認める件数・連番（`chunk_sealed` の `sequence` など）は出してよいが、連番や大きさの組から長さをおおよそ推定できることは許容する範囲として扱い、長さそのものは書かない。`samples` は 1 つの Chunk の中の数（`chunk_sealed`。上限 30 秒）、`duration_ms` は会議の長さでない区間の長さ（開始までの時間・空白区間など）に限る。会議の位置や長さを診断に使う欄を足すときは、先に定義と公開の範囲を決めて SEC-LOG-02 との関係を本節に書く。**開始日時・確定日時などの日付と時刻は欄にしない**（SEC-LOG-02）。
- ログは診断のためのもので、処理の記録（ジョブの状態・計測値）の代わりにしない。永続化が要る値は SQLite に置く（[storage.md](storage.md) §3）。

### 9.3 出力と privacy の指定

`os.Logger` を直接使うのは `AppLogger` だけである（`no_direct_logger` の例外）。

```swift
import MinutesDomain
import os

/// os.Logger を直接使ってよいのはこのファイルだけ（.swiftlint.yml の no_direct_logger の例外）
public struct AppLogger: LogSink {
    private static let subsystem = "MinutesMobile"

    public init() {}

    public func record(_ event: LogEvent) {
        let logger = Logger(subsystem: Self.subsystem, category: event.category.rawValue)
        let name = event.name.rawValue
        let fields = LogRenderer.render(event.fields)
        let meeting = event.meeting?.description ?? "-"
        // 名前・欄は閉じた列挙型と数値だけからできているので public。会議 ID はハッシュで伏せる
        logger.log(
            level: Self.osLevel(event.level),
            "\(name, privacy: .public) meeting=\(meeting, privacy: .private(mask: .hash)) \(fields, privacy: .public)",
        )
    }

    private static func osLevel(_ level: LogLevel) -> OSLogType {
        switch level {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .error: .error
        case .fault: .fault
        }
    }
}
```

| 値 | privacy | 理由 |
| --- | --- | --- |
| イベント名・区分 | `public` | コードに書いた固定の名前 |
| 欄（鍵=値の並び） | `public` | 閉じた列挙型の名前と数値だけ（`LogRenderer.render` が作る）。SEC-LOG-02 が public を認める範囲 |
| 会議 ID | `private(mask: .hash)` | D1〜D3 ではないが、会議ディレクトリの名前と結び付く。同じ会議のログを突き合わせられるよう、ハッシュで伏せる |

- 欄を文字列にするのは `LogRenderer.render` の 1 か所で、本番の出力もテストの検査も同じ関数を通す（確かめた出力: `sequence=3 reason=disk_full stage=append`）。
- subsystem は固定の文字列にする。Bundle Identifier は使わない（確定前でも変わらないようにするため。CON-09）。

---

## 10. アプリの組み立てと起動の引数

満たす要件: TST-GEN-04、TST-CI-08、SEC-PLT-04、NFR-MNT-02 ／ 決定: BD-DEV-04

### 10.1 組み立て

本番の実装を選んで各サービスに渡す処理は、アプリターゲットの `App/AppEnvironment.swift` の 1 か所に置く。ほかの場所で本番の実装（`SystemWallClock()` など）を作らない。

| 順 | 処理 |
| --- | --- |
| 1 | 起動の引数から構成を決める（§10.2。純粋関数） |
| 2 | 注入点の実装を作る（本番、または UI テスト用の差し替え） |
| 3 | `StorageRoot` を作り、属性を検証する（[storage.md](storage.md) §2） |
| 4 | 保護データを読めることを確かめてから、`MeetingStore`（SQLite）を開く（読めない間は開かず、読めるようになった通知を待つ）。退避して作り直すのは、種類が `database_corrupt` の場合と `PRAGMA quick_check` に通らない場合だけである。容量不足（`disk_full`）・権限（`permission_denied`）・一時的な失敗（`database_busy`・`io_error`）、保護データを読めない間の失敗では、退避も作り直しもしない（[storage.md](storage.md) §3.5） |
| 5 | サービスを作る |
| 6 | 起動時の復旧を実行する（[storage.md](storage.md) §9）。**完了するまで、録音の開始を受け付けない** |
| 7 | ルートの View に Store を渡す |

外部からの起動経路（URL スキーム・ユニバーサルリンク・共有拡張・`NSUserActivity`）は実装しない（SEC-PLT-04）。アプリのデリゲートは、キーボードの拡張の拒否（[ui.md](ui.md) §7）と継続処理タスクの登録（[transcription.md](transcription.md) §9）にだけ使う。

### 10.2 差し替え用の起動の引数（確定）

[dev-environment.md](dev-environment.md) §13 の 7 つの名前を、**変更せずに確定する**。

| 引数 | 値 | 不正な値の扱い |
| --- | --- | --- |
| `-uiTestMode` | `1` | `1` 以外は「指定なし」と同じ（下の引数をすべて無視する） |
| `-uiTestStorageRoot` | 一時ディレクトリの絶対パス | アプリの一時領域の下でなければ**起動を止める** |
| `-uiTestConsent` | `none`・`accepted` | 一覧にない値は起動を止める |
| `-uiTestMicrophone` | `granted`・`denied`・`undetermined` | 同上 |
| `-uiTestAudioInput` | `sine`・`silence`・`none` | 同上 |
| `-uiTestSpeechEngine` | `fake`・`unavailable`・`asset_missing` | 同上 |
| `-uiTestFreeSpace` | 0 以上の整数（バイト数） | 数値でなければ起動を止める |

- 引数から構成を決める処理は、`MinutesApplication` の純粋関数 `LaunchConfiguration.resolve(arguments:isDebugBuild:temporaryRoot:)` にする。戻り値は「本番の構成」「UI テストの構成（各差し替えの指定）」「不正（起動を止める）」の 3 通り。
- **`isDebugBuild` が偽なら、引数が何であっても本番の構成を返す。** 引数を読むコード（`ProcessInfo.processInfo.arguments` を渡す側）も `#if DEBUG` の中に置き、Release のビルドに含めない。
- 不正な値で起動を止めるのは、差し替えたつもりで本番の保存先に試験のデータを書くのを防ぐためである。
- `-uiTestStorageRoot` の検証は、パスを正規化（`..` とシンボリックリンクの解決）してから、一時領域の下にあることを確かめる。

---

## 11. テストコードの規約

満たす要件: TST-GEN-01・02・03・06・07、TST-CI-02・03

### 11.1 書き方

| 項目 | 規約 |
| --- | --- |
| 名前 | `@Test("TST-AUD-01 日本語で振る舞いを書く")` の形で、表示名の先頭に要件 ID を置く（TST-GEN-03）。対応する TST がない場合は FR・NFR・SEC・INV の ID を置く |
| まとまり | `@Suite("領域（要件 ID の群）")`。1 つの型・関数につき 1 つの Suite |
| 構成 | AAA（Arrange / Act / Assert）。1 つのテストで確かめる振る舞いは 1 つ |
| 状態遷移 | 表（状態 × 事象 → 次の状態と副作用の並び）を配列で持ち、`@Test(arguments:)` に全状態と全事象を渡して、**表にない組み合わせが拒否されること**まで確かめる（TST-GEN-06。下の例）。次の状態だけを比べない（同じ状態へ進む別の遷移の取り違えや、副作用の抜けを見つけられない） |
| 時刻・ID・乱数 | `MinutesTestSupport` の差し替えだけを使う。`Task.sleep`・`Date()`・`UUID()`・乱数は静的解析が禁止している（テストコードにも適用） |
| ファイル | テストごとに `TemporaryDirectory()` を作り、`defer { directory.remove() }` で消す（TST-GEN-02） |
| 並列 | Swift Testing は並列に走る。テストの間で状態を共有しない。`static var` を書き換えない |
| 音声 | 合成した信号だけを使う（TST-GEN-08。[recording.md](recording.md) §11） |
| 実行 | Mac 上の `swift test` と、シミュレータの両方（TST-CI-02、BD-DEV-04） |

例（会議の状態遷移のテストの全文）:

<!-- file: Packages/MinutesKit/Tests/MinutesDomainTests/MeetingStateMachineTests.swift -->

```swift
import MinutesDomain
import Testing

@Suite("会議の状態遷移（FR-FIN-03）")
struct MeetingStateMachineTests {
    /// 許される遷移（architecture.md §5.1 の表の 1 行）
    struct Row: Sendable {
        let from: MeetingStatus
        let event: MeetingEvent
        let next: MeetingStatus
        let effects: [MeetingEffect]
    }

    static let events: [MeetingEvent] = [
        .stopRequested(.manual),
        .finalizationStarted,
        .barrierPassed,
        .barrierFailed,
        .lossAcknowledged,
        .transcriptionStarted(basedOn: nil),
        .transcriptionPartiallyFailed,
        .transcriptionCompleted,
    ]

    static let allowed: [Row] = [
        Row(
            from: .recording, event: .stopRequested(.manual), next: .stopRequested,
            effects: [
                .recordStopReason(.manual), .persistStatus(.stopRequested),
                .cancelInterruptionNotice, .deactivateAudioSession,
            ],
        ),
        Row(
            from: .stopRequested, event: .finalizationStarted, next: .finalizing,
            effects: [.persistStatus(.finalizing), .evaluateBarrier],
        ),
        Row(
            from: .finalizing, event: .barrierPassed, next: .finalized,
            effects: [
                .recordFinalization(.barrier), .persistStatus(.finalized),
                .evaluateTranscriptionStart, .reviewProtection,
            ],
        ),
        Row(
            from: .finalizing, event: .barrierFailed, next: .stopRequested,
            effects: [.persistStatus(.stopRequested)],
        ),
        Row(
            from: .stopRequested, event: .lossAcknowledged, next: .finalized,
            effects: [
                .recordFinalization(.acknowledgedLoss), .persistStatus(.finalized),
                .evaluateTranscriptionStart, .reviewProtection,
            ],
        ),
        Row(
            from: .finalized, event: .transcriptionStarted(basedOn: nil), next: .transcribing,
            effects: [.persistStatus(.transcribing)],
        ),
        Row(
            from: .transcribed, event: .transcriptionStarted(basedOn: nil), next: .transcribing,
            effects: [.persistStatus(.transcribing)],
        ),
        Row(from: .transcribing, event: .transcriptionPartiallyFailed, next: .transcribing, effects: []),
        Row(
            from: .transcribing, event: .transcriptionCompleted, next: .transcribed,
            effects: [.persistStatus(.transcribed), .reviewProtection],
        ),
    ]

    @Test(
        "TST-FIN-03 TST-GEN-06 表にある遷移は許され、次の状態と副作用が表のとおりになる。表にない組み合わせはすべて拒否される（FR-FIN-03）",
        arguments: MeetingStatus.allCases, events,
    )
    func table(state: MeetingStatus, event: MeetingEvent) {
        // Arrange
        let expected = Self.allowed.first { $0.from == state && $0.event == event }
        // Act
        let transition = MeetingStateMachine.reduce(state, event, currentVersion: nil)
        // Assert
        #expect(transition?.next == expected?.next)
        #expect(transition?.effects == expected?.effects)
    }

    @Test(
        "TST-INT-07 停止の遷移は、どの理由でも停止理由の記録・中断通知の取り消し・セッションの無効化を順に指示する（FR-INT-05）",
        arguments: StopReason.allCases,
    )
    func stopEffects(reason: StopReason) {
        // Arrange は引数で与える
        // Act
        let transition = MeetingStateMachine.reduce(.recording, .stopRequested(reason), currentVersion: nil)
        // Assert
        let effects: [MeetingEffect] = [
            .recordStopReason(reason), .persistStatus(.stopRequested),
            .cancelInterruptionNotice, .deactivateAudioSession,
        ]
        #expect(transition?.next == .stopRequested)
        #expect(transition?.effects == effects)
    }

    @Test(
        "TST-GEN-05 元の版が現在の版と合わない文字起こしの開始（遅れて届いた重複）は拒否され、合う開始は受け付ける（FR-STT-05）",
        arguments: [MeetingStatus.finalized, .transcribed],
    )
    func staleTranscriptionStart(state: MeetingStatus) {
        // Arrange は引数で与える
        // Act
        let first = MeetingStateMachine.reduce(state, .transcriptionStarted(basedOn: nil), currentVersion: 1)
        let older = MeetingStateMachine.reduce(state, .transcriptionStarted(basedOn: 1), currentVersion: 2)
        let current = MeetingStateMachine.reduce(state, .transcriptionStarted(basedOn: 2), currentVersion: 2)
        // Assert
        #expect(first == nil)
        #expect(older == nil)
        #expect(current?.next == .transcribing)
    }
}
```

### 11.2 検査の設定との食い違い（作業単位 2 で解消した）

本書のコード片を、固定した版の SwiftFormat 0.64.7 と SwiftLint 0.65.1 に通して確かめたところ、**2 つの検査が互いに矛盾する箇所が 2 つ見つかった**（2026-11-16）。どちらも、現在のリポジトリに Swift のコードがほとんどないために表に出ていなかった。

| 食い違い | 起きること | 直し方（作業単位 2 の最初に行う） |
| --- | --- | --- |
| 複数行の配列の末尾カンマ | SwiftFormat の `trailingCommas` は末尾カンマを**付ける**。SwiftLint の `trailing_comma` は末尾カンマを**禁止する**。複数行の配列を書くと、どちらかの検査が必ず失敗する（上の `allowed` の配列がその例） | `.swiftlint.yml` に `trailing_comma` の `mandatory_comma: true` を設定し、SwiftFormat の向きに揃える |
| テストの名前 | SwiftFormat の `swiftTestingTestCaseNames` は、`@Test("表示名") func name()` を、表示名をそのまま関数名にした形（バッククォートで囲んだ名前）へ書き換える。書き換えた後の名前が日本語で始まると、SwiftLint の `identifier_name` が失敗する | `.swiftformat` に `--disable swiftTestingTestCaseNames` を足し、§11.1 の表示名の形に固定する |

- 直すときは、[dev-environment.md](dev-environment.md) §6・§7 の本文とコード片、`tools/lint-fixtures/` の試験を同じ作業で直し、`scripts/test-lint-rules.py` と `scripts/test-checks.py` を通す。検査を弱める変更ではなく、2 つの道具の向きを揃える変更である。
- **2 つとも解消した（2026-12-02。作業単位 2）。** `.swiftlint.yml` に `trailing_comma` の `mandatory_comma: true`、`.swiftformat` に `--disable swiftTestingTestCaseNames` を足した。`tools/lint-fixtures/trailing_comma/` に違反例と正常例を置き、`scripts/test-lint-rules.py` の `CONFIGURED_RULES`（既定から設定を変えた組み込みの規則。テストコードでも外さない）で試験する。`mandatory_comma` を外すと規則の試験が失敗することを確かめた。
- 解消するまでは Swift のテストコードを追加しない決まりにしていた。解消した後に最初のテスト（`MeetingIDTests`）を書いた。
- このほかに、SwiftLint の既定の規則で次が失敗することを確かめた。規則は変えず、コードの側で守る: 識別子は 3 文字以上（`ui`・`id`・`db` は不可）、タプルは 2 要素まで、1 行は 120 文字まで。

---

## 12. セキュリティ

満たす要件: SEC-NET-01・05・06、SEC-DAT-07、SEC-LOG-01〜05、SEC-PLT-04・05、SEC-INP-01・03 ／ 脅威: T-03・05・09・10

| 観点 | 設計 | 要件・脅威 |
| --- | --- | --- |
| 通信しない | どのターゲットも通信 API を import しない。通信を集約する型は作らない（BD-ARC-05）。静的解析（`no_network_api`・`no_network_import`・`no_bsd_socket`）と、通信ゼロの自動テスト（§13.1） | SEC-NET-01、T-03 |
| 依存 | Package の外部の依存は 0 件（§2.2）。`Package.resolved` は作られない | SEC-NET-06、T-10 |
| ログ | 入口は `LogSink` の 1 つ。`String`・`URL`・`Date` を渡せない型（§9.1）。会議 ID はハッシュで伏せる | SEC-LOG-01〜03、T-05 |
| エラー | D1〜D3・絶対パス・OS の説明文を持てない型（§8.1）。握りつぶさず、分類して上へ返す | SEC-LOG-04 |
| クラッシュ報告 | SDK を組み込まない。調査は Xcode と端末の解析データで行う | SEC-LOG-05 |
| 入力の検証 | パスの部品は `MeetingID`・`ChunkSequence` だけ（§3.1）。永続データは `Codable` の検証つきの初期化で読む | SEC-INP-01・03、T-09 |
| 設定値 | `UserDefaults` を使うのは `SettingsStore` だけ。保存するのは D4（自動文字起こしのオン / オフ、初回説明を読んだか）だけ | SEC-DAT-07 |
| 外部からの起動 | 経路を実装しない（§10.1） | SEC-PLT-04 |
| WebView | 使わない（`no_webkit`） | SEC-PLT-05 |
| 差し替え用の引数 | Release では無効。不正な値は起動を止める（§10.2） | SEC-DAT-03 の趣旨 |

**実装・レビュー時の注意点**（基本設計 §12.2 の NS-01〜12 を、本書の型の単位に具体化したもの）:

| No. | 注意点 | 確かめ方 |
| --- | --- | --- |
| NS-A-01 | `LogSymbolSource` への準拠を足すときは、その列挙型の rawValue が固定の名前だけであることを確かめる。`String` を包んだ構造体を準拠させない | レビュー。準拠の一覧を §9.1 に保つ |
| NS-A-02 | エラーの型に `String`・`URL`・`Date`・`any Error` の欄を足さない。OS のエラーは数値のコードだけを残す | レビュー、単体（§13.1 のエラーの値の検査） |
| NS-A-03 | `MinutesDomain` に Foundation 以外の import を足さない。時計・ファイル・乱数・OS の API を呼ばない | レビュー。`MinutesDomain` のテストが Mac 上で I/O なしに通ること |
| NS-A-04 | 例外の場所（§2.4）と同じ「ディレクトリ名 + ファイル名」を、ほかの場所に作らない | レビュー（例外の場所を変える PR は規則の変更として扱う） |
| NS-A-05 | 本番の実装（`System…`）を作るのは `AppEnvironment` だけにする。サービスの中で `SystemWallClock()` などを作らない | レビュー。作ると、そのコードは時刻を固定できずテストが書けない |
| NS-A-06 | 状態を直接書き換える入口を作らない。状態の変更は `reduce` を通す（§5.3） | レビュー、単体（表にない遷移の拒否） |
| NS-A-07 | actor の外へ参照型（`AVAudioPCMBuffer`・SQLite の接続・`FileHandle`）を渡さない | Swift 6 の検査（`Sendable` でない値は渡せない）。`@unchecked Sendable` を足す PR は理由をレビューする |
| NS-A-08 | `@unchecked Sendable`・`nonisolated(unsafe)` を使うのは、リングバッファ（[recording.md](recording.md) §4）と、継続処理タスクの受け渡し（[transcription.md](transcription.md) §9）の 2 か所に限る。SQLite の接続には付けない（actor の中だけで持てることを確かめた。[storage.md](storage.md) §4.2） | レビュー。`grep` で数える |
| NS-A-09 | UI テスト用の差し替えを Release に含めない。`#if DEBUG` の外で `-uiTest…` の引数を読まない | 単体（`isDebugBuild: false` で本番の構成になること） |
| NS-A-10 | 永続データの `Codable` を自動生成に任せない。値の範囲を持つ型（ID・連番・状態・停止理由・確定方式・サンプルの範囲）は、検証つきの初期化を書く（文字列の列挙型は `PersistedField.decodeValue`。§3.2） | 単体（範囲外・未知の値の拒否。TST-RCV-04） |

---

## 13. テスト観点

満たす要件: TST-GEN-01〜08、TST-FIN-03、TST-SEC-01・06・07、TST-RCV-04

### 13.1 先に書いて失敗させるテスト（共通基盤の実装の順）

実装より先にテストを書き、失敗を確かめてから実装する（Red の記録を PR の説明に残す）。上から順に書く。

| 順 | テスト | 確かめること | 要件 |
| --- | --- | --- | --- |
| 1 | 会議 ID の検証 | UUID の形式でない文字列（`../`・大文字・35 文字・空）が拒否される | TST-SEC-06 |
| 2 | 連番の検証 | −1・1,000,000 が拒否され、7 のファイル名が `000007` になる | TST-SEC-06 |
| 3 | 範囲外の値のデコード | 範囲外の連番・不正な会議 ID・未知の状態・文字列でない状態（数値・null など）を含む JSON が、クラッシュせず `PersistedDataError` になる。未知の状態と文字列でない状態は、`MeetingStatus`（§5.2）を作る 6 で確かめた（3 の時点では状態の型がない） | TST-RCV-04 |
| 4 | 時間軸の境界 | §4 の表の 4 つの値。空白が 2 つある場合。長さが不明な空白 | TST-AUD-06 |
| 5 | 経過時間 | 累積サンプル数と閉じた空白の合計だけで決まる。時計を進めても変わらない（時計の部分は、手動の時計を作る 9 で確かめる。5 の時点では手動の時計がない） | FR-REC-06 |
| 6 | 会議の状態遷移の網羅 | 全状態 × 全事象。表の 9 行だけが許され、次の状態と副作用の並びが §5.1 の表のとおりになる（確定方式の取り違えや、副作用の抜けも見つける）。あわせて 3 の残り（未知の状態の文字列と、文字列でない状態（数値・null など）が `PersistedDataError.invalidValue(field: .status)` になる。`DecodingError` にならない。停止理由・確定方式も同じ）と、3 つの列挙型の永続データの表記 | TST-FIN-03、TST-GEN-06、TST-RCV-04 |
| 7 | 停止の副作用 | 6 つの停止理由（`manual`・`interruption_unresumed`・`no_input`・`disk_full`・`write_failed`・`terminated`）のそれぞれで、理由の記録・中断通知の取り消し・セッションの無効化が指示される | TST-INT-07 |
| 8 | 世代番号 | 進めた後は、前の世代と一致しない | TST-GEN-05 |
| 9 | 手動の時計 | 進めた分だけ進む。壁時計だけを動かしても単調時計は変わらない | TST-GEN-01 |
| 10 | 連番の ID | 同じ順序で同じ UUID が出る。版と variant の位置が UUID として正しい | TST-GEN-07 |
| 11 | ログの文字列化 | 欄が「鍵=値」の並びになる。全イベント名・全欄の鍵が ASCII の英小文字と `_` だけである | TST-SEC-07 |
| 12 | エラーの値の検査 | すべてのエラーの型を `Mirror` でたどり、`String`・`URL`・`Date` の値を持たないこと | SEC-LOG-04 |
| 13 | 問題への写像の網羅 | すべてのエラーの分類が、いずれかの `ProblemKind` に写る。`FinalizationBlocker` が `unresolvedInterruptions` だけなら `finalization_interruption_unresolved`、`sealingInProgress` だけ・`sealingInProgress` と `unresolvedInterruptions` だけなら `finalization_saving_in_progress`、それ以外の理由（`missingFiles` など）を 1 つでも含めば、`sealingInProgress` がなければ `finalization_blocked`、あれば `finalization_blocked_saving_in_progress` に写る（`unresolvedInterruptions` の有無によらない） | NFR-UX-04 |
| 14 | 起動の引数 | `isDebugBuild: false` では常に本番の構成。不正な値・一時領域の外のパスは「不正」 | TST-CI-08 |
| 15 | 通信ゼロ | 差し替えた構成で録音から書き出しまでを通し、URL 読み込みの差し替え（`URLProtocol`）への要求が 0 件 | TST-SEC-01 |

15 は、機能の実装が進むたびに通す範囲を広げる（共通基盤の時点では、差し替えの登録と「要求が 0 件」の検査の枠だけを作る）。`URLProtocol` の差し替えの登録はテストコードで行い、アプリのコードに `URLSession` を書かない。

### 13.2 シミュレータで確かめられないこと

| 事項 | 単体での扱い | 実機での確認 |
| --- | --- | --- |
| `ContinuousClock` がサスペンド・スリープ中も進む | 手動の時計で空白区間の長さの計算を確かめる | TST-DEV-02（着信に出て数分後に戻り、記録した空白の長さが実際と合うこと） |
| `os.Logger` の privacy の指定が効く | `LogRenderer` の出力を検査する | Mac のコンソールで、会議 ID がハッシュで表示されること（リリース前） |
| 通信しない | 15 のテストと静的解析 | TST-SEC-02・TST-DEV-07（App プライバシーレポート） |

### 13.3 実装前に確かめたこと（2026-11-16）

本書のコード片を一時の Package（リポジトリの外）に置き、次を確かめた。

| 項目 | 結果 |
| --- | --- |
| ビルド | Swift 6.4.2（Xcode 27.2）、Swift 6 言語モード、警告をエラーとして扱う設定で、7 つのターゲットがビルドできた |
| テスト | 10 件が通った（時間軸の境界 3 件、状態遷移 2 件、ID と検証 3 件、ログと差し替え 2 件）。§4 の表の値と §9.3 の出力はこの結果である |
| 見つけて直した不具合 | 連番の ID の生成で、UUID の variant のバイトを連番で上書きしていた（テストの期待値との不一致で見つけた） |
| 整形 | SwiftFormat 0.64.7 で整形済み（`swiftTestingTestCaseNames` を除く。§11.2） |
| 静的解析 | SwiftLint 0.65.1 で、テストの配列の末尾カンマ（§11.2）を除いて違反なし |

**設計・実装時の注意点:**

- 状態遷移の試験を「許される遷移が通ること」だけで終わらせない。拒否の側を全組み合わせで確かめる。
- 差し替えを共有の `static` に置かない。テストごとに作る。
- 「実時間を待てば通る」試験を書かない。待つ必要があると感じたら、注入点が足りていない。

---

## 14. 要件 ID ↔ テストの対応表

満たす要件: TST-GEN-03 ／ 決定: UD-06

状態は、実装したものを除いて「未実装」である（実装の作業で、テスト名と状態を書き換える）。

| 要件 | テスト（Suite / 表示名の先頭） | 置き場所 | 状態 |
| --- | --- | --- | --- |
| FR-FIN-03、TST-FIN-03 | 会議の状態遷移（FR-FIN-03） / TST-FIN-03 TST-GEN-06 表にある遷移は許され、次の状態と副作用が表のとおりになる。表にない組み合わせはすべて拒否される（FR-FIN-03）。会議の状態・停止理由・確定方式の表記（SEC-INP-03） / FR-FIN-03 会議の状態は決めた 6 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03） | MinutesDomainTests（`MeetingStateMachineTests`・`MeetingStatusTests`） | 一部通過（2026-12-23。Mac の `swift test` とシミュレータ。状態遷移の部分。TST-FIN-03 のうち、例外確定の `lossRecord`・承認日時・保存された確定方式は、確定の実装（[storage.md](storage.md) §13）で確かめる） |
| FR-FIN-02 | 会議の状態・停止理由・確定方式の表記（SEC-INP-03） / FR-FIN-02 確定方式は決めた 2 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03） | MinutesDomainTests（`MeetingStatusTests`） | 一部通過（2026-12-23。Mac の `swift test` とシミュレータ。確定方式の表記の部分。どちらの方式の記録を指示するかは上の行の表のテスト。確定の手順は [storage.md](storage.md) §13） |
| FR-INT-05、TST-INT-07 | 会議の状態遷移（FR-FIN-03） / TST-INT-07 停止の遷移は、どの理由でも停止理由の記録・中断通知の取り消し・セッションの無効化を順に指示する（FR-INT-05）。会議の状態・停止理由・確定方式の表記（SEC-INP-03） / FR-INT-05 停止理由は決めた 6 つの表記で符号化され、復号すると同じ値に戻る（SEC-INP-03） | MinutesDomainTests（`MeetingStateMachineTests`・`MeetingStatusTests`） | 一部通過（2026-12-23。Mac の `swift test` とシミュレータ。指示の部分。録音の側の停止の並びは [recording.md](recording.md) §12。停止理由と検出時刻がメタデータに残ることは、保存の実装（[storage.md](storage.md) §5 の停止の行。対応表の行は §1 の 6 の再確認で足す。PROGRESS.md §2）、書き出しの目録（[export.md](export.md) §10.1 の 9）、実機（DV-INT-12）で確かめる） |
| FR-REC-04、INV-08、TST-AUD-06 | 時間軸（INV-08） / TST-AUD-06 空白の直前で終わる区間には空白を足さず、再開後のサンプルを含む区間には足す（FR-REC-04・INV-08）、TST-AUD-06 空白が 2 つあれば、位置の前後で足す空白が変わる（FR-REC-04・INV-08）、TST-AUD-06 空白は位置の昇順に並べて持つ（FR-REC-04）、TST-AUD-06 長さが不明な空白は 0 ms として数え、前の時刻を変えない（FR-REC-04・INV-08） | MinutesDomainTests（`AudioTimelineTests`） | 通過（2026-12-07。Mac の `swift test` とシミュレータ。壁時計を動かしても Chunk の位置が変わらないことは、録音の結合テスト（[recording.md](recording.md) §11.1 の 16）で確かめる） |
| FR-REC-06 | 時間軸（INV-08） / FR-REC-06 経過時間は累積サンプル数と閉じた空白の合計だけで決まる（INV-08） | MinutesDomainTests（`AudioTimelineTests`） | 一部通過（2026-12-07。Mac の `swift test` とシミュレータ。時計を進めても変わらないことは §13.1 の 9 で足す） |
| SEC-INP-01、TST-SEC-06 | ID と検証 / TST-SEC-06 UUID の形式でない文字列は拒否される（SEC-INP-01）、TST-SEC-06 小文字の UUID は受け付け、同じ表記に戻る（SEC-INP-01）。ID と検証 ── 連番 / TST-SEC-06 範囲外の連番（−1・1,000,000）は拒否される（SEC-INP-01）、TST-SEC-06 境界の 0 と 999,999 は受け付ける（SEC-INP-01）、TST-SEC-06 ファイル名の部品は 6 桁のゼロ埋めになる（SEC-INP-01） | MinutesDomainTests（`MeetingIDTests`・`ChunkSequenceTests`） | 通過（会議 ID は 2026-12-02、連番は 2026-12-06。Mac の `swift test` とシミュレータ） |
| FR-REC-03 | ID と検証 ── 連番 / FR-REC-03 連番は文字列の順ではなく数値の大小で並ぶ | MinutesDomainTests（`ChunkSequenceTests`） | 通過（2026-12-06。Mac の `swift test` とシミュレータ） |
| SEC-INP-03、TST-RCV-04 | ID と検証 / TST-RCV-04 不正な会議 ID を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）、TST-RCV-04 文字列でない会議 ID（数値・null・真偽値・オブジェクト）を含む永続データは PersistedDataError になる（SEC-INP-03）、SEC-INP-03 会議 ID は小文字の文字列で符号化され、復号すると同じ値に戻る。ID と検証 ── 連番 / TST-RCV-04 範囲外の連番を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）、TST-RCV-04 整数でない連番（文字列・null・小数・Int に収まらない数）を含む永続データは PersistedDataError になる（SEC-INP-03）、SEC-INP-03 連番は整数で符号化され、復号すると同じ値に戻る。会議の状態・停止理由・確定方式の表記（SEC-INP-03） / TST-RCV-04 未知の状態・停止理由・確定方式を含む永続データはクラッシュせず PersistedDataError になる（SEC-INP-03）、TST-RCV-04 文字列でない状態・停止理由・確定方式（数値・null・真偽値・オブジェクト）を含む永続データも PersistedDataError になる（SEC-INP-03） | MinutesDomainTests（`MeetingIDTests`・`ChunkSequenceTests`・`MeetingStatusTests`） | 一部通過（会議 ID・連番は 2026-12-06、型の違う値は 2026-12-12、状態・停止理由・確定方式は 2026-12-23。Mac の `swift test` とシミュレータ。壊れた `meeting.json` の扱いは保存（[storage.md](storage.md) §13）で確かめる。会議がエラーとして表示されることは画面の実装で確かめる（[ui.md](ui.md) §4.4 の印「読み込めません」。対応表の行は §1 の 10 の再確認で足す。PROGRESS.md §2）） |
| SEC-LOG-02・03、TST-SEC-07 | ログ / TST-SEC-07 欄は閉じた列挙型と数値だけから… | MinutesDomainTests | 未実装 |
| SEC-LOG-04 | エラー / SEC-LOG-04 エラーの値は文字列・パス・日時を持たない | MinutesDomainTests | 未実装 |
| NFR-UX-04 | エラー / NFR-UX-04 すべての分類が問題の種類に写る | MinutesDomainTests | 未実装 |
| TST-GEN-01 | 差し替え / TST-GEN-01 手動の時計は進めた分だけ進む | MinutesDomainTests | 未実装 |
| NFR-MNT-02、NFR-REL-03、TST-GEN-05 | 共通の型（TST-GEN-05） / TST-GEN-05 世代を進めると前の世代と一致しない（NFR-MNT-02・NFR-REL-03）、TST-GEN-05 進めた世代は返り値と保持している値の両方に出る（NFR-MNT-02・NFR-REL-03） | MinutesDomainTests（`GenerationTests`） | 一部通過（2027-01-01。Mac の `swift test` とシミュレータ。世代番号の型の部分。古い応答を捨てることは、世代や識別子を使う側の対応表（[recording.md](recording.md) §12・[transcription.md](transcription.md) §12・[ui.md](ui.md) §12・[export.md](export.md) §11）のテストで確かめる） |
| FR-STT-05、TST-GEN-05 | 会議の状態遷移（FR-FIN-03） / TST-GEN-05 元の版が現在の版と合わない文字起こしの開始（遅れて届いた重複）は拒否され、合う開始は受け付ける（FR-STT-05） | MinutesDomainTests（`MeetingStateMachineTests`） | 通過（2026-12-23。Mac の `swift test` とシミュレータ） |
| TST-GEN-07 | 差し替え / TST-GEN-07 連番の ID は同じ順序で同じ値を返す | MinutesDomainTests | 未実装 |
| TST-GEN-02 | 各結合テストが `TemporaryDirectory` を使う（[storage.md](storage.md) §12） | MinutesStorageTests | 未実装 |
| TST-GEN-04 | 各サービスのテストが差し替えだけで動く（各文書） | MinutesApplicationTests | 未実装 |
| TST-GEN-06 | 状態遷移の表形式のテスト（本書・[recording.md](recording.md)・[transcription.md](transcription.md)） | MinutesDomainTests | 一部通過（2026-12-23。会議の状態遷移は、上の TST-FIN-03 の行の表のテスト。録音セッションとジョブは各文書の実装で書く） |
| TST-GEN-08 | 合成音声の生成（[recording.md](recording.md) §11） | MinutesAudioTests | 未実装 |
| SEC-NET-01、TST-SEC-01 | 通信 / TST-SEC-01 全工程を通しても通信の要求が 0 件 | MinutesMobileTests | 未実装 |
| SEC-NET-01・03 | 実機試験 TST-SEC-02・TST-DEV-07（App プライバシーレポートで本アプリの通信先が 0 件。§13.2） | 実機 | 未実施 |
| TST-CI-08 | 起動の引数 / TST-CI-08 Release では引数があっても本番の構成になる | MinutesApplicationTests | 未実装 |
| SEC-LOG-01 | 規則 `no_print_logging`・`no_direct_logger`（[dev-environment.md](dev-environment.md) §6） | 静的解析 | 通過 |
| SEC-NET-05・06、SEC-PLT-04・05、SEC-DAT-07 | 設定の検査・依存の検査・規則 `no_webkit`・`no_direct_user_defaults`（[dev-environment.md](dev-environment.md) §6・§8・§9） | 静的解析 | 通過（自己試験） |
| NFR-MNT-01 | `Package.swift` の言語モード（`swiftLanguageModes: [.v6]`）と警告の設定（`.treatAllWarnings(as: .error)`。§2.2）でのビルドとテスト。専用のテストはなく、`check.sh` の手順 6（アプリのビルドが Package を含む）と手順 7（Package のテスト 27 件。`MinutesDomainTests`。Mac とシミュレータ）で確かめる | ビルド | 通過（2027-01-01。手順 6・7。[dev-environment.md](dev-environment.md) §4.1 の手順 7 の行と同じ実行） |

---

## 15. 基本設計の申し送りの解決

満たす要件: NFR-MNT-04

基本設計 [architecture.md](../02-basic-design/architecture.md) §14 の 5 項目。

| 申し送り | 解決 | 節 |
| --- | --- | --- |
| 型・protocol の名称と、Package のターゲット分割を確定する | ターゲットを 7 つに分けた。注入点の protocol・本番の実装・差し替えの名前を確定した | §2・§6 |
| 録音パイプラインを起こす合図の方式を確定する（§4） | 周期的な合図（100 ms）を非同期の列で受け取る。停止・割り込みの排出は合図を待たない | §7.2 |
| エラー分類の列挙と、利用者向けの文言への写像を確定する（§8） | 7 つの型に分類し、35 種の問題の種類へ網羅的に写す。文言は ui.md §6 | §8 |
| 型付きログのイベント一覧と、各値の privacy 指定を確定する（BD-ARC-06） | 41 イベント。名前と欄は public、会議 ID はハッシュで伏せる | §9 |
| 要件 ID ↔ テストの対応表を文書ごとに作る | 本書の対応表を作った。ほかの 5 文書もそれぞれ持つ | §14 |

---

## 16. 断定しない事項・確かめていない事項

満たす要件: NFR-MNT-01、NFR-PRF-01、TST-CI-02 ／ 制約: CON-02

| 事項 | 状態 | 確かめる時期・方法 |
| --- | --- | --- |
| 専用の直列キューを実行器にした actor が、録音中に音切れを起こさない | ビルドできることだけを確かめた。負荷のある状況での挙動は確かめていない | 録音の実装（合成音声での結合テスト）、TST-DEV-01 |
| 周期 100 ms の合図が、バックグラウンド・ロック中も届く | 確かめていない。届かなくても、失うのはリングバッファの容量（5 秒分）を超えた分だけで、空白区間として記録される | TST-DEV-01（あふれの回数を記録する） |
| `ContinuousClock` がサスペンド中も進み、空白区間の長さが合う | Swift の仕様上はスリープ中も進む時計だが、実機で確かめていない | TST-DEV-02 |
| `MinutesDomain` が Foundation だけに依存していること | ビルドでは強制できない | レビュー（NS-A-03） |
| アプリターゲット（既定の分離が MainActor）に置くアダプタの `nonisolated` の書き方 | アプリターゲットではビルドしていない（一時の Package で確かめたのは Package 側だけ） | 共通基盤の実装 |
| 型付きの `throws` を protocol の要件に使った場合の、差し替えの書きやすさ | `FreeSpaceProviding` の 1 つでだけ確かめた | 共通基盤の実装。書きにくければ `Result` を返す形に改める |
| Mac 上の `swift test` と、シミュレータ・実機で結果が一致する | Mac とシミュレータは確かめた（2026-12-02 から。`MinutesDomainTests` が Mac の `swift test` とシミュレータ（`scripts/check.sh` の手順 7）の両方で通る）。実機では実行していない | シミュレータ: 各単位の手順 7。実機: 各実機試験 |
| 2026-11-27・28 に変えたコード片（§7.2 の `RecordingPipelineSkeleton` の `deinit`、§8.1 の `RecordingStartFailure`・`RecordingIssue`、§8.2 の写像）がビルドできる | ビルドしていない（12-13 に変えた §5.2 は、2026-12-23 の実装でビルドとテストを通した） | 共通基盤の実装 |
| §11.2 の直し方で、2 つの検査が両立する | 確かめた（2026-12-02）。直した設定で `MeetingIDTests` と Package.swift が整形・静的解析の両方を通る。SwiftFormat は関数呼び出しの複数行の引数にも末尾カンマを付ける（SwiftLint の `trailing_comma` はコレクションだけが対象で、矛盾しない） | — |

---

## 17. 出典

満たす要件: —（出典の一覧。満たす要件はない）

確認日 2026-11-16。

- Xcode 27.2（27B52）・Swift 6.4.2 の `swift build`・`swift test`（一時の Package で実行）
- iOS 27.2 SDK の `Synchronization.swiftinterface`（`Atomic`・`Mutex` は iOS 18 以降）
- SwiftFormat 0.64.7（`swiftformat --lint`・整形の実行結果）、SwiftLint 0.65.1（`swiftlint lint` の実行結果）。どちらもリポジトリの `.tools/` に導入した版
- [Apple Developer: Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)（システムの起動時間の対象 API。[dev-environment.md](dev-environment.md) §14.1 で確認した内容を引用）
- [Apple Developer: Generating log messages from your code](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code)（privacy の指定）
- Minutes `docs/design-local-phase1.md` §8・§9（別リポジトリ・読み取り専用）
