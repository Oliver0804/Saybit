//
//  LLMPayload.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//

import Foundation

struct LLMPayload: Encodable {
    let transcript: String
    let context: String?
    let mode: String?
    let tone: String?
    let languagePreference: String?
    let personalDictionary: [String: String]?
    let snippets: [String: String]?
    let screenContext: String?
    let whisperMode: Bool?
    let existingText: String?

    enum CodingKeys: String, CodingKey {
        case transcript
        case context
        case mode
        case tone
        case languagePreference = "language_preference"
        case personalDictionary = "personal_dictionary"
        case snippets
        case screenContext = "screen_context"
        case whisperMode = "whisper_mode"
        case existingText = "existing_text"
    }

    /// 給 JSON metadata 用的副本：`existing_text` / `screen_context` 改由 user message 中的
    /// `<existing_text>` / `<screen_context>` 標籤傳遞（資料與指令分離），不再重複放進 JSON。
    nonisolated func withoutTaggedBlocks() -> LLMPayload {
        LLMPayload(
            transcript: transcript, context: context, mode: mode, tone: tone,
            languagePreference: languagePreference, personalDictionary: personalDictionary,
            snippets: snippets, screenContext: nil, whisperMode: whisperMode, existingText: nil
        )
    }
}

struct LLMCommandResponse: Decodable {
    let action: String
    let target: String?
    let replacement: String?
}

// MARK: - Two-Stage Intent Classification

struct LLMIntentResponse: Decodable {
    let intent: String          // "dictation", "translate", "rewrite", "compose", "skill", "create_event", "create_reminder"
    let language: String?       // for translate (e.g. "en", "ja", "zh-TW")
    let style: String?          // for rewrite (e.g. "formal", "casual")
    let format: String?         // for compose (e.g. "email", "list")
    let skillName: String?      // for skill (matches snippet trigger)
    let content: String?        // extracted content to process (from transcript)

    enum CodingKeys: String, CodingKey {
        case intent, language, style, format, content
        case skillName = "skill_name"
    }
}

struct OpenRouterChatRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let stream: Bool
    let temperature: Double?
    let streamOptions: StreamOptions?
    let maxTokens: Int?
    /// OpenAI 推理模型不收 max_tokens，要改用這個欄位
    var maxCompletionTokens: Int? = nil
    let frequencyPenalty: Double?
    let presencePenalty: Double?
    let topP: Double?

    struct ChatMessage: Encodable {
        let role: String
        let content: String
    }

    struct StreamOptions: Encodable {
        let includeUsage: Bool

        enum CodingKeys: String, CodingKey {
            case includeUsage = "include_usage"
        }
    }

    enum CodingKeys: String, CodingKey {
        case model, messages, stream, temperature
        case streamOptions = "stream_options"
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case frequencyPenalty = "frequency_penalty"
        case presencePenalty = "presence_penalty"
        case topP = "top_p"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(messages, forKey: .messages)
        try container.encode(stream, forKey: .stream)
        try container.encodeIfPresent(temperature, forKey: .temperature)
        try container.encodeIfPresent(streamOptions, forKey: .streamOptions)
        try container.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try container.encodeIfPresent(maxCompletionTokens, forKey: .maxCompletionTokens)
        try container.encodeIfPresent(frequencyPenalty, forKey: .frequencyPenalty)
        try container.encodeIfPresent(presencePenalty, forKey: .presencePenalty)
        try container.encodeIfPresent(topP, forKey: .topP)
    }
}

struct OpenRouterStreamChunk: Decodable {
    let choices: [Choice]?
    let usage: LLMUsage?
    /// 串流中途伺服器送來的錯誤（例如 `{"error":{"message":"…","code":502}}`）
    let error: StreamError?

    /// 非 nil 表示這個 chunk 是錯誤，應中止串流
    nonisolated var errorMessage: String? {
        guard let error else { return nil }
        let msg = error.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !msg.isEmpty { return msg }
        if let code = error.code { return "error \(code)" }
        return "unknown error"
    }

    /// `error` 可能是物件（message / code，code 可為數字或字串）或單純字串
    struct StreamError: Decodable {
        let message: String?
        let code: String?

        private enum CodingKeys: String, CodingKey { case message, code }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(), let str = try? single.decode(String.self) {
                message = str
                code = nil
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            message = try c.decodeIfPresent(String.self, forKey: .message)
            if let i = try? c.decodeIfPresent(Int.self, forKey: .code) {
                code = String(i)
            } else {
                code = try? c.decodeIfPresent(String.self, forKey: .code)
            }
        }
    }

    struct Choice: Decodable {
        let delta: Delta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    struct Delta: Decodable {
        let content: String?
    }
}

struct LLMUsage: Decodable {
    let promptTokens: Int
    let completionTokens: Int
    let totalTokens: Int

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }
}

enum StreamEvent {
    case text(String)
    case usage(LLMUsage)
}
