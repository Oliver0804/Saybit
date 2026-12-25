//
//  ProcessingModeTests.swift
//  speakertpyerTests
//
//  僅原文模式 / 快速模式。會建立 SettingsStore 並改動 UserDefaults，
//  所以只在隔離的家目錄執行（scripts/test-isolated.sh），平常跑測試會略過，不碰使用者的設定。
//

import Foundation
import Testing
@testable import Saybit

private let isIsolated = ProcessInfo.processInfo.environment["SAYBIT_ISOLATED_TESTS"] == "1"

private final class CountingServer: URLProtocol {
    nonisolated(unsafe) static var count = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.count += 1
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{\"content\":\"好\"}}]}\n\ndata: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite(.serialized, .enabled(if: isIsolated))
struct ProcessingModeTests {

    private func run(raw: Bool, fast: Bool, selected: String? = nil, mode: String? = nil) async throws -> String? {
        let store = SettingsStore()
        store.customProviders = [.custom(id: "custom-mode", name: "T", baseURL: "http://localhost:9/v1/chat/completions")]
        store.selectedProviderID = "custom-mode"
        store.selectedModel = "m"
        store.enableRawTextOnly = raw
        store.enableFastMode = fast
        CountingServer.count = 0
        let refiner = TextRefiner(settingsStore: store, llmClient: OpenRouterClient(protocolClasses: [CountingServer.self]))
        let outcome = try await refiner.refine(
            RefineRequest(transcript: "明天開會", selectedText: selected, contextIdentifier: "", modeInstructions: mode),
            onPartial: { _ in }, onUsage: { _ in }
        )
        guard case .text(let text) = outcome else { return nil }
        return text
    }

    @Test func bothOffByDefault() {
        for key in ["enableRawTextOnly", "enableFastMode"] { UserDefaults.standard.removeObject(forKey: key) }
        let store = SettingsStore()
        #expect(!store.enableRawTextOnly)
        #expect(!store.enableFastMode)
    }

    @Test func rawTextOnlyNeverCallsProvider() async throws {
        #expect(try await run(raw: true, fast: true) == "明天開會")
        #expect(try await run(raw: true, fast: false, selected: "選取") == "明天開會")
        #expect(try await run(raw: true, fast: false, mode: "翻譯成英文") == "明天開會")
        #expect(CountingServer.count == 0)
    }

    /// iOS 沒有 API Key 時：設定沒開僅原文，但單次請求走同一條路徑
    @Test func rawRequestNeverCallsProvider() async throws {
        let store = SettingsStore()
        store.selectedProviderID = "openrouter"
        store.enableRawTextOnly = false
        CountingServer.count = 0
        let refiner = TextRefiner(settingsStore: store, llmClient: OpenRouterClient(protocolClasses: [CountingServer.self]))
        let outcome = try await refiner.refine(
            RefineRequest(transcript: "明天開會", selectedText: nil, contextIdentifier: "", rawTextOnly: true),
            onPartial: { _ in }, onUsage: { _ in }
        )
        guard case .text(let text) = outcome else { Issue.record("應回傳文字"); return }
        #expect(text == "明天開會")
        #expect(CountingServer.count == 0)
        #expect(!store.enableRawTextOnly)
    }

    @Test func ollamaUsesItsOwnBaseURL() {
        let store = SettingsStore()
        store.selectedProviderID = "ollama"
        store.lmStudioBaseURL = "http://192.168.1.10:1234"
        store.ollamaBaseURL = ""
        #expect(store.selectedProvider.baseURL == "http://localhost:11434/v1/chat/completions")
        store.ollamaBaseURL = "http://192.168.1.20:11434/"
        #expect(store.selectedProvider.baseURL == "http://192.168.1.20:11434/v1/chat/completions")
    }

    @Test func rawTextOnlyNeedsNoKey() {
        let store = SettingsStore()
        store.selectedProviderID = "openrouter"
        store.enableRawTextOnly = true
        #expect(!store.isAPIKeyMissing)
    }

    @Test func fastModeSkipsIntentCall() async throws {
        #expect(try await run(raw: false, fast: true) == "好")
        #expect(CountingServer.count == 1)
        #expect(try await run(raw: false, fast: false) == "好")
        #expect(CountingServer.count == 2)
    }
}
