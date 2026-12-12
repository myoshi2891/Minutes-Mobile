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
