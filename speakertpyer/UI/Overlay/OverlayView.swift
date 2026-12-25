//
//  OverlayView.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Layout Helpers

/// 依內容自然寬度排版，超過 `maxWidth` 才換行。
/// 膠囊外層用 `.fixedSize()` 量理想大小，而 Text 的理想大小永遠是「一整行」，
/// 所以長文字要自己給寬度上限，否則會撐出 panel、頭尾被裁掉。
struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat

    private func proposal(for subview: LayoutSubview) -> ProposedViewSize {
        subview.sizeThatFits(.unspecified).width <= maxWidth
            ? .unspecified
            : ProposedViewSize(width: maxWidth, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        return subview.sizeThatFits(self.proposal(for: subview))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(at: bounds.origin, proposal: self.proposal(for: subview))
    }
}

/// 讓 `scaleEffect` 後的大小反映到排版上（scaleEffect 本身只影響繪製，不影響版面）
struct ScaledLayout: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

// MARK: - Accessibility

extension TranscriptionSession.State {
    /// VoiceOver 用的狀態說明（不含聽寫內容）
    var accessibilityDescription: String {
        switch self {
        case .idle: return L10n.Overlay.a11yIdle
        case .listening: return L10n.Overlay.listening
        case .recording: return L10n.Overlay.a11yRecording
        case .processing: return L10n.Overlay.processing
        case .done: return L10n.Common.done
        case .previewing: return L10n.Overlay.a11yPreview
        case .confirming(let remaining): return L10n.Overlay.a11yConfirming(remaining)
        case .error(let msg): return L10n.Overlay.a11yError(msg)
        }
    }
}

// MARK: - Waveform View

/// 持有 session 並自行讀取 `audioLevel`，把高頻音量更新隔離在此 view 內，
/// 避免每次音量變化都觸發整個 CapsuleBarView.body 重算（含漸層、邊框、陰影等昂貴計算）。
struct WaveformView: View {
    let session: TranscriptionSession

    @State private var levels: [CGFloat] = Array(repeating: 0, count: 20)

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<levels.count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 2, height: max(2, levels[i] * 20))
            }
        }
        .accessibilityHidden(true)
        .onChange(of: session.audioLevel) { _, newLevel in
            withAnimation(.linear(duration: 0.08)) {
                levels.removeFirst()
                levels.append(CGFloat(newLevel))
            }
        }
    }
}

/// 錄音中的內容：波形（自讀 audioLevel）＋ 計時（TimelineView 每秒驅動，不依賴 audioLevel）＋ 字數。
/// 整段獨立於 CapsuleBarView，rawTranscript / duration 更新只重繪此小 view。
struct RecordingContentView: View {
    let session: TranscriptionSession

    var body: some View {
        HStack(spacing: 6) {
            WaveformView(session: session)
                .frame(width: 80, height: 20)
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                Text(formattedDuration)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            }
            if !session.rawTranscript.isEmpty {
                Text("\(session.rawTranscript.count) \(L10n.Overlay.chars)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    private var formattedDuration: String {
        let duration = session.duration
        let seconds = Int(duration) % 60
        let minutes = Int(duration) / 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Capsule Bar View

struct CapsuleBarView: View {
    let session: TranscriptionSession
    @ObservedObject var settingsStore: SettingsStore

    // Preview action closures
    var onConfirmInject: (() -> Void)?
    var onRegenerate: (() -> Void)?
    var onCancelPreview: (() -> Void)?
    var onRetry: (() -> Void)?
    var onCancelProcessing: (() -> Void)?
    var onRecover: ((ErrorRecovery) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 膠囊內文字的寬度上限；放大 2 倍後仍要塞得進 900 pt 寬的 panel
    private static let maxTextWidth: CGFloat = 360

    /// 預覽是要給人確認內容的，盡量多顯示幾行；膠囊放大時 panel 高度有限，行數跟著減少
    static func previewLineLimit(scale: CGFloat) -> Int {
        max(3, min(8, Int((200 / scale - 78) / 15)))
    }

    @State private var capsuleWidth: CGFloat = 120
    @State private var capsuleHeight: CGFloat = 36
    @State private var pulseScale: CGFloat = 1.0
    @State private var breatheOpacity: Double = 1.0

    private var scale: CGFloat { settingsStore.capsuleScale }

    private var isPreviewing: Bool {
        if case .previewing = session.state { return true }
        return false
    }

    var body: some View {
        Group {
            if isPreviewing {
                ScaledLayout(scale: scale) { previewLayout.scaleEffect(scale) }
                    .frame(minWidth: capsuleWidth * scale, minHeight: capsuleHeight * scale)
                    .fixedSize()
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(.ultraThinMaterial)
                            .environment(\.colorScheme, .dark)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(innerGlowColor, lineWidth: 6)
                            .blur(radius: 8)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(borderGradient, lineWidth: 1.5)
                    )
                    .shadow(color: .blue.opacity(0.3), radius: 14, y: 3)
            } else {
                ScaledLayout(scale: scale) { defaultLayout.scaleEffect(scale) }
                    .frame(minWidth: capsuleWidth * scale, minHeight: capsuleHeight * scale)
                    .fixedSize()
                    .background(
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .environment(\.colorScheme, .dark)
                    )
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(innerGlowColor, lineWidth: 6)
                            .blur(radius: 8)
                            .clipShape(Capsule())
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(borderGradient, lineWidth: 1.5)
                    )
                    .shadow(color: outerGlowColor, radius: outerGlowRadius, y: 3)
            }
        }
        .fixedSize()
        // 保留空間給 .shadow 渲染，避免被 hostingView frame 裁切（scale 2x + radius 14 約需 30）
        .padding(30)
        .animation(.easeInOut(duration: 0.2), value: settingsStore.capsuleScale)
        .onChange(of: session.state) { oldState, newState in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                updateDimensions(for: newState)
            }
            handleAnimations(from: oldState, to: newState)
            announce(from: oldState, to: newState)
        }
    }

    // 計時顯示已移至 RecordingContentView（由 TimelineView 獨立驅動）

    // MARK: - Layouts

    private var defaultLayout: some View {
        HStack(spacing: 8) {
            stateIcon
                .accessibilityLabel(session.state.accessibilityDescription)
            stateContent
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var previewLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            // AI 失敗時說明預覽的是原始辨識文字
            if let reason = session.rawFallbackReason {
                Label(L10n.Errors.rawFallback(reason), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let reason = session.previewReason {
                Label(
                    reason == .terminal ? L10n.Overlay.previewTerminal : L10n.Overlay.previewTargetChanged,
                    systemImage: "exclamationmark.circle"
                )
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.orange)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                MaxWidthLayout(maxWidth: Self.maxTextWidth) {
                    Text(session.processedText.isEmpty ? session.rawTranscript : session.processedText)
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(Self.previewLineLimit(scale: scale))
                        .truncationMode(.tail)
                }
            }

            Divider().opacity(0.2)

            HStack(spacing: 10) {
                Spacer()
                Button {
                    onConfirmInject?()
                } label: {
                    previewCountdown(isActive: session.pendingAction == nil) { seconds in
                        Label(seconds.map(L10n.Overlay.injectIn) ?? L10n.Overlay.inject, systemImage: "checkmark.circle.fill")
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .controlSize(.small)

                Button {
                    onRegenerate?()
                } label: {
                    Label(L10n.Overlay.regenerate, systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.small)

                Button {
                    onCancelPreview?()
                } label: {
                    previewCountdown(isActive: session.pendingAction != nil) { seconds in
                        Label(seconds.map(L10n.Overlay.cancelIn) ?? L10n.Common.cancel, systemImage: "xmark.circle")
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(.gray)
                .controlSize(.small)
                Spacer()
            }
        }
        .frame(minWidth: 308, alignment: .leading) // 加上左右 padding 剛好是 340，短文字仍靠左
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// 逾時會自動輸入／取消時，把剩餘秒數放在對應的按鈕上，避免讀到一半突然被貼上
    @ViewBuilder
    private func previewCountdown<Content: View>(
        isActive: Bool, @ViewBuilder content: @escaping (Int?) -> Content
    ) -> some View {
        if isActive, let deadline = session.previewDeadline {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                content(max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up))))
                    .monospacedDigit()
            }
        } else {
            content(nil)
        }
    }

    // MARK: - State Icon

    @ViewBuilder
    private var stateIcon: some View {
        switch session.state {
        case .idle:
            Image(systemName: "mic.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
        case .listening:
            Image(systemName: "mic.badge.xmark")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.orange)
                .scaleEffect(pulseScale)
        case .recording:
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .scaleEffect(pulseScale)
        case .processing:
            ProgressView()
                .scaleEffect(0.55)
                .tint(.white)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.green)
        case .previewing:
            EmptyView()
        case .confirming(let remaining):
            Text("\(remaining)")
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .foregroundStyle(.cyan)
                .opacity(breatheOpacity)
                .scaleEffect(pulseScale)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.red)
        }
    }

    // MARK: - Mode Tag

    /// 用語音模式錄音時，在膠囊上標出模式名稱，避免不知道這次會被怎麼處理
    @ViewBuilder
    private var modeTag: some View {
        if let name = session.modeName, !name.isEmpty {
            Text(name)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.purple.opacity(0.75)))
        }
    }

    // MARK: - State Content

    @ViewBuilder
    private var stateContent: some View {
        switch session.state {
        case .idle:
            Text("Saybit")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
        case .listening:
            HStack(spacing: 6) {
                WaveformView(session: session)
                    .frame(width: 40, height: 16)
                    .clipped()
                Text(L10n.Overlay.listening)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.orange.opacity(0.8))
            }
        case .recording:
            HStack(spacing: 6) {
                modeTag
                RecordingContentView(session: session)
            }
        case .processing:
            HStack(spacing: 4) {
                modeTag
                Text(L10n.Overlay.processing)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                TypingDotsView()
                    .accessibilityHidden(true)
                Button {
                    onCancelProcessing?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help(L10n.Menu.cancelProcessing)
                .accessibilityLabel(L10n.Menu.cancelProcessing)
            }
        case .done:
            if session.smartSendCancelled {
                Text(L10n.Overlay.cancelled)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.orange)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    MaxWidthLayout(maxWidth: Self.maxTextWidth) {
                        Text(session.processedText.isEmpty ? session.rawTranscript : session.processedText)
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                    if session.totalTokens > 0 {
                        let cost = ModelPricingTable.cost(
                            model: session.modelName,
                            promptTokens: session.promptTokens,
                            completionTokens: session.completionTokens
                        )
                        Text(cost.map {
                            "\(session.totalTokens) tokens · \(ModelPricingTable.formatUSD($0))"
                        } ?? "\(session.totalTokens) tokens")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.3))
                    }
                }
            }
        case .previewing:
            EmptyView()
        case .confirming:
            MaxWidthLayout(maxWidth: Self.maxTextWidth) {
                Text(session.processedText.isEmpty ? session.rawTranscript : session.processedText)
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white.opacity(breatheOpacity * 0.7 + 0.3))
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        case .error(let msg):
            HStack(spacing: 6) {
                MaxWidthLayout(maxWidth: Self.maxTextWidth - 60) {
                    Text(msg)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.52))
                        .lineLimit(3)
                }
                .accessibilityHidden(true) // 圖示的標籤已包含錯誤內容
                if let recovery = session.errorRecovery {
                    Button {
                        onRecover?(recovery)
                    } label: {
                        Label(L10n.Common.openSettings, systemImage: "gearshape")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.mini)
                }
                if session.lastErrorContext != nil {
                    Button {
                        onRetry?()
                    } label: {
                        Label(L10n.Overlay.retry, systemImage: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.mini)
                }
            }
        }
    }

    // MARK: - Background & Border

    private var borderGradient: LinearGradient {
        let colors: [Color] = {
            switch session.state {
            case .idle:
                return [.white.opacity(0.2), .white.opacity(0.05)]
            case .listening:
                return [.orange.opacity(0.5), .orange.opacity(0.15)]
            case .recording:
                return [.red.opacity(0.6), .red.opacity(0.2)]
            case .processing:
                return [.orange.opacity(0.5), .orange.opacity(0.15)]
            case .done:
                return [.green.opacity(0.5), .green.opacity(0.1)]
            case .previewing:
                return [.blue.opacity(0.5), .blue.opacity(0.15)]
            case .confirming:
                return [.cyan.opacity(0.6), .blue.opacity(0.2)]
            case .error:
                return [.red.opacity(0.5), .red.opacity(0.1)]
            }
        }()
        return LinearGradient(
            colors: colors,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Inner Glow

    private var innerGlowColor: Color {
        switch session.state {
        case .listening:
            return .orange.opacity(0.6)
        case .recording:
            return .red.opacity(0.5)
        case .confirming:
            return .cyan.opacity(0.6 * breatheOpacity)
        case .previewing:
            return .blue.opacity(0.5)
        default:
            return .clear
        }
    }

    // MARK: - Outer Glow

    private var outerGlowColor: Color {
        switch session.state {
        case .listening:
            return .orange.opacity(0.4)
        case .recording:
            return .red.opacity(0.35)
        case .confirming:
            return .cyan.opacity(0.4 * breatheOpacity)
        case .previewing:
            return .blue.opacity(0.3)
        default:
            return .black.opacity(0.3)
        }
    }

    private var outerGlowRadius: CGFloat {
        switch session.state {
        case .listening, .recording, .confirming, .previewing:
            return 14
        default:
            return 10
        }
    }

    // MARK: - Dimensions

    private func updateDimensions(for state: TranscriptionSession.State) {
        switch state {
        case .idle:
            capsuleWidth = 120
            capsuleHeight = 36
        case .listening:
            capsuleWidth = 200
            capsuleHeight = 36
        case .recording:
            capsuleWidth = session.rawTranscript.isEmpty ? 200 : 240
            capsuleHeight = 36
        case .processing:
            capsuleWidth = 160
            capsuleHeight = 36
        case .done:
            if session.smartSendCancelled {
                capsuleWidth = 160
                capsuleHeight = 36
            } else {
                // 內容自己決定大小（MaxWidthLayout 會換行），這裡只給短文字的下限
                capsuleWidth = 160
                capsuleHeight = 36
            }
        case .previewing:
            capsuleWidth = 340
            capsuleHeight = 80
        case .confirming:
            capsuleWidth = 180
            capsuleHeight = 36
        case .error:
            capsuleWidth = session.lastErrorContext != nil ? 320 : 260
            capsuleHeight = 36
        }
    }

    // MARK: - Animations

    private func handleAnimations(from oldState: TranscriptionSession.State, to newState: TranscriptionSession.State) {
        // 系統開了「減少動態效果」就不做重複脈動，狀態改由顏色與圖示表達
        if reduceMotion {
            pulseScale = 1.0
            breatheOpacity = 1.0
            return
        }
        switch newState {
        case .listening:
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                pulseScale = 1.3
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                breatheOpacity = 1.0
            }
        case .recording:
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                pulseScale = 1.4
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                breatheOpacity = 1.0
            }
        case .confirming:
            // Only start breathing animation on first entry, not on remaining count changes
            if case .confirming = oldState { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                pulseScale = 1.3
                breatheOpacity = 0.4
            }
        default:
            withAnimation(.easeInOut(duration: 0.2)) {
                pulseScale = 1.0
                breatheOpacity = 1.0
            }
        }
    }

    // MARK: - VoiceOver

    /// 膠囊不會取得焦點，VoiceOver 使用者只能靠主動播報知道狀態變化
    private func announce(from oldState: TranscriptionSession.State, to newState: TranscriptionSession.State) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let message: String
        switch newState {
        case .idle, .listening, .recording:
            // 錄音開始若播報，聲音會被麥克風收進去；開始錄音已有提示音
            return
        case .confirming:
            if case .confirming = oldState { return }
            message = newState.accessibilityDescription
        case .done:
            if case .confirming = oldState, !session.smartSendCancelled { return }
            message = session.smartSendCancelled
                ? L10n.Overlay.cancelled
                : L10n.Overlay.a11yDone(session.processedText)
        case .processing, .previewing, .error:
            message = newState.accessibilityDescription
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
}

// MARK: - Typing Dots Animation

struct TypingDotsView: View {
    var body: some View {
        // 由 SwiftUI render pipeline 驅動，view 移除時自動停止，
        // 無需手動管理 Timer 生命週期（避免 view 重建時 Timer 滯留）。
        TimelineView(.periodic(from: .now, by: 0.4)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3
            Text(String(repeating: ".", count: step + 1))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 20, alignment: .leading)
        }
    }
}
