import SwiftUI
import SwiftData
import UserNotifications

@main
struct WaqtApp: App {
    let container: ModelContainer
    @StateObject private var geofence = GeofenceManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundedAt: Date?

    /// Away longer than this → snap back to Capture, ready to type.
    private static let captureResetAfter: TimeInterval = 120

    init() {
        do {
            container = try ModelContainer(for: Reminder.self, SavedPlace.self)
        } catch {
            fatalError("Failed to create model container: \(error)")
        }
        #if DEBUG
        // UI tests pass -uiTestReset once per run to start from an empty app.
        if CommandLine.arguments.contains("-uiTestReset") {
            let context = container.mainContext
            try? context.delete(model: Reminder.self)
            try? context.delete(model: SavedPlace.self)
            try? context.save()
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            GeofenceManager.shared.stopMonitoringAll()
        }
        #endif
        GeofenceManager.shared.modelContainer = container
        NotificationDelegate.shared.modelContainer = container
        NotificationDelegate.shared.register()
        NotificationScheduler.requestAuthorization()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Color.tapBlue)
                .environmentObject(geofence)
                .environmentObject(AppRouter.shared)
                .onAppear {
                    geofence.requestPermissions()
                    reconcile()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        reconcile()
                        // Fast-capture reset: away long enough means the user is
                        // back to add something — land them typing. Quick app
                        // switches and notification taps keep their context.
                        // Delayed re-check: a notification tap's routing can land
                        // AFTER the scene becomes active — it must win.
                        if let away = backgroundedAt,
                           Date.now.timeIntervalSince(away) > Self.captureResetAfter {
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(700))
                                let router = AppRouter.shared
                                guard router.pendingReminderID == nil else { return }
                                if let tapped = router.lastNotificationInteraction,
                                   Date.now.timeIntervalSince(tapped) < 5 { return }
                                router.selectedTab = 0
                                router.captureFocusRequest = UUID()
                            }
                        }
                        backgroundedAt = nil
                    case .background:
                        backgroundedAt = .now
                    default:
                        break
                    }
                }
        }
        .modelContainer(container)
    }

    @MainActor
    private func reconcile() {
        let context = container.mainContext
        RaceCoordinator.reconcileFiredTimeLegs(context: context)
        let all = (try? context.fetch(FetchDescriptor<Reminder>())) ?? []
        GeofenceManager.shared.syncMonitoredRegions(reminders: all)
        NotificationScheduler.rescheduleIntervals(in: context)
        NotificationScheduler.updateBadgeNow(context: context)
    }
}

struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @ObservedObject private var welcome = WelcomeState.shared
    @AppStorage("appearanceMode") private var appearanceModeRaw = AppearanceMode.system.rawValue

    var body: some View {
        TabView(selection: $router.selectedTab) {
            CaptureView()
                .tabItem { Label("Remind me", systemImage: "plus.circle.fill") }
                .tag(0)
            ReminderListView()
                .tabItem { Label("Reminders", systemImage: "list.bullet") }
                .tag(1)
            CalendarView()
                .tabItem { Label("Calendar", systemImage: "calendar") }
                .tag(2)
            SavedPlacesView()
                .tabItem { Label("Places", systemImage: "mappin.and.ellipse") }
                .tag(3)
        }
        .overlay {
            if welcome.isShowing {
                WelcomeView(welcome: welcome).transition(.opacity)
            }
        }
        // Opened by a notification or the Action Button: go straight there.
        .onReceive(router.$selectedTab) { if $0 != 0 { welcome.isShowing = false } }
        .onReceive(router.$captureStart) { if $0 != nil { welcome.isShowing = false } }
        .fontDesign(.rounded)
        .preferredColorScheme(
            (AppearanceMode(rawValue: appearanceModeRaw) ?? .system).colorScheme
        )
    }
}
