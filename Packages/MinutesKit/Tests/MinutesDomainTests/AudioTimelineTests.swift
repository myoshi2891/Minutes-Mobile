import MinutesDomain
import Testing

@Suite("時間軸（INV-08）")
struct AudioTimelineTests {
    /// 区間のどちらの端の時刻を求めるか
    enum Edge: Sendable {
        case start
        case end
    }

    /// 10 秒の位置（サンプル 160,000）に 120 秒の空白（architecture.md §4 の表）
    static let gapAt10s = RecordingGap(position: 160_000, durationMs: 120_000)
    /// 20 秒の位置（サンプル 320,000）に 60 秒の空白
    static let gapAt20s = RecordingGap(position: 320_000, durationMs: 60000)
    /// 30 秒の位置（サンプル 480,000）に長さが分からない空白（割り込み中に終了した会議の末尾）
    static let unknownGapAt30s = RecordingGap(position: 480_000, durationMs: nil)

    static func time(_ edge: Edge, of timeline: AudioTimeline, sample: Int64) -> Int64 {
        switch edge {
        case .start:
            timeline.startTimeMs(ofSample: sample)
        case .end:
            timeline.endTimeMs(ofSample: sample)
        }
    }

    @Test(
        "TST-AUD-06 空白の直前で終わる区間には空白を足さず、再開後のサンプルを含む区間には足す（FR-REC-04・INV-08）",
        arguments: [
            (Edge.end, Int64(160_000), Int64(10000)),
            (Edge.start, 160_000, 130_000),
            (Edge.start, 159_999, 9999),
            (Edge.end, 160_001, 130_000),
        ],
    )
    func boundaryAroundGap(edge: Edge, sample: Int64, expectedMs: Int64) {
        // Arrange
        let timeline = AudioTimeline(gaps: [Self.gapAt10s])
        // Act
        let timeMs = Self.time(edge, of: timeline, sample: sample)
        // Assert
        #expect(timeMs == expectedMs)
    }

    @Test(
        "TST-AUD-06 空白が 2 つあれば、位置の前後で足す空白が変わる（FR-REC-04・INV-08）",
        arguments: [
            (Edge.start, Int64(320_000), Int64(200_000)),
            (Edge.end, 320_000, 140_000),
            (Edge.start, 240_000, 135_000),
            (Edge.end, 320_001, 200_000),
        ],
    )
    func twoGaps(edge: Edge, sample: Int64, expectedMs: Int64) {
        // Arrange
        let timeline = AudioTimeline(gaps: [Self.gapAt10s, Self.gapAt20s])
        // Act
        let timeMs = Self.time(edge, of: timeline, sample: sample)
        // Assert
        #expect(timeMs == expectedMs)
    }

    @Test("TST-AUD-06 空白は位置の昇順に並べて持つ（FR-REC-04）")
    func sortsGapsByPosition() {
        // Arrange と Act
        let timeline = AudioTimeline(gaps: [Self.gapAt20s, Self.gapAt10s])
        // Assert
        #expect(timeline.gaps.map(\.position) == [160_000, 320_000])
    }

    @Test(
        "TST-AUD-06 長さが不明な空白は 0 ms として数え、前の時刻を変えない（FR-REC-04・INV-08）",
        arguments: [
            (Edge.start, Int64(480_000), Int64(150_000)),
            (Edge.end, 480_001, 150_000),
            (Edge.start, 160_000, 130_000),
        ],
    )
    func unknownLengthGap(edge: Edge, sample: Int64, expectedMs: Int64) {
        // Arrange
        let timeline = AudioTimeline(gaps: [Self.gapAt10s, Self.unknownGapAt30s])
        // Act
        let timeMs = Self.time(edge, of: timeline, sample: sample)
        // Assert
        #expect(timeMs == expectedMs)
    }

    @Test(
        "FR-REC-06 経過時間は累積サンプル数と閉じた空白の合計だけで決まる（INV-08）",
        arguments: [
            (Int64(0), Int64(0), Int64(0)),
            (15, 0, 0),
            (16, 0, 1),
            (160_000, 120_000, 130_000),
        ],
    )
    func elapsedTime(totalSamples: Int64, closedGapTotalMs: Int64, expectedMs: Int64) {
        // Arrange は引数で与える
        // Act
        let elapsedMs = AudioTimeline.elapsedMs(totalSamples: totalSamples, closedGapTotalMs: closedGapTotalMs)
        // Assert
        #expect(elapsedMs == expectedMs)
    }
}
