// The experimental root is one Blood scene. SwiftUI owns lifecycle and
// presents platform content (WebKit/UIKit readers, files, sign-in); it does
// not choose app screens or tabs.
import SwiftData
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(LibraryManager.self) private var libraryManager
    @Environment(SourceManager.self) private var sourceManager
    @Environment(SyncManager.self) private var syncManager
    @Environment(TrackingManager.self) private var trackingManager

    var body: some View {
        BloodRootHost(context: modelContext, sources: sourceManager, library: libraryManager,
                      sync: syncManager, tracking: trackingManager)
            .id(ObjectIdentifier(modelContext))
    }
}

private struct BloodRootHost: View {
    @State private var host: BloodAppHost
    @Environment(\.scenePhase) private var phase
    @AppStorage("general.autoUpdateOnLaunch") private var autoUpdate = false
    @AppStorage(ChromeAppearance.noLiquidGlassKey) private var noLiquidGlass = ChromeAppearance.defaultNoLiquidGlass
    @AppStorage(AppearanceTint.enabledKey) private var tintDetails = false
    @AppStorage(AppearanceTint.strengthKey) private var tintStrength = AppearanceTint.defaultStrength

    init(context: ModelContext, sources: SourceManager, library: LibraryManager, sync: SyncManager, tracking: TrackingManager) {
        _host = State(initialValue: BloodAppHost(context: context, sources: sources, library: library, sync: sync, tracking: tracking))
    }

    var body: some View {
        @Bindable var router = host.readerRouter
        ZStack {
            if host.failed {
                // A renderer failure is an explicit platform error, not a
                // second SwiftUI implementation of the product.
                ContentUnavailableView("Unable to initialize Blood",
                    systemImage: "exclamationmark.triangle", description: Text("Restart the experimental app. Your saved library is unchanged."))
            } else {
                BloodAppSurface(route: host.initialRoute, data: host.payloads,
                                artwork: host.artwork, onCommand: host.handle, onFailure: { host.failed = true })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.canvas.ignoresSafeArea())
        .fullScreenCover(item: $router.request, onDismiss: {
            host.readerDidClose()
        }) { request in
            ChapterReader(sourceKey: request.sourceKey, entryURL: request.entryURL, kind: request.kind,
                          chapterURL: request.chapterURL, chapterName: request.chapterName,
                          highlightParagraph: request.paragraphIndex, directory: request.directory,
                          chapterPosition: request.chapterPosition)
                .environment(host.readerRouter)
        }
        .environment(host)
        .environment(host.readerRouter)
        .environment(\.isReaderPresented, host.readerRouter.request != nil)
        .modifier(AppRootButtonStyle())
        .environment(\.noLiquidGlass, noLiquidGlass)
        .environment(\.coverTintStrength, tintDetails ? tintStrength : 0)
        .onOpenURL { url in host.openLink(url) }
        .onChange(of: phase) { _, phase in
            if phase == .background {
                host.libraryManager.flushProgress(context: host.modelContext)
                LibraryMaintenance.schedule()
                LibraryMaintenance.scheduleDownloads()
            } else if phase == .active {
                ChapterDownloadManager.shared.resume()
                host.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in host.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in host.refresh() }
        .task {
            ChapterDownloadManager.shared.configure(context: host.modelContext, sources: host.sourceManager)
            LibraryMaintenance.schedule()
            await CloudflareSolveGate.shared.install(WebKitCloudflareSolver())
            await host.syncManager.loadSession()
            host.refresh()
            if autoUpdate {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled {
                    await host.libraryManager.updateLibrary(context: host.modelContext, sourceManager: host.sourceManager, automatic: true)
                }
            }
        }
        .task {
            // A progress display is a data service event. No UI redraw is
            // forced when identical domain snapshots arrive.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(700)) } catch { break }
                if UIApplication.shared.applicationState == .active { host.refreshActivity() }
            }
        }
    }
}
