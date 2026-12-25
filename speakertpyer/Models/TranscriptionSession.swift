//
//  TranscriptionSession.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//

import Foundation

enum PendingAction {
    case createEvent(LLMEventResponse)
    case createReminder(LLMReminderResponse)
}

struct ErrorContext {
    let transcript: String
    let selectedText: String?
    let appContext: AppContext
}

/// 錯誤可以在哪裡修好；膠囊依此顯示「開啟設定」按鈕
enum ErrorRecovery: Equatable {
    /// 設定 → AI 引擎
    case apiKey
    /// 設定 → 一般（語音辨識引擎、Whisper Key、離線模型）
    case speechEngine
    /// 系統設定 → 麥克風權限
    case microphone
}

/// 沒有開啟「輸入前先預覽」卻進入預覽時，說明原因
enum PreviewReason: Equatable {
    case targetChanged
    case terminal
}

@Observable
class TranscriptionSession {
    enum State: Equatable {
        case idle
        case listening
        case recording
        case processing
        case done
        case previewing
        case confirming(remaining: Int)
        case error(String)
    }

    var state: State = .idle
    var rawTranscript: String = ""
    var processedText: String = ""
    var appContext: AppContext = .empty
    var pendingAction: PendingAction?
    var startTime: Date?
    var endTime: Date?
    var audioLevel: Float = 0.0
    var smartSendCancelled: Bool = false
    var lastErrorContext: ErrorContext?
    var errorRecovery: ErrorRecovery?
    var previewReason: PreviewReason?
    /// 預覽逾時自動處理的時間點（文字＝自動輸入、行事曆/提醒＝自動取消）；nil 代表會一直等使用者
    var previewDeadline: Date?
    /// AI 處理失敗、`processedText` 改放原始辨識文字時的原因；nil 代表是 AI 處理後的結果
    var rawFallbackReason: String?
    var modelName: String = ""
    /// 這次錄音使用的語音模式名稱（膠囊上顯示）；一般錄音為 nil
    var modeName: String?
    var promptTokens: Int = 0
    var completionTokens: Int = 0
    var totalTokens: Int = 0

    var duration: TimeInterval {
        guard let start = startTime else { return 0 }
        let end = endTime ?? Date()
        return end.timeIntervalSince(start)
    }

    func reset() {
        state = .idle
        rawTranscript = ""
        processedText = ""
        appContext = .empty
        pendingAction = nil
        startTime = nil
        endTime = nil
        audioLevel = 0.0
        smartSendCancelled = false
        lastErrorContext = nil
        errorRecovery = nil
        previewReason = nil
        previewDeadline = nil
        rawFallbackReason = nil
        modelName = ""
        promptTokens = 0
        completionTokens = 0
        totalTokens = 0
    }
}
