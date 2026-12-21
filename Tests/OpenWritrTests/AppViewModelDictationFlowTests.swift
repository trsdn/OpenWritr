import CoreAudio
import Foundation
import Testing
@testable import OpenWritr

@MainActor
@Suite("AppViewModel dictation flow")
struct AppViewModelDictationFlowTests {
    @Test func normalTranscriptionPastesAndShowsDone() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("  Synthetic transcript.  ")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)

        #expect(dependencies.paster.pastedTexts == ["Synthetic transcript."])
        #expect(dependencies.overlay.didShowDone)
        #expect(viewModel.lastTranscription == "Synthetic transcript.")
        #expect(viewModel.state.isReady)
    }

    @Test func lastDictationIsNotKeptUnlessEnabled() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)
        await viewModel.pasteLastDictation()

        #expect(viewModel.lastDictation == nil)
        #expect(!viewModel.canPasteLastDictation)
        #expect(dependencies.paster.pastedTexts == ["Synthetic transcript."])
    }

    @Test(arguments: [false, true])
    func keptDictationCanBePastedAgain(autoPasteEnabled: Bool) async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.keepLastDictationEnabled = true
        viewModel.autoPasteEnabled = autoPasteEnabled

        await recordAndStop(viewModel)
        #expect(viewModel.canPasteLastDictation)
        await viewModel.pasteLastDictation()

        let expectedFirstPaste = autoPasteEnabled ? ["Synthetic transcript."] : []
        #expect(dependencies.paster.pastedTexts == expectedFirstPaste + ["Synthetic transcript."])
        #expect(viewModel.state.isReady)
    }

    @Test func dictationIsKeptWhenThePasteFailed() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")],
            pasteOutcomes: [.cancelled]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.keepLastDictationEnabled = true

        await recordAndStop(viewModel)
        #expect(dependencies.paster.pastedTexts.isEmpty)
        viewModel.dismissRuntimeError()
        await waitUntil { viewModel.state.isReady }
        await viewModel.pasteLastDictation()

        #expect(dependencies.paster.pastedTexts == ["Synthetic transcript."])
    }

    @Test func turningTheSettingOffDiscardsTheKeptDictation() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.setKeepLastDictation(true)
        defer { viewModel.setKeepLastDictation(false) }

        await recordAndStop(viewModel)
        #expect(viewModel.lastDictation == "Synthetic transcript.")
        viewModel.setKeepLastDictation(false)

        #expect(viewModel.lastDictation == nil)
        #expect(!viewModel.canPasteLastDictation)
    }

    @Test func shuttingDownDiscardsTheKeptDictation() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        viewModel.keepLastDictationEnabled = true

        await recordAndStop(viewModel)
        viewModel.shutdown()

        #expect(viewModel.lastDictation == nil)
    }

    @Test(arguments: [false, true])
    func clipboardOnlyDictationIsKeptForPastingToo(autoPasteEnabled: Bool) async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic copied transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.keepLastDictationEnabled = true
        viewModel.autoPasteEnabled = autoPasteEnabled

        await recordAndStop(viewModel, outputDestination: .clipboard)
        await viewModel.pasteLastDictation()

        #expect(dependencies.paster.copiedTexts == ["Synthetic copied transcript."])
        #expect(dependencies.paster.pastedTexts == ["Synthetic copied transcript."])
    }

    @Test(arguments: [false, true])
    func clipboardOnlyCopiesWithoutPasting(autoPasteEnabled: Bool) async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("  Synthetic copied transcript.  ")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.autoPasteEnabled = autoPasteEnabled

        await recordAndStop(viewModel, outputDestination: .clipboard)

        #expect(dependencies.paster.copiedTexts == ["Synthetic copied transcript."])
        #expect(dependencies.paster.pastedTexts.isEmpty)
        #expect(dependencies.overlay.didShowCopied)
        #expect(!dependencies.overlay.didShowDone)
        #expect(viewModel.state.isReady)
    }

    @Test func enhancementRetryKeepsClipboardDestination() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic raw transcript.")],
            enhancements: [
                enhancement(text: "Synthetic raw transcript.", didSucceed: false),
                enhancement(text: "Synthetic cleaned transcript.", didSucceed: true)
            ]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel, mode: .enhanced, outputDestination: .clipboard)
        #expect(dependencies.paster.copiedTexts.isEmpty)
        #expect(viewModel.recoverableOutputDestination == .clipboard)
        await viewModel.retryEnhancement()

        #expect(dependencies.paster.copiedTexts == ["Synthetic cleaned transcript."])
        #expect(dependencies.paster.pastedTexts.isEmpty)
        #expect(dependencies.overlay.didShowCopied)
        #expect(viewModel.recoverableOutputDestination == .standard)
    }

    @Test func rawRecoveryKeepsClipboardDestination() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic raw transcript.")],
            enhancements: [enhancement(text: "Synthetic raw transcript.", didSucceed: false)]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel, mode: .enhanced, outputDestination: .clipboard)
        await viewModel.useRawTranscription()

        #expect(dependencies.paster.copiedTexts == ["Synthetic raw transcript."])
        #expect(dependencies.paster.pastedTexts.isEmpty)
        #expect(dependencies.overlay.didShowCopied)
        #expect(viewModel.state.isReady)
    }

    @Test func alwaysEnhancedClipboardRespectsShiftBypass() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic bypass transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.alwaysEnhancedEnabled = true

        await recordAndStop(viewModel, mode: .enhanced, outputDestination: .clipboard)

        #expect(dependencies.enhancer.receivedTexts.isEmpty)
        #expect(dependencies.paster.copiedTexts == ["Synthetic bypass transcript."])
        #expect(dependencies.paster.pastedTexts.isEmpty)
    }

    @Test func failedClipboardWriteDoesNotShowSuccess() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic retained transcript.")],
            pasteOutcomes: [.cancelled]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        dependencies.paster.lastError = .writeFailed

        await recordAndStop(viewModel, outputDestination: .clipboard)

        #expect(dependencies.paster.copiedTexts.isEmpty)
        #expect(!dependencies.overlay.didShowCopied)
        #expect(!dependencies.overlay.didShowDone)
        #expect(isRuntimeError(viewModel.state, kind: .paste))
        #expect(viewModel.lastTranscription == "Synthetic retained transcript.")
    }

    @Test func failedOrSilentClipboardRecordingDoesNotCopy() async {
        for transcription in [FakeTranscriber.Behavior.failure(TestFailure.expected), .success("  ")] {
            let dependencies = makeDependencies(
                samples: [audibleSamples(count: 16_000)],
                transcriptions: [transcription]
            )
            let viewModel = dependencies.makeViewModel()
            await recordAndStop(viewModel, outputDestination: .clipboard)
            #expect(dependencies.paster.copiedTexts.isEmpty)
            #expect(dependencies.paster.pastedTexts.isEmpty)
            viewModel.shutdown()
        }
    }

    @Test func restoreWarningDoesNotInterruptRecording() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.soundEnabled = false
        viewModel.startListening(outputDestination: .clipboard)
        await waitUntil { isListening(viewModel.state) }
        dependencies.paster.onRestoreFailed?(.restoreFailed)

        #expect(isListening(viewModel.state))
        #expect(viewModel.clipboardWarning != nil)
        viewModel.dismissClipboardWarning()
        #expect(viewModel.clipboardWarning == nil)
        await viewModel.stopListeningAndTranscribe()
        #expect(dependencies.paster.copiedTexts == ["Synthetic transcript."])
    }

    @Test func enhancedFlowAndFallbacksPreserveRawTranscript() async {
        let success = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic raw transcript.")],
            enhancements: [
                enhancement(text: "Synthetic cleaned transcript.", didSucceed: true)
            ]
        )
        let successfulViewModel = success.makeViewModel()
        defer { successfulViewModel.shutdown() }

        await recordAndStop(successfulViewModel, mode: .enhanced)

        #expect(success.paster.pastedTexts == ["Synthetic cleaned transcript."])
        #expect(successfulViewModel.lastRawTranscription == "Synthetic raw transcript.")
        #expect(successfulViewModel.lastWasEnhanced)

        let failure = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic fallback transcript.")],
            enhancements: [
                enhancement(text: "Synthetic fallback transcript.", didSucceed: false)
            ]
        )
        let failedViewModel = failure.makeViewModel()
        defer { failedViewModel.shutdown() }

        await recordAndStop(failedViewModel, mode: .enhanced)

        #expect(failure.paster.pastedTexts.isEmpty)
        #expect(isRuntimeError(failedViewModel.state, kind: .enhancement))
        #expect(failedViewModel.recoverableRawTranscription == "Synthetic fallback transcript.")

        await failedViewModel.useRawTranscription()

        #expect(failure.paster.pastedTexts == ["Synthetic fallback transcript."])
        #expect(failedViewModel.state.isReady)

        let empty = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic filler transcript.")],
            enhancements: [enhancement(text: "  ", didSucceed: true)]
        )
        let emptyViewModel = empty.makeViewModel()
        defer { emptyViewModel.shutdown() }

        await recordAndStop(emptyViewModel, mode: .enhanced)

        #expect(empty.paster.pastedTexts.isEmpty)
        #expect(emptyViewModel.state.isReady)
        #expect(emptyViewModel.lastTranscription.isEmpty)
    }

    @Test func shortRecordingIsPaddedBeforeTranscription() async {
        let shortSamples = audibleSamples(count: 6_000)
        let dependencies = makeDependencies(
            samples: [shortSamples],
            transcriptions: [.success("Synthetic short recording.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)

        let received = dependencies.transcriber.receivedSamples.first
        #expect(received?.count == 16_000)
        #expect(Array(received?.prefix(shortSamples.count) ?? []) == shortSamples)
        #expect(received?.suffix(10).allSatisfy { $0 == 0 } == true)
        #expect(dependencies.paster.pastedTexts == ["Synthetic short recording."])
    }

    @Test func transcriptionErrorDismissesAndAllowsAnotherRecording() async {
        #expect(AppViewModel.defaultTransientErrorDisplayDuration == .seconds(2.5))
        let dependencies = makeDependencies(
            samples: [
                audibleSamples(count: 16_000),
                audibleSamples(count: 16_000)
            ],
            transcriptions: [
                .failure(TestFailure.expected),
                .success("Synthetic recovered transcript.")
            ]
        )
        let viewModel = dependencies.makeViewModel(transientErrorDisplayDuration: .milliseconds(10))
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)

        #expect(isRuntimeError(viewModel.state, kind: .transcription))
        #expect(dependencies.overlay.didShowError("Transcription failed"))
        #expect(
            dependencies.errorLogger.messages.contains {
                $0.hasPrefix("Transcription failed for 16000 captured samples:")
            }
        )

        await waitUntil { viewModel.state.isReady }

        await recordAndStop(viewModel)

        #expect(dependencies.paster.pastedTexts == ["Synthetic recovered transcript."])
        #expect(viewModel.state.isReady)
    }

    @Test func staleCaptureGenerationCannotOverwriteNewerOutput() async {
        let dependencies = makeDependencies(
            samples: [
                audibleSamples(count: 16_000),
                audibleSamples(count: 16_000)
            ],
            transcriptions: [
                .suspended,
                .success("Synthetic current transcript.")
            ]
        )
        dependencies.audio.devices = [
            AudioInputDevice(id: 42, name: "Synthetic microphone", uid: "synthetic-microphone")
        ]
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.selectedInputDeviceID = 42

        viewModel.startListening()
        await waitUntil { isListening(viewModel.state) }
        let staleTask = Task { @MainActor in
            await viewModel.stopListeningAndTranscribe()
        }
        await waitUntil { dependencies.transcriber.callCount == 1 }

        dependencies.audio.onFailure?(.inputDeviceUnavailable(42))
        await waitUntil { isRuntimeError(viewModel.state, kind: .audio) }
        #expect(
            dependencies.errorLogger.messages.contains {
                $0.hasPrefix("Runtime audio failure invalidated capture generation 1:")
                    && $0.hasSuffix(" [selection=explicit:42 synthetic]")
            }
        )
        viewModel.retryMicrophone()
        #expect(viewModel.state.isReady)

        await recordAndStop(viewModel)
        dependencies.transcriber.resumeSuspended(with: .success("Synthetic stale transcript."))
        await staleTask.value

        #expect(dependencies.paster.pastedTexts == ["Synthetic current transcript."])
        #expect(viewModel.lastTranscription == "Synthetic current transcript.")
        #expect(viewModel.state.isReady)
    }

    @Test func autoPasteDisabledLeavesPastingUntouched() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript without paste.")]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.autoPasteEnabled = false

        await recordAndStop(viewModel)

        #expect(dependencies.paster.pastedTexts.isEmpty)
        #expect(viewModel.lastTranscription == "Synthetic transcript without paste.")
        #expect(dependencies.overlay.didShowDone)
    }

    @Test func unreadableClipboardCancellationSurfacesTransientError() async {
        let dependencies = makeDependencies(
            samples: [
                audibleSamples(count: 16_000),
                audibleSamples(count: 16_000)
            ],
            transcriptions: [
                .success("Synthetic preserved transcript."),
                .success("Synthetic recovered transcript.")
            ],
            pasteOutcomes: [.cancelled, .pasted]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)

        #expect(dependencies.paster.pastedTexts.isEmpty)
        #expect(!dependencies.overlay.didShowDone)
        #expect(isRuntimeError(viewModel.state, kind: .paste))
        #expect(dependencies.overlay.didShowError("Clipboard could not be preserved; paste cancelled"))
        #expect(viewModel.lastTranscription == "Synthetic preserved transcript.")
        #expect(pasteErrorRecoverySuggestion(viewModel.state) == "Replace or clear the clipboard contents, then record again.")

        await waitUntil { viewModel.state.isReady }
        await recordAndStop(viewModel)

        #expect(dependencies.paster.pastedTexts == ["Synthetic recovered transcript."])
        #expect(viewModel.state.isReady)
    }

    @Test func priorRestoreFailureDoesNotSilentlyShowDone() async {
        let dependencies = makeDependencies(
            samples: [
                audibleSamples(count: 16_000),
                audibleSamples(count: 16_000)
            ],
            transcriptions: [
                .success("First synthetic transcript."),
                .success("Second synthetic transcript.")
            ],
            pasteOutcomes: [.pasted, .cancelled]
        )
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }

        await recordAndStop(viewModel)
        let doneCountAfterFirstPaste = dependencies.overlay.doneCount

        await recordAndStop(viewModel)

        #expect(doneCountAfterFirstPaste == 1)
        #expect(dependencies.overlay.doneCount == doneCountAfterFirstPaste)
        #expect(isRuntimeError(viewModel.state, kind: .paste))
        #expect(dependencies.paster.pastedTexts == ["First synthetic transcript."])

        await waitUntil { viewModel.state.isReady }
    }

    @Test func listeningWaitsForTheFirstAudioBeforeShowingTheOverlay() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        dependencies.audio.holdFirstAudio = true
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.soundEnabled = false

        viewModel.startListening()
        await waitUntil { dependencies.audio.firstAudioWaitCount == 1 }

        #expect(!isListening(viewModel.state), "A Bluetooth headset may not deliver audio yet")
        #expect(!dependencies.overlay.didShowListening)

        dependencies.audio.deliverFirstAudio()
        await waitUntil { isListening(viewModel.state) }

        #expect(dependencies.overlay.didShowListening)
    }

    @Test func aSilentCaptureNeverAnnouncesListening() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        dependencies.audio.firstAudioArrives = false
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.soundEnabled = true

        viewModel.startListening()
        await waitUntil {
            dependencies.errorLogger.messages.contains { $0.contains("No audio arrived") }
        }

        #expect(!isListening(viewModel.state))
        #expect(!dependencies.overlay.didShowListening)
    }

    @Test func releasingBeforeTheFirstAudioStillStopsAndTranscribes() async {
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        dependencies.audio.holdFirstAudio = true
        let viewModel = dependencies.makeViewModel()
        defer { viewModel.shutdown() }
        viewModel.soundEnabled = false

        viewModel.startListening()
        await waitUntil { dependencies.audio.firstAudioWaitCount == 1 }
        viewModel.startProcessingStoppedRecording(shortcut: RecordingShortcut())
        dependencies.audio.deliverFirstAudio()
        await waitUntil { dependencies.paster.pastedTexts.count == 1 }
        await waitUntil { viewModel.state.isReady }

        #expect(dependencies.paster.pastedTexts == ["Synthetic transcript."])
        #expect(viewModel.state.isReady)
    }

    @Test(arguments: [Set<TranscriptionModel>(), [.parakeet]])
    func firstLaunchWaitsForExplicitModelSelection(cached: Set<TranscriptionModel>) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = makeDependencies(samples: [], transcriptions: [])
        dependencies.transcriber.cached = cached
        let viewModel = dependencies.makeViewModel(startsOperational: false, transcriptionDefaults: defaults)
        defer { viewModel.shutdown() }

        await viewModel.setup()

        guard case .modelSelectionRequired = viewModel.state else {
            Issue.record("Expected OpenWritr to wait for a model selection.")
            return
        }
        #expect(viewModel.canManageTranscriptionModels)
        #expect(viewModel.transcriptionModel == nil)
        #expect(dependencies.transcriber.loadRequests.isEmpty)
        #expect(viewModel.cachedTranscriptionModels == cached)

        await viewModel.selectTranscriptionModel(.cohereNano)

        #expect(dependencies.transcriber.loadRequests == [.init(model: .cohereNano, allowDownload: true)])
        #expect(viewModel.transcriptionModel == .cohereNano)
        #expect(defaults.string(forKey: "transcriptionModel") == TranscriptionModel.cohereNano.rawValue)
    }

    @Test(arguments: [TranscriptionModel.cohereFull, .parakeetUltra], [false, true])
    func startupRestoresSelectionWithoutDownloading(model: TranscriptionModel, cached: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(model.rawValue, forKey: "transcriptionModel")
        let dependencies = makeDependencies(samples: [], transcriptions: [])
        dependencies.transcriber.cached = cached ? [model, .parakeet] : [.parakeet]
        let viewModel = dependencies.makeViewModel(startsOperational: false, transcriptionDefaults: defaults)
        defer { viewModel.shutdown() }

        await viewModel.setup()

        #expect(dependencies.transcriber.loadRequests == [.init(model: model, allowDownload: false)])
        #expect(viewModel.transcriptionModel == (cached ? model : nil))
        if !cached {
            #expect(viewModel.canManageTranscriptionModels)
            #expect(viewModel.transcriptionModelMessage != nil)
            await viewModel.selectTranscriptionModel(model)

            #expect(dependencies.transcriber.loadRequests == [
                .init(model: model, allowDownload: false),
                .init(model: model, allowDownload: true),
            ])
            #expect(viewModel.transcriptionModel == model)
        }
    }

    @Test func switchingToUltraDoesNotApplyCohereCleanup() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = makeDependencies(
            samples: [audibleSamples(count: 16_000)],
            transcriptions: [.success("Synthetic transcript.")]
        )
        let viewModel = dependencies.makeViewModel(transcriptionDefaults: defaults)
        defer { viewModel.shutdown() }
        viewModel.soundEnabled = false

        await viewModel.selectTranscriptionModel(.cohereNano)
        viewModel.setCohereCleanTranscript(true)
        await viewModel.selectTranscriptionModel(.parakeetUltra)
        viewModel.setCohereCleanTranscript(false)
        #expect(viewModel.cohereCleanTranscript)
        #expect(defaults.string(forKey: "transcriptionModel") == TranscriptionModel.parakeetUltra.rawValue)

        viewModel.startListening()
        viewModel.startProcessingStoppedRecording(shortcut: RecordingShortcut())
        await waitUntil { dependencies.paster.pastedTexts.count == 1 }
        #expect(dependencies.transcriber.cleanupRequests == [false])
    }

    @Test func switchingModelsAllowsRemovingOnlyTheInactiveDownload() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = makeDependencies(samples: [], transcriptions: [])
        dependencies.transcriber.cached = [.parakeet]
        let viewModel = dependencies.makeViewModel(transcriptionDefaults: defaults)
        defer { viewModel.shutdown() }

        await viewModel.selectTranscriptionModel(.cohereNano)
        await viewModel.removeTranscriptionModel(.cohereNano)
        #expect(viewModel.cachedTranscriptionModels == [.parakeet, .cohereNano])

        await viewModel.removeTranscriptionModel(.parakeet)
        #expect(viewModel.cachedTranscriptionModels == [.cohereNano])
        #expect(dependencies.transcriber.removed == [.parakeet])
        #expect(defaults.string(forKey: "transcriptionModel") == TranscriptionModel.cohereNano.rawValue)
    }

    @Test func failedModelSwitchKeepsPreviousModelAndAllowsRemovingPartialDownload() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dependencies = makeDependencies(samples: [], transcriptions: [])
        dependencies.transcriber.cached = [.parakeet]
        dependencies.transcriber.failingModel = .cohereFull
        let viewModel = dependencies.makeViewModel(transcriptionDefaults: defaults)
        defer { viewModel.shutdown() }

        await viewModel.selectTranscriptionModel(.cohereFull)

        #expect(viewModel.transcriptionModel == .parakeet)
        #expect(viewModel.state.isReady)
        #expect(defaults.object(forKey: "transcriptionModel") == nil)
        #expect(viewModel.canRemoveTranscriptionModel(.cohereFull))
    }

    private func recordAndStop(
        _ viewModel: AppViewModel,
        mode: RecordingShortcutMode = .normal,
        outputDestination: RecordingOutputDestination = .standard
    ) async {
        viewModel.soundEnabled = false
        if mode == .enhanced {
            viewModel.enhancedModeEnabled = true
        }
        viewModel.startListening(triggerMode: mode, outputDestination: outputDestination)
        await waitUntil { isListening(viewModel.state) }
        await viewModel.stopListeningAndTranscribe(triggerMode: mode)
    }

    private func makeDependencies(
        samples: [[Float]],
        transcriptions: [FakeTranscriber.Behavior],
        enhancements: [EnhancementResult] = [],
        pasteOutcomes: [PasteOutcome] = []
    ) -> DictationDependencies {
        DictationDependencies(
            audio: FakeAudioCapture(samples: samples),
            transcriber: FakeTranscriber(behaviors: transcriptions),
            enhancer: FakeEnhancer(results: enhancements),
            paster: FakeTextPaster(outcomes: pasteOutcomes),
            overlay: FakeOverlayPresenter(),
            errorLogger: RecordingErrorLogger()
        )
    }

    private func enhancement(text: String, didSucceed: Bool) -> EnhancementResult {
        EnhancementResult(
            text: text,
            effectiveModel: "synthetic-model",
            providerDisplayName: "Synthetic Provider",
            didSucceed: didSucceed,
            warning: didSucceed ? nil : "Synthetic enhancement failure."
        )
    }

    private func audibleSamples(count: Int) -> [Float] {
        [Float](repeating: 0.1, count: count)
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<1_000 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("Timed out waiting for the expected dictation state.")
    }

    private func isListening(_ state: AppState) -> Bool {
        if case .listening = state {
            return true
        }
        return false
    }

    private func isRuntimeError(_ state: AppState, kind: RuntimeErrorKind) -> Bool {
        if case .runtimeError(let presentation) = state {
            return presentation.kind == kind
        }
        return false
    }

    private func pasteErrorRecoverySuggestion(_ state: AppState) -> String? {
        guard case .runtimeError(let presentation) = state,
              presentation.kind == .paste
        else { return nil }
        return presentation.recoverySuggestion
    }
}

@MainActor
private struct DictationDependencies {
    let audio: FakeAudioCapture
    let transcriber: FakeTranscriber
    let enhancer: FakeEnhancer
    let paster: FakeTextPaster
    let overlay: FakeOverlayPresenter
    let errorLogger: RecordingErrorLogger

    func makeViewModel(
        transientErrorDisplayDuration: Duration = .milliseconds(10),
        startsOperational: Bool = true,
        transcriptionDefaults: UserDefaults = .standard
    ) -> AppViewModel {
        AppViewModel(
            audioEngine: audio,
            transcriptionManager: transcriber,
            grammarEnhancer: enhancer,
            pasteManager: paster,
            overlayPanel: overlay,
            errorLogger: errorLogger,
            startsOperational: startsOperational,
            doneDisplayDuration: .milliseconds(1),
            pasteAgainDelay: .milliseconds(1),
            transientErrorDisplayDuration: transientErrorDisplayDuration,
            applicationPresenceController: NoOpPresenceController(),
            appPresenceDefaults: transcriptionDefaults,
            transcriptionDefaults: transcriptionDefaults,
            checkPermissions: { PermissionStatus(microphone: false, accessibility: false) },
            audioDiagnostics: { selected in
                "selection=\(selected.map { "explicit:\($0)" } ?? "system-default") synthetic"
            }
        )
    }
}

@MainActor
private struct NoOpPresenceController: ApplicationPresenceControlling {
    func apply(_ presence: AppPresence, activate: Bool) -> Bool { true }
}

@MainActor
private final class RecordingErrorLogger: ErrorLogging {
    private(set) var messages: [String] = []

    func logError(_ message: String) {
        messages.append(message)
    }
}

private final class FakeAudioCapture: AudioCapturing, @unchecked Sendable {
    var onDevicesChanged: (@Sendable () -> Void)?
    var onFailure: (@Sendable (AudioEngineError) -> Void)?
    var onAudioLevel: (@Sendable (Float, UInt64) -> Void)?
    var devices: [AudioInputDevice] = []

    private var sampleQueue: [[Float]]
    private var nextGeneration: UInt64 = 0

    init(samples: [[Float]]) {
        sampleQueue = samples
    }

    func availableInputDevices() -> [AudioInputDevice] {
        devices
    }

    func setInputDevice(_ deviceID: AudioDeviceID?) -> Result<Void, AudioEngineError> {
        .success(())
    }

    func prepare() -> Result<Void, AudioEngineError> {
        .success(())
    }

    func startCapture() async -> Result<CaptureHandle, AudioEngineError> {
        nextGeneration += 1
        return .success(CaptureHandle(generation: nextGeneration))
    }

    var holdFirstAudio = false
    var firstAudioArrives = true
    private(set) var firstAudioWaitCount = 0
    private var firstAudioContinuation: CheckedContinuation<Void, Never>?

    func waitForFirstAudio(handle: CaptureHandle, timeout: Duration) async -> Bool {
        firstAudioWaitCount += 1
        guard holdFirstAudio else { return firstAudioArrives }
        await withCheckedContinuation { firstAudioContinuation = $0 }
        return firstAudioArrives
    }

    func deliverFirstAudio() {
        firstAudioContinuation?.resume()
        firstAudioContinuation = nil
    }

    func waitForCaptureToSettle(
        handle: CaptureHandle,
        idleWindow: Duration,
        maxWait: Duration,
        pollInterval: Duration
    ) async {}

    func stopCapture(handle: CaptureHandle) async -> [Float]? {
        guard !sampleQueue.isEmpty else { return nil }
        return sampleQueue.removeFirst()
    }

    func shutdown() -> Result<Void, AudioEngineError> {
        .success(())
    }
}

private final class FakeTranscriber: Transcribing, @unchecked Sendable {
    struct LoadRequest: Equatable {
        let model: TranscriptionModel
        let allowDownload: Bool
    }

    enum Behavior {
        case success(String)
        case failure(any Error)
        case suspended
    }

    private var behaviors: [Behavior]
    private var suspendedContinuation: CheckedContinuation<String, any Error>?
    private(set) var receivedSamples: [[Float]] = []
    private(set) var cleanupRequests: [Bool] = []
    var cached: Set<TranscriptionModel> = []
    var failingModel: TranscriptionModel?
    private(set) var loadRequests: [LoadRequest] = []
    private(set) var removed: [TranscriptionModel] = []

    init(behaviors: [Behavior]) {
        self.behaviors = behaviors
    }

    var callCount: Int {
        receivedSamples.count
    }

    func loadModel(
        _ model: TranscriptionModel,
        allowDownload: Bool,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws {
        loadRequests.append(LoadRequest(model: model, allowDownload: allowDownload))
        guard allowDownload || cached.contains(model) else { throw TranscriptionError.modelNotDownloaded }
        cached.insert(model)
        if model == failingModel { throw TestFailure.missingBehavior }
        progressHandler(1)
    }

    func cachedModels() async -> Set<TranscriptionModel> { cached }

    func removeModel(_ model: TranscriptionModel) async throws {
        removed.append(model)
        cached.remove(model)
    }

    func transcribe(samples: [Float], clean: Bool) async throws -> String {
        receivedSamples.append(samples)
        cleanupRequests.append(clean)
        guard !behaviors.isEmpty else {
            throw TestFailure.missingBehavior
        }

        switch behaviors.removeFirst() {
        case .success(let text):
            return text
        case .failure(let error):
            throw error
        case .suspended:
            return try await withCheckedThrowingContinuation { continuation in
                suspendedContinuation = continuation
            }
        }
    }

    func resumeSuspended(with result: Result<String, any Error>) {
        let continuation = suspendedContinuation
        suspendedContinuation = nil
        continuation?.resume(with: result)
    }
}

private final class FakeEnhancer: TranscriptEnhancing, @unchecked Sendable {
    private var results: [EnhancementResult]
    private(set) var receivedTexts: [String] = []

    init(results: [EnhancementResult]) {
        self.results = results
    }

    func enhance(
        text: String,
        model: EnhancedModel,
        provider: EnhancedProvider,
        openAIConfiguration: GrammarEnhancer.OpenAIConfiguration,
        prompt: String
    ) async -> EnhancementResult {
        receivedTexts.append(text)
        guard !results.isEmpty else {
            return EnhancementResult(
                text: text,
                effectiveModel: model.rawValue,
                providerDisplayName: provider.displayName,
                didSucceed: false,
                warning: "Missing synthetic enhancement result."
            )
        }
        return results.removeFirst()
    }

    func cancelActiveEnhancement() {}
}

@MainActor
private final class FakeTextPaster: TextPasting {
    var lastError: PasteManagerError?
    var onRestoreFailed: ((PasteManagerError) -> Void)?
    private(set) var pastedTexts: [String] = []
    private(set) var copiedTexts: [String] = []
    private var outcomes: [PasteOutcome]

    init(outcomes: [PasteOutcome]) {
        self.outcomes = outcomes
    }

    func pasteText(_ text: String) -> PasteOutcome {
        let outcome = outcomes.isEmpty ? .pasted : outcomes.removeFirst()
        if outcome == .pasted {
            pastedTexts.append(text)
        }
        return outcome
    }

    func copyText(_ text: String) -> PasteOutcome {
        let outcome = outcomes.isEmpty ? .copied : outcomes.removeFirst()
        if outcome == .copied {
            copiedTexts.append(text)
        }
        return outcome
    }

    func flushPendingRestore() {}
}

@MainActor
private final class FakeOverlayPresenter: OverlayPresenting {
    private(set) var shownStates: [OverlayState] = []

    var didShowDone: Bool {
        shownStates.contains {
            if case .done = $0 {
                return true
            }
            return false
        }
    }

    var didShowCopied: Bool {
        shownStates.contains {
            if case .copied = $0 { return true }
            return false
        }
    }

    var didShowListening: Bool {
        shownStates.contains {
            if case .listening = $0 { return true }
            return false
        }
    }

    var doneCount: Int {
        shownStates.count {
            if case .done = $0 {
                return true
            }
            return false
        }
    }

    func didShowError(_ message: String) -> Bool {
        shownStates.contains {
            if case .error(let actualMessage) = $0 {
                return actualMessage == message
            }
            return false
        }
    }

    func show(state: OverlayState) {
        shownStates.append(state)
    }

    func updateAudioLevel(_ level: Float) {}

    func dismiss() {}
}

private enum TestFailure: Error {
    case expected
    case missingBehavior
}
