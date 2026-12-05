import SwiftUI

@main
struct VideoDownApp: App {
    @State private var downloadManager = DownloadManager()
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(downloadManager)
                .environment(downloadManager.history)
                .environment(router)
        }
    }
}
