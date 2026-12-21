import Foundation
import Testing
@testable import OpenWritr

struct UpdateReleaseNotesTests {
    @Test func linksTargetTheVersionBeingInstalled() {
        let version = "1.7.5"
        #expect(
            UpdateReleaseNotes.request(for: version).url?.absoluteString
                == "https://api.github.com/repos/trsdn/OpenWritr/releases/tags/v1.7.5"
        )
        #expect(
            UpdateReleaseNotes.releasePage(for: version).absoluteString
                == "https://github.com/trsdn/OpenWritr/releases/tag/v1.7.5"
        )
    }

    @Test func readsTheMatchingReleaseBody() {
        let payload = Data(#"{"tag_name":"v1.7.5","body":"  \r\n### Fixed\n- A change.\r\n "}"#.utf8)
        #expect(UpdateReleaseNotes.body(from: payload, for: "1.7.5") == "### Fixed\n- A change.")
        #expect(UpdateReleaseNotes.body(from: payload, for: "1.7.4") == nil)
    }

    @Test(arguments: [
        #"{"tag_name":"v1.7.5","body":" \n "}"#,
        #"{"tag_name":"v1.7.5","body":null}"#,
        #"{"message":"Not Found"}"#,
    ])
    func unavailableNotesReturnNoText(response: String) {
        #expect(UpdateReleaseNotes.body(from: Data(response.utf8), for: "1.7.5") == nil)
    }
}
