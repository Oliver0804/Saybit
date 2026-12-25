//! 系統匣（tray-icon + muda；對照 UI/MenuBar/MenuBarView.swift）。
//! 選單內容由 `TrayModel` 決定，model 有變才整份重建（muda 項目沒有 radio，處理風格／語調用 check 項目模擬）。

use crate::ui::l10n::{t, tf};
use crate::ui::SettingsTab;
use saybit_core::{PromptStyle, ToneStyle};
use tray_icon::menu::{CheckMenuItem, IsMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tray_icon::{Icon, TrayIcon, TrayIconBuilder};

#[derive(Debug, Clone, PartialEq)]
pub struct TrayModel {
    pub recording: bool,
    /// STT 收尾 / AI 處理中
    pub processing: bool,
    pub recording_allowed: bool,
    pub hotkey_label: String,
    /// (id, 顯示名稱含快捷鍵)
    pub modes: Vec<(String, String)>,
    pub prompt_style: PromptStyle,
    pub tone: ToneStyle,
    pub smart_send: bool,
    pub whisper_mode: bool,
    pub api_key_missing: bool,
    pub accessibility_missing: bool,
    pub update_tag: Option<String>,
    /// 語言變了要重建
    pub language: saybit_core::AppLanguage,
}

#[derive(Debug, Clone, PartialEq)]
pub enum TrayAction {
    ToggleRecording,
    CancelRecording,
    RecordWithMode(String),
    SetPromptStyle(PromptStyle),
    SetTone(ToneStyle),
    ToggleSmartSend,
    ToggleWhisperMode,
    OpenApiSettings,
    RequestAccessibility,
    OpenUpdate,
    OpenTab(SettingsTab),
    ReregisterHotkey,
    ResetOverlay,
    Quit,
}

pub const PROMPT_STYLES: [PromptStyle; 2] = [PromptStyle::Typeless, PromptStyle::WisprFlow];
pub const TONES: [ToneStyle; 4] = [ToneStyle::Auto, ToneStyle::Formal, ToneStyle::Casual, ToneStyle::VeryCasual];

pub fn prompt_style_key(s: PromptStyle) -> &'static str {
    match s {
        PromptStyle::Typeless => "typeless",
        PromptStyle::WisprFlow => "wisprFlow",
    }
}

pub fn tone_key(s: ToneStyle) -> &'static str {
    match s {
        ToneStyle::Auto => "auto",
        ToneStyle::Formal => "formal",
        ToneStyle::Casual => "casual",
        ToneStyle::VeryCasual => "veryCasual",
    }
}

pub fn prompt_style_name(s: PromptStyle) -> String {
    t(&format!("style.{}", prompt_style_key(s)))
}

pub fn tone_name(s: ToneStyle) -> String {
    t(&format!("tone.{}", tone_key(s)))
}

/// 選單項目 id → 動作（純邏輯，可測）
pub fn parse_menu_id(id: &str) -> Option<TrayAction> {
    if let Some(mode) = id.strip_prefix("mode:") {
        return Some(TrayAction::RecordWithMode(mode.to_string()));
    }
    if let Some(s) = id.strip_prefix("style:") {
        return PROMPT_STYLES.iter().find(|p| prompt_style_key(**p) == s).map(|p| TrayAction::SetPromptStyle(*p));
    }
    if let Some(s) = id.strip_prefix("tone:") {
        return TONES.iter().find(|p| tone_key(**p) == s).map(|p| TrayAction::SetTone(*p));
    }
    Some(match id {
        "rec.toggle" => TrayAction::ToggleRecording,
        "rec.cancel" => TrayAction::CancelRecording,
        "smart_send" => TrayAction::ToggleSmartSend,
        "whisper" => TrayAction::ToggleWhisperMode,
        "warn.api_key" => TrayAction::OpenApiSettings,
        "warn.accessibility" => TrayAction::RequestAccessibility,
        "update" => TrayAction::OpenUpdate,
        "open.transcribe" => TrayAction::OpenTab(SettingsTab::Transcribe),
        "open.history" => TrayAction::OpenTab(SettingsTab::History),
        "open.settings" => TrayAction::OpenTab(SettingsTab::General),
        "open.logs" => TrayAction::OpenTab(SettingsTab::Logs),
        "trouble.hotkey" => TrayAction::ReregisterHotkey,
        "trouble.overlay" => TrayAction::ResetOverlay,
        "quit" => TrayAction::Quit,
        _ => return None,
    })
}

pub struct Tray {
    icon: TrayIcon,
    last: Option<TrayModel>,
}

/// 錄音中在圖示右下角畫紅點：膠囊被擋住時，從系統匣也看得出正在錄音
fn draw_recording_dot(rgba: &mut [u8], w: u32, h: u32) {
    let r = w.min(h) as f32 * 0.26;
    let (cx, cy) = (w as f32 - r, h as f32 - r);
    for y in 0..h {
        for x in 0..w {
            let d = ((x as f32 + 0.5 - cx).powi(2) + (y as f32 + 0.5 - cy).powi(2)).sqrt();
            if d <= r {
                let i = ((y * w + x) * 4) as usize;
                rgba[i..i + 4].copy_from_slice(&[232, 48, 48, 255]);
            }
        }
    }
}

fn load_icon(recording: bool) -> Option<(Icon, bool)> {
    #[cfg(target_os = "macos")]
    let (bytes, template): (&[u8], bool) = (include_bytes!("../assets/tray-template@2x.png"), true);
    #[cfg(not(target_os = "macos"))]
    let (bytes, template): (&[u8], bool) = (include_bytes!("../assets/tray-color.png"), false);
    let img = image::load_from_memory(bytes).ok()?.into_rgba8();
    let (w, h) = img.dimensions();
    let mut raw = img.into_raw();
    if recording {
        draw_recording_dot(&mut raw, w, h);
    }
    // template icon 只看透明度，紅色會變成單色，所以錄音中改用一般圖示
    Icon::from_rgba(raw, w, h).ok().map(|i| (i, template && !recording))
}

impl Tray {
    /// 必須在事件迴圈已啟動後、在主執行緒呼叫
    pub fn new(model: &TrayModel) -> Option<Self> {
        let (icon, template) = load_icon(model.recording)?;
        let menu = build_menu(model);
        let builder = TrayIconBuilder::new();
        // template icon（跟著選單列深淺色自動反白）只有 macOS 有這個 API
        #[cfg(target_os = "macos")]
        let builder = if template { builder.with_icon_templated(icon) } else { builder.with_icon(icon) };
        #[cfg(not(target_os = "macos"))]
        let builder = {
            let _ = template;
            builder.with_icon(icon)
        };
        let built = builder
            .with_tooltip(tooltip(model))
            .with_menu(Box::new(menu))
            .build();
        match built {
            Ok(icon) => Some(Self { icon, last: Some(model.clone()) }),
            Err(e) => {
                crate::applog::error("Tray", format!("無法建立系統匣圖示：{e}"));
                None
            }
        }
    }

    pub fn update(&mut self, model: &TrayModel) {
        if self.last.as_ref() == Some(model) {
            return;
        }
        let status = |m: &TrayModel| (m.recording, m.processing, m.language);
        if self.last.as_ref().map(status) != Some(status(model)) {
            let _ = self.icon.set_tooltip(Some(tooltip(model)));
        }
        if self.last.as_ref().map(|m| m.recording) != Some(model.recording) {
            if let Some((icon, template)) = load_icon(model.recording) {
                #[cfg(target_os = "macos")]
                let _ = if template { self.icon.set_icon_templated(Some(icon)) } else { self.icon.set_icon(Some(icon)) };
                #[cfg(not(target_os = "macos"))]
                let _ = {
                    let _ = template;
                    self.icon.set_icon(Some(icon))
                };
            }
        }
        self.icon.set_menu(Some(Box::new(build_menu(model))));
        self.last = Some(model.clone());
    }
}

fn tooltip(m: &TrayModel) -> String {
    if m.recording {
        t("tray.tipRecording")
    } else if m.processing {
        t("tray.tipProcessing")
    } else {
        "Saybit".into()
    }
}

fn build_menu(m: &TrayModel) -> Menu {
    let menu = Menu::new();
    let add = |item: &dyn IsMenuItem| {
        let _ = menu.append(item);
    };
    let sep = PredefinedMenuItem::separator;

    // 錄音（引導未完成時只允許停止）
    let rec_label = if m.recording { t("tray.stopRecording") } else { tf("tray.startRecording", &[("hotkey", &m.hotkey_label)]) };
    let can_record = !m.processing && (m.recording || m.recording_allowed);
    add(&MenuItem::with_id("rec.toggle", rec_label, can_record, None));
    if m.recording || m.processing {
        let label = if m.recording { t("tray.cancelRecording") } else { t("tray.cancelProcessing") };
        add(&MenuItem::with_id("rec.cancel", label, true, None));
    }
    if !m.modes.is_empty() {
        let sub = Submenu::new(t("tray.recordWithMode"), can_record);
        for (id, label) in &m.modes {
            let _ = sub.append(&MenuItem::with_id(format!("mode:{id}"), label, true, None));
        }
        add(&sub);
    }
    add(&sep());

    // 處理風格 / 語調（radio）
    let style = Submenu::new(tf("menu.promptLabel", &[("name", &prompt_style_name(m.prompt_style))]), true);
    for s in PROMPT_STYLES {
        let id = format!("style:{}", prompt_style_key(s));
        let _ = style.append(&CheckMenuItem::with_id(id, prompt_style_name(s), true, s == m.prompt_style, None));
    }
    add(&style);
    let tone = Submenu::new(tf("menu.toneLabel", &[("name", &tone_name(m.tone))]), true);
    for s in TONES {
        let id = format!("tone:{}", tone_key(s));
        let _ = tone.append(&CheckMenuItem::with_id(id, tone_name(s), true, s == m.tone, None));
    }
    add(&tone);
    add(&CheckMenuItem::with_id("smart_send", t("tray.smartSend"), true, m.smart_send, None));
    add(&CheckMenuItem::with_id("whisper", t("tray.whisperMode"), true, m.whisper_mode, None));

    // 只在需要處理時才出現
    if m.api_key_missing || m.accessibility_missing {
        add(&sep());
        if m.api_key_missing {
            add(&MenuItem::with_id("warn.api_key", t("tray.apiKeyMissing"), true, None));
        }
        if m.accessibility_missing {
            add(&MenuItem::with_id("warn.accessibility", t("tray.accessibilityMissing"), true, None));
        }
    }
    if let Some(tag) = &m.update_tag {
        add(&sep());
        add(&MenuItem::with_id("update", tf("menu.updateAvailable", &[("tag", tag)]), true, None));
    }

    add(&sep());
    add(&MenuItem::with_id("open.transcribe", t("tray.fileTranscribe"), true, None));
    add(&MenuItem::with_id("open.history", t("tray.history"), true, None));
    add(&MenuItem::with_id("open.settings", t("tray.settings"), true, None));
    let trouble = Submenu::new(t("tray.troubleshoot"), true);
    let _ = trouble.append(&MenuItem::with_id(
        "trouble.hotkey",
        tf("menu.reregisterHotkey", &[("label", &m.hotkey_label)]),
        true,
        None,
    ));
    let _ = trouble.append(&MenuItem::with_id("trouble.overlay", t("overlay.resetPosition"), true, None));
    let _ = trouble.append(&MenuItem::with_id("open.logs", t("tray.logs"), true, None));
    add(&trouble);
    add(&sep());
    add(&MenuItem::with_id("quit", t("common.quit"), true, None));
    menu
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recording_dot_only_touches_bottom_right() {
        let (w, h) = (32u32, 32u32);
        let mut px = vec![0u8; (w * h * 4) as usize];
        draw_recording_dot(&mut px, w, h);
        let at = |x: u32, y: u32| px[((y * w + x) * 4 + 3) as usize];
        assert_eq!(at(24, 24), 255);
        assert_eq!(at(2, 2), 0);
        assert_eq!(at(24, 2), 0);
    }

    #[test]
    fn menu_ids_round_trip() {
        assert_eq!(parse_menu_id("rec.toggle"), Some(TrayAction::ToggleRecording));
        assert_eq!(parse_menu_id("rec.cancel"), Some(TrayAction::CancelRecording));
        assert_eq!(parse_menu_id("mode:email"), Some(TrayAction::RecordWithMode("email".into())));
        for s in PROMPT_STYLES {
            assert_eq!(parse_menu_id(&format!("style:{}", prompt_style_key(s))), Some(TrayAction::SetPromptStyle(s)));
        }
        for s in TONES {
            assert_eq!(parse_menu_id(&format!("tone:{}", tone_key(s))), Some(TrayAction::SetTone(s)));
        }
        assert_eq!(parse_menu_id("open.logs"), Some(TrayAction::OpenTab(SettingsTab::Logs)));
        assert_eq!(parse_menu_id("tone:nope"), None);
        assert_eq!(parse_menu_id("bogus"), None);
    }
}
