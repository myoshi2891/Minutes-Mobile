# MinutesMobile 依存・ライセンス・費用台帳

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版） |
| 作成日 | 2026-11-14 |
| 運用ルール | UD-05: ライブラリは最新安定版を使う。サードパーティーは無償で使えるものに限る。**費用が発生するものは、オーナーの確認を得るまで採用しない** |
| 関連文書 | [requirements.md](requirements.md)・[security-requirements.md](security-requirements.md) §9・[test-requirements.md](test-requirements.md) §4 |

---

## 1. 費用が発生しうる項目（COST）── オーナー確認台帳

| ID | 項目 | 費用（調査時点の目安） | いつ必要になるか | 状態 |
| --- | --- | --- | --- | --- |
| COST-01 | Apple Developer Program | 年額 99 米ドル（円の金額は Apple の公式ページで確認する） | TestFlight・App Store で配布するとき。Personal Team の制約（約 7 日での失効、一部 capability が使えない）を外したいとき | **要確認**（UD-02 により当面は契約しない） |
| COST-02 | GitHub Actions の macOS ランナー | 非公開リポジトリでは、プランの無償枠を超えた分が分単位で課金される。macOS の単価は Linux の約 10 倍（2026-01-01 改定後で 1 分あたり約 0.062 米ドルとする二次情報あり）。公開リポジトリの標準ランナーは無償 | CI をクラウドで自動実行したいとき | **要確認**（当面はローカルの Mac で検査を実行する。test-requirements.md §4） |
| COST-03 | Xcode Cloud | Apple Developer Program の会員に毎月 25 時間分が含まれる。超過分は有償 | COST-01 を契約し、クラウドでのビルドを使うとき | **要確認**（COST-01 が前提） |
| COST-04 | 有償の SDK・有償版のライブラリ（例: WhisperKit Pro / Argmax Pro SDK） | 有償・独自ライセンス | — | **使用しない**。無償版（MIT）の範囲で実現する |
| COST-05 | 端末内 LLM・STT のモデル重みのうち、利用条件付きのもの（商用利用の制限・利用者数の上限・申請が必要なもの） | ライセンス条件による | P2 で代替モデルを検討するとき | **要確認**（採用前に個別に確認する） |
| COST-06 | 実機試験用の追加端末・周辺機器（Apple Intelligence 対応機・Bluetooth マイクなど） | 機器の購入費 | 手元の端末で試験できない要件があるとき | **要確認** |

確認の記録: オーナーが承認したら、この表の「状態」を「承認（日付・範囲）」に更新し、[../README.md](../README.md) §5 に UD として記録する。

**基本設計（2026-11-15）での確認結果:** 新たに費用が発生する項目はなかった。MVP でアプリに組み込むサードパーティー製品は 0 件で、開発ツール 3 種（§3）はすべて無償である。Push 通知や GPU を使うバックグラウンド処理など、Personal Team で使えず COST-01 が必要になる機能は設計に採用していない（[../02-basic-design/dev-environment.md](../02-basic-design/dev-environment.md) §5.3）。

**詳細設計（2026-11-16）での確認結果:** 新たに費用が発生する項目はなかった。詳細設計の 7 文書を通して、アプリに組み込むサードパーティー製品は 0 件のままで、Package の外部の依存も 0 件である（[../03-detailed-design/architecture.md](../03-detailed-design/architecture.md) §2.2）。開発ツールは §3 の 4 種（導入済み・すべて無償）から増えていない。詳細設計で新しく名前が挙がったのは、OS と SDK に含まれるものだけである（Synchronization・UIKit・WidgetKit。§2 に追記した）。

---

## 2. OS 標準のフレームワーク（無償・追加の依存なし）

最優先で使う。Xcode と iOS SDK に含まれ、追加の費用もライセンス上の制約もない。

| フレームワーク | 用途 | フェーズ | 注意点 |
| --- | --- | --- | --- |
| SwiftUI / Observation | 画面・状態管理 | MVP | — |
| AVFoundation（AVAudioEngine / AVAudioSession / AVAudioConverter / AVAudioFile） | 録音・変換・再生・WAV の読み書き | MVP | 割り込み・経路変更の通知に対応する（FR-INT 群） |
| Speech（SpeechAnalyzer / SpeechTranscriber） | 端末内の文字起こし | MVP | 言語アセットは OS が取得する（SEC-NET-03） |
| CryptoKit | SHA-256 | MVP | — |
| SQLite（OS 同梱。iOS 27.2 SDK で 3.54.0） | メタデータ・ジョブ表 | MVP | UD-09 で決定。薄い自作ラッパー経由で直接使う。SwiftData は使わない（[storage.md](../02-basic-design/storage.md) BD-STO-01）。版は iOS 27.2 SDK の `usr/include/sqlite3.h` の `SQLITE_VERSION` で確認（確認日 2026-11-18。SDK の同梱物で公開の URL はない）。上流の 3.54.0 の公開記録: [SQLite Release 3.54.0](https://sqlite.org/releaselog/3_54_0.html)（確認日 2026-11-18） |
| zlib（OS 同梱） | 書き出しの ZIP の CRC-32 | MVP | 無圧縮の ZIP を自作する（[export.md](../02-basic-design/export.md) BD-EXP-01） |
| OSLog | ログ | MVP | privacy の指定（SEC-LOG 群） |
| BackgroundTasks | 長時間の文字起こし（継続処理タスク） | MVP | GPU 資源は要求しない。Personal Team での動作は実機で確認する（TST-DEV-11） |
| ActivityKit / WidgetKit | ロック画面の録音状態表示（Live Activity）。見た目はウィジェット拡張に置く（`ActivityConfiguration` は WidgetKit の型で iOS 16.1 以降。iOS 27.2 SDK の `WidgetKit.swiftinterface` の宣言で確認。確認日 2026-11-17・2026-11-27。SDK の同梱物で公開の URL はない。文書のページ: [Apple: ActivityConfiguration](https://developer.apple.com/documentation/widgetkit/activityconfiguration)（ページの存在を確認。確認日 2026-11-27）） | MVP | Push を使わない形で使う。Personal Team での動作は実機で確認する（TST-DEV-12） |
| Synchronization（Swift 標準ライブラリ。iOS 18 以降） | 録音のリングバッファの原子操作（`Atomic`）、Live Activity の表示の世代番号（`Atomic`。[ui.md](../03-detailed-design/ui.md) §8）、文字起こしの中止済みの世代の集合（`Mutex`。[transcription.md](../03-detailed-design/transcription.md) §5.3）、テストの差し替えの排他（`Mutex`） | MVP | [recording.md](../03-detailed-design/recording.md) §4。`Atomic`・`Mutex` が iOS 18.0 以降であることは、iOS 27.2 SDK の `Synchronization.swiftinterface` の宣言（`@available(… iOS 18.0 …)`）で確認（確認日 2026-11-27。SDK の同梱物で公開の URL はない）。文書のページ: [Apple: Atomic](https://developer.apple.com/documentation/synchronization/atomic)・[Apple: Mutex](https://developer.apple.com/documentation/synchronization/mutex)（ページの存在を確認。対応 OS の記述はページから取得できない。確認日 2026-11-27） |
| UIKit | サードパーティー製キーボードの拒否（アプリのデリゲート）、共有シート、ペーストボード | MVP | 画面は SwiftUI で作り、SwiftUI にない部品だけに使う（[ui.md](../03-detailed-design/ui.md)・[export.md](../03-detailed-design/export.md)） |
| UserNotifications | 録音の中断を知らせるローカル通知 | MVP | Push 通知は Personal Team で使えないため、ローカル通知だけを使う |
| FoundationModels | 端末内の要約（P2）。MVP では設定画面に出す Apple Intelligence の可否（`SystemLanguageModel.default.availability`）を読むだけ（[ui.md](../03-detailed-design/ui.md) §4.6。iOS 27.2 SDK の `FoundationModels.swiftinterface` で確認。確認日 2026-11-27。SDK の同梱物で公開の URL はない）。公開の文書: [Apple: SystemLanguageModel.default](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/default)・[Apple: SystemLanguageModel.availability](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/availability-swift.property)（ページのデータで、`static var default: SystemLanguageModel` と `final var availability: SystemLanguageModel.Availability` の宣言、iOS 26.0 以降であることを確認。確認日 2026-11-29） | MVP（可否の問い合わせ）・P2（要約） | オンデバイスモデルだけを使う（SEC-NET-02） |
| LocalAuthentication | アプリのロック | P2 | — |
| Swift Testing / XCTest / XCUITest | テスト | MVP | — |

---

## 3. サードパーティー製品（無償・オープンソース）

版数は**調査時点の候補**。導入するときに公式のリリースページで最新の安定版を確認し、確認日とともに記録する。

| 製品 | 用途 | ライセンス | 調査時点の版（2026-11-14） | 組み込み方 | フェーズ | 状態 |
| --- | --- | --- | --- | --- | --- | --- |
| SwiftLint（realm/SwiftLint） | 静的解析・独自ルール（security-requirements.md §10.1） | MIT | 0.65.1（2026-08-21 公開。公式の releases と Homebrew で確認） | 開発ツール（アプリに組み込まない）。GitHub releases の `portable_swiftlint.zip`（[dev-environment.md](../02-basic-design/dev-environment.md) §5.2） | MVP | **導入済み**（2026-11-16。0.65.1。SHA-256 は `tools/versions`） |
| SwiftFormat（nicklockwood/SwiftFormat） | 整形 | MIT | 0.64.7（2026-11-14 公開。公式の releases で確認。Homebrew は確認時点で 0.64.6） | 開発ツール。GitHub releases の `swiftformat.zip` | MVP | **導入済み**（2026-11-16。0.64.7。同上） |
| gitleaks（CLI） | 秘密情報の検出 | MIT | 8.30.1（2026-03-21 公開。公式の releases と Homebrew で確認） | 開発ツール（コミット前のフック）。GitHub releases の `gitleaks_{版}_darwin_arm64.tar.gz` | MVP | **導入済み**（2026-11-16。8.30.1。同上） |
| GitHub CLI（cli/cli。`gh`） | 開発ツールの配布ファイルの取得（`gh release download`）だけ | MIT | 2.104.0（2026-11-12 公開。公式の releases で確認） | 開発ツール（アプリに組み込まない）。GitHub releases の `gh_{版}_macOS_arm64.zip`（Intel の Mac は `macOS_amd64.zip`）を、導入スクリプトが `curl` で公式のリリースの固定の URL から取得し、SHA-256 が `tools/versions` と一致した場合だけ `.tools/` に入れる。ほかのツールの取得には、この `.tools/bin/gh` だけを使う（開発機に導入済みの `gh`・Homebrew の `gh` は使わない）。実行時の版（`gh --version`）は、取得の前と `check.sh` の手順 0（`setup-tools.sh --verify`）で `tools/versions` と照合し、一致しなければ失敗する | MVP | **導入済み**（2026-11-16。2.104.0。SHA-256 は `tools/versions`。取得したファイルの SHA-256 の照合は、`gh` の版の固定の代わりにしない） |
| WhisperKit（argmaxinc/argmax-oss-swift） | 代替の端末内 STT（OS 標準が使えない端末向け） | MIT（同梱の一部は Apache-2.0） | v1.1.0（2026-08-06） | アプリに組み込む（SPM） | P2 | 条件付き候補（FR-STT-11）。モデルの取得は SEC-NET-04 に従う |
| SpeakerKit（同上の SDK に同梱） | 話者分離 | MIT | v1.1.0 に同梱 | アプリに組み込む（SPM） | P3 | 検討候補 |

**採用しないもの:**

| 製品 | 理由 |
| --- | --- |
| gitleaks の GitHub Action（`gitleaks/gitleaks-action` v2 以降） | v2 で MIT から独自の条件に変わり、組織のリポジトリではライセンスキーが必要になる。CLI（MIT）を直接使う |
| WhisperKit Pro / Argmax Pro SDK | 有償・独自ライセンス（COST-04） |
| 解析・広告・クラッシュ報告の SDK（Firebase Analytics・Crashlytics など） | 外部へ通信する（SEC-NET-06） |
| 音声認識・要約のクラウド API | Zero External Data Egress に反する（SEC-NET-01） |

開発ツール 3 種の版とライセンス（MIT）は、2026-11-14 に GitHub の公式 API（releases と license）と Homebrew の formula 情報で確認した。使い方は [../02-basic-design/dev-environment.md](../02-basic-design/dev-environment.md) §5〜§7 にある。

**導入の記録（2026-11-16）:** 3 種とも、確認時点の最新の安定版（上の表の版と同じ）を導入した。各タグの LICENSE ファイルを直接読み、MIT であることを確かめた（§4 の手順 3）。配布ファイルの SHA-256 は、自分で計算した値が GitHub の release API の `digest` と一致し、gitleaks は配布の `checksums.txt` とも一致した。値は下の表に記録し、機械可読の写しを `tools/versions` に置く（版を変えるときは両方を同じ PR で直し、値が一致することを確かめる）。新たな費用は発生していない。

**開発ツールの配布ファイルと SHA-256（§4 の手順 5）:** 取得元は各リポジトリの GitHub releases の、表のタグの配布ファイル（`https://github.com/<リポジトリ>/releases/download/<タグ>/<配布ファイル>`）。

| ツール | 版 | 対象 | 配布ファイル | SHA-256 |
| --- | --- | --- | --- | --- |
| gh（cli/cli） | 2.104.0（タグ `v2.104.0`） | Apple シリコンの Mac（arm64） | `gh_2.104.0_macOS_arm64.zip` | `23b12706219b9892e44236f988444a24adcf29284e16b35e03ba5b863fb6eb8e` |
| gh（cli/cli） | 2.104.0（タグ `v2.104.0`） | Intel の Mac（x86_64） | `gh_2.104.0_macOS_amd64.zip` | `a8c2a708dbae89dc7c05ba7b0beafc95bd8d09ab4a3505467b77d32ebf364dc6` |
| SwiftLint（realm/SwiftLint） | 0.65.1（タグ `0.65.1`） | すべての Mac | `portable_swiftlint.zip` | `c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0` |
| SwiftFormat（nicklockwood/SwiftFormat） | 0.64.7（タグ `0.64.7`） | すべての Mac | `swiftformat.zip` | `e82e224325cbd3403fc7b68caf6c917926dc106de3af875fca4b87e3c4634038` |
| gitleaks（gitleaks/gitleaks） | 8.30.1（タグ `v8.30.1`） | Apple シリコンの Mac（arm64） | `gitleaks_8.30.1_darwin_arm64.tar.gz` | `b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5` |
| gitleaks（gitleaks/gitleaks） | 8.30.1（タグ `v8.30.1`） | Intel の Mac（x86_64） | `gitleaks_8.30.1_darwin_x64.tar.gz` | `dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709` |

**`gh` の版の固定（2026-11-16）:** それまで版を固定せず開発機の `gh` を使っていたが、SEC-SUP-01 に合わせて版を固定した。確認時点の最新の安定版 2.104.0（プレリリースではない）を選び、タグ `v2.104.0` の LICENSE を直接読んで MIT であることを確かめた。配布ファイル（`gh_2.104.0_macOS_arm64.zip`・`gh_2.104.0_macOS_amd64.zip`）の SHA-256 は、自分で計算した値が release API の `digest` と配布の `gh_2.104.0_checksums.txt` の両方と一致した。新たな費用は発生していない。検査スクリプトは、これらと OS・Xcode に同梱のもの（bash・python3 など）だけで動く（[../03-detailed-design/dev-environment.md](../03-detailed-design/dev-environment.md) §2・§3）。

出典（確認日 2026-11-14）:

- [GitHub: realm/SwiftLint releases](https://github.com/realm/SwiftLint/releases)
- [GitHub: nicklockwood/SwiftFormat releases](https://github.com/nicklockwood/SwiftFormat/releases)
- [GitHub: gitleaks/gitleaks](https://github.com/gitleaks/gitleaks)
- [GitHub: cli/cli releases v2.104.0](https://github.com/cli/cli/releases/tag/v2.104.0)（確認日 2026-11-16）
- [GitHub Marketplace: Gitleaks Action](https://github.com/marketplace/actions/gitleaks)
- [Swift Package Registry: argmax-oss-swift](https://swiftpackageregistry.com/argmaxinc/argmax-oss-swift)
- [Apple Developer Program のメンバーシップ内容](https://developer.apple.com/programs/whats-included/jp)
- [Tenki: GitHub Actions runner pricing 2026](https://www.tenki.cloud/blog/github-actions-runner-pricing-2026)（二次情報。GitHub の公式料金ページで要確認）

---

## 4. 依存を追加するときの手順

新しいライブラリ・ツール・モデルを入れる前に、次の順で確認し、結果をこの台帳に追記する。**1 つでも満たさなければ採用しない**（または、オーナーに確認する）。

1. **必要性**: OS 標準のフレームワークで代わりにならないか（NFR-MNT-03）。
2. **費用**: 無償で使えるか。有償版・有償プラン・利用量による課金・利用者数の上限がないか。あれば COST に起票して**オーナーに確認する**。
3. **ライセンス**: MIT / Apache-2.0 / BSD 系か。それ以外（GPL 系・独自ライセンス・モデルの利用規約）はオーナーに確認する。リポジトリの LICENSE ファイルを直接読む（二次情報で判断しない）。**候補そのものだけでなく、同梱されているコード（vendored のソース・サブディレクトリ単位で別ライセンスのもの）と間接依存（`Package.resolved` に現れるすべてのパッケージ）も、同じ基準で確認する**。Apache-2.0 など帰属表示の義務があるライセンスを含む場合は、NOTICE ファイルの有無と内容、アプリ内での帰属表示（ライセンス表示画面など）の要否を §3 の該当行に記録する。
4. **通信**: そのライブラリが外部へ通信しないか（解析・テレメトリ・自動更新・モデルの自動取得を含む）。通信する場合は SEC-NET-04 の条件を満たすか。
5. **最新安定版と版の固定**: 公式のリリースページで最新の安定版（プレリリースではない）を確認し、確認日とともに記録する。版の固定は依存の区分ごとに次のとおり行う（SEC-SUP-01）。
   - **SPM で組み込む依存**（アプリに組み込むライブラリ）: `Package.resolved` をコミットして版を固定する。
   - **SPM 以外の開発ツール**（gitleaks CLI・SwiftLint・SwiftFormat、およびそれらの取得に使う `gh` など）: 公式のリリースページの配布ファイルを使い、版・取得元（リリースページの URL と配布ファイルの名前）・配布ファイルの SHA-256 を §3 と機械可読の写し（`tools/versions`）に記録する。導入スクリプトは記録した版を取得し、SHA-256 が一致した場合だけ展開する（どの環境でも同じ版を再現する）。検査スクリプトは実行時の版（`gitleaks version` など）を確かめ、記録と一致しなければ失敗する。Homebrew は過去の版に固定できないため使わない。版を変えるときは、§3 と `tools/versions` を同じ PR で直す（[dev-environment.md](../02-basic-design/dev-environment.md) §5.2）。**新しいツールを足すときは、同じ PR で** `scripts/setup-tools.sh` の `runtime_version` に実行時の版の表示方法の分岐を足し（未定義のツールは失敗する）、検査が使うなら必須のツールの集合（`REQUIRED`）にも足す。そのうえで、導入（`scripts/setup-tools.sh`）と版の照合（`--verify`）が記録した版で通ること、版の違う台帳で失敗することを自己試験（`scripts/test-checks.py versions`）で確かめる。
   - **モデル**（代替 STT のモデル重みなど。P2）: 版・取得元の URL・SHA-256 を記録し、ハッシュを検証してから使う（SEC-NET-04）。
6. **保守状況**: 直近の更新・未対応の脆弱性・iOS と Swift の最新版への対応。
7. **記録**: この台帳の §3 に 1 行追加し、PR の説明にも書く。**アプリに組み込む依存（SPM のパッケージとバイナリの依存）は、同じ PR で** 許可リスト（`tools/dependency-allowlist.json`）に項目（identity・取得元・版・ライセンス・承認日・台帳の行）を追加する（TST-CI-05）。SPM 以外の開発ツール（gitleaks CLI・SwiftLint・SwiftFormat・`gh` など。手順 5）は許可リストに入れず、§3 と `tools/versions` にだけ記録する（許可リストの検査 `scripts/check-dependencies.py` が照合するのは、アプリに組み込む依存だけである）。バイナリの依存は、承認した内容も記録する（リモートの `.binaryTarget(url:)` は配布物の `checksum`、ローカルの `.binaryTarget(path:)` は内容のハッシュ `sha256`。置き場所は `Packages/` の下に限る。形式は [dev-environment.md](../03-detailed-design/dev-environment.md) §9.1）。内容を更新したら値を直し、同じく再承認を得る。アプリに組み込む依存で、台帳と許可リストのどちらかだけを直した PR は統合しない。
   - **Xcode プロジェクト（`project.xcproj`）に初めて依存を足す場合**は、`scripts/check-dependencies.py` が `project.xcproj` の版の要求条件の書き方を判定できない（判定できないものは合格にしない）。そのため、書き方を実物で確かめ、確定版の指定であることを判定する検査と、その自己試験（`scripts/test-checks.py dependencies`）を**同じ PR に含める**ことを前提とする。検査を外して通すことはしない。

更新時も同じ手順をとる。特に、**無償だったものが有償・独自ライセンスに変わっていないか**を確認する（例: gitleaks の GitHub Action）。
