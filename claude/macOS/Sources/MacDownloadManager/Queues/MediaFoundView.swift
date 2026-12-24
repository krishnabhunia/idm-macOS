import DownloadCore
import SwiftUI

struct MediaFoundView: View {
    @Environment(AppModel.self) private var model
    /// The choice is part of the row, so that size and button follow it.
    private struct Row: Identifiable {
        let media: FoundMedia
        let choice: MediaVariant?
        var id: UUID { media.id }
    }
    /// The quality picked for each entry. The first one, the best, is used until the user picks.
    @State private var picked: [UUID: String] = [:]

    var body: some View {
        let found = model.manager.foundMedia
        VStack(alignment: .leading, spacing: 13) {
            Hint("Video and audio found on pages open in your connected browsers.")
            table(found)
                .frame(minHeight: 210)
                .overlay { if found.isEmpty { Hint("Nothing found yet.").allowsHitTesting(false) } }
            if FFmpegJoiner.installedURL() == nil, found.contains(where: { choice(for: $0)?.container == "ts" }) {
                Hint("This Mac has no FFmpeg, so some of these videos are saved as .ts instead of .mp4. "
                    + "If you use Homebrew, “brew install ffmpeg” adds it.")
            }
            Hint("Works with ordinary video files and unprotected streams. Some sites, including YouTube, are not supported.")
            PromptFooter {
                Button("Clear list") { model.manager.clearFoundMedia() }.disabled(found.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 760, idealWidth: 760, minHeight: 403, idealHeight: 403)
    }

    private func table(_ found: [FoundMedia]) -> some View {
        Table(found.map { Row(media: $0, choice: choice(for: $0)) }) {
            TableColumn("Title") { row in
                let media = row.media
                Label {
                    Text(media.title).lineLimit(2)
                } icon: {
                    Image(systemName: media.isAudio ? "music.note" : "play.rectangle").foregroundStyle(Theme.accent).frame(width: 18)
                }
                .help(media.page?.absoluteString ?? media.title)
            }
            .width(min: 220, ideal: 237)
            TableColumn("Type") { row in Text(row.media.isAudio ? "Audio" : "Video") }
                .width(50)
            TableColumn("Quality") { row in
                let media = row.media
                if let choice = row.choice {
                    Picker("Quality for \(media.title)", selection: Binding { choice.id } set: { picked[media.id] = $0 }) {
                        ForEach(media.variants) { Text($0.label).tag($0.id) }
                    }
                    .wideMenu()
                }
            }
            .width(132)
            TableColumn("Size") { row in
                if let variant = row.choice { Text(Format.size(variant.size, isEstimate: variant.sizeIsEstimate)) }
            }
            .width(92)
            TableColumn("Download") { row in
                let media = row.media
                if let variant = row.choice {
                    Button("Download") {
                        Task { await model.manager.proposeMedia(media.id, variantID: variant.id) }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accentFill)
                    .accessibilityLabel("Download \(media.title)")
                } else {
                    Text(reason(media.problem)).lineLimit(2)
                }
            }
            .width(130)
        }
        .tableStyle(.bordered)
    }

    /// The quality to download. Nil for media that cannot be downloaded.
    private func choice(for media: FoundMedia) -> MediaVariant? {
        guard media.problem == nil else { return nil }
        return media.variants.first { $0.id == picked[media.id] } ?? media.variants.first
    }

    private func reason(_ problem: MediaProblem?) -> String {
        switch problem {
        case .protected: "Protected"
        case .live: "Live, no end"
        case .unsupported, nil: "Format not supported"
        }
    }
}
