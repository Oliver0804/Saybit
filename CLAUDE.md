# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Two separate apps in this repo

- **`speakertpyer/`** — the native macOS SwiftUI menu-bar app (bundle `com.bashcat.speakertpyer`). Everything below in this file describes it.
- **`saybit-desktop/`** — a **separate** Tauri 2.0 cross-platform (Windows/macOS/Linux) app (bundle `com.oliver.saybit-desktop`), React + Rust. Same product concept, no shared code. It has its own `saybit-desktop/CLAUDE.md` — read that when working there. Don't confuse the two: launching `/Applications/Saybit.app` runs the native app, not the Tauri build.

## Rust-native desktop app (`saybit-rs/`)

- Cargo workspace replacing the Tauri app for Windows / Linux / macOS: `crates/saybit-core` (no GUI: audio capture via cpal, STT engines, LLM client, pipeline state machine, SQLite storage, injection, platform glue) and `crates/saybit-app` (egui/eframe 0.37: tray, global hotkeys, floating capsule as a deferred viewport, onboarding, settings pages). Own `README.md`; the cross-module contract is `crates/saybit-core/src/types.rs` — add fields/variants there, never rename.
- Build from `saybit-rs/`. sherpa-onnx is linked statically on macOS only; Windows and Linux use the dynamic libraries that `sherpa-rs-sys` copies next to the binary (Windows static libs are /MT and clash with whisper.cpp's /MD). CI caches `~/.cache/sherpa-rs` etc. — without it the second run can't find `-lsherpa-onnx-c-api`. `cargo clippy --workspace --all-targets -- -D warnings` must stay clean on Rust 1.99 (CI). `SAYBIT_SMOKE=1 cargo run -p saybit-app` opens the windows with fake pipeline states for 30 s without hotkeys/tray/mic.
- Same invariants as the native app (generation counter, inject target check, URL gating via `url_scheme_decision`, sensitive logs, no store deletion). macOS shares the SenseVoice model dir with the Swift app (`~/Library/Application Support/Saybit/SherpaModels`). Linux links sherpa-onnx dynamically: the `.so` files are packaged via `packaging/Packager.linux-extra.toml` and found through the rpath in `crates/saybit-app/build.rs`.
- Not ported (platform limits): Apple on-device LLM, screen-context OCR, auto-learn dictionary, per-sender URL allowlist.

## iOS app (same Xcode project)

- Targets `SaybitiOS` (app, bundle `com.bashcat.speakertpyer`, scheme `SaybitiOS`) + `SaybitKeyboard` (keyboard extension, `com.bashcat.speakertpyer.keyboard`). App Group `group.com.bashcat.speakertpyer`.
- `SaybitiOS` compiles `speakertpyer/` too, minus macOS-only files listed in the "Exceptions for speakertpyer folder in SaybitiOS target" set in pbxproj (App/, UI/, Accessibility/, HotKey/, Update/, VoicePipeline, BackgroundSTTEngine, MicLevelTester, Assets). **A new macOS-only file under `speakertpyer/` must be added to that exception list** (or wrapped in `#if os(macOS)`), otherwise the iOS build breaks.
- Shared LLM logic lives in `Core/LLM/TextRefiner.swift` (used by both macOS `VoicePipeline` and iOS `MobileVoicePipeline`) — change intent/refine behavior there, not in a pipeline.
- Keyboard extensions can't use the mic: the keyboard sends commands over `SaybitShared/KeyboardBridge` (App Group defaults + Darwin notifications); the main app records in the background (`UIBackgroundModes=audio`, "鍵盤待命" session with heartbeat) or is woken via `saybit://dictate?source=keyboard`. The keyboard needs "Allow Full Access".
- Keyboard state survives process death: `bridge.state` stays in the App Group when the app is killed, and iOS often recreates the keyboard after an app switch. Every `publish` stamps `lastActivityAt`; the keyboard must check `isActiveStateStale()` before showing recording/processing, and a fresh instance shows `unseenError()`. Only the instance registered as `activeKeyboardID` may consume results: when a host app is killed, its keyboard instance never gets `viewWillDisappear` and would otherwise steal the result into a dead text field. On LLM failure the raw transcript is published with `isRaw = true` — offered as a button, never auto-inserted, and never when text was selected (the transcript is then an instruction).
- No API key on iOS: dictation still works — `MobileVoicePipeline.process()` sets `RefineRequest.rawTextOnly`, which takes the same branch as `enableRawTextOnly` in `TextRefiner` without changing the setting, and shows a hint. With selected text it still fails up front (the transcript is an instruction and would overwrite the selection).
- First-time permissions are requested by `MobileVoicePipeline` when recording/standby starts (users can skip onboarding; until asked, iOS Settings has no toggle to point them to). Errors with a fix set `remedy`, which drives the button on the error card.
- Offline STT engine `STTEngine.sherpaSenseVoice` (iOS only, case is `#if os(iOS)`): sherpa-onnx SenseVoice int8 + Silero VAD in `SaybitiOS/STT/`. Prebuilt static xcframeworks live in gitignored `Vendor/sherpa-onnx/` — **run `scripts/fetch-sherpa-onnx.sh` once after cloning** or the iOS build fails (bridging header can't find `c-api.h`). This is the one deliberate exception to "no external packages". The ~240MB model is downloaded at runtime by `SherpaModelManager` (Application Support, excluded from backup). All sherpa objects live on `SherpaWorker`'s serial queue — never touch them from another thread.

## Feature notes (macOS)

- **Voice modes** (`Models/VoiceMode.swift`, `settingsStore.voiceModes`): per-mode instructions + own hotkey. Mode hotkeys share the main event tap via `GlobalHotKeyManager.extraBindings` (exact modifier match, checked before the main hotkey). A mode skips Stage 1 intent classification (`RefineRequest.modeInstructions` → `SystemPrompts.forMode`).
- **URL scheme** `saybit://toggle|start|stop|cancel[?mode=Name]`, plus `saybit://settings?tab=<SettingsTab rawValue>` (opens settings on that tab, no refocus; handy for screenshotting each tab) — declared in `Config/Saybit-macOS-Info.plist` (merged with the generated plist). Opening a URL activates Saybit, so `AppDelegate` re-activates the last external app before handling. LaunchServices won't bind the scheme for builds run from DerivedData/tmp; test with `open -a <path>/Saybit.app "saybit://toggle"`.
- **Apple on-device LLM**: provider id `apple-on-device`; `OpenRouterClient` routes it to `AppleOnDeviceLLM` (FoundationModels) instead of HTTP.
- **Dictionary at recognition time**: `DictionaryHints` feeds preferred spellings to Apple Speech `contextualStrings` and does literal term→preferred replacement (ASCII terms whole-word) in `TextRefiner` before the LLM.
- **Auto-learn dictionary** (`DictionaryAutoLearner`): watches the focused AX element ~30s after inject; learns only a single short replacement inside the injected range (no pure inserts/deletes, no punctuation, CJK expanded to ≥2 chars).
- **Screen context** (`ScreenContextCapture`): OCR of the frontmost window via ScreenCaptureKit + Vision, sent as `screen_context`; off by default, needs Screen Recording permission.
- **Ducking** (`SystemAudioDucker`): lowers system output volume while recording; pending restore stored in UserDefaults and applied on next launch.
- **File transcription** tab (`UI/Transcribe/FileTranscriptionView`, `SherpaFileTranscriber`): AVAssetReader → 16k PCM → VAD → SenseVoice, separate recognizer instance.
- Don't run end-to-end dictation tests with Smart Send on while the user is in another app — it will type into and send in whatever app has focus.

## Invariants from the 2026-11-03 code review (see `docs/CODE-REVIEW-2026-11-03.md`)

- **Pipeline generation**: `VoicePipeline.generation` increments on every `startRecording()` / `cancelRecording()`. Every async continuation (STT finish, LLM `await`, `onPartial`, autoReset, Smart Send) must `guard isCurrent(gen)`. `startRecording()` is a no-op in `.recording`/`.processing`; `cancelRecording()` works in `.processing` too. The STT backend actually started is snapshotted in `activeSTT` — stop/cancel never read `settingsStore.sttEngine`.
- **Inject target check**: `startRecording()` records `targetPID`; `performInject(verifyTarget:)` and the Smart Send Enter compare the frontmost pid and fall back to `.previewing` / cancel. Terminal targets and sessions that used screen context never Smart Send. Pass `session.appContext` to `TextInjector.inject(_:mode:context:)`; call `TextInjector.cancelTyping()` when a session ends.
- **URL scheme / Intents are gated**: `AppDelegate` resolves the sender via `keySenderPIDAttr`; unknown senders get an NSAlert, remembered in `settingsStore.urlSchemeAllowedSenders`; `enableURLSchemeControl` turns it off; onboarding-in-progress blocks recording. `settings` is exempt.
- **Logging**: anything containing transcript / selected text / LLM output / dictionary terms goes through `AppLogger.sensitive(_:category:)` (memory only; disk + export show `[內容已遮罩, N 字]`) or is truncated to length + 20 chars. Never log API keys.
- **LLM request hygiene**: `LLMProvider.validateBaseURL` rejects non-https remote endpoints before the key is read; `existing_text` / `screen_context` are wrapped in tags and the system prompt carries `SystemPrompts.dataIsolationRule`; stream Tasks set `continuation.onTermination` and cancellation surfaces as `CancellationError` (pipelines must check `Task.isCancelled` before writing `.error`).
- **LLM failure never loses the transcript**: without selected text, a failed/empty LLM call puts the raw transcript in `.previewing` (`session.rawFallbackReason` / Rust `raw_fallback`), saved to history first, never auto-confirmed or Smart Sent; with selected text it stays `.error` + retry (the transcript is an instruction). Provider quirks (rejected params, leading `<think>`) live in `LLMCompatibility.swift` / `llm/compat.rs` — keep the two in sync.
- **Processing modes** (both off by default; Swift `enableRawTextOnly` / `enableFastMode`, Rust `raw_text_only` / `enable_fast_mode`): decided only in `TextRefiner.refine` / `refiner::refine`. Raw text only returns the dictionary-corrected transcript and must never reach an LLM, provider settings or the key store — new key checks go through `settingsStore.isAPIKeyMissing`, and any new LLM feature must be disabled in it. Fast mode skips Stage 1 only.
- **Core Data**: `Persistence` never deletes a store on load failure — corrupt stores are moved to `Saybit/corrupt-<ts>/` and `PersistenceController.pendingUserNotice` is shown by `AppDelegate`; non-corruption errors fall back to an in-memory store. Use `saveOrRollback`.
- **Audio threads**: render-thread consumers (`SpeechRecognizer`, `BackgroundSTTEngine`, `WhisperSTTClient`, `SherpaSTTEngine`) read shared state under `UnfairLock` / their own ring buffer; `SilenceDetector` is lock-protected; `SharedAudioEngine.addConsumer` replays the pre-buffer *before* registering. Keep `PreBufferRing`'s "no heap allocation on the render thread" rule.
- **Auto-learn** is off by default; `DictionaryAutoLearner` refuses numeric/date edits and far Latin edits, and shows an undo notice via `OverlayWindowController.showTransientNotice`.
- **Hotkey recording** always goes through `GlobalHotKeyManager.startRecording(timeout:completion:)` (10 s auto-cancel, `onRecordingCancelled`); UI must cancel on disappear.
- **Esc cancels only while `.recording` / `.processing`** and only when `enableEscCancel` is on (`AppDelegate.escapeCancels`): `GlobalHotKeyManager.onEscape` must return `false` in every other state, otherwise Esc is swallowed system-wide. The Rust app registers Esc only in those states (`hotkeys::escape_cancels` → `HotkeyService::sync_escape`).
- **Onboarding trial** (`VoicePipeline.toggleTrial` / Rust `PipelineCommand::ToggleTrial`): `isTrial` sessions never capture context, inject, write history or set `lastErrorContext` (a retry from the capsule would otherwise type for real), and work without an API key.
- **Capsule visibility** with `hideCapsuleWhenIdle` is decided only by `OverlayWindowController.applyIdleVisibility` (Rust: `overlay::hides_capsule`); don't `orderFront` the panel elsewhere.
- **Capsule layout**: the capsule is wrapped in `.fixedSize()`, so any variable-length `Text` must sit inside `MaxWidthLayout` or it grows past the 900 pt panel and gets clipped. The panel is mostly transparent: `clampPanel` only keeps the capsule itself on screen and `keepCapsuleOnScreen` shifts wide content inward.
- **iOS keyboard handshake**: `saybit://dictate?source=keyboard` only opens standby when `KeyboardBridge.takeRecentStartCommand` finds a start command ≤ 5 s old; results/partials/selected text are cleared from the App Group after consumption.

## Build & Run

```bash
# Build (via XcodeBuildMCP)
mcp__XcodeBuildMCP__build_macos

# Build & Run
mcp__XcodeBuildMCP__build_run_macos

# Unit tests without launching the app or touching the user's logs / history / settings
scripts/test-isolated.sh

# Kill running instance before relaunch
pkill -f "speakertpyer"
```

Xcode project uses `PBXFileSystemSynchronizedRootGroup` — new Swift files are auto-discovered, no need to edit pbxproj.

## Architecture

**Saybit** is a macOS menu bar app (LSUIElement) that converts speech to LLM-refined text and injects it into any focused application.

### Pipeline Flow

```
Hotkey → Recording (SpeechRecognizer) → STT transcript
  → LLM processing (OpenRouterClient, streaming)
  → TextInjector (Cmd+V paste into focused app)
  → Optional Smart Send (countdown → auto Enter)
```

### Key Layers

| Layer | Location | Role |
|-------|----------|------|
| Entry | `App/` | SaybitApp (@main, MenuBarExtra), AppDelegate (permissions, hotkey) |
| Pipeline | `Core/Pipeline/VoicePipeline.swift` | State machine orchestrator — the central coordinator |
| STT | `Core/SpeechRecognition/` | SpeechRecognizer (Speech framework), AudioLevelMonitor, AudioSessionManager |
| LLM | `Core/LLM/` | OpenRouterClient (actor, streaming), SystemPrompts, LLMPayload |
| Accessibility | `Core/Accessibility/` | TextExtractor (AX API), TextInjector (CGEvent Cmd+V / Enter) |
| HotKey | `Core/HotKey/` | GlobalHotKeyManager (event tap) |
| Models | `Models/` | TranscriptionSession (@Observable state machine), enums |
| Storage | `Storage/` | SettingsStore (UserDefaults), Persistence (Core Data), KeychainHelper |
| UI | `UI/` | Overlay (floating NSPanel capsule), Settings, MenuBar, History, Onboarding |

### State Machine

`TranscriptionSession.State`: `.idle` → `.recording` → `.processing` → `.done` → `.confirming(remaining:)` → `.idle`

### Settings Pattern

All settings are `@Published` with `didSet` → `UserDefaults`. No Core Data for settings. Core Data is for history (TranscriptionRecord), dictionary (PersonalDictionaryEntry), and snippets (SnippetEntry).

### Overlay Window

`OverlayWindowController` manages a floating NSPanel. Right-click context menu is handled via `NSEvent.addLocalMonitorForEvents` (SwiftUI intercepts rightMouseDown). Settings window is created as direct NSWindow (MenuBarExtra apps can't use `showSettingsWindow:` from NSPanel context menus).

## Conventions

- UI language: Traditional Chinese (繁體中文)
- Settings UI uses `GlassCard` + `GlassSectionHeader`; rows inside a card use `SettingToggle` / `SettingRow` / `SettingSlider` / `SettingDescription` / `SettingIndent` (in `SettingsView.swift`) so switches stay right-aligned and descriptions use `.callout`. Don't hand-roll `Toggle` + `Text(.body)` pairs.
- Settings tab selection lives in `SettingsNavigation.shared`; open settings via `OverlayWindowController.shared.openSettings(tab:)` (menu bar, overlay menu and URL all use it). Each `SettingsTab` has `searchKeywords` so sidebar search can dim/jump across tabs — add keywords there when adding a card.
- No external SPM packages — all system frameworks
- API key stored in Keychain via `KeychainHelper`
- Logs written to `~/Library/Application Support/Saybit/logs/` (JSONL, 7-day retention)

## Known Gotchas

- `NSWindow.isReleasedWhenClosed` must be set to `false` for programmatically created settings windows, otherwise the strong reference becomes a dangling pointer after close
- `scaleEffect` must be applied **before** `clipShape`/`background` in SwiftUI, otherwise only content scales but the capsule shape stays unchanged
- The overlay NSPanel size (840x160) must accommodate the maximum capsule scale (2x)
