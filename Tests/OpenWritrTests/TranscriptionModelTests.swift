import Foundation
import Testing
@testable import OpenWritr

struct TranscriptionModelTests {
    @Test func acceptsCompleteCohereTranscripts() throws {
        #expect(try CohereTranscriptValidator.validatedText("Complete transcript", cappedWindows: 0)
            == "Complete transcript")
    }

    @Test func rejectsCappedCohereTranscripts() {
        #expect(throws: TranscriptionError.incompleteCohereTranscript) {
            try CohereTranscriptValidator.validatedText("Incomplete transcript", cappedWindows: 1)
        }
    }

    @Test(arguments: TranscriptionModel.allCases)
    func cacheOnlyLoadRejectsAnUndownloadedModel(model: TranscriptionModel) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cache = TranscriptionModelCache(
            cohereRoot: root.appending(path: "Cohere"),
            parakeetDirectory: root.appending(path: "FluidAudio/parakeet-tdt-0.6b-v3"),
            parakeetUltraDirectory: root.appending(path: "FluidAudio/parakeet-ultra-coreml")
        )
        let manager = TranscriptionManager(cache: cache)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: cache.directory(for: model), withIntermediateDirectories: true)

        await #expect(throws: TranscriptionError.modelNotDownloaded) {
            try await manager.loadModel(model, allowDownload: false) { _ in }
        }
    }

    @Test func removalOnlyDeletesTheChosenModelDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cache = TranscriptionModelCache(
            cohereRoot: root.appending(path: "Cohere"),
            parakeetDirectory: root.appending(path: "FluidAudio/parakeet-tdt-0.6b-v3"),
            parakeetUltraDirectory: root.appending(path: "FluidAudio/parakeet-ultra-coreml")
        )
        let manager = TranscriptionManager(cache: cache)
        defer { try? FileManager.default.removeItem(at: root) }
        for model in TranscriptionModel.allCases {
            try FileManager.default.createDirectory(at: cache.directory(for: model), withIntermediateDirectories: true)
        }

        try await manager.removeModel(.cohereNano)
        #expect(await manager.cachedModels() == [.parakeet, .parakeetUltra, .cohereFull])
        try await manager.removeModel(.parakeetUltra)
        #expect(await manager.cachedModels() == [.parakeet, .cohereFull])
        try await manager.removeModel(.parakeet)
        #expect(await manager.cachedModels() == [.cohereFull])
        #expect(FileManager.default.fileExists(atPath: cache.parakeetDirectory.deletingLastPathComponent().path))
    }
}
