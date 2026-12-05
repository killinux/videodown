import SwiftUI

struct HomeView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppRouter.self) private var router
    @State private var model = HomeViewModel()
    @AppStorage("saveToPhotos") private var saveToPhotos = true
    @FocusState private var urlFieldFocused: Bool
    @State private var showInstagramLogin = false
    @State private var instagramLoggedIn = InstagramSession.isLoggedIn

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    inputCard

                    if model.isExtracting {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Fetching video info…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    }

                    if let error = model.errorMessage {
                        errorCard(error)
                    }

                    ForEach(model.items) { item in
                        let job = downloads.job(withID: model.jobID(for: item))
                        MediaCardView(
                            item: item,
                            job: job,
                            selectedFormatID: Binding(
                                get: { model.selectedFormats[item.id] ?? item.formats.first?.id ?? "" },
                                set: { model.selectedFormats[item.id] = $0 }
                            ),
                            onDownload: { format in
                                let started = downloads.start(item: item, format: format, saveToPhotos: saveToPhotos)
                                model.setJobID(started.id, for: item)
                            },
                            onReset: {
                                if let job { downloads.dismiss(job) }
                                model.setJobID(nil, for: item)
                            }
                        )
                    }

                    if !backgroundJobs.isEmpty {
                        backgroundDownloads
                    }

                    supportedSites
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("VideoDown")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(isOn: $saveToPhotos) {
                            Label("Also save to Photos", systemImage: "photo.on.rectangle")
                        }
                        Divider()
                        if instagramLoggedIn {
                            Button(role: .destructive) {
                                Task {
                                    await InstagramSession.logOut()
                                    instagramLoggedIn = InstagramSession.isLoggedIn
                                }
                            } label: {
                                Label("Log out of Instagram", systemImage: "person.crop.circle.badge.xmark")
                            }
                        } else {
                            Button {
                                showInstagramLogin = true
                            } label: {
                                Label("Log in to Instagram…", systemImage: "person.crop.circle.badge.plus")
                            }
                        }
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showInstagramLogin) {
                InstagramLoginView { instagramLoggedIn = InstagramSession.isLoggedIn }
            }
            .onAppear(perform: consumePendingLink)
            .onChange(of: router.pendingLink) { _, _ in consumePendingLink() }
        }
    }

    /// Links handed over by the Share Extension or the URL scheme start extraction immediately.
    private func consumePendingLink() {
        guard let link = router.pendingLink else { return }
        router.pendingLink = nil
        model.urlText = link
        startExtraction()
    }

    /// Fetches the link in the field. Finished downloads from earlier links leave the screen
    /// (they stay in the Library); running ones continue and are listed below the results.
    private func startExtraction() {
        urlFieldFocused = false
        // Return on an empty field only hides the keyboard; it must not clear the current results.
        guard !model.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !model.isExtracting else { return }
        downloads.pruneFinishedJobs()
        Task { await model.extract() }
    }

    /// Downloads still running from earlier links, which no result card shows any more.
    private var backgroundJobs: [DownloadJob] {
        let shown = Set(model.jobIDs.values)
        return downloads.activeJobs.filter { !shown.contains($0.id) }
    }

    private var backgroundDownloads: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Downloading in background")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(backgroundJobs) { job in
                JobRow(job: job)
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Group {
                    if let platform = model.detectedPlatform {
                        Image(systemName: platform.symbolName).foregroundStyle(platform.tint)
                    } else {
                        Image(systemName: "link").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 22)

                TextField("Paste a video link", text: $model.urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($urlFieldFocused)
                    .onSubmit(startExtraction)
                    .accessibilityIdentifier("urlField")

                if !model.urlText.isEmpty {
                    Button {
                        model.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("clearButton")
                }
            }
            .padding(12)
            .background(Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

            HStack {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    model.urlText = text
                    startExtraction()
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)

                Spacer()

                Button(action: startExtraction) {
                    Label("Get Video", systemImage: "magnifyingglass")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(model.urlText.trimmingCharacters(in: .whitespaces).isEmpty || model.isExtracting)
                .accessibilityIdentifier("getVideoButton")
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.subheadline)
            }
            if message.contains("Instagram"), !instagramLoggedIn {
                Button {
                    showInstagramLogin = true
                } label: {
                    Label("Log in to Instagram", systemImage: "person.crop.circle.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var supportedSites: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Supported")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 8) {
                ForEach(SourcePlatform.allCases) { platform in
                    PlatformBadge(platform: platform)
                }
            }
            Text("Paste a link, or share one to VideoDown from the other app's share sheet. Downloads are saved to the Library tab, to the Files app (On My iPhone › VideoDown) and, if enabled, to Photos.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }
}
