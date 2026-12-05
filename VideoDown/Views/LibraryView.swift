import SwiftUI

struct LibraryView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(HistoryStore.self) private var history
    @State private var playing: DownloadRecord?

    var body: some View {
        NavigationStack {
            Group {
                if history.records.isEmpty && downloads.activeJobs.isEmpty {
                    ContentUnavailableView(
                        "No downloads yet",
                        systemImage: "film.stack",
                        description: Text("Videos you download appear here and in the Files app under VideoDown.")
                    )
                } else {
                    list
                }
            }
            .navigationTitle("Library")
            .sheet(item: $playing) { record in
                PlayerSheet(url: history.fileURL(for: record), title: record.title)
            }
        }
    }

    private var list: some View {
        List {
            if !downloads.activeJobs.isEmpty {
                Section("In progress") {
                    ForEach(downloads.activeJobs) { job in
                        JobRow(job: job)
                    }
                }
            }
            if !history.records.isEmpty {
                Section("Downloaded") {
                    ForEach(history.records) { record in
                        RecordRow(record: record, thumbnailURL: history.thumbnailURL(for: record))
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryRecord")
                            .onTapGesture { playing = record }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    history.delete(record)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                ShareLink(item: history.fileURL(for: record)) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

struct JobRow: View {
    let job: DownloadJob

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.item.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            ProgressView(value: job.progress)
            HStack {
                Text(job.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { job.cancel() }
                    .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct RecordRow: View {
    let record: DownloadRecord
    let thumbnailURL: URL?

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: thumbnailURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay(Image(systemName: record.platform.symbolName).foregroundStyle(.secondary))
                }
            }
            .frame(width: 88, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .allowsHitTesting(false) // the clipped overflow of a portrait cover must not take taps

            VStack(alignment: .leading, spacing: 4) {
                Text(record.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Image(systemName: record.platform.symbolName)
                        .foregroundStyle(record.platform.tint)
                    Text(record.qualityLabel)
                    Text("·")
                    Text(record.fileSizeText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Text(record.date, style: .date)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Image(systemName: "play.circle")
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
