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
