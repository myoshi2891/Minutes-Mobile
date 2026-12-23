# MinutesMobile 詳細設計書 ── 録音

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-11-16（技術情報の確認日 2026-11-16） |
| 満たす要件 ID | FR-CNS-02、FR-REC-01〜08、FR-INT-01〜06、NFR-REL-01・04・05、NFR-PRF-01・02、NFR-PWR-01、SEC-PRV-01・02、SEC-LOG-03、SEC-PLT-07、INV-01・07・08・09 |
| 関係する制約 | CON-01・02・04 |
| 対応する基本設計 | [../02-basic-design/recording.md](../02-basic-design/recording.md)（設計決定 BD-REC-01〜08 を引用する） |
| 関連文書 | [architecture.md](architecture.md)・[storage.md](storage.md)・[transcription.md](transcription.md)・[ui.md](ui.md) |

本書は、マイクの音声を 16 kHz・16 bit・モノラルの Chunk にするまでと、割り込み・経路変更への対応を、型とアルゴリズムの単位で定める。Chunk をファイルへ書く手順は [storage.md](storage.md) §4 にある。

**本書のコード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（§11.3）。その後に変えた・足したコード片はビルドしていない（「断定しない事項」の表に挙げる）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. 位置づけと範囲

満たす要件: FR-REC-01、NFR-MNT-02・04 ／ 決定: BD-REC-01・02、UD-10

| 本書で決めること | 節 | 置き場所（[architecture.md](architecture.md) §2） |
| --- | --- | --- |
| 同意確認の値、設計値、入力の形式と経路の型 | §2 | `MinutesDomain/Recording/` |
| 音声入力とオーディオセッションの protocol、セッションの設定、開始と停止の手順 | §3 | protocol は Domain、実装は `MinutesAudio` とアプリの `Platform/` |
| リングバッファ、取り出し、変換、Chunk の組み立て、WAV ヘッダ、簡易 VAD | §4 | `MinutesAudio`（I/O）と Domain（純粋ロジック） |
| 録音セッションの状態遷移（状態 × 事象 × 副作用の全件） | §5 | Domain。実行は `MinutesApplication/RecordingService` |
| 空白区間の理由と、開く・閉じる規則 | §6 | Domain |
| 中断通知の文言と予約までの時間、通知のキュー | §7 | 文言と予約はアプリの `Platform/`、通知のキュー（`InterruptionNoticeQueue`）は `MinutesApplication` |
| 入力経路の記録、計測値、画面へ渡す値 | §8・§9 | Domain |

**基本設計を書いた後に分かったこと（2026-11-16 に SDK で確認）。** iOS 27 で次の 2 つが非推奨になった。最低 OS が iOS 27.2 で、警告をエラーとして扱うので（CON-01・04）、非推奨の API を使うとビルドが通らない。本書は置き換え先の API で設計する。基本設計の決定（BD-REC-01〜08）は変わらない。

| 非推奨になった API | 置き換え先（iOS 27 以降） | 使う節 |
| --- | --- | --- |
| `AVAudioSession.interruptionNotification`（割り込みの開始と終了を 1 つの通知で受ける） | `AVAudioSession` の `didBecomeInactive`（無効化の原因つき）と `resumptionRecommendation`（再開の勧め）の 2 つの通知 | §3.3 |
| `AVAudioNode.installTap(onBus:bufferSize:format:block:)` | `installAudioTap(onBus:bufferSize:format:tapProvider:)`（失敗を `throws` で返し、読み取り専用のバッファを渡す） | §4.2 |

---

## 2. 値と設計値

満たす要件: FR-CNS-02、FR-REC-08、SEC-PRV-02、INV-09 ／ 決定: BD-REC-07・08

```swift
import Foundation

/// 同意確認の値（BD-REC-08）。録音の開始はこの値を引数に取る。
/// 公開の初期化子がないので、作る入口は confirmedByUser(clock:) の 1 つに集まる。ただしこの関数は public なので、
/// どのモジュールからでも呼べる。呼ぶ場所の制限は型では保証できず、§2 の注記の確かめ方（NS-R-01）で守る
public struct ConsentConfirmation: Equatable, Sendable {
    /// 確認した時刻。会議の consentConfirmedAt になる（FR-CNS-02）
    public let confirmedAt: Date

    /// 同意確認の画面で、利用者が「同意を得た」を選んだときにだけ呼ぶ
    public static func confirmedByUser(clock: some WallClock) -> ConsentConfirmation {
        ConsentConfirmation(confirmedAt: clock.now())
    }
}

/// 録音の設計値（初期値）。試験では差し替える
public struct RecordingTuning: Equatable, Sendable {
    /// リングバッファの容量（ネイティブ形式での秒数）
    public var ringSeconds = 5
    /// あふれの記録列の容量（件）
    public var overrunRecordCapacity = 64
    /// 最初のバッファを待つ上限（ms）
    public var firstBufferTimeoutMs: Int64 = 3000
    /// 割り込みの開始より先に届いた OS の再開の勧めを、その割り込みの終了とみなす窓（ms。§5.2）
    public var earlyResumptionWindowMs: Int64 = 2000
    /// 中断通知を予約してから届くまで（秒）
    public var interruptionNoticeDelaySeconds = 60
    /// 割り込みの開始の処理（排出・短い Chunk の確定・空白区間の開設・割り込みの記録の永続化の待機）の上限（ms）
    public var interruptionBeginTimeoutMs: Int64 = 5000
    /// 再構築の④（作り直しと入力の開始の呼び出し）の上限（ms）
    public var rebuildRestartTimeoutMs: Int64 = 3000
    /// 再構築の途中に届いた停止が、①〜③の完了を待つ上限（ms）
    public var rebuildStopWaitTimeoutMs: Int64 = 5000
    /// 割り込みの終了の①〜④の呼び出し 1 つごとの上限（ms）
    public var resumeStepTimeoutMs: Int64 = 3000
    /// 停止の経路で空白区間を閉じる処理の上限（ms）
    public var stopGapCloseTimeoutMs: Int64 = 5000
    /// 割り込みの終了の②の後・④の前に届いた停止で、末尾の Chunk の確定を待つ上限（ms）
    public var stopSealTimeoutMs: Int64 = 5000
    /// 入力の閉鎖の手続き（閉鎖済みにする → 停止の指示 → 閉じたことの確認）の上限（ms）
    public var inputCloseTimeoutMs: Int64 = 2000
    /// 停止・開始の失敗の並びで、セッションの無効化（deactivateSession）の完了を待つ上限（ms）
    public var sessionDeactivateTimeoutMs: Int64 = 3000
    /// 停止の経路で、中断通知の取り消し（通知のキューに並べたもの。§7）の完了を待つ上限（ms）
    public var stopNoticeCancelTimeoutMs: Int64 = 3000
    /// 停止の経路の取り消しが false（取り消しを確かめられない）で戻ったときに、通知のキューの同じ枠の中で呼ぶ回数の上限（最初の 1 回を含む。§7）
    public var stopNoticeCancelAttempts: Int = 3
    /// 画面へ値を送る最小の間隔（16 kHz のサンプル数。1,600 = 100 ms）
    public var snapshotIntervalSamples: Int64 = 1600

    public init() {}
}

/// 入力のネイティブ形式。sample rate とチャンネル数は実行時に読む（基本設計 §3）
public struct InputFormat: Equatable, Sendable {
    public let sampleRate: Int
    public let channelCount: Int

    /// 受け付ける範囲の外（0 以下・384 kHz 超・32 チャンネル超）なら nil
    public init?(sampleRate: Int, channelCount: Int) {
        guard (8000 ... 384_000).contains(sampleRate), (1 ... 32).contains(channelCount) else { return nil }
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// 入力の種別（FR-REC-08）。機器の名前は持たない（BD-REC-07）
public enum InputRouteKind: String, Sendable, CaseIterable, Codable, LogSymbolSource {
    case builtInMic = "built_in_mic"
    case wired
    case bluetooth
    case usb
    case other
}

/// 経路を記録した理由
public enum RouteEventReason: String, Sendable, CaseIterable, Codable, LogSymbolSource {
    case recordingStarted = "recording_started"
    case resumed
    case deviceAvailable = "device_available"
    case deviceUnavailable = "device_unavailable"
    case configurationChanged = "configuration_changed"
    case mediaReset = "media_reset"
    case other
}

/// 事象を受け取った時刻。空白区間の開始時刻と長さの起点に使う（基本設計 §5.1）
public struct EventTime: Equatable, Sendable {
    public let monotonic: MonotonicInstant
    public let wall: Date

    public init(monotonic: MonotonicInstant, wall: Date) {
        self.monotonic = monotonic
        self.wall = wall
    }
}
```

- **`ConsentConfirmation` には公開の初期化子がない。** 値を作れるのは `confirmedByUser(clock:)` だけで、これを呼ぶのは同意確認の画面の Store の 1 か所に限る（[ui.md](ui.md) §4.2）。録音の開始（§3.4）はこの値を引数に取るので、**型が保証するのは、「録音の開始には値が要り、値を作る入口は `confirmedByUser(clock:)` の 1 つに名前で集まる」ことまでである**（BD-REC-08、T-06）。`ConsentConfirmation` は Domain の型で、呼ぶ側の `ConsentStore` はアプリのターゲットにあるので、`confirmedByUser` はモジュールの外へ公開するしかなく、ほかのモジュール（ほかの Store・UI テストの差し替え）が同意確認の画面を通らずに呼ぶことを、ビルドでは止められない（呼ぶ側だけが作れる証拠の型を要求する形も、Domain がアプリのターゲットの型を参照できないので取れない）。そのため、呼ぶ場所が `ConsentStore` の 1 か所だけであることは、①レビューと `grep`（入口の名前が 1 つなので、呼び出しを漏れなく数えられる。§10 の NS-R-01）と、②UI テスト（確認しないと録音が始まらない。[ui.md](ui.md) §11.1 の 9・13）で確かめる。
- `RecordingTuning` の値はすべて設計値（初期値）で、実機試験（TST-DEV-01・02）の結果で見直す。試験では小さい値に差し替える。
- 入力の形式は実行時に読む。44.1 kHz・48 kHz や 1 チャンネルを仮定しない（基本設計 §3）。範囲の外の値は `InputFormat` を作れず、入力の開始の失敗になる。
- 経路の種別は、OS のポートの種別を次のとおり写す。機器の名前（`portName`）と識別子（`uid`）は読まない（BD-REC-07）。

| 種別 | OS のポートの種別 |
| --- | --- |
| `built_in_mic` | `builtInMic` |
| `wired` | `headsetMic`・`lineIn` |
| `bluetooth` | `bluetoothHFP`・`bluetoothLE` |
| `usb` | `usbAudio` |
| `other` | 上のどれでもないもの（CarPlay・仮想の入力など） |

---

## 3. 音声入力とオーディオセッション

満たす要件: FR-REC-05・07、FR-INT-01〜04・06、NFR-PRF-02、SEC-PRV-02、TST-GEN-04 ／ 決定: BD-REC-01・06

### 3.1 注入点

```swift
import Foundation

/// 音声コールバックからの書き込み先（リングバッファの書き手の側）。
/// 3 つとも、メモリ確保・ロック待ち・I/O・ログ出力をしない（NFR-PRF-01）
public protocol CaptureSink: Sendable {
    /// frames 分の書き込みを始める。空きがなければ false を返し、あふれとして数える。
    /// hostTime は tap に届いたバッファの AVAudioTime のホスト時刻。有効でなければ、tap がコールバックの入口で読んだ
    /// ホスト時計の値（届いた時刻）で、hostTimeIsArrival を true にする。最初に受け付けたフレームの時刻と印だけを
    /// 1 回記録する（§4.1 の「取り込みの時刻」。単調時計への直しはコールバックの外で行う）
    func beginWrite(frames: Int, hostTime: UInt64, hostTimeIsArrival: Bool) -> Bool
    /// beginWrite が true を返した後、チャンネルごとに 1 回ずつ呼ぶ
    func writeChannel(_ channel: Int, _ samples: UnsafeBufferPointer<Float>)
    func endWrite()
}

public enum AudioInputFailure: Error, Equatable, Sendable {
    /// 使える入力がない（入力のチャンネル数が 0 など）
    case noInputAvailable
    case unsupportedFormat
    case engineStartFailed(osCode: Int32)
}

/// 音声入力（注入点）。本番は EngineAudioInput、テストは ScriptedAudioInput
public protocol AudioInput: Sendable {
    /// その世代の入力を作り直し、ネイティブ形式を読む（まだ開始しない）。使える入力がなければ失敗する
    func prepare(generation: Generation) async throws(AudioInputFailure) -> InputFormat
    /// prepare で読んだ形式のまま、その世代の入力を開始する。コールバックは sink へ書くだけにする
    func start(generation: Generation, sink: any CaptureSink) async throws(AudioInputFailure)
    /// 入力を止めて tap を外す。止まっていれば何もしない
    func stop() async
    /// その世代の tap の取り外しと入力の停止を、入力の制御の直列キューの外から指示する（§5.4 の②）。
    /// その世代の開く呼び出しが戻っていなければ、戻った直後に同じキューで行う予約にして、戻るのを待たない
    func close(generation: Generation)
    /// その世代の入力が止まり、tap が外れていれば真（§5.4 の③）。開く呼び出しが戻っていなければ偽
    func isClosed(generation: Generation) async -> Bool
}

/// オーディオセッションから届く事象（iOS 27 の通知を写したもの。§3.3）
public enum AudioSessionEvent: Equatable, Sendable {
    case interruptionBegan(GapReason)
    case resumptionRecommended(shouldResume: Bool)
    case routeChanged(RouteEventReason)
    case configurationChanged
    case mediaServicesReset
}

public enum MicrophonePermission: String, Sendable, CaseIterable, LogSymbolSource {
    case undetermined, denied, granted
}

/// オーディオセッション（注入点）。本番は SystemAudioSession（アプリターゲット）
public protocol AudioSessionControlling: Sendable {
    func microphonePermission() async -> MicrophonePermission
    func requestMicrophonePermission() async -> Bool
    /// category・mode・オプションを設定して有効化する（§3.2）。失敗は OS のコードだけを返す
    func configureAndActivate() async -> Int32?
    func deactivate() async
    func currentRoute() async -> InputRouteKind
    func events() -> AsyncStream<AudioSessionEvent>
}

/// 中断の通知（注入点）。文言は固定で、引数に本文を渡せない（SEC-PLT-07）。
/// 録音中の会議は 1 件だけなので、予約は常に 1 つ（同じ識別子で置き換える）。呼び出しは通知のキュー（§7）を通し、出した順に 1 つずつ行う
public protocol InterruptionNoticeScheduling: Sendable {
    /// 予約する。予約済みなら置き換える。予約できなければ（通知の権限がないなど）false
    func schedule(afterSeconds: Int) async -> Bool
    /// 未配信の予約を取り消す。取り消しを確かめられなければ false
    func cancel() async -> Bool
    /// 通知の権限があるか。同意確認の画面の警告に使う（ui.md §4.2）。権限を要求しない
    func isAuthorized() async -> Bool
}
```

| protocol | 本番の実装 | テストの差し替え |
| --- | --- | --- |
| `CaptureSink` | `CaptureRingBuffer`（§4.1） | 本番と同じ型を使う（I/O がないため） |
| `AudioInput` | `EngineAudioInput`（§4.2。`MinutesAudio`） | `ScriptedAudioInput`: テストが渡した合成音声を、決めた大きさのバッファで `sink` へ書く。形式・開始の失敗・「入力なし」を指定できる |
| `AudioSessionControlling` | `SystemAudioSession`（§3.3。アプリ） | `FakeAudioSession`: 権限・有効化の結果・経路を指定でき、事象を任意の順で流せる |
| `InterruptionNoticeScheduling` | `LocalNoticeScheduler`（§7。アプリ） | `NoticeSchedulerSpy`: 予約と取り消しの呼び出しを記録し、失敗と権限の有無を指定できる。呼び出しを戻さずに止めておける（通知のキューの順序と待ちの上限の試験。§7） |

### 3.2 セッションの設定

基本設計 §3 の表を、呼び出す API で確定する。設定は `configureAndActivate()` の 1 か所で行い、有効化のたびに毎回設定し直す（メディアサービスのリセットの後は、設定が失われているため）。

| 項目 | 呼び出し | 値 |
| --- | --- | --- |
| category・mode・オプション | `setCategory(_:mode:options:)` | `.record`・`.default`・`[.allowBluetoothHFP]` |
| システムの警告音による割り込みを避ける | `setPrefersNoInterruptionsFromSystemAlerts(_:)` | `true` |
| 経路の切断で割り込ませない | `setPrefersInterruptionOnRouteDisconnect(_:)` | `false` |
| 有効化 | `activate()`（iOS 27 の非同期の API） | — |
| 無効化 | `deactivate(options:)`（同上） | `[.notifyOthersOnDeactivation]`（中断させた他のアプリに再開を知らせる） |
| sample rate・バッファ長 | 設定しない | OS の値を読む |

`.allowBluetooth` は非推奨で、`.allowBluetoothHFP` を使う（SDK のヘッダで確認）。

### 3.3 セッションの事象

OS の通知は `SystemAudioSession` が `AudioSessionEvent` に写し、`RecordingService` が状態遷移の事象（§5）にする。通知の値（`userInfo`）は外部入力として扱い、型が合わなければ「その他」に写す（強制キャストをしない）。

| OS の通知 | 条件 | `AudioSessionEvent` | 状態遷移の事象（§5） |
| --- | --- | --- | --- |
| `AVAudioSession` の `didBecomeInactive` | 原因が `systemInterruption` | `interruptionBegan(理由)` | `interruptionBegan` |
| 同上 | 原因が `appDeactivated`（アプリ自身の無効化） | 流さない | — |
| `AVAudioSession` の `resumptionRecommendation` | `shouldResume` | `resumptionRecommended(shouldResume: true)` | `resumptionRecommended(時刻)`（OS の勧め。前面への復帰・利用者の「再開」の `resumeRequested` と区別する。§5.2 の `capturing` の行） |
| 同上 | `shouldNotResume` | `resumptionRecommended(shouldResume: false)` | `resumeDenied` |
| `routeChangeNotification` | 理由が `newDeviceAvailable`・`oldDeviceUnavailable`・その他 | `routeChanged(理由)` | `routeChanged` |
| 同上 | 理由が `noSuitableRouteForCategory`（使える入力がない） | `configurationChanged` | `configurationChanged`（再構築の中で「入力なし」を検出する） |
| `AVAudioEngineConfigurationChange` | — | `configurationChanged` | `configurationChanged` |
| `mediaServicesWereResetNotification` | — | `mediaServicesReset` | `mediaServicesReset` |
| アプリが前面に戻った（画面の側から届く） | — | — | `resumeRequested` |
| 利用者の「再開」「停止」 | — | — | `resumeRequested`・`stopRequested(manual)` |

割り込みの理由は、`AVAudioSession.InterruptionReason` を空白区間の理由（§6）に写す。

```swift
/// AVAudioSession のアダプタ。割り込みは iOS 27 の通知（無効化・再開の勧め）で受け取る
nonisolated final class SystemAudioSession: AudioSessionControlling {
    func microphonePermission() async -> MicrophonePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .undetermined
        @unknown default: .undetermined
        }
    }

    func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func configureAndActivate() async -> Int32? {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
            try session.setPrefersNoInterruptionsFromSystemAlerts(true)
            try session.setPrefersInterruptionOnRouteDisconnect(false)
            try await session.activate()
            return nil
        } catch {
            // OS の説明文は捨て、コードだけを返す（architecture.md §8）
            return Int32(truncatingIfNeeded: (error as NSError).code)
        }
    }

    func deactivate() async {
        do {
            try await AVAudioSession.sharedInstance().deactivate(options: [.notifyOthersOnDeactivation])
        } catch {
            // 無効化の失敗は録音の結果に影響しない。次の開始で設定し直す
            _ = error
        }
    }

    func currentRoute() async -> InputRouteKind {
        guard let port = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType else { return .other }
        switch port {
        case .builtInMic: return .builtInMic
        case .headsetMic, .lineIn: return .wired
        case .bluetoothHFP, .bluetoothLE: return .bluetooth
        case .usbAudio: return .usb
        default: return .other
        }
    }

    func events() -> AsyncStream<AudioSessionEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let center = NotificationCenter.default
            let inactive = center.addObserver(of: AVAudioSession.self, for: .didBecomeInactive) { message in
                // アプリ自身の無効化（停止の手順）は割り込みではない
                if case let .systemInterruption(context) = message.deactivationResult {
                    continuation.yield(.interruptionBegan(Self.reason(context.reason)))
                }
            }
            let resumption = center.addObserver(of: AVAudioSession.self, for: .resumptionRecommendation) { message in
                continuation.yield(.resumptionRecommended(shouldResume: message.recommendation == .shouldResume))
            }
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await note in center.notifications(named: AVAudioSession.routeChangeNotification) {
                            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                            continuation.yield(Self.routeEvent(raw.flatMap(AVAudioSession.RouteChangeReason.init)))
                        }
                    }
                    group.addTask {
                        for await _ in center.notifications(named: AVAudioSession.mediaServicesWereResetNotification) {
                            continuation.yield(.mediaServicesReset)
                        }
                    }
                    group.addTask {
                        for await _ in center.notifications(named: .AVAudioEngineConfigurationChange) {
                            continuation.yield(.configurationChanged)
                        }
                    }
                }
            }
            continuation.onTermination = { _ in
                center.removeObserver(inactive)
                center.removeObserver(resumption)
                task.cancel()
            }
        }
    }

    private static func reason(_ reason: AVAudioSession.InterruptionReason) -> GapReason {
        switch reason {
        case .builtInMicMuted: .builtInMicMuted
        case .routeDisconnected: .routeDisconnected
        default: .interruption
        }
    }

    private static func routeEvent(_ reason: AVAudioSession.RouteChangeReason?) -> AudioSessionEvent {
        switch reason {
        case .newDeviceAvailable: .routeChanged(.deviceAvailable)
        case .oldDeviceUnavailable: .routeChanged(.deviceUnavailable)
        // 使える入力がない場合は、再構築の中で検出する（§5）
        case .noSuitableRouteForCategory: .configurationChanged
        default: .routeChanged(.other)
        }
    }
}
```

- アプリターゲットは既定の分離が MainActor なので、型に `nonisolated` を付けて MainActor に縛られないようにする（[architecture.md](architecture.md) §7.1）。このコードは iOS 27.2 SDK に対してビルドできることを確かめた（§11.3）。
- 事象の列は取りこぼさない（`bufferingPolicy: .unbounded`）。事象は数秒に 1 回程度しか起きず、貯まり続けることはない。
- **事象を受け取った時刻は、`RecordingService` が事象を受け取った直後に、単調時計と壁時計の両方で読んで事象に持たせる**（`EventTime`）。排出や確定を終えた後の時刻を使わない（基本設計 §5.1）。

### 3.4 開始と停止の手順

`RecordingService.start(consent:title:lowSpaceAcknowledged:)` が、基本設計 §4 の順に行う。途中で失敗したら、そこで止めて `RecordingStartFailure`（[architecture.md](architecture.md) §8.1）を返す。

| 順 | 処理 | 失敗の分類 |
| --- | --- | --- |
| 1 | 同意確認の値を受け取る（§2）。開始までの時間の計測を始める（単調時計） | — |
| 2 | 録音セッションが `idle` であることを確かめる（FR-REC-07） | `alreadyRecording` |
| 3 | マイクの権限を確かめる。未決定なら要求する | `microphoneDenied` |
| 4 | 空き容量を確かめる（[storage.md](storage.md) §7）。段階 2 で `lowSpaceAcknowledged` が偽なら、確認を求めて止める | —（画面が確認を出して呼び直す） |
| 5 | 会議を作る（会議 ID の発番、ディレクトリ、`meeting.json`、DB の行。状態 `recording`、`consentConfirmedAt`） | `meetingCreationFailed` |
| 6 | 実行中の文字起こしがあれば中止を指示する（`suspendForRecording()`。[transcription.md](transcription.md) §8.3）。**停止の確認を待たず**、続けて手順 7 へ進む（基本設計 §4 の手順 6。停止を確かめられない実行があることを理由に録音を拒否・延期しない） | — |
| 7 | 事象 `startRequested` を状態遷移へ渡す。副作用 `beginCapture` が、セッションの有効化 → 入力の開始 → 取り出しの開始を行う | `sessionActivationFailed`・`inputStartFailed` |
| 8 | 最初のバッファが届いたら `capturing` になり、手順 1 からの時間を記録する（NFR-PRF-02） | `firstBufferTimedOut`（上限 3 秒・設計値） |

- 手順 5 より後で失敗し、音声が 1 サンプルもなければ、その会議を削除する（副作用 `discardMeetingIfEmpty`）。
- 手順 7 より後で失敗した場合は、入力を止め、セッションを無効化する（§5 の表の `startFailed` の行）。録音していない間にマイクを開いたままにしない（SEC-PRV-02）。
- 時間切れは、注入した `Scheduler`（[architecture.md](architecture.md) §6.2）で待ち、事象 `startFailed` として届ける。すでに `capturing` になっていれば、世代が合わないので捨てられる。
- 停止は、事象 `stopRequested(理由)` を渡すだけである。順序（入力を止める → 排出 → 末尾の Chunk の確定 → 空白区間を閉じる → 会議を `stop_requested` にする）は §5 の副作用の並びで決まる。

---

## 4. 録音パイプライン

満たす要件: FR-REC-01〜04・06、NFR-PRF-01、NFR-REL-04、INV-07・08 ／ 決定: BD-REC-01〜03

### 4.1 リングバッファ

書き手（音声コールバック）と読み手（録音パイプライン）が、それぞれ自分の側のカウンタだけを進める。カウンタは `Synchronization.Atomic` で持ち、ロックもメモリ確保も使わない（BD-REC-02）。

```swift
/// read の結果
public enum RingRead: Equatable, Sendable {
    /// frames フレームを取り出した。captureHostTime は、そのリングバッファ（開始ごとに作る。§5.4 の①）から最初に
    /// 取り出したときだけ付く（最初に受け付けたフレームのホスト時刻と、それが届いた時刻で代えた値かの印）
    case frames(Int, captureHostTime: CaptureHostTime?)
    case overrun(droppedFrames: Int)
    case empty
}

/// 最初に受け付けたフレームのホスト時刻（§4.1 の「取り込みの時刻」）
public struct CaptureHostTime: Equatable, Sendable {
    public var hostTime: UInt64
    /// true なら AVAudioTime のホスト時刻が無効で、バッファが tap に届いた時刻で代えた（取り込みの時刻の上限にすぎない）
    public var isArrival: Bool
}

public final class CaptureRingBuffer: CaptureSink, @unchecked Sendable {
    private struct OverrunRecord {
        var position = 0
        var frames = 0
    }

    public let channelCount: Int
    public let capacityFrames: Int
    private let recordCapacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let records: UnsafeMutablePointer<OverrunRecord>
    /// 受け付けたフレームの累積。書き手だけが進める
    private let writtenFrames = Atomic<Int>(0)
    /// 取り出したフレームの累積。読み手だけが進める
    private let readFrames = Atomic<Int>(0)
    private let recordsWritten = Atomic<Int>(0)
    private let recordsRead = Atomic<Int>(0)
    /// 落としたフレームの累積（計測用）
    private let droppedTotal = Atomic<Int>(0)
    /// 最初に受け付けたフレームのホスト時刻（0 は未記録）と、届いた時刻で代えたかの印。書き手が 1 回だけ書き、
    /// endWrite の releasing で公開する
    private let captureHostTime = Atomic<UInt64>(0)
    private let captureHostTimeIsArrival = Atomic<Bool>(false)
    // 書き手だけが触る値: 最初のフレームの時刻を記録したか
    private var captureHostTimeRecorded = false
    // 読み手だけが触る値: 最初のフレームとともに時刻を渡したか
    private var captureHostTimeDelivered = false
    // 書き手だけが触る値（入力を止めた後に限り、読み手が takeTrailingOverrun で読む）
    private var pendingFrames = 0
    private var openDropPosition = 0
    private var openDropFrames = 0

    // （初期化と解放は省略。容量は sample rate × 秒数のフレームで、作成時に確保する）

    // MARK: 書き手（音声コールバック）

    public func beginWrite(frames: Int, hostTime: UInt64, hostTimeIsArrival: Bool) -> Bool {
        let written = writtenFrames.load(ordering: .relaxed)
        let free = capacityFrames - (written - readFrames.load(ordering: .acquiring))
        // 空きが足りない、または開いているあふれを記録列へ出せない間は、受け付けずに数える
        guard frames > 0, frames <= free, publishOpenDrop() else {
            if openDropFrames == 0 {
                openDropPosition = written
            }
            openDropFrames += max(0, frames)
            droppedTotal.add(max(0, frames), ordering: .relaxed)
            return false
        }
        // 最初に受け付けたフレームの時刻だけを記録する（後のバッファで上書きしない）
        if !captureHostTimeRecorded {
            captureHostTime.store(hostTime, ordering: .relaxed)
            captureHostTimeIsArrival.store(hostTimeIsArrival, ordering: .relaxed)
            captureHostTimeRecorded = true
        }
        pendingFrames = frames
        return true
    }

    public func writeChannel(_ channel: Int, _ samples: UnsafeBufferPointer<Float>) {
        guard channel >= 0, channel < channelCount, samples.count >= pendingFrames else { return }
        let written = writtenFrames.load(ordering: .relaxed)
        for index in 0 ..< pendingFrames {
            storage[((written + index) % capacityFrames) * channelCount + channel] = samples[index]
        }
    }

    public func endWrite() {
        writtenFrames.add(pendingFrames, ordering: .releasing)
        pendingFrames = 0
    }

    /// 連続するあふれを 1 組にして記録列へ出す。記録列が満杯なら false
    private func publishOpenDrop() -> Bool {
        guard openDropFrames > 0 else { return true }
        let count = recordsWritten.load(ordering: .relaxed)
        guard count - recordsRead.load(ordering: .acquiring) < recordCapacity else { return false }
        records[count % recordCapacity] = OverrunRecord(position: openDropPosition, frames: openDropFrames)
        recordsWritten.add(1, ordering: .releasing)
        openDropFrames = 0
        return true
    }

    // MARK: 読み手（録音パイプライン）

    /// インターリーブしたフレームを destination へ取り出す。あふれの記録の位置では、音声より先に記録を返す
    public func read(into destination: UnsafeMutableBufferPointer<Float>) -> RingRead {
        let read = readFrames.load(ordering: .relaxed)
        var limit = writtenFrames.load(ordering: .acquiring) - read
        let recordIndex = recordsRead.load(ordering: .relaxed)
        if recordIndex < recordsWritten.load(ordering: .acquiring) {
            let record = records[recordIndex % recordCapacity]
            if record.position <= read {
                recordsRead.add(1, ordering: .releasing)
                return .overrun(droppedFrames: record.frames)
            }
            limit = min(limit, record.position - read)
        }
        let frames = min(limit, destination.count / channelCount)
        guard frames > 0 else { return .empty }
        for index in 0 ..< frames * channelCount {
            let frame = (read + index / channelCount) % capacityFrames
            destination[index] = storage[frame * channelCount + index % channelCount]
        }
        readFrames.add(frames, ordering: .releasing)
        // 最初に取り出すフレームにだけ取り込みの時刻を付ける（writtenFrames を acquiring で読んだ後なので、記録が見える）
        var hostTime: CaptureHostTime?
        if !captureHostTimeDelivered {
            captureHostTimeDelivered = true
            let recorded = captureHostTime.load(ordering: .relaxed)
            let isArrival = captureHostTimeIsArrival.load(ordering: .relaxed)
            hostTime = recorded == 0 ? nil : CaptureHostTime(hostTime: recorded, isArrival: isArrival)
        }
        return .frames(frames, captureHostTime: hostTime)
    }

    /// 入力を止めて tap を外し、read が empty を返した後にだけ呼ぶ。記録列へ出していない末尾のあふれを返す
    public func takeTrailingOverrun() -> Int {
        let frames = openDropFrames
        openDropFrames = 0
        return frames
    }
}
```

| 項目 | 決めたこと | 理由 |
| --- | --- | --- |
| 原子操作の方法 | `Synchronization` の `Atomic<Int>`（iOS 18 以降）。相手の側のカウンタは `acquiring` で読み、自分の側は `releasing` で進める | 標準ライブラリだけで書ける。相手が公開した分のデータは、カウンタを読んだ時点で見える |
| 中身 | ネイティブの sample rate・チャンネル数のまま、Float32 をフレーム単位に並べて持つ | コールバックの処理をコピーだけにする。モノラル化と変換は読み手の側で行う |
| 容量 | 5 秒分（48 kHz・1 チャンネルで 240,000 フレーム、約 0.9 MiB） | 取り出しの合図（100 ms）が大きく遅れても落とさない |
| あふれ | 書き込まずに、落とした位置（それまでに受け付けたフレームの累積）とフレーム数を組にする。**連続するあふれは 1 組にまとめる** | 基本設計 §2 |
| あふれの記録列 | 64 組を事前に確保する。組は、次に書き込みが成功する直前に記録列へ出す | 書き込めたフレームと同じ順序で読み手に渡る |
| 記録列が満杯のとき | **空きがあっても音声を受け付けず、開いている組にフレーム数を足し続ける** | 記録を失うと、空白区間の位置が狂う。記録列が満杯になるのは読み手が長く止まっているときだけで、失う音声は増えるが、位置は正しいままになる |
| 形式が変わったとき | 新しい形式で作り直す（再構築の中で、古い方を空にしてから。§5） | 容量とチャンネル数が形式で決まるため |

- 読み手は、あふれの組の位置より先を読まない。位置に着いたら、音声より先に `.overrun` を返す。未処理の音声が残る間に複数回あふれても、各空白区間は音声の間の正しい位置に入る（確かめた例は §11.3）。
- 入力を止めた後、記録列へ出していない末尾のあふれは `takeTrailingOverrun()` で読む。
- **取り込みの時刻:** tap は、届いたバッファの `AVAudioTime` のホスト時刻を `beginWrite(frames:hostTime:hostTimeIsArrival:)` に渡す（無効なときは下の太字）。書き手は、最初に受け付けたフレームのホスト時刻と印だけを `Atomic` に 1 回記録する（ロック・メモリ確保を使わない。リングバッファは入力の開始（§5.3 の `beginCapture`・`restart` の②）ごとに作るので、開始ごとに 1 回になる）。読み手は、最初のフレームを取り出す `read` の結果 `.frames(n, captureHostTime:)` で、この時刻をそのフレームとともに受け取る（以後の取り出しでは `nil`）。ホスト時刻を単調時計の値に直すのは読み手の側（録音パイプライン）で、コールバックの中では直さない。**直し方は実装で決める**（ホスト時刻はスリープ中に進まない時計なので、取り込みの直後に両方の時計を読んで差を足すなど。§14）。**ホスト時刻が無効なとき**（`isHostTimeValid` が偽）は、tap がコールバックの入口で `mach_absolute_time()` を読み（AVAudioTime のホスト時刻と同じ時計。読むだけで、直さない）、その値を `hostTimeIsArrival: true` とともに渡す。これはバッファが届いた時刻で、取り込みの時刻の上限にすぎない（取り込みより遅い）。取り出した時刻では代えない（取り出しは合図の周期だけ遅れ、停止の境目を越えうる）。読み手は `.frames(n, captureHostTime:)` の `isArrival` でこの場合を見分け、計測値に記録する。§5.3 の `restart` では次のように扱う: ①空白区間を閉じる時刻（④）には、届いた時刻を単調時計に直した値を使う（その分だけ空白区間が長くなる）。②**途中の停止の境目には時刻を使わない。** 届いた時刻は取り込みの時刻より遅いので、停止時刻と比べると、停止の前に取り込み、停止の後に届いた・取り出したバッファを停止の後のものとして捨てる。そこで、そのリングバッファ（`isArrival` が true）のサンプルは、入力を止める前に `beginWrite` が受け付けたものをすべて残す（停止の要求から入力を止めるまでに取り込んだ音声も入りうるが、見分けられないので Recording-First で残す側に倒す。計測値に記録する）。入力を止めた後は tap が呼ばれないので、リングバッファに残る分が境目になる。③そのとき空白区間は、残したサンプルの最初の届いた時刻と停止時刻の早い方で閉じる。空白区間を閉じる時刻（`restart` の④）はこの値を使い、取り出した時刻を使わない。④**重なりの扱い:** ①・③で届いた時刻（停止時刻で閉じた場合を除く）を使って閉じた空白区間は、閉じた時刻が取り込みの時刻の上限にすぎないので、空白区間の終わりと、`restart` の⑤で渡すサンプルの始まりが、時間軸の上で重なりうる（重なりの長さは、最初のバッファの取り込みから届くまでの遅れの分で、分からない）。この重なりを解消する規則（空白区間を縮める・サンプルを捨てる）は本書では決めない（サンプルは Recording-First で残し、閉じる時刻は上のとおり）。そのかわり、録音パイプラインはメモリ上の空白区間の一覧でその空白区間に印 `endIsArrivalBound` を true で付け、閉じた空白区間の保存（§5.3 の `restart` の④・`closeGapUnresumed` と同じ保存。[storage.md](storage.md) §5 の「空白区間を開く・閉じる」）で長さとともに渡して残し（[storage.md](storage.md) §3.1 の `GapRecord`。DB の `recording_gaps.end_is_arrival_bound`）、長さと閉じた時刻が上限で、実際より長い・遅いことがあることを記録する。表示と書き出しは、この空白区間の長さと、その後の会議時刻（`AudioTimeline` で空白区間の長さを足して求める時刻。[architecture.md](architecture.md) §4）を、正確な時刻として示さない（[ui.md](ui.md) §4.4、[export.md](export.md) §4.2・§8）。
- `@unchecked Sendable` を付けるのは、書き手と読み手の分担を型で表せないためである。**書き手の 3 つの関数に、ロック・メモリ確保・ログ・actor の呼び出しを足さない**（§10 の NS-R-02）。

### 4.2 入力の tap

```swift
public actor EngineAudioInput: AudioInput {
    private var engine: AVAudioEngine?
    /// 開いている入力の世代。close・isClosed は、この世代のものだけを対象にする（§5.4）
    private var generation: Generation?

    // （prepare・close・isClosed は省略。prepare はエンジンを作り直し、入力ノードの形式を読んで世代を記録する。
    //   close は nonisolated で、開く呼び出しの完了を待たずに、その世代の停止と取り外しを予約する）

    public func start(generation: Generation, sink: any CaptureSink) throws(AudioInputFailure) {
        guard let engine, self.generation == generation else { throw .noInputAvailable }
        let node = engine.inputNode
        let native = node.outputFormat(forBus: 0)
        let channels = Int(native.channelCount)
        // バッファ長は要求値で、届く長さは毎回読む（一定と仮定しない）
        let requested = AVAudioFrameCount(native.sampleRate / 10)
        do {
            try node.installAudioTap(onBus: 0, bufferSize: requested, format: nil) { buffer, when in
                // ホスト時刻は読むだけ（単調時計への直しはコールバックの外。§4.1 の「取り込みの時刻」）
                // 無効なら、届いた時刻（同じホスト時計）を読んで印を付ける。取り出した時刻では代えない
                let valid = when.isHostTimeValid
                let hostTime = valid ? when.hostTime : mach_absolute_time()
                Self.copy(buffer, hostTime: hostTime, hostTimeIsArrival: !valid, channels: channels, to: sink)
            }
            engine.prepare()
            try engine.start()
        } catch {
            node.removeTap(onBus: 0)
            self.engine = nil
            // OS の説明文は捨て、コードだけを残す（architecture.md §8）
            throw .engineStartFailed(osCode: Int32(truncatingIfNeeded: (error as NSError).code))
        }
    }

    public func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    /// コールバックの中の処理はこの関数だけ。コピーとカウンタの更新しかしない（NFR-PRF-01）
    private static func copy(
        _ buffer: AVReadOnlyAudioPCMBuffer, hostTime: UInt64, hostTimeIsArrival: Bool, channels: Int, to sink: any CaptureSink
    ) {
        guard sink.beginWrite(frames: buffer.frameLength, hostTime: hostTime, hostTimeIsArrival: hostTimeIsArrival) else { return }
        for channel in 0 ..< channels {
            if case let .float(span) = buffer.channelData(channel) {
                span.withUnsafeBufferPointer { sink.writeChannel(channel, $0) }
            }
        }
        sink.endWrite()
    }
}
```

- **開始のたびに `AVAudioEngine` を作り直す。** 経路の変更・メディアサービスのリセットの後も同じ手順で済み、古いエンジンの状態を引き継がない。
- tap のバッファ長は要求値で 100 ms（SDK の説明では、受け付ける範囲は 100〜400 ms）。届く長さは毎回 `frameLength` を読む。
- tap に形式を渡さない（`format: nil`）。入力ノードのネイティブ形式のまま受け取る（BD-REC-01）。
- コールバックの中の処理は `copy` の 1 つの関数に閉じ込める。チャンネル数は開始時に読んでおき、コールバックの中で形式のオブジェクトに触れない。

### 4.3 取り出しと変換

取り出しは録音パイプライン（actor。[architecture.md](architecture.md) §7.2）が行う。合図のたび、または排出の指示で、次を繰り返す。

| 順 | 処理 |
| --- | --- |
| 1 | リングバッファから取り出す（事前に確保した作業用の配列へ。最大 0.5 秒分ずつ） |
| 2 | `.frames(n, captureHostTime:)` なら、全チャンネルの平均でモノラルにし、変換器へ渡す。出てきた 16 kHz・Int16 のサンプルを手順 4 へ |
| 3 | `.overrun(d)` なら、変換器の残りを吐き出して手順 4 へ渡し、変換器を作り直す。その位置（Chunk の組み立ての累積サンプル数）に、長さ `d × 1000 ÷ sample rate`（ms。切り捨て）の空白区間（理由 `overrun`）を開いてすぐ閉じる（§6）。**空白区間がすでに開いている間（再開の途中。手順 4 でサンプルを保持している間）は、新しい空白区間を開かない**（§6 の「同時に開く数」）。あふれ（落としたフレーム数と、保持したサンプルの中の位置）を保持したサンプルと並べて記録し、開いている空白区間を閉じて保持したサンプルを Chunk の組み立てへ渡すとき（§5.3 の `restart` の⑤）に、その位置で開いてすぐ閉じる。保持したサンプルを捨てる場合（`discardHeldSamples`・`abortRestart`）は、記録したあふれも捨て、落としたフレーム数をログ `ring_overrun` に残す |
| 4 | 受け取ったサンプルを、入力レベルの計算（§4.6）と Chunk の組み立て（§4.4）へ渡す。空白区間が開いている間（再開の途中）は渡さずに保持する（§5 の `restart`） |
| 5 | `.empty` になったら終える |

```swift
public final class StreamConverter {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let ratio: Double

    public init?(inputSampleRate: Int) {
        let rate = Double(inputSampleRate)
        let target = Double(AudioConstants.sampleRate)
        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: target, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output)
        else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        self.converter = converter
        inputFormat = input
        outputFormat = output
        ratio = target / rate
    }

    // （convert は、渡したサンプルからその時点で出せる分を返す。flush は残りを吐き出す）
}
```

| 項目 | 決めたこと | 理由 |
| --- | --- | --- |
| モノラル化 | 取り出しの段で、全チャンネルの平均を取る（変換器の機能は使わない） | 結果が決まっていて、単体テストで数値を確かめられる |
| 変換器の設定 | 品質は `AVAudioQuality.max`、方式は `AVSampleRateConverterAlgorithm_Mastering` | 「最高品質の設定」（BD-REC-03）。Mac 上の測定で TST-AUD-02 を満たした（§11.3） |
| 入力が足りないとき | 変換器へ「今はデータがない」と答える。残りは変換器の中に残り、次の取り出しで出てくる | 取り出しの大きさによらず、出力が同じになる |
| 吐き出し | 「入力の終わり」と答えて残りを受け取る。**吐き出した変換器は使わず、次の開始で作り直す** | 入力の形式ごとに変換器を 1 つ持つ（基本設計 §2）。旧形式のサンプルを新しい変換器に渡さない |
| 時刻 | 変換器が出したサンプルの数だけで数える（INV-08）。入力のフレーム数から計算しない | 変換の遅れ・端数で狂わない |

**形式が変わるときの手順**（基本設計 §5.1 の再構築の①〜④）: ①入力を止めて tap を外す → ②リングバッファを空になるまで取り出す（末尾のあふれを含む） → ③変換器を吐き出す → ④入力を作り直して形式を読み、新しい形式でリングバッファと変換器を作って開始する。①〜③が副作用 `stopInput`・`drainAndFlush`、④が `restart` である（§5）。

### 4.4 Chunk の組み立て

```swift
/// 確定する Chunk の中身（16 kHz・Int16・モノラル）
public struct AssembledChunk: Equatable, Sendable {
    public let sequence: ChunkSequence
    /// 録音開始からの累積サンプル番号（空白区間を含まない）
    public let startSample: Int64
    public let samples: [Int16]
}

public enum AssemblyStep: Equatable, Sendable {
    /// 組み立て中の Chunk の書きかけファイルへ追記する
    case append(sequence: ChunkSequence, startSample: Int64, samples: [Int16])
    /// 組み立て中の Chunk を確定する
    case seal(AssembledChunk)
    /// 連番の上限（999,999）を超えた。これ以上は組み立てられない
    case sequenceExhausted
}

/// Chunk の組み立て（純粋ロジック。FR-REC-01・03、TST-AUD-03）。
/// 入力の区切り方によらず、確定の要求がない限り各 Chunk はちょうど chunkSamples になる
public struct ChunkAssembler: Equatable, Sendable {
    public let chunkSamples: Int
    /// 受け取ったサンプルの累積（次に来るサンプルの番号）
    public private(set) var totalSamples: Int64 = 0
    public private(set) var nextSequence = 0
    private var pending: [Int16] = []

    public init(chunkSamples: Int = AudioConstants.chunkSamples) {
        self.chunkSamples = max(1, chunkSamples)
        pending.reserveCapacity(self.chunkSamples)
    }

    /// 組み立て中のサンプル数
    public var pendingCount: Int {
        pending.count
    }

    public mutating func append(_ samples: [Int16]) -> [AssemblyStep] {
        var steps: [AssemblyStep] = []
        var offset = 0
        while offset < samples.count {
            guard let sequence = ChunkSequence(nextSequence) else {
                steps.append(.sequenceExhausted)
                return steps
            }
            let take = min(chunkSamples - pending.count, samples.count - offset)
            let slice = Array(samples[offset ..< offset + take])
            let start = totalSamples - Int64(pending.count)
            steps.append(.append(sequence: sequence, startSample: start, samples: slice))
            pending += slice
            totalSamples += Int64(take)
            offset += take
            if pending.count == chunkSamples, let chunk = sealPartial() {
                steps.append(.seal(chunk))
            }
        }
        return steps
    }

    /// 停止・割り込みで、その時点までを短い Chunk にする。0 サンプルなら nil（Chunk を作らない）
    public mutating func sealPartial() -> AssembledChunk? {
        guard !pending.isEmpty, let sequence = ChunkSequence(nextSequence) else { return nil }
        let chunk = AssembledChunk(sequence: sequence, startSample: totalSamples - Int64(pending.count), samples: pending)
        pending.removeAll(keepingCapacity: true)
        nextSequence += 1
        return chunk
    }
}
```

- `append` の手順（`.append` は書きかけファイルへの追記、`.seal` は確定）を、録音パイプラインがそのまま保存（[storage.md](storage.md) §4）へ渡す。組み立て中の PCM は `pending` に持ち、確定のときに全体を渡す（ハッシュの計算と、書き込み失敗時の保持に使う）。渡すときに、録音パイプラインは Chunk ごとに `appendPart` を呼ぶ順に 0 から番号（`appendNumber`）を付け、`seal` にはその Chunk で最後に `appendPart` を呼んだ番号（`lastAppendNumber`。呼ばなかった番号を含めない。1 つも呼んでいなければ `nil`）を渡す。メモリに保持した Chunk の確定の再試行でも同じ値を渡す（[storage.md](storage.md) §4.4 の「追記と確定の順序」。確定を受け付けた後に届いた追記は `.part` に書かれない）。
- 0 サンプルの Chunk は作らない（`sealPartial` が `nil` を返す）。
- 連番が上限（999,999。約 347 日分）を超えたら `.sequenceExhausted` を返す。録音パイプラインは、書き込み先がなくなった場合と同じく停止を要求する（停止理由 `disk_full`）。実用上は届かない。

### 4.5 WAV ヘッダ

```swift
/// 16 kHz・16 bit・モノラルの PCM の WAV ヘッダ（44 バイト。FR-REC-01）
public enum WAVHeader {
    public static let byteCount = AudioConstants.wavHeaderBytes

    /// 確定した Chunk のヘッダ。sampleCount は 1〜480,000
    public static func encode(sampleCount: Int) -> [UInt8] {
        let dataBytes = UInt32(sampleCount * AudioConstants.bytesPerSample)
        let byteRate = UInt32(AudioConstants.sampleRate * AudioConstants.bytesPerSample)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteCount)
        bytes += Array("RIFF".utf8) + littleEndian(36 + dataBytes)
        bytes += Array("WAVE".utf8) + Array("fmt ".utf8) + littleEndian(UInt32(16))
        bytes += littleEndian(UInt16(1)) + littleEndian(UInt16(1))
        bytes += littleEndian(UInt32(AudioConstants.sampleRate)) + littleEndian(byteRate)
        bytes += littleEndian(UInt16(AudioConstants.bytesPerSample)) + littleEndian(UInt16(16))
        bytes += Array("data".utf8) + littleEndian(dataBytes)
        return bytes
    }

    /// 書きかけファイルの仮のヘッダ。data の大きさを 0 にしておく（正式な Chunk の検証には通らない）
    public static func provisional() -> [UInt8] {
        encode(sampleCount: 0)
    }

    /// 13 項目と、ファイルの大きさとの整合を検証する。通ればサンプル数を返す
    public static func validate(header: [UInt8], fileSize: Int64) -> Result<Int, WAVHeaderIssue> {
        guard header.count >= byteCount, fileSize >= Int64(byteCount) else { return .failure(.tooShort) }
        let signatures = text(header, 0) == "RIFF" && text(header, 8) == "WAVE"
        guard signatures, text(header, 12) == "fmt ", text(header, 36) == "data" else {
            return .failure(.badSignature)
        }
        let pcm = uint32(header, 16) == 16 && uint16(header, 20) == 1 && uint16(header, 22) == 1
        let rate = uint32(header, 24) == 16000 && uint32(header, 28) == 32000
        guard pcm, rate, uint16(header, 32) == 2, uint16(header, 34) == 16 else {
            return .failure(.unsupportedFormat)
        }
        let dataBytes = Int64(uint32(header, 40))
        let sizes = Int64(uint32(header, 4)) == 36 + dataBytes && fileSize == Int64(byteCount) + dataBytes
        guard sizes, dataBytes % 2 == 0 else { return .failure(.sizeMismatch) }
        guard dataBytes > 0 else { return .failure(.emptyData) }
        // Chunk の上限（480,000 サンプル）を超えるものは、登録の前に不正として扱う
        guard dataBytes / 2 <= Int64(AudioConstants.chunkSamples) else { return .failure(.sizeMismatch) }
        return .success(Int(dataBytes / 2))
    }

    // （リトルエンディアンの読み書きの補助関数は省略）
}
```

| 位置 | 項目 | 値 |
| --- | --- | --- |
| 0 | `RIFF` | 固定 |
| 4 | 全体の大きさ − 8 | 36 + data の大きさ |
| 8・12 | `WAVE`・`fmt ` | 固定 |
| 16 | fmt の大きさ | 16 |
| 20・22 | 形式・チャンネル数 | 1（PCM）・1 |
| 24・28 | sample rate・1 秒あたりのバイト数 | 16,000・32,000 |
| 32・34 | 1 フレームのバイト数・ビット数 | 2・16 |
| 36 | `data` | 固定 |
| 40 | data の大きさ | サンプル数 × 2 |

- 検証は 13 項目と、ファイルの大きさとの一致を見る（SEC-INT-02）。通らないファイルは文字起こしに渡さない。
- 書きかけファイルの仮のヘッダは data の大きさを 0 にする。正式な Chunk の検証には通らない（`emptyData`）ので、書きかけを誤って Chunk として扱うことがない。

### 4.6 簡易 VAD と入力レベル

```swift
/// 簡易 VAD の設計値（初期値。基本設計 §7）
public struct VADTuning: Equatable, Sendable {
    /// 1 フレームのサンプル数（160 = 10 ms）
    public var frameSamples = 160
    /// 0 に写す下限（dBFS）
    public var floorDecibels = -60.0
    /// 有声とみなすレベル（0〜1）
    public var threshold = 0.15
    /// 有声の後も有声として扱うフレーム数（20 = 200 ms）
    public var hangoverFrames = 20
    /// hasVoice にする有声フレーム数の下限（10 = 100 ms）
    public var minimumVoicedFrames = 10

    public init() {}
}
```

| 項目 | 定義 |
| --- | --- |
| レベル（0〜1） | 10 ms（160 サンプル）ごとの RMS を dBFS にし、−60 dBFS 以下を 0、0 dBFS を 1 に直線で写す |
| 有声 | レベルが 0.15（−51 dBFS）以上のフレーム。有声の後の 200 ms も有声として数える（ハングオーバー） |
| `vadScore` | Chunk の中の有声フレームの割合（0〜1） |
| `hasVoice` | ハングオーバーを除いた有声フレームが 10 以上（100 ms 以上） |
| 入力レベル（画面用） | 取り出した直近のブロックのレベル（同じ写し方） |

Minutes P1 §3.2 の方式（RMS の対数・しきい値・ハングオーバー）に合わせたが、参照元のリポジトリが手元にないため、数値は本書で定めた設計値である（§14）。MVP では表示と記録にだけ使い、音声を捨てる判断には使わない（INV-07）。

---

## 5. 録音セッションの状態遷移

満たす要件: FR-INT-01〜05、FR-REC-07、NFR-REL-05、SEC-PRV-02、TST-GEN-05・06 ／ 決定: BD-REC-04・05、BD-ARC-01

### 5.1 状態と段

基本設計 §5 の 6 つの状態を、処理の段で 9 つに分ける。画面と Live Activity に出すのは 6 つの状態だけである。

| 段（`RecordingPhase`） | 状態 | 意味 |
| --- | --- | --- |
| `idle` | `idle` | 録音していない |
| `preparing` | `preparing` | 入力を開始し、最初のバッファを待っている |
| `capturing` | `capturing` | 録音中 |
| `interrupted_draining` | `interrupted` | 割り込みの開始の処理中（排出・短い Chunk の確定・空白区間の開設） |
| `interrupted_waiting` | `interrupted` | 再開の許可、または利用者の操作を待っている |
| `interrupted_resuming` | `interrupted` | 再開の処理中 |
| `rebuilding_draining` | `rebuilding` | 再構築の前半（入力の停止・排出・変換器の吐き出し） |
| `rebuilding_restarting` | `rebuilding` | 再構築の後半（入力の作り直し） |
| `stopping` | `stopping` | 停止の処理中 |

```swift
/// 再開の一連のうち、どこで失敗したか
public enum RestartStep: String, Sendable, CaseIterable, LogSymbolSource {
    case activateSession = "activate_session"
    case startInput = "start_input"
    case cancelNotice = "cancel_notice"
    case closeGap = "close_gap"
}

public enum RecordingEvent: Equatable, Sendable {
    /// 同意確認・権限・会議の作成を終えた開始要求
    case startRequested
    case firstBufferArrived(Generation)
    case startFailed(Generation, RecordingStartFailure)
    case interruptionBegan(GapReason, EventTime)
    /// 前面への復帰・利用者の「再開」
    case resumeRequested
    /// OS の再開の勧め（resumptionRecommendation の shouldResume）。録音中（capturing）に届いたものだけを、
    /// 終了の通知が開始より先に届いた場合として短い間だけ覚える（§5.2）。ほかの段では resumeRequested と同じに扱う
    case resumptionRecommended(EventTime)
    /// OS が再開を勧めなかった
    case resumeDenied
    case configurationChanged(EventTime)
    case mediaServicesReset(EventTime)
    /// 入力の構成が変わらない経路の変更
    case routeChanged(RouteEventReason)
    case drainCompleted(Generation)
    case restartSucceeded(Generation)
    case restartFailed(Generation, RestartStep)
    case noInputFound(Generation)
    case stopRequested(StopReason)
    case stopCompleted(Generation)
}

/// サービスが順に実行する副作用の指示。reduce 自身は何も実行しない（BD-ARC-01）
public enum RecordingEffect: Equatable, Sendable {
    /// セッションを設定して有効化し、入力を開始する。最初のバッファを上限つきで待つ
    case beginCapture(Generation)
    /// 入力を止めて tap を外す（止まっていれば何もしない）
    case stopInput
    /// リングバッファが空になるまで取り出し、変換器の残りを吐き出す
    case drainAndFlush
    /// 組み立て中の音声を短い Chunk として確定する（0 サンプルなら何もしない）
    case sealPartialChunk
    /// 同じ遷移の recordPendingInterruption の記録に、排出の完了の印を付けるよう依頼する（§5.4。完了は待たない）
    case markInterruptionDrained
    /// rebuildGap: 再構築の始まりで開く空白区間なら、その識別子（再構築で進めた世代。rebuilding_draining の間は世代が
    /// 進まないので、その段の世代と同じ）。保存の actor が割り込みの記録の関連付けに使う。それ以外は nil
    case openGap(GapReason, EventTime, rebuildGap: Generation?)
    /// 開いている空白区間があれば、再開しなかったものとして閉じる
    case closeGapUnresumed
    /// 再開の一連: 有効化 → 入力の開始 → 通知の取り消し → 空白区間を閉じる → 保持したサンプルを渡す
    case restart(Generation)
    /// 再開した入力を止め、保持したサンプルを捨て、セッションを無効化する
    case abortRestart(scheduleNotice: Bool)
    case scheduleNotice
    /// 割り込みの記録（pendingInterruptions に足す）の永続化を依頼する。完了は待たない（§5.4 の「割り込みの記録」）
    /// rebuildGap: rebuilding_draining の割り込みなら、関連付ける再構築の空白区間の識別子（openGap の rebuildGap と同じ値）
    case recordPendingInterruption(GapReason, EventTime, rebuildGap: Generation?)
    case discardHeldSamples
    case deactivateSession
    case discardMeetingIfEmpty
    case recordRoute(RouteEventReason)
    case recordStartLatency
    case report(RecordingIssue)
    case reportStartFailure(RecordingStartFailure)
    /// 会議を stop_requested にする（会議の状態遷移へ渡す。architecture.md §5）
    case submitMeetingStop(StopReason)
    /// 前の指示をすべて実行し終えたら、この事象を自分に届ける
    case post(RecordingEvent)
}

/// 録音セッションの状態と、遷移の判断に要る最小の文脈
public struct RecordingSession: Equatable, Sendable {
    public var phase = RecordingPhase.idle
    public var generation = Generation()
    /// 割り込みの開始の処理中に届いた再開の要求（処理の完了まで保留する）
    public var resumeRequested = false
    /// 録音中（capturing・preparing）に届いた OS の再開の勧めの時刻。次の interruptionBegan が
    /// earlyResumptionWindowMs の内側なら、その割り込みの再開の要求として保留に移す。capturing・preparing を出る遷移で必ず消す
    public var earlyResumption: EventTime?
    /// 上の判定の窓（ms）。RecordingService が RecordingTuning.earlyResumptionWindowMs を渡して作る
    /// （設計値を事象に載せず、reduce を純粋関数のまま保つ。試験では小さい値で作る）
    public let earlyResumptionWindowMs: Int64
    /// 開いている空白区間の理由
    public var openGap: GapReason?
    /// 入力の開始の途中で届いた事象。開始に成功したら配り直す
    public var deferred: [RecordingEvent] = []

    public init(earlyResumptionWindowMs: Int64) {
        self.earlyResumptionWindowMs = earlyResumptionWindowMs
    }
}

public struct RecordingTransition: Equatable, Sendable {
    public let next: RecordingSession
    public let effects: [RecordingEffect]
}
```

### 5.2 遷移の表（全件）

**この表にない組み合わせと、世代の合わない完了は、すべて拒否する**（`reduce` が `nil` を返し、状態を変えない）。「世代+1」は、その遷移で世代を進めることを示す。完了の事象（`firstBufferArrived`・`startFailed`・`drainCompleted`・`restartSucceeded`・`restartFailed`・`noInputFound`・`stopCompleted`）は、現在の世代と一致するものだけを受け付ける。

| 段 | 事象 | 次の段 | 副作用の指示（順に実行する） |
| --- | --- | --- | --- |
| `idle` | `startRequested` | `preparing`（世代+1） | `beginCapture` |
| `preparing` | `firstBufferArrived` | `capturing` | `recordStartLatency` → `recordRoute(recording_started)` → 保留した事象を配り直す |
| `preparing` | `startFailed(分類)` | `idle` | `stopInput` → `deactivateSession` → `discardMeetingIfEmpty` → `reportStartFailure(分類)` |
| `preparing` | `interruptionBegan(理由, 時刻)` | `interrupted_draining`（世代+1。保留した事象を捨てる） | `scheduleNotice` → `recordPendingInterruption(理由, 時刻)` → `stopInput` → `drainAndFlush` → `sealPartialChunk` → `markInterruptionDrained` → `openGap(理由, 時刻)` → `post(drainCompleted)`。割り込みの記録の永続化は、排出より前に `recordPendingInterruption` で依頼する（`scheduleNotice` は理由と事象時刻を受け取らないので、記録を書けない。§5.4 の「割り込みの記録」）。`scheduleNotice` と `recordPendingInterruption` は先行の副作用（§5.3）で、事象を受け取ったその場で、この順に出す。**最初のバッファを待たない**（保留すると、最初のバッファの時間切れ（`startFailed`）で `discardMeetingIfEmpty` が会議を消してしまうため）。世代が進むので、遅れて届いた `firstBufferArrived`・`startFailed`（時間切れを含む）は拒否される。`stopInput` は、`preparing` の `stopRequested` の行と同じく、開く呼び出しが戻っていなくても §5.4 の②〜④を行う。排出するサンプルがなければ `drainAndFlush`・`sealPartialChunk` は何もせず、空白区間は位置 0 に開く。以後は `capturing` からの割り込みと同じで、`interrupted_waiting` で再開を待ち、`restart`（最初のバッファを前提にしない）で `capturing` へ進む。`earlyResumption` が窓の内側なら `resumeRequested` を真にする（`capturing` の行と同じ）。開始の遅れ（`recordStartLatency`）と `recording_started` の経路は記録しない（再開の `resumed` の経路が最初の経路の記録になる） |
| `preparing` | `configurationChanged`・`mediaServicesReset` | `preparing` | なし（事象を保留する） |
| `preparing` | `resumptionRecommended(時刻)` | `preparing` | なし（`earlyResumption` に時刻を覚える。`capturing` の行と同じ） |
| `preparing` | `resumeRequested` | `preparing` | なし（捨てる。割り込みは保留せずに上の行で `interrupted_draining` へ進むので、その後ろに並べる割り込みがない） |
| `preparing` | `resumeDenied` | `preparing`（`earlyResumption` を消す） | なし（覚えた再開の勧めを取り消す。`interrupted_draining` の `resumeDenied` が保留した再開の要求を取り消すのと同じ。消さないと、取り消された勧めが後の割り込みを自動で再開させる） |
| `preparing` | `stopRequested(理由)` | `stopping`（世代+1。保留した事象を捨てる） | `stopInput` → `deactivateSession` → `discardMeetingIfEmpty` → `post(stopCompleted)`。開始の取り消し（基本設計 §4 の「`preparing` 中の停止要求」）で、停止の並びにも会議の `stop_requested` にも進まず、停止理由を記録しない。`stopInput` の前に、その世代の閉鎖の印（§5.4 の①）を**必ず**立てる（開く呼び出しが戻ったかによらない）。組み立て中の音声（印の前に受け付けたサンプル）も確定せずに捨てるので、その世代のサンプルは Chunk に入らず、会議は音声のないものとして削除される。開く呼び出しが戻っていなければ、`stopInput` は戻るのを待たずに §5.4 の②〜④を行い、後で戻った入力・セッションを閉じる。世代が進むので、遅れて届いた `firstBufferArrived`・`startFailed` は拒否されて `capturing` へ進まない。`stopCompleted` まで `startRequested` を受け付けず、その後の新しい開始の入力を開く呼び出しも、§5.4 の②の入力の制御の直列キューに並ぶので、遅れて戻った呼び出しの停止と取り外しより先には実行されない |
| `capturing` | `interruptionBegan(理由, 時刻)` | `interrupted_draining`（世代+1） | `scheduleNotice` → `recordPendingInterruption(理由, 時刻)` → `stopInput` → `drainAndFlush` → `sealPartialChunk` → `markInterruptionDrained` → `openGap(理由, 時刻)` → `post(drainCompleted)`。`scheduleNotice` と `recordPendingInterruption` は先行の副作用（§5.3）で、事象を受け取ったその場で、この順に出す。`earlyResumption` があり、割り込みの時刻 − その時刻が `earlyResumptionWindowMs` 以内なら、`resumeRequested` を真にして入る（終了の通知が開始より先に届いた順序。排出の後の `drainCompleted` は保留ありの行で `interrupted_resuming` へ進む。基本設計 §13 の「終了が先に届く」）。窓の外なら捨てる。どちらでも `earlyResumption` を消す |
| `capturing` | `resumptionRecommended(時刻)` | `capturing` | なし（`earlyResumption` に時刻を覚える。同じ通知が続けて届けば新しい時刻で上書きする）。前面への復帰・利用者の「再開」（`resumeRequested`）は、これまでどおり受け付けない（覚えると、録音中に前面へ戻っただけで、後の割り込みが自動で再開してしまう） |
| `capturing` | `resumeDenied` | `capturing`（`earlyResumption` を消す） | なし（覚えた再開の勧めを取り消す。`preparing` の行と同じ） |
| `capturing` | `configurationChanged(時刻)` | `rebuilding_draining`（世代+1） | `scheduleNotice` → `stopInput` → `drainAndFlush` → `openGap(route_change, 時刻, 再構築の世代)` → `post(drainCompleted)`（再構築の世代 = この遷移で進めた世代。空白区間の識別子） |
| `capturing` | `mediaServicesReset(時刻)` | `rebuilding_draining`（世代+1） | `scheduleNotice` → `stopInput` → `drainAndFlush` → `openGap(media_reset, 時刻, 再構築の世代)` → `post(drainCompleted)`（同上） |
| `capturing` | `routeChanged(理由)` | `capturing` | `recordRoute(理由)` |
| `capturing` | `stopRequested(理由)` | `stopping`（世代+1） | 停止の並び（下） |
| `interrupted_draining` | `drainCompleted`（再開の要求が保留されていない） | `interrupted_waiting` | なし |
| `interrupted_draining` | `drainCompleted`（再開の要求が保留されている） | `interrupted_resuming`（世代+1） | `restart` |
| `interrupted_draining` | `resumeRequested`・`resumptionRecommended` | `interrupted_draining` | なし（再開の要求を保留する） |
| `interrupted_draining` | `resumeDenied` | `interrupted_draining`（保留した再開の要求を取り消す: `resumeRequested` を偽にする） | `report(interruptedNotResumed)`（取り消した後の `drainCompleted` は、保留のない行で `interrupted_waiting` へ進み、`restart` しない） |
| `interrupted_waiting` | `resumeDenied` | 変わらない | `report(interruptedNotResumed)` |
| `interrupted_draining`・`interrupted_waiting` | `configurationChanged`・`mediaServicesReset`・`routeChanged` | 変わらない | なし（再開のときに形式とセッションを読み直す） |
| `interrupted_draining`・`interrupted_waiting` | `stopRequested(理由)` | `stopping`（世代+1） | 停止の並び |
| `interrupted_waiting` | `resumeRequested`・`resumptionRecommended` | `interrupted_resuming`（世代+1） | `restart` |
| `interrupted_resuming` | `restartSucceeded` | `capturing` | `recordRoute(resumed)` → 保留した事象を配り直す |
| `interrupted_resuming` | `restartFailed(段)` | `interrupted_waiting` | `abortRestart(通知の予約: 段が cancel_notice・close_gap のときだけ)` → `report(interruptedNotResumed)` |
| `rebuilding_draining` | `drainCompleted` | `rebuilding_restarting`（世代+1） | `restart` |
| `rebuilding_draining` | `interruptionBegan(理由, 時刻)` | `interrupted_draining`（世代+1） | `scheduleNotice`（再構築の始まりの予約を同じ識別子で置き換える。§7。二重に予約しない） → `recordPendingInterruption(理由, 時刻, 再構築の世代)` → `stopInput` → `drainAndFlush` → `sealPartialChunk` → `markInterruptionDrained` → `post(drainCompleted)`。割り込みの記録の永続化は、`capturing` の行と同じく `stopInput` より前に依頼する。**`scheduleNotice` と `recordPendingInterruption` は先行の副作用（§5.3）で、再構築の始まりで並んだ `stopInput`・`drainAndFlush`・`openGap` の完了を待たずに、事象を受け取った時点で、この順に出す（予約を再構築の排出の後ろに回さない）。** 空白区間は新しく開かず、再構築の始まりの空白区間の理由（`route_change`・`media_reset`）のまま使う。割り込みの記録は、その空白区間に関連付ける。**関連付ける空白区間は、依頼に載せた再構築の世代（この段の現在の世代。`rebuilding_draining` の間は世代が進まないので、再構築の始まりの `openGap` に載せた値と同じ）で特定する。** 関連付けの判定は保存の actor が行う（その識別子の空白区間の保存が先に届いていれば、開いていても閉じていてもその場で、まだなら届いたときに同じメソッドの中で。§5.4 の「再構築の途中の割り込み」）。関連付けが済めば、起動時の復旧は別の空白区間を作らない。再構築の始まりの空白区間の保存が届く前に終了した場合は、関連付けのない `pendingInterruption` が残り、起動時の復旧がそれから空白区間を作る（§5.4 の同じ行） |
| `rebuilding_draining` | `configurationChanged`・`mediaServicesReset`・`routeChanged` | `rebuilding_draining` | なし |
| `rebuilding_draining` | `stopRequested(理由)` | `stopping`（世代+1） | 停止の並び |
| `rebuilding_restarting` | `restartSucceeded` | `capturing` | `recordRoute(configuration_changed または media_reset)` → 保留した事象を配り直す |
| `rebuilding_restarting` | `restartFailed(段)` | `interrupted_waiting` | `abortRestart(通知の予約: 段が cancel_notice・close_gap のときだけ)` → `report(rebuildFailed)`（予約は再構築の始まりで済んでいる） |
| `interrupted_resuming`・`rebuilding_restarting` | `noInputFound` | `stopping`（世代+1） | `report(inputLost)` → 停止の並び（理由 `no_input`） |
| `interrupted_resuming`・`rebuilding_restarting` | `interruptionBegan`・`configurationChanged`・`mediaServicesReset` | 変わらない | なし（事象を保留する） |
| `interrupted_resuming`・`rebuilding_restarting` | `stopRequested(理由)` | `stopping`（世代+1） | 停止の並び |
| `stopping` | `stopCompleted` | `idle` | なし |

**停止の並び:** `stopInput` → `drainAndFlush` → `discardHeldSamples` → `sealPartialChunk` → `closeGapUnresumed` → `submitMeetingStop(理由)` → `post(stopCompleted)`。受け付ける理由は `manual`・`disk_full`・`write_failed`・`no_input` の 4 つで（`write_failed` の並びは `disk_full` と同じ。違うのは記録する理由と利用者への文言だけ）、`terminated`・`interruption_unresumed` は起動時の復旧だけが使う（[storage.md](storage.md) §9）。`submitMeetingStop` は会議の状態遷移（[architecture.md](architecture.md) §5）へ事象 `stopRequested` を渡し、そこで停止理由の記録・中断通知の取り消し・セッションの無効化が指示される。**中断通知の取り消しは、どの段から停止しても必ず通る。**

`earlyResumption` は、`capturing`・`preparing` を出るすべての遷移（割り込み・再構築・停止）と、`capturing`・`preparing` の `resumeDenied` で消す（古い勧め・取り消された勧めが、後の別の割り込みに効かない）。

表の行は 53 通り（段 × 事象の種類。9 つの段 × 16 種類の事象）で、テストはこの表を配列で持ち、全部の段 × 全部の事象を回す（§11.1）。

```swift
    private static func capturing(_ session: RecordingSession, _ event: RecordingEvent) -> RecordingTransition? {
        switch event {
        case let .interruptionBegan(reason, time):
            var next = session
            let generation = next.generation.advance()
            next.phase = .interruptedDraining
            next.openGap = reason
            // 終了の通知（OS の再開の勧め）が開始より先に、窓の内側で届いていれば、この割り込みの再開の要求として保留する
            let early = session.earlyResumption.map {
                time.monotonic.milliseconds(since: $0.monotonic) <= session.earlyResumptionWindowMs
            } ?? false
            next.resumeRequested = early
            next.earlyResumption = nil
            // 予約と割り込みの記録の依頼は先行の副作用で、事象を受け取ったその場でこの順に出す（完了は待たない。§5.3・§5.4）
            let drain: [RecordingEffect] = [.scheduleNotice, .recordPendingInterruption(reason, time, rebuildGap: nil), .stopInput,
                                            .drainAndFlush,
                                            .sealPartialChunk, .markInterruptionDrained]
            return RecordingTransition(next: next, effects: drain + [.openGap(reason, time, rebuildGap: nil), .post(.drainCompleted(generation))])
        case let .resumptionRecommended(time):
            var next = session
            next.earlyResumption = time
            return RecordingTransition(next: next, effects: [])
        case .resumeDenied:
            // 覚えた再開の勧めを取り消す（interrupted_draining の resumeDenied と同じ）
            var next = session
            next.earlyResumption = nil
            return RecordingTransition(next: next, effects: [])
        case let .configurationChanged(time):
            return beginRebuild(session, reason: .routeChange, time: time)
        case let .mediaServicesReset(time):
            return beginRebuild(session, reason: .mediaReset, time: time)
        case let .routeChanged(reason):
            return RecordingTransition(next: session, effects: [.recordRoute(reason)])
        case let .stopRequested(reason):
            return stop(session, reason: reason)
        default:
            return nil
        }
    }

    /// 停止の順序（基本設計 §4）。停止理由は manual・disk_full・write_failed・no_input だけを受け付ける
    private static func stop(_ session: RecordingSession, reason: StopReason) -> RecordingTransition? {
        let accepted: [StopReason] = [.manual, .diskFull, .writeFailed, .noInput]
        guard accepted.contains(reason) else { return nil }
        var next = session
        let generation = next.generation.advance()
        next.phase = .stopping
        next.resumeRequested = false
        next.earlyResumption = nil
        let drain: [RecordingEffect] = [.stopInput, .drainAndFlush, .discardHeldSamples, .sealPartialChunk]
        let finish: [RecordingEffect] = [.closeGapUnresumed, .submitMeetingStop(reason), .post(.stopCompleted(generation))]
        return RecordingTransition(next: next, effects: drain + finish)
    }
```

### 5.3 副作用の実行

`RecordingService`（actor）は、事象を受け取るたびに `reduce` を呼んで**その場で状態を変え**、返った副作用を待ち行列の末尾に足す。副作用は 1 本の流れで、足した順に 1 つずつ実行する。

| 規則 | 理由 |
| --- | --- |
| 状態は、事象を受け取った時点で変える（副作用の完了を待たない） | 停止の要求を保留しない。画面はすぐ「停止処理中」になる（基本設計 §5.1 の利用者の停止） |
| 副作用は足した順に実行し、並行して実行しない | 排出・確定・空白区間の開設が終わる前に、再開や停止の処理が録音パイプラインに触れない |
| **例外（先行の副作用）:** `reduce` が返した副作用のうち `scheduleNotice`（割り込みの開始と再構築の始まりの遷移が返すもの。`abortRestart` の中の予約し直しは含めない）と `recordPendingInterruption` だけは待ち行列に足さず、事象を受け取ったその場で、遷移の表の並びの順（`scheduleNotice` → `recordPendingInterruption`）に実行する（待ち行列で実行中・待機中の副作用、たとえば再構築の始まりで並んだ `drainAndFlush`・`openGap` の完了を待たない）。遷移の表の並びの中の位置は、その順と、待ち行列に入るほかの副作用との前後（`stopInput` より前）を表す。どちらも呼び出しを出して戻るだけで、録音パイプラインに触れず、完了も待たない: `scheduleNotice` は予約を通知のキュー（§7）に並べ、その完了を待たずに次へ進む（予約が戻らなくても、記録の依頼を遅らせない。予約が `false` で戻ったら `report(noticeSchedulingFailed)`）。`recordPendingInterruption` は識別子を作って控え、保存の actor に依頼する。**後から待ち行列で実行する `restart` の③（取り消し）は、同じ識別子（§7）の予約の呼び出しのうち戻っていないもの（先行の副作用の `scheduleNotice`・`abortRestart` の予約し直し。複数ありうる）がすべて戻るのを待ってから取り消す**（予約より先に取り消して、再開の後に予約が残らないように）。待ちは③の上限（`resumeStepTimeoutMs`。取り消しの呼び出しと合わせて 1 つの待機）の中で数え、上限を過ぎたら、取り消しが戻らない場合と同じく③の失敗とする（`restart` の行。`abortRestart` が同じ識別子で予約し直す）。**この待ちと、上限の後の予約し直しは、再開（`restart` の③）だけの規則である。** 停止の経路の取り消しには当てはめず、§7 の「停止の経路の取り消し」による（停止は通知を残さないので、上限を過ぎても予約し直さず、並べた取り消しを通知のキューに残して、戻っていない予約の後に実行させる） | 排出が止まる・排出の途中でプロセスが終わる場合でも、中断通知の予約と割り込みの記録の永続化の依頼を、この順に先に出す（`rebuilding_draining` では、すでに並んだ再構築の排出の後ろに回さない。予約を先に出すのは、排出・確定の途中でサスペンドされても通知が届くようにするため。§7）。パイプラインには触れないので、上の「並行して実行しない」の目的（パイプラインの直列）を破らない |
| 副作用の完了は、世代を持つ事象として届ける | 停止や次の再構築を始めた後に届いた古い完了を、新しい処理の完了として扱わない（TST-GEN-05） |
| 入力の開始の途中に届いた構成の変更（`preparing`・`interrupted_resuming`・`rebuilding_restarting`）と割り込み（`interrupted_resuming`・`rebuilding_restarting`）は保留し、開始に成功した直後に配り直す。`preparing` の割り込みだけは保留せず、すぐに `interrupted_draining` へ進む（§5.2。最初のバッファの時間切れで会議を消さない） | 開始に成功した時点で入力がすでに止まっている場合に、気づかないまま `capturing` に居続けない |

| 副作用 | 実行すること | 失敗したとき |
| --- | --- | --- |
| `beginCapture(世代)` | 3 秒の時間切れ（`firstBufferTimeoutMs`）を仕掛ける → セッションを設定して有効化する → 入力を作り直して形式を読む → リングバッファと変換器を作る → 入力を開始する → 取り出しを始める。最初のサンプルを取り出したら `firstBufferArrived(世代)` を届ける。**セッションの設定と有効化、入力を開く呼び出し（作り直し・開始）の戻りは、時間切れか世代の前進（停止の要求）までしか待たない。** どちらかが先に来たら、戻るのを待たずに `beginCapture` を終え、副作用の流れを空ける（後ろの `stopInput` が §5.4 の②〜④を行えるようにする）。戻っていない入力の呼び出しは入力の制御の直列キューで続き、戻った直後に §5.4 の②の予約で止められる。戻っていない有効化は、セッションの設定・有効化・無効化を出した順に 1 つずつ行う直列キュー（以下「セッションのキュー」）で続く。後ろに並ぶ停止の並びの `deactivateSession` は、無効化をセッションのキューに並べ、その完了を**上限（`sessionDeactivateTimeoutMs`）までしか待たない**（下の `deactivateSession` の行）。`configureAndActivate()` が戻らなければ無効化も始まらないので、上限を過ぎたら待つのをやめて停止の並びを進め、`stopCompleted` に届く（有効化が戻らないことで停止が終わらない、ということをなくす）。並べた無効化は取り消さず、セッションのキューに残す: 遅れて戻った有効化の直後に、その無効化が実行される（遅れた有効化の後始末。停止の並びとは別に進み、停止の並びはその完了を待たない）。次の録音の有効化はさらに後ろに並ぶので、遅れた有効化・無効化が新しい録音のセッションを変えない（次の録音の `beginCapture` は、前の有効化が戻らない間は自分の有効化も戻らず、`firstBufferTimeoutMs` の時間切れで `startFailed` になり、音声のない会議は `discardMeetingIfEmpty` で消える。§5.4 の後始末の待ちのように開始の前に拒否するのではなく、開始を受け付けてから失敗する点が違う）。`stopCompleted` まで次の開始を受け付けない | `startFailed(世代, 分類)` を届ける（時間切れは「最初のバッファの時間切れ」。世代が進んだ後は届けない） |
| `stopInput` | 入力を止めて tap を外す。取り出しの合図を止める | 失敗しない |
| `deactivateSession` | セッションのキュー（`beginCapture` の行）に無効化を並べ、その完了を注入した `Scheduler` で上限（`sessionDeactivateTimeoutMs`。3 秒）まで待つ。上限までに戻れば次の副作用へ進む。**上限を過ぎたら、無効化の完了を待たずに次の副作用へ進む**（`stopCompleted` まで届かせる。戻らない `configureAndActivate()` の後ろで無効化が始まらない場合を含む）。並べた無効化はキューに残し、前の呼び出しが戻った後に実行される（遅れて戻った有効化の後始末。停止の並びとは別に進み、その完了で `stopCompleted` を遅らせない。完了したら、ログに上限からの遅れを記録する） | 上限を過ぎたら、問題 `microphone_close_unconfirmed` を表示してログに記録する（セッションが有効のまま残りうるため。§5.4 の入力の閉鎖と同じ問題）。並べた無効化が後で完了したら、この問題を解消する（表示を消す）。無効化の呼び出しの失敗はログに記録して続ける |
| `drainAndFlush` | リングバッファが空になるまで取り出す（§4.3）。末尾のあふれを空白区間にする。変換器を吐き出す | 失敗しない（保存の失敗は [storage.md](storage.md) §7 の段階 3） |
| `sealPartialChunk` | 組み立て中の音声を短い Chunk として確定する。0 サンプルなら何もしない | 保存の失敗は段階 3（メモリに保持して続ける） |
| `markInterruptionDrained` | 同じ遷移の `recordPendingInterruption` で作って控えた識別子の記録に、排出の完了の印（`drainFinished`）を付けるよう保存の actor に依頼する（§5.4 の「排出の完了の印」）。直前の `sealPartialChunk` が終わった（短い Chunk を確定した、または未保存として保持して未保存の記録に加えた。割り込みの開始の処理の上限を過ぎて未保存にした場合を含む）後にだけ出す。依頼には、その時点の音声の末尾（割り込みの前に受け付けたサンプル数。直後の `openGap` が空白区間の位置に使う値と同じ）を、排出の完了の位置として載せる（実行する側が添える。副作用の値には持たない。`openGap` の位置と同じ）。依頼は `recordPendingInterruption` と同じ順序つきの経路で渡し（記録より先に届かない）、完了は待たない | 印は保存の actor のメモリ上の状態に残り、記録の永続化と同じく再試行する。印を永続化できないまま終了したら、起動時の復旧は排出が済まなかったものとして扱う（欠落を小さく見積もらない側） |
| `openGap(理由, 時刻, 再構築の世代)` | メモリ上の空白区間の一覧に足す（位置 = 累積サンプル数、開始 = 時刻）。続けて DB と `meeting.json` に保存する。再構築の世代（再構築の始まりだけ。ほかは nil で、遷移の表では省いて書く）があれば、保存の依頼にその値を空白区間の識別子として載せる（保存の actor が会議の識別子と組で控え、再構築の途中の割り込みの関連付けに使う。§5.4）。この値は空白区間とともに永続化する（DB の `recording_gaps.rebuild_generation`・`meeting.json` の `GapRecord.rebuildGeneration`。起動時の復旧が関連付けを待つ空白区間を探すため。世代は状態機械の中で単調に増え、会議の録音は 1 回のプロセスの中だけで行う（起動時の復旧の後に同じ会議の録音を再開しない。[storage.md](storage.md) §9 の手順 5）ので、会議の中で一意） | 保存の失敗は記録して続ける。メモリ上の一覧を正とし、次の Chunk の確定のたびに保存を再試行する |
| `closeGapUnresumed` | 開いている空白区間があれば閉じる（§6 の「再開しなかった」の行） | 保存の失敗は記録して続ける（メモリ上の一覧が正）。停止の後は Chunk の確定が来ないことがあるので、保存できていない閉じた空白区間は、停止の保存（[storage.md](storage.md) §5 の「停止の保存の失敗」）と同じ契機（前面への復帰・確定の再試行の操作）で再試行し、`recording_gaps` の行を閉じた状態で保存できるまで確定（Barrier の評価）へ進めない |
| `restart(世代)` | ①セッションを設定して有効化する → ②入力を作り直して開始する（サンプルは保持する） → ③中断通知を取り消す（同じ識別子（§7）の予約の呼び出しのうち戻っていないもの（先行の副作用の `scheduleNotice`・`abortRestart` の予約し直し。再構築の始まりの予約とその途中の割り込みの予約のように、複数ありうる）が**すべて**戻るのを待ってから、取り消しを通知のキューに並べて呼ぶ。待ちと取り消しの呼び出しを合わせて③の 1 つの待機として `resumeStepTimeoutMs` で数え（予約ごとに上限を数え直さない）、上限を過ぎたら③の失敗とする。待ちから戻った時点にも世代を確かめ、進んでいれば取り消しを並べずに下の「途中の停止」のとおりに扱う（取り消しは停止の経路が行う）。§5.3 の先行の副作用、§7 の通知のキュー） → ④空白区間を閉じる → ⑤保持したサンプルを Chunk の組み立てへ渡す。成功したら `restartSucceeded(世代)`。**④の長さは、②の後の最初のサンプルを取り込んだ時刻（§4.1 の「取り込みの時刻」。単調時計。③の間に届いたものを含む）− 事象を受け取った時刻とする（取り出した時刻も、④を行った時刻も使わない。取り出しは合図の周期と③の待ちの分だけ遅れ、その間の音声は⑤で渡すサンプルに入っているので、遅れた時刻で閉じると同じ時間を空白区間と音声の両方に数える）。** 取り込みの時刻は、保持したサンプルの先頭とともに⑤の Chunk の組み立てまで持つ（サンプルごとには持たない）。**後のサンプルの時刻は、先頭からのサンプル数だけでは決めない:** 保持したサンプルの i 番目の取り込みの時刻は「先頭の時刻 + i ÷ 16,000 + （先頭より後で i 番目より前の位置に記録したあふれ（§4.3 の手順 3）の、落としたフレーム数 ÷ 入力の sample rate）の和」とする（あふれで落とした間も時間は進むので、サンプル番号だけで数えると、あふれの後のサンプルを実際より早く取り込んだことにする）。最初のサンプルより後の時間は、⑤で渡すサンプルが時間軸に数えるので、空白区間に二重に数えない。④の時点で最初のサンプルがまだなければ、最初のサンプルを取り出すまで待ち（上限は `resumeStepTimeoutMs`。超えたら `restartFailed(世代, close_gap)`）、その取り込みの時刻で閉じる。**途中の停止（基本設計 §5.1 の「割り込みの終了」「利用者の停止」の行）:** 停止の要求は `restart` の実行中にも受け付けて世代を進め（§5.2）、停止の並びは `restart` の後ろに並ぶ。`restart` は ②・③・④・⑤ の前（段の境目）と、呼び出しが戻った時点に世代を確かめ、進んでいれば残りの段を行わず、`restartSucceeded` を届けずに戻る（①・②の呼び出しの待機は `resumeStepTimeoutMs`、再構築の作り直しと入力の開始は `rebuildRestartTimeoutMs` までで、上限を超えたら §5.4 の入力の閉鎖の手続きを行って戻る。その世代のサンプルは捨てる）。②で入力を開く前に止めた場合は、保持したサンプルはなく、空白区間は開いたまま残り、後ろの `closeGapUnresumed` が停止時刻で閉じる。②で入力を開いた後に止めた場合は、**停止の要求を受け付けた時刻（単調時計。以下「停止時刻」）をサンプルの受け付けの境目とする。** `restart` の中で入力を止める → リングバッファを取り出し終える → 取り込みの時刻（上の、あふれの位置と落としたフレーム数を含めて求めた時刻）が停止時刻より前のサンプルだけを残し、停止時刻以後のサンプルは捨てる（ホスト時刻が無効で届いた時刻で代えたリングバッファは、時刻で比べず、入力を止める前に受け付けたサンプルをすべて残す。§4.1 の「取り込みの時刻」）（停止の要求の後に入力を止めるまでに届いた音声を、利用者が止めた後の録音として入れない）→ 空白区間を閉じる（残したサンプルが 1 つ以上あれば、その最初のサンプルの取り込みの時刻（同じく求めた時刻）で閉じ、長さは事象時刻からその時刻まで。なければ停止時刻で閉じる。停止時刻より後の位置のあふれの記録は、捨てたサンプルとともに捨てる）→ 保持したサンプルと残したサンプルを Chunk の組み立てへ渡す、を行ってから戻る（停止時刻より前に受け付けたサンプルは捨てない。Recording-First）。後ろの停止の並びの `discardHeldSamples` は捨てるものがなく、`closeGapUnresumed` は閉じる空白区間がなく、**`sealPartialChunk` は `restart` が渡したサンプル（停止時刻より前のものだけ）を含めて末尾の Chunk として確定する**。停止による世代の前進では §5.4 の閉鎖の印を立てない（印を立てるのは入力の閉鎖の手続きだけ。立てると、渡すと決めたサンプルが消費側で捨てられる） | 最初に失敗した段で止め、`restartFailed(世代, 段)` を届ける。②で使える入力がなければ `noInputFound(世代)`。世代が進んだ後の失敗は届けない（世代で捨てられる） |
| `abortRestart(通知の予約)` | 入力を止める → 保持したサンプルを捨てる → セッションを無効化する → 指定があれば中断通知の予約を通知のキュー（§7）に並べる（完了は待たない。③で並べた取り消しがあれば、その後に実行されるので、通知は残る） | 失敗しない |
| `discardHeldSamples` | 保持したサンプルを捨てる（空白区間が開いたままなので、Chunk に入れない） | — |
| `scheduleNotice` | 中断通知の予約を通知のキュー（§7）に並べる（先行の副作用。完了は待たない） | `report(noticeSchedulingFailed)`（録音には影響しない） |
| `recordPendingInterruption(理由, 時刻, 再構築の世代)` | 割り込みの記録の識別子（UUID。注入した生成器で作る）を作って控え、保存の actor の永続化の操作に、録音中の会議の識別子・割り込みの記録の識別子・理由・事象時刻を渡す（`meeting.json` の `pendingInterruptions`。§5.4）。永続化の完了は待たずに次の副作用へ進む。**依頼は、録音パイプラインの 1 本の順序つきの経路（1 つの消費側が順に `await` する）で保存の actor へ渡し、保存の actor は依頼の順に処理する**（独立した `Task` で投げない。投げると記録の順が入れ替わりうる）。後の依頼は列の末尾に足し、先の記録を置き換えない（§5.4 の「書く時点」、[storage.md](storage.md) §3.1）。**保存の actor は、記録を足す前に、同じ識別子（`interruptionId`）の空白区間がすでに永続化済み（その空白区間を含む `meeting.json` の世代を書き終えた）かを自身の状態で確かめ、永続化済みのときだけ記録を足さない**（その空白区間が割り込みの記録を表している。**DB の `recording_gaps` の取引が確定しただけでは永続化済みとしない:** DB を作り直すときは `meeting.json` から戻すので（[storage.md](storage.md) §5 の「DB を作り直したとき」）、`meeting.json` を書く前に終了して DB が壊れると、DB にだけある空白区間は失われ、省いた記録も残らない。**保存が届いてメモリ上にあるだけ・DB の取引だけが確定した・`meeting.json` の書き込みがまだか失敗した空白区間では省かない:** 記録を足して永続化し、その空白区間を含む `meeting.json` の世代を書き終えた時点で記録を除く（**空白区間を含む `meeting.json` の世代の書き込みの完了（最初の試行・再試行のどちらでも）のたびに、保存の actor は同じ識別子の記録を列から除き、その状態の全体から `meeting.json` の新しい世代を書く**。最初の試行が記録の到着の後に成功した場合も、記録を残したままにしない）。その前に終了しても、記録が `pendingInterruptions` に残り、起動時の復旧が §5.4 の「起動時の復旧での扱い」で扱う。`openGap` の保存は記録の依頼と別に届きうるので、記録の消費側が止まっている間に空白区間の置き換えの取引が先に届くと、除く記録がまだない。後から記録を足すと、表し終えた記録が `pendingInterruptions` に古いまま残る）。後の `openGap` は、控えた識別子を空白区間の `interruptionId` にする（控えた識別子は、それを使った `openGap` か、下の関連付けで消す）。**先行の副作用**（§5.3 の規則の例外）で、待ち行列を待たずに事象を受け取った時点で実行する。`rebuilding_draining` の `interruptionBegan` では、依頼に**関連付ける再構築の空白区間の識別子（再構築の世代）**を載せ（保存の actor は、記録の `awaitedRebuildGeneration` としてこの値も永続化する。§5.4）、控えた識別子を後の `openGap` に使わない（再構築の `openGap` はすでに並んでいるか済んでいて、割り込みの記録の識別子を持たずに保存する）。依頼は上と同じ順序つきの経路で渡す。**関連付けの判定は保存の actor が行う**（§5.4 の「再構築の途中の割り込み」）: 依頼に載った識別子の空白区間の保存が先に届いていれば、その空白区間が開いていても閉じていても、その空白区間に関連付ける（記録を先に `pendingInterruptions` に残して永続化し、DB の関連付けの取引が確定し、排出の完了の印を含む世代を書き終えた後に除く。§5.4）。まだ届いていなければ（再構築の `drainAndFlush`・`openGap` が待ち行列に残っている、または `openGap` の保存の呼び出しがまだ保存の actor に届いていない）、通常の記録（`pendingInterruptions` の 1 件）として書き、**その識別子の空白区間**を待つ印を記録ごとにメモリ上に持つ。後からその識別子の空白区間の保存が届いたら、同じメソッドの中で関連付ける（理由は再構築のもののまま。新しい空白区間を開かない）。識別子の違う空白区間（後の別の再構築のものを含む）には関連付けない。録音パイプラインのメモリ上の状態ではなく保存の actor の状態で判定するので、メモリ上では開いているが保存がまだ届いていない空白区間との前後で食い違わない | 記録は保存の actor のメモリ上に残り、再試行する（§5.4 の「永続化できなかった場合」）。録音には影響しない |
| `submitMeetingStop(理由)` | 会議の状態遷移へ `stopRequested(理由)` を渡す | 状態の保存の失敗は [storage.md](storage.md) §5 |
| `report(問題)`・`reportStartFailure(分類)` | 画面へ問題を渡し、ログと計測値に記録する（[architecture.md](architecture.md) §8.2） | — |

- **保持するサンプルの上限は 10 秒分（160,000 サンプル）とする。** 超えた場合は、段 `close_gap` の失敗として扱う。
- `restart` の④が失敗した場合、③で通知を取り消し済みなので、`abortRestart` が同じ内容で予約し直す。**③で失敗した場合（`cancel()` が `false`。取り消しを確かめられない）も予約し直す:** 取り消しが途中まで進んで予約が消えていることがあり、予約し直さないと中断したままの会議に通知が残らない。予約は同じ識別子（§7）なので、元の予約が残っていれば置き換わり、通知は 1 つのままである。①・②で失敗した場合は予約が残っているので、予約し直さない（基本設計 §5.1）。再構築も同じである: `configurationChanged`・`mediaServicesReset` の遷移が `stopInput` の前に `scheduleNotice` で予約し、作り直しに成功すれば `restart` の③が取り消す。作り直しに失敗した場合の予約し直しは、割り込みの再開と同じく段が `cancel_notice`・`close_gap` のときだけである（入力を止めている間にアプリが止められても、中断通知が届く）。
- 予約は同じ識別子（§7。`recording-interruption`）で置き換えるので、再構築の途中の割り込み（`rebuilding_draining` の `interruptionBegan`）で予約し直しても、通知は 1 つのままである。
- 再開（`restart`）は、利用者が開始した同じ会議に限る。新しい会議を作る経路を持たない。

### 5.4 待機の時間の上限・入力の閉鎖・割り込みの記録（基本設計 §5.1）

**待機の時間の上限**（申し送り）。どれも注入した `Scheduler` で測り（INV-08 の時刻には使わない）、`RecordingTuning` の値で差し替えられる。上限の後の扱いは基本設計 §5.1 のとおりである（受け付け済みのサンプルは捨てず、確定できない Chunk は未保存として保持し、停止・再開を止めない）。

| 待機 | 上限（設計値） | `RecordingTuning` |
| --- | --- | --- |
| 割り込みの開始の処理（停止要求がない場合を含む。排出・短い Chunk の確定・空白区間の開設と、割り込みの記録の永続化の完了の待機） | 5 秒 | `interruptionBeginTimeoutMs` |
| 再構築の④（作り直しと入力の開始の呼び出し） | 3 秒 | `rebuildRestartTimeoutMs` |
| 再構築の途中に届いた停止の待機（①〜③の完了。`rebuilding_draining` で停止を受け付けると世代が進み、遅れて届いた `drainCompleted` は拒否されるので `restart` は並ばない。停止の並びは①〜③の副作用の後ろに並び、それを終えたところで進む。`rebuilding_restarting` での停止は §5.3 の `restart` の「途中の停止」のとおり） | 5 秒 | `rebuildStopWaitTimeoutMs` |
| 割り込みの終了の①〜④の呼び出しの待機（1 つごと） | 3 秒 | `resumeStepTimeoutMs` |
| 停止の経路で空白区間を閉じる処理の待機 | 5 秒 | `stopGapCloseTimeoutMs` |
| 割り込みの終了の②の後・④の前に届いた停止での末尾の Chunk の確定の待機 | 5 秒 | `stopSealTimeoutMs` |
| 入力の閉鎖の手続き（下） | 2 秒 | `inputCloseTimeoutMs` |
| 停止・開始の失敗の並びのセッションの無効化（`deactivateSession`。§5.3。戻らない有効化の後ろに並んだ場合を含む） | 3 秒 | `sessionDeactivateTimeoutMs` |
| 停止の経路の中断通知の取り消し（§7 の「停止の経路の取り消し」。通知のキューで、戻っていない予約の呼び出しの後ろに並んだ場合を含む） | 3 秒 | `stopNoticeCancelTimeoutMs` |

- 値は初期値で、TST-DEV-01・02 の結果で見直す（§14）。排出の量はリングバッファの容量（5 秒分）で上限があり、上限を待つ間も取り出しと変換は止めない。

**入力の閉鎖の手続き**（申し送り。入力を開く呼び出しが上限までに戻らない場合。基本設計 §5.1）:

| 段 | 手段 |
| --- | --- |
| ① 閉鎖済みにする | 録音パイプラインの世代ごとの閉鎖の印（`Synchronization.Atomic` の世代の番号。リングバッファと同じく原子操作）を立てる。tap のブロックは書き込みの前に印を読み、閉鎖済みの世代のバッファをリングバッファに入れずに捨てる（これは量を減らすための早い除外で、保証は次の消費側で行う。印を立てる前に印を読んだ tap は、立てた後にリングバッファへ書きうる）。**保証は消費側の破棄で行う:** リングバッファは世代ごとに作る（§5.3 の `beginCapture`）ので、取り出したサンプルの世代はリングバッファで決まる。取り出し側は、Chunk の組み立てに渡す直前に、そのリングバッファの世代の印を確かめ、閉鎖済みなら渡さずに捨てる。この「印の確認 → Chunk の組み立てへの追加」と①の印の設定は、同じ排他（`Synchronization.Mutex`。取り出し側と①だけが取り、tap の音声コールバックは取らない）の中で行う。①は、取り出し側が 1 回分の追加（メモリ上の操作だけ）を終えるのを待つことはあるが、戻っていない入力の呼び出しは待たない。①が戻った後は、その世代のサンプルは、tap がいつ書いたものでも Chunk に入らない。閉鎖済みの世代のリングバッファに残ったサンプルも同じく捨てる |
| ② 停止の指示 | `AudioInput.close(generation:)` が、入力の制御の直列キュー（入力を開く呼び出しと同じキュー）の外から、その世代の tap の取り外しと入力の停止を指示する。開く呼び出しが戻っていなければ、戻った直後に同じキューで停止と取り外しを行う予約になる |
| ③ 閉じたことの確認 | `AudioInput.isClosed(generation:)` が、その世代の入力が止まり（`isRunning` が偽）、tap が外れていることを返す。入力の制御のキューで確かめるので、開く呼び出しが戻っていなければ確かめられない |
| ④ セッションの無効化 | ③を確かめた後にだけ行う |

- 手続きの上限は 2 秒（`inputCloseTimeoutMs`）。上限までに③を確かめられなければ、④を行わずに `interrupted`・停止・`idle` へ進み、問題 `microphone_close_unconfirmed`（マイクを閉じられたことを確かめられない）を表示してログに記録する。③の確認は、開く呼び出しが戻った時点で続け、確かめた時点で④を行う（残りの後始末）。
- 後始末が終わるまで、新しい録音・次の再開を始めない（§3.4 の手順 6）。手続きと後始末は元の世代のものだけを対象にする。
- 戻っていない呼び出しの外から入力を止められるか（②）は OS の実装による。実機で確かめる（§14）。

**割り込みの記録**（申し送り）:

| 項目 | 設計 |
| --- | --- |
| 形式と置き場所 | `meeting.json` の `pendingInterruptions`（`PendingInterruptionRecord` の列。依頼の順。各件は 識別子（UUID）・事象時刻（壁時計）・理由と、再構築の途中の割り込みなら関連付けを待つ空白区間の再構築の世代（`awaitedRebuildGeneration`。ほかは null）・排出の完了の印（`drainFinished`。下の「排出の完了の印」）。開始位置は持たない。[storage.md](storage.md) §3.1）。DB には置かない（起動時の復旧は `meeting.json` を読む。[storage.md](storage.md) §9） |
| 書く時点 | 割り込みの通知を受け取り、事象時刻を記録して中断通知の予約を出した直後（予約の完了は待たない。§5.3）、排出・確定より前に（副作用 `recordPendingInterruption(理由, 時刻)`。§5.2・§5.3）、保存の actor のメモリ上の状態に入れて `meeting.json` の新しい世代の書き込みを依頼する（[storage.md](storage.md) §5.1）。排出と変換は永続化の完了を待たない。**依頼は順に処理する:** 録音パイプラインは依頼を 1 本の順序つきの経路で渡し（1 つの消費側が順に `await` する。依頼ごとに独立した `Task` を作らない）、保存の actor は届いた順にメモリ上の状態を更新する。後の依頼は列の末尾に足し、**先の記録を置き換えない**（先の記録の空白区間がまだ永続化されていないうちに置き換えると、その割り込みの記録が失われる）。記録を列から除くのは、下の「空白区間の記録で置き換える取引」と「再構築の途中の割り込み」の関連付けで、同じ識別子の空白区間を足す書き換えの中だけである。**記録を足す前に、同じ識別子の空白区間がすでに永続化済み（その空白区間を含む `meeting.json` の世代を書き終えた。DB の取引の確定だけでは数えない）なら、足さない**（§5.3 の `recordPendingInterruption`。永続化した空白区間が記録を表しているので、足すと古い記録が残る）。保存が届いていても `meeting.json` への永続化が済んでいない空白区間（DB の取引だけが確定したものを含む）では足し、その空白区間を含む `meeting.json` の世代の書き込みの完了（最初の試行・再試行のどちらでも）で除く（メモリ上・DB にしかない空白区間で記録を省くと、終了や DB の作り直しで両方が失われる）。**例外:** 欠落 `interruption_drain` を作る解消（下の「起動時の復旧での扱い」の①〜③、「停止と確定での扱い」のⓒ）では、空白区間を記録を残したまま欠落とともに先に書き、DB の取引の後に記録だけを除く（欠落より先に記録を除かない）。同じ規則を [storage.md](storage.md) §3.1 に書く |
| 排出の完了の印 | 記録の `drainFinished`（記録を足すときは false）。割り込みの開始の排出・短い Chunk の確定が終わり、割り込みの前に受け付けた音声がすべて保存済みの Chunk（WAV とハッシュの記録の同期が済んだもの）か未保存の記録として保存の actor の状態に入った後に、副作用 `markInterruptionDrained`（§5.3）の依頼で true にする。依頼は記録と同じ順序つきの経路で渡すので、記録より先に届かない。保存の actor は、同じ識別子の記録が列にあれば、印と排出の完了の位置（`drainedAtSample`。依頼に載った音声の末尾。[storage.md](storage.md) §3.1）を付け、その状態の全体から `meeting.json` の新しい世代を書く（それまでに加えた未保存の記録も同じ世代に入るので、印だけが永続化されて未保存の記録が失われることはない。位置も印と同じ世代に入るので、印のある記録は必ず位置を持つ）。記録が列になければ（空白区間を永続化して除いた後）何もしない。**印を付けても記録は除かない**（除くのは、下の置き換えの取引の中と、再構築の空白区間への関連付けでは関連付けの取引の確定と印を含む世代の書き込みの両方が済んだ後だけ。下の「再構築の途中の割り込み」の③）。印は、起動時の復旧と停止の後の解消で、排出が済んだ記録（印がある）と済まなかった可能性のある記録（印がない）を分けるために使い、長さが不明な欠落 `interruption_drain` は印のない記録にだけ作る（下の「起動時の復旧での扱い」のⓑ・ⓓ、「停止と確定での扱い」のⓒ）。印の永続化の前に終了した場合は、排出が済んでいても印がないので欠落を作る（欠落を小さく見積もらない側に倒す） |
| 永続化できなかった場合 | 記録は保存の actor のメモリ上の状態に残る。`meeting.json` はファイル全体の世代で書くので、再試行は「新しい世代の書き込み」である（時間の上限による失敗・失敗の後に新しい世代で書き直す。[storage.md](storage.md) §5.1）。割り込みの開始の処理の上限（5 秒）までに永続化が終わらなくても、停止・再開へ進む |
| 空白区間の記録で置き換える取引 | 排出が終わって開始位置が決まったら、保存の actor が 1 つのメソッドの中で、メモリ上の状態の `pendingInterruptions` から同じ識別子の記録だけを除き（ほかの記録は残す）、同じ識別子（`interruptionId`）を持つ空白区間を足す。続けて ①DB の取引（`recording_gaps` の行（`interruption_id` つき）と `meetings.total_samples` の更新）→ ②その状態の全体から `meeting.json` の新しい世代を書く（記録の削除と空白区間の追加が 1 つのファイルの置き換えで同時に起きる） |
| 起動時の復旧での扱い | `pendingInterruptions` の記録を列の順に 1 件ずつ扱う。**欠落 `interruption_drain` を作る解消は、次の順で永続化する（決定。起動時の復旧・下の「停止と確定での扱い」のⓒ・再構築の空白区間への関連付けの復旧で共通）:** ①`meeting.json` の新しい世代に、記録の識別子をキーとする欠落（`unknownLengthLosses` の 1 件。あれば足さない）と、作る空白区間（同じ識別子。再構築の空白区間への関連付けでは、その空白区間の `interruptionId`）を入れ、**記録は残したまま**書き、その書き込みが済むのを待つ → ②DB の取引（`recording_gaps` の行の追加、または再構築の空白区間の `interruption_id`・`interruption_reason`・`interruption_event_at` の更新）→ ③②の確定の後にだけ、記録を除いた `meeting.json` の新しい世代を書く。記録を除く世代は、欠落を含む世代の後にだけ書くので、**欠落が永続化されないまま記録が除かれることはない**（空白区間だけが DB に残って欠落が失われる途中の状態を作らない）。各件の判定: ⓐ記録の識別子の欠落が `meeting.json` の `unknownLengthLosses` にあれば、前回の解消の途中で終了したので、②・③を続ける（空白区間がなければ同じ識別子で作り、あれば作らない。欠落は足さない）。**ただし、ⓑの記録を残す条件に当たる記録は、欠落があってもⓐで扱わず、ⓑで判定する**（ⓑで記録を残すときに足した欠落を解消の途中と取り違えない）。ⓑ記録に `awaitedRebuildGeneration` があり、同じ会議の DB か `meeting.json` にその再構築の世代の空白区間があれば（欠落がない記録と、欠落があってⓐのただし書きでⓑへ回した記録の両方。欠落があって下の記録を残す条件に当たらない記録はⓐで扱い、ここへは来ない）、**先に、その空白区間を閉じたことが永続化されているか（DB と `meeting.json` のどちらかで `resumed` が null でなければ閉じている。閉じるのは開いた後の書き込みだけなので、閉じた側の値を使う）と、その位置より後に保存済みの音声（保存済みの Chunk・未保存の記録の元の範囲）があるかを確かめる。どちらでも開いたままで、位置より後に保存済みの音声があれば（録音は再開したが、空白区間の終了と長さは永続化されていない）、排出の完了の印の有無によらず、ⓓ-2 と同じく記録を解消せずに残す**（関連付け・記録の削除を行わない。**印（`drainFinished`）がなければ、長さが不明の欠落 `interruption_drain` を記録の識別子で 1 件、欠落だけの書き込みで永続化する**（欠落だけの書き込み: 欠落だけを足した `meeting.json` の新しい世代を、記録を残したまま書き終える。記録の識別子の欠落がすでに `unknownLengthLosses` にあれば書かない（ⓐのただし書きでⓑへ回した記録。欠落を重ねない）。**この書き込みを書き終えるまでは、記録を「長さが分からない中断」に数えない**（書き込みが失敗したら、記録は永続化を再試行で待つ記録として残り、起動時の復旧の手順 6 は Barrier を評価せず確定待ちに残す。その後の確定の再試行は、下の「停止と確定での扱い」の「ⓐ・ⓑの例外」で欠落だけの書き込みを先に行い、書き終えてから数える。承認で `lossRecord` に写す欠落が `meeting.json` に永続化される前に承認を求めない）。上の①と違って空白区間を入れも変えもせず、待つ再構築の空白区間は開いたまま、`interruptionId`・`interruptionReason`・`interruptionEventAt` を写さない（関連付けない）。②の DB の取引と③の記録の削除は行わない。欠落は承認の前は Barrier の不成立の理由に、承認の後は `lossRecord` に残り、記録を関連付けても消さない。後の音声の有無によらず、印のない記録の欠落を落とさない。位置は、待つ再構築の空白区間の位置より前に始まる保存済みの音声の末尾（空白区間の位置で頭打ち。なければ 0）、直後の連番はその音声の連番 + 1（頭打ちにした音声はその音声の連番）で、再開の後の音声の末尾には置かない（[storage.md](storage.md) §9 の照合 g））。済んでいた DB の関連付けは戻さない（DB のその空白区間に識別子が残っていても、承認の前の書き出しの目録では、この空白区間を識別子なし・長さ `null` で `gaps` に、記録を `unresolvedInterruptions` に載せる。[export.md](export.md) §3.4・§4.2）。空白区間は閉じずに開いたまま残し、長さを推定しない。停止理由・確定・書き出しの扱いと、解消のしかた（UD-11）はⓓ-2 と同じ。ただし承認では新しい空白区間を作らず、この開いた空白区間を長さと終了時刻が「不明」で閉じて記録を関連付ける（再開したかは、承認の後に残る音声で決める: その位置より後に保存済みの Chunk の音声があれば（Chunk の終わりで比べる）「はい」、後の音声が破棄する未保存の Chunk と未保存の記録の元の範囲だけなら「いいえ」。[storage.md](storage.md) §6.3 の①）。印だけで記録を除くと、音声の途中に長さの分からない空白区間を残したまま記録がなくなり、自動の確定へ進むため）。それ以外（閉じたことが永続化されている、または位置より後に音声がない）は、その空白区間に記録の識別子を関連付け（**閉じたことが一方にだけ永続化されていれば**（閉じる DB の取引の後・`meeting.json` の書き込みの前に終了した場合など）、閉じた値（長さ・終了時刻・再開したか・`endIsArrivalBound`）を他方にも写し、`meeting.json` では記録を除く世代にその値を入れる。空白区間が開いたままの世代で記録を除かない（ⓒの「空白区間が DB にだけあれば」と同じ。DB を `meeting.json` から作り直したときに、途中の開いた空白区間が記録なしで戻らないため）。新しい空白区間は作らない。空白区間の理由・位置・開始は再構築のまま。記録の理由と事象時刻は空白区間の `interruptionReason`・`interruptionEventAt`（DB の `interruption_reason`・`interruption_event_at`）に写す）、**記録に排出の完了の印（`drainFinished`。上の「排出の完了の印」）がない場合だけ、欠落 `interruption_drain` を 1 件作る**（①〜③。位置は基本設計 storage.md §8 の規則と同じく、救済・登録した後の音声の末尾。再構築の空白区間の開始は再構築の始まりで決まり、保存済みの音声の末尾より後にありうるため、その直前には置かない）。印がないことは、割り込みの排出・確定の途中で終了した可能性を除けず、リングバッファと組み立て中の Chunk にだけあった受け付け済みの音声が保存の前に失われた可能性があるため（量は記録から求められないので推定しない）。関連付けの取引（下の行の②）が確定した後・③の前に終了した場合も、同じ条件で決める。**印があれば、欠落を作らず、関連付けて記録を除く**（排出・確定は済み、割り込みの前の音声は保存済みの Chunk か未保存の記録で表されている。再構築の空白区間の後に音声がない場合（割り込みのまま終了した場合）も、②の失敗の後に録音が続いて後の Chunk の確定で関連付けを再試行していた場合も同じ。欠落を足すと、起きていない欠落の承認を求め、連結した録音の書き出しを妨げる）。欠落を作るかは、再構築の空白区間の後の音声の有無では決めない（割り込みで確定する短い Chunk は再構築の空白区間より前から始まるので、排出が済んでいても、空白区間の後に始まる音声がないことがある）。欠落は Barrier の不成立の理由になり、確定待ちで利用者に示して欠落の承認（FR-FIN-02）を求め、書き出しでは長さが不明な欠落として扱う（[export.md](export.md) §2）。ⓒ欠落がなく、同じ識別子の空白区間が DB と `meeting.json` のどちらかにあれば（通常の割り込みの置き換えの取引の①の後・②の前に落ちた場合。排出は済んで開始位置が決まっていた）、記録だけを除く（空白区間が DB にだけあれば、その空白区間を足した `meeting.json` の世代で記録を除く。空白区間を `meeting.json` に書く前に記録だけを除かない）。ⓓそれ以外（欠落も同じ識別子の空白区間もなく、待つ再構築の世代の空白区間もない）は、「開始位置が未確定の割り込みの記録」として基本設計 storage.md §8 の規則で扱う。記録に排出の完了の印がなければ、空白区間を救済・登録した後の音声の末尾に作り、欠落 `interruption_drain` も作る（上の①〜③の順）。**印があれば、欠落は作らず、空白区間の位置を音声の末尾ではなく記録の排出の完了の位置（`drainedAtSample`。上の「排出の完了の印」）にする。** 印を永続化した後に置き換えの取引（DB と `meeting.json`）が済まず、その間に録音が再開して後の Chunk が保存されてから終了した場合に、空白区間を再開の後の音声の末尾へ動かさないためである。そのうえで次のどちらかにする。ⓓ-1: その位置より後に保存済みの音声（保存済みの Chunk・未保存の記録の元の範囲）がなければ、その位置に開いたままの空白区間（基本設計 storage.md §8 と同じく、長さと終了時刻は「不明」、「再開したか」は「いいえ」）を、上の「空白区間の記録で置き換える取引」と同じ順で足して記録を除く。ⓓ-2: その位置より後に保存済みの音声があれば（録音は再開したが、空白区間の終了と長さは永続化されていない）、**記録を解消せずに残す**。空白区間も欠落も作らず、長さを推定しない。音声の途中に長さが不明な空白区間を作ると、その後の会議時刻と書き出しの再生位置の式（[export.md](export.md) §2）が成り立たないためである。残した記録は「長さが分からない中断」として Barrier の不成立の理由になり（[storage.md](storage.md) §6.1 の `unresolvedInterruptions`。起動時の復旧の手順 6 も、この記録だけが残る会議では Barrier を評価して確定待ちに残す。§9。自動の確定は起きない）、確定待ちで承認を求める。この記録は、起動時の復旧の手順 5 の停止理由 `interruption_unresumed` の条件に数えない（録音は再開した後に終了しており、空白区間も作らない。ほかに条件に当たるものがなければ `terminated`）。ログと復旧の結果に記録する（画面では [ui.md](ui.md) §4.7 の「録音の途中で終了した会議があった」の行の「確定できませんでした（確認する）」）。記録が残る間の書き出しは、記録を目録の `unresolvedInterruptions` に位置・事象時刻・理由で載せ、空白区間にしない（[export.md](export.md) §3.4・§4.2）。**解消は利用者の承認による例外確定で行う（UD-11）:** 承認の操作は確定待ちの画面（[ui.md](ui.md) §4.5）の確定の操作（ほかの理由があれば「欠けた部分を承知のうえで確定」、この記録だけなら「中断の長さを不明のまま確定」）で、ほかの欠落の承認と同じ 1 回の操作である。例外確定の①で、排出の完了の位置に長さと終了時刻が「不明」の空白区間（理由・開始は記録の値、識別子は記録の識別子。再開したかは、ⓑと同じく承認の後に残る音声で決める。ⓓ-2 は後に保存済みの音声があることで残した記録なので、ふつうは「はい」の途中の空白区間になる）を固定して意図に入れ、(b) の取引で DB に、(c) の置き換えで `meeting.json` に書き、(c) と同じ世代で記録を除く（[storage.md](storage.md) §6.3。空白区間を作る前に記録だけを除かない）。確定方式は `acknowledged_loss`。(d) で失敗すれば記録は残り、空白区間は作らず、再び承認を求める。承認の前は、確定の再試行を繰り返しても自動の確定にも記録の削除にも進まない（確定待ちに留まるのは、利用者が承認しない間だけである）。空白区間の長さは推定しない。その後の会議時刻はこの空白区間の長さを数えられないので、空白区間より後の時刻に正確でない時刻の印を付けて示し（ずれの大きさと向きは示さない。基本設計 architecture.md §6）、正確な時刻として示さない（[ui.md](ui.md) §4.4、[export.md](export.md) §8。印の求め方は [architecture.md](architecture.md) §4 の `AudioTimeline` で決める）。何度復旧しても、記録は同じ判定で残る。空白区間のない記録が複数残っていれば、それぞれに同じ規則（欠落 `interruption_drain` は印のない記録の識別子ごとに 1 件）を列の順に当てはめ、記録を黙って捨てない。どの判定でも、1 つの割り込みに空白区間は 1 つだけで、何度復旧しても空白区間と欠落は増えない |
| 再構築の途中の割り込み（`rebuilding_draining` の `interruptionBegan`） | 空白区間の開始位置は再構築の始まりで決まっているので、関連付けが確定した後に、開始位置の未確定な記録を残さない。`recordPendingInterruption` の処理で、保存の actor が 1 つのメソッドの中で、依頼に載った識別子（再構築の世代。§5.3）の空白区間（再構築の始まりの `openGap` で開いたもの。開いていても、停止の並びなどですでに閉じていてもよい。理由は `route_change`・`media_reset` のまま変えない）に割り込みの記録の識別子を関連付ける。**記録は、関連付けの前に通常の記録として永続化し、DB の関連付けが確定するまで除かない:** ①記録を、待つ空白区間の再構築の世代（`awaitedRebuildGeneration`）とともに `pendingInterruptions` の末尾に足し（メモリ上の状態）、`meeting.json` の新しい世代を書き、**その書き込みが済むのを待ってから②へ進む**（待つのは保存の actor の中の関連付けの手順だけで、録音パイプラインは待たない。①が失敗したら②へ進まず、上の「永続化できなかった場合」の再試行で①を書き直してから②を行う）→ ②DB の取引（その `recording_gaps` の行の `interruption_id`・`interruption_reason`・`interruption_event_at` の更新）→ ③②の取引が確定し、**かつ記録の排出の完了の印（`drainFinished`。上の「排出の完了の印」）を含む `meeting.json` の世代を書き終えた後にだけ**、メモリ上の状態で記録を除いてその空白区間の `interruptionId` に識別子を、`interruptionReason`・`interruptionEventAt` に記録の理由と事象時刻を入れ、その状態の全体から `meeting.json` の新しい世代を書く。**排出が済んだことが永続化されるまで記録を除かない:** 再構築の空白区間は割り込みより前に開いているので、関連付けが済んでも割り込みの排出が済んだことを表さない。印の前に記録を除くと、その後に排出の途中で終了した場合に、起動時の復旧が排出の済まなかった割り込みを見つけられず、欠落 `interruption_drain` を作れない。②の確定と印を含む世代の書き込みは、どちらが先に済んでもよく、後に済んだ側の完了で保存の actor が③を行う（印が先なら②の確定の直後に、②が先なら印を含む世代の書き込みの完了の直後に。その書き込みが失敗したら、再試行の完了で行う）。②は①の書き込みが済んだ後にだけ始まるので、②の取引の確定より前に失敗・終了した場合は、記録が `meeting.json` の `pendingInterruptions` に残る（①の書き込みの前・途中に終了した場合は、関連付けもまだ始まっておらず、上の「書く時点」の永続化が済んでいない記録と同じ扱いになる）。②が失敗した場合は、記録を除かずに「その識別子の空白区間を待つ」印（下）を持ったままにし、空白区間の保存の再試行（§5.3 の `openGap`。次の Chunk の確定のたび）と同じ契機で②から再試行する。終了した場合は、起動時の復旧が上の行の規則で扱う（記録の `awaitedRebuildGeneration` の空白区間が DB か `meeting.json` に保存済みなら、その空白区間に関連付けて記録を除き、新しい空白区間は作らない。ただし、その空白区間が開いたままで、その位置より後に保存済みの音声があれば、上の行のⓑのとおり記録を残す。記録に排出の完了の印がなければ、長さが不明の欠落 `interruption_drain` を 1 件作る（上の行のⓑ。印があれば作らない）。その空白区間がどちらにも保存されていなければ、開始位置が未確定の割り込みの記録として空白区間を作る。どちらでも割り込みの記録は失われず、1 つの割り込みに空白区間が 2 つできない）。②の後・③の前に落ちた場合（印を含む世代の書き込みを待つ間を含む）は、記録が `awaitedRebuildGeneration` つきで残り、上の行のⓑで扱う（ⓑはⓒより先に判定するので、DB の行に同じ識別子があっても、記録だけを除くⓒにはならない。関連付けは済んでいるので新しい空白区間は作らず、記録に印がなければ欠落 `interruption_drain` を作る）。割り込みの理由と事象時刻は、空白区間の理由と開始に写さず（空白区間の理由と開始は、再構築の始まりのもの）、別の欄（`interruptionReason`・`interruptionEventAt`。[storage.md](storage.md) §3.1）に、②の取引と③の世代で識別子と同じ書き込みで入れる（記録を除いた後も、割り込みの理由と時刻を `meeting.json`・DB・書き出しの目録の空白区間に残す）。**判定は保存の actor が、自身の状態で行う**（依頼に載った空白区間の識別子による。「開いている空白区間」や「次に届く再構築の空白区間」で選ばない）。**その識別子の空白区間の保存がまだ届いていないとき**（`recordPendingInterruption` は先行の副作用なので、再構築の排出の途中に届いた割り込みでは、空白区間がまだない。録音パイプラインのメモリ上では `openGap` が済んでいても、その保存の呼び出しより先に関連付けの依頼が届きうる。§5.3）は、通常の記録（`pendingInterruptions` の 1 件）として書き、「その識別子の空白区間を待つ」印を記録ごとにメモリ上に持つ（ログに記録する）。後から同じ会議の同じ識別子の空白区間の保存が届いたら（識別子の違う、後の別の再構築の空白区間には関連付けない）、その空白区間に上の②・③の順で関連付ける（DB の取引が確定するまで記録を除かない。新しい空白区間を開かない）。その保存の前に終了した場合は、その記録が `pendingInterruptions` に残り（後の割り込みの記録が足されても置き換えられない）、起動時の復旧が上の行の規則で扱う（待つ世代の空白区間が保存されていなければ空白区間を作る。保存が終了の直前に済んでいれば、その空白区間に関連付ける。割り込みの記録（メタデータ）は失われない。待つ印はメモリ上だけだが、待つ世代は記録の `awaitedRebuildGeneration` に残る。終了の時点でまだ Chunk として保存していない音声（リングバッファ・組み立て中の音声）は失われうる。失う範囲は強制終了と同じ上限による（NFR-REL-04）が、記録が残った場合は、記録に排出の完了の印がなければ、その可能性を上の行のⓑの欠落 `interruption_drain` として記録し、黙って落とさない。印は `markInterruptionDrained`（§5.3）で付き、③で記録を除くまで記録とともに残る） |
| 停止と確定での扱い（決定: **確定は記録の解消を待つ**） | 停止の後は Chunk の確定が来ないので、「次の Chunk の確定のたび」の再試行は起きない。そこで、記録の永続化・空白区間の永続化・再構築の空白区間への関連付け（②・③）の再試行を、停止の保存の失敗と同じ契機（前面への復帰・確定の再試行の操作。[storage.md](storage.md) §5 の「停止の保存の失敗」、§5.3 の `closeGapUnresumed`）でも行う。**`pendingInterruptions` に記録が 1 件でも残る間（空白区間を待つ記録・関連付けの取引が確定していない記録を含む）は、確定（Barrier の評価）にも例外確定（[storage.md](storage.md) §6.3 の①）にも進めない**（問題は停止の保存の失敗と同じく表示する）。**ただし、解消の判定で解消せずに残すと決まった記録**（上の「起動時の復旧での扱い」のⓓ-2・ⓑの例外と、下のⓒ・「ⓐ・ⓑの例外」で残すもの。以下「長さが分からない中断」）は再試行では解消しないので、それだけが残る場合は Barrier を評価し、その記録を不成立の理由 `unresolvedInterruptions` にする（自動では確定しない。承認による例外確定で、ⓓ-2 の「解消は利用者の承認による例外確定で行う」のとおり空白区間に置き換えて除く。[storage.md](storage.md) §6.1・§6.3、UD-11）。停止の並びが `stopCompleted` まで進んだ後の確定の再試行では、残るすべての記録を、保存の actor の状態で次のとおり解消する（記録を待つ空白区間の種類（同じ識別子・再構築の世代）によらない）: ⓐ対応する空白区間（同じ識別子、または `awaitedRebuildGeneration` の再構築の空白区間）が永続化済みなら、記録を除く（再構築の空白区間なら、上の②・③の関連付けを済ませてから除く。`stopCompleted` まで進んで排出は済んでいるので、プロセスの中のこの解消では欠落を作らない。③の条件の印がまだ記録になければ、保存の actor が記録に印を付けてその世代を書き終えてから③を行う（届かない印を待って確定を止めない。排出の完了の位置（`drainedAtSample`）には、関連付ける再構築の空白区間の位置を入れる。再構築の途中の割り込みでは、割り込みの前の音声は再構築の空白区間の位置で終わっているため。印のある記録は必ず位置を持つ））。その空白区間が前回のⓒの解消で作ったもの（記録の識別子の欠落が `unknownLengthLosses` にある）でも、欠落は「起動時の復旧での扱い」の①の順で空白区間より先に永続化済みなので、記録を除いても欠落は失われない。ⓑ空白区間が保存の actor に届いているが永続化が済んでいなければ、空白区間を永続化してから記録を除く（ⓐと同じ）。ⓒ空白区間が保存の actor に届いていない（その `openGap` が行われなかった・保存の依頼が届かなかった）なら、録音パイプラインからもう届かないので、起動時の復旧と同じ規則（上の「起動時の復旧での扱い」。基本設計 storage.md §8 の「開始位置が未確定の割り込みの記録」）でプロセスの中で解消する（空白区間を作り、記録に排出の完了の印（上の「排出の完了の印」）がなければ長さが不明の欠落 `interruption_drain` も作る。印のある記録は、空白区間を排出の完了の位置に置き、その位置より後に保存済みの音声（保存済みの Chunk・未保存の記録の元の範囲。上のⓓ-2 と同じ判定）があれば、上のⓓ-2 と同じく解消せずに残す。欠落を作る場合の永続化は「起動時の復旧での扱い」の①〜③の順で、欠落を含む `meeting.json` の世代を書き終えてから DB の取引を行い、その後にだけ記録を除く。欠落は Barrier の不成立の理由になり、例外確定で承認を求める）。ⓐ・ⓑの記録にⓒの規則を当てはめない（空白区間のある割り込みに 2 つ目の空白区間と欠落を作らない）。**ⓐ・ⓑの例外:** 待つ再構築の空白区間が保存の actor の状態で開いたままで（起動の後は、閉じたことが DB と `meeting.json` のどちらにも永続化されていない状態）、その位置より後に保存済みの音声（保存済みの Chunk・未保存の記録の元の範囲）がある記録は、関連付けも記録の削除も行わず、ⓓ-2 と同じく解消せずに残す（**起動時の復旧のⓑと同じ判定**。起動時の復旧のⓑで残した記録が当たり、後の音声が未保存の記録の元の範囲だけでも当たる。プロセスの中では停止の並びの `closeGapUnresumed` が空白区間を閉じるので当たらない。起動の後の確定の再試行を何度繰り返しても、残した記録を関連付けず・除かず、承認なしに確定へ進めない。記録を除くのは承認による例外確定（UD-11）でだけ）。**ただし、記録に排出の完了の印（`drainFinished`）がなく、記録の識別子の欠落が `meeting.json` の `unknownLengthLosses` に永続化されていなければ**（起動時の復旧のⓑの欠落だけの書き込みが失敗した場合）、**先に起動時の復旧のⓑと同じ欠落だけの書き込み（位置と直後の連番の決め方も同じ）を行い、書き終えてから「長さが分からない中断」に数える。** 欠落は、その世代を書き終えた後にだけ保存の actor の状態（`unknownLengthLosses`）に入れる（書き込みが失敗したら入れない。状態にある欠落は常に永続化済みなので、状態だけで数え方を決められる）。書き込みが失敗すれば、記録は永続化を待つ記録として残り（Barrier を評価しない）、次の契機で再試行する（承認で `lossRecord` に写す欠落が永続化される前に承認を求めない。承認と確定で記録を除いた後は、印のない記録から欠落を作り直せないため）。永続化が失敗したら記録を残し、次の契機で再試行する。この規則のもとでは、`finalized` の会議に記録は残らない。起動時の照合（[storage.md](storage.md) §9 の g）で `finalized` の会議の `meeting.json` に記録が見つかった場合は不整合として扱い、確定の状態・`lossRecord`・空白区間を変えず（確定した後に空白区間・欠落を足さない）、記録も消さずに残し、ログと復旧の結果（[ui.md](ui.md) §4.7）に記録する |

---

## 6. 空白区間

満たす要件: FR-INT-01・02、FR-REC-04、FR-TRV-03、INV-08 ／ 決定: BD-REC-04、BD-ARC-04

理由の一覧（`GapReason`。[architecture.md](architecture.md) §8.1 の `RecordingIssue` と同じ型）:

| 理由 | 起きるとき | 通知の予約 | 短い Chunk の確定 |
| --- | --- | --- | --- |
| `interruption` | 他のアプリやシステムの音声（着信・Siri・アラームなど）で、セッションが無効化された | する | する |
| `built_in_mic_muted` | 内蔵マイクが消音された | する | する |
| `route_disconnected` | 経路の切断で無効化された（§3.2 の設定で避けているが、届いた場合） | する | する |
| `overrun` | リングバッファがあふれた | しない | しない |
| `route_change` | 入力の構成が変わり、入力を作り直した | 失敗したときだけ | しない |
| `media_reset` | メディアサービスがリセットされ、入力を作り直した | 失敗したときだけ | しない |

| 項目 | 決め方 |
| --- | --- |
| 位置 | 空白の直後に来るサンプルの番号（＝開いた時点の、Chunk の組み立ての累積サンプル数）。閉じても変えない |
| 開始時刻（表示用） | 事象を受け取った時刻（壁時計）。`overrun` は、あふれを取り出した時刻 |
| 長さ（再開した） | 閉じた時点の単調時計 − 事象を受け取った時点の単調時計（ms） |
| 長さ（`overrun`） | 落としたフレーム数 × 1000 ÷ ネイティブの sample rate（ms。切り捨て）。時計を使わない |
| 長さ（再開しないまま停止した） | 停止を受け付けた時点の単調時計 − 事象を受け取った時点の単調時計。「再開したか」は「いいえ」 |
| 長さ（開いたままプロセスが終了した） | 不明（`nil`）。起動時の復旧が閉じる（[storage.md](storage.md) §9） |
| 閉じた時刻が届いた時刻による上限の場合 | 長さは上の式のまま（実際より長いことがある）。印 `endIsArrivalBound` を true にする（§4.1 の「取り込みの時刻」の④）。ほかの場合は `nil` |
| 同時に開く数 | 1 つまで。開いている間に届いた割り込み・構成の変更では、新しい空白区間を開かない（§5 の表） |

- 割り込みの理由（`interruption`・`built_in_mic_muted`・`route_disconnected`）では、空白区間は必ず Chunk の境界にある（開く前に短い Chunk を確定するため）。`overrun`・`route_change`・`media_reset` の空白区間は、Chunk の途中にありうる。文字起こしの Overlap の判定（[transcription.md](transcription.md) §4.2）は、Chunk の開始位置にある空白区間だけを見る。
- 空白区間の一覧は、録音中は録音パイプラインがメモリに持つ（これが正）。保存は DB の `recording_gaps` と `meeting.json`（[storage.md](storage.md) §3）で、保存に失敗しても録音を止めない。

---

## 7. 中断通知

満たす要件: FR-INT-02、SEC-PLT-07、NFR-UX-03 ／ 決定: BD-REC-05

| 項目 | 値 |
| --- | --- |
| 識別子 | `recording-interruption`（固定。同じ識別子で予約すると、前の予約を置き換える） |
| 題名 | 「録音が中断しています」 |
| 本文 | 「アプリを開くと再開を試みます。」 |
| 予約までの時間 | 60 秒（設計値。`RecordingTuning.interruptionNoticeDelaySeconds`） |
| 音 | 既定の通知音 |
| 重要度 | 既定（`active`）。Time Sensitive は Personal Team で使えない（基本設計 [architecture.md](../02-basic-design/architecture.md) §1） |
| 取り消し | 未配信の予約を消す（`removePendingNotificationRequests`）。配信済みの通知も消す（`removeDeliveredNotifications`） |
| 呼び出しの順序（通知のキュー） | 予約と取り消しは、出した順に 1 つずつ行う直列のキュー（以下「通知のキュー」。`MinutesApplication` の `InterruptionNoticeQueue`。`RecordingService` と会議の状態遷移の副作用を実行する手順が共有する）で行い、前の呼び出しが戻るまで次を始めない（セッションのキュー（§5.3 の `beginCapture`）と同じ考え方）。呼び出す側（録音パイプラインの先行の副作用の `scheduleNotice`・`abortRestart` の予約し直し・`restart` の③、会議の状態遷移の停止の取り消し（[architecture.md](architecture.md) §5.1 の `cancelInterruptionNotice`））は、すべてこのキューに並べ、`InterruptionNoticeScheduling` を直接呼ばない。並べる操作は `await` を挟まずに行い、並べた順は呼び出した順と同じにする。キューは `InterruptionNoticeScheduling` の外に置く（差し替えた `NoticeSchedulerSpy` で順序を試験できるように）。**戻らない呼び出しがあると、後に並んだ呼び出しもすべて止まる**（取り消しを後の予約より先に実行させない順序が、停止の後に通知を残さないための前提なので、戻らない呼び出しを飛ばして先へ進める手段は持たない）: 後の予約（次の録音の割り込みの予約を含む）が遅れて通知が届かず（下の「排出の途中でサスペンドされても通知が届く」は、キューが空いているときだけ成り立つ）、`restart` の③は上限で失敗し続ける（会議は `interrupted` に留まり、利用者は停止して確定できる。録音済みの音声は失わない）。プロセスが終わるまで解けない。呼び出しが戻らないことがあるかは確かめていない（§14）。上限を過ぎた呼び出しはログに記録する |

- 文言は String Catalog の固定の文で、**差し込む値を持たない**（会議タイトル・経過時間を入れない。SEC-PLT-07）。`InterruptionNoticeScheduling` の引数は秒数だけである。
- 通知の権限がない場合、`schedule` は `false` を返す。録音は続け、画面にお知らせ（`notifications_denied`）を出す。権限の要求は初回説明で行う（[ui.md](ui.md) §4.1）。
- 同意確認の画面は、録音の開始の前に `isAuthorized()`（`UNUserNotificationCenter.notificationSettings()` の `authorizationStatus` が許可を表すか）で権限の有無を読み、ない場合に警告と設定アプリへの導線を出す（[ui.md](ui.md) §4.2）。開始は妨げない。
- 短い割り込み（60 秒以内に再開できた）では、取り消しが間に合うので通知は出ない。
- 予約は、割り込みの開始と再構築の始まりの副作用の先頭に置き、先行の副作用として、事象を受け取ったその場で割り込みの記録の依頼より先に出す（§5.2・§5.3。待ち行列の排出の後ろに回さない）。排出や確定の途中でアプリがサスペンドされても、通知が届く。
- **停止の経路の取り消し**（会議の状態遷移の `cancelInterruptionNotice`。[architecture.md](architecture.md) §5.1）は、取り消しを通知のキューに並べ、その完了を上限（`stopNoticeCancelTimeoutMs`。3 秒。§5.4）まで待つ。**停止は、戻っていない予約の呼び出しを無効化せず、待つ:** キューは出した順に行うので、取り消しは、それより前に出した同じ識別子の予約の呼び出し（先行の副作用の `scheduleNotice`・`abortRestart` の予約し直し。戻っていないものすべて）が戻った後に実行され、戻っていない予約が停止の後に通知を作って残ることはない。上限までに取り消しが戻れば次の副作用（セッションの無効化）へ進む。**上限を過ぎたら、取り消しの完了を待たずに次の副作用へ進み**（戻らない予約の呼び出しで停止を止めない。`stopCompleted` まで届かせる）、並べた取り消しはキューから外さずに残す: 戻っていない予約の呼び出しが戻った直後に実行され、その予約が作った通知を消す（完了したら、ログに上限からの遅れを記録する。`false` で戻った場合は下の項目のとおりやり直す。予約し直さない）。停止の後に始めた次の録音の予約は、この取り消しの後ろに並ぶので、遅れて実行される取り消しが次の録音の通知を消さない。戻った予約を後から取り消す方式（予約を世代で無効化する）は採らない: 識別子が固定なので、後から出す取り消しが次の録音の予約と前後して、その通知を消しうる。`restart` の③の待ちと上限の後の予約し直し（§5.3）は再開だけの規則で、停止には当てはめない（停止は通知を残さない）。起動時の復旧の停止（理由 `terminated`・`interruption_unresumed`）では、前のプロセスの呼び出しは残っていないので、取り消しはすぐに実行される
- **停止の経路の取り消しが `false` で戻った場合**（取り消しを確かめられない。上限の前・後のどちらでも）は、予約し直さず、**通知のキューの同じ枠の中で、次の呼び出しを始める前に**取り消しを呼び直す（`stopNoticeCancelAttempts`。最初の 1 回を含めて 3 回まで。間を空けない）。キューの末尾に並べ直さない: 並べ直すと、その間に並んだ次の録音の予約の後に実行され、識別子が固定なので次の録音の通知を消しうる。停止が待つのは、やり直しを含めたこの枠の完了で、上限（`stopNoticeCancelTimeoutMs`）と、上限を過ぎたら枠をキューに残して進む扱いは上の項目のまま変えない。回数を使い切っても確かめられなければ、ログに記録し、通知のキューに「未解決の取り消し」の印を立てて枠を終える（後ろの呼び出しを止め続けない）。**印は、それを立てた停止の通知にだけ属する:** 印に、停止した会議の会議 ID（その通知の持ち主）を持たせる。印がある間は（持ち主が移るまで）、①キューが次の呼び出し（次の録音の予約を含む）を始める直前に、同じ枠の中で取り消しを 1 回呼ぶ（次の録音の予約より先に実行される順序のまま。直後の予約は同じ識別子で置き換えるので、通知の数を変えない。配信済みの通知も消す）、②前面への復帰のときに、録音セッションが `idle` でキューが空なら、取り消しをキューに並べて 1 回呼ぶ（録音していないので、残してよい予約はない。並べた後に始めた録音の予約は、この取り消しの後ろに並ぶ）。確かめられたら印を外す。**持ち主が移ったら、確かめられなくても印を外す:** 別の会議の予約（`scheduleNotice`・`abortRestart` の予約し直し）が `true` で戻った時点で、同じ識別子の通知は新しい録音のものに置き換わったので、印を外し、前の停止の取り消しを①・②でやり直さない（識別子が固定なので、やり直すと新しい録音の通知を消し、その後の予約し直しが `false` で戻ると、新しい録音の中断を知らせる通知がなくなる）。別の会議の予約が `false` で戻った場合は持ち主は移らず、印を残して①・②を続ける（新しい録音の通知はまだない）。持ち主が移る予約の直前の①は、その予約より先に実行されるので、前の通知へのやり直しとして行う。置き換えで消えない配信済みの前の通知は、新しい録音の通知と区別できないので消さず、ログに記録して、次の起動の取り消し（下）に任せる。印はメモリ上だけでプロセスが終わると消えるので、**起動のときは印の有無によらず**、最初の予約より前に取り消しを 1 回並べる（新しいプロセスはまだ予約していないので、残っている予約は前のプロセスのもので、消してよい。上の項目の、起動時の復旧の停止の取り消しと重なっても害はない）。プロセスの終了から次の起動までの間は、残った通知が予約の時刻に届きうるが、会議は停止したままで、アプリを開くと起動の取り消しで消え、再開もしない。`restart` の③の `false` で予約し直す規則（§5.3）は再開だけのもので、停止には当てはめない

---

## 8. 入力経路の記録と計測値

満たす要件: FR-REC-08、NFR-PRF-02、NFR-PWR-01、INV-09 ／ 決定: BD-REC-07

`recordRoute(理由)` は、次の 5 つを会議のメタデータ（DB の `route_events` と `meeting.json`。[storage.md](storage.md) §3）に足す: サンプル番号（累積）、入力の種別（§2）、ネイティブの sample rate、チャンネル数、理由（`RouteEventReason`）。機器の名前は記録しない。入力経路は話者ではない（INV-09）。

| 計測値（`usage_metrics`） | 単位 | 記録する時点 |
| --- | --- | --- |
| 開始から取り込み開始までの時間（ms） | 録音ごと | `recordStartLatency` |
| リングバッファのあふれ（回数・フレーム数） | 録音ごと | 停止時 |
| 単調時計の経過時間と「総サンプル数 ÷ 16,000 + 空白区間の合計」の差（ms） | Chunk ごと | Chunk の確定時（補正はしない。TST-DEV-01 ③） |
| 割り込みの回数、再開できなかった回数と理由 | 録音ごと | 停止時 |
| 電池残量・温度状態 | 開始時・停止時と Chunk ごと | Chunk の確定時 |

計測値は数値と閉じた列挙型だけで、D1〜D3 を含めない。

---

## 9. 画面へ渡す値

満たす要件: FR-REC-06、FR-SAV-05、INV-08 ／ 決定: BD-UI-02

録音パイプラインは、次の値を持つスナップショット（`RecordingSnapshot`。`Sendable` の値型）を `RecordingService` 経由で Store へ流す（[ui.md](ui.md) §5.2）。

| 項目 | 内容 |
| --- | --- |
| `state` | 録音セッションの状態（6 つ） |
| `totalSamples` | 累積サンプル数（16 kHz） |
| `closedGapTotalMs` | 閉じた空白区間の長さの合計。開いている空白区間は含めない |
| `inputLevel` | 入力レベル（0〜1） |
| `savedChunks`・`unsavedChunks` | 保存済みの Chunk の数、メモリ上の未保存の Chunk の数 |
| `route` | 入力の種別 |

- 流すのは、状態が変わったときと、前回から 1,600 サンプル（100 ms 分）以上進んだときである。**間引きはサンプル数で数え、タイマーを使わない**（INV-08）。毎秒 10 回を超えない。
- 経過時間は Store が `AudioTimeline.elapsedMs`（[architecture.md](architecture.md) §4）で導く。録音パイプラインは経過時間そのものを渡さない。

---

## 10. セキュリティ

満たす要件: SEC-PRV-01・02、SEC-LOG-03・04、SEC-PLT-07 ／ 脅威: T-04・05・06

| 観点 | 設計 | 要件・脅威 |
| --- | --- | --- |
| 同意のない録音 | 開始は `ConsentConfirmation` を引数に取り、値を作る入口は `confirmedByUser` の 1 つだけ。呼ぶ場所が同意確認の画面の 1 か所であることは、レビューと `grep`・UI テストで確かめる（型では保証しない。§2） | SEC-PRV-02、T-06 |
| マイクを開く範囲 | 有効化は `beginCapture` と `restart` だけ。開始の失敗・再開の失敗・停止のすべての行で、入力の停止と無効化が指示される（§5.2） | SEC-PRV-02 |
| 録音中であることの明示 | スナップショットの状態を画面と Live Activity に出す（§9）。中断は通知で知らせる（§7） | SEC-PRV-02、NFR-UX-03 |
| ロック画面に出る文 | 通知の文言は固定で、差し込む値を持たない（§7） | SEC-PLT-07、T-04 |
| 経路の情報 | 種別だけを記録する。機器の名前と識別子を読まない（§2） | SEC-LOG-03 の趣旨 |
| 音声データ | リングバッファ・変換器・Chunk の組み立ての外へ出さない。ログと計測値は数値と列挙型だけ | SEC-LOG-03 |
| OS のエラー | 説明文を捨て、コードだけを残す（`engineStartFailed(osCode:)` など） | SEC-LOG-04 |
| 利用目的の文言 | `NSMicrophoneUsageDescription`（[dev-environment.md](dev-environment.md) §12.1） | SEC-PRV-01 |

**実装・レビュー時の注意点**（基本設計 [architecture.md](../02-basic-design/architecture.md) §12.2 の NS-03・06・12 と、基本設計 §12 の注意点を、本書の型の単位に具体化したもの）:

| No. | 注意点 | 確かめ方 |
| --- | --- | --- |
| NS-R-01 | `ConsentConfirmation.confirmedByUser` を呼ぶのは、同意確認の Store の 1 か所だけにする。UI テストの差し替えでも呼ばず、同意確認の画面を通す | レビュー。`grep` で呼び出し箇所を数える |
| NS-R-02 | コールバックから呼ばれる関数（`EngineAudioInput.copy` と、`CaptureRingBuffer` の `beginWrite`・`writeChannel`・`endWrite`）に、ロック・メモリ確保・ログ・actor の呼び出し・ファイル I/O を足さない | レビュー（対象はこの 4 つの関数だけ）。TST-DEV-01 |
| NS-R-03 | 録音の経路（`MinutesAudio`）から文字起こしの型を参照しない | ビルド（ターゲットの依存にない。INV-01） |
| NS-R-04 | 経路の記録で `portName`・`uid` を読まない。読むのは `portType` だけ | レビュー |
| NS-R-05 | 通知・Live Activity に渡す値に、文字列の引数を足さない | レビュー、単体（protocol の引数が秒数だけであること） |
| NS-R-06 | セッションを有効化する経路を足すときは、失敗のすべての分岐で無効化されることを、遷移の表の試験に足す | 単体（§11.1 の 9・10） |
| NS-R-07 | 再開で新しい会議を作らない。`restart` は会議 ID を引数に取らない | レビュー |
| NS-R-08 | 試験用の音声は合成する。実機で録った音声をリポジトリと試験記録に入れない | レビュー、`.gitignore`（`*.wav`） |

---

## 11. テスト観点

満たす要件: TST-AUD-01〜06、TST-INT-01〜05・07、TST-GEN-01・05・06・08、TST-DEV-01・02・04、NFR-PRF-01

### 11.1 先に書いて失敗させるテスト（録音の実装の順）

| 順 | テスト | 確かめること | 要件 |
| --- | --- | --- | --- |
| 1 | WAV ヘッダの配置 | 44 バイト・13 項目の値。サンプル数 480,000 で、全体の大きさが 960,036、data が 960,000 | TST-AUD-01 |
| 2 | WAV ヘッダの検証 | 大きさの不一致・形式の違い・data が 0・44 バイト未満を、それぞれの分類で拒否する | SEC-INT-02 |
| 3 | Chunk の境界 | 入力を不規則な長さ（1 サンプル・Chunk より長いブロックを含む）で流し、末尾以外がちょうど 480,000、欠落と重複がないこと。確定の要求を混ぜても、開始位置が連続すること。0 サンプルの確定が Chunk を作らないこと | TST-AUD-03 |
| 4 | 簡易 VAD | 無音が 0・`hasVoice` 偽、既知の振幅の正弦波が計算どおりのレベルになること | FR-REC-03 |
| 5 | リングバッファの順序 | 未処理の音声が残る間に 2 回あふれさせ、あふれの記録が音声の間の正しい位置に出ること。連続するあふれが 1 組になること | NFR-PRF-01 |
| 6 | 記録列の満杯 | 記録列が満杯の間、空きがあっても受け付けずに数え続けること | NFR-PRF-01 |
| 7 | 折り返しと通過帯域 | 48 kHz・44.1 kHz の 12 kHz 正弦波で、4 kHz の成分が −40 dB 以下。1 kHz・3 kHz の振幅が ±0.5 dB 以内。取り出しの大きさを変えても結果が同じ | TST-AUD-02 |
| 8 | 遷移の表の網羅 | 9 つの段 × 16 種類の事象。表の 53 通りだけが許されること。`capturing`・`preparing` の `resumeDenied` が `earlyResumption` を消し、その後の窓の内側の割り込みが自動で再開しないこと。割り込みの遷移（`rebuilding_draining` の `interruptionBegan` を含む）が `stopInput` より前に `recordPendingInterruption(理由, 時刻, 再構築の世代)` を指示すること（`rebuilding_draining` では、再構築の始まりの `openGap` に載せた世代と同じ値。それ以外は nil）。`rebuilding_draining` の割り込みが `openGap` を指示しないこと。（結合）`recordPendingInterruption` が先行の副作用として実行されること: 再構築の始まりの `drainAndFlush` を差し替えで止めた状態で割り込みを届けると、排出の完了を待たずに保存の actor へ記録の永続化が依頼されること。その後に排出を進めると、再構築の空白区間の保存が届いた時点で保存の actor が記録を関連付け、理由 `route_change`・`media_reset` のまま 1 つの空白区間になり、`pendingInterruptions` に記録が残らないこと。録音パイプラインでは `openGap` が済んだが保存の呼び出しを差し替えで止めている間に割り込みが届く順序（関連付けの依頼が空白区間の保存より先に保存の actor に届く）でも、同じく 1 つの空白区間になること。依頼に載った識別子の空白区間がすでに閉じて保存されていても、その空白区間に関連付くこと。識別子の違う空白区間（後の別の再構築のもの）の保存が届いても関連付かないこと。排出を止めたまま終了させた場合に、起動時の復旧が記録から空白区間を作ること。先の割り込みの記録の空白区間の保存を差し替えで止めている間に後の割り込みの記録を届けても、先の記録が `pendingInterruptions` から除かれず（後の記録は末尾に足される）、空白区間の保存が届いた記録だけが除かれること。その状態で終了させると、起動時の復旧が残った記録を列の順にそれぞれ扱い、どちらの記録も黙って失われないこと。`preparing` で割り込みを受けると最初のバッファを待たずに `interrupted_draining` へ進み、遅れた時間切れ（`startFailed`）が拒否されて会議が消えないこと。再開の勧めが開始より先に届く順序（窓の内側）で、排出の後に `interrupted_resuming` へ進むこと。再開の直後に重複した勧めが届き、窓の内側で次の割り込みが来た場合に、再開を試みて失敗すれば `interrupted_waiting` へ進むこと。窓の外の古い勧め・前面への復帰（`resumeRequested`）の後の割り込みが自動で再開しないこと。再構築の遷移が `stopInput` より前に `scheduleNotice` を指示し、成功で取り消されること。`scheduleNotice` も先行の副作用として実行されること: 再構築の始まりの `drainAndFlush` を差し替えで止めた状態で割り込みを届けると、排出の完了を待たずに予約が呼ばれ、予約の呼び出しが記録の依頼より先であること。予約の呼び出しを差し替えで止めても、記録の依頼が出ること。止めた予約が戻る前に `restart` の③に届くと、予約が戻ってから取り消され（再開の後に予約が残らない）、上限を過ぎても戻らなければ③の失敗（`restartFailed(cancel_notice)`）になり、`abortRestart` が同じ識別子で予約し直すこと（予約の待ちと取り消しを合わせて 1 つの上限で数え、③の待ちが上限の 2 倍にならないこと）。予約の呼び出しを 2 つ（再構築の始まりと、その途中の割り込み）止めたまま `restart` の③に届くと、2 つとも戻ってから取り消され、1 つだけ戻した時点では取り消しが呼ばれないこと。待ちの途中で停止すると、③の取り消しが呼ばれず、残りの段が行われないこと。割り込みの遷移が `sealPartialChunk` の直後（`openGap`・`post(drainCompleted)` より前）に `markInterruptionDrained` を指示すること（`rebuilding_draining` の割り込みを含む）。（結合）停止の経路の取り消し（§7）: 予約の呼び出しを止めたまま停止すると、取り消しが予約の後に呼ばれ（呼び出しの記録で、予約 → 取り消しの順）、停止の後に予約が残らないこと。上限（`stopNoticeCancelTimeoutMs`）を過ぎても予約が戻らなければ、停止は取り消しの完了を待たずに `stopCompleted` まで進み、予約し直しが指示されないこと。その後に予約を戻すと、残した取り消しが実行されて予約が残らないこと。予約を戻す前に次の録音を始めて割り込みを届けると、次の録音の予約が遅れた取り消しの後に呼ばれ、次の録音の予約が残ること。取り消しを `false` で戻すと（上限の前と、上限を過ぎた後のそれぞれ）、予約し直しが指示されず、同じ枠の中で次の呼び出しより前に呼び直されること。上限の後の枠を `false` で止めている間に次の録音を始めて割り込みを届けても、次の録音の予約が呼び直しの後に呼ばれ、予約が残ること。`stopNoticeCancelAttempts` 回とも `false` なら、未解決の印が立って枠が終わり、次の録音の予約の直前に取り消しが 1 回呼ばれ（呼び出しの記録で、取り消し → 予約の順）、予約が残ること。その取り消しを `false` にしても、次の録音の予約が `true` で戻れば印が外れ、次の録音の予約し直し（`abortRestart`）の前にも、録音していない状態での前面への復帰でも、前の停止の取り消しが呼ばれないこと（予約し直しを `false` にしても、新しい録音の通知が前の停止の取り消しで消されないこと）。次の録音の予約が `false` で戻った場合は印が残り、次の呼び出しの直前に取り消しが呼ばれること。印がある間に、録音していない状態で前面への復帰を届けると取り消しが 1 回呼ばれ、`true` なら印が外れること。印のない新しいキューでも、起動のときに最初の予約より前に取り消しが 1 回呼ばれること | TST-INT-01〜05、TST-GEN-06 |
| 9 | 古い世代 | 世代の合わない完了が、どの段でも拒否されること。入力の閉鎖の手続きの①の後に、閉鎖した世代のリングバッファへ書いたサンプル（印を立てる前に印を読んだ tap の書き込みを模す）が、Chunk に入らずに捨てられること | TST-GEN-05 |
| 10 | 割り込みの開始の並び | 通知の予約が先頭、空白区間の開設が短い Chunk の確定の後にあること。排出の途中で届いた再開の要求が保留され、排出の完了で再開が始まること。保留の後に `resumeDenied` が届くと保留が取り消され、`interruptedNotResumed` が報告され、排出の完了で `restart` せずに `interrupted_waiting` へ進むこと | TST-INT-01 |
| 11 | 再開の失敗 | 4 つの段のそれぞれで失敗させ、入力の停止・保持分の破棄・無効化が指示されること。通知の予約し直しが `cancel_notice`・`close_gap` のそれぞれで指示され、①・②（セッション・入力）の失敗では指示されないこと（§5.3） | TST-INT-02 |
| 12 | 停止の並びと理由 | `capturing`・`interrupted_waiting`・`rebuilding_draining`・`rebuilding_restarting` のそれぞれから、同じ並びの停止が指示されること。`interrupted_resuming`・`rebuilding_restarting` で停止した場合（結合）: ②の後に再開後のサンプルを届けてから停止すると、残りの段が行われず `restartSucceeded` が届かず、そのサンプルが末尾の Chunk に入り、空白区間が再開後の最初のサンプルで閉じること。停止の要求の後・入力を止める前に取り込んだサンプル（取り込みの時刻が停止時刻以後）が末尾の Chunk に入らないこと。再開後のサンプルがすべて停止時刻以後なら、空白区間が停止時刻で閉じること。ホスト時刻を無効にし（`hostTimeIsArrival: true`）、停止時刻より前に取り込んだバッファを、停止の要求の後・入力を止める前に `beginWrite` で受け付けさせ、停止の後に取り出させると、そのサンプルが捨てられずに末尾の Chunk に入り、空白区間が停止時刻で閉じること（届いた時刻・取り出した時刻を停止の境目に使わないこと）。②の前に停止すると、空白区間が停止時刻で閉じ、新しい入力のサンプルが Chunk に入らないこと。`.stopRequested(.manual)`・`.stopRequested(.diskFull)`・`.stopRequested(.writeFailed)`・`.stopRequested(.noInput)` を受け付け、`submitMeetingStop` に同じ理由が渡ること（`write_failed` の並びが `disk_full` と同じであること）。`terminated` を受け付けないこと | TST-INT-07 |
| 13 | 入力の喪失 | 再構築で使える入力がなければ、停止理由 `no_input` で停止の並びが指示されること | TST-INT-04 |
| 14 | 保留した事象の配り直し | §5.2 の表のとおり、段ごとに分けて確かめる。①`preparing` で届いた割り込み（`interruptionBegan`）は保留されず、最初のバッファを待たずに `interrupted_draining` へ進み（世代+1。保留した事象は捨てる）、遅れた `firstBufferArrived`・`startFailed` が拒否されること。②`preparing` で届いた構成の変更（`configurationChanged`・`mediaServicesReset`）は保留され、`firstBufferArrived` の後に配り直されること。③`interrupted_resuming`・`rebuilding_restarting` で届いた割り込みと構成の変更は保留され、`restartSucceeded` の後に配り直されること | TST-INT-01・05 |
| 15 | sample rate の変化（結合） | 合成音声を 48 kHz で流し、途中で 24 kHz に変えて再構築する。出力のサンプル番号が連続し、空白区間が 1 つ記録されること | TST-AUD-05 |
| 16 | 時刻の正（結合） | 録音の途中で壁時計を進める・戻す。Chunk の位置が変わらないこと | TST-AUD-06 |
| 17 | 割り込みと再開（結合） | 差し替えたセッションで割り込みを流す。割り込み前の音声が短い Chunk になり、再開後のサンプルが次の連番の Chunk に入り、空白区間の長さが手動の時計で進めた分になること | TST-INT-01、FR-INT-01 |
| 18 | 開始の失敗・開始の取り消し（結合） | 入力の開始を失敗させる・最初のバッファを届けない。`idle` に戻り、無効化が呼ばれ、会議が残らないこと。`preparing` で停止を要求すると、`stop_requested` を経ずに同じ後始末で `idle` に戻り、その後に届いた最初のバッファ・開始の失敗が拒否されること。入力の開始の呼び出しを戻さないまま停止すると、閉鎖の手続きが行われ、後始末の前の `startRequested` が拒否されること。差し替えたセッションの `configureAndActivate()` を戻さないまま停止すると、時計の注入で `sessionDeactivateTimeoutMs` を過ぎた後に `stopCompleted` が届き、問題 `microphone_close_unconfirmed` が出ること。その後に有効化を戻すと、並べた無効化がその後に実行されること（停止の並びはそれを待たない）。次の録音の有効化が、その無効化より前に実行されないこと | SEC-PRV-02 |
| 19 | 単体での再生（結合） | 保存した Chunk を `AVAudioFile` で開き、長さが記録と一致すること | TST-AUD-04 |
| 20 | 割り込みの記録と空白区間の順序（結合） | 保存の actor の差し替えで依頼の届く順を決める。①通常の割り込みで、同じ識別子の空白区間の保存（置き換えの取引）を記録の依頼より先に届け、その永続化が済んだ後に記録が届いた場合は、記録が `pendingInterruptions` に足されず、`meeting.json` の最新の世代にその識別子の記録が残らないこと。①'空白区間の保存は届いたが永続化が済んでいない（書き込みを止める・失敗させる。DB の取引は確定させ、`meeting.json` の書き込みだけを止める・失敗させる場合を含む）間に記録が届いた場合は、記録が足されて永続化され、その空白区間を含む `meeting.json` の世代を書き終えた時点（最初の試行・再試行のどちらでも）で記録が除かれること。永続化が済む前に終了させると、`meeting.json` に記録が残り、起動時の復旧で空白区間が 1 つだけになること（DB の取引の確定の後・`meeting.json` の書き込みの前に終了させた場合も同じで、空白区間を足した `meeting.json` の世代で記録が除かれること。その状態で DB を壊して作り直させても、記録が失われず、空白区間が 1 つだけになること）。②再構築の途中の割り込みで、空白区間の保存が先に届いている場合、記録が先に `pendingInterruptions` に足されて `meeting.json` の書き込みが依頼され、`meeting.json` の書き込みが済むまで DB の関連付けの取引が始まらず（書き込みを失敗させると取引が行われず、書き直しの後に行われること）、`meeting.json` の書き込みが済む前（失敗・途中）に終了させた場合は DB の関連付けの取引が行われていないこと（メモリ上の記録が終了の後に残ることは求めない）。書き込みが済んだ後に、DB の関連付けの取引を失敗させる・取引の確定の前に終了させると `meeting.json` に記録が `awaitedRebuildGeneration` つきで残り（終了の後の起動時の復旧で、保存済みの再構築の空白区間に関連付けられ、新しい空白区間は作られず、記録に排出の完了の印がなければ（割り込みの排出を差し替えで止め、`markInterruptionDrained` の前に終了させる）、長さが不明の欠落 `interruption_drain` が音声の末尾に 1 件だけ作られ（Barrier が不成立になり、承認を求められる）、記録が失われないこと。取引の確定の後・記録の削除の前に終了させた場合も同じであること。印を永続化してから終了させた場合は、再構築の空白区間の後に音声がなくても（割り込みのまま終了させる）、関連付けられて記録が除かれ、欠落が作られないこと。関連付けの取引を失敗させたまま録音を続け、再構築の空白区間を閉じる保存（DB と `meeting.json`）を済ませ、その後の Chunk を保存してから終了させた場合も、関連付けられて記録が除かれ、欠落が作られないこと。閉じる保存を DB と `meeting.json` の両方で失敗させたまま後の Chunk を保存してから終了させた場合は、関連付けも記録の削除も行われず、記録が残って空白区間が開いたまま残ること（下の⑦の場合。一方だけで閉じていれば、閉じた値で関連付けて記録を除く。どちらも⑦で確かめる）。再構築の空白区間の保存の前に終了させた場合は、開始位置が未確定の割り込みの記録として空白区間が 1 つだけ作られ、記録に排出の完了の印がなければ欠落 `interruption_drain` が 1 件作られ、印を永続化してから終了させた場合は欠落が作られないこと）、取引が確定し、排出の完了の印を含む `meeting.json` の世代を書き終えた後にだけ記録が除かれて空白区間の `interruptionId` に入ること（記録の理由と事象時刻も同じ世代で `interruptionReason`・`interruptionEventAt` に入り、空白区間の理由と開始は再構築のままであること。その後に DB を壊して作り直させても、両方の欄が `meeting.json` から戻ること）（割り込みの排出を差し替えで止めて、取引を先に確定させると、印を含む世代を書き終えるまで記録が除かれず、その間に終了させると、起動時の復旧で関連付けられて欠落 `interruption_drain` が 1 件作られること。印を含む世代の書き込みを先に済ませてから取引を確定させると、確定の直後に除かれること）。②で取引を失敗させた後、次の Chunk の確定で関連付けが再試行されること。③停止の後に記録が残る（関連付けの取引・空白区間の永続化を失敗させ続ける）間は、確定（Barrier の評価）も例外確定も始まらず、前面への復帰・確定の再試行の操作で再試行されて記録が解消した後に確定へ進むこと。再構築の空白区間に関連付ける記録に印がないまま `stopCompleted` まで進めた場合も、確定の再試行で印が付いて永続化されてから記録が除かれ、欠落が作られずに確定へ進むこと。`stopCompleted` の後も待つ空白区間が届かない記録は、確定の再試行で空白区間 1 つになり、記録に排出の完了の印がなければ `interruption_drain` も 1 件作られて Barrier が不成立になること（印があれば欠落は作られないこと）（欠落を含む `meeting.json` の世代が書き終わるまで DB の取引が始まらず、その後にだけ記録が除かれること）。④欠落を作る解消（起動時の復旧のⓑ・ⓓ、確定の再試行のⓒ）を、欠落と空白区間を入れた `meeting.json` の書き込みの後・DB の取引の後・記録を除く書き込みの前のそれぞれで終了させてから起動時の復旧を実行すると、どの場合も空白区間と `unknownLengthLosses` の欠落が 1 つずつになり、記録が除かれ、欠落が失われないこと（DB の空白区間だけが残って欠落のない状態にならないこと）。2 回続けて復旧しても増えないこと。`finalized` の会議の `meeting.json` に記録を置いて起動すると、状態・`lossRecord`・空白区間が変わらず、記録が残り、不整合として記録されること。⑤排出の完了の印: 割り込みの排出・短い Chunk の確定が終わった後に、記録に印（`drainFinished`）の付いた `meeting.json` の世代が書かれ、確定を失敗させて未保存にした場合は、その世代に未保存の記録も入っていること。印を付けても記録が列から除かれないこと。通常の割り込みで、印を永続化した後・空白区間の永続化の前に終了させると、起動時の復旧（ⓓ）が空白区間を 1 つ作って欠落を作らず、印の前に終了させると空白区間と欠落を 1 つずつ作ること。印の世代に排出の完了の位置（`drainedAtSample`）が入り、その値が直後の `openGap` の位置と同じであること。⑥排出の完了の位置: 印を永続化した後に置き換えの取引（DB の取引と `meeting.json` の書き込み）を失敗させ、録音を再開して後の Chunk を保存してから、空白区間の再試行の前に終了させる。起動時の復旧（ⓓ-2）が空白区間を再開の後の音声の末尾に作らず、欠落も作らず、記録を残し、会議が自動では確定しないこと（起動時の復旧の手順 6 で Barrier が `unresolvedInterruptions` で不成立になって確定待ちに残り、停止理由が `terminated` であること。確定の再試行のⓒでも同じく残ること。2 回続けて復旧しても空白区間・欠落が増えないこと）。承認すると（UD-11）、排出の完了の位置に長さと終了時刻が「不明」・再開したかが「はい」の空白区間が 1 つだけでき、記録が除かれ、`acknowledged_loss` で確定すること。後の Chunk を保存する前に終了させた場合（ⓓ-1）は、空白区間が排出の完了の位置に 1 つだけでき、記録が除かれること。⑦閉じていない再構築の空白区間（ⓑ）: 再構築の途中の割り込みの記録に印を永続化し、再構築の空白区間を閉じる保存（DB と `meeting.json` の両方）を失敗させ、録音を再開して後の Chunk を保存してから終了させる。起動時の復旧のⓑが記録を除かず、関連付けも欠落も作らず、その空白区間を開いたまま残し、照合 g の最後に閉じないこと（会議は⑥と同じく自動では確定せず、停止理由が `terminated` で、確定の再試行のⓐでも残ること。承認すると、2 つ目の空白区間を作らず、その空白区間が長さ「不明」で閉じて記録が関連付けられ、記録が除かれること）。後の Chunk の保存も失敗させ、空白区間の後の音声が未保存の記録の元の範囲だけの状態で終了させた場合も、起動時の復旧のⓑと確定の再試行のⓐのどちらでも関連付けも記録の削除も行われず、Barrier が `unresolvedInterruptions` で不成立になり、承認すると空白区間が長さ「不明」・再開「いいえ」で閉じて記録が関連付けられること（後の音声が承認の後に残らないので、末尾の空白区間になる。[storage.md](storage.md) §6.3 の①。確定の再試行が保存済みの Chunk だけを見て、承認なしに関連付けて記録を除かないこと）。DB と `meeting.json` のどちらか一方で閉じていれば（DB の取引の後・`meeting.json` の書き込みの前に終了させる）、閉じた値で関連付けて記録を除き、記録を除いた `meeting.json` の世代に閉じた値（長さ・終了時刻・再開したか）が入っていること（その後に DB を `meeting.json` から作り直しても、開いた空白区間ができず、照合 g の後段が長さ「不明」で閉じないこと）。後の Chunk を保存する前に終了させた場合は、印があれば欠落を作らずに関連付けて記録を除くこと。⑦と同じく再構築の空白区間を閉じる保存を失敗させ、録音を再開して後の Chunk を保存してから終了させ、その前に印の永続化も失敗させた場合（`drainFinished` が false のまま）は、記録と開いた空白区間が残ったまま、欠落 `interruption_drain` が記録の識別子で 1 件だけ足され（その `meeting.json` の世代で空白区間が変わらず、`interruptionId` が入らず、DB の取引が行われないこと。欠落の `position` が再構築の空白区間の位置より前に始まる保存済みの音声の末尾（空白区間の位置以下）になること。`followingSequence` は、空白区間の位置を Chunk の境目に置いた場合（位置を決めた Chunk が空白区間の位置までに終わる）はその Chunk の連番 + 1、空白区間の位置を Chunk の途中に置いた場合（その Chunk が空白区間をまたいで再開の後まで続き、`position` を空白区間の位置で頭打ちにする）はその Chunk の連番になること（[storage.md](storage.md) §9 の照合 g のⓑ。両方の位置で確かめる）。どちらでも、`position` と `followingSequence` が再開の後の音声の末尾とその連番 + 1 にならないこと。承認の後の `lossRecord` の項目も同じ位置と連番を持つこと）、もう一度復旧しても（欠落がすでにある記録でも）ⓑで判定されて記録が残り、関連付けも記録の削除もされず、欠落も 1 件のままで、欠落だけの書き込みが行われないこと。承認の前の書き出しの目録で、その空白区間が `gaps` に識別子なし・長さ `null` で 1 つだけ入り、記録が `unresolvedInterruptions` に入ること（DB の空白区間に識別子が残っていても）。承認すると、その欠落が `lossRecord` に入ること。起動時の欠落だけの書き込み（`meeting.json` の世代）を失敗させた場合は、起動時の復旧の手順 6 が Barrier を評価せず（承認を求めず）確定待ちに残ること。その後の確定の再試行（前面への復帰・確定の再試行の操作）で、その書き込みも失敗させれば承認を求めずに確定待ちに残り、成功させれば欠落を含む世代を書き終えた後にだけ Barrier が `unresolvedInterruptions` と `unknownLengthLosses` で不成立になり、承認すると `lossRecord` に `interruption_drain` の項目が入ること（欠落を示さないまま承認・確定へ進まないこと） | TST-INT-01、NFR-REL-04 |

### 11.2 合成音声と差し替え

| 部品（`MinutesTestSupport`） | 内容 |
| --- | --- |
| `SyntheticAudio.sine(frequency:amplitude:sampleRate:frames:)` | 既知の周波数・振幅・長さの正弦波（Float32） |
| `SyntheticAudio.silence(frames:)`・`whiteNoise(seed:frames:)` | 無音と、種を固定した雑音（同じ種から同じ値。TST-GEN-07） |
| `ScriptedAudioInput` | 形式と、ブロックの大きさの並びを指定して、合成音声を `sink` へ書く。`prepare`・`start` の失敗を指定できる |
| `FakeAudioSession`・`NoticeSchedulerSpy` | §3.1 |

- 取り出しは、テストが `drainOnce()` を直接呼んで進める（[architecture.md](architecture.md) §7.2）。合図も実時間も待たない。
- 合否は数値で決める（振幅・サンプル数・位置）。聞いて確かめる試験にしない。
- 日本語の発話の合成音声（TST-STT-07 用）は実機で作る（[transcription.md](transcription.md) §11.2）。リポジトリには入れない。

### 11.3 実装前に確かめたこと（2026-11-16）

| 項目 | 結果 |
| --- | --- |
| ビルド | 本書のコード片（§2〜§5）を一時の Package に置き、Swift 6.4.2・Swift 6 言語モード・警告をエラーとして扱う設定でビルドできた |
| アプリ側のコード | `SystemAudioSession`（§3.3）を、既定の分離を MainActor にした設定で、iOS 27.2 SDK に対してビルドできた（`xcodebuild` の `generic/platform=iOS`） |
| テスト | 15 件が通った（WAV・Chunk の境界・VAD の 3 件、遷移の表・世代・副作用の並びの 6 件、リングバッファの 2 件、変換の 3 件、待ち合わせの差し替えの 1 件ほか） |
| 遷移の表 | 9 段 × 15 種類の事象のうち、許されるのは 45 通りで、当時の §5.2 の表と一致した（その後の改訂で表は 52 通り（16 種類の事象）になった。改訂後の表ではテストしていない） |
| リングバッファ | 容量 8,000 フレームで、6,000 を書いた後に 3,000 と 2,500 を続けて落とし、64 を読んでから 50 を書き、4,000 を落とした。読み手には「6,000 フレーム → あふれ 5,500 → 50 フレーム」の順で届き、末尾のあふれ 4,000 は入力の停止後に読めた |
| 変換（Mac 上の `AVAudioConverter`） | 48 kHz・44.1 kHz の 12 kHz 正弦波（振幅 0.5）で、出力の 4 kHz の成分は Int16 の量子化で 0 になった（−40 dB の基準を満たす）。1 kHz・3 kHz の振幅の差は ±0.001 dB 以内。2 秒の入力から、ちょうど 32,000 サンプルが出た |

**設計・実装時の注意点:**

- 遷移の試験は、通知の順序が入れ替わった場合（終了が先に届く、同じ通知が 2 回届く）を含める。2 回目の通知は、表にない組み合わせとして拒否される。ただし OS の再開の勧め（`resumptionRecommended`）は、`capturing` でも受け付けて時刻を覚える（§5.2。終了が先に届く順序を拾うため）。再開の直後に重複して届いた勧めの後、窓（`earlyResumptionWindowMs`）の内側で次の割り込みが来ると、排出の後に自動で再開を試み（`interrupted_resuming`）、割り込みが続いていて失敗すれば `interrupted_waiting` へ進んで中断を知らせる（窓を短くして、この誤った試みを抑える。窓の外なら覚えた勧めは捨てられる）。
- 変換の測定は Mac 上の結果である。実機の変換器でも同じ試験を通す（TST-AUD-02 はシミュレータと実機の両方で実行する）。
- リングバッファの試験は 1 本のスレッドで順序を確かめるものである。書き手と読み手が同時に動く場合の正しさは、原子操作の順序づけ（§4.1）と実機の長時間録音（TST-DEV-01 ③。記録のない欠落がないこと）で確かめる。

### 11.4 シミュレータで確かめられないこと

| 事項 | 単体での扱い | 実機での確認 |
| --- | --- | --- |
| 割り込みの通知（iOS 27 の 2 つの通知）が届く順序と内容 | 事象を差し替えて、あらゆる順序を流す | TST-DEV-02（着信に出る / 出ない・Siri・アラーム）。届いた通知と理由を記録する |
| 経路の切断で録音が続く | 構成の変更の事象を流す | TST-DEV-04 |
| ロック中・バックグラウンドで 60 分録音できる | — | TST-DEV-01 |
| 中断通知が届く | 予約と取り消しの呼び出しを記録する | TST-DEV-02・12 |
| 失敗の後に OS の録音インジケータが消える | 無効化の呼び出しを記録する | TST-DEV-02 |

---

## 12. 要件 ID ↔ テストの対応表

満たす要件: TST-GEN-03 ／ 決定: UD-06

状態はすべて「未実装」である（実装の作業で、テスト名と状態を書き換える）。

| 要件 | テスト（Suite / 表示名の先頭） | 置き場所 | 状態 |
| --- | --- | --- | --- |
| FR-REC-01、TST-AUD-01 | 録音の純粋ロジック / TST-AUD-01 WAV ヘッダは 44 バイトで… | MinutesDomainTests | 未実装 |
| SEC-INT-02 | 録音の純粋ロジック / SEC-INT-02 不正なヘッダは分類して拒否される | MinutesDomainTests | 未実装 |
| FR-REC-01・03、TST-AUD-03 | 録音の純粋ロジック / TST-AUD-03 入力の区切り方によらず… | MinutesDomainTests | 未実装 |
| FR-REC-03、INV-07 | 録音の純粋ロジック / FR-REC-03 無音は 0、フルスケールの正弦波は有声になる | MinutesDomainTests | 未実装 |
| FR-REC-02、TST-AUD-02 | 変換 / TST-AUD-02 折り返しの成分と通過帯域の振幅を測る | MinutesAudioTests | 未実装 |
| FR-REC-01、TST-AUD-04 | 録音パイプライン / TST-AUD-04 保存した Chunk を単独で開ける | MinutesAudioTests | 未実装 |
| FR-REC-02・04、TST-AUD-05 | 録音パイプライン / TST-AUD-05 sample rate が変わっても位置が連続する | MinutesApplicationTests | 未実装 |
| FR-REC-04、INV-08、TST-AUD-06 | 録音パイプライン / TST-AUD-06 壁時計を動かしても Chunk の位置は変わらない | MinutesApplicationTests | 未実装 |
| NFR-PRF-01 | リングバッファ / NFR-PRF-01 未処理の音声が残る間に 2 回あふれても… | MinutesAudioTests | 未実装 |
| FR-INT-01・02、TST-INT-01 | 録音セッションの状態遷移 / TST-INT-01 表にある遷移は許され… | MinutesDomainTests | 未実装 |
| FR-INT-01、TST-INT-01、NFR-REL-04 | 割り込みの記録 / TST-INT-01 空白区間の保存が先に届いた割り込みの記録は足さない、NFR-REL-04 再構築の空白区間への関連付けは DB の取引の確定まで記録を除かない（§11.1 の 20） | MinutesStorageTests | 未実装 |
| FR-INT-02、TST-INT-02 | 録音セッションの状態遷移 / TST-INT-02 空白区間を閉じる段で再開に失敗したら… | MinutesDomainTests | 未実装 |
| FR-INT-03、FR-REC-08、TST-INT-03 | 録音セッションの状態遷移 / TST-INT-03 構成の変わらない経路の変更は記録だけを指示する | MinutesDomainTests | 未実装 |
| FR-INT-03・05、TST-INT-04 | 録音セッションの状態遷移 / TST-INT-04 使える入力がなければ no_input で停止する | MinutesDomainTests | 未実装 |
| FR-INT-04、TST-INT-05 | 録音セッションの状態遷移 / TST-INT-05 リセットの後は作り直して再開する | MinutesDomainTests | 未実装 |
| FR-INT-05、TST-INT-07 | 録音セッションの状態遷移 / TST-INT-07 停止は、排出・保持分の破棄… | MinutesDomainTests | 未実装 |
| FR-INT-06、TST-INT-06 | 録音の開始 / TST-INT-06 権限がなければ microphoneDenied を返す（画面の導線は [ui.md](ui.md) §11） | MinutesApplicationTests | 未実装 |
| FR-REC-07 | 録音の開始 / FR-REC-07 録音中の開始は alreadyRecording を返す | MinutesApplicationTests | 未実装 |
| FR-CNS-02 | 録音の開始 / FR-CNS-02 同意確認の時刻が会議に記録される | MinutesApplicationTests | 未実装 |
| FR-REC-06 | 録音パイプライン / FR-REC-06 スナップショットは 1,600 サンプルごとに流れる | MinutesApplicationTests | 未実装 |
| NFR-PRF-02 | 録音の開始 / NFR-PRF-02 開始から最初のバッファまでの時間が記録される | MinutesApplicationTests | 未実装 |
| SEC-PRV-02 | 録音の開始 / SEC-PRV-02 開始に失敗したら無効化され、会議が残らない | MinutesApplicationTests | 未実装 |
| SEC-PLT-07 | 中断通知 / SEC-PLT-07 予約の引数は秒数だけである | MinutesApplicationTests | 未実装 |
| TST-GEN-05 | 録音セッションの状態遷移 / TST-GEN-05 世代の合わない完了は… | MinutesDomainTests | 未実装 |
| TST-GEN-08 | 合成音声 / TST-GEN-08 同じ種から同じ雑音ができる | MinutesAudioTests | 未実装 |
| FR-REC-05、NFR-REL-01、NFR-PWR-01 | 実機試験 TST-DEV-01 | 実機 | 未実施 |
| FR-INT-01・02 | 実機試験 TST-DEV-02 | 実機 | 未実施 |
| FR-INT-03 | 実機試験 TST-DEV-04 | 実機 | 未実施 |
| SEC-PRV-01 | 設定の検査（[dev-environment.md](dev-environment.md) §8） | 静的解析 | 作業単位 2 の後 |

---

## 13. 基本設計の申し送りの解決

満たす要件: NFR-MNT-04

基本設計 [recording.md](../02-basic-design/recording.md) §14 の 8 項目。

| 申し送り | 解決 | 節 |
| --- | --- | --- |
| リングバッファの実装（原子操作の方法）と、取り出しを起こす合図の方式。あふれの記録列の容量と、記録列自体があふれた場合の扱い | `Synchronization.Atomic` のカウンタで、書き手と読み手が自分の側だけを進める。合図は周期 100 ms（architecture.md §7.2）。記録列は 64 組で、満杯の間は音声も受け付けずに数え続ける | §4.1 |
| 変換器の設定値、モノラル化の方法、入力形式が変わるときの吐き出しの手順 | 品質は最大・方式は Mastering。モノラル化は取り出しの段で全チャンネルの平均。形式が変わるときは、排出 → 吐き出し → 作り直しの順で、吐き出した変換器は使わない | §4.3 |
| 状態遷移の表（状態 × 事象 × 副作用）の全件 | 9 つの段 × 16 種類の事象のうち 53 通りを許す。副作用は 19 種類 | §5 |
| 空白区間の理由の一覧（割り込みの理由、`overrun`、`route_change`、`media_reset`） | 6 つ（`interruption`・`built_in_mic_muted`・`route_disconnected`・`overrun`・`route_change`・`media_reset`） | §6 |
| 中断通知の文言と予約までの時間 | 題名「録音が中断しています」、本文「アプリを開くと再開を試みます。」、60 秒。差し込む値は持たない | §7 |
| 割り込みの開始の処理（停止要求がない場合を含む）・再構築の④（作り直しと入力の開始の呼び出し）・再構築の途中に届いた停止の待機・割り込みの終了の①〜④の呼び出しの待機・停止の経路で空白区間を閉じる処理の待機・割り込みの終了の②の後で④の前に届いた停止での末尾の Chunk の確定の待機の時間の上限（§5.1） | 順に 5 秒・3 秒・5 秒・3 秒（1 つごと）・5 秒・5 秒。`RecordingTuning` の値で、注入した `Scheduler` で測る | §2・§5.4 |
| 入力の閉鎖の手続き（§5.1）の手段（戻っていない呼び出しを待たずに入力を閉じ、閉じたことを確かめる方法）と時間の上限 | 世代ごとの閉鎖の印（原子操作）で tap がサンプルを捨て、取り出し側が印の設定と同じ排他の中で閉鎖済みの世代のサンプルを Chunk に渡さずに捨て（印を読んだ後の tap の書き込みも Chunk に入らない）、`AudioInput.close(generation:)` で停止と取り外しを指示し、`isClosed(generation:)` で入力の停止と tap の取り外しを確かめてからセッションを無効化する。上限 2 秒。確かめられなければ `microphone_close_unconfirmed` を表示して確認を続ける | §5.4 |
| 割り込みの記録（事象時刻・理由・未確定の開始位置）の形式と置き場所（§5.1。起動時の復旧が読む。[storage.md](storage.md) §8）。永続化できなかった割り込みの記録のメモリ上の保持と再試行、空白区間の記録で置き換える取引の形（§5.1） | `meeting.json` の `pendingInterruptions`（識別子・事象時刻・理由の列。後の記録で先の記録を置き換えない）。保存の actor のメモリ上に持ち、再試行は `meeting.json` の新しい世代の書き込み。置き換えは、メモリ上で同じ識別子の記録だけを除いて同じ識別子の空白区間を足し、DB の取引 → `meeting.json` の 1 回の置き換えで行う | §5.4、[storage.md](storage.md) §3.1・§5.1 |

---

## 14. 断定しない事項・確かめていない事項

満たす要件: FR-REC-02・05、FR-INT-02・03、NFR-REL-01、NFR-PRF-01 ／ 制約: CON-02

| 事項 | 状態 | 確かめる時期・方法 |
| --- | --- | --- |
| iOS 27 の 2 つの通知（無効化・再開の勧め）が、着信・Siri・アラームのそれぞれで届く順序と内容 | SDK の宣言を読み、ビルドできることだけを確かめた。実機では受け取っていない | TST-DEV-02。届かない場合に備え、前面への復帰でも再開を試みる |
| 割り込みの開始より先に届いた再開の勧めを、その割り込みの終了とみなす窓（`earlyResumptionWindowMs`。初期値 2 秒） | 設計値（実測していない）。終了が先に届く順序が実機で起こるか、起こるならその間隔も分かっていない | TST-DEV-02 で、届いた通知の順序と間隔を記録して見直す |
| 無効化の原因が「アプリ自身」のときに、割り込みとして扱わなくてよい | SDK の列挙の説明による | TST-DEV-02（停止の後に割り込みの記録が増えないこと） |
| 実機の `AVAudioConverter` の変換品質 | Mac 上でだけ測った | TST-AUD-02 を実機でも実行する。満たさなければ FIR を移植する（BD-REC-03） |
| リングバッファ 5 秒分・合図 100 ms で、あふれが起きない | 確かめていない | TST-DEV-01（あふれの回数を記録する） |
| tap のバッファ長（要求値 100 ms）で届く実際の長さ | 確かめていない。長さは毎回読むので、設計は長さに依存しない | 録音の実装（計測値に記録する） |
| 最初のバッファの上限 3 秒・通知の 60 秒が妥当 | 設計値 | TST-DEV-01・02 の結果で見直す |
| 簡易 VAD の数値（−60 dBFS・0.15・200 ms・100 ms） | 本書で定めた設計値。Minutes P1 の実装とは照合していない（参照元のリポジトリが手元にない） | 文字起こしの結果と突き合わせて見直す。P2 で FR-STT-10 に使う前に再確認する |
| category `record`・mode `default` が会議の録音に最適 | 基本設計 §11 のまま | 実機で比較して記録する |
| `activate()`・`deactivate(options:)`（iOS 27 の非同期の API）の所要時間 | 確かめていない | 計測値（開始までの時間）で見る |
| 2026-11-27〜30 に変えたコード片（§2 の `RecordingTuning`・`ConsentConfirmation` の注記、§3 の `AudioInput`・`CaptureSink`、§4.1 の `RingRead`・`CaptureHostTime`・`CaptureRingBuffer`（取り込みの時刻。11-30 に届いた時刻の印を追加）、§4.2 の `EngineAudioInput`、§4.5 の `WAVHeader.validate`、§5.1 の `RecordingEvent.resumptionRecommended`・`RecordingSession.earlyResumption`・`RecordingEffect.recordPendingInterruption`、§5.2 の `capturing`、11-30 に足した `RecordingTuning.sessionDeactivateTimeoutMs`、12-01 に足した §3.1 の `InterruptionNoticeScheduling.isAuthorized()`、12-08 に足した `RecordingTuning.stopNoticeCancelTimeoutMs`・`RecordingEffect.markInterruptionDrained`（§5.2 の `capturing` の並びを含む）、12-09 に足した `RecordingTuning.stopNoticeCancelAttempts`）がビルドできる | ビルドしていない（§11.3 の確認は、それより前の版のもの） | 録音の実装の最初に確かめる |
| tap に届くバッファのホスト時刻を、空白区間の長さに使う単調時計の値に直せる（§4.1 の取り込みの時刻） | 確かめていない。tap はホスト時刻をそのまま渡し（§4.2）、リングバッファは最初のフレームの値を 1 回だけ記録して `read` の結果で返す（§4.1）。単調時計の値への直し方は決めていない: ホスト時刻はスリープ中に進まない時計なので、直し方（取り込みの直後に両方の時計を読んで差を足すなど）を実装で決める。ホスト時刻が無効なときに tap が読む `mach_absolute_time()` が、`AVAudioTime` のホスト時刻と同じ時計であること、無効になる頻度も確かめていない（計測値で数える） | 録音の実装（Mac）と TST-DEV-02（数分の中断の空白区間の長さ） |
| §5.4 の待機の時間の上限（5 秒・3 秒・2 秒）と、停止の取り消しの呼び直しの回数（`stopNoticeCancelAttempts`。3 回。§7）が妥当 | 設計値 | TST-DEV-01・02 の結果で見直す |
| 戻っていない入力の開始の呼び出しの外から、入力を止めて閉じたことを確かめられる（§5.4 の②・③） | OS の実装による。確かめていない | 録音の実装（Mac）と TST-DEV-02 |
| 通知の予約（`UNUserNotificationCenter.add`）と取り消し（`removePendingNotificationRequests`・`removeDeliveredNotifications`）が、戻らない・長く待たされることがない（§7 の通知のキューは、戻らない呼び出しがあると後ろの呼び出しがすべて止まる）。取り消しを確かめられない（`cancel()` が `false`）ことがあるか、あってもやり直しで確かめられるか（§7） | 確かめていない | 録音の実装（呼び出しの所要時間をログに記録する）と TST-DEV-02・12 |

---

## 15. 出典

満たす要件: —（出典の一覧。満たす要件はない）

確認日 2026-11-16。

- iOS 27.2 SDK の `AVAudioSession.h`・`AVAudioSessionTypes.h`（`didBecomeInactive`・`resumptionRecommendation` の通知、`AVAudioSessionDeactivationContext`、`activateWithOptions:completionHandler:`・`deactivateWithOptions:completionHandler:`、割り込みの理由、経路変更の理由、ポートの種別、従来の割り込みの通知の非推奨の宣言）
- iOS 27.2 SDK の `AVAudioNode.h`（従来の `installTapOnBus:bufferSize:format:block:` の非推奨の宣言、バッファ長の範囲）、`AVAudioConverter.h`・`AVAudioSettings.h`（品質・方式・入力の状態）、`AVAudioApplication.h`（マイクの権限）
- iOS 27.2 SDK の `AVFAudio.swiftinterface`（`installAudioTap(onBus:bufferSize:format:tapProvider:)`、`AVReadOnlyAudioPCMBuffer`、`DidBecomeInactiveMessage`・`ResumptionRecommendationMessage`・`DeactivationResult`）、`Foundation.swiftinterface`（型付きの通知の購読）、`Synchronization.swiftinterface`（`Atomic`）
- iOS 27.2 SDK の `UNUserNotificationCenter.h`・`UNNotificationRequest.h`・`UNNotificationTrigger.h`（予約・取り消し・時間の指定）
- Xcode 27.2（27B52）・Swift 6.4.2 の `swift build`・`swift test`・`xcodebuild`（一時の Package で実行。§11.3 の測定値はこの結果である）
- Minutes `docs/design-local-phase1.md` §3.2・§3.3・§8・§14（別リポジトリ・読み取り専用。本作業では参照できず、基本設計の記述に基づいた）
- **出典の URL について（確認日 2026-11-27）:** 上の SDK のヘッダ・`.swiftinterface` は、Xcode に同梱されたローカルのファイルで、公開の URL はない。版の根拠は、SDK の版（iOS 27.2）は `xcodebuild -showsdks`、Xcode 27.2（27B52）は `xcodebuild -version`、Swift 6.4.2 は `swift --version`、各 API の対応 OS は SDK の宣言（`@available`・`API_AVAILABLE`）で確かめたものである（[dev-environment.md](dev-environment.md) §2）。Apple の文書のページは、本文が JavaScript で描かれ、対応 OS の記述を取得できないので、版の根拠にしない
