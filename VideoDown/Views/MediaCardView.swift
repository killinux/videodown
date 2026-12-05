import SwiftUI

struct MediaCardView: View {
    let item: MediaItem
    /// The download this card started, if any. Supplied by the parent so every new extraction starts clean.
    let job: DownloadJob?
    @Binding var selectedFormatID: String
    let onDownload: (MediaFormat) -> Void
    /// Detaches the card from its download so the Download button shows again.
    let onReset: () -> Void
    @State private var showPlayer = false

    private var selectedFormat: MediaFormat? {
        item.formats.first { $0.id == selectedFormatID } ?? item.formats.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            thumbnail

            VStack(alignment: .leading, spacing: 6) {
                PlatformBadge(platform: item.platform)
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                if let author = item.author {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            qualityPicker

            if let job {
                jobStatus(job)
            } else {
                downloadButton
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: $showPlayer) {
            if let url = job?.fileURL {
                PlayerSheet(url: url, title: item.title)
            }
        }
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottomTrailing) {
            AsyncImage(url: item.thumbnailURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay(Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 200)
            .clipped()
            // A filled portrait cover is far taller than 200 pt. clipped() only hides the overflow;
            // without these two lines the hidden part still swallows taps on the input field above.
            .allowsHitTesting(false)
            .contentShape(Rectangle())

            if let duration = item.durationText {
                Text(duration)
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.7), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var qualityPicker: some View {
        if item.formats.count > 1 {
            Picker("Quality", selection: $selectedFormatID) {
                ForEach(item.formats) { format in
                    Text(label(for: format)).tag(format.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(job?.isActive == true)
        } else if let format = item.formats.first {
            Label(label(for: format), systemImage: "film")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func label(for format: MediaFormat) -> String {
        var parts = [format.label]
        if let size = format.sizeDescription { parts.append(size) }
        return parts.joined(separator: " · ")
    }

    private var downloadButton: some View {
        Button {
            if let format = selectedFormat { onDownload(format) }
        } label: {
            Label("Download", systemImage: "arrow.down.circle.fill")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(selectedFormat == nil)
        .accessibilityIdentifier("downloadButton")
    }

    @ViewBuilder
    private func jobStatus(_ job: DownloadJob) -> some View {
        switch job.phase {
        case .downloading, .merging, .saving:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: job.progress)
                HStack {
                    Text(job.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button("Cancel", role: .cancel) { job.cancel() }
                        .font(.subheadline)
                }
                Text("You can paste the next link now. This download keeps going in the background.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .completed:
            VStack(alignment: .leading, spacing: 10) {
                completionLabel(job)
                    .accessibilityIdentifier("downloadCompleted")
                HStack(spacing: 12) {
                    Button {
                        showPlayer = true
                    } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("playButton")

                    if let url = job.fileURL {
                        ShareLink(item: url) {
                            Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("shareButton")
                    }

                    Button(action: onReset) {
                        Label("Again", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("againButton")
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Label(message, systemImage: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                Button {
                    onReset()
                    if let format = selectedFormat { onDownload(format) }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    @ViewBuilder
    private func completionLabel(_ job: DownloadJob) -> some View {
        switch job.photosState {
        case .notRequested:
            Label("Saved to Library", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        case .saving:
            Label("Saved to Library · adding to Photos…", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        case .saved:
            Label("Saved to Library and Photos", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        case .failed(let message):
            Label("Saved to Library, but not to Photos: \(message)", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }
}
