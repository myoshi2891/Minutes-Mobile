# MinutesMobile 詳細設計書 ── 書き出し

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-11-16（技術情報の確認日 2026-11-16） |
| 満たす要件 ID | FR-EXP-01〜04、SEC-DAT-06、SEC-INP-02、SEC-INT-01・03 |
| 関係する制約 | CON-04 |
| 対応する基本設計 | [../02-basic-design/export.md](../02-basic-design/export.md)（設計決定 BD-EXP-01〜08 を引用する） |
| 関連文書 | [architecture.md](architecture.md)・[storage.md](storage.md)・[transcription.md](transcription.md)・[ui.md](ui.md) |

本書は、録音と文字起こしをアプリの外へ出す手順、アーカイブ（ZIP）のバイト配置、目録、ファイル名の無害化、一時ファイルの寿命、緊急書き出しを、型とアルゴリズムの単位で定める。書き出しは、データがアプリの保護の外へ出る唯一の経路である。

**本書のコード片のうち、ビルドとテストを通したのは、実装前（2026-11-16）に一時の Package で確かめた版である**（§10.3）。その後に変えた・足したコード片はビルドしていない（「断定しない事項」の表に挙げる）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. 位置づけと範囲

満たす要件: FR-EXP-01、NFR-MNT-02・04 ／ 決定: BD-EXP-01・02、UD-10

| 本書で決めること | 節 | 置き場所（[architecture.md](architecture.md) §2） |
| --- | --- | --- |
| 書き出しの種類、連結した録音の計画 | §2 | `MinutesDomain/Export/` |
| 手順、失敗の分類、書き出し ID、書き出しの画面、共有シートを包む部品 | §3 | 手順は `MinutesApplication/ExportService`、画面と部品はアプリの `Features/Export/` |
| ZIP のバイト配置、目録、書き込み | §4 | 配置と目録は Domain、書き込みは `MinutesStorage/Archive/` |
| ファイル名の無害化 | §5 | Domain |
| 一時ファイルの寿命 | §6 | `ExportService`・`RecoveryService` |
| 緊急書き出し、メモリ上のデータを渡す経路 | §7 | Domain とアプリ |
| 文字起こしの形式 | §8 | Domain |

基本設計の決定（BD-EXP-01〜08）は変えていない。本書で細部を決めたことは次のとおりである。

| 事項 | 決定 | 節 |
| --- | --- | --- |
| ZIP のバイト配置の基準 | 参照元（Minutes `src/export/zip.ts`）が手元にないため、**公開されている ZIP の仕様（PKWARE の APPNOTE）の、無圧縮・単一ディスク・ZIP64 なしの形**から起こした。OS 標準の `unzip` で検査・展開できることを確かめた | §4.1 |
| CRC-32 を計算する時点 | エントリ（1 つの Chunk は 1 MB 弱）をメモリに読み、CRC-32 を計算してから、ヘッダとデータを続けて書く。ヘッダを後から書き直さない・データ記述子を使わない | §4.3 |
| ZIP の日時の時間帯 | UTC に固定する（端末の時間帯で、出力のバイト列が変わらないようにする） | §4.1 |
| 外側のファイル名の日時の時間帯 | 端末の時間帯（利用者が見る名前のため）。無害化の関数には、時間帯を引数で渡す | §5 |

---

## 2. 書き出しの種類と連結した録音

満たす要件: FR-EXP-01・02・04 ／ 決定: BD-EXP-05

```swift
/// 書き出しの種類（FR-EXP-01・02・04）
public enum ExportKind: String, Sendable, CaseIterable, Codable, LogSymbolSource {
    /// 録音一式（ZIP）
    case archive
    /// 連結した録音（WAV）
    case concatenatedAudio = "concatenated_audio"
    case transcriptText = "transcript_text"
    case transcriptMarkdown = "transcript_markdown"
    /// 緊急書き出し（メモリ上の未保存の Chunk）
    case emergency

    /// 書き出すファイルの拡張子。緊急書き出しは、作る中身と同じく Chunk の数で決まる（1 件なら WAV、複数なら ZIP。§7 の手順 3）。
    /// ほかの種類は chunkCount を見ない
    public func fileExtension(chunkCount: Int) -> String {
        switch self {
        case .archive: "zip"
        case .emergency: chunkCount == 1 ? "wav" : "zip"
        case .concatenatedAudio: "wav"
        case .transcriptText: "txt"
        case .transcriptMarkdown: "md"
        }
    }
}
```

| 種類 | 中身 | 対象の状態 |
| --- | --- | --- |
| `archive`（録音一式） | 保存済みの全 Chunk の WAV と目録（§4） | 録音中以外のすべて（確定待ちを含む） |
| `concatenated_audio`（連結した録音） | 保存済みの Chunk を順につないだ 1 つの WAV。欠落は無音で補う | 同上 |
| `transcript_text`・`transcript_markdown` | 時刻つきの本文（§8） | 表示に使える版があるとき |
| `emergency`（緊急書き出し） | メモリ上にしかない未保存の Chunk（§7） | 未保存があるとき（録音中を含む） |

- 録音一式と連結した録音の対象は、**保存済みの Chunk（正式名の WAV）だけ**である。メモリ上の未保存の Chunk は含めず、緊急書き出しで出す（基本設計 §2）。
- 入れる Chunk は、ファイルの状態が `present` と `hash_mismatch` のもの（ヘッダの検証に通るもの）である。`hash_mismatch` は、中身をそのまま入れて、目録に印を付ける（BD-EXP-05）。`missing`・`invalid`・`quarantined` は入れず、欠落として扱う。
- **例外: 開始位置が分かっていて、ハッシュの記録がない・読めない Chunk**（ヘッダの検証（§6.1）に通るが、照合できないので [storage.md](storage.md) §3.1・§4 で `invalid` になったもの。検証できない Chunk。基本設計 §2）は、ヘッダが不正な `invalid` と分けて扱い、**黙って入れず、黙って除かない。** §3.1 の手順 6 で、ハッシュが合わない Chunk とは別の件数（下の例外の②と合わせた「ハッシュの記録がない・読めない Chunk」の件数）で示し、含めるかを利用者が選ぶ（既定は含めない。選ぶまで作成を始めない）。録音一式と連結した録音の両方が対象である。**含める場合:** 録音一式では `mic/{連番}.wav` として入れ、目録の `chunks` に開始サンプル（DB の記録の数値）・サンプル数・`sha256` `null`・検証の結果 `unverified` で載せ、`omissions` には入れない。連結した録音では、ほかの保存済み WAV と同じく開始サンプルの位置に置き、注記の `ICMT` に `MinutesMobile unverified:` の項目を入れ、ファイル名に `_unverified` を付ける（基本設計 §2・§5）。**含めない場合:** 録音一式では ZIP に入れず、`omissions` にその連番を開始サンプル・サンプル数（DB の記録の数値）・理由 `unverified` で入れる。連結した録音では、その範囲を欠落区間（理由 `unverified`）として無音で補い、注記の `MinutesMobile loss:` の項目に入れる。この選択は、ハッシュが合わない Chunk の続けるかの選択とは別で、開始位置が不明な Chunk の扱い（下の例外。連結した録音の `unknownChunkPosition` を含む）を変えない。
- **例外: 開始位置が不明な Chunk**（[storage.md](storage.md) §9 の照合 d と §4.4 の `seal`（行も読めるハッシュの記録もない既存の WAV。来た Chunk の開始サンプルを使わない）。`start_sample` が `NULL` で `invalid` として登録した行）のうち、書き出しの時点でヘッダの検証（§6.1）に通るものは、**録音一式にだけ**「位置の分からない録音」として入れうる（WAV は救済した音声そのものなので、捨てない）。①**ハッシュの記録が読めて一致するもの**は、そのまま入れる。目録では `chunks` に入れて開始サンプルを `null` にし、`omissions` には入れない（欠落ではなく、位置が分からないだけ）。①' **ハッシュの記録が読めて一致しないもの**は、ほかの `hash_mismatch` と同じく扱う（BD-EXP-05）。§3.1 の手順 6 で「ハッシュが合わない Chunk」の件数に数え、続けると利用者が選んだ場合に、中身をそのまま入れる。目録では `chunks` に開始サンプル `null`・`sha256` に記録の値・検証の結果 `hash_mismatch` で入れ、`omissions` には入れない（欠落ではなく、位置が分からず中身が保存時と違うだけ）。やめた場合は書き出し全体を作らない（手順 6 の `cancelled`。この Chunk だけを除いて作ることはしない）。②**ハッシュの記録がない・読めないもの**（検証できない Chunk。基本設計 §2）は、**自動では入れない。** §3.1 の手順 6 で件数を示し、含めるかを利用者が選ぶ（既定は含めない。選ぶまで作成を始めない）。含める場合は `chunks` に開始サンプル `null`・`sha256` `null`・検証の結果 `unverified` で入れる。含めない場合は ZIP に入れず、`omissions` に、その連番を開始サンプル・サンプル数 `null`・理由 `unverified` で入れる。③**連結した録音は、開始位置が不明な Chunk が 1 つでもあれば作成を止める**（`ExportFailure.unknownChunkPosition`。ヘッダの検証・ハッシュの記録・利用者の選択によらない）。その Chunk だけを除いて前後から決まる無音で補うと、位置の分からない音声を黙って欠落にするため（基本設計 §2 の「位置が分からない検証できない WAV」）。録音一式を案内する。ヘッダの検証に通らないものは、ほかの `invalid` と同じく、録音一式では欠落として扱う。**WAV が失われたもの**（照合 e で `start_sample` が `NULL` のまま `missing` にした行（[storage.md](storage.md) §3.3 の `audio_chunks`）と、確定の後などに失われて §3.1 の手順 5 の検証でファイルがなかった行）は、録音一式では `omissions` に開始サンプル `null`・理由 `missing_file` で入れ（位置を推定しない）、連結した録音では③と同じく作成を止める（開始位置が不明な Chunk に数える）。**同じ連番の未保存の記録がスナップショットに残る場合**（[storage.md](storage.md) §9 の未保存の記録の手順 3 の `positionUnverified`（印 `originalEndUnconfirmed` のある記録では、WAV が元の範囲より長い場合も含む）と、WAV が元の範囲より長い `inconsistent`。起動の後の `seal` が登録した WAV でも同じ（同 §4.4 の「位置の分からない WAV の登録」）。例外確定した会議では未保存の記録を消した後なので、`lossRecord` の項目の `unsavedRange` から求める。[storage.md](storage.md) §6.2。この項と次の項でいう「`unsavedRange` を持つ項目」は、`range` を持たないものだけを指す。両方を持つ `invalid_header` の項目は、開始位置の分かる行が元の範囲の外にはみ出す連番のもので、下のその例外で扱う。2027-01-02）は、**サンプル数の大小によらず（同じでも）未保存の記録を目録から消さない。** その WAV が未保存の音声を含むことは確かめられていない（開始位置が分からず、`quarantineWithoutRecord` では内容の違う WAV でもある）ため。録音一式の目録の `unverifiedUnsaved`（§4.2）に、その連番と未保存の記録の元の範囲（開始サンプル・サンプル数。分かっている値をそのまま）と、この範囲の音声の少なくとも一部がこの書き出しに入っていないことが確かか（`lossCertain`。**その連番の WAV がこの書き出しに入っていなければ（`chunks` に項目がない。`omissions` の理由が `missing_file`・`invalid_header`・`unverified` のどれでも）真、入っていれば元の範囲のサンプル数が WAV のサンプル数より多いときだけ真。ただし元の範囲が、食い違う DB と `meeting.json` の記録の両方を含む範囲なら（[storage.md](storage.md) §9 の手順 1 の印 `originalRangeConflicted`）、入っていれば WAV が短くても偽**（両方を含む範囲は実際の Chunk より広いことがある。例: 記録が [0, 100) と [50, 150) で WAV が 100 サンプルなら、範囲は [0, 150) になるが、どちらの記録が正しくても Chunk は 100 サンプルで、入っていない音声があるとは言えない。2026-12-27）。入ったかは §3.1 の手順 5 の検証と手順 6 の選択で決まる。数は書かない。**端末からも失われたことは示さない:** [storage.md](storage.md) §4.4 の `quarantineWithoutRecord` は、来た Chunk を会議の `quarantine/` に残すので、WAV が元の範囲より短くても、その音声は隔離したファイルに残っていることがある。隔離したファイルはどの種類にも含めず（下）、この隔離があったことも目録に書かない。2026-12-26）を連番ごとに 1 件入れ、`omissions` には未保存の記録の項目（`lost_unsaved`）を入れない。**例外確定した会議では**、同じ連番の `unsavedRange` を持つ項目（WAV の行の項目と、WAV が短い場合の `lost_unsaved`）から連番ごとに 1 件だけ作り（2 件にしない）、`lossCertain` のうちサンプル数の比較は、同じ連番に `lost_unsaved` の項目があるかで決める（次の項の、開始位置の分かる行の範囲が元の範囲をすべて覆う連番の項目だけは数えない。見分け方は次の項のとおりで、印 `LossEntry.originalEndUnconfirmed` では見分けない（印は、元の範囲より短い、開始位置が不明な WAV の連番の項目にも付くので、印のある項目をすべて除くと、確定の前は真の `lossCertain` が確定の後に偽になる。2027-01-02）。`unsavedRange` を持つものも、確定の時点で WAV のファイルがなく `range` を持つもの（[storage.md](storage.md) §6.2）も数える。確定の前の突き合わせで、`unrecovered` が 0 より大きいか、WAV のファイルがなかったかと同じ値。[storage.md](storage.md) §9 の未保存の記録の手順 2）。**`unsavedRange` を持つ項目に印 `unsavedRangeConflicted` があれば、`lost_unsaved` の項目があっても、WAV が入った連番は偽にする**（確定の前の印と同じ値。[storage.md](storage.md) §6.2。2026-12-27）。**WAV が入ったかは、例外確定した会議でも手順 5・6 の結果で決め、`lossRecord` とスナップショットのファイルの状態だけで決めない:** サンプル数が同じなら `lost_unsaved` の項目はなく、確定の後に WAV が失われても `lossRecord` は変わらず、起動時の照合も確定済みの会議の Chunk を調べない（[storage.md](storage.md) §9 の手順 4）ため、それだけでは偽のまま残る。確定待ちの会議でも、`missing` の行は登録の時のサンプル数を残すので、サンプル数の比較だけでは偽になりうる。WAV が入っていなければ、元の範囲の音声を含みうる録音がこの書き出しに 1 つもなく、入っていないことは確かなので、真とする。**保存済みの Chunk の行がない連番**も同じに扱う: 例外確定の後に WAV が失われ、続けて DB を作り直すと、読めるハッシュの記録がないので照合 d はその連番の行を作らず、手順 5 で調べる対象がない。`lossRecord` に `unsavedRange` を持つ項目があって行がなければ、WAV のファイルがないものとして `omissions` に開始サンプル・サンプル数 `null`・理由 `missing_file` で入れ、`lossCertain` を真にする（行がないので、失われた録音の長さは分からない。目録の `totalSamplesIsPartial` も真になる。§4.2。2027-01-02）。したがって、`omissions` にその連番の項目があれば、理由によらず `lossCertain` は必ず真で、その連番の録音の全体がこの書き出しに入っていない（元の範囲で言えば全体だが、食い違う記録の両方を含む範囲だけは、実際の Chunk からはみ出した部分が前後の連番の音声で、書き出しに入っていることがある。ファイルが端末に残っていて、ヘッダが不正なだけ・利用者が含めなかっただけの場合も同じ。端末から失われたことは示さない。2026-12-23 の、`invalid_header` だけでは真にしない規則を、`lossCertain` の意味を変えたのに合わせて 2026-12-26 に改めた）。`unsavedRange` を持つ項目がある連番の `lost_unsaved` の項目は、`range` を持つもの（確定の時点で WAV のファイルがなかった連番）も含めて `omissions` に入れない（`lossRecord` からほかの `lost_unsaved` を `omissions` に写す経路で写さない。その連番に理由を 2 つ持たせず、確定の前後で目録の項目を変えないため。2026-12-26）。WAV そのものは、上の①〜②・`missing_file`・ヘッダの検証に通らないものの扱いのとおり、同じ連番の `chunks` の 1 項目か `omissions` の 1 項目（理由は `unverified`・`missing_file`・`invalid_header` のどれか 1 つ）で表す（`omissions` の 1 つの連番に理由を 2 つ持たせない。その項目は前後の連番の項目ともまとめない）。**受け取った側の数え方:** `omissions` の項目は確かな除外か欠落で、`unverified` は利用者が選んで除いたもの（欠落ではない）である。例外は、同じ連番の `lost_unsaved` の項目が切れ目なく 2 つ続く場合の後の項目で、確かめられない区間（次の項）を表し、その位置の音声がこの書き出しに入っていないことだけを示す（ほかの場合は、続く区間を 1 項目にまとめるので、この並びにならない。2026-12-28）。`unverifiedUnsaved` の範囲は、`omissions` にも、同じ連番の WAV のサンプル数（`chunks` に入れた場合）にも足さない（同じ音声を二重に数えない）。`lossCertain` が真なら、その範囲のどこかの音声がこの書き出しに入っていないことは確かである（端末の隔離したファイルに残っていることはあり、録音が失われたとは限らない。偽でも、すべて入っているとは限らない）。その範囲で入っていないサンプルの数と位置は、`omissions` に同じ連番の項目がある場合（その連番の録音の全体）も含めて、範囲からは決まらない（どの項目が食い違う記録の両方を含む範囲かは示さないので、受け取った側は、その場合も範囲の全体を欠落の長さとして数えない。元の範囲のサンプル数 − WAV のサンプル数は下限にすぎず、食い違う記録の両方を含む範囲では下限でもないので、欠落の値として書かない。WAV の開始位置も元の範囲から推定しない。**`unverifiedUnsaved` のどの項目でも、範囲の終わり（サンプル数）は元の Chunk の終わりと確かめられた値として渡さない**。起動時の救済が書きかけに残っていた分から作った記録（[storage.md](storage.md) §3.1 の `originalEndUnconfirmed`）では、元の Chunk の長さの下限である。どの項目がそうかは目録に示さない（決定。例外確定の後は、`lossRecord` の `lost_unsaved` の項目と、`inconsistent` の連番の `invalid_header` の項目にだけ印の写し `LossEntry.originalEndUnconfirmed` が残り、次の 2 つの項の末尾の判定に使う。目録には写さない。2027-01-01。確定の前後で同じ項目になる）ので、受け取った側は、どの項目のサンプル数も下限でありうるものとして扱い、範囲の終わりを次の連番の開始として使わない。2026-12-25、2026-12-26。逆に、食い違う記録の両方を含む範囲（印 `originalRangeConflicted`）は、元の Chunk より前から始まる・長いことがある。この印は `lossCertain` を決めるために `lossRecord` に残すが、どの項目がそうかは同じく目録に示さない。受け取った側は、どの項目の開始も元の Chunk の開始と確かめられた値として扱わない。2026-12-27）。確定待ちの会議と、例外確定した後の同じ会議から、WAV のファイルの状態と手順 6 の選択が同じなら同じ項目になる（確定の後に WAV が失われれば、その連番の `omissions` の理由が `missing_file` に、`lossCertain` が真に変わる。2026-12-22。2026-12-20 の、サンプル数が同じなら目録に入れず、多いときだけ範囲を決めない `lost_unsaved` を `omissions` に入れる規則を改めた）。
- **例外: 終わりが確かめられていない未保存の記録**（印 `originalEndUnconfirmed` のある記録の元の範囲を、開始位置の分かる行の範囲がすべて覆うもの。[storage.md](storage.md) §9 の未保存の記録の手順 3 の `coveredEndUnconfirmed` と、その WAV のファイルが失われたもの。2026-12-28）: 元の Chunk が WAV の終わりより後まで続いていたかは確かめられない。WAV は、開始位置の分かるほかの Chunk と同じに扱う。未保存の記録は `omissions` に入れず、`unverifiedUnsaved` に連番と元の範囲で 1 件入れる。`lossCertain` は、WAV がこの書き出しに入っていれば偽（元の範囲は WAV に含まれ、その先に音声があったかは分からない）、入っていなければ真。例外確定した会議では、同じ連番で `unsavedRange` を持つ項目が `lost_unsaved` だけであることで見分け（開始位置が不明な WAV の連番では、WAV の行の項目も `unsavedRange` を持つ。[storage.md](storage.md) §6.2）、その項目があることを `lossCertain` を真にする理由にしない（確定の前後で同じ項目になる）。**その連番が最後の Chunk なら**（後に開始位置の分かる保存済みの Chunk がない）、`interruption_drain` と同じく長さの分からない欠落（`hasUnknownLengthLoss`）に数え、連結した録音を作らず（足りない可能性を隠さない）、`totalSamplesIsPartial` を `true` にする。後に開始位置の分かる Chunk があれば、間の区間は前後から決まるので数えない。**直後の連番の開始位置が分かり、その開始が、この連番の行の範囲の終わりより後なら**、間の区間はこの連番の確かな欠落なので（Chunk の間でサンプル番号は連続する）、その区間だけを `omissions` に理由 `lost_unsaved` で入れ、連結した録音の無音の注記にも `reason=unsaved` で入れる（理由の付かない無音を残さない）。区間は、確定待ちの会議では行の位置から求め、例外確定した会議では、確定の時に同じ規則で求めて `lost_unsaved` の項目に残した `LossEntry.confirmedGap`（[storage.md](storage.md) §6.2。連番ごとに 1 項目だけが持ち、区間は連番ごとに 1 回だけ入れる）を使うので、確定の前後で同じになる（確定の後は行から求め直さない。直後の連番の WAV と読めるハッシュの記録が失われて DB を作り直すと、直後の連番の行がなく、求められないため。2027-01-02）。**確定の後に直後の連番の行がなくなっても、`confirmedGap` の区間はこの連番の項目として入れる。** その後に開始位置の分かる保存済みの Chunk があれば、欠ける連番の項目は `confirmedGap` の終わりから始める（下の、欠ける連番だけの 1 項目にする規則より優先する。例: 連番 0 の `confirmedGap` が [120, 150) で、連番 1 の行がなくなり、連番 2 が 300 から始まるなら、連番 0 の [120, 150)（`lost_unsaved`）と連番 1 の [150, 300)（`missing_sequence`）の 2 項目）。なければ、この連番の終わりは決まっていても、失われた直後の連番の長さが分からないので、上の「最後の Chunk なら」のとおり長さの分からない欠落に数える。この項目はその区間だけを表し、`lossCertain` は変えない（元の範囲の音声についての値で、元の範囲は行の範囲の中にある）。**直後の連番が欠番・隔離などで位置が分からず、その後に開始位置の分かる保存済みの Chunk があれば**（2027-01-02）、間の区間を、欠ける連番の規則のとおり、欠ける連番だけの 1 項目（続けば連番の範囲）で `omissions` と注記に入れる。この連番は、項目の連番にも理由にも加えない（この連番の音声がその区間にあったとは確かめられない）。項目の開始は、この連番の分かっている終わり（元の範囲を行の範囲がすべて覆うなら、行の範囲の終わり。覆わない場合は下の定義）で、**欠ける連番の Chunk の開始と確かめられた値ではない。区間は、この連番の末尾を含みうる。** サンプル数は区間の全体の長さで、欠ける連番の録音の長さではない。区間の両端は決まるので、区間は 1 回だけ数え、連結した録音には同じ長さの無音を 1 つ補い、長さの分からない欠落（`hasUnknownLengthLoss`）には数えない。例: 印のある記録と WAV が連番 0 の [0, 100) で、連番 1 が欠番、連番 2 が 300 から始まるなら、項目は連番 1 の [100, 300)・理由 `missing_sequence` の 1 つ（注記は `seq=000001 start=100 samples=200 reason=missing`）で、連番 0 の末尾を含みうる。WAV が [0, 60) なら、連番 0 の [60, 100)（`lost_unsaved`）と連番 1 の [100, 300) の 2 項目になる（連番が違うので 1 項目にまとめない）。**受け取った側の読み方:** 目録では、`missing_sequence`・`quarantined` を含む項目の直前の連番が、`unverifiedUnsaved` か `lost_unsaved` の項目にあれば、その項目の開始を Chunk の境界として扱わず、区間が直前の連番の末尾を含みうるものとして扱う。注記（`ICMT`）には見分ける情報がないので、`missing`・`quarantined` を含む項目の `start` は、どれも Chunk の境界と確かめられた値として扱わない。目録にも注記にも、この場合だけの欄・印は足さない。**印のある記録の元の範囲の終わりより後から、同じ連番の行が始まるなら**（[storage.md](storage.md) §9 の手順 3 の②の確かめられない区間）、この項には当たらず（元の範囲は覆われていない）、元の範囲の欠落は通常どおり `lost_unsaved` で入れ、その間の区間は、欠落の項目とまとめずに別の 1 項目として、同じ理由で `omissions` と注記に入れる（どの WAV も覆わない位置を、理由の付かない無音にしない）。この項目が示すのは、その位置の音声がこの書き出しに入っていないことだけで、元の Chunk がそこまで続いていたことは示さない。**印のある記録の元の範囲を行の範囲がすべては覆わない場合（一部だけを覆う・重ならない）と、同じ連番の行がない場合も、元の Chunk の終わりは確かめられない**（2027-01-01。開始位置が不明な行がある連番は前の項で扱い、`inconsistent` の連番（[storage.md](storage.md) §9 の手順 3）は次の項で扱う）: 元の範囲の残りは通常どおり `lost_unsaved` で `omissions` に入れ、`unverifiedUnsaved` には入れない。そのうえで、元の範囲の終わりと行の範囲の終わりの遅い方を、この連番の**分かっている終わり**とし、その先を、すべて覆う場合と同じに扱う。①この連番より後に開始位置の分かる保存済みの Chunk がなければ、長さの分からない欠落（`hasUnknownLengthLoss`）に数え、連結した録音を作らず、`totalSamplesIsPartial` を `true` にする（例: 記録が [0, 100)・WAV が [0, 60) で最後の Chunk なら、[60, 100) を無音で補った録音を、終わりまでそろったもののように作らない）。②直後の連番の開始位置が分かり、その開始が分かっている終わりより後なら、間の区間もこの連番の確かな欠落として入れる。**`lost_unsaved` の残りと切れ目なく続くなら 1 項目にまとめる**（例: 直後の連番が 150 から始まるなら [60, 150) の 1 項目。分けると、受け取った側が後の項目を確かめられない区間と読む）。確定待ちの会議では未保存の記録とその印から、例外確定した会議では `lossRecord` の `lost_unsaved` の項目の `range` と印の写し（[storage.md](storage.md) §6.2）から求め、確定の前後で同じになる（元の範囲の後ろに欠落がなければ、行の範囲の終わりが元の範囲の終わり以後にあるので、分かっている終わりは項目の `range` と行から決まる。②の間の区間は、すべて覆う場合と同じく、例外確定した会議では `confirmedGap` を使う。2027-01-02）。
- **例外: 開始位置の分かる行が、未保存の記録の元の範囲の外にはみ出す連番**（[storage.md](storage.md) §9 の手順 3 の `inconsistent`。2027-01-02）: 行の範囲の扱い（`invalid` なので入れず、理由 `invalid_header` で `omissions` に入れる。ハッシュの記録がない・読めないものは、上の選択に従う）は変えない。**元の範囲のうち行の範囲の外だけを、理由 `lost_unsaved` の別の項目で** `omissions` と連結した録音の注記（`reason=unsaved`）に入れる（同じサンプルを 2 つの項目に入れない。外がなければ入れない）。行の範囲と元の範囲の間が空くなら、その間も元の範囲の残りと 1 項目にまとめる（分けると、受け取った側が後の項目を確かめられない区間と読む）。`unverifiedUnsaved` には入れない（行の開始位置が分かり、入っていない位置が決まるため）。確定待ちの会議ではスナップショットの未保存の記録と行から、例外確定した会議では、`lossRecord` の `range`（行の範囲）と `unsavedRange`（記録の元の範囲）の両方を持つ `invalid_header` の項目（[storage.md](storage.md) §6.2）から求め、確定の前後で同じになる。例外確定の後に DB を作り直すと、照合 d がこの WAV を `present` で登録し直すことがあるが（比べる未保存の記録がもうない）、この形の項目がある連番では、その `present` を `invalid` として扱い、承認した内容を変えない。確定の後に WAV のファイルが失われていれば、行の範囲の理由は、ほかの連番と同じく `missing_file` になる（行がなくなっていれば、行の範囲は項目の `range` から求める）。**記録に印 `originalEndUnconfirmed` があれば**（例外確定した会議では、同じ項目の印の写し）、元の範囲の終わりと行の範囲の終わりの遅い方を分かっている終わりとし、前の項の①・②と同じに扱う（後に開始位置の分かる保存済みの Chunk がなければ長さの分からない欠落に数え、直後の連番の開始までに間があればその区間も `lost_unsaved` で入れる）。ただし、この連番の項目は `confirmedGap` を持たないので、②の区間は確定の前後とも行の位置から求める。確定の後に直後の連番の行がなくなれば、間の区間は、前の項の、直後の連番の位置が分からない場合のとおり、欠ける連番だけの項目に入る。例: 印のある記録が [50, 150)・WAV が [0, 100) なら、`omissions` は [0, 100)（`invalid_header`）と [100, 150)（`lost_unsaved`）で、最後の Chunk なら連結した録音を作らず `totalSamplesIsPartial` が `true`、直後の連番が 180 から始まるなら後の項目が [100, 180) になる。
- 隔離したファイル（会議の `quarantine/`）・書きかけ（`.part`）・SQLite のファイルは、どの種類にも含めない。

**連結した録音の計画**（基本設計 §2 の規則）:

```swift
/// 連結した録音に入れる保存済みの Chunk
public struct ConcatenationSource: Equatable, Sendable {
    public let sequence: ChunkSequence
    public let range: SampleRange

    public init(sequence: ChunkSequence, range: SampleRange) {
        self.sequence = sequence
        self.range = range
    }
}

/// 連結した録音の 1 つの区間
public enum ConcatenationPiece: Equatable, Sendable {
    /// 保存済みの Chunk の PCM を、そのまま入れる
    case audio(ConcatenationSource)
    /// 欠落した区間を、同じサンプル数の無音で補う
    case silence(SampleRange)
}

/// 連結した録音の計画（基本設計 §2）。純粋関数
public enum ConcatenationPlan {
    /// sources: 入れる Chunk（保存済みで、ヘッダの検証に通ったもの。ハッシュが合わないものも入れる。ハッシュの記録がない・
    /// 読めないものは、手順 6 で含めると選んだ場合だけ入れ、含めない場合は入れずに無音で補う。§2）
    /// knownEnd: 範囲の分かっている欠落（未保存の記録の元の範囲など）を含めた、音声の終わりの位置
    /// hasUnknownLengthLoss: 長さの分からない欠落がある（最後の Chunk より後の範囲を持たない欠落〈末尾の隔離など。最後の Chunk の連番か後の連番の、
    /// 終わりが確かめられていない未保存の記録を含む〉と、
    /// スナップショットの losses の interruption_drain。目録では omissions ではなく unknownLengthLosses に入るものも数える）
    /// hasUnknownPositionChunk: 開始位置が不明な Chunk（storage.md §9 の照合 d）が 1 つでもある
    public static func make(
        sources: [ConcatenationSource], knownEnd: Int64, hasUnknownLengthLoss: Bool, hasUnknownPositionChunk: Bool,
    ) throws(ExportFailure) -> [ConcatenationPiece] {
        // 位置の分からない録音は、置く位置も、除いて無音で補う区間も決められない。連結した録音は作らない
        // 長さの分からない欠落も同時にあれば、そのことも返す（画面が export_audio_missing も並べて出す。§3.1 の手順 6）
        guard !hasUnknownPositionChunk else { throw .unknownChunkPosition(alsoUnknownLengthLoss: hasUnknownLengthLoss) }
        // 長さの分からない欠落は、推定の長さの無音で補わない。連結した録音は作らない
        guard !hasUnknownLengthLoss else { throw .unknownLengthLoss }
        var pieces: [ConcatenationPiece] = []
        var cursor: Int64 = 0
        for source in sources.sorted(by: { $0.range.start < $1.range.start }) {
            // 範囲が重なるのは記録の不整合。同じ範囲を 2 回出力しない
            guard source.range.start >= cursor else { throw .inconsistentRanges }
            if let silence = SampleRange(start: cursor, count: source.range.start - cursor), silence.count > 0 {
                pieces.append(.silence(silence))
            }
            pieces.append(.audio(source))
            cursor = source.range.end
        }
        if let tail = SampleRange(start: cursor, count: knownEnd - cursor), tail.count > 0 {
            pieces.append(.silence(tail))
        }
        return pieces
    }

    /// 連結した録音の全体のサンプル数
    public static func totalSamples(of pieces: [ConcatenationPiece]) -> Int64 {
        pieces.reduce(0) { total, piece in
            switch piece {
            case let .audio(source): total + source.range.count
            case let .silence(range): total + range.count
            }
        }
    }
}
```

| 規則 | 内容 |
| --- | --- |
| 位置 | 各 Chunk の位置は、その開始サンプル（書き出しの開始時のスナップショットの値。§3.4）で決める。開始サンプルの順に並べる |
| 無音で補う区間 | **保存済みの Chunk で覆われない区間だけ**を、同じサンプル数の無音にする。欠番・ファイル欠損・不正なヘッダ・途中の隔離は、前後の Chunk の終わりと始まりから区間が決まる。一部だけ救済した Chunk は、救済した分をそのまま入れ、残りだけが無音になる。WAV のファイルがない行と未保存の記録が同じ連番にあっても、どちらも覆う WAV ではないので重なりの検査に当たらず、下の注記の欠落の項目は §4.2 の `omissions` と同じ分け方で、同じサンプルを 2 回書かない。**注記の理由は、目録の符号ではなく基本設計 §2 の `ICMT` の符号で書く**（目録の `missing_file` は `file_missing`、`lost_unsaved` は `unsaved`。ほかに `missing_sequence` は `missing`、`unsaved_in_memory` も `unsaved`。`invalid_header`・`quarantined`・`unverified` は同じ）。したがって、行の範囲は `reason=file_missing`、その外だけが `reason=unsaved` になる（2026-12-28）。終わりが確かめられていない未保存の記録の連番の直後に、欠番・隔離が続く項目の `start` は、Chunk の境界と確かめられた値ではない（上の例外。2027-01-02） |
| 末尾 | 範囲の分かっている欠落（未保存の記録の元の範囲、失われた未保存）が最後の Chunk より後にあれば、その終わり（`knownEnd`）までを無音にする |
| 長さの分からない欠落 | 最後の Chunk より後に、範囲を持たない欠落（末尾の隔離など。最後の Chunk の連番か後の連番の、終わりが確かめられていない未保存の記録（上の例外）を含む）がある場合は、**作らない**（`unknownLengthLoss`）。推定の長さで無音を補わない。録音一式は作れる |
| 位置の分からない録音 | 開始位置が不明な Chunk が 1 つでもあれば、**作らない**（`unknownChunkPosition`）。その Chunk を除いて無音で補わない（§2 の例外の③）。録音一式は作れる |
| 範囲の重なり | 保存済みの Chunk の範囲が重なる場合は、記録の不整合として作らない（`inconsistentRanges`）。同じ範囲を 2 回出力しない |
| 空白区間 | 無音を入れない（長い中断で巨大になるため）。そのため、連結した録音の中の位置は、会議全体のサンプル番号（音声時刻）と一致する |
| 大きさ | WAV のヘッダの上限（4 GiB 未満）に収まらない場合は、作らずに理由を表示する（`archiveLimitExceeded`）。16 kHz・16 bit・モノラルでは約 37 時間分に当たる |

- `knownEnd`・`hasUnknownLengthLoss`・`hasUnknownPositionChunk` は、`ExportService` が、書き出しの開始時のスナップショット（§3.4）の Chunk の一覧・未保存の記録・欠落の記録から求める。DB と `meeting.json` は読まない。
- 連結した録音での位置（秒）は、`サンプル番号 ÷ 16,000` である。会議時刻（空白区間を含む）との対応は、[architecture.md](architecture.md) §4 の式で求める。文字起こしの書き出し（§8）に、連結した録音での位置を併記する。
- 書き方は、WAV のヘッダ（全体のサンプル数）を先に書き、区間ごとに追記する。無音は、0 のバイト列を 1 MB ずつ追記する（全体をメモリに載せない）。注記があれば、最後に下の `LIST` チャンクを追記する。

**連結した録音の注記（`LIST`（`INFO`）チャンク。基本設計 §2 の申し送り）:** 補った欠落区間・ハッシュの不一致・利用者が含めると選んだ検証できない Chunk（§2 の例外。`MinutesMobile unverified:` の項目）のいずれかがある場合だけ（検証できない Chunk だけで、欠落も不一致もない場合も置く）、`data` チャンクの**後ろ**に 1 つ置く（`data` は常に 44 バイト目から始まる）。

```swift
/// 連結した録音の注記のチャンク（基本設計 §2）。comment は固定の書式の ASCII だけ（タイトルを入れない）
public enum WAVAnnotation {
    /// "LIST" + 大きさ + "INFO" + "ICMT" + 大きさ + 本文 + NUL + 詰め物（必要なら 1 バイト）
    public static func listChunk(comment: String) -> [UInt8]? {
        guard comment.utf8.allSatisfy({ (0x20 ... 0x7E).contains($0) }) else { return nil }
        let text = Array(comment.utf8) + [0]
        let padding: [UInt8] = text.count.isMultiple(of: 2) ? [] : [0]
        let subchunk = Array("ICMT".utf8) + littleEndian(UInt32(text.count)) + text + padding
        let body = Array("INFO".utf8) + subchunk
        return Array("LIST".utf8) + littleEndian(UInt32(body.count)) + body
    }

    /// RIFF の大きさの欄に収まるか（ファイル全体 − 8 が 32 bit に収まる）。上限の判定と書き込みで同じ計算を使う
    public static func fits(totalSamples: Int64, annotationBytes: Int) -> Bool {
        let fileBytes = Int64(WAVHeader.byteCount) + totalSamples * 2 + Int64(annotationBytes)
        return fileBytes - 8 <= Int64(UInt32.max)
    }

    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)]
    }
}
```

| 位置（`LIST` の先頭から） | 大きさ | 内容 |
| --- | --- | --- |
| 0 | 4 | `LIST` |
| 4 | 4 | 以後の大きさ（リトルエンディアン）= 4 + 8 + `ICMT` の大きさ + 詰め物 |
| 8 | 4 | `INFO` |
| 12 | 4 | `ICMT` |
| 16 | 4 | `ICMT` の大きさ = 本文のバイト数 + 1（終端の NUL を含む。詰め物は含めない） |
| 20 | 本文 + 1 | 本文（ASCII の 0x20〜0x7E だけ）と終端の NUL |
| 20 + 本文 + 1 | 0 か 1 | 詰め物（`ICMT` の大きさが奇数のときだけ 0x00 を 1 バイト。チャンクを偶数長にそろえる） |

- RIFF の大きさの欄（4 バイト目）は「ファイル全体 − 8」（`LIST` を含む）にする。ヘッダは先に書くので、注記の本文は書き始める前に、スナップショット（§3.4）から作って長さを決めておく。
- **上限の判定は、注記を含めた大きさで行う**（`WAVAnnotation.fits`。詰め物の 1 バイトで上限が変わるため、`listChunk` の戻り値の長さをそのまま渡す）。収まらなければ `archiveLimitExceeded`。
- 本文の書式（`MinutesMobile hash-mismatch: …`・`MinutesMobile loss: …`・`MinutesMobile unverified: …` を `;`（直後に空白 1 つ）で区切って並べる）は基本設計 §2 のとおりである。数値と英字の理由だけで、タイトル・本文を入れない。

---

## 3. 手順・失敗・書き出し ID

満たす要件: FR-EXP-01〜03、SEC-DAT-06、SEC-INT-01・03、TST-GEN-05 ／ 決定: BD-EXP-03・04・07・08、BD-UI-08

### 3.1 手順

| 順 | 処理 | 失敗（`ExportFailure`） |
| --- | --- | --- |
| 1 | 画面（SC-07）で種類を選ぶ。警告「書き出したファイルは、このアプリの保護の外に出ます」を出し、「了承して書き出す」を押したときだけ進む（毎回。省く設定は作らない。BD-EXP-04） | — |
| 2 | `ExportService.begin(meeting:kind:)`。要求を検査する: 録音中の会議なら拒否する（緊急書き出しを除く）。削除を始めた会議なら拒否する。**検査に通ったら、その直後（手順 3 の作業の受け付けより前）に書き出しの開始時のスナップショットを 1 回だけ取る**（§3.4。目録・ファイル名・注記・連結した録音・文字起こしの書き出しは、すべてこの写しから作る。基本設計 §3 の図と同じ位置）。スナップショットは `MeetingStore` のメモリ上の写しで、会議のファイルを開かないので、受け付けの前に取ってよい（[storage.md](storage.md) §8 の「呼ぶ側」） | `recordingInProgress`・`meetingBeingDeleted` |
| 3 | **作業の受け付け（書き出しの受け付けはこの 1 点だけ）:** `ProtectionCoordinator.accept(.export, for:)`（[storage.md](storage.md) §8）を呼び、`WorkLease` が返ってから手順 4 へ進む。保管中（`sealed`）の会議と、このプロセスで処理中へ戻し終えていない会議は、処理中の保護クラスへ戻してから受け付けられる（BD-EXP-08）。**受け付けに失敗したら**（`ProtectionFailure`）、`storage`（戻しの書き込みで失敗した `StorageFailure`）を返す（問題 `export_failed`。§3.2）。このとき一時のディレクトリはまだ作っていないので消すものはない。`WorkLease` がないので `release` も呼ばない。手順 2 の写しは捨てる。戻しの途中の会議は `sealed` のまま残り、次の受け付けで最初から戻し直す（[storage.md](storage.md) §8 の `unseal`）。**緊急書き出しは、この手順を通らない**（下の注記） | `storage`（緊急書き出しを除く） |
| 4 | 書き出し ID を発番する（`IDGenerator`）。`tmp/export/{meetingId}/{exportId}/` を作る（[storage.md](storage.md) §2.2）。**緊急書き出しでは、作れなくても失敗にせず、§7 のメモリ上の経路へ進む** | `storage`（緊急書き出しを除く） |
| 5 | **録音を含む種類（録音一式・連結した録音）だけ**、各 Chunk を検証つきで読む（ヘッダとハッシュ。[storage.md](storage.md) §6.1）。**読みながら、各 Chunk のファイル全体の SHA-256 を 1 回目の値として計算し、その書き出しの実行の中だけ（メモリ上）に控える。ハッシュの記録がない・読めない Chunk も同じく計算して控える**（手順 8 の 2 回目の値と比べ、検証の後に変わったかを決めるため。下の注記）。控えた値でハッシュの記録を作らない・書き換えない（確かめていない内容を保存時の値として残さないため）。目録の `sha256` にも入れない（記録がない・読めない Chunk では `null` のまま。§4.2）。控えた値は書き出しの終わり（手順 9 の `cancelled`・手順 10・失敗）で捨てる。文字起こしの種類（`transcript_text`・`transcript_markdown`）は Chunk を読まず、版のファイルの完全性だけを照合する（[transcription.md](transcription.md) §6.3） | `transcriptVersionRejected` |
| 6 | **連結した録音では、確認を出す前に、開始位置が不明な Chunk の有無を確かめる。1 つでもあれば、ハッシュが合わない Chunk の件数も確認も返さずに `unknownChunkPosition` で止め、問題 `export_audio_position_unknown` で録音一式を案内する。長さの分からない欠落（`hasUnknownLengthLoss`）も同時にあれば、`unknownChunkPosition(alsoUnknownLengthLoss: true)` を返し、画面は `export_audio_missing` も並べて出す（欠落した部分の音声が失われている可能性を伝える）**（§2 の例外の③。ヘッダの検証・ハッシュの記録によらない。確認を先に出すと、①' の Chunk を含む件数の確認で「やめる」を選んだ利用者に `cancelled` だけが返り、連結した録音を作れない理由と録音一式の案内が届かないため）。それ以外（録音一式と、開始位置が不明な Chunk のない連結した録音）は次のとおり: 録音を含む種類で、ハッシュが合わない Chunk があれば、件数を画面に返し、続けるかを利用者が選ぶ（問題 `export_integrity_warning`）。続ける場合は、そのまま入れて目録に印を付ける。開始位置が不明な Chunk のうちハッシュの記録が読めて一致しないもの（§2 の例外の①'）も、この件数に数え、続ける場合は `chunks` に開始サンプル `null`・記録の `sha256`・`hash_mismatch` で入れる（`omissions` には入れない）。**ハッシュの記録がない・読めない Chunk（開始位置が分かっているもの（§2 の例外。録音一式と連結した録音）と、録音一式での開始位置が不明なもの（§2 の例外の②））があれば、ハッシュが合わない Chunk とは別の件数として返し、含めるかを別に選ばせる**（問題 `export_unverified_audio`。選択は「含めずに書き出す」・「含めて書き出す」・「やめる」で、画面は §3.3 の順 5。既定は含めない。各選択での目録・注記・無音の扱いは §2 のとおり。選ぶまで作成を始めない。黙って含めない・黙って除かない。基本設計 §3）。**両方がある場合も、2 つの件数と選択は分けたまま示す。** `export_integrity_warning` の「録音は無事か」は、保存時と一致することを確かめた部分だけを無事とし（[ui.md](ui.md) §6）、ハッシュの記録がない・読めない Chunk を無事な部分に含めない（「残りは無事」とは書かない。検証できない Chunk は確かめていないため）。文字起こしの種類では行わない（Chunk の傷みは、その書き出しの中身に関わらないため、警告も続けるかの確認も出さない） | `unknownChunkPosition`（連結した録音で開始位置が不明な Chunk がある場合。確認より先）・`cancelled`（やめた場合） |
| 7 | 必要な大きさ（下の式）を見積もり、空き容量が「必要な大きさ + 予備（200 MB）」以上であることを確かめる（BD-EXP-07）。**見積もりは、手順 6 で利用者が選び終えてから、書き込み（手順 8）を始める前に行う。録音一式では、その選択で入れる Chunk だけを数える。連結した録音では、`ConcatenationPlan` の全体のサンプル数（欠落した区間と含めないと選んだ Chunk を補う無音を含む）と、選択を反映した注記（`LIST`。詰め物を含む）の大きさを数える（下の式）**（録音一式では、ハッシュが合わない Chunk は続けると選んだ場合だけ、ハッシュの記録がない・読めない Chunk は含めると選んだ場合だけ数え、除く Chunk は数えない。入れる Chunk は手順 6 の選択で決まるので、選択の前に見積もると、除く Chunk の分だけ多く見積もって拒否したり、含める Chunk を数えずに書き込みの途中で容量が尽きたりする）。手順 6 の 2 つの確認と、開始位置が不明な Chunk・ハッシュが合わない Chunk の扱いは変えない。足りなければ一時ファイルを作らずに、手順 6 の `cancelled` と同じく、一時のディレクトリを消してから失敗を返す。**緊急書き出しでは行わない**（下の注記） | `insufficientSpace(requiredBytes:)`（緊急書き出しを除く） |
| 8 | 一時ファイルを作る（順に書く。進み具合を「済んだ Chunk の数 ÷ 全体」で流す） | `archiveLimitExceeded`・`unknownLengthLoss`・`unknownChunkPosition`（手順 6 で先に返すので通常は起きない。`ConcatenationPlan.make` の守り）・`inconsistentRanges`・`storage` |
| 9 | **録音一式で、手順 8 の 2 回目の読みで内容が変わった Chunk（下の注記）があれば、共有シートを出す前に件数を画面に返し、共有するかを利用者が選ぶ**（問題 `export_changed_during_export`。手順 6 の `export_integrity_warning` とは別の問題。選ぶまで共有シートを出さない）。共有する場合と、変わった Chunk がない場合は、一時ファイルの場所を画面へ返す。画面が共有シートを出す（§3.3）。共有しない場合は、一時のディレクトリを消してから `cancelled` を返し、手順 10 と同じく保護クラスを見直す | `cancelled`（共有しないと選んだ場合） |
| 10 | 共有シートの完了・取り消しで、`ExportService.finish(exportId:)` を呼ぶ。一時のディレクトリを消し、保護クラスを見直す | — |

- **緊急書き出しは、事前の空き容量の確認（手順 7）をせず、書き込みを試してから戻る**（決定）。緊急書き出しを使うのは容量の枯渇で Chunk を保存できない場面なので、事前の確認は常に通らず、メモリ上の経路に届かなくなるためである。手順 4 の一時のディレクトリの作成、または §7 の一時ファイルの書き込み・同期のどれかに失敗したら（`disk_full` を含む）、作りかけの一時ファイルを消し（消せなくても続ける）、§7 の手順 5 のメモリ上の経路で渡す。
- **緊急書き出しは、手順 3 の作業の受け付け（`accept`）を通さない**（決定）。会議ディレクトリのファイルを読まず（メモリ上の PCM の写しだけ。§7）、書くのも保護クラスの切り替えの対象の外の `tmp/`（[storage.md](storage.md) §8 の「対象の外」）かメモリ上のデータだけなので、会議の保護クラスに関わらない。受け付けの失敗（保護クラスの書き込みの失敗）で救い出しの経路を塞がないためで、事前の空き容量の確認をしないのと同じ理由である（基本設計 §7）。
- **受け付けの後のすべての出口で `release` を呼ぶ。** 手順 3 で受け付けた後は、手順 4〜9 の失敗・中止（`storage`・`transcriptVersionRejected`・`unknownChunkPosition`・`cancelled`・`insufficientSpace(requiredBytes:)`・`archiveLimitExceeded`・`unknownLengthLoss`・`inconsistentRanges`、削除による中止）、手順 9 の「共有しない」、手順 10 の完了・取り消しのどれで終えても、一時のディレクトリを作っていれば消してから、`ProtectionCoordinator.release(_:)` に手順 3 の `WorkLease` を渡す（最後の作業なら保管を判定し直す。[storage.md](storage.md) §8）。本節の「保護クラスを見直す」は、この `release` を指す。アプリが終了して `release` を呼べなかった場合は、起動時の復旧の手順 9 で見直す（基本設計 §3）。

必要な大きさの見積もり（手順 7）: 種類ごとに数える対象が違う。

- 録音一式: 「入れる Chunk（手順 6 の選択で決まる）のバイト数の合計 + エントリごとに 76 バイトと名前の長さの 2 倍 + 目録」。除く Chunk（続けないと選んだハッシュが合わない Chunk・含めないと選んだハッシュの記録がない Chunk）は数えない。選択と扱いは手順 6 のとおりで変えない。
- 連結した録音: 「44 + 全体のサンプル数 × 2 + 注記の大きさ」。全体のサンプル数は `ConcatenationPlan` の全体（欠落した区間・含めないと選んだ Chunk を補う無音を含む。§2）で、入れる Chunk だけの合計ではない。注記の大きさは、手順 6 の選択を反映した注記の本文から作った `WAVAnnotation.listChunk` の戻り値の長さ（詰め物を含む）で、注記を置かない場合だけ 0 にする（欠落も不一致もなく、含めると選んだ検証できない Chunk だけがある場合も注記を置くので数える。§2）。上限の判定（`WAVAnnotation.fits`）と同じ長さを使う。
- 文字起こし: 「版のファイルの大きさの 2 倍」（上限の目安）。

- 録音を含む種類では、Chunk は 2 回読む。1 回目（手順 5）は検証だけを行い、結果を利用者に示す（手順 6）。2 回目（手順 8）は、読みながら SHA-256 と CRC-32 を計算して書く。2 回目の SHA-256 が 1 回目と違えば、途中で内容が変わったものとする（基本設計 §3 の「検証の後の変化」）。**2 回目も、その Chunk のバイト列を ZIP・連結した録音に書く前に、WAV のヘッダを 1 回目と同じ規則で検証し直す**（[storage.md](storage.md) §6.1）。通らなければ、種類によらず書き出しを中止する（`storage` の `verification_mismatch`。録音一式でも `changedDuringExport` の印を付けて入れない）。**ファイルの長さの変化もこの検証で中止する:** 1 回目と同じ規則は、ファイルの大きさとヘッダのサンプル数の整合と、サンプル数がスナップショットの行（手順 7 の見積もりに数えた長さ）と同じことを確かめる（[storage.md](storage.md) §6.1 の検査の表の 3）。2 回目は、読む前にファイルの大きさを確かめ、「44 + スナップショットのサンプル数 × 2」と違えば（長くなった・短くなった）中身を読まずに中止する。**読む量もこの長さで区切る**（大きさを確かめた後・読み終える前にも長さは変わりうるため）: 2 回目の読みは、この長さを読んだところで止め、それより先のバイトを ZIP・連結した録音に書かない。読み終えたら続けて 1 バイトを読もうとし、余りのバイトがあれば（読む間に長くなった）中止する。この長さに届く前にファイルの終わりに達した場合（読む間に短くなった）も中止する。どちらも、大きさの確認で中止する場合と同じ扱いである（`storage` の `verification_mismatch`。録音一式でも `changedDuringExport` の印を付けて入れない。一時のディレクトリを消し、共有しない）。したがって、2 回目に書くバイト数は手順 7 で数えた大きさを超えず、予備（200 MB）を食わない（見積もりの式は変えない）。**ヘッダの検証・長さの確認で中止した場合（上のすべて）は、**一時のディレクトリを消し、共有せずに、検証からやり直すかを利用者が選ぶ（やり直すと、1 回目の検証でヘッダの不正として扱われ、`omissions` の `invalid_header` になる）。不正なヘッダの音声を書き出しに入れず、共有しないためである。**長さが同じで中身だけが変わった場合は、この中止とやり直しの対象にしない:** 下の `changedDuringExport` の扱いのまま（録音一式は中止せず、ZIP を書き終えてから手順 9 で共有するかを利用者が選ぶ。連結した録音は下のとおり中止する）。1 回目と比べるので、続けると選んだハッシュが合わない Chunk と、含めると選んだハッシュの記録がない Chunk も、手順 6 の承知を改めて尋ねず、検証のときから変わった場合だけ数える。**録音一式では中止しない:** 2 回目に読んだバイト列をそのまま ZIP に入れ、目録の `chunks` の `changedDuringExport` を `true`、`exportedSHA256` を 2 回目の値（ZIP に入れたバイト列の値）にする。**検証の結果（`verification`）は手順 5 の結果（`verified`・`hash_mismatch`・`unverified`）のまま書き換えない**（1 回目の結果と、その後に変わったことを別の欄で示す。たとえば含めると選んだ検証できない Chunk が変わった場合は `unverified` と `changedDuringExport: true` の両方が残る）（目録は最後のエントリなので、WAV をすべて書いた後に印を付けられる）。ZIP を書き終えたら、手順 9 で共有するかを利用者に選ばせる。**連結した録音では中止する**（`storage` の `verification_mismatch`。目録を持たず、注記はヘッダとともに先に書いているので、変わったことを WAV の中に記録できないため）。共有せずに一時のディレクトリを消し、理由を示して、検証からやり直すかを利用者が選ぶ（基本設計 §3）。
- 手順 8 の途中で失敗・中止した場合も、一時のディレクトリを消してから失敗を返す。
- 文字起こしの版が照合に通らない場合は、その版を書き出さない（続ける選択肢を出さない）。録音だけの書き出しは続けられる（基本設計 §3）。
- ログは、`export_started`（種類）と `export_finished`（種類・結果・バイト数）を出す。**タイトルとファイル名は出さない**（[architecture.md](architecture.md) §9.2）。

### 3.2 失敗と書き出し ID

| 失敗（`ExportFailure`。[architecture.md](architecture.md) §8.1） | 起きる条件 | 問題の種類 |
| --- | --- | --- |
| `recordingInProgress` | その会議が録音中（緊急書き出しを除く） | `export_unavailable` |
| `meetingBeingDeleted` | 削除を始めた会議（確認の後から。墓標の後も） | `export_unavailable` |
| `insufficientSpace(requiredBytes:)` | 空き容量が足りない（緊急書き出しを除く。緊急書き出しは確認をせず、書けなければ §7 のメモリ上の経路へ移る） | `export_insufficient_space` |
| `archiveLimitExceeded` | 4 GiB 以上・65,535 件以上（§4.1）、または連結した録音が 4 GiB 以上 | `export_unavailable` |
| `unknownLengthLoss` | 連結した録音で、長さの分からない欠落がある | `export_audio_missing`（「録音は無事」と言わず、音声の欠落を伝え、録音一式を案内する） |
| `unknownChunkPosition` | 連結した録音で、開始位置が不明な Chunk がある（§2 の例外の③） | `export_audio_position_unknown`（「録音は無事」と言わず、位置の分からない録音があることを伝え、録音一式を案内する。長さの分からない欠落も同時にある場合は、先に判定するこちらを `alsoUnknownLengthLoss: true` で返し、`export_audio_missing` も並べて出す（どちらも重大度は警告。[ui.md](ui.md) §6）。欠落がなければ `export_audio_position_unknown` だけを出す） |
| `inconsistentRanges` | 連結した録音で、Chunk の範囲が重なる | `export_unavailable` |
| `transcriptVersionRejected` | 版のファイルが照合に通らない | `transcript_version_rejected` |
| `cancelled` | 利用者の中止、削除による中止 | `export_failed`（利用者の中止では表示しない） |
| `storage(StorageFailure)` | 読み書きの失敗。作業の受け付けで処理中の保護クラスへ戻せなかった場合（§3.1 の手順 3。`ProtectionFailure` が持つ `StorageFailure`）を含む | `export_failed` |

| 規則 | 内容 |
| --- | --- |
| 書き出し ID | 書き出しごとに `IDGenerator.makeUUID()` で作る。一時のディレクトリの名前と、要求と応答の対応付けに使う |
| 同時の書き出し | 1 つの会議につき、同時に 1 つ。進行中に次の要求が来たら、前の書き出しを中止して片付けてから始める |
| 古い応答 | 進み具合・完了・失敗には、書き出し ID を添える。`ExportStore` は、現在の書き出し ID と合わない応答を捨てる（TST-GEN-05） |
| 削除との関係 | `DeletionService` は、確認の後すぐに `ExportService.rejectExports(for:)` を呼ぶ。以後、その会議の `begin` は `meetingBeingDeleted` を返す（書き出し中でなくても）。削除要求を作れずに削除を中止した場合は、`DeletionService` が同じプロセスの中で `ExportService.acceptExports(for:)` を呼んで拒否を解除する（再起動を待たない）。書き出し中なら、削除要求を永続化した後に中止し、中止の完了（一時ファイルへの書き込みが止まったこと）を返してから、削除が進む（上限 10 秒。[storage.md](storage.md) §10 の手順 1） |
| 保存の入口 | `ExportService` は、Domain の protocol（`ExportSource`: Chunk の一覧と検証つきの読み出し、版の読み出し、会議のメタデータ。`ExportSink`: 一時ファイルの作成・追記・削除）越しに `MeetingStore` を使う。一時ファイルを作る関数は、会議に削除要求がないことを確かめる |

### 3.3 書き出しの画面（SC-07）と共有シート

| 順 | 要素 | 内容 |
| --- | --- | --- |
| 1 | 種類の選択 | 「録音一式（ZIP）」「連結した録音（WAV）」「文字起こし（テキスト）」「文字起こし（Markdown）」。選べない種類は、理由を添えて無効にする |
| 2 | 未保存の案内（未保存があるとき） | 「まだ保存できていない録音が N 件あります。この分は含まれません。『未保存分を書き出す』で保存してください」と、緊急書き出しへの操作 |
| 3 | 警告 | 「書き出したファイルは、このアプリの保護の外に出ます。保存先と共有先は、ご自身で管理してください」 |
| 4 | 主ボタン | 「了承して書き出す」 |
| 5 | 検証の結果の選択（§3.1 の手順 6。録音を含む種類で、当たる Chunk があるとき） | ハッシュが合わない Chunk があれば問題 `export_integrity_warning` の 3 点と「このまま書き出す」「やめる」。ハッシュの記録がない・読めない Chunk があれば問題 `export_unverified_audio` の 3 点と「含めずに書き出す」（既定）「含めて書き出す」「やめる」（[ui.md](ui.md) §6）。両方あれば、2 つの件数と選択を分けて順に出し、どちらも選び終えるまで作成（手順 7 以降）を始めない。どちらかで「やめる」を選べば `cancelled` |
| 6 | 進み具合 | 「書き出しを準備しています（120 件中 45 件）」と「中止」 |
| 7 | 共有シート | 一時ファイルができたら出す |

```swift
/// 共有シートへ渡すもの
enum ShareItem {
    /// 一時ファイル（tmp/export/ の下）
    case file(URL)
    /// メモリ上のデータ（緊急書き出しで、一時ファイルを作れない場合）
    case data(Data, typeIdentifier: String, suggestedName: String)

    /// 共有シートの項目。一時ファイルもメモリ上のデータも NSItemProvider にそろえ、UIActivityItemsConfiguration に包む
    var itemProvider: NSItemProvider {
        switch self {
        case let .file(url):
            // 種類を拡張子から決められなければ、URL そのものを渡す
            return NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
        case let .data(bytes, typeIdentifier, suggestedName):
            let provider = NSItemProvider()
            provider.suggestedName = suggestedName
            provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .all) { completion in
                completion(bytes, nil)
                return nil
            }
            return provider
        }
    }
}

/// 共有シート（UIActivityViewController）を包む部品（BD-UI-08）。ShareLink は使わない。
/// 完了・取り消しのどちらでも onFinish を呼び、後始末（一時ファイルの削除）へつなぐ
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [ShareItem]
    /// 引数は、共有が完了したか（取り消しなら false）
    let onFinish: (Bool) -> Void

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        // NSItemProvider を activityItems に直接渡す形は、共有先がデータを受け取れることを確かめていない。
        // 項目の提供元を扱う UIActivityItemsConfiguration（iOS 14 以降）に包んで渡す
        let configuration = UIActivityItemsConfiguration(itemProviders: items.map(\.itemProvider))
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onFinish(completed)
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
```

| 決めたこと（申し送り） | 内容 |
| --- | --- |
| 包む部品 | `ActivityShareSheet`（`UIViewControllerRepresentable`）。`ShareLink` は使わない（BD-UI-08。静的解析の `no_share_link`） |
| 項目の渡し方 | 一時ファイル（`ShareItem.file`）もメモリ上のデータ（`ShareItem.data`）も `NSItemProvider` にし、`UIActivityItemsConfiguration(itemProviders:)` に包んで `UIActivityViewController(activityItemsConfiguration:)` で出す（`NSItemProvider` を `activityItems` に直接渡さない）。共有先が受け取れること・完了の通知が届くことは実機で確かめるまで保証しない（§10.4） |
| 完了の受け取り方 | `UIActivityViewController.completionWithItemsHandler` で受け取る。完了でも取り消しでも `onFinish` を呼び、`ExportStore` が `ExportService.finish(exportId:)` を呼ぶ |
| 入口 | 共有シートを出すのは、`ExportStore` の 1 か所だけである（警告と後始末を必ず通す） |
| 完了が届かない場合 | アプリが終了すると届かない。次の起動の復旧で `tmp/export/` を丸ごと消す（§6） |
| 覆いとの関係 | 共有シートを出している間も、覆い（[ui.md](ui.md) §7.1）は専用のウィンドウで上に出る |

### 3.4 書き出しの開始時のスナップショット（基本設計 §2 の申し送り）

```swift
/// 書き出しに使う値のすべて（基本設計 §2）。MeetingStore のメモリ上の状態の写しで、DB と meeting.json を読まずに作る
public struct ExportSnapshot: Equatable, Sendable {
    public let meeting: MeetingID
    /// 保存済みの Chunk（連番・開始サンプル・サンプル数・記録したハッシュ・ファイルの状態）。
    /// 開始位置が不明な Chunk（storage.md §9 の照合 d）は開始サンプルが nil。録音一式に入れるのは、ヘッダの検証に通り、
    /// かつハッシュの記録が読めるもの（一致しないものは手順 6 で続けると選んだ場合）か、記録がない・読めないもので利用者が
    /// 含めると別に選んだもの（既定は含めない）だけ（§2 の例外の①・①'・②。開始位置が分かっていて記録がない・読めない
    /// Chunk も、同じ選択で含めるかが決まる）。入れたものは目録の chunks に開始サンプル null で
    /// 載せる（§4.2）。連結した録音には入れない
    public let chunks: [SavedChunkEntry]
    /// メモリ上の未保存 Chunk と永続化した未保存の記録（連番・元の範囲・元の範囲が食い違う記録の両方を含む範囲かの印・元の範囲の
    /// 終わりが確かめられていない印（storage.md §3.1 の originalEndUnconfirmed。§2 の「終わりが確かめられていない未保存の記録」を見分ける））
    public let unsaved: [UnsavedChunkEntry]
    public let gaps: [MeetingDocument.GapRecord]
    /// 解消していない割り込みの記録: pendingInterruptions（storage.md §3.1）のうち、対応する空白区間（同じ識別子、または
    /// awaitedRebuildGeneration の再構築の空白区間）が gaps にないもの（recording.md §5.4 のⓓ-2 で残した記録など）と、
    /// 待つ再構築の空白区間が gaps にあっても開いたまま（resumed が nil）のもの（起動時の復旧のⓑで残した記録。その空白区間は
    /// 識別子を入れずに長さ不明のまま gaps に入れる）。空白区間に置き換えず、長さを補わない。目録の unresolvedInterruptions の元（§4.2）。
    /// 閉じた再構築の空白区間が gaps にある記録（関連付けの③の前）は、この一覧に入れず、gaps の写しのその空白区間に識別子・
    /// interruptionReason・interruptionEventAt を記録から入れて表す（③の後の meeting.json と同じ形。recording.md §5.4）
    public let unresolvedInterruptions: [MeetingDocument.PendingInterruptionRecord]
    /// lossRecord・隔離した連番・長さが不明な欠落
    public let losses: LossSummary
    /// タイトル・開始日時・確定方式・停止の記録（MeetingDocument.StopRecord。目録の stop の元）・入力経路の履歴・会議の状態
    public let metadata: MeetingMetadata
}

public protocol ExportSource: Sendable {
    /// 中断点（await）を含まない 1 つのメソッドで、actor のメモリ上の状態から写しを作る
    func exportSnapshot(of meeting: MeetingID) async throws(ExportFailure) -> ExportSnapshot
    // ほかの要件（検証つきの Chunk の読み出し・版の読み出し）は §3.2 の「保存の入口」のとおり
}
```

| 項目 | 設計 |
| --- | --- |
| 取得の方法 | `MeetingStore.exportSnapshot(of:)`（actor のメソッド）は、中に `await` を持たない。呼び出し側の `await` は actor に入るための待ちで、メソッドの中では別の処理（保存の再試行の成功など）が割り込まない。値はすべて、同じ時点の actor のメモリ上の状態（会議ごとの `MeetingState`。[storage.md](storage.md) §5.1）から取る |
| メモリ上に持つ形 | `MeetingStore` は会議ごとに `MeetingState`（値型）を持つ: 保存済みの Chunk の一覧（連番 → `SavedChunkEntry`）、未保存（連番 → `UnsavedChunkEntry`。メモリ上の保持と永続化した記録の両方）、空白区間、割り込みの記録（`pendingInterruptions`。空白区間に置き換えていないもの。§3.4 の `unresolvedInterruptions` の元）、欠落の記録、会議のメタデータ。起動の後は、起動時の照合（[storage.md](storage.md) §9）の結果から作る |
| 書き込みの前に状態へ反映する順序 | どの変更も、**同じ同期のメソッドの中で、先に `MeetingState` を更新してから** DB・`meeting.json` の書き込みを発行する（Chunk の登録は、登録の取引と `MeetingState` の更新を同じメソッドの中で続けて行う。未保存の記録の削除も同じ）。書き込みの I/O が終わっていなくても、状態に反映済みの登録・追加・削除・タイトルの変更はスナップショットに入る |
| 再試行の成功がスナップショットを変えないこと | スナップショットは値型の写しで、`MeetingState` への参照を持たない。書き出しは、手順 2 で取った写しの Chunk の一覧と未保存の記録だけを使い、その後の再試行の成功（未保存から保存済みへの移動）を見ない。1 つの写しの中で、同じ Chunk が保存済みと未保存の両方に現れるのは、一部だけ救済した連番と、開始位置が不明な WAV を登録した連番（[storage.md](storage.md) §9 の `positionUnverified`。§2 の「開始位置が不明な Chunk」）と、行はあるが WAV のファイルがない連番（同じ §9 の手順 2 の `Salvaged.none`。未保存の記録を消さずに残す。2026-12-26）だけである（どれも正しい状態） |
| 使う手順 | §3.1 の手順 2（要求の検査）の直後、手順 3 の作業の受け付けより前に 1 回だけ取り（メモリ上の写しで会議のファイルを開かないので、受け付けの前でよい。受け付けに失敗したら捨てる）、目録（§4.2）・連結した録音（§2）・文字起こしの書き出し（§8）・ファイル名（§5）・注記（§2）のすべてをこの写しから作る |
| 試験 | 保存の再試行の成功をスナップショットの取得の直後に起こし（差し替えで順序を決める）、書き出しの中身が取得の時点の写しのままであること。DB の書き込みを止めた状態でも、状態に反映済みの登録がスナップショットに入ること |

---

## 4. アーカイブ

満たす要件: FR-EXP-01、SEC-INT-01、SEC-INP-02 ／ 決定: BD-EXP-01・02・06

### 4.1 バイト配置

無圧縮（stored）・単一ディスク・ZIP64 なし・暗号化なし・コメントなしの ZIP である。数値はすべてリトルエンディアンで書く。

```swift
/// アーカイブの中の名前（BD-EXP-06）。固定の規則だけで作り、会議タイトルを使わない
public enum ArchiveEntryName {
    public static let manifest = "manifest.json"

    public static func chunk(_ sequence: ChunkSequence) -> String {
        "mic/\(sequence.fileStem).wav"
    }
}

/// 無圧縮（stored）の ZIP のバイト配置（BD-EXP-01）。純粋関数で、I/O を持たない
public enum ZIPFormat {
    /// ZIP64 は実装しない。合計は 4 GiB 未満、エントリは 65,535 件未満に限る
    public static let maxArchiveBytes: Int64 = 0xFFFF_FFFF
    public static let maxEntries = 0xFFFF

    private static let versionNeeded: UInt16 = 20
    /// 汎用フラグの bit 11（名前が UTF-8）
    private static let utf8Flag: UInt16 = 0x0800

    /// MS-DOS 形式の日時（UTC。1980 年より前は 1980-01-01 にする）
    public struct DOSDateTime: Equatable, Sendable {
        public let time: UInt16
        public let date: UInt16

        public init(_ instant: Date) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
            let year = parts.year ?? 1980
            guard (1980 ... 2107).contains(year) else {
                time = 0
                date = (1 << 5) | 1
                return
            }
            let clock = (parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2
            let day = (year - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1)
            time = UInt16(truncatingIfNeeded: clock)
            date = UInt16(truncatingIfNeeded: day)
        }
    }

    /// ローカルファイルヘッダ（30 バイト + 名前）。この直後にデータを置く
    public static func localHeader(_ entry: ZIPEntry, stamp: DOSDateTime) -> [UInt8] {
        let name = Array(entry.name.utf8)
        var bytes = littleEndian(UInt32(0x0403_4B50))
        bytes += littleEndian(versionNeeded) + littleEndian(utf8Flag) + littleEndian(UInt16(0))
        bytes += littleEndian(stamp.time) + littleEndian(stamp.date)
        bytes += littleEndian(entry.crc32) + littleEndian(entry.size) + littleEndian(entry.size)
        bytes += littleEndian(UInt16(name.count)) + littleEndian(UInt16(0))
        return bytes + name
    }

    /// 中央ディレクトリのヘッダ（46 バイト + 名前）
    public static func centralHeader(_ entry: ZIPEntry, stamp: DOSDateTime) -> [UInt8] {
        let name = Array(entry.name.utf8)
        var bytes = littleEndian(UInt32(0x0201_4B50))
        bytes += littleEndian(versionNeeded) + littleEndian(versionNeeded)
        bytes += littleEndian(utf8Flag) + littleEndian(UInt16(0))
        bytes += littleEndian(stamp.time) + littleEndian(stamp.date)
        bytes += littleEndian(entry.crc32) + littleEndian(entry.size) + littleEndian(entry.size)
        // 名前の長さ、拡張・コメントの長さ（0）、ディスク番号（0）、内部の属性（0）
        bytes += littleEndian(UInt16(name.count)) + [UInt8](repeating: 0, count: 8)
        // 外部の属性（0）、ローカルヘッダの位置
        bytes += littleEndian(UInt32(0)) + littleEndian(entry.offset)
        return bytes + name
    }

    /// 中央ディレクトリの終端（22 バイト）
    public static func endOfCentralDirectory(
        entryCount: Int, directorySize: UInt32, directoryOffset: UInt32,
    ) -> [UInt8] {
        let count = UInt16(truncatingIfNeeded: entryCount)
        var bytes = littleEndian(UInt32(0x0605_4B50)) + [UInt8](repeating: 0, count: 4)
        bytes += littleEndian(count) + littleEndian(count)
        bytes += littleEndian(directorySize) + littleEndian(directoryOffset)
        return bytes + littleEndian(UInt16(0))
    }

    /// 作る前に、上限に収まることを確かめる。sizes は各エントリの「名前の長さ・データの大きさ」
    public static func fits(entries: [(nameLength: Int, size: Int64)]) -> Bool {
        guard entries.count < maxEntries else { return false }
        let total = entries.reduce(Int64(22)) { sum, entry in
            // ローカルヘッダ 30 + 中央ディレクトリ 46 + 名前 2 回 + データ
            sum + 76 + Int64(entry.nameLength) * 2 + entry.size
        }
        return total < maxArchiveBytes && entries.allSatisfy { $0.size < maxArchiveBytes }
    }

    private static func littleEndian(_ value: some FixedWidthInteger) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
```

**ローカルファイルヘッダ**（30 バイト + 名前。この直後にデータを置く）:

| 位置 | 長さ | 項目 | 値 |
| --- | --- | --- | --- |
| 0 | 4 | 署名 | `50 4B 03 04` |
| 4 | 2 | 展開に必要な版 | 20 |
| 6 | 2 | 汎用フラグ | `0x0800`（bit 11。名前が UTF-8） |
| 8 | 2 | 圧縮の方式 | 0（無圧縮） |
| 10 | 2 | 時刻（MS-DOS 形式） | 会議の開始日時（UTC） |
| 12 | 2 | 日付（MS-DOS 形式） | 同上 |
| 14 | 4 | CRC-32 | データの CRC-32 |
| 18 | 4 | 圧縮後の大きさ | データの大きさ |
| 22 | 4 | 圧縮前の大きさ | データの大きさ（同じ値） |
| 26 | 2 | 名前の長さ | 名前のバイト数 |
| 28 | 2 | 拡張の長さ | 0 |
| 30 | — | 名前 | `manifest.json`・`mic/000000.wav` |

**中央ディレクトリのヘッダ**（46 バイト + 名前）:

| 位置 | 長さ | 項目 | 値 |
| --- | --- | --- | --- |
| 0 | 4 | 署名 | `50 4B 01 02` |
| 4 | 2 | 作成した版 | 20 |
| 6 | 2 | 展開に必要な版 | 20 |
| 8 | 2 | 汎用フラグ | `0x0800` |
| 10 | 2 | 圧縮の方式 | 0 |
| 12 | 4 | 時刻・日付 | ローカルファイルヘッダと同じ |
| 16 | 12 | CRC-32・圧縮後の大きさ・圧縮前の大きさ | ローカルファイルヘッダと同じ |
| 28 | 2 | 名前の長さ | 名前のバイト数 |
| 30 | 8 | 拡張の長さ・コメントの長さ・ディスク番号・内部の属性 | すべて 0 |
| 38 | 4 | 外部の属性 | 0 |
| 42 | 4 | ローカルファイルヘッダの位置 | アーカイブの先頭からのバイト数 |
| 46 | — | 名前 | ローカルファイルヘッダと同じ |

**中央ディレクトリの終端**（22 バイト）:

| 位置 | 長さ | 項目 | 値 |
| --- | --- | --- | --- |
| 0 | 4 | 署名 | `50 4B 05 06` |
| 4 | 4 | ディスク番号・中央ディレクトリのあるディスク | 0 |
| 8 | 2 | このディスクのエントリの数 | エントリの数 |
| 10 | 2 | エントリの総数 | 同じ値 |
| 12 | 4 | 中央ディレクトリの大きさ | バイト数 |
| 16 | 4 | 中央ディレクトリの位置 | アーカイブの先頭からのバイト数 |
| 20 | 2 | コメントの長さ | 0 |

| 項目 | 決まり |
| --- | --- |
| 並び | ①`mic/{連番}.wav` を連番の順に（各エントリのデータを書く 1 回の読み取りから、CRC-32 と書き出したバイト列の SHA-256 を計算する） → ②`manifest.json`（①で計算した SHA-256 を `exportedSHA256` に入れる。**最後のエントリ**） → ③中央ディレクトリ（同じ順） → ④終端（基本設計 §4.1・§4.3） |
| 名前 | ASCII の固定の規則だけ（`ArchiveEntryName`）。会議タイトルを使わない。`../`・絶対パス・空の名前を作る経路がない（BD-EXP-06） |
| 日時 | 全エントリを、会議の開始日時（UTC）に固定する。MS-DOS 形式は「時 × 2048 + 分 × 32 + 秒 ÷ 2」「（年 − 1980）× 512 + 月 × 32 + 日」。1980 年より前・2107 年より後は 1980-01-01 にする。**同じ入力から、同じバイト列になる** |
| 上限 | ZIP64 は実装しない。全体が 4 GiB 以上、またはエントリが 65,535 件以上になる場合は、作る前に `ZIPFormat.fits` で判定して拒否する（`archiveLimitExceeded`） |

### 4.2 目録（`manifest.json`。形式の版 1）

```swift
/// 目録（manifest.json。形式の版 1）。受け取った側が、欠落と意図しない破損の有無を確かめられるようにする（改変の検出は保証しない。§4.2）
public struct ExportManifest: Equatable, Sendable, Codable {
    public static let currentFormatVersion = 1

    /// Chunk の検証の結果
    public enum Verification: String, Sendable, CaseIterable, Codable, LogSymbolSource {
        case verified
        /// 保存時のハッシュと合わない（中身はそのまま入れている）
        case hashMismatch = "hash_mismatch"
        /// 保存時のハッシュの記録がなく、比べられない（記録がない・読めず含めると選んだもの〈開始位置が分かっているもの・
        /// 位置の分からない録音〉、緊急書き出しの未保存の Chunk）
        case unverified
    }

    public struct Chunk: Equatable, Sendable, Codable {
        /// アーカイブの中のエントリは mic/{sequenceNo の 6 桁}.wav（§4.1）。位置の分からない録音も同じ名前で、連番で WAV と対応する
        public var sequenceNo: ChunkSequence
        /// 会議全体での開始サンプル。null は「位置の分からない録音」（storage.md §9 の照合 d）で、欠落（omissions）とは別である
        public var startSample: Int64?
        public var sampleCount: Int
        /// 保存時の値（ハッシュの記録）。記録がない・読めない（含めると選んだ検証できない Chunk〈開始位置の有無によらない。§2〉、
        /// または緊急書き出しの未保存の Chunk。§7）なら null
        public var sha256: SHA256Digest?
        /// 書き出した WAV のバイト列の値。受け取った側は、展開した WAV をこの値で確かめる（転送・保管の途中の意図しない破損を
        /// 見つける。改変の検出は保証しない。§4.2）。
        /// 手順 8 の 2 回目の読み（ZIP に書いたのと同じ読み取り）で計算する。1 回目の値と違えば changedDuringExport を
        /// true にする（§3.1）。changedDuringExport が false なら、verified では sha256 と同じ値、hashMismatch では異なる。
        /// unverified なら sha256 は null。changedDuringExport が true なら、verified では sha256 と異なる。hashMismatch では
        /// 異なることが多いが、検証の後に保存時のバイト列へ戻っていれば sha256 と同じ値になりうる（verification は hashMismatch のまま）
        public var exportedSHA256: SHA256Digest
        /// 手順 5（1 回目）の検証の結果。手順 8 で中身が変わっても書き換えない
        public var verification: Verification
        /// 手順 5 の検証の後・手順 8 の書き込みまでに中身が変わった（2 回目に読んだバイト列をそのまま入れている。§3.1）。
        /// verification とは別の欄で、1 回目の結果を消さない
        public var changedDuringExport: Bool

        private enum CodingKeys: String, CodingKey {
            case sequenceNo, startSample, sampleCount, sha256, exportedSHA256, verification, changedDuringExport
        }

        /// 合成された Codable は nil の欄を省く（encodeIfPresent）。startSample・sha256 は欄を必ず書き、nil は明示の null にする
        /// （受け取った側が「欄がない」と「位置の分からない録音・読めない記録」を取り違えない）
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sequenceNo, forKey: .sequenceNo)
            if let startSample {
                try container.encode(startSample, forKey: .startSample)
            } else {
                try container.encodeNil(forKey: .startSample)
            }
            try container.encode(sampleCount, forKey: .sampleCount)
            if let sha256 {
                try container.encode(sha256, forKey: .sha256)
            } else {
                try container.encodeNil(forKey: .sha256)
            }
            try container.encode(exportedSHA256, forKey: .exportedSHA256)
            try container.encode(verification, forKey: .verification)
            try container.encode(changedDuringExport, forKey: .changedDuringExport)
        }
    }

    /// 含めていない理由
    public enum OmissionReason: String, Sendable, CaseIterable, Codable, LogSymbolSource {
        case missingSequence = "missing_sequence"
        case missingFile = "missing_file"
        case invalidHeader = "invalid_header"
        case quarantined
        /// 保存できず、確定した録音に入らない（端末から失われたことは示さない。隔離したファイルに残っていることがある。storage.md §6.2）
        case lostUnsaved = "lost_unsaved"
        /// まだ保存できておらず、メモリ上にだけある（緊急書き出しで出す）
        case unsavedInMemory = "unsaved_in_memory"
        /// ハッシュの記録がない・読めない WAV を、利用者の選択で含めなかった（§2 の開始位置が分かっているものの例外と、例外の②）
        case unverified
    }

    /// 含めていない区間（欠落・未保存）。欠ける連番が続き各連番の位置と長さが決まらない場合は、続いた連番の全体を
    /// 1 項目にする（基本設計 §2 の③。例: 連番 5〜7 の隔離・欠番・隔離）。startSample・sampleCount は全体の値で、
    /// 分からなければ null。reasons は firstSequenceNo から lastSequenceNo までの連番ごとの理由（連番の順）で、
    /// 件数は常に lastSequenceNo − firstSequenceNo + 1 である（初期化と復号の両方で確かめる）
    public struct Omission: Equatable, Sendable, Codable {
        public let firstSequenceNo: ChunkSequence
        public let lastSequenceNo: ChunkSequence
        public let startSample: Int64?
        public let sampleCount: Int64?
        public let reasons: [OmissionReason]

        private enum CodingKeys: String, CodingKey {
            case firstSequenceNo, lastSequenceNo, startSample, sampleCount, reasons
        }

        /// 連番の範囲が逆、または理由の件数が範囲の連番の数と違えば nil
        public init?(
            firstSequenceNo: ChunkSequence, lastSequenceNo: ChunkSequence, startSample: Int64?, sampleCount: Int64?,
            reasons: [OmissionReason],
        ) {
            guard Self.isConsistent(first: firstSequenceNo, last: lastSequenceNo, reasonCount: reasons.count) else {
                return nil
            }
            self.firstSequenceNo = firstSequenceNo
            self.lastSequenceNo = lastSequenceNo
            self.startSample = startSample
            self.sampleCount = sampleCount
            self.reasons = reasons
        }

        /// 合成の復号は件数を確かめないので、復号でも同じ条件を確かめ、合わない目録を拒否する
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let first = try container.decode(ChunkSequence.self, forKey: .firstSequenceNo)
            let last = try container.decode(ChunkSequence.self, forKey: .lastSequenceNo)
            let reasons = try container.decode([OmissionReason].self, forKey: .reasons)
            guard Self.isConsistent(first: first, last: last, reasonCount: reasons.count) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .reasons, in: container, debugDescription: "理由の件数が連番の範囲と合わない",
                )
            }
            firstSequenceNo = first
            lastSequenceNo = last
            // 欄は必ずある（encode が明示の null を書く）。欄がなければ keyNotFound で拒否し、null だけを nil にする
            // （decodeIfPresent は欄がないときも nil を返し、「欄がない」と「分からない」を取り違える）
            startSample = try container.decode(Int64?.self, forKey: .startSample)
            sampleCount = try container.decode(Int64?.self, forKey: .sampleCount)
            self.reasons = reasons
        }

        private static func isConsistent(first: ChunkSequence, last: ChunkSequence, reasonCount: Int) -> Bool {
            last.value >= first.value && reasonCount == last.value - first.value + 1
        }

        /// Chunk と同じく、startSample・sampleCount は欄を必ず書き、nil は明示の null にする
        /// （受け取った側が「欄がない」と「長さ・位置が分からない」を取り違えない）
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(firstSequenceNo, forKey: .firstSequenceNo)
            try container.encode(lastSequenceNo, forKey: .lastSequenceNo)
            if let startSample {
                try container.encode(startSample, forKey: .startSample)
            } else {
                try container.encodeNil(forKey: .startSample)
            }
            if let sampleCount {
                try container.encode(sampleCount, forKey: .sampleCount)
            } else {
                try container.encodeNil(forKey: .sampleCount)
            }
            try container.encode(reasons, forKey: .reasons)
        }
    }

    /// 長さの分からない欠落のうち、失われた Chunk の連番を持たないもの（割り込みの排出の途中で失われた可能性のある音声。
    /// storage.md §3.1 の UnknownLengthLossRecord）。記録の followingSequence は直後に残る Chunk なので、omissions に入れない。
    /// position は記録の position（欠落を置いた位置。救済・登録した後の音声の末尾で、起動時の復旧のⓑで記録を残した場合は待つ
    /// 再構築の空白区間の位置より前に始まる音声の末尾（空白区間の位置で頭打ち）。例外確定した会議では lossRecord の
    /// interruption_drain の項目の LossEntry.position。storage.md §3.1・§9）。長さの欄を持たない（記録されておらず、推定しない）
    public struct UnknownLengthLoss: Equatable, Sendable, Codable {
        public enum Reason: String, Sendable, CaseIterable, Codable, LogSymbolSource {
            case interruptionDrain = "interruption_drain"
        }

        public var position: Int64
        public var reason: Reason

        public init(position: Int64, reason: Reason) {
            self.position = position
            self.reason = reason
        }
    }

    /// 解消していない割り込み（§3.4 の ExportSnapshot.unresolvedInterruptions）。空白区間（gaps）とは別の一覧で、長さの欄を
    /// 持たない（記録されておらず、推定しない）。position は排出の完了の位置（drainedAtSample）で、印のない記録は null（位置が未確定）
    public struct UnresolvedInterruption: Equatable, Sendable, Codable {
        public var position: Int64?
        public var eventAt: Timestamp
        public var reason: GapReason

        private enum CodingKeys: String, CodingKey {
            case position, eventAt, reason
        }

        /// init(from:) を書くと合成の初期化子がなくなる（合成されても internal）ので、スナップショットの記録から作る入口を公開する
        public init(position: Int64?, eventAt: Timestamp, reason: GapReason) {
            self.position = position
            self.eventAt = eventAt
            self.reason = reason
        }

        /// Omission と同じく、欄がなければ keyNotFound で拒否し、null だけを nil にする（「欄がない」と「位置が未確定」を取り違えない）
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            position = try container.decode(Int64?.self, forKey: .position)
            eventAt = try container.decode(Timestamp.self, forKey: .eventAt)
            reason = try container.decode(GapReason.self, forKey: .reason)
        }

        /// position は欄を必ず書き、nil は明示の null にする（Chunk と同じ理由）
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let position {
                try container.encode(position, forKey: .position)
            } else {
                try container.encodeNil(forKey: .position)
            }
            try container.encode(eventAt, forKey: .eventAt)
            try container.encode(reason, forKey: .reason)
        }
    }

    /// 位置を確かめられない未保存の記録（§2 の「開始位置が不明な Chunk」の positionUnverified と、§2 の「終わりが確かめられていない
    /// 未保存の記録」。storage.md §9・§6.2）。未保存の
    /// 記録の元の範囲（分かっている値）だけを持つ。この範囲の音声を同じ連番の位置の分からない録音（chunks・omissions の同じ
    /// 連番の項目）が含むかは確かめられないので、omissions にも WAV のサンプル数にも足さない（同じ音声を二重に数えない）。
    /// 書き出しに入っていないサンプルの数と位置は決めない（同じ連番の WAV が chunks に入っていなければ、その連番の録音の全体が入っていない）
    public struct UnverifiedUnsaved: Equatable, Sendable, Codable {
        public var sequenceNo: ChunkSequence
        public var startSample: Int64
        /// どの項目でも、元の Chunk の長さの下限でありうる。食い違う 2 つの記録の両方を含む範囲で、元の Chunk より長いこともある
        /// （どの項目がそうかは示さない。§2 の「受け取った側の数え方」）
        public var sampleCount: Int64
        /// この書き出しに同じ連番の WAV が入っていない（chunks に項目がない。ファイルがない・ヘッダが不正・利用者が含めなかった）か、
        /// 入っていて元の範囲のサンプル数が WAV のサンプル数より多い（この範囲のどこかの音声が、この書き出しに必ず入っていない）。
        /// ただし元の範囲が、食い違う DB と meeting.json の記録の両方を含む範囲なら（storage.md §9 の手順 1 の印）、サンプル数の比較では
        /// 決まらないので、WAV が入っていれば false にする。
        /// 端末から失われたことは示さない（ファイルや隔離したファイルに残っていることがある）。§3.1 の手順 5・6 の結果で決まるので、
        /// lossRecord の項目だけでは決めない。
        /// false はすべて入っていることを示さない（WAV が未保存の音声かを確かめられない）
        public var lossCertain: Bool

        public init(sequenceNo: ChunkSequence, startSample: Int64, sampleCount: Int64, lossCertain: Bool) {
            self.sequenceNo = sequenceNo
            self.startSample = startSample
            self.sampleCount = sampleCount
            self.lossCertain = lossCertain
        }
    }

    public var formatVersion: Int
    /// アプリの版（例: "1.0 (12)"）
    public var appVersion: String
    public var meetingId: MeetingID
    public var title: String
    public var startedAt: Timestamp
    /// 既知の分の総サンプル数
    public var totalSamples: Int64
    /// 長さの分からない欠落か位置の分からない録音があり、totalSamples が既知の分だけである（真にする条件は §4.2 の表）
    public var totalSamplesIsPartial: Bool
    public var finalizationMode: FinalizationMode?
    /// 停止の記録（停止理由と検出時刻。meeting.json の stop と同じ値）。停止を記録する前（録音中）なら nil
    public var stop: MeetingDocument.StopRecord?
    public var chunks: [Chunk]
    public var omissions: [Omission]
    public var unknownLengthLosses: [UnknownLengthLoss]
    public var gaps: [MeetingDocument.GapRecord]
    public var unresolvedInterruptions: [UnresolvedInterruption]
    public var unverifiedUnsaved: [UnverifiedUnsaved]
    public var routes: [MeetingDocument.RouteRecord]

    private enum CodingKeys: String, CodingKey {
        case formatVersion, appVersion, meetingId, title, startedAt, totalSamples, totalSamplesIsPartial
        case finalizationMode, stop, chunks, omissions, unknownLengthLosses, gaps, unresolvedInterruptions, unverifiedUnsaved
        case routes
    }

    /// finalizationMode は欄を必ず書き、nil（確定待ち）は明示の null にする（Chunk と同じ理由）
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(meetingId, forKey: .meetingId)
        try container.encode(title, forKey: .title)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(totalSamples, forKey: .totalSamples)
        try container.encode(totalSamplesIsPartial, forKey: .totalSamplesIsPartial)
        if let finalizationMode {
            try container.encode(finalizationMode, forKey: .finalizationMode)
        } else {
            try container.encodeNil(forKey: .finalizationMode)
        }
        if let stop {
            try container.encode(stop, forKey: .stop)
        } else {
            try container.encodeNil(forKey: .stop)
        }
        try container.encode(chunks, forKey: .chunks)
        try container.encode(omissions, forKey: .omissions)
        try container.encode(unknownLengthLosses, forKey: .unknownLengthLosses)
        try container.encode(gaps, forKey: .gaps)
        try container.encode(unresolvedInterruptions, forKey: .unresolvedInterruptions)
        try container.encode(unverifiedUnsaved, forKey: .unverifiedUnsaved)
        try container.encode(routes, forKey: .routes)
    }
}
```

| 項目 | 内容 |
| --- | --- |
| `formatVersion`・`appVersion` | 目録の形式の版（1）、アプリの版（`CFBundleShortVersionString` とビルド番号） |
| `meetingId`・`title`・`startedAt` | 会議 ID、タイトル、開始日時（UTC の経過ミリ秒） |
| `totalSamples`・`totalSamplesIsPartial` | 既知の分の総サンプル数と、それが既知の分だけか。`totalSamplesIsPartial` は、次のどれか 1 つにでも当たれば `true`、どれにも当たらなければ `false` にする（2027-01-02）: ①`chunks` に開始サンプルが `null` の項目がある（位置の分からない録音）。②`omissions` に、開始サンプルかサンプル数が `null` の項目がある（末尾の隔離など長さの分からない欠落と、位置の分からない録音の欠損・除外。**例外確定の後に WAV が失われ、DB を作り直して保存済みの Chunk の行がなくなった連番の `missing_file`（§2）を含む**）。③`unknownLengthLosses` が空でない。④終わりが確かめられていない未保存の記録の連番より後に、開始位置の分かる保存済みの Chunk がない（§2 の同名の例外）。①と、②のうち位置の分からない録音の項目は、連結した録音の `hasUnknownLengthLoss` には数えない（そちらは `unknownChunkPosition` で止める。§2） |
| `finalizationMode` | 確定方式（`barrier`・`acknowledged_loss`）。確定待ちなら `null` |
| `stop` | 停止の記録: 停止理由（`StopReason` の rawValue: `manual`・`interruption_unresumed`・`no_input`・`disk_full`・`write_failed`・`terminated`。[architecture.md](architecture.md) §5）と検出時刻（UTC の経過ミリ秒）。書き出しの開始時のスナップショットの会議のメタデータ（§3.4 の `ExportSnapshot.metadata` の停止の記録。保存の actor のメモリ上の状態で、`meeting.json` の `stop` と同じ値）から写す。停止を記録していなければ `null`。実機試験（TST-DEV-05・06、DV-INT-12）は停止理由をこの欄から読む（[device-test-design.md](../04-test-records/device-test-design.md) §4） |
| `chunks` | 入れた Chunk ごとに、連番・開始サンプル・サンプル数・保存時の SHA-256・検証の結果（手順 5 の結果。`verified`・`hash_mismatch`・`unverified`）・途中で変わったかの印（`changedDuringExport`。常に書く）。WAV は連番で対応する（`mic/{連番}.wav`）。**位置の分からない録音**（§2 の例外）は開始サンプルが `null` で、保存時のハッシュの記録を読めなければ SHA-256 も `null`・検証の結果は `unverified` になる。開始サンプルが分かっている Chunk は、常に数値である（ハッシュの記録がない・読めず、含めると選んだものは `sha256` `null`・`unverified`）。検証の後に中身が変わった Chunk（§3.1）は `changedDuringExport` が `true` で、検証の結果は手順 5 のまま（`unverified` などを書き換えない）、`exportedSHA256` は ZIP に入れたバイト列の値である。位置の分からない録音のサンプル数は `totalSamples` に数えず、`totalSamplesIsPartial` を `true` にする |
| `omissions` | 入れていない区間ごとに、連番の範囲（`firstSequenceNo`・`lastSequenceNo`。1 つなら同じ値）・全体の開始サンプル・全体のサンプル数（分からなければ `null`）・連番ごとの理由（`reasons`。連番の順で、件数は範囲の連番の数。欠番・ファイル欠損・不正なヘッダ・隔離・失われた未保存・メモリ上の未保存・検証できないので含めなかった）。欠ける連番が続き、各連番の位置と長さが決まらない場合は、全体を 1 項目にする（基本設計 §2 の③。例: 連番 5〜7 が隔離・欠番・隔離なら、`firstSequenceNo` 5・`lastSequenceNo` 7・`reasons` `["quarantined", "missing_sequence", "quarantined"]`）。長さの分からない欠落 `interruption_drain` は入れない（失われた Chunk の連番がないため。`unknownLengthLosses`）。開始位置が不明な WAV と同じ連番の未保存の記録も、WAV のファイルの有無によらず入れない（`unverifiedUnsaved`。その連番の項目は WAV の理由 1 つだけ）。終わりが確かめられていない未保存の記録（§2）のうち、行の範囲が元の範囲をすべて覆うものも入れない（同じく `unverifiedUnsaved`。直後の連番の開始との間が空く場合の、その区間だけは `lost_unsaved` で入れる。例外確定した会議では `LossEntry.confirmedGap` から入れ、直後の連番の行が後でなくなっても残す。§2）。印のある記録の元の範囲の終わりより後から同じ連番の行が始まる場合は、元の範囲と、その間の確かめられない区間を、`lost_unsaved` の 2 つの項目に分けて入れる（後の項目は、欠落を示さない。§2 の「受け取った側の数え方」）。印のある記録の連番の直後に欠番・隔離が続く場合は、間の区間を欠ける連番だけの項目で入れる。その開始は Chunk の境界と確かめられた値ではなく、区間は直前の連番の末尾を含みうる（§2 の「受け取った側の読み方」。2027-01-02）。`lost_unsaved` は、確定した録音に入らないことだけを示し、端末から失われたことは示さない（[storage.md](storage.md) §6.2）。開始位置が分かり WAV のファイルがない行と同じ連番の未保存の記録は、行の範囲を `missing_file`、元の範囲のうち行の範囲の外だけを `lost_unsaved` で入れる（同じサンプルを 2 つの項目に入れない。外がなければ `missing_file` だけ。[storage.md](storage.md) §6.2）。開始位置の分かる行が元の範囲の外にはみ出す連番（`inconsistent`）も同じ分け方で、行の範囲を `invalid_header`、元の範囲のうち行の範囲の外だけを `lost_unsaved` で入れる（§2 の同名の例外。2027-01-02） |
| `unknownLengthLosses` | 失われた Chunk の連番を持たない長さの分からない欠落（`interruption_drain`。基本設計 §2）。欠落を置いた位置（記録の `position`。救済・登録した後の音声の末尾で、再構築の空白区間に関連付けた場合はその空白区間の位置とは限らない。起動時の復旧のⓑで記録を残した場合は、待つ再構築の空白区間の位置より前に始まる音声の末尾（空白区間の位置で頭打ち。その音声が空白区間の位置より後まで続いていれば空白区間の位置、位置までに終わっていれば音声の末尾のまま。なければ 0）で、再開の後の音声の後ろではない（[storage.md](storage.md) §9 の照合 g）。例外確定した会議では、記録を移した `lossRecord` の `interruption_drain` の項目の `position`（[storage.md](storage.md) §3.1 の `LossEntry.position`）から写す）と理由だけ。長さと連番の欄はない（記録の `followingSequence` は直後に残る Chunk で、その Chunk は `chunks` に載る）。1 件でもあれば `totalSamplesIsPartial` を `true` にする。なければ空の配列。2026-12-12 に足した欄で、目録の実装はまだないので、形式の版は上げずに版 1 の定義を変えた |
| `gaps` | 空白区間（位置・長さ・理由・開始日時。閉じた時刻が届いた時刻による上限かの印 `endIsArrivalBound`。真なら長さは上限で、直後の音声と時間軸の上で重なりうる。[recording.md](recording.md) §4.1）。再構築の空白区間に割り込みを関連付けていれば、その割り込みの識別子・理由・事象時刻（`interruptionId`・`interruptionReason`・`interruptionEventAt`。空白区間の理由と開始は再構築のもの）。関連付けの途中の記録も、スナップショットで同じ形にして入れる（§3.4） |
| `unresolvedInterruptions` | 解消していない割り込みの記録（基本設計 §2。確定待ちの会議で、空白区間に置き換えないまま残した記録）。位置（排出の完了の位置。印のない記録は `null`）・事象時刻・理由。長さの欄はない（記録されておらず、推定しない）。`gaps` に入れない（長さを補った空白区間を作らない）。この位置より後の音声の会議時刻は、目録からは決まらない。対応する空白区間がスナップショットの `gaps` にある記録は、その空白区間で表すので入れない（待つ再構築の空白区間が開いたままの記録（[recording.md](recording.md) §5.4 のⓑで残したもの）は入れる。その空白区間は `gaps` に長さ `null` のまま入る）。なければ空の配列。2026-12-12 に足した欄で、目録の実装はまだないので、形式の版は上げずに版 1 の定義を変えた |
| `unverifiedUnsaved` | 位置を確かめられない未保存の記録（§2 の「開始位置が不明な Chunk」。同じ連番に開始位置が不明な WAV と未保存の記録がある連番）と、終わりが確かめられていない未保存の記録のうち、行の範囲が元の範囲をすべて覆うもの（§2 の同名の項。2026-12-28）。連番と、未保存の記録の元の範囲（開始サンプル・サンプル数。分かっている値で、`null` にしない）と、この範囲の音声の少なくとも一部がこの書き出しに入っていないことが確かか（`lossCertain`。同じ連番の WAV がこの書き出しの `chunks` に入っていなければ理由によらず真、入っていれば元の範囲のサンプル数が WAV のサンプル数より多いときだけ真。元の範囲が食い違う記録の両方を含む範囲なら、入っていれば WAV が短くても偽。数は書かない。端末のファイルや隔離したファイルに残っていることはあるので、録音が失われたことは示さない）。確定待ちの会議ではスナップショットの未保存の記録から、例外確定した会議では `lossRecord` の項目（`range` も持つ `invalid_header` は除く。§2 の `inconsistent` の例外）の `unsavedRange`（[storage.md](storage.md) §6.2）から連番ごとに 1 件だけ作り（サンプル数の比較は同じ連番の `lost_unsaved` の項目の有無（開始位置の分かる行の範囲が元の範囲をすべて覆う連番の項目だけは数えない。`unsavedRange` を持つ項目が `lost_unsaved` だけであることで見分け、終わりが確かめられていない印の有無では除かない。§2）と印 `unsavedRangeConflicted` で、WAV が入ったかはどちらの会議でも §3.1 の手順 5・6 の結果で決める。`lossRecord` に `unsavedRange` があるのに保存済みの Chunk の行がない連番は、ファイルがないものとする）、WAV のファイルの状態と手順 6 の選択が同じなら、確定の前後で同じ項目になる。`unsavedRange` を持つ項目がある連番の `lost_unsaved` の項目は、`range` を持つものも `omissions` に写さない。サンプル数の大小によらず入れる。この範囲は `omissions` にも、同じ連番の WAV のサンプル数にも足さず、書き出しに入っていないサンプルの数と位置を表さない（`omissions` に同じ連番の項目があれば、その連番の録音の全体が入っていない。ただし理由 `lost_unsaved` の項目は、その項目の区間だけが入っていない。範囲は元の Chunk より広いことがあるので、範囲の全体を欠落の長さとして数えない）。サンプル数は、どの項目でも元の Chunk の長さの下限でありうるし、食い違う記録の両方を含む範囲で元の Chunk より長いこともある（どの項目がそうかは示さない。§2 の「受け取った側の数え方」）。なければ空の配列。2026-12-22 に足した欄で、形式の版は上げずに版 1 の定義を変えた |
| `routes` | 入力経路の履歴（種別・sample rate・チャンネル数・理由）。機器の名前は、アプリが記録していないので入らない |

- 欄の順序を固定して符号化する（`PersistedJSON.encode`）。同じ内容から、同じバイト列になる。
- `chunks` の `startSample`・`sha256`、`omissions` の `startSample`・`sampleCount`、`unresolvedInterruptions` の `position`、目録の `finalizationMode`・`stop` は、値がなくても欄を省かず、`null` を書く。合成された `Codable` は `nil` の欄を省くので、`ExportManifest`・`ExportManifest.Chunk`・`ExportManifest.Omission`・`ExportManifest.UnresolvedInterruption` は `encode(to:)` を自分で書き、これらの欄を `encodeNil(forKey:)` で書く（`PersistedJSON.encode` の実装によらない。§10.1 の 13・22 で、目録の JSON にこれらの欄が `null` として現れることを確かめる）。
- 緊急書き出し（§7）の目録では、未保存の Chunk は保存時のハッシュの記録を持たないので、`sha256` は `null`、`exportedSHA256` は書き出した WAV のバイト列の値、`verification` は `unverified` にする。
- 受け取った側は、`chunks` の `exportedSHA256`（書き出した WAV の値）と、展開した WAV のハッシュを比べて、転送・保管の途中の意図しない破損（ビット化け・途中で切れたファイルなど）の有無を確かめられる。**改変の検出は保証しない:** 目録は同じ ZIP の中にあり、ZIP を書き換えられる者は WAV と目録の `exportedSHA256`（と `sha256`）を一緒に書き換えられるので、一致しても改変されていないことの証明にはならない。改変の検出に使えるのは、照合に使うハッシュを ZIP とは別の信頼できる経路で受け取った場合に限り、MVP はその経路を提供しない（基本設計 §4.1。想定する脅威の範囲は SEC-INT-01 と同じ）。`sha256` は保存時の録音のハッシュ（ハッシュの記録）で、書き出した WAV と比べる値ではない。`verification` が `hash_mismatch` の Chunk では、`sha256` と書き出した WAV の値はふつう異なる（保存時と内容が違うことを示す。ただし `changedDuringExport` が `true` で、検証の後に保存時のバイト列へ戻った場合は、同じ値になりうる。そのときも `verification` は手順 5 の `hash_mismatch` のまま）。`unverified` の Chunk では `sha256` が `null` である。
- 目録には会議のメタデータ（D3）が入る。書き出しは利用者の意思なので含める（基本設計 §10）。文字起こしの本文（D2）は入れない。

### 4.3 書き込み

```swift
/// 無圧縮の ZIP を、一時ファイルへ順に書く（BD-EXP-02）。メモリに載せるのは 1 エントリ分だけである
public struct ArchiveWriter {
    private let files: any FileSystem
    private let destination: URL
    private let stamp: ZIPFormat.DOSDateTime
    private var entries: [ZIPEntry] = []
    private var offset: UInt32 = 0

    /// destination は tmp/export/{meetingId}/{exportId}/ の下。日時は、全エントリで会議の開始日時に固定する
    public init(destination: URL, startedAt: Date, files: any FileSystem) throws(StorageFailure) {
        self.files = files
        self.destination = destination
        stamp = ZIPFormat.DOSDateTime(startedAt)
        try files.create(destination, contents: [], stage: .createFile)
    }

    /// エントリを 1 つ足す（ローカルヘッダ → データ）。CRC-32 は zlib で計算する
    public mutating func add(name: String, data: [UInt8]) throws(StorageFailure) {
        let entry = ZIPEntry(name: name, crc32: Self.checksum(data), size: UInt32(data.count), offset: offset)
        let header = ZIPFormat.localHeader(entry, stamp: stamp)
        try files.append(header + data, to: destination)
        offset += UInt32(header.count + data.count)
        entries.append(entry)
    }

    /// 中央ディレクトリと終端を書いて、同期する
    public mutating func finish() throws(StorageFailure) {
        let directory = entries.flatMap { ZIPFormat.centralHeader($0, stamp: stamp) }
        let end = ZIPFormat.endOfCentralDirectory(
            entryCount: entries.count, directorySize: UInt32(directory.count), directoryOffset: offset,
        )
        try files.append(directory + end, to: destination)
        try files.synchronize(destination, durable: false)
    }

    public static func checksum(_ data: [UInt8]) -> UInt32 {
        let value = data.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
        return UInt32(truncatingIfNeeded: value)
    }
}
```

- メモリに載せるのは、1 エントリ分（1 つの Chunk は最大 960,044 バイト）だけである。全体をメモリに載せない（BD-EXP-02）。
- CRC-32 は、OS 同梱の zlib（1.2.12）の `crc32` で計算する。エントリのデータを読んだ時点で値が分かるので、ヘッダを後から書き直さない。
- 目録は、全 Chunk の検証の結果（§3.1 の手順 5）と、ZIP に書いた WAV のバイト列の SHA-256 が要る。ZIP の書き込みでは、**WAV のエントリを連番の順にすべて書いてから、目録を最後のエントリとして書く**（基本設計 §4.1・§4.3）。WAV の中身はこのときにもう一度読み、その 1 回の読み取りから CRC-32 と書き出したバイト列の SHA-256（`exportedSHA256`）を計算する。目録のために WAV を読み直さない。
- 書き込み先は `tmp/export/{meetingId}/{exportId}/{外側のファイル名}` である。作成は `FileSystem.create`（保護クラス「最初のロック解除まで」。[storage.md](storage.md) §4.1）で行う。

---

## 5. ファイル名

満たす要件: SEC-INP-02

```swift
/// 外側のファイル名（SEC-INP-02）。会議タイトルを使うのは、ここだけである
public enum ExportFileName {
    public static let maxTitleBytes = 80
    public static let fallbackTitle = "会議"
    private static let forbidden: Set<Unicode.Scalar> = ["/", "\\", ":", "?", "*", "\"", "<", ">", "|"]
    private static let reserved: Set<String> = ["CON", "PRN", "AUX", "NUL"]

    /// "{タイトル}_{開始日時 yyyyMMdd-HHmm}.{拡張子}"
    public static func make(title: String, startedAt: Date, timeZone: TimeZone, fileExtension: String) -> String {
        "\(sanitizedTitle(title))_\(stamp(startedAt, timeZone)).\(fileExtension)"
    }

    /// タイトルを、1 つのファイル名の部品として安全な形にする
    public static func sanitizedTitle(_ title: String) -> String {
        // 1. 正規化（NFC）。2. パス区切り・制御文字・改行・Windows で使えない記号を、スカラー値の単位で取り除く
        //    （文字の単位で比べると、結合文字と 1 つの文字になった「/」などを見落とす）。改行は制御文字（LF・CR・NEL など）と、
        //    行・段落の区切り（U+2028・U+2029）で除く
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: title.precomposedStringWithCanonicalMapping.unicodeScalars.filter { scalar in
            let category = scalar.properties.generalCategory
            return !forbidden.contains(scalar) && category != .control
                && category != .lineSeparator && category != .paragraphSeparator
        })
        let kept = String(scalars)
        // 3. 前後の空白とドットを取り除く（先頭のドットも含む）
        var name = kept.trimmingCharacters(in: CharacterSet(charactersIn: " .\u{3000}"))
        // 4. OS が予約する名前（CON・NUL・COM1 など。拡張子つきも含む）を避ける
        if isReserved(name) {
            name = "_" + name
        }
        // 5. UTF-8 で 80 バイトまで。文字の途中で切らない
        var limited = ""
        for character in name {
            guard limited.utf8.count + String(character).utf8.count <= maxTitleBytes else { break }
            limited.append(character)
        }
        let trimmed = limited.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        // 6. 空になったら既定名
        return trimmed.isEmpty ? fallbackTitle : trimmed
    }

    private static func isReserved(_ name: String) -> Bool {
        let stem = name.split(separator: ".", omittingEmptySubsequences: false).first.map { $0.uppercased() } ?? ""
        if reserved.contains(stem) {
            return true
        }
        let numbered = stem.hasPrefix("COM") || stem.hasPrefix("LPT")
        return numbered && stem.count == 4 && stem.last.map { ("1" ... "9").contains($0) } == true
    }

    private static func stamp(_ instant: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        let padded = { (value: Int?, width: Int) -> String in
            let digits = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        let day = padded(parts.year, 4) + padded(parts.month, 2) + padded(parts.day, 2)
        return day + "-" + padded(parts.hour, 2) + padded(parts.minute, 2)
    }
}
```

外側のファイル名は `{タイトル}_{開始日時 yyyyMMdd-HHmm}.{拡張子}` で、タイトルを基本設計 §5 の 6 つの処理で無害化する。

| 順 | 処理 | 例（入力 → 結果） |
| --- | --- | --- |
| 1 | 正規化（NFC） | — |
| 2 | パス区切り（`/`・`\`・`:`）、制御文字、改行、Windows で使えない記号（`?`・`*`・`"`・`<`・`>`・縦棒）を取り除く | `../../etc/passwd` → `etcpasswd` |
| 3 | 前後の空白とドットを取り除く（先頭のドットも） | `  .hidden. ` → `hidden` |
| 4 | OS が予約する名前（`CON`・`PRN`・`AUX`・`NUL`・`COM1`〜`COM9`・`LPT1`〜`LPT9`。拡張子つき・大文字小文字の違いも含む）は、先頭に `_` を付ける | `nul.txt` → `_nul.txt` |
| 5 | UTF-8 で 80 バイトまでに切る。文字の途中で切らない | 「あ」× 100 → 「あ」× 26（78 バイト） |
| 6 | 空になったら既定名（`会議`） | `...` → `会議` |

- 結果は、必ず 1 つのファイル名になる（区切りを含まない）。`../` を含むタイトルでも、ディレクトリをまたがない（TST-SEC-06）。
- 日時は、端末の時間帯で `yyyyMMdd-HHmm` にする（数字とハイフンだけ）。時間帯は引数で渡す（試験で固定できる）。
- 拡張子は `ExportKind.fileExtension(chunkCount:)`（`zip`・`wav`・`txt`・`md`）で、利用者の入力から作らない。`ExportFileName.make` の `fileExtension` には、この関数が返した値を渡す。
- 緊急書き出しの拡張子は、書き出す未保存の Chunk の数（§7 の手順 1 で受け取った写しの件数）を `chunkCount` に渡して決める。1 件なら `wav`、複数なら `zip` で、§7 の手順 3 で作る中身（1 件なら WAV、複数なら ZIP）と一致させる（`NSItemProvider` のデータの種類も同じ件数で選ぶ）。
- 緊急書き出しの名前は、タイトルの後ろに `_未保存` を付ける（例: 複数なら `定例_未保存_20261116-1430.zip`、1 件なら `定例_未保存_20261116-1430.wav`）。

---

## 6. 一時ファイルの寿命

満たす要件: SEC-DAT-06、SEC-DAT-05 ／ 決定: BD-EXP-03

| 時点 | 動作 | 行う処理 |
| --- | --- | --- |
| 作成 | `tmp/export/{meetingId}/{exportId}/` を作る（バックアップ除外・保護クラス「最初のロック解除まで」） | `StorageRoot.createExportDirectory`（[storage.md](storage.md) §2.2） |
| 共有の完了・取り消し | `{exportId}/` を丸ごと消す。`{meetingId}/` が空になったら、それも消す | `ExportService.finish(exportId:)` |
| 書き出しの失敗・中止 | 同上（失敗を返す前に消す） | `ExportService` |
| 次の起動 | `tmp/export/` の下をすべて消す | 起動時の復旧の手順 8（[storage.md](storage.md) §9） |
| 会議の削除 | その会議の新しい書き出しを拒否し、書き出し中なら中止の完了を待ってから、`tmp/export/{meetingId}/` を丸ごと消す | [storage.md](storage.md) §10 の手順 0〜2 |

- 一時ファイルは、保存ルートの下にだけ作る。OS の一時ディレクトリ（`NSTemporaryDirectory`）を使わない（静的解析の `no_direct_directory_access`）。
- 共有シートに渡すのは、この一時ファイルの URL である。共有先が複製を作った後は、アプリからは消せない（警告で伝える。§3.3）。
- `finish` は、同じ書き出し ID で 2 回呼ばれても、2 回目は何もしない（消すものがない）。
- 片付けの結果は、ログ `export_cleaned`（消した数）に出す。

---

## 7. 緊急書き出し

満たす要件: FR-EXP-04、FR-SAV-05 ／ 決定: BD-EXP-01

```swift
/// メモリ上の PCM から WAV のバイト列を作る（緊急書き出し。FR-EXP-04）
public enum WAVImage {
    /// PCM のバイト列（リトルエンディアン）
    public static func bytes(of samples: [Int16]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(samples.count * 2)
        for sample in samples {
            let value = UInt16(bitPattern: sample)
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8(value >> 8))
        }
        return bytes
    }

    /// 44 バイトのヘッダ + PCM
    public static func file(of samples: [Int16]) -> [UInt8] {
        WAVHeader.encode(sampleCount: samples.count) + bytes(of: samples)
    }
}
```

| 順 | 処理 |
| --- | --- |
| 1 | `RecordingService` から、メモリに保持している未保存の Chunk（連番・開始サンプル・PCM）の写しを受け取る（[storage.md](storage.md) §7）。**保持は解放しない** |
| 2 | Chunk ごとに `WAVImage.file(of:)` で WAV のバイト列にする（確定のときと同じヘッダ） |
| 3 | 1 件なら WAV、複数なら ZIP にする。ZIP の中身は、`manifest.json`（未保存の Chunk の連番・開始サンプル・サンプル数。`omissions` ではなく `chunks` に入れる。書き出した WAV のハッシュは `exportedSHA256` に書き、保存時のハッシュの記録がないので `sha256` は `null`・`verification` は `unverified` にする。§4.2）と `mic/{連番}.wav` |
| 4 | 一時のディレクトリ（§3.1 の手順 4）を作れていれば、`tmp/export/{meetingId}/{exportId}/` に書いて同期し、URL を共有シートへ渡す（事前の空き容量の確認はしない。§3.1） |
| 5 | **一時のディレクトリを作れない・一時ファイルを書けない・同期できない場合**（容量の枯渇・権限など）は、作りかけの一時ファイルを消し、メモリ上のバイト列を、`ShareItem.data` として共有シートへ直接渡す（下の表） |
| 6 | 共有の完了・取り消しの後も、メモリ上の保持と未保存の記録は消さない（端末内の保存に成功するまで、Barrier は通らない。[storage.md](storage.md) §6） |

| メモリ上のデータを渡す経路（申し送り） | 内容 |
| --- | --- |
| 方法 | `NSItemProvider` に、データの種類（WAV は `com.microsoft.waveform-audio`、ZIP は `public.zip-archive`）と、データを返す処理を登録して、共有シートの項目にする（§3.3 の `ShareItem.data`）。名前は `suggestedName` で渡す |
| 複数の Chunk | ZIP をメモリ上で組み立てる（`ZIPFormat` の関数を、配列への追記で使う）。上限は、保持の上限（20 Chunk・約 18 MiB）なので、メモリに収まる |
| 制約 | 共有先によっては、ファイルの URL を要求して、メモリ上のデータを受け取れない。その場合は、共有シートに出る共有先が減る。画面に「保存先が見つからない場合は、空き容量を作ってから、もう一度お試しください」を添える |

- 録音中でも実行できる。録音を止めない（`RecordingService` から受け取るのは写しで、録音パイプラインを待たせない）。
- 書き出したこと（連番と時刻）は、ログ `export_finished`（種類 `emergency`）に残す。未保存の記録には書かない（保存できていないことは変わらないため）。

---

## 8. 文字起こしの形式

満たす要件: FR-EXP-02、FR-TRV-02・03

```swift
public enum MarkdownEscaper {
    /// 文字（Character）ではなく Unicode のスカラーで比べる（「*」に結合文字が続くと 1 つの Character になり、Set<Character> では
    /// 見つからず、エスケープされない）
    private static let special: Set<Unicode.Scalar> = [
        "\\", "`", "*", "_", "{", "}", "[", "]", "(", ")", "#", "+", "-", ".", "!", "|", "<", ">", "~", "&",
    ]

    /// マークアップとして解釈されうる文字の前に、バックスラッシュを置く（FR-EXP-02）
    public static func escape(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if special.contains(scalar) {
                result.append("\\")
            }
            result.append(scalar)
        }
        return String(result)
    }
}

public enum TranscriptLine {
    /// 正確でない時刻の印（§8 の規則の表）。起点の種類・数、ずれの大きさと向きによらず同じ文言
    public static let inexactMarker = "（時刻は不正確）"

    /// 行頭の時刻（会議時刻）。"[HH:MM:SS]"。inexact（正確でない時刻の印の範囲の行）なら "[HH:MM:SS（時刻は不正確）]"
    public static func stamp(milliseconds: Int64, inexact: Bool) -> String {
        let total = max(0, milliseconds) / 1000
        let padded = { (value: Int64) in value < 10 ? "0\(value)" : "\(value)" }
        let time = "\(padded(total / 3600)):\(padded(total / 60 % 60)):\(padded(total % 60))"
        return inexact ? "[\(time)\(inexactMarker)]" : "[\(time)]"
    }
}
```

形式は基本設計 §8 のとおりである。版のファイル（`TranscriptVersionDocument`。[transcription.md](transcription.md) §6.2）から、次の規則で行を作る。

| 行の種類 | もとになる項目 | テキストの行 |
| --- | --- | --- |
| 冒頭 | タイトル、開始日時、長さ、エンジンの情報、版、`gaps` | 1 行目にタイトル、2 行目に「開始: … ／ 長さ: … ／ エンジン: … ／ 版: N」、3 行目は空。「長さ」の値は既知の分だけ（印 `endIsArrivalBound` のある空白区間は上限の長さのまま足す）で、`gaps` に長さが `null` の空白区間か印 `endIsArrivalBound` のある空白区間があれば、値の直後に添え書きを付ける（基本設計 §8）: 後に音声がある途中の空白区間（下の「空白区間」の行で「この後の時刻は、中断の長さを数えていないため正確ではありません」を付けるもの。長さが分からない中断を承認して作ったもの）が 1 つでもあれば `（途中の中断の長さは不明）`、後に音声がない末尾の空白区間が 1 つでもあれば `（末尾の中断の長さは不明）`、印 `endIsArrivalBound` のある空白区間が 1 つでもあれば `（最大の値で数えた中断の長さを含むため、正確ではないことがあります）` を、それぞれ 1 回だけ、この順に付ける（空白区間の数によらない。印の添え書きは、長さが `null` の空白区間も解消していない割り込みの記録もない会議でも付ける（上限の長さを足した値を正確な値として示さない）。ほかの添え書きと重なっても、ずれの大きさと向きを書かない。基本設計 architecture.md §6）。**この 3 つは `gaps` の空白区間だけから決め、解消していない割り込みの記録・`lossRecord`・欠落の概要の行の有無によらない**（承認で記録を除いた後の会議も、空白区間から添え書きが付く）。解消していない割り込みの記録があれば、下の「解消していない割り込み」の行の添え書きを、この 3 つの後ろに付ける。長さが `null` の空白区間も、印 `endIsArrivalBound` のある空白区間も、記録もない会議では、添え書きを付けない（それまでと同じ行） |
| 欠落の概要（例外確定の会議） | `lossRecord` | 「この会議は、録音の一部（N か所）が欠けた状態で確定しています」。N は `lossRecord` の項目の数で、`range` も `confirmedGap` もない `lost_unsaved` の項目（欠落の可能性だけを示す。開始位置が不明な WAV の連番では、WAV の行の項目を数える）は数えない。**項目がどれもこの形なら**（欠落が可能性だけの会議。[storage.md](storage.md) §6.2 の `lostUnsaved` の判定を、一覧と詳細の印「欠落の可能性」（[ui.md](ui.md) §4.4）と共用する）、この行の代わりに「この会議は、録音の一部に欠落の可能性がある状態で確定しています」とし、欠けたと言い切らず、件数も出さない（2027-01-02）。`lossRecord` の項目がなく、長さが分からない中断だけを承認した会議（UD-11。長さが `null` の途中の空白区間がある）では、この行の代わりに「この会議は、長さの分からない中断を含めて確定しています。中断の後の時刻は、中断の長さを数えていないため正確ではありません」 |
| セグメント | `segments` | `[HH:MM:SS] 本文`（下の「正確でない時刻の印」の範囲では `[HH:MM:SS（時刻は不正確）] 本文`。下の表の行の形はどれも同じ） |
| 空白区間 | `gaps` | `[HH:MM:SS] （録音が中断していました。約 N 分。連結した録音では HH:MM:SS の位置）`。印 `endIsArrivalBound` のある空白区間は「約 N 分（最大）。この後の時刻は、実際より遅れていることがあります」とする（長さとその後の会議時刻を正確な時刻として示さない）。ほかの起点と重なる会議では、向きを書かずに「約 N 分（最大）。この後の時刻は正確ではないことがあります」とする（下の「注記のずれの向き」）。長さが `null` の空白区間は「約 N 分」の代わりに「中断の長さは不明」とし、後に音声がある途中の空白区間（長さが分からない中断を承認して作ったもの。[recording.md](recording.md) §5.4 のⓓ-2、UD-11）では「中断の長さは不明。この後の時刻は、中断の長さを数えていないため正確ではありません」とする（その後の会議時刻を正確な時刻として示さない） |
| 失敗区間 | `failedChunks` | `[HH:MM:SS] （この区間は文字起こしに失敗しました）` |
| 利用できなかった区間 | `unavailableChunks` | `[HH:MM:SS] （この区間の録音は使えません。約 N 秒。連結した録音では HH:MM:SS の位置から無音）`。端末から失われたとは書かない（隔離したファイルに残っていることがあり、版のファイルからは分からない。隔離したファイルの有無も書かない。2026-12-26） |
| 長さの分からない欠落 | 範囲が `null` のもの | `（この区間の録音は使えません。長さは不明）`（時刻・長さ・位置を書かない。上の行と同じく、失われたとは書かない） |
| 解消していない割り込み（基本設計 §2。記録が残った `finalized` の会議。照合 g の不整合） | スナップショットの `unresolvedInterruptions` | 位置のある記録: その位置の会議時刻に `[HH:MM:SS] （ここで録音が中断した可能性があります。中断の長さが記録されていないため、この後の時刻は実際より前の時刻になっていることがあります。連結した録音では HH:MM:SS の位置）`。位置のない記録: 冒頭の後に `（この会議には、位置の分からない録音の中断の記録があります。時刻は実際より前の時刻になっていることがあります）`（時刻を書かない）。ほかの起点と重なる会議では、どちらの文も向きを書かず、「この後の時刻は実際より前の時刻になっていることがあります」を「この後の時刻は正確ではないことがあります」に、「時刻は実際より前の時刻になっていることがあります」を「時刻は正確ではないことがあります」にする（下の「注記のずれの向き」）。どちらの記録でも、冒頭の 2 行目の「長さ: …」の値の直後に `（記録されていない中断の長さを含まないため、正確ではないことがあります）` を 1 回だけ添える（記録の件数・位置の有無によらない。長さの値は既知の分だけで、正確な値として示さない。ほかの添え書き（基本設計 §8 の「末尾の中断の長さは不明」など）があれば、この添え書きをその後ろに置く。Markdown の箇条書きの「長さ」も同じ）。記録のない会議では、この行も記録の添え書きも書かない（記録による変化はない。長さが `null` の空白区間・印 `endIsArrivalBound` のある空白区間による印と添え書きは、「冒頭」の行と下の「正確でない時刻の印」のとおり付く） |

| 規則 | 内容 |
| --- | --- |
| 並び | 行の始まりのサンプル位置（セグメントの開始サンプル、空白区間・解消していない割り込みの記録の位置、失敗区間・利用できなかった区間の Chunk の開始サンプル）の順。同じサンプル位置なら、空白区間 → 欠落 → セグメントの順（解消していない割り込みの行は空白区間と同じ順位に置き、空白区間との前後は次の行で決める）。**同じサンプル位置の空白区間どうしは、版のファイルの `gaps` の並びの順**（空白区間の番号 `gapNo` の昇順。[transcription.md](transcription.md) §6.2。間に音声がないまま次の空白区間が開くと、位置が同じになる）。会議時刻はサンプル位置について減らないので、この順は会議時刻の順でもある（前後が分からない解消していない割り込みの行と同じサンプル位置の空白区間の行の間と、前後の分からない空白区間（次の行）と同じサンプル位置の空白区間の行の間だけは、実際の前後が決まらないので除く）。**会議時刻が同じミリ秒に丸められる行の前後も、会議時刻ではなくサンプル位置で決める**（長さが `null` の空白区間は 0 ms と数えるので、その数サンプル前に始まる行が同じ会議時刻になりうる） |
| 割り込みの行と空白区間の前後 | 位置のある解消していない割り込みの記録と**同じサンプル位置に空白区間がある場合**の決め方（2026-12-26）。**前後が分かるのは、記録の `awaitedRebuildGeneration` の再構築の空白区間が同じサンプル位置にあるときだけ**である（再構築の空白区間は割り込みより前に開いている。[recording.md](recording.md) §5.4 の「再構築の途中の割り込み」）。割り込みの行は、その空白区間の直後に置く。その空白区間は、スナップショットの `gaps`（§3.4）を `gapNo` の昇順に並べて `rebuildGeneration` で探し、版のファイルの `gaps`（番号も世代も持たない）の同じ順番の項目とする（件数か、どれかの位置・長さが合わなければ、前後が分からないものとする）。**それ以外は前後が分からない**ものとし、割り込みの行を同じサンプル位置のすべての空白区間の前に置く（出力を 1 通りにするための並びで、実際の前後を表さない）。記録の事象時刻と空白区間の開始・終了の時刻は壁時計の値なので、前後の判定に使わない（INV-08。[storage.md](storage.md) §3.1 の「日時」）。同じ場所に並ぶ記録どうしは、記録の列の順（依頼の順）に置く。**前後の分からない空白区間**（2026-12-27）: 空白区間の保存が済まないまま残った割り込みの記録から後で作った空白区間（起動時の復旧・停止の後の解消・利用者の承認。[recording.md](recording.md) §5.4 のⓓ、[storage.md](storage.md) §6.3）は、作った時に新しい大きな `gapNo` が付くので、同じサンプル位置に先に保存された別の空白区間があると、`gaps` の並びが発生の順と逆のことがある。そこで、**長さが `null` で理由が割り込み（`interruption`・`built_in_mic_muted`・`route_disconnected`）の空白区間と同じサンプル位置に別の空白区間があれば、それらの前後は分からない**ものとする（開いたまま終了した割り込みの空白区間は番号が発生の順だが、版のファイルからは見分けられないので同じに扱う）。行は `gaps` の並びのまま置き（出力を 1 通りにするための並びで、実際の前後を表さない）、その位置のすべての空白区間の行に下の「正確でない時刻の印」を付ける。長さが `null` でも、理由が再構築（`route_change`・`media_reset`）の空白区間は開いた時の番号のままなので（承認でも番号を変えずに閉じる）、`gaps` の並びで前後が分かる |
| 行頭の時刻 | 会議時刻（空白区間を含む。`AudioTimeline`（[architecture.md](architecture.md) §4）で求める）を `TranscriptLine.stamp` で書式化する（`inexact` は次の行の範囲で true）。**求め方は行の種類で分ける:** ①セグメント・失敗区間・利用できなかった区間は、行の始まりのサンプル位置の `startTimeMs(ofSample:)`（その位置以下の空白区間の長さをすべて足す）。②空白区間は、その空白区間の開始時刻とし、位置の分の時刻に、**上の「並び」でその空白区間より前にある空白区間の長さだけ**を足す（自身の長さと、同じ位置の後の空白区間の長さは足さない。`null` は 0 と数える）。`startTimeMs(ofSample:)` はどちらも足すので使わず、空白区間の開始時刻の関数 `startTimeMs(ofGapAt:)`（未実装。architecture.md §4）を使う。空白区間の前後は、版のファイルの `gaps` を並びのまま `AudioTimeline` に渡して伝える（位置の昇順に並べ、同じ位置では渡した順を保つ。関数に渡す番号は、並べた後の `AudioTimeline.gaps` の番号で、版のファイルの `gaps` の番号ではない）。③位置のある解消していない割り込みの記録は、同じサンプル位置に空白区間がなければ、記録の位置の `endTimeMs(ofSample:)`（位置が前の空白区間の長さだけを足す）。**同じサンプル位置に空白区間があり、前後が分かれば**（上の「割り込みの行と空白区間の前後」）、記録が待つ空白区間の `startTimeMs(ofGapAt:)` にその長さを足した値とし、その空白区間とそれより前に並ぶ空白区間の長さをすべて数える（`null` は 0。`endTimeMs(ofSample:)` は同じ位置の空白区間の長さを足さないので使わない）。**前後が分からなければ** `endTimeMs(ofSample:)` の値とし、正確な時刻として示さない（下の「正確でない時刻の印」を必ず付ける）。例: 60 秒の位置に 10 秒と 5 秒の空白区間がこの順に続くと、1 つ目の行は 60 秒、2 つ目の行は 70 秒、続くセグメントは 75 秒（2026-12-25）。60 秒の位置に 10 秒の空白区間と、記録が待つ長さ `null` の再構築の空白区間がこの順に続くと、割り込みの行は 70 秒（2026-12-26） |
| 正確でない時刻の印 | **起点**は、長さが `null` の空白区間（途中か末尾かによらない）、印 `endIsArrivalBound` のある空白区間、位置のある解消していない割り込みの記録の 3 つ。**末尾の空白区間も起点にする**のは、長さが分からない中断を承認したときに後の音声が残らず末尾になっても（[storage.md](storage.md) §6.3 の①）、後の位置に別の空白区間が残ることがあり、その時刻は中断の長さを数えていないため（後に音声が残るかでは決めない。空白区間の行の注記と「冒頭」の添え書きの途中・末尾の区別は変えない。2026-12-27）。起点より後の、時刻のあるすべての行（セグメント・空白区間・失敗区間・利用できなかった区間・解消していない割り込みの行）は、行頭の時刻を `[HH:MM:SS（時刻は不正確）]` とする（印は後ろの時刻へ引き継ぐ。基本設計 architecture.md §6。1 行だけを取り出して読んでも、その時刻が正確でないと分かるようにする）。**前後は、会議時刻ではなく行の始まりのサンプル位置（上の「並び」と同じ値）で決める:** 起点の位置より大きいサンプル位置に始まる行に付け、起点と同じサンプル位置に始まる行には、上の「並び」の順で起点の行より後のもの（欠落・セグメントと、**起点より後に並ぶ空白区間・割り込みの行**）に付ける（例: 印 `endIsArrivalBound` のある空白区間の後に、同じ位置の空白区間が続けば、後の空白区間の時刻は前の中断の長さの後なので正確でない。前に並ぶ空白区間には付けない）。**空白区間と同じサンプル位置にある解消していない割り込みの行には、前後が分かるかによらず必ず付ける**（前後が分からなければ、その空白区間の長さを数えるべきかが決まらない。分かる場合も、記録が待つ空白区間は開いたままで長さが分からない）。前後が分からない割り込みの行は同じ位置の空白区間の前に並ぶので、それらの空白区間の行にも付く（割り込みの後の時刻でありうる。2026-12-26）。起点より前のサンプル位置に始まる行には、会議時刻が起点の行と同じミリ秒（同じ秒）に丸められても付けない。**前後の分からない空白区間（上の行）と同じサンプル位置の空白区間の行には、その空白区間自身と、前に並ぶものも含めて、必ず付ける**（どの空白区間の長さを先に数えるかが決まらない。その空白区間が末尾の場合も同じ。2026-12-27）。上の割り込みの行と、この空白区間の行を除き、起点の行そのものの時刻には付けない（その空白区間・記録より前の時刻なので。より前の起点の範囲にあれば付ける）。**位置のない解消していない割り込みの記録があれば、時刻のあるすべての行に付ける**（位置が分からず、どの時刻もその記録の後でありうる。冒頭の後の注記の行が会議全体の時刻について述べるのと同じ）。印は 1 種類で、起点の種類・数によらず 1 行に 1 つだけ付け、ずれの大きさと向きを書かない（起点の誤差が重なるとどちらも決まらない。基本設計 architecture.md §6）。空白区間の行の注記（「この後の時刻は…」）はそのまま残す。「連結した録音では HH:MM:SS の位置」の値はサンプル番号から求めるので付けない。起点（空白区間と解消していない割り込みの記録）は、`AudioTimeline` の正確でない時刻の印の関数（[architecture.md](architecture.md) §4。未実装。PROGRESS.md §2）で求める。記録は空白区間ではないので、記録の位置（と位置のない記録の有無）を空白区間とは別の入力で渡し、空白区間による判定によらずに決める（画面（[ui.md](ui.md) §4.4）も同じ関数と同じ入力を使う）。同じサンプル位置の行の順（種類の順、空白区間どうしの順、割り込みの行と空白区間の前後）は、行を並べる側で決める。Markdown も同じ書式（印の丸かっこはエスケープしない）。起点より後に並ぶ時刻のある行も、位置のない記録も、前後の分からない空白区間と同じサンプル位置の空白区間もない会議では付けない（印の点ではそれまでと同じ。末尾の長さ `null` の空白区間が最後の行の会議も当たり、「冒頭」の添え書きだけが付く） |
| 注記のずれの向き | 注記にずれの向き（印 `endIsArrivalBound` のある空白区間の「実際より遅れている」、解消していない割り込みの記録の「実際より前の時刻」）を書くのは、**会議の起点（上の「正確でない時刻の印」の 3 つと、位置のない解消していない割り込みの記録）がその 1 つだけの場合に限る。** ほかの起点が 1 つでもあれば、どの注記も向きを書かず、正確ではないことがあることだけを書く。上限の長さは後の時刻を遅らせ、長さが `null` の空白区間（0 ms と数える）と解消していない割り込みの記録は早めるので、重なった時刻のずれの向きは決まらない（基本設計 architecture.md §6）。ほかの起点の位置（前か後か）・種類は見ない（後ろにある起点も、この注記が述べる「この後の時刻」に重なる。同じ向きの起点だけの場合や、後に時刻のある行がない起点の場合も、向きを書かないことは誤りにならない）。画面（[ui.md](ui.md) §4.4）も同じ規則にする（2026-12-28） |
| 「連結した録音では」の位置 | サンプル番号 ÷ 16,000（§2）を、同じ書式で書く |
| Markdown | タイトルを見出し（`#`）、冒頭の情報を箇条書きにする。**タイトルと本文は `MarkdownEscaper.escape` を通す**（見出し・リンク・強調として解釈されうる文字の前に、バックスラッシュを置く）。丸かっこの注記の行は、エスケープせずに斜体にする |
| 文字コード・改行 | UTF-8（BOM なし）、LF |
| 本文の中の改行 | セグメントの本文には改行がない（制御文字を、読むときの検証で拒否している。[transcription.md](transcription.md) §4.4） |
| 低信頼度 | 書き出しでは区別しない（本文をそのまま出す） |

---

## 9. セキュリティ

満たす要件: SEC-DAT-05・06、SEC-NET-01、SEC-INT-01・03、SEC-INP-02、FR-EXP-03 ／ 脅威: T-07・09・12

| 観点 | 設計 | 要件・脅威 |
| --- | --- | --- |
| 明示操作 | 書き出しは、利用者の操作からだけ始まる。自動の書き出し・同期は作らない。通信はしない（共有先への受け渡しは、OS の共有シートが行う） | SEC-DAT-06、SEC-NET-01 |
| 警告 | 毎回出す。了承しないと、書き出しを始めない（§3.1） | FR-EXP-03 |
| 一時ファイル | 保存ルートの下だけ。完了・取り消し・失敗・次の起動・会議の削除で消す（§6） | SEC-DAT-05・06、T-12 |
| 完全性 | 書き出す前に、各 Chunk のハッシュと、版のファイルのハッシュを照合する。結果を目録に入れる。合わない版は書き出さない（§3.1・§4.2） | SEC-INT-01・03、T-07 |
| ファイル名 | 外側の名前は、無害化の純粋関数で作る。アーカイブの中の名前は、固定の規則だけ（§4.1・§5） | SEC-INP-02、T-09 |
| 目録の中身 | 会議のメタデータ（D3）を含む。本文（D2）と、アプリが記録していない情報（機器の名前など）は入らない（§4.2） | BD-REC-07 |
| ログ | 種類・結果・バイト数だけ。タイトルとファイル名を出さない（§3.1） | SEC-LOG-03 |

**実装・レビュー時の注意点**（基本設計 [architecture.md](../02-basic-design/architecture.md) §12.2 の NS-04・09 と、基本設計 §10 の注意点を、本書の型の単位に具体化したもの）:

| No. | 注意点 | 確かめ方 |
| --- | --- | --- |
| NS-E-01 | 共有シート（`ActivityShareSheet`）を出すのは、`ExportStore` の 1 か所だけにする。ほかの画面から、直接出さない | `grep` で数える。UI テスト（警告を了承しないと、共有シートが出ない） |
| NS-E-02 | `ShareLink`・`.fileExporter`・`UIDocumentPickerViewController` など、警告と後始末を通らない書き出しの入口を足さない | 静的解析（`no_share_link`）、レビュー |
| NS-E-03 | アーカイブの中の名前を、`ArchiveEntryName` 以外から作らない。タイトル・利用者の入力を、中の名前に使わない | レビュー。単体（名前が固定の形であること） |
| NS-E-04 | 書き出しの対象に、会議の `quarantine/`・`.part`・`stt/`（Chunk ごとの認識結果）・SQLite のファイル・ほかの会議のファイルを足さない | 結合（アーカイブの中身の一覧が、目録と Chunk だけであること） |
| NS-E-05 | 一時ファイルを、`tmp/export/{meetingId}/{exportId}/` の外に作らない。OS の一時ディレクトリを使わない | 静的解析（`no_direct_directory_access`）、結合（TST-SEC-05） |
| NS-E-06 | 失敗・中止のすべての経路で、一時のディレクトリを消す。消す処理を、成功の経路にだけ書かない | 結合（各段で失敗を注入して、`tmp/export/` に何も残らないこと） |
| NS-E-07 | ハッシュが合わない Chunk を、黙って除外・修復しない。利用者に知らせ、目録に印を付ける | 結合（1 バイト変えた Chunk で、警告と印が出ること） |
| NS-E-08 | 長さの分からない欠落を、推定の長さの無音で補わない | 単体（`unknownLengthLoss` で作らないこと） |
| NS-E-09 | ログ・エラーの値に、外側のファイル名・タイトル・一時ファイルのパスを入れない | 単体（[architecture.md](architecture.md) §13.1 のエラーの値の検査・ログの検査） |
| NS-E-10 | 緊急書き出しの後に、メモリ上の保持と未保存の記録を消さない | 結合（TST-SAV-04。保持が解放されないこと） |
| NS-E-11 | P2 で AI の生の応答を保存する場合、書き出しの対象から外す（基本設計 §10） | レビュー（P2） |

---

## 10. テスト観点

満たす要件: FR-EXP-01〜04、TST-SAV-04、TST-SEC-05・06、TST-GEN-05

### 10.1 先に書いて失敗させるテスト（書き出しの実装の順）

| 順 | テスト | 確かめること | 要件 |
| --- | --- | --- | --- |
| 1 | ZIP のヘッダ | 3 種のヘッダが、§4.1 の表のバイト配置になること（既知の値で、バイト単位に比べる）。MS-DOS 形式の日時 | FR-EXP-01 |
| 2 | ZIP の上限 | 4 GiB 以上・65,535 件以上を拒否すること | FR-EXP-01 |
| 3 | ファイル名 | `../`・`/`・制御文字・Windows で使えない記号・先頭のドット・予約名・非常に長いタイトル・絵文字・空文字 | TST-SEC-06 |
| 4 | 連結の計画 | 欠番の無音、一部だけ救済した Chunk の残りの無音、末尾の未保存、空の会議。長さの分からない欠落と範囲の重なりの拒否 | FR-EXP-01 |
| 5 | 文字起こしの行 | 行頭の時刻の書式、Markdown のエスケープ（`&amp;`・`&#38;` のような実体参照に似た文字列が `\&amp;` になり、表示で文字どおりに残ること。結合文字の続く記号（「*」+ U+0308 など）も、記号の前にバックスラッシュが入ること）。空白区間・失敗区間・例外確定を含む版から、期待どおりの行ができること。利用できなかった区間（隔離した連番、開始位置が不明で範囲が `null` の連番を含む）の行が「この区間の録音は使えません」になり、「失われました」と書かないこと。欠落の概要（§8 の同名の行）: `lossRecord` の項目が `range` も `confirmedGap` もない `lost_unsaved` だけ（1 件・2 件のそれぞれ）なら「欠落の可能性がある状態で確定しています」になり、「欠けた状態」も「か所」も出ないこと。`missing_file` 1 件を足すと「（1 か所）が欠けた状態」になること（可能性だけの項目を数えない）。`lost_unsaved` の項目に `range` か `confirmedGap` があれば、その項目を数えて「欠けた状態」になること。開始位置が不明な WAV の連番（WAV の行の項目と、`range` のない `lost_unsaved`）は 1 か所と数えること（テキストと Markdown の両方）。冒頭の「長さ」の添え書き（§8 の「冒頭」の行）: 長さが分からない中断だけを承認した会議（`lossRecord` の項目も解消していない割り込みの記録もなく、長さが `null` の途中の空白区間がある）で `（途中の中断の長さは不明）` が 1 回だけ付き、末尾の長さ `null` の空白区間だけの会議で `（末尾の中断の長さは不明）` が付き、印 `endIsArrivalBound` の空白区間だけの会議（長さが `null` の空白区間も解消していない割り込みの記録もない。印のある空白区間を 2 つ置く）で `（最大の値で数えた中断の長さを含むため、正確ではないことがあります）` が 1 回だけ付き、途中・末尾の長さ `null` の空白区間と印のある空白区間と解消していない割り込みの記録がある会議で、途中・末尾・印・記録の添え書きの順に 1 回ずつ付くこと（テキストと Markdown の両方）。長さが `null` の空白区間も、印 `endIsArrivalBound` の空白区間も、記録もない会議は、添え書きのない、それまでと同じバイト列になること。正確でない時刻の印（§8 の規則の表）: 長さが `null` の途中の空白区間・`endIsArrivalBound` の空白区間の後に始まるセグメント・失敗区間・利用できなかった区間・後の空白区間の行頭の時刻が `[HH:MM:SS（時刻は不正確）]` になり、起点の空白区間の行と、それより前に始まる行には付かないこと。前後がサンプル位置で決まること: 起点と同じサンプル位置に始まるセグメントには付き、起点より前のサンプル位置に始まり会議時刻が起点の行と同じミリ秒に丸められるセグメント（長さが `null` の途中の空白区間の位置を 16 の倍数でない位置に置き、その数サンプル前に始める）には付かず、その行が起点の行より前に並ぶこと。同じサンプル位置に 3 つの空白区間（1 つ目は印なし、2 つ目が印 `endIsArrivalBound` のある起点、3 つ目は印なし）を置くと、`gaps` の並びの順に並び、3 つ目の時刻にだけ印が付き、1 つ目と起点の 2 つ目には付かないこと（起点を、長さが `null` で理由が再構築（`route_change`）の途中の空白区間にした場合も同じ）。前後の分からない空白区間: 2 つ目を、長さが `null` で理由が割り込み（`interruption`）の途中の空白区間にすると、並びは同じまま 3 つとも印が付き、時刻の値は並びの順に数えた値のままであること。長さの分かる空白区間と、長さが `null` で理由が割り込みの末尾の空白区間が同じサンプル位置にある場合も、2 つとも付くこと。同じサンプル位置に別の空白区間がなければ、その空白区間の行には付かないこと。末尾の空白区間も起点になること: 長さが `null` の末尾の空白区間（後に残る音声がない）の後の位置に、長さの分かる空白区間があると、後の空白区間の行の時刻にだけ印が付き、起点の行には付かないこと（理由が割り込み（`interruption`）と再構築（`route_change`）のどちらでも。後の空白区間も長さが `null` の末尾の場合も同じ）。長さが `null` の末尾の空白区間の後に時刻のある行がない会議では、どの行にも付かないこと。空白区間の行の時刻（§8 の「行頭の時刻」の②）: 60 秒の位置に 10 秒と 5 秒の空白区間がこの順にあると、2 つの行が `[00:01:00]`・`[00:01:10]`、同じ位置から始まるセグメントが `[00:01:15]` になり、`gaps` の並びを逆にすると `[00:01:00]`・`[00:01:05]` になること。空白区間が 1 つだけでも、その行の時刻に自身の長さを足さないこと。解消していない割り込みの行の時刻と印（同 ③と「割り込みの行と空白区間の前後」）: 60 秒の位置に空白区間がなければ `[00:01:00]` で印が付かないこと。60 秒の位置に 10 秒の空白区間と、記録が待つ長さ `null` の再構築の空白区間がこの順にあると、割り込みの行がその直後に並んで `[00:01:10（時刻は不正確）]` になり、前の 2 つの空白区間の行（`[00:01:00]`・`[00:01:10]`）には印が付かないこと。60 秒の位置に、記録が待たない 10 秒の空白区間だけがあると、割り込みの行がその前に並んで `[00:01:00（時刻は不正確）]` になり、空白区間の行も `[00:01:00（時刻は不正確）]` になること（記録の事象時刻を、空白区間の終了時刻より前にしても後にしても同じ出力になる）。スナップショットの `gaps` と版のファイルの `gaps` の件数・位置・長さが合わない場合は、記録が待つ空白区間があっても、前後が分からない場合と同じになること。`gaps` の並びが位置の順でない版（120 秒の位置の空白区間の後に、60 秒の位置の空白区間）でも、それぞれの行に自分の開始時刻が付くこと。2 つの起点の後の行でも印が 1 つだけであること。注記のずれの向き（§8 の同名の行）: 起点が印 `endIsArrivalBound` の空白区間 1 つだけの会議、位置のある記録 1 件だけの会議、位置のない記録 1 件だけの会議では、それぞれの文が向き（「実際より遅れている」「実際より前の時刻」）を書くこと。印 `endIsArrivalBound` の空白区間に、長さが `null` の空白区間・位置のある記録・位置のない記録のどれかを（印のある空白区間の前と後のそれぞれに）足すと、印のある空白区間の行と記録の行・注記のどれにも「実際より」が出ず、「正確ではないことがあります」になること。「連結した録音では」の位置には付かないこと（テキストと Markdown の両方）。起点も添え書きを求める空白区間もない会議（長さが `null` の空白区間・印 `endIsArrivalBound` のある空白区間・記録のどれもない）は、印のない、それまでと同じバイト列になること | FR-EXP-02 |
| 6 | WAV のバイト列 | メモリ上の PCM から作った WAV が、ヘッダの検証に通ること | FR-EXP-04 |
| 7 | CRC-32 | 既知の値（`123456789` → `CBF43926`） | FR-EXP-01 |
| 8 | アーカイブの書き込み（結合） | 同じ入力から同じバイト列になること。OS の標準機能で展開でき、各ファイルの内容が元と一致すること | FR-EXP-01 |
| 9 | 録音一式（結合） | 目録の Chunk の一覧・SHA-256・検証の結果が、会議の内容と一致すること。目録の `stop`（停止理由と検出時刻）が会議の停止の記録と一致し、停止の記録がない会議では欄が `null` として現れること。アーカイブの中身が、目録と Chunk だけであること | FR-EXP-01、FR-INT-05 |
| 10 | 連結した録音（結合） | 全体のサンプル数が計画と一致し、`AVAudioFile` で開けること。欠落した区間が無音であること | FR-EXP-01 |
| 11 | 完全性（結合） | Chunk を 1 バイト変えてから書き出す。警告が出て、目録に印が付くこと。版のファイルを変えると、文字起こしの書き出しが拒否されること | SEC-INT-01・03 |
| 12 | 未保存の Chunk がある会議（結合） | 案内が出ること。ZIP に未保存の Chunk が入らず、目録の `omissions` に入ること。連結した録音で、その区間が無音になること | FR-EXP-01 |
| 13 | 長さの分からない欠落（結合） | 連結した録音が作られず、理由が出ること。録音一式は作れ、目録に長さ `null` で入ること（目録の JSON に `omissions` の `sampleCount` の欄が省かれずに `null` として現れる）。文字起こしが長さを書かないこと。連番 5〜7 が隔離・欠番・隔離で続く会議で、`omissions` が 1 項目（`firstSequenceNo` 5・`lastSequenceNo` 7・全体の開始サンプルとサンプル数・`reasons` が `quarantined`・`missing_sequence`・`quarantined`）になること。理由の件数が連番の範囲と合わない `Omission` は作れず（初期化が nil）、そのような目録の JSON は復号で拒否されること。長さの分からない欠落 `interruption_drain` のある会議では、目録の `unknownLengthLosses` に位置（記録の `position`）と理由で 1 件入り、`omissions` には入らず、記録の `followingSequence` の Chunk が `chunks` に載ったまま `omissions` に現れないこと。欠落が `interruption_drain` だけの会議でも、連結した録音が作られず `unknownLengthLoss` になること | FR-EXP-01 |
| 14 | 一時ファイル（結合） | 完了・取り消し・失敗・中止のそれぞれで、`tmp/export/` に何も残らないこと。起動時の復旧で消えること。作業の受け付け（§3.1 の手順 3）を差し替えで失敗させると、`storage` が返り、`tmp/export/{meetingId}/` が作られず、Chunk・版のファイルが読まれず、`release` が呼ばれないこと。受け付けた後は、どの出口で終えても `release` がちょうど 1 回呼ばれること。緊急書き出しは `accept` を呼ばないこと | SEC-DAT-06 |
| 15 | 削除との関係（結合） | 削除を始めた会議の書き出しが拒否されること。書き出し中の会議を削除すると、中止の完了の後に `tmp/export/{meetingId}/` が消え、ほかの会議の一時ファイルが残ること | TST-SEC-05 |
| 16 | 容量（結合） | 緊急書き出し以外の種類で、空き容量が足りないとき、作成を始めずに `insufficientSpace` を返すこと。録音一式の見積もりは §3.1 の手順 6 の選択の後に行い、含めないと選んだハッシュの記録がない・読めない Chunk を数えず、含めると選んだものと続けると選んだハッシュが合わない Chunk を数えること（選択を変えると `requiredBytes` がその Chunk の分だけ変わる。容量の確認は選択を求めた後に行われる）。連結した録音の `requiredBytes` は、欠落した区間を補う無音を含めた全体のサンプル数から求め、注記がある場合は `listChunk` の戻り値の長さ（詰め物を含む）を足したものであること（欠落も不一致もなく、含めると選んだ検証できない Chunk だけがある会議でも注記の分を足すこと） | FR-EXP-01 |
| 17 | 緊急書き出し（結合） | 書き込みを失敗させてメモリに保持させ、書き出した WAV が再生できること。保持が解放されないこと。次の 3 つのそれぞれで `insufficientSpace`・`storage` を返さずにメモリ上のデータの経路になり、一時ファイルが残らないこと: ①一時のディレクトリの作成の失敗、②一時ファイルの書き込みの失敗、③一時ファイルの同期の失敗（どれも `FaultInjectingFileSystem`）。あわせて、空き容量が予備（200 MB）より少ない（`FixedFreeSpace` で 199 MB）だけで書き込みは成功する場合は、事前の確認をせずに一時ファイルの経路で渡し、`insufficientSpace` を返さないこと。複数の Chunk の ZIP の目録で、各 Chunk の `exportedSHA256` が書き出した WAV のハッシュと一致し、`sha256` が `null`・`verification` が `unverified` であること | TST-SAV-04 |
| 20 | 連結した録音の注記 | `ICMT` の本文の長さが偶数・奇数のそれぞれで、§2 の表のバイト配置（詰め物の有無）になること。RIFF の大きさがファイル全体 − 8 と一致し、`data` が 44 バイト目から始まること。上限の判定が注記の長さ（詰め物を含む）で変わること。ASCII 以外の本文を拒否すること。WAV のファイルがない行と、行より広い未保存の記録が同じ連番にある会議で、行の範囲が `reason=file_missing`、その外だけが `reason=unsaved` の別の項目になり、目録の符号（`missing_file`・`lost_unsaved`）が注記に入らないこと | FR-EXP-01、SEC-INT-01 |
| 21 | スナップショット（結合） | §3.4 の試験の行 | FR-EXP-01 |
| 22 | 位置の分からない録音（結合） | ヘッダの検証に通る開始位置が不明な Chunk で、ハッシュの記録があり一致するものは、選択を求めずに録音一式に `mic/{連番}.wav` として入り、目録の `chunks` に開始サンプル `null` で載り（目録の JSON に `startSample` の欄が省かれずに `null` として現れる）、`omissions` に入らないこと。ハッシュの記録が読めて一致しないものは、手順 6 のハッシュが合わない Chunk の件数に数えられ、続けると選べば `chunks` に開始サンプル `null`・記録の `sha256`・`hash_mismatch` で載って `omissions` に入らず、やめると選べば `cancelled` になること。ハッシュの記録がない・読めないものは、手順 6 で別の件数として示され、選ぶまで作成が始まらないこと。含めると選べば `chunks` に開始サンプル `null`・SHA-256 `null`・`unverified` で載り、含めないと選べば（既定）ZIP に入らず `omissions` に開始サンプル・サンプル数 `null`・理由 `unverified` で入ること。開始位置が分かっている Chunk の開始サンプルが数値のままであること。連結した録音は、開始位置が不明な Chunk が 1 つでもあれば（記録の有無・選択によらず）、手順 6 のハッシュが合わない Chunk の確認を出さずに（その Chunk のハッシュが一致しない場合も、`cancelled` にならずに）作成を始めずに `unknownChunkPosition` を返し、問題 `export_audio_position_unknown` が出ること（長さの分からない欠落がなければ `export_audio_missing` は出ないこと。末尾の隔離など長さの分からない欠落も同時にある会議では、`alsoUnknownLengthLoss` が真で、`export_audio_missing` も並んで出ること）。ヘッダの検証に通らないものは `omissions` に入ること。確定待ちの会議の目録で、`finalizationMode` の欄が省かれずに `null` として現れること。同じ連番の未保存の記録が残る開始位置が不明な Chunk（storage.md §9 の `positionUnverified`）では、WAV のサンプル数が元の範囲と同じ・少ないのどちらでも、`unverifiedUnsaved` にその連番と未保存の記録の元の範囲（開始サンプル・サンプル数が数値）が 1 件入り、`omissions` に `lost_unsaved` が入らないこと。WAV を既定どおり含めない（ハッシュの記録がない・読めない）場合は、`omissions` のその連番の項目が `unverified` の 1 つの理由だけで、含める場合は `chunks` に入って `omissions` にその連番の項目がないこと（どちらも `unverifiedUnsaved` の件数と範囲は同じ）。`lossCertain` は、含めない場合はサンプル数によらず真、含める場合とハッシュの記録があって選択なしで入る場合は、WAV が短いときだけ真であること（`seal` の `quarantineWithoutRecord` で、元の範囲の音声がすべて会議の `quarantine/` に残る会議でも同じで、隔離したファイルは ZIP にも目録にも現れない）。未保存の記録の元の範囲が DB で [0, 100)・`meeting.json` で [50, 150)、WAV が 100 サンプルの会議では、`unverifiedUnsaved` の範囲が [0, 150) で、WAV が入る場合の `lossCertain` は偽、含めない場合は真であり、もう一度起動した後・DB を作り直した後・例外確定の後（`lossRecord` に `lost_unsaved` の項目がある）でも同じであること。記録の食い違いがない上の会議を例外確定し（storage.md §6.3）、未保存の記録を消した後に同じ選択で書き出しても、`unverifiedUnsaved`・`omissions`・`chunks` の連番の項目が確定前と同じであること（`lossRecord` の `unsavedRange` から作られる。WAV が短い会議でも、`unsavedRange` を持つ 2 つの項目から `unverifiedUnsaved` が 1 件だけでき、`omissions` に `lost_unsaved` が現れず、`lossCertain` が確定前と同じ真であること）。WAV のサンプル数が元の範囲と同じ会議で（WAV を含めた確定前の書き出しの `lossCertain` は偽、`lossRecord` に `lost_unsaved` の項目がない）、例外確定の後に WAV のファイルを消してから書き出すと、`unverifiedUnsaved` の 1 件の範囲は変わらず `lossCertain` が真になり、その連番の `omissions` の理由が `missing_file` の 1 つになること（消した後に再起動しない場合・する場合と、DB を作り直してその連番の行がなくなった場合のそれぞれ）。どの場合も目録の `totalSamplesIsPartial` が真で、行がなくなった場合は、`omissions` のその項目の開始サンプルとサンプル数が `null` であること（ほかに長さの分からない欠落も、位置の分からない録音もなく、後に開始位置の分かる Chunk がある会議で確かめる）。確定待ちのまま WAV を消して再起動した場合（`missing` の行）も `lossCertain` が真で、続けて例外確定しても（`lossRecord` の `lost_unsaved` は `range` に元の範囲の全体を持つ）、`unverifiedUnsaved` は同じ 1 件のままで、`omissions` のその連番の項目が `missing_file` の 1 つだけであること。WAV が残っていてヘッダだけが壊れた場合も、`omissions` の理由が `invalid_header` で、サンプル数によらず `lossCertain` が真であること。印 `originalEndUnconfirmed` のある記録が [0, 100) で、開始位置が不明な WAV が 60 サンプルの会議では、WAV が入る場合の `lossCertain` が、確定待ちでも例外確定の後（`lossRecord` の `lost_unsaved` の項目にも印がある）でも真で、WAV が 100 サンプル・120 サンプルなら、どちらでも偽であること。終わりが確かめられていない未保存の記録（storage.md §9 の `coveredEndUnconfirmed`。記録より長い WAV と、同じ長さの WAV のそれぞれ）では、確定待ちでも例外確定の後でも、`unverifiedUnsaved` に元の範囲で 1 件入って `lossCertain` が偽で、WAV が開始サンプルつきで `chunks` に入り、`omissions` に入らないこと。WAV のファイルを消すと、どちらでも `lossCertain` が真で、`omissions` の理由が `missing_file` の 1 つになること。その連番が最後の Chunk なら、どちらでも連結した録音が `unknownLengthLoss` で作られず、目録の `totalSamplesIsPartial` が真になり、後に開始位置の分かる Chunk があれば作られること。直後の連番の開始が WAV の終わりより後なら、その区間だけが `omissions`（理由 `lost_unsaved`）と連結した録音の `ICMT`（`reason=unsaved`）に 1 件入り、`lossCertain` は偽のままで、間がなければどちらにも入らないこと（確定の前後で同じ）。印のある記録が [0, 100)・WAV が [0, 120) の連番 0 と、150 から始まる連番 1 と、300 から始まる連番 2 の会議を例外確定し、連番 1 の WAV とハッシュの記録を消して DB を作り直すと（連番 1 の行がなくなる）、`omissions` と `ICMT` に、連番 0 の [120, 150)（`lost_unsaved`・`unsaved`）と連番 1 の [150, 300)（`missing_sequence`・`missing`）が別の項目で入り、`totalSamplesIsPartial` が偽であること。連番 2 がない会議で同じことをすると、連番 0 の [120, 150) が `omissions` に残り、連結した録音が `unknownLengthLoss` で作られず、`totalSamplesIsPartial` が真であること。印のある記録が [0, 100)・同じ連番の WAV が [150, 200) なら、`omissions` と `ICMT` に [0, 100) と [100, 150) が別の項目で入ること（確定の前後で同じ）。印のある記録が [0, 100)・同じ連番の WAV が [0, 60) で、その連番が最後の Chunk なら、`omissions` に [60, 100) が `lost_unsaved` で入り（`unverifiedUnsaved` には入らない）、連結した録音が `unknownLengthLoss` で作られず、`totalSamplesIsPartial` が真になること。WAV のファイルがない場合・行がない場合・WAV が [50, 200) の場合も、最後の Chunk なら作られず真になること。直後の連番が 150 から始まれば、連結した録音が作られ、`omissions` と `ICMT` に [60, 150) が 1 項目で入り、`totalSamplesIsPartial` が偽であること。WAV を [20, 60) に変えると、[0, 20) と [60, 150) の 2 項目になり、[100, 150) が単独の項目でも入らないこと（確定の前後で同じ）。印のある記録と WAV が連番 0 の [0, 100) で、連番 1 が欠番、連番 2 が 300 から始まるなら、`omissions` が連番 1 の 1 項目（開始 100・サンプル数 200・`missing_sequence`）だけ、`ICMT` の欠落の項目が `seq=000001 start=100 samples=200 reason=missing` だけになり、連番 0 が `chunks` と `unverifiedUnsaved` に入って `lossCertain` が偽で（連番 0 の末尾を含みうる区間を、連番 0 の確かな欠落にしない）、連結した録音が無音 200 サンプルを 1 回だけ補って作られ、`totalSamplesIsPartial` が偽であること。WAV だけを [0, 60) に変えると、`omissions` と `ICMT` に連番 0 の [60, 100)（`lost_unsaved`・`unsaved`）と連番 1 の [100, 300) が別の項目で入ること。開始位置の分かる行が元の範囲の外にはみ出す連番（storage.md §9 の `inconsistent`。ハッシュは一致する）: 記録が [50, 150)・WAV が [0, 100) なら、`omissions` と `ICMT` に [0, 100)（`invalid_header`）と [100, 150)（`lost_unsaved`・`unsaved`）が別の項目で入り、`unverifiedUnsaved` が空であること。WAV が [0, 200) なら [0, 200) の 1 項目だけであること。WAV が [0, 30) なら [0, 30) と [30, 150) の 2 項目であること。記録に印 `originalEndUnconfirmed` がある WAV [0, 100) の会議では、最後の Chunk なら連結した録音が `unknownLengthLoss` で作られず `totalSamplesIsPartial` が真、直後の連番が 180 から始まれば後の項目が [100, 180) で、作られて偽であること（印がなければ、最後の Chunk でも作られる）。どれも確定待ちと、例外確定して未保存の記録を消した後（DB を作り直した後も）で同じで、印のない記録では最後の Chunk でも連結した録音が作られること | FR-EXP-01 |
| 23 | 文字起こしの書き出しと Chunk の傷み（結合） | ハッシュが合わない Chunk がある会議で、文字起こしの書き出しが Chunk を読まず、`export_integrity_warning` も続けるかの確認も出さずに完了すること。版のファイルを変えると拒否されること | FR-EXP-02、SEC-INT-03 |
| 18 | 古い応答（単体） | 前の書き出し ID の進み具合・完了が、`ExportStore` に捨てられること | TST-GEN-05 |
| 24 | 開始位置が分かっている検証できない Chunk（結合） | ヘッダの検証に通り、開始位置が分かっていてハッシュの記録がない・読めない Chunk がある会議で、録音一式と連結した録音のどちらでも、手順 6 でハッシュが合わない Chunk とは別の件数で示され（問題 `export_unverified_audio`。`export_integrity_warning` とは別の 3 点と選択）、選ぶまで作成が始まらないこと（`unknownChunkPosition` にならないこと）。録音一式で含めると選べば `chunks` に開始サンプル（数値）・`sha256` `null`・`unverified` で載って `omissions` に入らず、含めないと選べば（既定）ZIP に入らず `omissions` に開始サンプル・サンプル数（数値）・理由 `unverified` で入ること。連結した録音で含めると選べばその位置に音声が入り `ICMT` に `MinutesMobile unverified:` の項目とファイル名の `_unverified` が付き（欠落もハッシュの不一致もない会議でも `LIST` チャンクが付くこと）、含めないと選べばその範囲が無音で補われ `MinutesMobile loss:` の項目（理由 `unverified`）が入ること。ハッシュが合わない Chunk が同時にある場合も、2 つの件数と選択が分かれていること | FR-EXP-01、SEC-INT-01 |
| 25 | 検証の後の変化（結合） | 手順 5 の後・手順 8 の前に Chunk を 1 バイト変える（読み取りを差し替えて順序を決める）。録音一式では中止されず、目録のその Chunk の `changedDuringExport` が `true`・検証の結果が手順 5 のまま（`verified`。含めると選んだハッシュの記録がない Chunk を変えた場合は `unverified` のまま）・`exportedSHA256` が ZIP に入れたバイト列の値になり、共有シートの前に問題 `export_changed_during_export` で件数が示され、選ぶまで共有シートが出ないこと。共有すると選べば共有シートが出て、共有しないと選べば `cancelled` になり一時ファイルが残らないこと。連結した録音では `storage` の `verification_mismatch` で共有されずに一時ファイルが消え、やり直しを選べること。変えなければ何も尋ねず、続けると選んだハッシュが合わない Chunk・含めると選んだハッシュの記録がない Chunk も、検証のときから変わらない限り改めて尋ねないこと。ヘッダを壊す変更では、録音一式・連結した録音のどちらも、そのバイト列を書く前に `storage` の `verification_mismatch` で中止され、`changedDuringExport` の印つきでも ZIP に入らず、一時ファイルが残らないこと。長さだけを変える（末尾にバイトを足す・切り詰める）変更でも、その Chunk を読む前に同じく中止され、見積もりを超えて書かないこと。大きさの確認の後・2 回目の読みの途中で末尾にバイトを足す・切り詰める（読み取りを差し替えて順序を決める）と、どちらも中止され、その Chunk について「44 + サンプル数 × 2」より多くは書かれず、一時ファイルが残らないこと（読む前の中止と違い、その Chunk の途中までのバイト列がすでに書かれていてよい）。ハッシュが合わない Chunk（続けると選んだもの）を、検証の後に保存時のバイト列へ戻すと、`changedDuringExport` が `true`・検証の結果が `hash_mismatch` のまま・`exportedSHA256` が `sha256` と同じ値になること。含めると選んだハッシュの記録がない Chunk では、1 回目の値を控えても、目録の `sha256` が `null` のままで、ハッシュの記録のファイルが作られないこと | SEC-INT-01 |
| 19 | UI テスト: 警告 | 警告を了承しないと、共有シートが出ないこと | FR-EXP-03 |
| 26 | 解消していない割り込みの記録（結合） | 確定待ちの会議の保存の actor に、空白区間のない割り込みの記録（印があり、排出の完了の位置より後に保存済みの Chunk がある。[recording.md](recording.md) §5.4 のⓓ-2）を置いて録音一式を書き出す。目録の `unresolvedInterruptions` にその記録が位置（排出の完了の位置）・事象時刻・理由で 1 件入り、`gaps` には入らず、長さの欄がないこと。印のない記録は `position` が省かれずに `null` として現れること。対応する空白区間が保存の actor の状態にある記録（空白区間の永続化を待つ記録・再構築の空白区間への関連付けを待つ記録）は入らず、空白区間として `gaps` に 1 つだけ入ること。連結した録音は、記録のない会議と同じサンプル数・同じバイト列で作られること。再構築の空白区間への関連付けを待つ記録（関連付けの③の前）は `gaps` のその空白区間に識別子・理由・事象時刻が入り、関連付けの後（記録を除いた後）の書き出しでも同じ値が入ること。閉じていない再構築の空白区間を待つ記録（[recording.md](recording.md) §5.4 のⓑで残したもの）は `unresolvedInterruptions` に入り、その空白区間は `gaps` に長さ `null`・識別子なしで 1 つだけ入ること。文字起こしの書き出し: 記録が残った `finalized` の会議（照合 g の不整合）で文字起こしの版があれば、位置のある記録はその位置の会議時刻に、位置のない記録は冒頭の後に、§8 の「解消していない割り込み」の行が入り、その後に始まる時刻のある行の時刻に §8 の正確でない時刻の印が付くこと（同じサンプル位置に空白区間がなければ、位置のある記録の行そのものとそれより前の行には付かず、位置のない記録があれば時刻のあるすべての行に付く）。冒頭の「長さ」の直後に §8 の添え書きが 1 回だけ入ること（位置のある記録と位置のない記録が両方あっても 1 回。テキストと Markdown の両方）。記録がなく、長さが `null` の途中の空白区間がある会議（長さが分からない中断を承認して記録を除いた後の会議）の文字起こしの書き出しは、「解消していない割り込み」の行と記録の添え書きはないが、その空白区間より後に始まる時刻のある行に §8 の正確でない時刻の印が付き、冒頭の「長さ」の直後に `（途中の中断の長さは不明）` が付くこと（テキストと Markdown の両方）。記録も、長さが `null` の空白区間も、印 `endIsArrivalBound` のある空白区間もない会議の文字起こしの書き出しだけが、行も印も添え書きもなく、それまでと同じバイト列になること | FR-EXP-01・02 |

### 10.2 差し替え

| 部品 | 内容 |
| --- | --- |
| `TemporaryDirectory`・`FaultInjectingFileSystem`・`FixedFreeSpace` | 保存ルート・書き込みの失敗・空き容量（[storage.md](storage.md) §12.2） |
| `SequentialIDGenerator` | 書き出し ID を決定的にする |
| 大きな入力 | 上限の判定（`ZIPFormat.fits`）は、大きさの値だけを渡して確かめる。実際に数百 MB を書かない |
| 共有シート | 自動テストの対象にしない。入口（警告）と後始末（`finish`）を、`ExportStore` の単体テストと UI テストで押さえる |

### 10.3 実装前に確かめたこと（2026-11-16）

| 項目 | 結果 |
| --- | --- |
| ビルド（Mac） | `MinutesDomain/Export/` と `ArchiveWriter` が、Swift 6.4.2・Swift 6 言語モード・警告をエラーとして扱う設定でビルドできた（2026-11-29 に足した `ExportManifest`・`ExportManifest.Omission` の `encode(to:)` はビルドしていない） |
| ビルド（iOS） | `ActivityShareSheet`・`ShareItem` を、iOS 27.2 SDK に対してビルドできた（`UIActivityItemsConfiguration` に包む形は 2026-11-29 に変えた版で、型の検査だけを行った。§10.4） |
| テスト | 書き出しに関わる 9 件が通った（ZIP のヘッダ、上限、ファイル名、連結の計画 2 件、文字起こしの書式、WAV のバイト列、CRC-32、アーカイブの書き込み）。一時の Package の全体では 87 件 |
| ZIP の展開 | 2 つのエントリ（目録と 1 つの WAV）を持つアーカイブを作り、macOS の `/usr/bin/unzip` で展開できた。展開したファイルの内容は、元と一致した。同じ入力から 2 回作ったアーカイブは、同じバイト列だった |
| CRC-32 | zlib の `crc32` が、既知の値（`123456789` → `CBF43926`）を返した |
| ファイル名 | `../../etc/passwd` → `etcpasswd`、`nul.txt` → `_nul.txt`、`COM10` → そのまま、空・`...`・`/` → `会議`、「あ」× 100 → 26 文字（78 バイト）を確かめた |
| 整形・静的解析 | SwiftFormat 0.64.7 で整形済み。SwiftLint 0.65.1 は、複数行の配列の末尾カンマ（[architecture.md](architecture.md) §11.2 の既知の食い違い）を除いて違反なし |

**設計・実装時の注意点:**

- 書き出しの試験でも、テストごとの一時ディレクトリを保存ルートとして使う。
- ZIP の試験は、バイト配置（単体）と、展開できること（結合）の両方を行う。片方だけにしない。
- 共有先への受け渡しは、実機で確かめる（§10.4）。

### 10.4 シミュレータ・自動テストで確かめられないこと

| 事項 | 自動テストでの扱い | 手動・実機での確認 |
| --- | --- | --- |
| 自作の ZIP が、Windows と iOS の標準機能でも展開できる | macOS の `unzip` で確かめる | Windows のエクスプローラーと、iOS の「ファイル」アプリで展開する（リリース前） |
| 共有シートの完了・取り消しが届く | `onFinish` から後始末までを単体で確かめる | 実機で、保存・AirDrop・取り消しのそれぞれの後に、`tmp/export/` が空であること |
| 大きなファイル（120 分の録音一式は約 220 MiB）を、共有先が受け取れる | — | 実機（TST-DEV-09 と合わせて） |
| メモリ上のデータ・一時ファイルを `UIActivityItemsConfiguration` に包んで渡したとき、共有先が受け取れ、完了・取り消しの通知が届く | `ShareItem` のビルドだけ | 実機で、容量を埋めた状態から緊急書き出しを行い、受け取れる共有先を記録する（TST-DEV-06 と合わせて） |

---

## 11. 要件 ID ↔ テストの対応表

満たす要件: TST-GEN-03 ／ 決定: UD-06

状態はすべて「未実装」である（実装の作業で、テスト名と状態を書き換える）。

| 要件 | テスト（Suite / 表示名の先頭） | 置き場所 | 状態 |
| --- | --- | --- | --- |
| FR-EXP-01 | 書き出しの純粋ロジック / FR-EXP-01 ZIP のヘッダは…、FR-EXP-01 4 GiB 以上・65,535 件以上になる…、FR-EXP-01 連結した録音は…、FR-EXP-01 長さの分からない欠落… | MinutesDomainTests | 未実装 |
| FR-EXP-01 | アーカイブの書き込み / FR-EXP-01 CRC-32 は既知の値と一致する、FR-EXP-01 作ったアーカイブは… | MinutesStorageTests | 未実装 |
| FR-EXP-01、SEC-INT-01 | 書き出しの手順 / FR-EXP-01 目録が会議の内容と一致する、SEC-INT-01 ハッシュが合わない Chunk は警告と印が付く、FR-EXP-01 開始位置が分かっている検証できない Chunk は別に選ばせる、SEC-INT-01 検証の後に変わった Chunk は目録に印が付き共有を選ばせる | MinutesStorageTests | 未実装 |
| FR-EXP-02 | 書き出しの純粋ロジック / FR-EXP-02 文字起こしの行頭の時刻と…。文字起こしの形式 / FR-EXP-02 空白区間・失敗区間・例外確定を含む版から… | MinutesDomainTests | 未実装 |
| FR-EXP-03 | UI: FR-EXP-03 警告を了承しないと共有シートが出ない | MinutesMobileUITests | 未実装 |
| FR-EXP-04、TST-SAV-04 | 書き出しの純粋ロジック / FR-EXP-04 メモリ上の PCM から作った WAV は…。緊急書き出し / TST-SAV-04 メモリにしかない Chunk を書き出せ、保持が解放されない | MinutesDomainTests・MinutesApplicationTests | 未実装 |
| SEC-INP-02、TST-SEC-06 | 書き出しの純粋ロジック / TST-SEC-06 タイトルから作るファイル名は… | MinutesDomainTests | 未実装 |
| SEC-DAT-06 | 書き出しの手順 / SEC-DAT-06 完了・取り消し・失敗・中止のどれでも一時ファイルが残らない | MinutesStorageTests | 未実装 |
| SEC-DAT-05、TST-SEC-05 | 削除 / TST-SEC-05 書き出し中の会議を削除すると、中止の後に一時ファイルが消える（[storage.md](storage.md) §13 と対） | MinutesStorageTests | 未実装 |
| SEC-INT-03 | 書き出しの手順 / SEC-INT-03 照合に通らない版は書き出さない（[transcription.md](transcription.md) §12 の TST-SEC-11 と対） | MinutesStorageTests | 未実装 |
| TST-GEN-05 | 書き出しの Store / TST-GEN-05 前の書き出し ID の応答は捨てられる | MinutesMobileTests | 未実装 |
| SEC-NET-01 | 通信ゼロの試験の対象に、書き出しまでを含める（[architecture.md](architecture.md) §13.1 の 15） | MinutesMobileTests | 未実装 |
| FR-EXP-01・04 | 手動・実機での確認（§10.4） | 実機 | 未実施 |

---

## 12. 基本設計の申し送りの解決

満たす要件: NFR-MNT-04

基本設計 [export.md](../02-basic-design/export.md) §12 の 6 項目。

| 申し送り | 解決 | 節 |
| --- | --- | --- |
| ZIP の各ヘッダのバイト配置（Minutes `src/export/zip.ts` を基準にする） | ローカルファイルヘッダ（30 バイト）・中央ディレクトリのヘッダ（46 バイト）・終端（22 バイト）の配置を表にし、`ZIPFormat` として実装した。参照元が手元にないため、公開の仕様から起こし、OS 標準の機能で展開できることを確かめた | §4.1 |
| 目録の項目と形式の版 | `ExportManifest`（形式の版 1）。入れた Chunk・入れていない区間・空白区間・経路・確定方式・停止の記録 | §4.2 |
| 書き出しの開始時のスナップショット（保存済みの Chunk の一覧・未保存の記録・空白区間・欠落の記録・会議のメタデータを、保存の actor の中断点を含まない 1 つのメソッドの中で、DB を読まずに actor のメモリ上の状態から取得する問い合わせ）の型と、これらの値を actor のメモリ上に持つ形・書き込みの前に状態へ反映する順序、書き出しの途中の保存の再試行の成功がスナップショットを変えないことの保証の方法（§2・§4.1） | 型は `ExportSnapshot`（`ExportSource.exportSnapshot(of:)`）。`MeetingStore` が会議ごとの `MeetingState`（値型）を持ち、どの変更も同じ同期のメソッドの中で状態を先に更新してから書き込みを発行する。スナップショットは `await` のないメソッドで作る値型の写しで、後の再試行の成功を見ない | §3.4 |
| 共有シートを包む部品と、完了の受け取り方 | `ActivityShareSheet`。`completionWithItemsHandler` で完了と取り消しを受け取り、後始末へつなぐ | §3.3 |
| メモリ上のデータを直接渡す経路の実装 | `ShareItem.data`: `NSItemProvider` にデータの種類と中身を登録して、共有シートの項目にする。緊急書き出しは事前の空き容量の確認をせず、一時のディレクトリ・ファイルを作れなければこの経路へ移る | §3.1・§7 |
| 連結した録音の注記（不一致・補った欠落区間・含めた検証できない Chunk）の `LIST`（`INFO`）チャンクのバイト配置（`ICMT` の終端の NUL と、偶数長にするための詰め物を含む。詰め物の 1 バイトで総サンプル数の上限が変わるため、上限の判定と同じ計算にする） | `WAVAnnotation.listChunk(comment:)`。`data` の後ろに `LIST`・大きさ・`INFO`・`ICMT`・大きさ（本文 + NUL）・本文・NUL・詰め物（奇数のときだけ 1 バイト）。上限は `WAVAnnotation.fits` で、注記の長さ（詰め物を含む）を足して判定する | §2 |

---

## 13. 断定しない事項・確かめていない事項

満たす要件: FR-EXP-01・04、SEC-DAT-06 ／ 制約: CON-02

| 事項 | 状態 | 確かめる時期・方法 |
| --- | --- | --- |
| 自作の ZIP が、どの環境でも展開できる | macOS の `unzip` でだけ確かめた | Windows と iOS の標準機能で展開する（§10.4） |
| ZIP のバイト配置が、Minutes `src/export/zip.ts` と一致する | 参照元が手元にないため、照合していない。公開の仕様に従っている | 参照元を見られるようになったら、差を確かめる（差があっても、展開できることを優先する） |
| 共有シートの完了が、必ず届く | アプリが終了すると届かない | 次の起動での削除（§6） |
| 大きなファイルを、共有先が受け取れる | 共有先のアプリによる | 連結した録音とアーカイブの両方を用意する。実機で確かめる |
| メモリ上のデータ（`NSItemProvider`）を、共有先が受け取れる | ビルドだけを確かめた。共有先によっては、ファイルを要求する | 実機で確かめ、受け取れない共有先があれば画面に示す |
| 共有シートが、SwiftUI のシートの中から正しく出る | 確かめていない | 書き出しの実装 |
| 120 分の録音一式を作るのにかかる時間 | 測っていない | 書き出しの実装（進み具合を表示する） |
| Markdown のエスケープの対象の文字が、十分である | 一般的な記法の文字を対象にした。表示するアプリの方言による | 書き出した Markdown を、代表的なアプリで開いて確かめる |
| 連結した録音の上限（4 GiB 未満。約 37 時間分） | 実用上は届かない | — |
| 2026-11-27〜12-28 に変えた・足したコード片（12-28 に説明だけを変えた `ConcatenationPlan.make`・`ExportManifest.UnverifiedUnsaved`・`ExportSnapshot.unsaved`、12-22 に足した §4.2 の `ExportManifest.UnverifiedUnsaved`（`lossCertain` を含む。12-23・12-26・12-27 に `lossCertain`、12-26・12-27 に `sampleCount`、12-26 に `OmissionReason.lostUnsaved` の説明だけを変えた）と `unverifiedUnsaved` の欄（位置を確かめられない未保存の記録）、12-19 に変えた §8 の `TranscriptLine`（`inexactMarker` と `stamp(milliseconds:inexact:)`。正確でない時刻の印）、12-13 に変えた §3.4 の `ExportSnapshot.unresolvedInterruptions` の定義（待つ再構築の空白区間が開いたままの記録も入れる）、12-12 に足した §3.4 の `ExportSnapshot.unresolvedInterruptions` と §4.2 の `ExportManifest.UnresolvedInterruption`（`init(position:eventAt:reason:)`・`init(from:)`・`encode(to:)`）・`unresolvedInterruptions`・`UnknownLengthLoss`・`unknownLengthLosses`、12-03 に変えた §4.2 の `ExportManifest.Omission.init(from:)` の `startSample`・`sampleCount` の欄を必須にした復号、12-05 に足し 12-06 に `ExportManifest.Chunk.changedDuringExport`（検証の結果とは別の欄。`Verification` の場合分けからは外した）へ移した §4.2 の途中で変わった印、12-01 に変えた §2 の `ConcatenationPlan.make` の `hasUnknownPositionChunk` と、§4.2 の `ExportManifest.Omission` の連番の範囲・連番ごとの理由・`init?`・`init(from:)`・`OmissionReason.unverified`、§4.2 の `ExportManifest.stop`（11-30）、§2 の `WAVAnnotation`、§3.4 の `ExportSnapshot`・`ExportSource`、§4.2 の `ExportManifest.Chunk` の `startSample`・`sha256` の省略可能化と `encode(to:)`・`Verification.unverified`、§8 の `MarkdownEscaper` のスカラーでの比較）がビルドできる | ビルドしていない（§10.3 の確認は、それより前の版のもの） | 書き出しの実装の最初にビルドとテストで確かめ、本書を直す |

---

## 14. 出典

満たす要件: —（出典の一覧。満たす要件はない）

確認日 2026-11-16。

- iOS 27.2 SDK の `zlib.h`（zlib 1.2.12 の `crc32`）、`UIActivityViewController.h`（`completionWithItemsHandler`）、`NSItemProvider.h`（データの種類と中身の登録・`suggestedName`）
- Xcode 27.2（27B52）・Swift 6.4.2 の `swift build`・`swift test`・`xcodebuild`（一時の Package で実行。§10.3 の結果はこの実行による）
- macOS 27.2 の `/usr/bin/unzip`（作ったアーカイブの展開の確認）
- ZIP の形式の仕様: [PKWARE: APPNOTE.TXT - .ZIP File Format Specification](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT)（版 6.3.10、2022-11-01 改訂。確認日 2026-11-27。ローカルファイルヘッダ（4.3.7）・中央ディレクトリ（4.3.12）・終端（4.3.16）の節があることを確かめた）。§4.1 のバイト配置は、この仕様の無圧縮・単一ディスク・ZIP64 なしの形である。§4.1 の表と仕様のバイト単位の照合はしておらず、**配置の正しさは、OS 標準の `unzip` で検査・展開できたことで確かめた**
- **出典の URL について（確認日 2026-11-27）:** 上の SDK のヘッダ・`.swiftinterface` は、Xcode に同梱されたローカルのファイルで、公開の URL はない。版の根拠は、SDK の版（iOS 27.2）は `xcodebuild -showsdks`、Xcode 27.2（27B52）は `xcodebuild -version`、Swift 6.4.2 は `swift --version`、各 API の対応 OS は SDK の宣言（`@available`・`API_AVAILABLE`）で確かめたものである（[dev-environment.md](dev-environment.md) §2）。Apple の文書のページは、本文が JavaScript で描かれ、対応 OS の記述を取得できないので、版の根拠にしない
- Minutes `src/export/zip.ts`、`docs/design-local-phase1.md` §3.4・§4.5（別リポジトリ・読み取り専用。本作業では参照できず、基本設計の記述に基づいた）
