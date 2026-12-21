import Testing
@testable import OpenWritr

struct UpdateManagerTests {
    @Test @MainActor func manualCheckJoinsAnInFlightAutomaticCheck() async {
        var checkStarted = false
        let manager = UpdateManager(checkForUpdate: {
            checkStarted = true
            try await Task.sleep(for: .milliseconds(100))
            return nil
        })

        let automaticCheck = Task {
            await manager.checkForUpdates(userInitiated: false)
        }
        while !checkStarted {
            await Task.yield()
        }

        await manager.checkForUpdates(userInitiated: true)
        #expect(manager.state == .checking)

        await automaticCheck.value
        #expect(manager.state == .upToDate)
    }
}
