import SwiftUI
import Combine
import CoreAudio
import ServiceManagement
import os.log
import Foundation

private let appLog = Logger(subsystem: "com.openwritr.app", category: "AppViewModel")

enum RuntimeErrorKind: Sendable, Equatable {
    case audio
    case transcription
    case enhancement
    case paste
}

struct AppErrorPresentation: Sendable {
    let kind: RuntimeErrorKind
    let title: String
    let message: String
    let recoverySuggestion: String?
}

enum AppState: Sendable {
    case idle
    case modelSelectionRequired
    case loading
    case downloading(progress: Double)
    case ready
    case preparingMicrophone
    case listening
    case transcribing
    case enhancing
    case initializationError(AppErrorPresentation)
    case runtimeError(AppErrorPresentation)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

enum AppPresence: String, CaseIterable, Identifiable, Sendable {
    case menuBarOnly
    case dockOnly
    case dockAndMenuBar

    var id: String { rawValue }

    var label: String {
        switch self {
        case .menuBarOnly: return "Menu Bar Only"
        case .dockOnly: return "Dock Only"
        case .dockAndMenuBar: return "Dock and Menu Bar"
        }
    }

    var showsMenuBar: Bool {
        self != .dockOnly
    }

    var showsDock: Bool {
        self != .menuBarOnly
    }

    static func restored(from rawValue: String?) -> AppPresence {
        rawValue.flatMap(AppPresence.init(rawValue:)) ?? .menuBarOnly
    }
}

@MainActor
protocol ApplicationPresenceControlling {
    func apply(_ presence: AppPresence, activate: Bool) -> Bool
}

@MainActor
final class SystemApplicationPresenceController: ApplicationPresenceControlling {
    /// `setActivationPolicy` returns false when the policy is already in effect, which is
    /// the normal case at launch (an `LSUIElement` app starts as `.accessory`) and when
    /// switching between the two Dock modes. That is not a failure.
    static func applyPolicy(
        _ policy: NSApplication.ActivationPolicy,
        current: NSApplication.ActivationPolicy,
        set: (NSApplication.ActivationPolicy) -> Bool
    ) -> Bool {
        current == policy || set(policy)
    }

    func apply(_ presence: AppPresence, activate: Bool) -> Bool {
        let policy: NSApplication.ActivationPolicy = presence.showsDock ? .regular : .accessory
        let application = NSApplication.shared
        guard Self.applyPolicy(
            policy,
            current: application.activationPolicy(),
            set: application.setActivationPolicy
        ) else { return false }
        if activate, presence.showsDock {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        return true
    }
}

@MainActor
@Observable
final class AppViewModel {
    private struct CustomPromptStore: Codable {
        let version: Int
        let prompts: [String: String]
    }

    private static let keychainService = "com.openwritr.app"
    private static let enhancementAPIKeyAccount = "enhancedOpenAIAPIKey"
    private static let customPromptsPreferenceKey = "enhancementCustomPromptsV1"
    private static let customPromptsStoreVersion = 1
    static let defaultDoneDisplayDuration: Duration = .milliseconds(600)
    /// Lets the menu bar menu close so the paste reaches the app that was frontmost.
    static let defaultPasteAgainDelay: Duration = .milliseconds(350)
    static let defaultTransientErrorDisplayDuration: Duration = .seconds(2.5)
    var state: AppState = .idle
    var lastTranscription: String = ""
    var lastRawTranscription: String = ""
    var lastWasEnhanced: Bool = false
    var lastEnhancementModel: String = ""
    var lastEnhancementProvider: String = ""
    var lastEnhancementWarning: String?
    var inputDeviceStatusMessage: String = "OpenWritr follows the current macOS system input device."
    var recoverableRawTranscription: String?
    private(set) var recoverableOutputDestination: RecordingOutputDestination = .standard
    private(set) var clipboardWarning: String?
    var debugModeEnabled: Bool = false
    var soundEnabled: Bool = true
    var autoPasteEnabled: Bool = true
    /// Experimental: type instead of paste when a remote desktop app is frontmost.
    var typeIntoRemoteDesktopsEnabled: Bool = false
    /// Keeps the last dictated text in memory so it can be pasted again. Never persisted or logged.
    var keepLastDictationEnabled: Bool = false
    private(set) var lastDictation: String?
    var launchAtLogin: Bool = false
    var appPresence: AppPresence
    var hotkeyChoice: HotkeyChoice = .fn
    var availableInputDevices: [AudioInputDevice] = []
    var selectedInputDeviceID: AudioDeviceID?
    var enhancedModeEnabled: Bool = false
    var alwaysEnhancedEnabled: Bool = false
    var enhancedProvider: EnhancedProvider = .copilot
    var enhancedModel: EnhancedModel = .luna
    var enhancedOpenAIBaseURL: String = EnhancedProvider.defaultOpenAIBaseURL
    var enhancedOpenAIAPIKey: String = ""
    var selectedOpenAIModel: String = EnhancedProvider.defaultOpenAIModelOverride
    var availableOpenAIModels: [String] = []
    var isRefreshingOpenAIModels = false
    var openAIModelRefreshMessage: String?
    private(set) var customEnhancementPrompts: [String: String] = [:]
    var appleIntelligenceAvailability = AppleIntelligenceEnhancer.currentAvailability()

    private let transcriptionManager: any Transcribing
    private(set) var transcriptionModel: TranscriptionModel?
    private(set) var pendingTranscriptionModel: TranscriptionModel?
    private(set) var cachedTranscriptionModels: Set<TranscriptionModel> = []
    private(set) var transcriptionModelMessage: String?
    private(set) var cohereCleanTranscript = false
    private var isRemovingTranscriptionModel = false
    @ObservationIgnored private var transcriptionLoadID: UUID?
    let grammarEnhancer: any TranscriptEnhancing
    @ObservationIgnored private let injectedAudioEngine: (any AudioCapturing)?
    @ObservationIgnored lazy var audioEngine: any AudioCapturing = injectedAudioEngine ?? AudioEngine()
    let hotkeyManager = HotkeyManager()
    let pasteManager: any TextPasting
    let overlayPanel: any OverlayPresenting
    let soundManager = SoundManager()
    let updateManager = UpdateManager()
    var isUpdateReviewPresented = false

    private let captureDrainIdleDuration: Duration = .milliseconds(70)
    private let captureDrainTimeout: Duration = .milliseconds(350)
    private let firstAudioTimeout: Duration = .seconds(2)
    private let doneDisplayDuration: Duration
    private let pasteAgainDelay: Duration
    private let transientErrorDisplayDuration: Duration
    private let errorLogger: any ErrorLogging
    private let audioDiagnostics: (AudioDeviceID?) -> String
    private let applicationPresenceController: any ApplicationPresenceControlling
    private let appPresenceDefaults: UserDefaults
    private let transcriptionDefaults: UserDefaults
    private let checkPermissions: @MainActor () async -> PermissionStatus
    private var didConfigure = false
    private var didAttemptInitialSetup = false
    private var isInitializing = false
    private var isOperational = false
    private var didShutdown = false
    @ObservationIgnored private var captureOperationID: UUID?
    @ObservationIgnored private var captureHandle: CaptureHandle?
    @ObservationIgnored private var captureTriggerMode: RecordingShortcutMode?
    @ObservationIgnored private var captureOutputDestination: RecordingOutputDestination = .standard
    @ObservationIgnored private var releaseRequested = false
    @ObservationIgnored private var pendingStartTask: Task<Void, Never>?
    @ObservationIgnored private var transientErrorDismissTask: Task<Void, Never>?
    @ObservationIgnored private var stoppedCaptureGenerations: Set<UInt64> = []
    @ObservationIgnored private var activeProcessingTask: Task<Void, Never>?
    @ObservationIgnored private var activeProcessingOperationID: UUID?
    @ObservationIgnored private var initializationErrorProcessingTask: Task<Void, Never>?
    @ObservationIgnored private var initializationErrorProcessingOperationID: UUID?
    @ObservationIgnored private var initializationRetryID: UUID?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var microphoneRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var microphoneRecoveryID: UUID?

    init(
        audioEngine: (any AudioCapturing)? = nil,
        transcriptionManager: any Transcribing = TranscriptionManager(),
        grammarEnhancer: any TranscriptEnhancing = GrammarEnhancer(),
        pasteManager: any TextPasting = PasteManager(),
        overlayPanel: any OverlayPresenting = OverlayPanel(),
        errorLogger: any ErrorLogging = UnifiedErrorLogger(category: "AppViewModel"),
        startsOperational: Bool = false,
        doneDisplayDuration: Duration = AppViewModel.defaultDoneDisplayDuration,
        pasteAgainDelay: Duration = AppViewModel.defaultPasteAgainDelay,
        transientErrorDisplayDuration: Duration = AppViewModel.defaultTransientErrorDisplayDuration,
        applicationPresenceController: any ApplicationPresenceControlling =
            SystemApplicationPresenceController(),
        appPresenceDefaults: UserDefaults = .standard,
        transcriptionDefaults: UserDefaults = .standard,
        checkPermissions: @escaping @MainActor () async -> PermissionStatus = {
            await PermissionsManager().checkAllPermissions()
        },
        audioDiagnostics: @escaping (AudioDeviceID?) -> String = {
            AudioDiagnostics.current(selectedDeviceID: $0).summary
        }
    ) {
        appPresence = AppPresence.restored(
            from: appPresenceDefaults.string(forKey: "appPresence")
        )
        injectedAudioEngine = audioEngine
        self.transcriptionManager = transcriptionManager
        self.grammarEnhancer = grammarEnhancer
        self.pasteManager = pasteManager
        self.overlayPanel = overlayPanel
        self.errorLogger = errorLogger
        self.audioDiagnostics = audioDiagnostics
        self.doneDisplayDuration = doneDisplayDuration
        self.pasteAgainDelay = pasteAgainDelay
        self.transientErrorDisplayDuration = transientErrorDisplayDuration
        self.applicationPresenceController = applicationPresenceController
        self.appPresenceDefaults = appPresenceDefaults
        self.transcriptionDefaults = transcriptionDefaults
        self.checkPermissions = checkPermissions
        self.pasteManager.onRestoreFailed = { [weak self] error in
            self?.handleClipboardRestoreFailure(error)
        }
        if startsOperational {
            configureAudioCallbacks()
            transcriptionModel = .parakeet
            isOperational = true
            state = .ready
        }
    }

    var displayedOpenAIModels: [String] {
        var models = availableOpenAIModels
        let selected = selectedOpenAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty, !models.contains(selected) { models.insert(selected, at: 0) }
        return models
    }

    var enhancementPromptTargetKey: String {
        GrammarEnhancer.promptTargetKey(
            provider: enhancedProvider,
            model: enhancedModel,
            openAIModel: selectedOpenAIModel
        )
    }

    var enhancementPromptTargetDisplayName: String {
        GrammarEnhancer.promptTargetDisplayName(
            provider: enhancedProvider,
            model: enhancedModel,
            openAIModel: selectedOpenAIModel
        )
    }

    var modelDefaultEnhancementPrompt: String {
        GrammarEnhancer.bundledCleanupPrompt(
            provider: enhancedProvider,
            model: enhancedModel,
            openAIModel: selectedOpenAIModel
        )
    }

    var enhancementPrompt: String {
        customEnhancementPrompts[enhancementPromptTargetKey] ?? modelDefaultEnhancementPrompt
    }

    var enhancementPromptIsCustomized: Bool {
        customEnhancementPrompts[enhancementPromptTargetKey] != nil
    }

    var canChangeInputDevice: Bool {
        guard isOperational,
              !didShutdown,
              captureOperationID == nil,
              pendingStartTask == nil,
              activeProcessingTask == nil
        else { return false }

        switch state {
        case .ready, .runtimeError:
            return true
        default:
            return false
        }
    }

    func setup() async {
        guard !didAttemptInitialSetup else { return }
        didAttemptInitialSetup = true
        await initialize()
    }

    func retryInitialization() async {
        guard case .initializationError = state,
              initializationRetryID == nil
        else { return }

        let retryID = UUID()
        initializationRetryID = retryID
        defer {
            if initializationRetryID == retryID {
                initializationRetryID = nil
            }
        }

        while let processingTask = initializationErrorProcessingTask,
              let operationID = initializationErrorProcessingOperationID {
            await processingTask.value
            guard initializationErrorProcessingOperationID == operationID else {
                continue
            }

            initializationErrorProcessingTask = nil
            initializationErrorProcessingOperationID = nil
            clearActiveProcessingTask(ifCurrent: operationID)
        }

        guard initializationRetryID == retryID,
              case .initializationError = state,
              !didShutdown
        else { return }
        await initialize()
    }

    private func initialize() async {
        guard !didShutdown, !isInitializing, !isOperational else { return }

        configureIfNeeded()
        isInitializing = true
        state = .loading
        hotkeyManager.stop()
        defer { isInitializing = false }

        if transcriptionModel == nil {
            await restoreSelectedTranscriptionModel()
        }
        guard !didShutdown else { return }
        guard transcriptionModel != nil else {
            state = .modelSelectionRequired
            return
        }

        let permissions = await checkPermissions()
        guard !didShutdown else { return }
        guard !Task.isCancelled else {
            presentInitializationError(
                AppErrorPresentation(
                    kind: .transcription,
                    title: "Initialization Interrupted",
                    message: "OpenWritr initialization was interrupted.",
                    recoverySuggestion: "Choose Retry Initialization."
                )
            )
            return
        }
        guard permissions.allGranted else {
            presentInitializationError(permissionError(for: permissions))
            return
        }

        state = .loading
        if case .failure(let error) = prepareAudioForStartup() {
            logAudioError("Audio initialization failed: \(error.localizedDescription)")
            presentInitializationError(
                errorPresentation(kind: .audio, title: "Microphone Initialization Failed", error: error)
            )
            return
        }
        updateInputDeviceStatusMessage()

        if case .failure(let error) = hotkeyManager.start() {
            errorLogger.logError("Hotkey initialization failed: \(error.localizedDescription)")
            presentInitializationError(
                errorPresentation(kind: .audio, title: "Push-to-Talk Initialization Failed", error: error)
            )
            return
        }

        isOperational = true
        state = .ready
        updateManager.startAutomaticChecksIfNeeded()
    }

    private func configureIfNeeded() {
        guard !didConfigure else { return }
        didConfigure = true

        restorePreferences()
        applyRestoredAppPresence()
        refreshAppleIntelligenceAvailability()

        updateManager.onWillInstall = { [weak self] in
            self?.quiesceForUpdateInstall()
        }

        configureAudioCallbacks()

        hotkeyManager.onRecordingStarted = { [weak self] shortcut in
            Task { @MainActor [weak self] in
                self?.startListening(triggerMode: shortcut.mode, outputDestination: shortcut.destination)
            }
        }
        hotkeyManager.onRecordingModeChanged = { [weak self] shortcut in
            Task { @MainActor [weak self] in
                self?.updateRecordingMode(shortcut: shortcut)
            }
        }
        hotkeyManager.onRecordingStopped = { [weak self] shortcut in
            Task { @MainActor [weak self] in
                self?.startProcessingStoppedRecording(shortcut: shortcut)
            }
        }

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: NSApplication.shared,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdown()
            }
        }
    }

    private func configureAudioCallbacks() {
        audioEngine.onDevicesChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleInputDevicesChanged()
            }
        }
        audioEngine.onFailure = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.handleAudioFailure(error)
            }
        }
        audioEngine.onAudioLevel = { [weak self] level, generation in
            Task { @MainActor [weak self] in
                guard let self,
                      case .listening = self.state,
                      self.captureHandle?.generation == generation
                else { return }
                self.overlayPanel.updateAudioLevel(level)
            }
        }
    }

    private func restorePreferences() {
        let defaults = UserDefaults.standard
        cohereCleanTranscript = transcriptionDefaults.bool(forKey: "cohereCleanTranscript")
        appPresence = AppPresence.restored(
            from: appPresenceDefaults.string(forKey: "appPresence")
        )
        if defaults.object(forKey: "soundEnabled") != nil {
            soundEnabled = defaults.bool(forKey: "soundEnabled")
        }
        if defaults.object(forKey: "autoPasteEnabled") != nil {
            autoPasteEnabled = defaults.bool(forKey: "autoPasteEnabled")
        }
        if defaults.object(forKey: "typeIntoRemoteDesktopsEnabled") != nil {
            typeIntoRemoteDesktopsEnabled = defaults.bool(forKey: "typeIntoRemoteDesktopsEnabled")
        }
        keepLastDictationEnabled = defaults.bool(forKey: "keepLastDictationEnabled")
        if let raw = defaults.string(forKey: "hotkeyChoice"),
           let choice = HotkeyChoice(rawValue: raw) {
            hotkeyChoice = choice
        }
        if defaults.object(forKey: "enhancedModeEnabled") != nil {
            enhancedModeEnabled = defaults.bool(forKey: "enhancedModeEnabled")
        }
        if defaults.object(forKey: "alwaysEnhancedEnabled") != nil {
            alwaysEnhancedEnabled = defaults.bool(forKey: "alwaysEnhancedEnabled")
        }
        if let raw = defaults.string(forKey: "enhancedProvider"),
           let provider = EnhancedProvider(rawValue: raw) {
            if provider == .appleIntelligence,
               !AppleIntelligenceEnhancer.currentAvailability().isAvailable {
                enhancedProvider = .copilot
                defaults.set(EnhancedProvider.copilot.rawValue, forKey: "enhancedProvider")
            } else {
                enhancedProvider = provider
            }
        }
        if let baseURL = defaults.string(forKey: "enhancedOpenAIBaseURL"), !baseURL.isEmpty {
            enhancedOpenAIBaseURL = baseURL
        }
        if let apiKey = KeychainStore.loadString(service: Self.keychainService, account: Self.enhancementAPIKeyAccount) {
            enhancedOpenAIAPIKey = apiKey
        } else if let apiKey = defaults.string(forKey: "enhancedOpenAIAPIKey") {
            enhancedOpenAIAPIKey = apiKey
            _ = KeychainStore.saveString(apiKey, service: Self.keychainService, account: Self.enhancementAPIKeyAccount)
            defaults.removeObject(forKey: "enhancedOpenAIAPIKey")
        }
        if let selectedModel = defaults.string(forKey: "selectedOpenAIModel"), !selectedModel.isEmpty {
            selectedOpenAIModel = selectedModel
        } else if let modelOverride = defaults.string(forKey: "enhancedOpenAIModelOverride"), !modelOverride.isEmpty {
            selectedOpenAIModel = modelOverride
            defaults.removeObject(forKey: "enhancedOpenAIModelOverride")
        }
        if let raw = defaults.string(forKey: "enhancedModel"),
           let model = EnhancedModel.restored(from: raw) {
            enhancedModel = model
            if raw != model.rawValue {
                defaults.set(model.rawValue, forKey: "enhancedModel")
            }
        }
        restoreCustomEnhancementPrompts(defaults: defaults)
        if defaults.object(forKey: "debugModeEnabled") != nil {
            debugModeEnabled = defaults.bool(forKey: "debugModeEnabled")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        hotkeyManager.activeFlag = hotkeyChoice.flag
        hotkeyManager.activeKeyCode = hotkeyChoice.keyCode
    }

    private func prepareAudioForStartup() -> Result<Void, AudioEngineError> {
        refreshInputDevices()

        if let selectedInputDeviceID,
           !availableInputDevices.contains(where: { $0.id == selectedInputDeviceID }) {
            clearSelectedInputDevice()
        }

        if selectedInputDeviceID == nil {
            if let savedUID = UserDefaults.standard.string(forKey: "inputDeviceUID") {
                guard let savedDevice = availableInputDevices.first(where: { $0.uid == savedUID }) else {
                    clearSelectedInputDevice()
                    return prepareAudioUsingSystemDefault()
                }

                switch audioEngine.setInputDevice(savedDevice.id) {
                case .success:
                    selectedInputDeviceID = savedDevice.id
                case .failure(let error):
                    return .failure(error)
                }
            } else {
                return prepareAudioUsingSystemDefault()
            }
        }

        return audioEngine.prepare()
    }

    private func prepareAudioUsingSystemDefault() -> Result<Void, AudioEngineError> {
        if case .failure(let error) = audioEngine.setInputDevice(nil) {
            return .failure(error)
        }
        return audioEngine.prepare()
    }

    private func permissionError(for status: PermissionStatus) -> AppErrorPresentation {
        let missing: String
        switch (status.microphone, status.accessibility) {
        case (false, false):
            missing = "Microphone and Accessibility permissions are required."
        case (false, true):
            missing = "Microphone permission is required."
        case (true, false):
            missing = "Accessibility permission is required for the push-to-talk key."
        case (true, true):
            missing = "Required permissions could not be verified."
        }

        return AppErrorPresentation(
            kind: .audio,
            title: "Permissions Required",
            message: missing,
            recoverySuggestion: "Grant access in System Settings > Privacy & Security, then choose Retry Initialization."
        )
    }

    private func errorPresentation(
        kind: RuntimeErrorKind,
        title: String,
        error: any Error,
        defaultRecovery: String? = nil
    ) -> AppErrorPresentation {
        let localizedError = error as? any LocalizedError
        return AppErrorPresentation(
            kind: kind,
            title: title,
            message: localizedError?.errorDescription ?? error.localizedDescription,
            recoverySuggestion: localizedError?.recoverySuggestion ?? defaultRecovery
        )
    }

    private func presentInitializationError(_ error: AppErrorPresentation) {
        isOperational = false
        cancelActiveProcessingForInitializationError()
        pendingStartTask?.cancel()
        invalidateCaptureOperation()
        hotkeyManager.stop()
        transitionToErrorState(.initializationError(error))
    }

    private func cancelActiveProcessingForInitializationError() {
        guard let processingTask = activeProcessingTask,
              let operationID = activeProcessingOperationID
        else { return }

        initializationErrorProcessingTask = processingTask
        initializationErrorProcessingOperationID = operationID
        processingTask.cancel()
    }

    private func presentRuntimeError(
        _ error: AppErrorPresentation,
        overlayMessage: String,
        recoverableRawTranscription: String? = nil,
        outputDestination: RecordingOutputDestination = .standard
    ) {
        guard isOperational else {
            presentInitializationError(error)
            return
        }
        self.recoverableRawTranscription = recoverableRawTranscription
        recoverableOutputDestination = recoverableRawTranscription == nil ? .standard : outputDestination
        transitionToErrorState(.runtimeError(error))
        overlayPanel.show(state: .error(overlayMessage))
        if error.kind == .transcription || error.kind == .paste {
            scheduleTransientErrorDismissal()
        }
    }

    /// Transcription failures (e.g. after a silent recording) are informational:
    /// flash the overlay, then return to `.ready` without requiring a menu action.
    private func scheduleTransientErrorDismissal() {
        transientErrorDismissTask?.cancel()
        let displayDuration = transientErrorDisplayDuration
        transientErrorDismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: displayDuration)
            } catch {
                return
            }
            guard let self, self.isTransientErrorState else { return }
            self.transientErrorDismissTask = nil
            self.overlayPanel.dismiss()
            self.state = .ready
        }
    }

    private var isTransientErrorState: Bool {
        if case .runtimeError(let error) = state,
           error.kind == .transcription || error.kind == .paste {
            return true
        }
        return false
    }

    private func cancelTransientErrorDismissal() {
        transientErrorDismissTask?.cancel()
        transientErrorDismissTask = nil
    }

    private func transitionToErrorState(_ errorState: AppState) {
        state = errorState
    }

    func dismissRuntimeError() {
        guard case .runtimeError(let error) = state, isOperational else { return }
        cancelTransientErrorDismissal()
        if error.kind == .audio {
            retryMicrophone()
            return
        }
        recoverableRawTranscription = nil
        recoverableOutputDestination = .standard
        overlayPanel.dismiss()
        state = .ready
    }

    func retryEnhancement() async {
        guard case .runtimeError(let error) = state,
              error.kind == .enhancement,
              isOperational,
              let rawText = recoverableRawTranscription
        else { return }

        state = .enhancing
        overlayPanel.show(state: .enhancing)
        await enhanceAndComplete(rawText: rawText, outputDestination: recoverableOutputDestination)
    }

    func useRawTranscription() async {
        guard case .runtimeError(let error) = state,
              error.kind == .enhancement,
              isOperational,
              let rawText = recoverableRawTranscription
        else { return }

        let destination = recoverableOutputDestination
        state = .transcribing
        await finishSuccessfulOutput(
            rawText,
            rawText: nil,
            wasEnhanced: false,
            outputDestination: destination
        )
    }

    func dismissClipboardWarning() {
        clipboardWarning = nil
    }

    // MARK: - Last dictation

    var canPasteLastDictation: Bool {
        guard keepLastDictationEnabled, isOperational, !didShutdown,
              let lastDictation, !lastDictation.isEmpty,
              case .ready = state
        else { return false }
        return true
    }

    /// Turning the setting off discards the kept text immediately.
    func setKeepLastDictation(_ enabled: Bool) {
        keepLastDictationEnabled = enabled
        savePreference("keepLastDictationEnabled", value: enabled)
        if !enabled {
            lastDictation = nil
        }
    }

    /// Pastes the kept dictation into the frontmost app again, using the same routing as a
    /// fresh dictation (typing for remote desktop apps, otherwise paste) regardless of Auto-Paste,
    /// because the user asked for it explicitly.
    func pasteLastDictation() async {
        guard canPasteLastDictation else { return }
        do {
            try await Task.sleep(for: pasteAgainDelay)
        } catch {
            return
        }
        guard canPasteLastDictation, let text = lastDictation else { return }

        if pasteManager.outputText(
            text,
            destination: .standard,
            autoPasteEnabled: true,
            typeIntoRemoteDesktops: typeIntoRemoteDesktopsEnabled
        ) == .cancelled {
            presentPasteCancelledError()
        }
    }

    private func handleClipboardRestoreFailure(_ error: PasteManagerError) {
        guard isOperational, !didShutdown else { return }
        clipboardWarning = error.localizedDescription
    }

    // MARK: - Updates

    func checkForUpdates() {
        Task { await updateManager.checkForUpdates(userInitiated: true) }
    }

    func installAvailableUpdate() {
        isUpdateReviewPresented = false
        Task { await updateManager.installPreparedUpdate() }
    }

    func dismissAvailableUpdate() {
        isUpdateReviewPresented = false
        Task { await updateManager.discardPreparedUpdate() }
    }

    /// Stops recording/hotkey/paste activity before AppUpdater replaces the
    /// app bundle. Mirrors `shutdown()` but keeps `didShutdown` false so the
    /// (about-to-be-replaced) process can still report failures if the
    /// install itself fails partway through.
    private func quiesceForUpdateInstall() {
        grammarEnhancer.cancelActiveEnhancement()
        cancelMicrophoneRecovery()
        pendingStartTask?.cancel()
        activeProcessingTask?.cancel()
        invalidateCaptureOperation()
        hotkeyManager.stop()
        pasteManager.flushPendingRestore()
        overlayPanel.dismiss()
        updateManager.stopAutomaticChecks()
    }

    func savePreference(_ key: String, value: Any) {
        UserDefaults.standard.set(value, forKey: key)
    }

    var canManageTranscriptionModels: Bool {
        guard !didShutdown, !isInitializing, pendingTranscriptionModel == nil,
              !isRemovingTranscriptionModel, activeProcessingTask == nil,
              pendingStartTask == nil, captureOperationID == nil
        else { return false }
        if case .initializationError = state { return initializationRetryID == nil }
        if case .modelSelectionRequired = state { return true }
        return state.isReady
    }

    func canRemoveTranscriptionModel(_ model: TranscriptionModel) -> Bool {
        canManageTranscriptionModels && cachedTranscriptionModels.contains(model)
            && model != transcriptionModel
    }

    func selectTranscriptionModel(_ model: TranscriptionModel) async {
        guard canManageTranscriptionModels, model != transcriptionModel else { return }
        let previousState = state
        transcriptionModelMessage = nil
        pendingTranscriptionModel = model
        state = .loading
        do {
            try await loadTranscriptionModel(model, allowDownload: true)
            if !didShutdown {
                transcriptionModel = model
                transcriptionDefaults.set(model.rawValue, forKey: "transcriptionModel")
            }
        } catch {
            let fallback = transcriptionModel.map { " Selected model: \($0.label)." } ?? ""
            transcriptionModelMessage = "Could not load \(model.label).\(fallback) \(error.localizedDescription)"
        }
        pendingTranscriptionModel = nil
        guard !didShutdown else { return }
        switch state {
        case .loading, .downloading: state = previousState
        default: break
        }

        guard transcriptionModel == model, !isOperational else { return }
        if case .initializationError = state {
            await retryInitialization()
        } else {
            await initialize()
        }
    }

    private func restoreSelectedTranscriptionModel() async {
        guard let stored = transcriptionDefaults.string(forKey: "transcriptionModel"),
              let model = TranscriptionModel(rawValue: stored)
        else {
            cachedTranscriptionModels = await transcriptionManager.cachedModels()
            return
        }
        pendingTranscriptionModel = model
        defer { pendingTranscriptionModel = nil }
        do {
            try await loadTranscriptionModel(model, allowDownload: false)
            if !didShutdown { transcriptionModel = model }
        } catch {
            transcriptionModelMessage = "\(model.label) couldn’t be loaded from disk. Select it again to retry, or choose another model."
        }
    }

    private func loadTranscriptionModel(_ model: TranscriptionModel, allowDownload: Bool) async throws {
        let loadID = UUID()
        transcriptionLoadID = loadID
        do {
            try await transcriptionManager.loadModel(model, allowDownload: allowDownload) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.transcriptionLoadID == loadID, !self.didShutdown,
                          progress > 0, progress < 1
                    else { return }
                    switch self.state {
                    case .loading:
                        self.state = .downloading(progress: progress)
                    case .downloading(let previous) where progress >= previous:
                        self.state = .downloading(progress: progress)
                    default:
                        break
                    }
                }
            }
        } catch {
            transcriptionLoadID = nil
            cachedTranscriptionModels = await transcriptionManager.cachedModels()
            throw error
        }
        transcriptionLoadID = nil
        cachedTranscriptionModels = await transcriptionManager.cachedModels()
    }

    func removeTranscriptionModel(_ model: TranscriptionModel) async {
        guard canRemoveTranscriptionModel(model) else { return }
        isRemovingTranscriptionModel = true
        defer { isRemovingTranscriptionModel = false }
        do {
            try await transcriptionManager.removeModel(model)
            transcriptionModelMessage = nil
        } catch {
            transcriptionModelMessage = "Could not remove \(model.label). \(error.localizedDescription)"
        }
        cachedTranscriptionModels = await transcriptionManager.cachedModels()
    }

    func setCohereCleanTranscript(_ enabled: Bool) {
        guard canManageTranscriptionModels, transcriptionModel?.supportsBuiltInCleanup == true else { return }
        cohereCleanTranscript = enabled
        transcriptionDefaults.set(enabled, forKey: "cohereCleanTranscript")
    }

    /// Audio failures are filed as public issues, so they carry a privacy-safe device summary
    /// (transport, format, selection mode) rather than a bare Core Audio status.
    private func logAudioError(_ message: String) {
        errorLogger.logError("\(message) [\(audioDiagnostics(selectedInputDeviceID))]")
    }

    func setAppPresence(_ presence: AppPresence) {
        guard presence != appPresence else { return }
        guard applicationPresenceController.apply(presence, activate: true) else {
            errorLogger.logError("Failed to apply app presence mode \(presence.rawValue)")
            return
        }
        appPresence = presence
        appPresenceDefaults.set(presence.rawValue, forKey: "appPresence")
    }

    func applyRestoredAppPresence() {
        guard applicationPresenceController.apply(appPresence, activate: false) else {
            errorLogger.logError("Failed to restore app presence mode \(appPresence.rawValue)")
            appPresence = .menuBarOnly
            appPresenceDefaults.set(AppPresence.menuBarOnly.rawValue, forKey: "appPresence")
            _ = applicationPresenceController.apply(.menuBarOnly, activate: false)
            return
        }
    }

    func setEnhancedProvider(_ provider: EnhancedProvider) {
        if provider == .appleIntelligence {
            refreshAppleIntelligenceAvailability()
            guard appleIntelligenceAvailability.isAvailable else { return }
        }
        enhancedProvider = provider
        savePreference("enhancedProvider", value: provider.rawValue)
    }

    func setEnhancedModel(_ model: EnhancedModel) {
        enhancedModel = model
        savePreference("enhancedModel", value: model.rawValue)
    }

    func refreshAppleIntelligenceAvailability() {
        appleIntelligenceAvailability = AppleIntelligenceEnhancer.currentAvailability()
        if enhancedProvider == .appleIntelligence,
           !appleIntelligenceAvailability.isAvailable {
            enhancedProvider = .copilot
            savePreference("enhancedProvider", value: EnhancedProvider.copilot.rawValue)
        }
    }

    func setHotkey(_ choice: HotkeyChoice) {
        hotkeyChoice = choice
        hotkeyManager.activeFlag = choice.flag
        hotkeyManager.activeKeyCode = choice.keyCode
        UserDefaults.standard.set(choice.rawValue, forKey: "hotkeyChoice")
    }

    func refreshInputDevices() {
        availableInputDevices = audioEngine.availableInputDevices()
    }

    func setInputDevice(_ device: AudioInputDevice?) {
        guard canChangeInputDevice else {
            appLog.notice("Ignoring input device change while microphone work is active")
            return
        }

        cancelMicrophoneRecovery()
        switch audioEngine.setInputDevice(device?.id) {
        case .success:
            selectedInputDeviceID = device?.id
            if let device {
                UserDefaults.standard.set(device.uid, forKey: "inputDeviceUID")
            } else {
                UserDefaults.standard.removeObject(forKey: "inputDeviceUID")
            }
            updateInputDeviceStatusMessage(for: device)
            switch audioEngine.prepare() {
            case .success:
                if case .runtimeError(let presentation) = state,
                   presentation.kind == .audio {
                    appLog.notice("Microphone validation succeeded after input selection")
                    overlayPanel.dismiss()
                    state = .ready
                }
            case .failure(let error):
                logAudioError("Input device validation failed: \(error.localizedDescription)")
                if device == nil {
                    scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
                } else {
                    presentRuntimeError(
                        errorPresentation(kind: .audio, title: "Microphone Selection Failed", error: error),
                        overlayMessage: "Microphone unavailable"
                    )
                }
            }
        case .failure(let error):
            if device == nil {
                clearSelectedInputDevice()
                inputDeviceStatusMessage = "The previous macOS system input could not be restored."
            }
            logAudioError("Input device selection failed: \(error.localizedDescription)")
            if device == nil {
                scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
            } else {
                presentRuntimeError(
                    errorPresentation(kind: .audio, title: "Microphone Selection Failed", error: error),
                    overlayMessage: "Microphone change failed"
                )
            }
        }
    }

    private func handleInputDevicesChanged() {
        refreshInputDevices()
        if let selectedInputDeviceID,
           !availableInputDevices.contains(where: { $0.id == selectedInputDeviceID }) {
            clearSelectedInputDevice()
            appLog.notice("The selected input device disappeared; following System Default")
            inputDeviceStatusMessage = "Selected input device is no longer available. Waiting for the macOS system default input."
        }

        guard selectedInputDeviceID == nil,
              captureOperationID == nil,
              pendingStartTask == nil,
              activeProcessingTask == nil
        else {
            return
        }
        scheduleSystemDefaultRecovery(showTransientError: false)
    }

    private func clearSelectedInputDevice() {
        selectedInputDeviceID = nil
        UserDefaults.standard.removeObject(forKey: "inputDeviceUID")
    }

    private func handleAudioFailure(_ error: AudioEngineError) {
        guard !didShutdown, isOperational else { return }

        if let operationID = captureOperationID, captureHandle == nil {
            logAudioError(
                "Runtime audio failure invalidated pending capture: \(error.localizedDescription)"
            )
            pendingStartTask?.cancel()
            invalidateCaptureOperation(ifCurrent: operationID)
            if selectedInputDeviceID == nil {
                scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
            } else {
                presentRuntimeError(
                    errorPresentation(kind: .audio, title: "Microphone Became Unavailable", error: error),
                    overlayMessage: "Microphone unavailable"
                )
            }
            return
        }

        guard let operationID = captureOperationID,
              let handle = captureHandle
        else {
            logAudioError("Runtime audio failure: \(error.localizedDescription)")
            inputDeviceStatusMessage = "The microphone configuration failed: \(error.localizedDescription)"
            if selectedInputDeviceID == nil {
                scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
            } else {
                presentRuntimeError(
                    errorPresentation(kind: .audio, title: "Microphone Became Unavailable", error: error),
                    overlayMessage: "Microphone unavailable"
                )
            }
            return
        }

        logAudioError(
            "Runtime audio failure invalidated capture generation \(handle.generation): \(error.localizedDescription)"
        )
        activeProcessingTask?.cancel()
        pendingStartTask?.cancel()
        invalidateCaptureOperation(ifCurrent: operationID)
        overlayPanel.dismiss()
        presentRuntimeError(
            errorPresentation(kind: .audio, title: "Microphone Became Unavailable", error: error),
            overlayMessage: "Microphone unavailable"
        )
        Task { @MainActor [weak self] in
            _ = await self?.stopCaptureOnce(handle)
            guard let self, self.selectedInputDeviceID == nil else { return }
            self.scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
        }
    }

    func retryMicrophone() {
        guard case .runtimeError(let presentation) = state,
              presentation.kind == .audio,
              isOperational,
              !didShutdown
        else { return }

        cancelMicrophoneRecovery()
        refreshInputDevices()
        if let selectedInputDeviceID,
           !availableInputDevices.contains(where: { $0.id == selectedInputDeviceID }) {
            appLog.notice("Clearing unavailable input selection before microphone retry")
        }

        switch prepareAudioForStartup() {
        case .success:
            appLog.notice("Microphone retry validation succeeded")
            updateInputDeviceStatusMessage()
            overlayPanel.dismiss()
            state = .ready
        case .failure(let error):
            logAudioError("Microphone retry validation failed: \(error.localizedDescription)")
            if selectedInputDeviceID == nil {
                scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
            } else {
                presentRuntimeError(
                    errorPresentation(kind: .audio, title: "Microphone Still Unavailable", error: error),
                    overlayMessage: "Microphone unavailable"
                )
            }
        }
    }

    private func scheduleSystemDefaultRecovery(
        showTransientError: Bool,
        initialError: AudioEngineError? = nil
    ) {
        guard selectedInputDeviceID == nil,
              isOperational,
              !didShutdown,
              captureOperationID == nil,
              pendingStartTask == nil,
              activeProcessingTask == nil,
              microphoneRecoveryTask == nil
        else { return }

        let recoveryID = UUID()
        microphoneRecoveryID = recoveryID
        if showTransientError, let initialError {
            presentRuntimeError(
                errorPresentation(
                    kind: .audio,
                    title: "Microphone Temporarily Unavailable",
                    error: initialError,
                    defaultRecovery: "OpenWritr is waiting for the macOS system input to become available."
                ),
                overlayMessage: "Reconnecting microphone"
            )
        }
        inputDeviceStatusMessage = "Waiting for the macOS system default input to become available."

        microphoneRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let delays: [Duration] = [
                .milliseconds(250),
                .milliseconds(500),
                .seconds(1),
                .seconds(2),
            ]
            var lastError = initialError

            for delay in delays {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard self.microphoneRecoveryID == recoveryID,
                      self.selectedInputDeviceID == nil,
                      self.isOperational,
                      !self.didShutdown,
                      self.captureOperationID == nil,
                      self.pendingStartTask == nil,
                      self.activeProcessingTask == nil
                else { return }

                self.refreshInputDevices()
                switch self.prepareAudioUsingSystemDefault() {
                case .success:
                    appLog.notice("System Default microphone recovered automatically")
                    self.inputDeviceStatusMessage = "Using System Default. OpenWritr follows the current macOS system input device."
                    self.microphoneRecoveryTask = nil
                    self.microphoneRecoveryID = nil
                    if case .runtimeError(let presentation) = self.state,
                       presentation.kind == .audio {
                        self.overlayPanel.dismiss()
                        self.state = .ready
                    }
                    return
                case .failure(let error):
                    lastError = error
                    appLog.debug("System Default recovery attempt failed: \(error.localizedDescription, privacy: .public)")
                }
            }

            guard self.microphoneRecoveryID == recoveryID,
                  self.captureOperationID == nil,
                  self.pendingStartTask == nil,
                  self.activeProcessingTask == nil
            else { return }
            self.microphoneRecoveryTask = nil
            self.microphoneRecoveryID = nil
            let error = lastError ?? .noDefaultInputDevice
            self.inputDeviceStatusMessage = "The macOS system input is still unavailable: \(error.localizedDescription)"
            self.presentRuntimeError(
                self.errorPresentation(
                    kind: .audio,
                    title: "Microphone Still Unavailable",
                    error: error
                ),
                overlayMessage: "Microphone unavailable"
            )
        }
    }

    private func cancelMicrophoneRecovery() {
        microphoneRecoveryTask?.cancel()
        microphoneRecoveryTask = nil
        microphoneRecoveryID = nil
    }

    func setEnhancedOpenAIAPIKey(_ value: String) {
        enhancedOpenAIAPIKey = value
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainStore.deleteValue(
                service: Self.keychainService,
                account: Self.enhancementAPIKeyAccount
            )
        } else {
            _ = KeychainStore.saveString(
                value,
                service: Self.keychainService,
                account: Self.enhancementAPIKeyAccount
            )
        }
        UserDefaults.standard.removeObject(forKey: "enhancedOpenAIAPIKey")
    }

    func setSelectedOpenAIModel(_ value: String) {
        selectedOpenAIModel = value
        UserDefaults.standard.set(value, forKey: "selectedOpenAIModel")
        UserDefaults.standard.removeObject(forKey: "enhancedOpenAIModelOverride")
    }

    func refreshOpenAIModels() async {
        guard !isRefreshingOpenAIModels else { return }

        isRefreshingOpenAIModels = true
        openAIModelRefreshMessage = nil
        defer { isRefreshingOpenAIModels = false }

        guard let url = openAIModelsURL(from: enhancedOpenAIBaseURL) else {
            openAIModelRefreshMessage = "Base URL is invalid."
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        if let apiKey = resolvedEnhancedAPIKey(), !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                openAIModelRefreshMessage = "Models endpoint returned an invalid response."
                return
            }

            guard (200..<300).contains(httpResponse.statusCode) else {
                openAIModelRefreshMessage = "Models endpoint failed with HTTP \(httpResponse.statusCode)."
                return
            }

            let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
            let models = Array(Set(decoded.data.map(\ .id))).sorted()
            availableOpenAIModels = models

            if models.isEmpty {
                openAIModelRefreshMessage = "No models returned by the endpoint."
                return
            }

            openAIModelRefreshMessage = "Loaded \(models.count) models."
        } catch {
            openAIModelRefreshMessage = "Failed to refresh models: \(error.localizedDescription)"
        }
    }

    func setEnhancementPrompt(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == modelDefaultEnhancementPrompt {
            customEnhancementPrompts.removeValue(forKey: enhancementPromptTargetKey)
        } else {
            customEnhancementPrompts[enhancementPromptTargetKey] = trimmed
        }
        persistCustomEnhancementPrompts()
    }

    func resetEnhancementPrompt() {
        customEnhancementPrompts.removeValue(forKey: enhancementPromptTargetKey)
        persistCustomEnhancementPrompts()
    }

    func hasCustomEnhancementPrompt(
        provider: EnhancedProvider,
        model: EnhancedModel,
        openAIModel: String
    ) -> Bool {
        customEnhancementPrompts[
            GrammarEnhancer.promptTargetKey(
                provider: provider,
                model: model,
                openAIModel: openAIModel
            )
        ] != nil
    }

    func copyCurrentEnhancementPrompt(
        to provider: EnhancedProvider,
        model: EnhancedModel,
        openAIModel: String
    ) {
        let key = GrammarEnhancer.promptTargetKey(
            provider: provider,
            model: model,
            openAIModel: openAIModel
        )
        customEnhancementPrompts[key] = enhancementPrompt
        persistCustomEnhancementPrompts()
    }

    private func restoreCustomEnhancementPrompts(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.customPromptsPreferenceKey) {
            if let store = try? JSONDecoder().decode(CustomPromptStore.self, from: data),
               store.version <= Self.customPromptsStoreVersion {
                customEnhancementPrompts = store.prompts
                if store.version < Self.customPromptsStoreVersion {
                    persistCustomEnhancementPrompts()
                }
            } else if let legacyDictionary = try? JSONDecoder().decode(
                [String: String].self,
                from: data
            ) {
                customEnhancementPrompts = legacyDictionary
                persistCustomEnhancementPrompts()
            }
        }

        let migratedPrompts = EnhancedModel.migratingCopilotPrompts(customEnhancementPrompts)
        if migratedPrompts != customEnhancementPrompts {
            customEnhancementPrompts = migratedPrompts
            persistCustomEnhancementPrompts()
        }

        guard let legacyPrompt = defaults.string(forKey: "enhancementPrompt") else { return }
        let trimmed = legacyPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let migratedPrompt = GrammarEnhancer.migrateLegacyCleanupPrompt(
            trimmed,
            provider: enhancedProvider,
            model: enhancedModel,
            openAIModel: selectedOpenAIModel
        )
        if !trimmed.isEmpty,
           migratedPrompt != modelDefaultEnhancementPrompt,
           customEnhancementPrompts[enhancementPromptTargetKey] == nil {
            customEnhancementPrompts[enhancementPromptTargetKey] = migratedPrompt
            persistCustomEnhancementPrompts()
        }
        defaults.removeObject(forKey: "enhancementPrompt")
    }

    private func persistCustomEnhancementPrompts() {
        let store = CustomPromptStore(
            version: Self.customPromptsStoreVersion,
            prompts: customEnhancementPrompts
        )
        guard let data = try? JSONEncoder().encode(store) else {
            errorLogger.logError("Failed to encode custom enhancement prompts")
            return
        }
        UserDefaults.standard.set(data, forKey: Self.customPromptsPreferenceKey)
    }


    func toggleLaunchAtLogin() {
        guard case .ready = state, isOperational else { return }

        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
                launchAtLogin = false
            } else {
                try SMAppService.mainApp.register()
                launchAtLogin = true
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorLogger.logError(
                "Launch-at-login update failed: \(error.localizedDescription)"
            )
            if isOperational {
                presentRuntimeError(
                    errorPresentation(
                        kind: .transcription,
                        title: "Launch at Login Could Not Be Changed",
                        error: error,
                        defaultRecovery: "Check Login Items in System Settings, then try again."
                    ),
                    overlayMessage: "Setting could not be changed"
                )
            }
        }
    }

    func startProcessingStoppedRecording(shortcut: RecordingShortcut) {
        guard isOperational,
              !didShutdown,
              let operationID = captureOperationID
        else { return }

        captureTriggerMode = resolvedRecordingMode(for: shortcut.mode)
        captureOutputDestination = shortcut.destination
        if case .preparingMicrophone = state {
            releaseRequested = true
            appLog.debug("Retained release for pending microphone operation")
            return
        }

        guard case .listening = state,
              let handle = captureHandle,
              handle.generation == captureHandle?.generation,
              activeProcessingTask == nil
        else { return }

        activeProcessingOperationID = operationID
        activeProcessingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.clearActiveProcessingTask(ifCurrent: operationID)
            }
            await self.stopListeningAndTranscribe(
                operationID: operationID,
                handle: handle,
                triggerMode: self.captureTriggerMode ?? shortcut.mode,
                expectedState: .listening
            )
        }
    }

    private func clearActiveProcessingTask(ifCurrent operationID: UUID) {
        guard activeProcessingOperationID == operationID else { return }
        activeProcessingTask = nil
        activeProcessingOperationID = nil
    }

    private func resolvedRecordingMode(
        for shortcutMode: RecordingShortcutMode
    ) -> RecordingShortcutMode {
        shortcutMode.resolved(
            enhancementEnabled: enhancedModeEnabled,
            alwaysEnhanced: alwaysEnhancedEnabled
        )
    }

    private func updateRecordingMode(shortcut: RecordingShortcut) {
        guard captureOperationID != nil else { return }
        let mode = resolvedRecordingMode(for: shortcut.mode)
        captureTriggerMode = mode
        captureOutputDestination = shortcut.destination
        if case .listening = state {
            overlayPanel.show(state: .listening(enhanced: mode == .enhanced, destination: shortcut.destination))
        }
    }

    func startListening(
        triggerMode: RecordingShortcutMode = .normal,
        outputDestination: RecordingOutputDestination = .standard
    ) {
        guard state.isReady || isTransientErrorState,
              isOperational,
              !didShutdown,
              pendingTranscriptionModel == nil,
              !isRemovingTranscriptionModel,
              activeProcessingTask == nil,
              pendingStartTask == nil,
              captureOperationID == nil
        else { return }

        cancelTransientErrorDismissal()
        cancelMicrophoneRecovery()
        recoverableRawTranscription = nil
        recoverableOutputDestination = .standard
        let operationID = UUID()
        captureOperationID = operationID
        captureHandle = nil
        captureTriggerMode = resolvedRecordingMode(for: triggerMode)
        captureOutputDestination = outputDestination
        releaseRequested = false
        state = .preparingMicrophone
        appLog.debug("Starting asynchronous microphone preparation")

        pendingStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.completeCaptureStart(operationID: operationID)
        }
    }

    func stopListeningAndTranscribe(triggerMode: RecordingShortcutMode = .normal) async {
        guard case .listening = state,
              isOperational,
              !didShutdown,
              let operationID = captureOperationID,
              let handle = captureHandle
        else { return }
        await stopListeningAndTranscribe(
            operationID: operationID,
            handle: handle,
            triggerMode: captureTriggerMode ?? triggerMode,
            expectedState: .listening
        )
    }

    private enum CaptureStopExpectedState {
        case preparingMicrophone
        case listening
    }

    private func completeCaptureStart(operationID: UUID) async {
        let result = await audioEngine.startCapture()

        switch result {
        case .failure(let error):
            let operationIsCurrent = captureOperationID == operationID
            clearPendingStartTask(ifCurrent: operationID)
            guard operationIsCurrent else { return }
            invalidateCaptureOperation(ifCurrent: operationID)

            if case .captureCancelled = error,
               didShutdown || Task.isCancelled {
                appLog.debug("Ignoring cancelled microphone start for invalidated operation")
                return
            }
            guard isOperational,
                  !didShutdown,
                  !Task.isCancelled,
                  case .preparingMicrophone = state
            else { return }
            presentMicrophoneStartFailure(error)

        case .success(let handle):
            guard captureOperationID == operationID,
                  isOperational,
                  !didShutdown,
                  !Task.isCancelled,
                  case .preparingMicrophone = state
            else {
                clearPendingStartTask(ifCurrent: operationID)
                appLog.debug("Stopping stale successful capture generation \(handle.generation)")
                _ = await stopCaptureOnce(handle)
                return
            }

            captureHandle = handle
            guard captureOperationID == operationID,
                  captureHandle?.generation == handle.generation,
                  isOperational,
                  !didShutdown,
                  !Task.isCancelled,
                  case .preparingMicrophone = state
            else {
                clearPendingStartTask(ifCurrent: operationID)
                _ = await stopCaptureOnce(handle)
                return
            }

            // A Bluetooth headset delivers audio only after it has switched to its microphone
            // profile. The capture is already recording, so waiting loses nothing, and the tone and
            // the Listening overlay then mean that speech is actually being captured.
            let receivedAudio = await audioEngine.waitForFirstAudio(handle: handle, timeout: firstAudioTimeout)
            guard captureOperationID == operationID,
                  captureHandle?.generation == handle.generation,
                  isOperational,
                  !didShutdown,
                  !Task.isCancelled,
                  case .preparingMicrophone = state
            else {
                clearPendingStartTask(ifCurrent: operationID)
                _ = await stopCaptureOnce(handle)
                return
            }

            // A capture that stays silent must not announce itself as listening.
            guard receivedAudio else {
                invalidateCaptureOperation(ifCurrent: operationID)
                _ = await stopCaptureOnce(handle)
                guard isOperational, !didShutdown, case .preparingMicrophone = state else { return }
                presentMicrophoneStartFailure(.engineStartFailed("No audio arrived from the microphone."))
                return
            }

            if releaseRequested {
                await stopListeningAndTranscribe(
                    operationID: operationID,
                    handle: handle,
                    triggerMode: captureTriggerMode ?? .normal,
                    expectedState: .preparingMicrophone
                )
                clearPendingStartTask(ifCurrent: operationID)
                return
            }

            clearPendingStartTask(ifCurrent: operationID)
            state = .listening
            overlayPanel.show(
                state: .listening(
                    enhanced: captureTriggerMode == .enhanced,
                    destination: captureOutputDestination
                )
            )
            if soundEnabled {
                soundManager.playStartSound()
            }
        }
    }

    private func presentMicrophoneStartFailure(_ error: AudioEngineError) {
        logAudioError("Microphone start failed: \(error.localizedDescription)")
        if selectedInputDeviceID == nil {
            scheduleSystemDefaultRecovery(showTransientError: true, initialError: error)
        } else {
            presentRuntimeError(
                errorPresentation(kind: .audio, title: "Microphone Preparation Failed", error: error),
                overlayMessage: "Microphone unavailable"
            )
        }
    }

    private func stopListeningAndTranscribe(
        operationID: UUID,
        handle: CaptureHandle,
        triggerMode: RecordingShortcutMode,
        expectedState: CaptureStopExpectedState
    ) async {
        guard captureOperationIsCurrent(
            operationID: operationID,
            handle: handle,
            expectedState: expectedState
        ) else { return }

        await audioEngine.waitForCaptureToSettle(
            handle: handle,
            idleWindow: captureDrainIdleDuration,
            maxWait: captureDrainTimeout,
            pollInterval: .milliseconds(10)
        )
        guard captureOperationIsCurrent(
            operationID: operationID,
            handle: handle,
            expectedState: expectedState
        ) else { return }

        let samples = await stopCaptureOnce(handle)
        guard captureOperationIsCurrent(
            operationID: operationID,
            handle: handle,
            expectedState: expectedState
        ) else { return }
        guard let samples else {
            errorLogger.logError("Capture generation \(handle.generation) stopped without samples")
            invalidateCaptureOperation(ifCurrent: operationID)
            presentRuntimeError(
                AppErrorPresentation(
                    kind: .audio,
                    title: "Microphone Capture Failed",
                    message: "The active microphone capture became unavailable.",
                    recoverySuggestion: "Reconnect the input device, then retry the microphone."
                ),
                overlayMessage: "Microphone unavailable"
            )
            return
        }

        state = .transcribing
        overlayPanel.show(state: .transcribing)
        if soundEnabled {
            soundManager.playStopSound()
        }

        let minSamples = Int(16_000 * 0.3)
        guard samples.count > minSamples else {
            returnToReady(operationID: operationID)
            return
        }

        let rms = sqrt(samples.map { $0 * $0 }.reduce(0, +) / Float(samples.count))
        guard rms > 0.005 else {
            returnToReady(operationID: operationID)
            return
        }

        do {
            let transcriptionSamples = TranscriptionInput.paddedIfNeeded(samples)
            let text = try await transcriptionManager.transcribe(
                samples: transcriptionSamples,
                clean: transcriptionModel?.supportsBuiltInCleanup == true && cohereCleanTranscript
            )
            guard captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: .transcribing
            ) else { return }

            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                returnToReady(operationID: operationID)
                return
            }

            if triggerMode == .enhanced {
                state = .enhancing
                overlayPanel.show(state: .enhancing)
                await enhanceAndComplete(
                    rawText: trimmed,
                    outputDestination: captureOutputDestination,
                    captureOperation: (operationID, handle)
                )
            } else {
                await finishSuccessfulOutput(
                    trimmed,
                    rawText: nil,
                    wasEnhanced: false,
                    outputDestination: captureOutputDestination,
                    captureOperation: (operationID, handle)
                )
            }
        } catch {
            guard captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: .transcribing
            ) else { return }
            errorLogger.logError(
                "Transcription failed for \(samples.count) captured samples: \(error.localizedDescription)"
            )
            clearCaptureOperation(ifCurrent: operationID)
            presentRuntimeError(
                errorPresentation(
                    kind: .transcription,
                    title: "Transcription Failed",
                    error: error,
                    defaultRecovery: "Dismiss this error, then try recording again."
                ),
                overlayMessage: "Transcription failed"
            )
        }
    }

    private func enhanceAndComplete(
        rawText: String,
        outputDestination: RecordingOutputDestination = .standard,
        captureOperation: (UUID, CaptureHandle)? = nil
    ) async {
        let result = await grammarEnhancer.enhance(
            text: rawText,
            model: enhancedModel,
            provider: enhancedProvider,
            openAIConfiguration: currentOpenAIConfiguration(),
            prompt: enhancementPrompt
        )
        if let (operationID, handle) = captureOperation {
            guard captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: .enhancing
            ) else { return }
        } else {
            guard case .enhancing = state, isOperational, !didShutdown else { return }
        }

        lastEnhancementModel = result.effectiveModel
        lastEnhancementProvider = result.providerDisplayName
        lastEnhancementWarning = result.warning
        guard result.didSucceed else {
            if let (operationID, _) = captureOperation {
                clearCaptureOperation(ifCurrent: operationID)
            }
            presentRuntimeError(
                AppErrorPresentation(
                    kind: .enhancement,
                    title: "Enhancement Failed",
                    message: result.warning ?? "The enhancement provider did not return a result.",
                    recoverySuggestion: "Retry enhancement or use the raw transcript."
                ),
                overlayMessage: "Enhancement failed",
                recoverableRawTranscription: rawText,
                outputDestination: outputDestination
            )
            return
        }

        let output = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            recoverableRawTranscription = nil
            recoverableOutputDestination = .standard
            if let (operationID, _) = captureOperation {
                returnToReady(operationID: operationID)
            } else {
                returnToReady()
            }
            return
        }
        await finishSuccessfulOutput(
            output,
            rawText: rawText,
            wasEnhanced: true,
            outputDestination: outputDestination,
            captureOperation: captureOperation
        )
    }

    private func finishSuccessfulOutput(
        _ text: String,
        rawText: String?,
        wasEnhanced: Bool,
        outputDestination: RecordingOutputDestination = .standard,
        captureOperation: (UUID, CaptureHandle)? = nil
    ) async {
        recoverableRawTranscription = nil
        recoverableOutputDestination = .standard
        lastTranscription = text
        lastRawTranscription = rawText ?? ""
        lastWasEnhanced = wasEnhanced
        if keepLastDictationEnabled {
            lastDictation = text
        }

        if pasteManager.outputText(
            text,
            destination: outputDestination,
            autoPasteEnabled: autoPasteEnabled,
            typeIntoRemoteDesktops: typeIntoRemoteDesktopsEnabled
        ) == .cancelled {
            if let (operationID, _) = captureOperation {
                clearCaptureOperation(ifCurrent: operationID)
            }
            presentPasteCancelledError(outputDestination: outputDestination)
            return
        }

        overlayPanel.show(state: outputDestination == .clipboard ? .copied : .done)
        do {
            try await Task.sleep(for: doneDisplayDuration)
        } catch is CancellationError {
            return
        } catch {
            errorLogger.logError("Done overlay delay failed: \(error.localizedDescription)")
        }

        guard isOperational, !didShutdown else { return }
        if let (operationID, handle) = captureOperation {
            guard captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: wasEnhanced ? .enhancing : .transcribing
            ) else { return }
        }
        if wasEnhanced {
            guard case .enhancing = state else { return }
        } else {
            guard case .transcribing = state else { return }
        }
        overlayPanel.dismiss()
        if let (operationID, _) = captureOperation {
            clearCaptureOperation(ifCurrent: operationID)
        }
        state = .ready
    }

    private func presentPasteCancelledError(outputDestination: RecordingOutputDestination = .standard) {
        if outputDestination == .clipboard {
            presentRuntimeError(
                AppErrorPresentation(
                    kind: .paste,
                    title: "Clipboard Output Failed",
                    message: pasteManager.lastError?.localizedDescription
                        ?? "OpenWritr could not copy the transcript to the clipboard.",
                    recoverySuggestion: "The transcript is retained in OpenWritr. Check the clipboard, then try again."
                ),
                overlayMessage: "Clipboard failed"
            )
            return
        }
        if pasteManager.lastError == .typingFailed {
            presentRuntimeError(
                AppErrorPresentation(
                    kind: .paste,
                    title: "Typing Failed",
                    message: pasteManager.lastError?.localizedDescription
                        ?? "OpenWritr could not type the transcript.",
                    recoverySuggestion: "The transcript is retained in OpenWritr. Check that your keyboard layout has keys for the text and that Accessibility access is granted, then try again."
                ),
                overlayMessage: "Typing failed"
            )
            return
        }
        presentRuntimeError(
            AppErrorPresentation(
                kind: .paste,
                title: "Paste Cancelled",
                message: "OpenWritr could not preserve the clipboard, so the transcript was not pasted.",
                recoverySuggestion: "Replace or clear the clipboard contents, then record again."
            ),
            overlayMessage: "Clipboard could not be preserved; paste cancelled"
        )
    }

    private func returnToReady(operationID: UUID? = nil) {
        guard isOperational else { return }
        if let operationID {
            guard captureOperationID == operationID else { return }
            clearCaptureOperation(ifCurrent: operationID)
        }
        overlayPanel.dismiss()
        state = .ready
    }

    private enum CaptureOperationExpectedState {
        case preparingMicrophone
        case listening
        case transcribing
        case enhancing
    }

    private func captureOperationIsCurrent(
        operationID: UUID,
        handle: CaptureHandle,
        expectedState: CaptureOperationExpectedState
    ) -> Bool {
        guard captureOperationID == operationID,
              captureHandle?.generation == handle.generation,
              isOperational,
              !didShutdown,
              !Task.isCancelled
        else { return false }

        switch (expectedState, state) {
        case (.preparingMicrophone, .preparingMicrophone),
             (.listening, .listening),
             (.transcribing, .transcribing),
             (.enhancing, .enhancing):
            return true
        default:
            return false
        }
    }

    private func captureOperationIsCurrent(
        operationID: UUID,
        handle: CaptureHandle,
        expectedState: CaptureStopExpectedState
    ) -> Bool {
        switch expectedState {
        case .preparingMicrophone:
            return captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: CaptureOperationExpectedState.preparingMicrophone
            )
        case .listening:
            return captureOperationIsCurrent(
                operationID: operationID,
                handle: handle,
                expectedState: CaptureOperationExpectedState.listening
            )
        }
    }

    private func stopCaptureOnce(_ handle: CaptureHandle) async -> [Float]? {
        guard stoppedCaptureGenerations.insert(handle.generation).inserted else {
            return nil
        }
        return await audioEngine.stopCapture(handle: handle)
    }

    private func clearPendingStartTask(ifCurrent operationID: UUID) {
        guard captureOperationID == operationID else { return }
        pendingStartTask = nil
    }

    private func clearCaptureOperation(ifCurrent operationID: UUID) {
        guard captureOperationID == operationID else { return }
        captureOperationID = nil
        captureHandle = nil
        captureTriggerMode = nil
        captureOutputDestination = .standard
        releaseRequested = false
        pendingStartTask = nil
        clearActiveProcessingTask(ifCurrent: operationID)
    }

    private func invalidateCaptureOperation(ifCurrent operationID: UUID? = nil) {
        if let operationID, captureOperationID != operationID { return }
        if let handle = captureHandle {
            appLog.debug("Invalidating capture generation \(handle.generation)")
        }
        captureOperationID = nil
        captureHandle = nil
        captureTriggerMode = nil
        captureOutputDestination = .standard
        releaseRequested = false
        pendingStartTask = nil
        activeProcessingTask = nil
        activeProcessingOperationID = nil
    }


    private func currentOpenAIConfiguration() -> GrammarEnhancer.OpenAIConfiguration {
        .init(baseURL: enhancedOpenAIBaseURL, apiKey: resolvedEnhancedAPIKey(), modelOverride: selectedOpenAIModel)
    }

    private func resolvedEnhancedAPIKey() -> String? {
        let trimmed = enhancedOpenAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? EnhancedProvider.defaultOpenAIAPIKey : trimmed
    }

    private func updateInputDeviceStatusMessage(for device: AudioInputDevice? = nil) {
        if let device {
            inputDeviceStatusMessage = "Selected input: \(device.name). OpenWritr records directly from this device without changing the macOS system input."
        } else if let selectedID = selectedInputDeviceID, let device = availableInputDevices.first(where: { $0.id == selectedID }) {
            inputDeviceStatusMessage = "Selected input: \(device.name). OpenWritr records directly from this device without changing the macOS system input."
        } else {
            inputDeviceStatusMessage = "Using System Default. OpenWritr follows the current macOS system input device."
        }
    }

    private struct OpenAIModelsResponse: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    private func openAIModelsURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return nil }
        let pathParts = components.path.split(separator: "/").map(String.init)
        if pathParts.last == "models" { return components.url }
        var updatedPathParts = pathParts
        if updatedPathParts.last != "v1" { updatedPathParts.append("v1") }
        updatedPathParts.append("models")
        components.path = "/" + updatedPathParts.joined(separator: "/")
        return components.url
    }

    func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true
        isOperational = false

        grammarEnhancer.cancelActiveEnhancement()
        cancelMicrophoneRecovery()
        pendingStartTask?.cancel()
        activeProcessingTask?.cancel()
        invalidateCaptureOperation()
        hotkeyManager.stop()
        pasteManager.flushPendingRestore()
        recoverableRawTranscription = nil
        recoverableOutputDestination = .standard
        lastDictation = nil
        overlayPanel.dismiss()
        updateManager.stopAutomaticChecks()

        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }

        audioEngine.onDevicesChanged = nil
        audioEngine.onFailure = nil
        audioEngine.onAudioLevel = nil
        hotkeyManager.onRecordingStarted = nil
        hotkeyManager.onRecordingModeChanged = nil
        hotkeyManager.onRecordingStopped = nil
        pasteManager.onRestoreFailed = nil

        _ = audioEngine.shutdown()
    }
}

final class OpenWritrApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

struct OpenWritrApp: App {
    @NSApplicationDelegateAdaptor(OpenWritrApplicationDelegate.self) private var applicationDelegate
    @State private var viewModel: AppViewModel

    init() {
        let viewModel = AppViewModel()
        _viewModel = State(initialValue: viewModel)
        Task { @MainActor in
            await viewModel.setup()
        }
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInsertion) {
            MenuBarView(viewModel: viewModel)
        } label: {
            menuBarIcon
        }

        Settings {
            SettingsView(viewModel: viewModel)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenSettingsButton()
            }
        }

        Window("About OpenWritr", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
    }

    private var menuBarInsertion: Binding<Bool> {
        Binding(
            get: { viewModel.appPresence.showsMenuBar },
            set: { isInserted in
                guard isInserted != viewModel.appPresence.showsMenuBar else { return }
                if isInserted {
                    viewModel.setAppPresence(
                        viewModel.appPresence.showsDock ? .dockAndMenuBar : .menuBarOnly
                    )
                } else if viewModel.appPresence.showsDock {
                    viewModel.setAppPresence(.dockOnly)
                }
            }
        )
    }

    private var menuBarIcon: some View {
        Group {
            switch viewModel.state {
            case .preparingMicrophone:
                Image(systemName: "mic.badge.plus")
            case .listening:
                Image(systemName: "mic.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.red)
            case .transcribing:
                Image(systemName: "ellipsis.circle")
            case .enhancing:
                Image(systemName: "sparkles")
            case .modelSelectionRequired:
                Image(systemName: "mic.slash")
            case .loading:
                Image(systemName: "circle.dashed")
            case .downloading:
                Image(systemName: "arrow.down.circle")
            case .initializationError, .runtimeError:
                Image(systemName: "exclamationmark.triangle")
            default:
                Image(systemName: "mic")
            }
        }
    }
}

/// Process entry point. Internal command-line modes exercise production code
/// without starting the menu bar app or requesting interactive permissions.
@main
enum OpenWritrEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--self-test") {
            SelfTest.run(arguments: arguments)
        } else if arguments.contains("--render-ui-snapshots") {
            UISnapshotRenderer.run(arguments: arguments)
        } else {
            OpenWritrApp.main()
        }
    }
}
