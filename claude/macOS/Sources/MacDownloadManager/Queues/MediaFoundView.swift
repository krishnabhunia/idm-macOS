import DownloadCore
import SwiftUI

struct MediaFoundView: View {
    @Environment(AppModel.self) private var model
    /// The quality picked for each entry. The first one, the best, is used until the user picks.
    @State private var picked: [UUID: String] = [:]

    var body: some View {
        let found = model.manager.foundMedia
        VStack(alignment: .leading, spacing: 13) {
            Hint("Video and audio found on pages open in your connected browsers.")
            table(found)
                .frame(minHeight: 246)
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
        .frame(minWidth: 760, idealWidth: 760, minHeight: 435, idealHeight: 435)
    }

    private func table(_ found: [FoundMedia]) -> some View {
        Table(found) {
            TableColumn("Title") { media in
                Label {
                    Text(media.title).lineLimit(2)
                } icon: {
                    Image(systemName: media.isAudio ? "music.note" : "play.rectangle").foregroundStyle(Theme.accent)
                }
                .help(media.page?.absoluteString ?? media.title)
            }
            .width(min: 180, ideal: 245)
            TableColumn("Type") { media in Text(media.isAudio ? "Audio" : "Video") }
                .width(min: 50, ideal: 70)
            TableColumn("Quality") { media in
                if media.problem == nil, let best = media.variants.first {
                    Picker("Quality for \(media.title)", selection: $picked[media.id][or: best.id]) {
                        ForEach(media.variants) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                }
            }
            .width(min: 120, ideal: 145)
            TableColumn("Size") { media in
                if let variant = choice(for: media) { Text(Format.size(variant.size, isEstimate: variant.sizeIsEstimate)) }
            }
            .width(min: 80, ideal: 115)
            TableColumn("Download") { media in
                if let variant = choice(for: media) {
                    Button("Download") {
                        Task { await model.manager.proposeMedia(media.id, variantID: variant.id) }
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accentFill)
                    .accessibilityLabel("Download \(media.title)")
                } else {
                    Text(reason(media.problem)).lineLimit(2)
                }
            }
            .width(min: 100, ideal: 145)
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
