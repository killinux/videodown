import SwiftUI

struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.selectedTab) {
            HomeView()
                .tabItem { Label("Download", systemImage: "arrow.down.circle.fill") }
                .tag(AppRouter.Tab.download)
            LibraryView()
                .tabItem { Label("Library", systemImage: "film.stack") }
                .badge(downloads.activeJobs.count)
                .tag(AppRouter.Tab.library)
        }
        .onOpenURL { url in
            router.handle(openURL: url)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { router.drainSharedQueue() }
        }
    }
}
