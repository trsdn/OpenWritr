import Foundation
import FluidAudio

enum TranscriptionModel: String, CaseIterable, Identifiable, Sendable {
    case parakeet
    case parakeetUltra
    case cohereNano
    case cohereFull

    var id: Self { self }

    var label: String {
        switch self {
        case .parakeet: "Parakeet v3 (Recommended)"
        case .parakeetUltra: "Parakeet Ultra"
        case .cohereNano: "Cohere Transcribe 2 Nano"
        case .cohereFull: "Cohere Transcribe 2 Full"
        }
    }

    var downloadSize: String {
        switch self {
        case .parakeet: "460 MB"
        case .parakeetUltra: "630 MB"
        case .cohereNano: "500 MB"
        case .cohereFull: "4 GB"
        }
    }

    var supportsBuiltInCleanup: Bool { cohereConfig != nil }

    fileprivate var parakeetVersion: AsrModelVersion? {
        switch self {
        case .parakeet: .v3
        case .parakeetUltra: .ultra
        case .cohereNano, .cohereFull: nil
        }
    }

    fileprivate var cohereConfig: CohereAsrConfig.Model? {
        switch self {
        case .parakeet, .parakeetUltra: nil
        case .cohereNano: .transcribe2Nano
        case .cohereFull: .transcribe2
        }
    }
}

protocol Transcribing: Sendable {
    func loadModel(
        _ model: TranscriptionModel,
        allowDownload: Bool,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws
    func transcribe(samples: [Float], clean: Bool) async throws -> String
    func cachedModels() async -> Set<TranscriptionModel>
    func removeModel(_ model: TranscriptionModel) async throws
}

enum TranscriptionInput {
    /// The ASR model rejects input shorter than one second of 16 kHz audio.
    static let minimumSampleCount = 16_000

    static func paddedIfNeeded(_ samples: [Float]) -> [Float] {
        guard samples.count < minimumSampleCount else { return samples }
        return samples + repeatElement(0, count: minimumSampleCount - samples.count)
    }
}

actor TranscriptionManager: Transcribing {
    private enum Backend {
        case parakeet(AsrManager)
        case cohere(CoherePipeline, CoherePipeline.LoadedModels)
    }

    private let cache: TranscriptionModelCache
    private var loaded: (model: TranscriptionModel, backend: Backend)?

    init(cache: TranscriptionModelCache = TranscriptionModelCache()) {
        self.cache = cache
    }

    func loadModel(
        _ model: TranscriptionModel,
        allowDownload: Bool,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws {
        if loaded?.model == model { return }
        let progress: ProgressHandler = { update in
            if case .downloading(_, let totalFiles) = update.phase, totalFiles > 0 {
                progressHandler(update.fractionCompleted * 0.95)
            }
        }
        let backend: Backend
        if let config = model.cohereConfig {
            let root = cache.directory(for: model)
            let directory = root.appending(path: config.repo.folderName, directoryHint: .isDirectory)
            let completedDownload = directory.appending(path: ".openwritr-coreml-ready")
            let needsDownload = !FileManager.default.fileExists(atPath: completedDownload.path)
            if needsDownload {
                guard allowDownload else { throw TranscriptionError.modelNotDownloaded }
                try await ModelHub.download(config.repo, to: root, progressHandler: progress)
            }
            let models = try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: config,
                wordTimestamps: false
            )
            backend = .cohere(CoherePipeline(), models)
            if needsDownload {
                try Data().write(to: completedDownload, options: .atomic)
            }
        } else if let version = model.parakeetVersion {
            let directory = cache.directory(for: model)
            let models: AsrModels
            if allowDownload {
                models = try await AsrModels.downloadAndLoad(to: directory, version: version, progressHandler: progress)
            } else {
                guard AsrModels.modelsExist(at: directory, version: version) else {
                    throw TranscriptionError.modelNotDownloaded
                }
                // Keep the normal encoder configuration without FluidAudio's automatic redownload on load failure.
                let previousOfflineMode = ModelHub.offlineMode
                ModelHub.offlineMode = true
                defer { ModelHub.offlineMode = previousOfflineMode }
                models = try await AsrModels.load(from: directory, version: version)
            }
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            backend = .parakeet(manager)
        } else {
            throw TranscriptionError.notReady
        }
        try Task.checkCancellation()
        loaded = (model, backend)
        progressHandler(1.0)
    }

    func cachedModels() -> Set<TranscriptionModel> {
        Set(TranscriptionModel.allCases.filter { model in
            FileManager.default.fileExists(atPath: cache.directory(for: model).path)
        })
    }

    func removeModel(_ model: TranscriptionModel) throws {
        guard model != loaded?.model else { throw TranscriptionError.modelInUse }
        let directory = cache.directory(for: model)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func transcribe(samples: [Float], clean: Bool) async throws -> String {
        guard let loaded else {
            throw TranscriptionError.notReady
        }
        switch loaded.backend {
        case .parakeet(let manager):
            let input = TranscriptionInput.paddedIfNeeded(samples)
            // Every recording is an independent utterance, so decode from a fresh state.
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            return try await manager.transcribe(input, decoderState: &decoderState).text
        case .cohere(let pipeline, let models):
            let result = try await pipeline.transcribeLong(
                audio: samples, models: models, language: nil, transcriptMode: clean ? .clean : .verbatim
            )
            return try CohereTranscriptValidator.validatedText(
                result.text,
                cappedWindows: result.cappedWindows
            )
        }
    }
}

enum CohereTranscriptValidator {
    static func validatedText(_ text: String, cappedWindows: Int) throws -> String {
        guard cappedWindows == 0 else {
            throw TranscriptionError.incompleteCohereTranscript
        }
        return text
    }
}

struct TranscriptionModelCache: Sendable {
    var cohereRoot = URL.applicationSupportDirectory.appending(path: "OpenWritr/Models", directoryHint: .isDirectory)
    // Keep using the existing Parakeet download rather than duplicating it.
    var parakeetDirectory = AsrModels.defaultCacheDirectory(for: .v3)
    var parakeetUltraDirectory = AsrModels.defaultCacheDirectory(for: .ultra)

    func directory(for model: TranscriptionModel) -> URL {
        switch model {
        case .parakeet: parakeetDirectory
        case .parakeetUltra: parakeetUltraDirectory
        case .cohereNano, .cohereFull: cohereRoot.appending(path: model.rawValue, directoryHint: .isDirectory)
        }
    }
}

enum TranscriptionError: Error, LocalizedError {
    case notReady
    case modelNotDownloaded
    case modelInUse
    case incompleteCohereTranscript

    var errorDescription: String? {
        switch self {
        case .notReady:
            return "Transcription model not loaded yet"
        case .modelNotDownloaded:
            return "Transcription model is not downloaded."
        case .modelInUse:
            return "Switch to a different transcription model before removing this one."
        case .incompleteCohereTranscript:
            return "Cohere could not transcribe the full recording. Try a shorter recording or switch to another model."
        }
    }
}
