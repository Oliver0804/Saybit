//
//  LLMCompatibility.swift
//  speakertpyer
//
//  「任意 LLM」相容層：各家 OpenAI 相容服務的小差異集中在這裡處理（純函式，方便測試）。
//

import Foundation

// MARK: - 推理模型輸出

/// 推理模型（Qwen3、DeepSeek-R1 等，常見於 Ollama / LM Studio）會把思考過程包在
/// `<think>…</think>` 放進 content，不濾掉就會整段貼進使用者的 App。
enum ReasoningFilter {
    private static let tags = ["think", "thinking"]

    /// 去掉開頭的思考區塊。
    /// - 只處理「開頭」的區塊，文章中間提到 `<think>` 不受影響。
    /// - 思考還沒結束（串流中、或被 max_tokens 截斷）回空字串。
    /// - 有些模型樣板省略開頭標籤、只輸出 `</think>`，也視為思考結束。
    nonisolated static func strip(_ text: String) -> String {
        let body = text.drop(while: \.isWhitespace)
        for tag in tags {
            let open = "<\(tag)>", close = "</\(tag)>"
            if body.hasPrefix(open) {
                guard let end = body.range(of: close) else { return "" }
                return String(body[end.upperBound...].drop(while: \.isWhitespace))
            }
            if !body.contains(open), let end = body.range(of: close) {
                return String(body[end.upperBound...].drop(while: \.isWhitespace))
            }
        }
        return text
    }

    /// 使用者自己的內容就含有思考標籤（例如正在編輯 LLM 文件）時不要過濾，以免誤刪。
    nonisolated static func shouldFilter(inputs: [String?]) -> Bool {
        !inputs.contains { input in
            guard let input else { return false }
            return tags.contains { input.contains("<\($0)>") || input.contains("</\($0)>") }
        }
    }
}

// MARK: - 請求參數

/// 依服務商的回應決定要送哪些選填參數。
/// 例如 OpenAI 推理模型只收預設 temperature、要用 max_completion_tokens；部分自架服務不認得 stream_options。
struct LLMRequestTuning: Equatable, Sendable {
    var streamOptions = true
    var temperature = true
    var topP = true
    var penalties = true
    var useMaxCompletionTokens = false

    /// 服務商因參數不支援而拒絕（400 / 422）時，回傳拿掉該參數後的設定；沒有可調整的就回 nil。
    /// 每次調整都會少送一項，所以重試次數有上限。
    nonisolated func adapted(toErrorBody body: String, isCustomEndpoint: Bool) -> LLMRequestTuning? {
        let text = body.lowercased()
        var next = self
        if text.contains("stream_options") { next.streamOptions = false }
        if text.contains("temperature") { next.temperature = false }
        if text.contains("top_p") { next.topP = false }
        if text.contains("frequency_penalty") || text.contains("presence_penalty") { next.penalties = false }
        if text.contains("max_completion_tokens") { next.useMaxCompletionTokens = true }
        // 自訂端點的錯誤訊息不一定會指名參數，先試最常不支援的 stream_options
        if next == self, isCustomEndpoint { next.streamOptions = false }
        return next == self ? nil : next
    }
}
