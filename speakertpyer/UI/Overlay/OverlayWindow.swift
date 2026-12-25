//
//  OverlayWindow.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Custom Hosting View (transparent, sizes to SwiftUI content)

class OverlayHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
}

/// Panel 的透明容器 — 純透明，子視圖透過 Auto Layout 置中
class TransparentContainerView: NSView {
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    // 讓 isMovableByWindowBackground 在透明區域也能觸發拖曳
    override var mouseDownCanMoveWindow: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = .clear
    }
}

/// AppKit 會把視窗上緣壓在選單列下方；膠囊在 panel 正中央，上方還有約 100 pt 透明區，
/// 照預設限制就拖不到螢幕上緣。位置改由 OverlayWindowController.clampPanel 自己管。
private final class OverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - Overlay Window Controller

class OverlayWindowController: NSObject {
    static let shared = OverlayWindowController()

    private var panel: NSPanel?
    private var session: TranscriptionSession?
    private(set) var settingsStore: SettingsStore?
    private weak var pipeline: VoicePipeline?
    private var moveObserver: Any?
    private var rightClickMonitor: Any?
    private var leftDownMonitor: Any?
    private var leftUpMonitor: Any?
    private var dragMonitor: Any?
    /// 拖曳：按下時的滑鼠螢幕座標與 panel 原點；超過門檻才算拖曳（避免把點擊當拖曳）
    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var isDragging = false
    private var settingsWindow: NSWindow?
    private var hostingFrameObserver: Any?
    private var screenObserver: Any?
    private weak var hostingView: NSView?
    private var hostingCenterX: NSLayoutConstraint?
    private var hostingCenterY: NSLayoutConstraint?

    // Click vs drag discrimination
    private var mouseDownTime: Date = .distantPast

    private let panelWidth: CGFloat = 900
    private let panelHeight: CGFloat = 240

    deinit {
        for observer in [moveObserver, hostingFrameObserver, screenObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        if let monitor = rightClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = leftDownMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = leftUpMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = dragMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func configure(session: TranscriptionSession, settingsStore: SettingsStore, pipeline: VoicePipeline?) {
        self.session = session
        self.settingsStore = settingsStore
        self.pipeline = pipeline
        idleSettingObserver = settingsStore.$hideCapsuleWhenIdle
            .dropFirst()
            .receive(on: DispatchQueue.main) // @Published 在 willSet 發送，下一輪才讀得到新值
            .sink { [weak self] _ in self?.applyIdleVisibility() }
        observeSessionState()
    }

    func show() {
        if panel == nil {
            setupPanel()
        }
        applyIdleVisibility()
    }

    // MARK: - Idle Visibility

    private var idleSettingObserver: AnyCancellable?

    /// 「閒置時隱藏膠囊」：只有真正待命才藏，聆聽、錄音、處理、預覽、結果與錯誤都要看得到
    static func hidesCapsule(enabled: Bool, state: TranscriptionSession.State) -> Bool {
        enabled && state == .idle
    }

    private func applyIdleVisibility() {
        guard let panel else { return }
        if Self.hidesCapsule(enabled: settingsStore?.hideCapsuleWhenIdle ?? false, state: session?.state ?? .idle) {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func observeSessionState() {
        guard let session else { return }
        withObservationTracking {
            _ = session.state
        } onChange: { [weak self] in
            // onChange 在變更前觸發，且只觸發一次：下一輪讀新值並重新訂閱
            Task { @MainActor in
                self?.applyIdleVisibility()
                self?.observeSessionState()
            }
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    // MARK: - Panel Setup

    private func setupPanel() {
        let origin = initialPosition()

        let panel = OverlayPanel(
            contentRect: NSRect(x: origin.x, y: origin.y, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 拖曳改由下方 event monitor 自行處理：SwiftUI 的 hosting view 不會把拖曳交給
        // isMovableByWindowBackground，原本只有膠囊外圍的透明邊緣拖得動
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false

        let pipelineRef = self.pipeline
        let capsuleView = CapsuleBarView(
            session: session ?? TranscriptionSession(),
            settingsStore: settingsStore ?? SettingsStore(),
            onConfirmInject: { pipelineRef?.confirmInject() },
            onRegenerate: { pipelineRef?.regenerate() },
            onCancelPreview: { pipelineRef?.cancelPreview() },
            onRetry: { pipelineRef?.retryLastAction() },
            onCancelProcessing: { pipelineRef?.cancelRecording() },
            onRecover: { [weak self] in self?.recover(from: $0) }
        )
        let hostingView = OverlayHostingView(rootView: capsuleView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.setContentHuggingPriority(.required, for: .horizontal)
        hostingView.setContentHuggingPriority(.required, for: .vertical)
        hostingView.setContentCompressionResistancePriority(.required, for: .horizontal)
        hostingView.setContentCompressionResistancePriority(.required, for: .vertical)

        // 用透明容器包裝，hostingView 透過 constraints 只佔膠囊實際大小並置中
        let container = TransparentContainerView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        let centerX = hostingView.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        let centerY = hostingView.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        NSLayoutConstraint.activate([centerX, centerY])
        self.hostingView = hostingView
        hostingCenterX = centerX
        hostingCenterY = centerY

        panel.contentView = container
        self.panel = panel

        // Right-click context menu via local event monitor
        // (SwiftUI's internal views intercept rightMouseDown, so we monitor at app level)
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard
                let self,
                let panel = self.panel,
                event.window == panel,
                let contentView = panel.contentView
            else {
                return event
            }
            let menu = self.buildContextMenu()
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
            return nil
        }

        // Left-click monitor: record mouseDown position + time
        leftDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window == panel else { return event }
            self.dragStartMouse = NSEvent.mouseLocation
            self.dragStartOrigin = panel.frame.origin
            self.isDragging = false
            self.mouseDownTime = Date()
            return event
        }

        // 拖曳膠囊（不論按在膠囊本體或邊緣）
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let self, let panel = self.panel, event.window == panel else { return event }
            let now = NSEvent.mouseLocation
            let dx = now.x - self.dragStartMouse.x
            let dy = now.y - self.dragStartMouse.y
            if !self.isDragging && hypot(dx, dy) < 4 { return event }
            self.isDragging = true
            panel.setFrameOrigin(NSPoint(x: self.dragStartOrigin.x + dx, y: self.dragStartOrigin.y + dy))
            return nil
        }

        // Left-click monitor: check if it's a tap (not drag)
        leftUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, let panel = self.panel, event.window == panel else { return event }
            if self.isDragging {
                self.isDragging = false
                // 拖到螢幕外就拉回可見範圍
                let clamped = self.clampPanel(panel.frame)
                if clamped.origin != panel.frame.origin { panel.setFrameOrigin(clamped.origin) }
                return event
            }
            let elapsed = Date().timeIntervalSince(self.mouseDownTime)
            if elapsed < 0.3 {
                self.handleCapsuleTap()
            }
            return event
        }

        // Observe drag to save position
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            self?.savePosition()
            self?.keepCapsuleOnScreen()
        }

        // 膠囊變寬／變高（預覽、錯誤訊息）時，靠近螢幕邊緣就往內推
        hostingView.postsFrameChangedNotifications = true
        hostingFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: hostingView,
            queue: .main
        ) { [weak self] _ in
            self?.keepCapsuleOnScreen()
        }

        // 拔掉外接螢幕或改解析度後，膠囊可能留在看不到的位置
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            let clamped = self.clampPanel(panel.frame)
            if clamped.origin != panel.frame.origin { panel.setFrameOrigin(clamped.origin) }
            self.keepCapsuleOnScreen()
        }
    }

    private func recover(from recovery: ErrorRecovery) {
        switch recovery {
        case .apiKey: openSettings(tab: .api)
        case .speechEngine: openSettings(tab: .general)
        case .microphone:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func rebuild() {
        for observer in [moveObserver, hostingFrameObserver, screenObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        moveObserver = nil
        hostingFrameObserver = nil
        screenObserver = nil
        if let monitor = rightClickMonitor {
            NSEvent.removeMonitor(monitor)
            rightClickMonitor = nil
        }
        if let monitor = leftDownMonitor {
            NSEvent.removeMonitor(monitor)
            leftDownMonitor = nil
        }
        if let monitor = leftUpMonitor {
            NSEvent.removeMonitor(monitor)
            leftUpMonitor = nil
        }
        if let monitor = dragMonitor {
            NSEvent.removeMonitor(monitor)
            dragMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Position Memory

    private func initialPosition() -> NSPoint {
        guard let screen = Self.screenUnderMouse() else {
            return NSPoint(x: 200, y: 200)
        }
        let screenFrame = screen.visibleFrame

        if let store = settingsStore, store.hasCustomOverlayPosition {
            let candidate = NSRect(
                x: store.overlayPositionX,
                y: store.overlayPositionY,
                width: Double(panelWidth),
                height: Double(panelHeight)
            )
            return clampPanel(candidate).origin
        }

        // Default: top-center of screen
        let x = screenFrame.midX - panelWidth / 2
        let y = screenFrame.maxY - panelHeight - 12
        return NSPoint(x: x, y: y)
    }

    private func savePosition() {
        guard let panel, let store = settingsStore else { return }
        store.overlayPositionX = Double(panel.frame.origin.x)
        store.overlayPositionY = Double(panel.frame.origin.y)
        store.hasCustomOverlayPosition = true
    }

    /// panel 比膠囊大很多（四周透明），只要求膠囊本身留在畫面內，才拖得到螢幕邊緣。
    /// 垂直留 80 pt：panel 高 240，再靠邊的話較高的預覽卡片往內推時會被 panel 裁掉。
    private func clampPanel(_ rect: NSRect) -> NSRect {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                ?? NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) })
                ?? NSScreen.main else { return rect }
        let scale = settingsStore?.capsuleScale ?? 1
        return Self.clampPanel(rect, margin: NSSize(width: 68 * scale, height: 80), visible: screen.visibleFrame)
    }

    /// 讓 rect 的中心離 visible 四邊至少 margin
    static func clampPanel(_ rect: NSRect, margin: NSSize, visible: NSRect) -> NSRect {
        let area = visible.insetBy(dx: min(margin.width, visible.width / 2), dy: min(margin.height, visible.height / 2))
        let x = max(area.minX, min(rect.midX, area.maxX))
        let y = max(area.minY, min(rect.midY, area.maxY))
        return NSRect(origin: NSPoint(x: x - rect.width / 2, y: y - rect.height / 2), size: rect.size)
    }

    /// 內容以 center 為中心、大小為 size 時，要平移多少才會完整落在 visible 內
    static func inwardShift(center: NSPoint, size: NSSize, visible: NSRect) -> CGVector {
        func shift(_ c: CGFloat, _ length: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            guard length < hi - lo else { return (lo + hi) / 2 - c }
            return max(lo + length / 2, min(c, hi - length / 2)) - c
        }
        return CGVector(dx: shift(center.x, size.width, visible.minX, visible.maxX),
                        dy: shift(center.y, size.height, visible.minY, visible.maxY))
    }

    private func keepCapsuleOnScreen() {
        guard let panel, let hostingView, let hostingCenterX, let hostingCenterY else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else { return }
        // 四周 30 pt 是陰影留白，不算在膠囊大小內
        let size = NSSize(width: max(0, hostingView.frame.width - 60), height: max(0, hostingView.frame.height - 60))
        let shift = Self.inwardShift(center: center, size: size, visible: screen.visibleFrame)
        if hostingCenterX.constant != shift.dx { hostingCenterX.constant = shift.dx }
        // Auto Layout 的 Y 軸向下、螢幕座標向上
        if hostingCenterY.constant != -shift.dy { hostingCenterY.constant = -shift.dy }
    }

    private func clampToVisibleScreen(_ rect: NSRect) -> NSRect {
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) })
                ?? NSScreen.main else { return rect }
        let visible = screen.visibleFrame
        var origin = rect.origin
        origin.x = max(visible.minX, min(origin.x, visible.maxX - rect.width))
        origin.y = max(visible.minY, min(origin.y, visible.maxY - rect.height))
        return NSRect(origin: origin, size: rect.size)
    }

    // MARK: - Capsule Tap

    private func handleCapsuleTap() {
        guard let session else { return }
        let recordingAllowed = (NSApp.delegate as? AppDelegate)?.isRecordingAllowed ?? true
        switch Self.tapResult(state: session.state, action: settingsStore?.capsuleTapAction ?? .record,
                              recordingAllowed: recordingAllowed) {
        case .blocked:
            AppLogger.shared.info("引導尚未完成，忽略膠囊點擊", category: "Overlay")
        case .startRecording:
            pipeline?.toggleRecording()
        case .stopRecording:
            pipeline?.stopRecordingAndProcess()
        case .startListening:
            pipeline?.startListening()
        case .cancelListening:
            pipeline?.cancelListening()
        case .ignored:
            break
        }
    }

    enum TapResult {
        case startRecording, stopRecording, startListening, cancelListening, blocked, ignored
    }

    static func tapResult(state: TranscriptionSession.State, action: CapsuleTapAction, recordingAllowed: Bool) -> TapResult {
        switch state {
        // 引導還沒走完不允許從膠囊開始錄音（停止 / 取消仍可）
        case .idle where !recordingAllowed, .confirming where !recordingAllowed: return .blocked
        case .idle: return action == .record ? .startRecording : .startListening
        case .listening: return .cancelListening
        case .recording: return .stopRecording
        case .confirming: return .startRecording
        default: return .ignored
        }
    }

    // MARK: - Context Menu (NSMenu)

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()

        if session?.state == .recording || session?.state == .processing {
            let title = session?.state == .recording ? L10n.Menu.cancelRecording : L10n.Menu.cancelProcessing
            let cancelItem = NSMenuItem(title: title, action: #selector(cancelSession(_:)), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
            menu.addItem(.separator())
        }

        // Prompt Style submenu
        let promptItem = NSMenuItem(title: L10n.Overlay.promptStyleMenu, action: nil, keyEquivalent: "")
        let promptSubmenu = NSMenu()
        for style in PromptStyle.allCases {
            let item = NSMenuItem(title: style.displayName, action: #selector(selectPromptStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = (settingsStore?.promptStyle == style) ? .on : .off
            promptSubmenu.addItem(item)
        }
        promptItem.submenu = promptSubmenu
        menu.addItem(promptItem)

        // Tone submenu
        let toneItem = NSMenuItem(title: L10n.Overlay.toneMenu, action: nil, keyEquivalent: "")
        let toneSubmenu = NSMenu()
        for tone in ToneStyle.allCases {
            let item = NSMenuItem(title: tone.displayName, action: #selector(selectToneStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tone.rawValue
            item.state = (settingsStore?.toneStyle == tone) ? .on : .off
            toneSubmenu.addItem(item)
        }
        toneItem.submenu = toneSubmenu
        menu.addItem(toneItem)

        menu.addItem(.separator())

        // Whisper Mode toggle
        let whisperItem = NSMenuItem(title: L10n.General.whisperMode, action: #selector(toggleWhisperMode(_:)), keyEquivalent: "")
        whisperItem.target = self
        whisperItem.state = (settingsStore?.enableWhisperMode == true) ? .on : .off
        menu.addItem(whisperItem)

        // Continuous STT toggle (only for Apple Speech)
        if settingsStore?.sttEngine == .appleSpeech {
            let continuousItem = NSMenuItem(title: L10n.General.continuousBackgroundSTT, action: #selector(toggleContinuousSTT(_:)), keyEquivalent: "")
            continuousItem.target = self
            continuousItem.state = (settingsStore?.enableContinuousSTT == true) ? .on : .off
            menu.addItem(continuousItem)
        }

        // Context Awareness toggle
        let contextItem = NSMenuItem(title: L10n.General.contextAwareness, action: #selector(toggleContextAwareness(_:)), keyEquivalent: "")
        contextItem.target = self
        contextItem.state = (settingsStore?.enableContextAwareness == true) ? .on : .off
        menu.addItem(contextItem)

        // Sound Feedback toggle
        let soundItem = NSMenuItem(title: L10n.General.soundFeedback, action: #selector(toggleSoundFeedback(_:)), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = (settingsStore?.enableSoundFeedback == true) ? .on : .off
        menu.addItem(soundItem)

        // Smart Send toggle
        let smartSendItem = NSMenuItem(title: L10n.General.smartSend, action: #selector(toggleSmartSend(_:)), keyEquivalent: "")
        smartSendItem.target = self
        smartSendItem.state = (settingsStore?.enableSmartSend == true) ? .on : .off
        menu.addItem(smartSendItem)

        menu.addItem(.separator())

        // Reset position
        let resetPosItem = NSMenuItem(title: L10n.Overlay.resetPosition, action: #selector(resetPosition(_:)), keyEquivalent: "")
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        // Settings...
        let settingsItem = NSMenuItem(title: L10n.Common.settings, action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        // About - use zero-width space to prevent system auto-icon
        let aboutItem = NSMenuItem(title: "\u{200B}\(L10n.Common.about)", action: #selector(showAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        // Quit
        let quitItem = NSMenuItem(title: L10n.Common.quit, action: #selector(quitApp(_:)), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Menu Actions

    @objc private func cancelSession(_ sender: NSMenuItem) {
        pipeline?.cancelRecording()
    }

    @objc private func selectPromptStyle(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let style = PromptStyle(rawValue: rawValue) else { return }
        settingsStore?.promptStyle = style
    }

    @objc private func selectToneStyle(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let tone = ToneStyle(rawValue: rawValue) else { return }
        settingsStore?.toneStyle = tone
    }

    @objc private func toggleWhisperMode(_ sender: NSMenuItem) {
        settingsStore?.enableWhisperMode.toggle()
    }

    @objc private func toggleContextAwareness(_ sender: NSMenuItem) {
        settingsStore?.enableContextAwareness.toggle()
    }

    @objc private func toggleSoundFeedback(_ sender: NSMenuItem) {
        settingsStore?.enableSoundFeedback.toggle()
    }

    @objc private func toggleSmartSend(_ sender: NSMenuItem) {
        settingsStore?.enableSmartSend.toggle()
    }

    @objc private func toggleContinuousSTT(_ sender: NSMenuItem) {
        settingsStore?.enableContinuousSTT.toggle()
    }

    @objc private func resetPosition(_ sender: NSMenuItem) {
        resetPosition()
    }

    /// 把膠囊移回螢幕上方中央
    func resetPosition() {
        // 移到「滑鼠所在螢幕」的上方中央：多螢幕時 NSScreen.main 不一定是使用者正在看的那個
        guard let screen = Self.screenUnderMouse() else { return }
        let screenFrame = screen.visibleFrame
        let x = screenFrame.midX - panelWidth / 2
        let y = screenFrame.maxY - panelHeight - 12
        panel?.setFrame(NSRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true, animate: true)
        panel?.orderFrontRegardless()
        settingsStore?.hasCustomOverlayPosition = false
        // 開了「閒置時隱藏」：先讓使用者看到新位置再藏回去
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.applyIdleVisibility() }
    }

    static func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    @objc private func openSettings(_ sender: NSMenuItem) {
        openSettings()
    }

    /// 開啟（或帶到前景）設定視窗；可指定分頁
    func openSettings(tab: SettingsTab? = nil) {
        if let tab { SettingsNavigation.shared.tab = tab }
        if let existing = settingsWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsView()
            .environment(\.managedObjectContext, PersistenceController.shared.container.viewContext)
            .environmentObject(settingsStore ?? SettingsStore())

        let hostingView = NSHostingView(rootView: settingsView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = L10n.Overlay.settingsWindowTitle
        window.contentView = hostingView
        window.minSize = NSSize(width: 1000, height: 600)

        // Auto-size window to fit content
        let fittingSize = hostingView.fittingSize
        window.setContentSize(NSSize(
            width: max(fittingSize.width, 820),
            height: max(fittingSize.height, 600)
        ))
        window.center()

        NSApp.setActivationPolicy(.regular)
        restoreAccessoryPolicyOnClose(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        settingsWindow = window
    }

    // MARK: - Activation Policy

    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// 視窗關閉時若已沒有其他一般視窗，把 activation policy 改回 .accessory（不留 Dock 圖示 / ⌘Tab）
    private func restoreAccessoryPolicyOnClose(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        if let old = closeObservers[key] { NotificationCenter.default.removeObserver(old) }
        closeObservers[key] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if let token = self?.closeObservers.removeValue(forKey: key) {
                    NotificationCenter.default.removeObserver(token)
                }
                Self.restoreAccessoryPolicyIfNoWindows(closing: window)
            }
        }
    }

    /// 除了 `closing` 之外已沒有可見（或最小化）的一般視窗 → 改回 .accessory。AppDelegate 的引導 / 教學視窗也共用。
    static func restoreAccessoryPolicyIfNoWindows(closing: NSWindow?) {
        DispatchQueue.main.async {
            let hasOtherWindow = NSApp.windows.contains { window in
                window !== closing
                    && !(window is NSPanel)
                    && window.styleMask.contains(.titled)
                    && (window.isVisible || window.isMiniaturized)
            }
            if !hasOtherWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    // MARK: - Transient Notice

    private var noticePanel: NSPanel?
    private var noticeDismissWork: DispatchWorkItem?

    /// 在膠囊附近短暫顯示一則提示（例如「已學習 X → Y」），可附一個動作按鈕（預設「撤銷」）；不搶焦點。
    func showTransientNotice(
        text: String,
        icon: String = "book.closed",
        duration: TimeInterval = 3,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        noticeDismissWork?.cancel()
        noticePanel?.orderOut(nil)

        let view = TransientNoticeView(
            text: text, icon: icon,
            actionTitle: action == nil ? nil : (actionTitle ?? L10n.Overlay.undo)
        ) { [weak self] in
            action?()
            self?.hideTransientNotice()
        }
        let hosting = OverlayHostingView(rootView: view)
        let size = hosting.fittingSize

        let notice = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        notice.isReleasedWhenClosed = false
        notice.level = .floating
        notice.isOpaque = false
        notice.backgroundColor = .clear
        notice.hasShadow = true
        notice.hidesOnDeactivate = false
        notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        notice.contentView = hosting

        var origin: NSPoint
        if let panel, panel.isVisible {
            // 膠囊在 panel 中央；提示放在膠囊下方
            origin = NSPoint(x: panel.frame.midX - size.width / 2, y: panel.frame.midY - 60 - size.height)
            // 膠囊靠近螢幕下緣時改放上方，否則提示會蓋住膠囊
            if let visible = panel.screen?.visibleFrame, origin.y < visible.minY {
                origin.y = panel.frame.midY + 60
            }
        } else if let screen = Self.screenUnderMouse() {
            origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 80)
        } else {
            origin = NSPoint(x: 200, y: 200)
        }
        origin = clampToVisibleScreen(NSRect(origin: origin, size: size)).origin
        notice.setFrameOrigin(origin)
        notice.orderFrontRegardless()
        noticePanel = notice

        let work = DispatchWorkItem { [weak self] in self?.hideTransientNotice() }
        noticeDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hideTransientNotice() {
        noticeDismissWork?.cancel()
        noticeDismissWork = nil
        noticePanel?.orderOut(nil)
        noticePanel = nil
    }

    @objc private func showAbout(_ sender: NSMenuItem) {
        let aboutView = AboutView()
        let hostingView = NSHostingView(rootView: aboutView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = L10n.Common.about
        window.contentView = hostingView
        window.center()

        NSApp.setActivationPolicy(.regular)
        restoreAccessoryPolicyOnClose(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp(_ sender: NSMenuItem) {
        NSApp.terminate(nil)
    }
}

// MARK: - Transient Notice View

private struct TransientNoticeView: View {
    let text: String
    let icon: String
    let actionTitle: String?
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                Button(actionTitle, action: onAction)
                    .buttonStyle(.borderless)
                    .font(.callout.weight(.semibold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(4)
    }
}
