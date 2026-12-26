import SwiftUI
import FourTrackCore

@main
struct FourTrackApp: App {
    @State private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    private let store = ProjectsViewModel.makeStore()

    init() {
        Exporter.purgeOldExports()
        ProjectsViewModel.purgeOldImports()
        CloudSync.shared.configure(store: store, enabled: AppSettings.shared.iCloudSync)
        // After sync is set up, so it hears about it.
        ProjectsViewModel.removeLeftoverRecordings(in: store)
    }

    var body: some Scene {
        WindowGroup {
            ProjectsListView(store: store, settings: settings)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: CloudSync.shared.appBecameActive()
            case .background: CloudSync.shared.appWillResignActive()
            default: break
            }
        }
    }
}
