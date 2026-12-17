import BackgroundTasks
import SwiftUI
import UserNotifications

@main
struct MyPapersApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onOpenURL { _ = GoogleAccount.handle(url: $0) }
                .task {
                    delegate.app = app
                    await app.account.restore()
                    await app.onForeground()
                }
                .onChange(of: phase) { _, p in
                    if p == .active { Task { await app.onForeground() } }
                    if p == .background { AppDelegate.scheduleSync() }
                }
        }
        .modelContainer(app.container)
    }
}

/** Notification taps and banners while the app is open; the Gmail sweep's background task. */
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor var app: AppModel? {
        didSet { if let t = tapped { tapped = nil; app?.handleNotification(t) } }
    }
    /** A notification tapped while the app was closed: opened once there's an app to open it in. */
    @MainActor private var tapped: [String: String]?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Before launch finishes, as iOS requires.
        GmailImporter.registerBackgroundTask()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppDelegate.syncTaskId, using: .main) { task in
            // Now and then while the app isn't open: pick up papers from other devices, send up what's left.
            AppDelegate.scheduleSync()
            let work = Task { @MainActor in await self.app?.syncNow() }
            task.expirationHandler = { work.cancel() }
            Task { @MainActor in
                await work.value
                task.setTaskCompleted(success: true)
            }
        }
        return true
    }

    static let syncTaskId = "com.bennybar.mypapers.sync"

    /** The next background sync, in an hour or more (iOS picks the moment). */
    static func scheduleSync() {
        let request = BGAppRefreshTaskRequest(identifier: syncTaskId)
        request.earliestBeginDate = Date().addingTimeInterval(60 * 60)
        do { try BGTaskScheduler.shared.submit(request) } catch {
            backgroundLog.error("sync refresh refused: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /** Not the async form: that one reports back off the main thread, and UIKit crashes on it. */
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let sendable = Dictionary(uniqueKeysWithValues: info.compactMap { k, v in (k as? String).flatMap { key in (v as? String).map { (key, $0) } } })
        // iOS calls this on the main thread.
        MainActor.assumeIsolated {
            if let app { app.handleNotification(sendable) } else { tapped = sendable }
        }
        done()
    }
}

/** The navigation stack over the library, with the share sheet and short messages on top. */
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Namespace private var namespace

    var body: some View {
        @Bindable var app = app
        @Bindable var lib = app.library
        TabView(selection: $app.tab) {
            Tab("Papers", systemImage: "doc.text", value: AppTab.papers) {
                NavigationStack(path: $app.path) { LibraryView().destinations() }
                .toolbarVisibility(Self.onPaper(app.path) ? .hidden : .visible, for: .tabBar)
            }
            Tab("Shopping", systemImage: "cart", value: AppTab.shopping) {
                NavigationStack(path: $app.shoppingPath) { ShoppingView().destinations() }
            }
            Tab("Gmail", systemImage: "envelope", value: AppTab.gmail) {
                NavigationStack { GmailView().destinations() }
            }
            .badge(app.gmail.newCount)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack(path: $app.settingsPath) { SettingsView().destinations() }
                .toolbarVisibility(Self.onPaper(app.settingsPath) ? .hidden : .visible, for: .tabBar)
            }
            // iOS 26's search tab: the field floats at the bottom, matches and "Ask AI" above it.
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $app.searchPath) {
                    LibraryView(searching: true).destinations()
                }
                .toolbarVisibility(Self.onPaper(app.searchPath) ? .hidden : .visible, for: .tabBar)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .searchable(text: $lib.query, prompt: "Papers, amounts, details…")
        .onAppear {
            app.namespace = namespace
            #if DEBUG
            // For screenshots: `-open paper|settings|gmail|trash` and `-style cards|compact|grid|timeline`.
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-debugJob") { app.jobs.debugJob() }
            if args.contains("-demo") { DemoData.load(into: app.store); DemoData.loadShopping(into: app.shopping) }
            if let i = args.firstIndex(of: "-style"), i + 1 < args.count, let s = ListStyle(rawValue: args[i + 1]) { app.library.style = s }
            if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
                switch args[i + 1] {
                case "paper": if let p = app.store.all().first { app.path = [.paper(p.id)] }
                case "settings": app.tab = .settings
                case "gmail": app.tab = .gmail
                case "shopping": app.tab = .shopping
                case "shoppingList": app.tab = .shopping; if let l = app.shopping.all().first(where: { $0.state == .ready }) { app.shoppingPath = [.shopping(l.id)] }
                case "shoppingAsk": app.tab = .shopping; if let l = app.shopping.all().first(where: { $0.state == .asking }) { app.shoppingPath = [.shopping(l.id)] }
                case "shoppingNotify":
                    // In a few seconds, as when a list was read in the background.
                    let content = UNMutableNotificationContent()
                    content.title = "Your shopping list needs you"
                    content.userInfo = ["listId": app.shopping.all().first { $0.state == .asking }?.id ?? ""]
                    let request = UNNotificationRequest(identifier: "demo", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 6, repeats: false))
                    Task {
                        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                        try? await UNUserNotificationCenter.current().add(request)
                    }
                case "trash": app.tab = .settings; app.settingsPath = [.trash]
                case "search": app.tab = .search
                default: break
                }
            }
            #endif
        }
        .sheet(isPresented: Binding(get: { app.sharing != nil }, set: { if !$0 { app.sharing = nil } })) {
            ShareSheet(items: app.sharing ?? []).presentationDetents([.medium, .large])
        }
        .overlay(alignment: .bottom) {
            if let text = app.toastText {
                Text(text)
                    .font(.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 80)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring, value: app.toastText)
    }

    /** A paper is open: its own glass action bar takes the tab bar's place (hiding it from the page itself doesn't take). */
    private static func onPaper(_ path: [Route]) -> Bool {
        if case .paper? = path.last { true } else { false }
    }
}

extension View {
    /** Where any tab's stack can go. */
    func destinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .paper(let id): PaperView(id: id)
            case .settings: SettingsView()
            case .gmail: GmailView()
            case .trash: TrashView()
            case .shopping(let id): ShoppingListView(id: id)
            }
        }
    }
}

/** The system share sheet for files. */
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
