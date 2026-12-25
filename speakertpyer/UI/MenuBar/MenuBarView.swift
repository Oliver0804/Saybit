//
//  MenuBarView.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//
//  選單列（MenuBarExtra .menu 樣式）：上面放最常用的動作，
//  只有出問題（缺權限、缺 API Key）時才顯示警示，平常保持精簡。
//

import SwiftUI

/// 選單列圖示跟著狀態變：膠囊被擋住或在別的螢幕時，也看得出是不是正在錄音
struct MenuBarLabel: View {
    @ObservedObject var appDelegate: AppDelegate

    var body: some View {
        let state = appDelegate.voicePipeline?.session.state ?? .idle
        Image(systemName: Self.symbol(for: state))
            .accessibilityLabel(state.accessibilityDescription)
    }

    static func symbol(for state: TranscriptionSession.State) -> String {
        switch state {
        case .idle, .done: return "mic.fill"
        case .listening: return "ear"
        case .recording: return "record.circle.fill"
        case .processing, .confirming: return "ellipsis.circle.fill"
        case .previewing: return "eye.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var settingsStore: SettingsStore
    @ObservedObject var appDelegate: AppDelegate

    var body: some View {
        // 錄音
        Button(isRecording ? L10n.Menu.stopRecording : L10n.Menu.startRecording(currentHotkeyLabel)) {
            // 引導還沒走完不允許開始錄音（停止仍可）
            guard isRecording || appDelegate.isRecordingAllowed else { return }
            appDelegate.voicePipeline?.toggleRecording()
        }
        .disabled(appDelegate.voicePipeline == nil || isProcessing || (!isRecording && !appDelegate.isRecordingAllowed))

        if isRecording || isProcessing {
            Button(isRecording ? L10n.Menu.cancelRecording : L10n.Menu.cancelProcessing) {
                appDelegate.voicePipeline?.cancelRecording()
            }
        }

        if !settingsStore.voiceModes.isEmpty {
            Menu(L10n.Menu.recordWithMode) {
                ForEach(settingsStore.voiceModes) { mode in
                    Button(modeLabel(mode)) {
                        guard isRecording || appDelegate.isRecordingAllowed else { return }
                        appDelegate.voicePipeline?.toggleRecording(mode: mode)
                    }
                }
            }
            .disabled(isProcessing || (!isRecording && !appDelegate.isRecordingAllowed))
        }

        Divider()

        // 處理方式
        Picker(L10n.Menu.promptLabel(settingsStore.promptStyle.displayName), selection: $settingsStore.promptStyle) {
            ForEach(PromptStyle.allCases) { style in
                Text(style.displayName).tag(style)
            }
        }
        Picker(L10n.Menu.toneLabel(settingsStore.toneStyle.displayName), selection: $settingsStore.toneStyle) {
            ForEach(ToneStyle.allCases) { tone in
                Text(tone.displayName).tag(tone)
            }
        }
        Toggle(L10n.General.smartSend, isOn: $settingsStore.enableSmartSend)
        Toggle(L10n.General.whisperMode, isOn: $settingsStore.enableWhisperMode)

        // 只在需要處理時才出現
        if !apiKeyReady || !AccessibilityManager.shared.isAuthorized {
            Divider()
            if !apiKeyReady {
                Button("⚠️ " + L10n.Menu.apiKeyStatus(false) + "…") {
                    OverlayWindowController.shared.openSettings(tab: .api)
                }
            }
            if !AccessibilityManager.shared.isAuthorized {
                Button("⚠️ " + L10n.Menu.accessibilityStatus(false) + "…") {
                    AccessibilityManager.shared.promptIfNeeded()
                }
            }
        }

        if !settingsStore.availableUpdateTag.isEmpty,
           let url = URL(string: settingsStore.availableUpdateURL),
           !settingsStore.availableUpdateURL.isEmpty {
            Divider()
            Link(L10n.Menu.updateAvailable(settingsStore.availableUpdateTag), destination: url)
        }

        Divider()

        Button(L10n.Menu.fileTranscribe) {
            OverlayWindowController.shared.openSettings(tab: .transcribe)
        }
        Button(L10n.Menu.history) {
            OverlayWindowController.shared.openSettings(tab: .history)
        }
        Button(L10n.Menu.settings) {
            OverlayWindowController.shared.openSettings()
        }
        .keyboardShortcut(",")

        Menu(L10n.Menu.troubleshoot) {
            Button(L10n.Menu.reregisterHotkey(currentHotkeyLabel)) {
                GlobalHotKeyManager.shared.register(
                    keyCode: UInt16(settingsStore.hotkeyKeyCode),
                    modifiers: CGEventFlags(rawValue: UInt64(settingsStore.hotkeyModifiers))
                )
            }
            Button(L10n.Overlay.resetPosition) {
                OverlayWindowController.shared.resetPosition()
            }
            Button(L10n.Menu.logs) {
                OverlayWindowController.shared.openSettings(tab: .logs)
            }
        }

        Divider()

        Button(L10n.Common.quit) {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var isRecording: Bool {
        if case .recording = appDelegate.voicePipeline?.session.state { return true }
        return false
    }

    private var isProcessing: Bool {
        appDelegate.voicePipeline?.session.state == .processing
    }

    private func modeLabel(_ mode: VoiceMode) -> String {
        guard let code = mode.keyCode, mode.hasHotkey else { return mode.name }
        let hotkey = GlobalHotKeyManager.hotkeyDescription(keyCode: UInt16(code), modifiers: CGEventFlags(rawValue: mode.modifiers))
        return "\(mode.name)（\(hotkey)）"
    }

    private var currentHotkeyLabel: String {
        GlobalHotKeyManager.hotkeyDescription(
            keyCode: UInt16(settingsStore.hotkeyKeyCode),
            modifiers: CGEventFlags(rawValue: UInt64(settingsStore.hotkeyModifiers))
        )
    }

    private var apiKeyReady: Bool {
        let provider = settingsStore.selectedProvider
        if !provider.requiresAPIKey { return true }
        return KeychainHelper.loadAPIKey(for: provider.id)?.isEmpty == false
    }
}
