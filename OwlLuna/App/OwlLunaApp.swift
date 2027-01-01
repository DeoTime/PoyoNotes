import SwiftUI
import SwiftData
import CoreSpotlight

/// Only here to give a second screen its own scene, a Mac window its title bar, and every window the chosen appearance; every other scene is SwiftUI's.
final class OwlLunaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UpdateCenter.beginLaunch()
        LaunchOptions.forgetSavedSettings()
        AppearanceKeeper.shared.start()
        HoverKeeper.shared.start()
        BenchProbes.start()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive { configuration.delegateClass = ExternalDisplaySceneDelegate.self }
        #if targetEnvironment(macCatalyst)
        if connectingSceneSession.role == .windowApplication { configuration.delegateClass = MacWindowSceneDelegate.self }
        #endif
        return configuration
    }
}

@main
struct OwlLunaApp: App {
    @UIApplicationDelegateAdaptor(OwlLunaAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            OwlLunaRoot()
        }
    }
}

struct OwlLunaRoot: View {
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = BenchProbes.phase("rootBody")
        // Bare paper until the library is ready, which then shows at once.
        LibraryRootView()
            .opacity(app.phase == .ready ? 1 : 0)
            .background(Color.paper.ignoresSafeArea())
            .risesIntoTitlebar()
            .progressViewStyle(.thread)
            .appModels(app)
            .task {
                BenchProbes.phase("rootTask")
                app.takeControlAction()
                #if DEBUG
                if LaunchOptions.arguments.contains("-framePacing") { FramePacingWindow.install() }
                AnimationProbe.install()
                WindowButtons.shared.install()
                #endif
                BenchProbes.phase("startBegins")
                await app.start()
                if UIApplication.shared.applicationState != .background { app.inbox.start() }
                BenchProbes.shownSomething()
                UpdateCenter.shared.start()
                app.takeControlAction()
                await WidgetBridge.update(app)
                await HomeIcon().settle()
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let action = AppAction(spotlight: activity) { app.pendingAction = action }
            }
            .onReceive(NotificationCenter.default.publisher(for: .owlLunaControlAction).receive(on: DispatchQueue.main)) { _ in app.takeControlAction() }
            // With every window put away, not only this one.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in app.inbox.stop() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    app.sync.schedule(after: .seconds(1))
                    app.server.schedule(after: .seconds(1))
                    if app.phase == .ready { app.inbox.start() }
                    app.takeControlAction()
                    Task { await app.sync.catchUp(open: .shared) }
                    if app.phase == .ready { Task { await HomeIcon().settle() } }
                }
                if phase != .active {
                    app.flushOpenDocuments()
                    app.activity.flush()
                    app.sync.schedule(after: .seconds(1))
                    Task { await WidgetBridge.update(app) }
                }
            }
    }
}

extension View {
    /// The models every window's views read. Each sheet and cover is given them again: on a Mac, SwiftUI lays out
    /// what it presents before the environment it inherits arrives, and a view reading one of these would stop the app.
    @MainActor
    func appModels(_ app: AppModel = .shared) -> some View {
        environment(app).environment(app.library).environment(app.activity).environment(app.flashcards).modelContainer(app.container)
    }
}
