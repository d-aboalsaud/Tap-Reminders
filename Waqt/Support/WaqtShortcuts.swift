import AppIntents

/// Actions for the Action Button, Siri and the Shortcuts app.
struct SayReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "Say a Reminder"
    static var description = IntentDescription("Opens Waqt and starts listening.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.startCapture(.voice)
        return .result()
    }
}

struct TypeReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "Type a Reminder"
    static var description = IntentDescription("Opens Waqt ready to type.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.startCapture(.text)
        return .result()
    }
}

struct WaqtShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SayReminderIntent(),
            phrases: ["Say a reminder in \(.applicationName)", "New \(.applicationName) reminder"],
            shortTitle: "Say a Reminder",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: TypeReminderIntent(),
            phrases: ["Type a reminder in \(.applicationName)"],
            shortTitle: "Type a Reminder",
            systemImageName: "keyboard"
        )
    }
}
