//! 「任意 LLM」相容層（對應 LLMCompatibility.swift）：各家 OpenAI 相容服務的差異集中在這裡，全是純函式。

/// 去掉推理模型（Qwen3、DeepSeek-R1 等）放在 content 開頭的 `<think>…</think>`，否則會整段貼進使用者的 App。
/// - 只處理「開頭」的區塊，文章中間提到 `<think>` 不受影響
/// - 思考還沒結束（串流中、或被 max_tokens 截斷）回空字串
/// - 有些模型樣板省略開頭標籤、只輸出 `</think>`，也視為思考結束
pub fn strip_reasoning(text: &str) -> &str {
    let body = text.trim_start();
    for (open, close) in [("<think>", "</think>"), ("<thinking>", "</thinking>")] {
        let end = body.find(close);
        if body.starts_with(open) {
            return end.map_or("", |i| body[i + close.len()..].trim_start());
        }
        if let (false, Some(i)) = (body.contains(open), end) {
            return body[i + close.len()..].trim_start();
        }
    }
    text
}

/// 使用者自己的內容就含有思考標籤（例如正在編輯 LLM 文件）時不要過濾，以免誤刪
pub fn mentions_reasoning_tag(input: &str) -> bool {
    ["<think>", "</think>", "<thinking>", "</thinking>"].iter().any(|t| input.contains(t))
}

/// 依服務商回應決定要送哪些選填參數
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RequestTuning {
    pub stream_options: bool,
    pub temperature: bool,
    pub top_p: bool,
    pub response_format: bool,
    pub use_max_completion_tokens: bool,
}

impl Default for RequestTuning {
    fn default() -> Self {
        RequestTuning { stream_options: true, temperature: true, top_p: true, response_format: true, use_max_completion_tokens: false }
    }
}

impl RequestTuning {
    /// 服務商因參數不支援而拒絕（400 / 422）時，回傳拿掉該參數後的設定；沒有可調整的回 None。
    /// 每次調整都會少送一項，所以重試次數有上限。
    pub fn adapted(&self, error_body: &str, is_custom: bool) -> Option<RequestTuning> {
        let text = error_body.to_lowercase();
        let mut next = *self;
        next.stream_options &= !text.contains("stream_options");
        next.temperature &= !text.contains("temperature");
        next.top_p &= !text.contains("top_p");
        next.response_format &= !text.contains("response_format");
        next.use_max_completion_tokens |= text.contains("max_completion_tokens");
        // 自訂端點的錯誤訊息不一定會指名參數，先試最常不支援的 stream_options
        if next == *self && is_custom {
            next.stream_options = false;
        }
        (next != *self).then_some(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn llm_strip_reasoning() {
        assert_eq!(strip_reasoning("<think>\n想\n</think>\n\n明天開會。"), "明天開會。");
        assert_eq!(strip_reasoning("<thinking>a</thinking>ok"), "ok");
        assert_eq!(strip_reasoning("<think>還在想"), "");
        assert_eq!(strip_reasoning("推理</think>\n結果"), "結果");
        assert_eq!(strip_reasoning("  一般文字"), "  一般文字");
        assert_eq!(strip_reasoning("說明 <think> 與 </think>"), "說明 <think> 與 </think>");
        assert!(mentions_reasoning_tag("模型輸出 </think>"));
        assert!(!mentions_reasoning_tag("你好"));
    }

    #[test]
    fn llm_tuning_adapts_then_gives_up() {
        let t = RequestTuning::default();
        let n = t.adapted("'temperature' does not support 0.3", false).unwrap();
        assert!(!n.temperature && n.stream_options);
        assert_eq!(n.adapted("'temperature' does not support 0.3", false), None);
        assert!(t.adapted("Use 'max_completion_tokens' instead", false).unwrap().use_max_completion_tokens);
        assert_eq!(t.adapted("model not found", false), None);
        let c = t.adapted("bad request", true).unwrap();
        assert!(!c.stream_options);
        assert_eq!(c.adapted("bad request", true), None);
    }
}
