//
//  KeyboardSessionController.swift
//  SaybitiOS
//
//  「鍵盤待命」session：在指定時間內讓 App 於背景保持 audio engine 運行
//  （UIBackgroundModes=audio），鍵盤按下麥克風時不必再跳回 App 就能直接錄音。
//  期間每秒寫一次心跳到 App Group，讓鍵盤判斷 session 是否還活著。
//

import Foundation
import Observation

@Observable
final class KeyboardSessionController {
    private(set) var isActive = false
    private(set) var expiresAt: Date?
    /// 給 UI 倒數用，每秒更新
    private(set) var now = Date()

    /// 由 pipeline 提供：目前是否正在錄音 / 處理（忙碌時不會過期關閉）
    @ObservationIgnored var isBusy: () -> Bool = { false }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let bridge = KeyboardBridge.shared
    @ObservationIgnored private let log = AppLogger.shared

    var remaining: TimeInterval {
        guard let expiresAt else { return 0 }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    /// 最近一次啟動失敗的原因（給 UI 顯示）；成功啟動或使用者關閉時清掉
    private(set) var lastError: String?

    /// 啟動或延長 session；回傳是否處於待命中
    @discardableResult
    func activate(minutes: Int) -> Bool {
        let newExpiry = Date().addingTimeInterval(TimeInterval(minutes * 60))
        guard !isActive else {
            expiresAt = newExpiry
            bridge.sessionExpiresAt = newExpiry
            return true
        }

        // 沒有權限時 engine 仍可能「啟動成功」但收不到聲音，不能假裝待命中
        guard AudioSessionManager.isMicrophoneAuthorized else {
            lastError = "尚未允許麥克風權限，鍵盤待命沒有開啟。請到系統設定開啟 Saybit 的麥克風。"
            return false
        }

        SharedAudioEngine.shared.start()
        guard SharedAudioEngine.shared.isRunning else {
            log.error("鍵盤 session 啟動失敗：audio engine 無法啟動", category: "KeyboardSession")
            // 回滾：不能讓鍵盤以為 session 還有效
            expiresAt = nil
            bridge.sessionExpiresAt = nil
            bridge.clearHeartbeat()
            lastError = "無法啟動麥克風，鍵盤待命沒有開啟。請確認沒有其他 App 正在通話或錄音後再試一次。"
            return false
        }
        expiresAt = newExpiry
        bridge.sessionExpiresAt = newExpiry
        lastError = nil
        isActive = true
        bridge.beat()
        bridge.publish(state: .idle, partial: "")
        log.info("鍵盤待命 session 啟動 (\(minutes) 分鐘)", category: "KeyboardSession")

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        return true
    }

    func clearError() {
        lastError = nil
    }

    /// 使用後延長（有在用就不要斷）
    func touch(minutes: Int) {
        guard isActive else { return }
        expiresAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        bridge.sessionExpiresAt = expiresAt
    }

    func deactivate() {
        guard isActive else { return }
        timer?.invalidate()
        timer = nil
        isActive = false
        expiresAt = nil
        bridge.sessionExpiresAt = nil
        bridge.clearHeartbeat()
        if !isBusy() {
            SharedAudioEngine.shared.shutdown()
        }
        log.info("鍵盤待命 session 結束", category: "KeyboardSession")
    }

    private func tick() {
        now = Date()
        // engine 可能因中斷 / 權限被拿走而停止 —— 心跳只在真的能錄音時才寫
        if SharedAudioEngine.shared.isRunning {
            bridge.beat()
        }
        if let expiresAt, now >= expiresAt, !isBusy() {
            deactivate()
        }
    }
}
