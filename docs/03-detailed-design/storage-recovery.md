# MinutesMobile 詳細設計書 ── 保存・確定・復旧（起動時の復旧の純粋関数のコード片）

| 項目 | 内容 |
| --- | --- |
| 版 | 1.0（初版・実装前） |
| 作成日 | 2026-12-20（[storage.md](storage.md) §9 から移した） |
| 満たす要件 ID | FR-RCV-01・02、FR-SAV-05、INV-10 |
| 位置づけ | [storage.md](storage.md) の分冊。本文が 2,000 行の上限（[../README.md](../README.md) §2）を超えないよう、起動時の復旧（storage.md §9）の純粋関数のうち、書きかけの救済の計画（§1）と未保存の記録の突き合わせ（§2）のコード片だけを置く。設計の説明（計画ごとの処理・照合の手順・欠落の扱い）・セキュリティ・テスト観点・要件 ID ↔ テストの対応表・申し送りの解決・断定しない事項は storage.md（§9・§11〜§15）に残す（分冊には求めない。[../README.md](../README.md) §2） |

**§1 のコード片は、storage.md から移したときに中身を変えていない。** §2 のコード片は、移す前の 2026-12-20 に、突き合わせの相手を `Salvaged` で受け、開始位置が不明な WAV を `positionUnverified` にする形に変え、2026-12-26 に `none` の説明だけを変え、2026-12-28 に `compare` が印 `originalEndUnconfirmed` を受け取る形にして `coveredEndUnconfirmed` を足し、同日にその説明だけを改め、`lost` に確かめられない区間 `unconfirmed` を足した（実装の型・テストとしてはビルドしていない。storage.md §15 の表）。実ファイルはまだないので、照合の印（`<!-- file: -->`）は付けていない。実装の作業で印を付ける（[README.md](README.md) §3）。

---

## 1. 書きかけファイルの救済の計画（`PartSalvage`）

満たす要件: FR-RCV-02 ／ 決定: BD-STO-08

説明（計画ごとの処理）は [storage.md](storage.md) §9 の「書きかけの救済」。

```swift
/// 書きかけファイルの救済の計画（FR-RCV-02）
public enum PartSalvage: Equatable, Sendable {
    /// truncatedSize まで切り詰め、ヘッダを書き直して Chunk にする
    case salvage(sampleCount: Int, truncatedSize: Int64)
    /// 0 サンプル・ヘッダより短い・Chunk の上限を超える。削除せず隔離する
    case quarantine

    public static func plan(fileSize: Int64) -> PartSalvage {
        let header = Int64(AudioConstants.wavHeaderBytes)
        let samples = (fileSize - header) / Int64(AudioConstants.bytesPerSample)
        guard fileSize > header, samples >= 1, samples <= Int64(AudioConstants.chunkSamples) else { return .quarantine }
        let truncatedSize = header + samples * Int64(AudioConstants.bytesPerSample)
        return .salvage(sampleCount: Int(samples), truncatedSize: truncatedSize)
    }
}
```

---

## 2. 未保存の記録の突き合わせ（`UnsavedReconcile`）

満たす要件: FR-SAV-05、FR-RCV-01、INV-10 ／ 決定: BD-STO-08

説明（照合の手順と、結果ごとの記録・Barrier の扱い）は [storage.md](storage.md) §9 の「未保存の記録」。

```swift
/// 未保存の記録と、救済した WAV の突き合わせの結果（基本設計 §8）
public enum UnsavedReconcile: Equatable, Sendable {
    /// 突き合わせる同じ連番の登録済みの WAV
    public enum Salvaged: Equatable, Sendable {
        /// 登録済みの WAV がない（救済できなかった。audio_chunks に行があっても、ファイルがない missing の行を含む）
        case none
        /// 開始サンプルの分かる WAV（audio_chunks.start_sample とサンプル数）
        case positioned(SampleRange)
        /// 開始位置が不明な WAV（start_sample が NULL。§4.4 の seal と照合 d が登録する）。サンプル数だけが分かる
        case unpositioned(sampleCount: Int64)
    }

    /// 救済済みの範囲が元の範囲と一致した。記録を消してよい（元の範囲の終わりが確かめられている記録だけ）
    case fullySalvaged
    /// 分かっている元の範囲はすべて WAV にあるが、元の範囲の終わりが確かめられていない（originalEndUnconfirmed）。元の Chunk の
    /// 全体が WAV にあることは確かめられないので、記録を残し、承認なしに確定しない（lostUnsaved として渡す。storage.md §9 の未保存の記録の手順 3）
    case coveredEndUnconfirmed
    /// 足りない分が欠落として残る（元の範囲 − 救済した WAV の範囲。前後の 2 つになりうる。救済できなかった場合は元の範囲の全体）。
    /// 元の範囲の外は欠落に入れない。unconfirmed は、終わりが確かめられていない元の範囲の終わりから、それより後に始まる WAV の
    /// 開始までの区間（元の Chunk がそこまで続いていたかを確かめられない）で、欠落とは別に渡す。ほかの場合は nil
    case lost([SampleRange], unconfirmed: SampleRange?)
    /// 同じ連番の WAV は残っているが、元の範囲のどこにあるかを確かめられない（開始位置が不明な WAV）。WAV を元の範囲の
    /// どこにも置かないので、救済できなかったサンプルの範囲も決めない。unrecovered は元の範囲のサンプル数 − WAV のサンプル数
    /// （終わりが確かめられていない記録より WAV が長ければ 0）
    case positionUnverified(unrecovered: Int64)
    /// 救済した WAV が元の範囲の外にはみ出す。記録と合わないので invalid にする（終わりが確かめられていない記録では、終わりの側は見ない）
    case inconsistent

    /// 毎回、元の範囲と救済した WAV の範囲（開始と終わりの位置）から求める（前回求めた欠落から差し引かない）。
    /// WAV がなければ元の範囲の全体を欠落とする。開始位置が不明な WAV は、元の範囲の開始（再試行の位置）に置かずに、
    /// サンプル数だけで比べる（元の範囲より長ければ収まらないので inconsistent）。originalEndUnconfirmed（UnsavedChunkRecord の印）が
    /// true なら、元の範囲の終わりとサンプル数は下限なので、WAV がそれを越えることは不整合にしない（開始の側の検査は同じ）
    public static func compare(original: SampleRange, originalEndUnconfirmed: Bool, salvaged: Salvaged) -> UnsavedReconcile {
        let wav: SampleRange
        switch salvaged {
        case .none:
            return .lost([original], unconfirmed: nil)
        case let .unpositioned(sampleCount):
            guard originalEndUnconfirmed || sampleCount <= original.count else { return .inconsistent }
            return .positionUnverified(unrecovered: max(0, original.count - sampleCount))
        case let .positioned(range):
            wav = range
        }
        let originalEnd = original.start + original.count
        let wavEnd = wav.start + wav.count
        guard wav.start >= original.start, originalEndUnconfirmed || wavEnd <= originalEnd else { return .inconsistent }
        // 欠落は元の範囲の中だけ。WAV が確かめられていない終わりを越えたら、後ろの欠落は 0（負の長さにして落とさない）
        let rest = [
            SampleRange(start: original.start, count: min(wav.start, originalEnd) - original.start),
            SampleRange(start: wavEnd, count: max(0, originalEnd - wavEnd)),
        ].compactMap(\.self).filter { $0.count > 0 }
        let unconfirmed = wav.start > originalEnd ? SampleRange(start: originalEnd, count: wav.start - originalEnd) : nil
        guard rest.isEmpty else { return .lost(rest, unconfirmed: unconfirmed) }
        return originalEndUnconfirmed ? .coveredEndUnconfirmed : .fullySalvaged
    }
}
```
