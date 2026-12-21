# Changelog

All notable changes to OpenWritr will be documented in this file.

Each release's notes on GitHub are generated from its section here, and the
broker publication handoff fails when the section for a tag is missing or empty.

## [Unreleased]

## [1.8.0] — 2026-12-21

### Added
- Choose Parakeet, Cohere Transcribe 2 Nano, or Cohere Transcribe 2 Full in Settings. All three transcribe on-device. OpenWritr downloads a model only when you select it, including on first use.
- Parakeet Ultra is an additional on-device transcription option in Settings, using Core ML with the Neural Engine enabled. Existing model selections are unchanged.
- Cohere models can optionally remove some fillers and repetitions without a separate cleanup request. Unused transcription models can be removed from Settings to reclaim disk space.
- Review the new version's release notes in OpenWritr before installing an update.

## [1.7.5] — 2026-10-29

### Fixed
- Typing into Windows App (**Type Text in Remote Desktop Apps**) now produces shifted characters correctly. OpenWritr's simulated Shift key did not mark which Shift key was pressed, so the remote PC could receive the unshifted key instead: on a German layout `?` arrived as `ß`. Shift is now sent as the left Shift key, like a real key press

## [1.7.4] — 2026-10-13

### Fixed
- Dictation works with Bluetooth headsets such as AirPods Pro and AirPods Max. The microphone is now captured through an input-only Core Audio callback instead of `AVAudioEngine`, which tied the capture to the output device: a headset switching to its microphone profile stopped the engine and lost the start of the recording, and selecting the built-in microphone while a headset was the output could deliver no audio at all
- Recording starts faster (about 70 ms instead of about 250 ms on the built-in microphone)
- The start tone and the Listening overlay now wait for the first audio, so with a Bluetooth headset they appear when speech is actually being captured. Before, the tone played as soon as the capture was requested, while the headset was still switching its output profile, and was not heard. The capture records the whole time, so nothing is lost while waiting

### Added
- **Keep Last Dictation** in the menu bar menu. When it is on, OpenWritr keeps the text of the last dictation in memory only, never on disk or in the logs, and **Paste Last Dictation** pastes it again into the app in front. Use it when a long dictation could not be pasted because the target window was gone. It follows the same rules as a fresh dictation (typing in Windows App when that setting is on), pastes even with Auto-Paste off, and applies to clipboard-only recordings too. Turning the setting off or quitting discards the text. Off by default

### Changed
- Microphone capture no longer depends on the output device

## [1.7.3] — 2026-10-13

### Fixed
- Switching between Dock Only and Dock and Menu Bar no longer fails. macOS refuses to set an activation policy that is already in effect, and both Dock modes use the same one, so the change was rejected
- OpenWritr no longer logs "Failed to restore app presence mode menuBarOnly" on every launch; applying the policy the app already has is no longer treated as a failure

### Changed
- Microphone error logs now include a privacy-safe device summary (how the microphone was chosen, transport such as Bluetooth or USB, channels, sample rate, whether another app is using it, and microphone permission) so Core Audio failures can be diagnosed without asking for details. Device names and identifiers are never logged

### Added
- Experimental setting **Type Text in Remote Desktop Apps**. Windows App copies the Mac clipboard to the remote PC only after you leave its window, so an automatic paste could insert old text. With the setting on, and Windows App frontmost, OpenWritr types the text key by key using your current Mac keyboard layout instead and leaves the clipboard untouched. The remote PC needs the same layout; characters without a plain key (emoji, Option-layer symbols) are skipped. Off by default

## [1.7.2] — 2026-10-09

### Fixed
- Apple Intelligence can be selected again. The 1.7.0 and 1.7.1 release builds were made with an SDK older than macOS 26, which compiled Apple Intelligence out, so Settings reported it as unavailable on every Mac

### Changed
- Settings now says when a build was compiled without Apple Intelligence support instead of blaming the macOS version
- CI and the local build script fail when the executable does not link FoundationModels, and the notarization broker builds OpenWritr with Xcode 26 and applies the same check

## [1.7.1] — 2026-10-09

### Fixed
- Copilot cleanup uses explicit low reasoning effort for GPT-6 Luna and a bounded 90-second timeout instead of 30 seconds, reducing premature failures during slow CLI startup or provider responses
- Settings activates and comes to the foreground on every menu or Command-comma open, including when reopening an existing window; closing the last window keeps the utility running
- Disabled tools for Copilot transcript cleanup and explicitly separated cleanup instructions from untrusted transcript text

### Changed
- Updated the Copilot model picker to GPT-6 Luna, Gemini 3.8 Flash, Claude Haiku 5.5, and GPT-5.4 Mini; MAI Code 1.1 Flash remains available
- Refreshed standard-context pricing and price tiers from GitHub's October 9 model catalog
- Migrated predecessor Copilot selections and custom prompts within each model family while retaining originals and existing successor customizations
- Tightened bundled cleanup instructions to preserve dictated instructions as text, make minimal edits, retain facts and negation, and consistently handle filler-only output

### Added
- Eight synthetic prompt-injection regression cases with strict text-preservation scoring and explicit per-model pass counts
- Optional offline Waza grading, model/prompt comparisons, and must-pass injection regression gates for captured cleanup evaluations

## [1.7.0] — 2026-10-09

### Added
- Clipboard-only dictation with Option + Fn or Option + Right Command, and Left Option + Right Option when Right Option is the recording key
- Independent Option/Shift latching, Clipboard/Copied overlay feedback, and clipboard-only output even with Auto-Paste disabled
- A Presence setting for choosing menu bar only, Dock only, or both, with changes applied immediately and restored at launch

### Fixed
- Clipboard-only output retains its destination through enhancement retry and raw-transcript recovery, and cannot be overwritten by an older delayed clipboard restore
- Delayed clipboard restoration failures are shown as a dismissible warning without interrupting a newer recording
- Auto-paste cancellation now shows a recoverable error instead of success when OpenWritr cannot preserve the existing clipboard, including unreadable plain text

## [1.6.5] — 2026-09-20

### Added
- The app bundle now carries its licence texts and third-party notices (`Contents/Resources/Licenses/`), plus its copyright, licence, description, repository, and issue-tracker links in its metadata
- A `--self-test` command-line option that transcribes an audio file with the built-in speech model and exits, used by the release smoke test
- Deterministic UI screenshot generation and a pull-request-only agentic Apple HIG review for maintainer-facing visual regression checks

### Fixed
- The Settings window now comes to the front however it is opened, including from the keyboard
- The model picker for OpenAI-compatible providers now has an accessible name for screen readers

## [1.6.4] — 2026-09-19

### Fixed
- Brought the Settings window to the front when opened and kept it on top of other windows (#42)

## [1.6.3] — 2026-09-19

### Fixed
- Padded very short recordings so they are transcribed instead of dropped (#40)
- Pasted the transcript even when the existing clipboard contents could not be read, instead of failing silently (#40)

### Changed
- Updated the FluidAudio speech framework from 0.13.6 to 0.15.7 (#34)

## [1.6.2] — 2026-09-19

### Fixed
- Transcription errors no longer block the overlay: it dismisses itself after 2.5 seconds and the hotkey can record again immediately (#39)

## [1.6.1] — 2026-09-16

### Fixed
- Removed the update attestation policy that made every in-app update check fail (#31, #32). 1.6.0 cannot update itself and has to be replaced manually once.

## [1.6.0] — 2026-09-16

### Added
- In-app updates: OpenWritr checks GitHub Releases about every 24 hours (Settings → Updates) and installs newer Developer ID-signed builds in place. A manual check is available from the menu bar and Settings (#30)

## [1.5.1] — 2026-09-16

### Fixed
- Explicit microphone selections now bind directly to the capture input, so the chosen device is the one recorded from

## [1.5.0] — 2026-08-15

### Added
- Unified voice-reactive waveform overlay for listening, transcribing, enhancing, done, and error states
- Apple Intelligence cleanup provider (macOS 26+, on-device)
- Model-tuned cleanup prompts, stored per provider and model
- Always-enhanced recording mode, with Shift as a one-recording bypass
- Cleanup-model evaluation tooling

### Changed
- Resilient microphone routing that follows System Default changes

## [1.4.0] — 2026-08-11

### Added
- Added an About OpenWritr window with installed version/build information
- Added direct links to the project website, source repository, issue reporting, releases, and MIT license
- Added open-source, maintainer, and copyright attribution inside the app

## [1.3.0] — 2026-08-11

### Changed
- Activated the microphone input engine only during an accepted push-to-talk recording instead of keeping it active while OpenWritr was idle
- Added a visible microphone preparation state and generation-safe asynchronous capture startup
- Added typed microphone recovery actions and clearer input-device status in the menu and Settings

### Fixed
- Serialized CoreAudio lifecycle and device-change handling to prevent overlapping engine rebuilds and stale-device restart loops
- Preserved rapid hotkey release during microphone startup and prevented stale capture operations from changing newer app state
- Prevented queued capture starts after shutdown and hardened callback, continuation, and capture-generation cleanup
- Preserved and restored the original macOS system input safely across repeated custom-device recordings and device disconnections
- Rejected input-device changes while capture is active so microphone ownership cannot be stranded

## [1.2.1] — 2026-07-24

### Fixed
- Made model readiness, permission, and runtime failures report accurate errors with reliable retry paths
- Handled transcription and enhancement failures without reusing invalid output, while accepting a successful empty enhancement
- Hardened Copilot CLI execution with nvm/fnm discovery, concurrent pipe draining, enforced timeouts, and process cleanup
- Restored temporary system microphone changes on every exit path and made the audio lifecycle safer across starts, stops, and failures
- Preserved clipboard contents losslessly with race-safe restoration, including pending restoration during app shutdown
- Improved build checks, privacy and installation guidance, and release artifact preparation and verification

## [1.2.0] — 2026-04-23

### Added
- Dedicated Settings window for recording, enhancement, and app preferences
- OpenAI-compatible enhancement provider with refreshable model discovery
- Configurable enhancement prompt shared by Copilot and OpenAI-compatible cleanup
- Keychain-backed storage for the optional enhancement API key
- Separate shortcut paths for normal and enhanced capture: hotkey for raw transcription, Shift + hotkey for enhancement

### Changed
- Simplified menu bar copy and moved advanced controls out of the compact menu
- Enlarged and decluttered the recording HUD for better visibility while dictating
- Improved enhancement feedback with provider/model tracking and user-visible warnings
- Updated the build/sign flow to reuse a stable macOS signing identity so permissions survive rebuilds
- Updated FluidAudio integration for the current release API

### Fixed
- Restored clipboard contents after auto-paste without duplicating the pasted text
- Reduced truncated recordings on key release by waiting briefly for capture buffers to settle
- Improved fallback handling when a selected input device disappears
- Fixed Shift + hotkey detection by evaluating modifier state synchronously in the event tap

## [1.1.0] — 2026-02-26

### Added
- Enhanced Mode with GitHub Copilot cleanup after transcription
- Support for GPT-4.1, GPT-5 Mini, and Claude Haiku 4.5 as enhancement models

### Fixed
- Improved Node.js PATH resolution for GUI app launches so the Copilot CLI can be found reliably
- Hardened Copilot binary discovery for enhancement requests

## [1.0.0] — 2026-02-24

### Added
- Push-to-talk voice-to-text via Fn (Globe) key
- NVIDIA Parakeet TDT 0.6B v3 model via FluidAudio / CoreML
- Automatic transcription pasting into focused app
- Floating translucent overlay showing recording/transcribing state
- Audio cues for start/stop recording
- Auto-Paste toggle
- Sound Effects toggle
- Launch at Login via SMAppService
- Silence and short recording detection (ignores < 0.3s or silent audio)
- Automatic model download on first launch (~460 MB)
- Menu bar only app (no dock icon)
- Apple HIG compliant UI
- GitHub Pages landing page
