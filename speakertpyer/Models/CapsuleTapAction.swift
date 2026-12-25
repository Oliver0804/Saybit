//
//  CapsuleTapAction.swift
//  speakertpyer
//

import Foundation

/// 點一下待命中的膠囊要做什麼
enum CapsuleTapAction: String, CaseIterable, Identifiable {
    /// 直接開始錄音，再點一次結束
    case record
    /// 進入持續聆聽，偵測到說話才錄音
    case listen

    var id: String { rawValue }

    var displayName: String { L10n.capsuleTapAction(self) }
}
