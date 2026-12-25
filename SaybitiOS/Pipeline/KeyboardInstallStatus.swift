//
//  KeyboardInstallStatus.swift
//  SaybitiOS
//
//  判斷 Saybit 鍵盤的安裝進度，讓引導能顯示「做到哪一步」。
//

import Foundation

enum KeyboardInstallStatus {
    /// 使用者是否已在系統設定加入 Saybit 鍵盤（系統把啟用中的鍵盤清單放在 AppleKeyboards）
    static var isAdded: Bool {
        guard let appID = Bundle.main.bundleIdentifier,
              let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") else { return false }
        return keyboards.contains { $0.hasPrefix(appID + ".") }
    }

    /// 鍵盤曾在「允許完整取用」下開啟過。App 無法直接查詢這個權限，
    /// 只能等鍵盤寫入 App Group 才知道；使用者之後關掉權限也不會反映在這裡。
    static var hasConnected: Bool {
        // 移除鍵盤會一併撤銷權限，舊的連線紀錄就不算數
        isAdded && KeyboardBridge.shared.keyboardConnectedAt != nil
    }
}
