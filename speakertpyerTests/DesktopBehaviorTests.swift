//
//  DesktopBehaviorTests.swift
//  speakertpyerTests
//
//  膠囊點擊、閒置隱藏與 Esc 取消的判斷規則
//

import Foundation
import Testing
@testable import Saybit

@MainActor
struct DesktopBehaviorTests {
    private static let states: [TranscriptionSession.State] = [
        .idle, .listening, .recording, .processing, .done, .previewing, .confirming(remaining: 2), .error("x"),
    ]

    @Test func escapeOnlyCancelsWhileRecordingOrProcessing() {
        for state in Self.states {
            let active = state == .recording || state == .processing
            #expect(AppDelegate.escapeCancels(enabled: true, state: state) == active)
            #expect(!AppDelegate.escapeCancels(enabled: false, state: state))
        }
    }

    @Test func capsuleHidesOnlyWhenIdleAndEnabled() {
        for state in Self.states {
            #expect(OverlayWindowController.hidesCapsule(enabled: true, state: state) == (state == .idle))
            #expect(!OverlayWindowController.hidesCapsule(enabled: false, state: state))
        }
    }

    @Test func tappingCapsuleFollowsSetting() {
        let tap = OverlayWindowController.tapResult
        #expect(tap(.idle, .record, true) == .startRecording)
        #expect(tap(.idle, .listen, true) == .startListening)
        for action in CapsuleTapAction.allCases {
            #expect(tap(.recording, action, true) == .stopRecording)
            #expect(tap(.listening, action, true) == .cancelListening)
            #expect(tap(.processing, action, true) == .ignored)
            // 引導未完成：不能開始，但可以停止
            #expect(tap(.idle, action, false) == .blocked)
            #expect(tap(.recording, action, false) == .stopRecording)
        }
    }
}
