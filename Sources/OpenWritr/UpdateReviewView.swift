import SwiftUI

struct UpdateReviewView: View {
    let version: String
    let install: () -> Void
    let later: () -> Void
    @State private var notes: String?
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OpenWritr \(version) Is Ready to Install")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)

            Text("What’s New")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let notes {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(notes.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                            noteLine(line)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(idealHeight: 220, maxHeight: 300)
            } else if isLoading {
                ProgressView("Loading release notes…")
            } else {
                Text("Release notes couldn’t be loaded.")
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Link("Release on GitHub", destination: UpdateReleaseNotes.releasePage(for: version))
                Spacer()
                Button("Later", role: .cancel, action: later)
                    .keyboardShortcut(.cancelAction)
                Button("Install & Relaunch", action: install)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .task(id: version) {
            notes = await UpdateReleaseNotes.fetch(for: version)
            isLoading = false
        }
    }

    @ViewBuilder
    private func noteLine(_ line: String) -> some View {
        let withoutHashes = line.drop(while: { $0 == "#" })
        if withoutHashes.count < line.count, withoutHashes.first == " " {
            formattedText(String(withoutHashes.dropFirst()))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").accessibilityHidden(true)
                formattedText(String(line.dropFirst(2)))
            }
        } else if !line.isEmpty {
            formattedText(line)
        }
    }

    private func formattedText(_ line: String) -> Text {
        guard var formatted = try? AttributedString(
            markdown: line,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return Text(line) }
        // Only the fixed GitHub release link is actionable.
        formatted.link = nil
        return Text(formatted)
    }
}
