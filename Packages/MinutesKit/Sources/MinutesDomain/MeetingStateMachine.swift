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
