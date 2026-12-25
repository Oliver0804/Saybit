//
//  KeyboardView.swift
//  SaybitKeyboard
//

import SwiftUI
import UIKit

struct KeyboardView: View {
    @Bindable var model: KeyboardModel
    let globeAction: (UIView, UIEvent) -> Void

    var body: some View {
        VStack(spacing: 10) {
            if model.hasFullAccess { statusBar } else { fullAccessGuide }
            micRow
            bottomRow
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 鍵盤高度固定，再大的字會把按鍵擠出畫面
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onChange(of: model.phase) { _, phase in announce(phase) }
    }

    /// VoiceOver 使用者看不到狀態列變化，重要轉折要唸出來
    private func announce(_ phase: KeyboardModel.Phase) {
        let text: String
        switch phase {
        case .recording: text = "開始錄音"
        case .processing: text = "AI 整理中"
        case .inserted(let inserted): text = "已輸入：\(inserted)"
        case .message(let message, _): text = message
        case .ready, .launching: return
        }
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: - Full Access

    /// 沒有完整取用就無法錄音：常駐顯示，不能關掉後變成「按麥克風開始說話」
    private var fullAccessGuide: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("開啟「允許完整取用」才能語音輸入")
                    .font(.footnote.weight(.semibold))
                Text("設定 › 一般 › 鍵盤 › 鍵盤 › Saybit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("看說明", action: model.openSetupGuide)
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .frame(minWidth: 44, minHeight: 44)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 6)
    }

    // MARK: - Status

    private var statusBar: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .ready where model.pendingResult != nil:
                Button { model.insertPendingResult() } label: {
                    Label(model.pendingResult?.isRaw == true ? "插入原文（未經 AI 整理）" : "插入剛才的結果",
                          systemImage: "text.insert")
                        .font(.footnote)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                Spacer(minLength: 0)
                Button { model.dismissPendingResult() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("忽略剛才的結果")
            case .ready:
                Image(systemName: model.sessionAlive ? "dot.radiowaves.left.and.right" : "mic")
                    .foregroundStyle(model.sessionAlive ? .green : .secondary)
                Text(readyText)
                    .foregroundStyle(.secondary)
            case .launching:
                ProgressView().controlSize(.small)
                Text("啟動 Saybit…").foregroundStyle(.secondary)
            case .recording:
                Image(systemName: "waveform").foregroundStyle(.red)
                Text(model.partialText.isEmpty ? "聆聽中…" : model.partialText)
                    .lineLimit(2)
                    .truncationMode(.head)
            case .processing:
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text("AI 整理中…").foregroundStyle(.secondary)
            case .inserted:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                if let notice = model.insertedNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("已輸入").foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.undoInsert() } label: {
                    Label("復原", systemImage: "arrow.uturn.backward")
                        .font(.footnote)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            case .message(let text, let needsApp):
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                // 錯誤 / 提示通常是一整句操作指示，必須完整看得懂，不能壓成一行
                Text(text)
                    .font(.footnote)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if model.pendingResult?.isRaw == true {
                    Button("插入原文", action: model.insertPendingResult)
                        .font(.footnote)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityHint("插入未經 AI 整理的辨識文字")
                }
                if needsApp {
                    Button("打開 Saybit", action: model.openApp)
                        .font(.footnote)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: 44)
                }
                Button { model.dismissFailure() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("關閉提示")
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.horizontal, 6)
    }

    // MARK: - Mic

    private var isRecording: Bool { model.phase == .recording }
    private var isBusy: Bool { model.phase == .processing || model.phase == .launching }

    private var readyText: String {
        guard model.sessionAlive else { return "按麥克風開始說話" }
        guard let minutes = model.sessionMinutesLeft else { return "待命中，按麥克風直接說話" }
        return "待命中（剩 \(minutes) 分鐘），直接說話"
    }

    private var micColor: Color {
        guard model.hasFullAccess else { return .gray }
        return isRecording ? .red : .accentColor
    }

    private var micIcon: String {
        guard model.hasFullAccess else { return "mic.slash.fill" }
        return isRecording ? "stop.fill" : "mic.fill"
    }

    private var micAccessibilityLabel: String {
        guard model.hasFullAccess else { return "語音輸入尚未啟用，查看說明" }
        switch model.phase {
        case .recording: return "停止並輸入"
        case .launching: return "正在啟動 Saybit"
        case .processing: return "AI 整理中"
        default: return "開始語音輸入"
        }
    }

    private var micRow: some View {
        HStack(spacing: 6) {
            punctuationKey("，", name: "逗號")
            punctuationKey("。", name: "句號")

            Spacer(minLength: 0)

            Button(action: model.micTapped) {
                ZStack {
                    Circle()
                        .fill(micColor.opacity(isRecording ? 0.2 : 0.15))
                        .frame(width: 96, height: 96)
                        .scaleEffect(isRecording ? 1 + CGFloat(min(model.level, 1)) * 0.3 : 1)
                        .animation(.easeOut(duration: 0.15), value: model.level)
                    Circle()
                        .fill(micColor)
                        .frame(width: 72, height: 72)
                    if isBusy {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: micIcon)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(micAccessibilityLabel)

            Spacer(minLength: 0)

            punctuationKey("？", name: "問號")
            if isRecording || isBusy {
                KeyButton(action: model.cancelTapped) { Image(systemName: "xmark") }
                    .frame(maxWidth: 64)
                    .accessibilityLabel("取消語音輸入")
            } else {
                punctuationKey("！", name: "驚嘆號")
            }
        }
        .frame(height: 104)
    }

    /// 寬度隨螢幕縮放（上限 64）：四顆固定 64pt 加上麥克風會超過 iPhone 的寬度，吃掉左右邊距
    private func punctuationKey(_ character: String, name: String) -> some View {
        KeyButton { model.insertCharacter(character) } label: { Text(character) }
            .frame(maxWidth: 64)
            .accessibilityLabel(name)
    }

    // MARK: - Bottom Row

    private var bottomRow: some View {
        HStack(spacing: 6) {
            if model.needsGlobe {
                GlobeKey(action: globeAction)
                    .frame(width: 44, height: 44)
                    .background(Color(.systemGray4), in: RoundedRectangle(cornerRadius: 8))
            }
            KeyButton {
                model.insertCharacter(" ")
            } label: { Text("空白").foregroundStyle(.primary) }
            .frame(maxWidth: .infinity)
            RepeatingKey(action: model.deleteBackward) {
                Image(systemName: "delete.left")
            }
            .frame(width: 56)
            KeyButton(width: 76, prominent: true) {
                model.returnKey()
            } label: { Text(model.returnKeyTitle) }
        }
        .frame(height: 44)
    }
}

// MARK: - Keys

struct KeyButton<Label: View>: View {
    var width: CGFloat? = nil
    var prominent = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .font(.title3)
                .frame(maxWidth: width ?? .infinity, minHeight: 44)
                .frame(width: width)
                .background(
                    prominent ? Color.accentColor : Color(.systemGray4),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .foregroundStyle(prominent ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

/// 長按會連續觸發（刪除鍵）
struct RepeatingKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        label()
            .font(.title3)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(.systemGray4), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 40) {
                // 長按成立後由 pressing 迴圈處理
            } onPressingChanged: { pressing in
                if pressing {
                    action()
                    repeatTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(400))
                        while !Task.isCancelled {
                            action()
                            try? await Task.sleep(for: .milliseconds(80))
                        }
                    }
                } else {
                    repeatTask?.cancel()
                    repeatTask = nil
                }
            }
            .onDisappear { repeatTask?.cancel() }
            .accessibilityLabel("刪除")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// 系統規定的切換鍵盤鍵：必須把 UIView 和 UIEvent 交給 handleInputModeList(from:with:)
struct GlobeKey: UIViewRepresentable {
    let action: (UIView, UIEvent) -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.addTarget(context.coordinator, action: #selector(Coordinator.handle(_:event:)), for: .allTouchEvents)
        button.accessibilityLabel = "切換鍵盤"
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: (UIView, UIEvent) -> Void
        init(action: @escaping (UIView, UIEvent) -> Void) { self.action = action }
        @objc func handle(_ sender: UIButton, event: UIEvent) { action(sender, event) }
    }
}
