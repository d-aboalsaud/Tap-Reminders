import SwiftUI
import SwiftData
import MapKit

/// A place named in a new reminder that isn't saved, with the words typed or said.
struct UnsavedPlace {
    let place: ParsedCapture.MissingPlace
    let words: String
}

/// Detail/edit screen — the ONLY place a second condition can be added
/// (capture handles one condition; time+location combos are edit-only).
struct ReminderDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var geofence: GeofenceManager
    @Query private var savedPlaces: [SavedPlace]

    @Bindable var reminder: Reminder
    /// Turn the alarm on when the page opens (asked for on the Capture screen).
    var startWithAlarm = false
    /// "when I get home" was said, but Home isn't saved: offer to add it.
    var unsavedPlace: UnsavedPlace? = nil

    @State private var showAddPlace = false
    @State private var noLocation = false
    @State private var isLocating = false

    @State private var didStart = false
    @State private var showLocationEditor = false
    @State private var showAlarmDenied = false
    @State private var waitingForAlarmAccess = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            if reminder.isResolved {
                Section {
                    Button(action: remindAgain) {
                        Label("Remind again", systemImage: "arrow.counterclockwise")
                    }
                } footer: {
                    Text("This one is done. Use it again with the same words and place, and pick a new time.")
                }
            }

            Section("Reminder") {
                TextField("What to remember", text: $reminder.content, axis: .vertical)
                Toggle(isOn: $reminder.isUrgent) {
                    Label("Urgent", systemImage: "flame.fill").foregroundStyle(.orange)
                }
            }

            if let unsavedPlace, !reminder.hasLocationCondition {
                Section {
                    Button {
                        addCurrentSpot()
                    } label: {
                        Label(isLocating ? "Finding you…" : "I'm there now", systemImage: "location.fill")
                    }
                    .disabled(isLocating)
                    Button {
                        showAddPlace = true
                    } label: {
                        Label("Find it on the map", systemImage: "map")
                    }
                } header: {
                    Text("Where is \(unsavedPlace.place.name)?")
                } footer: {
                    Text(noLocation
                        ? "Can't find where you are yet. Try again, or use the map."
                        : "Add it once and Waqt will know it next time.")
                }
            }

            if reminder.isInterval {
                intervalSection
            } else {
                timeSection
                // A repeating reminder is time-driven; location conditions don't
                // mix with recurrence.
                if !reminder.isRepeating {
                    locationSection
                }
                Section("Alarm") { alarmRow }
            }

            if reminder.isRace {
                Section {
                    Label(
                        "Both conditions are set. Whichever happens first sends a soft ping; the second one delivers the full reminder.",
                        systemImage: "flag.checkered"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                if !reminder.isCompleted {
                    Button("Mark as done") {
                        reminder.isCompleted = true
                        persist()
                        NotificationScheduler.updateBadgeNow(context: context)
                    }
                }
                Button("Delete reminder", role: .destructive) {
                    RaceCoordinator.deactivate(reminder, geofence: geofence)
                    context.delete(reminder)
                    try? context.save()
                    dismiss()
                }
            }
        }
        .navigationTitle("Edit")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            // Deleted from here or by Cancel: scheduling it again would still remind.
            guard !reminder.isDeleted, reminder.modelContext != nil else { return }
            if reminder.isResolved {
                // Only looked at: scheduling again would cancel a snooze still to come.
                NotificationScheduler.cancelNags(reminderID: reminder.id)
                try? context.save()
            } else {
                persist()
            }
        }
        .onAppear(perform: startAlarm)
        .onChange(of: reminder.canUseAlarm) { _, _ in startAlarm() }
        .alert("Allow alarms for Waqt", isPresented: $showAlarmDenied) {
            Button("Open Settings") {
                // iOS asks only once; after a no, the switch is on Waqt's Settings page.
                waitingForAlarmAccess = true
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Turn on Alarms on the next screen, then come back to Waqt. If the alarm is still off, tap the switch once more.")
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, waitingForAlarmAccess else { return }
            waitingForAlarmAccess = false
            if AlarmScheduler.isAllowed {
                reminder.usesAlarm = true
                persist()
            }
        }
        .fullScreenCover(isPresented: $showAddPlace) {
            PlacePickerScreen(
                nameRequired: true, suggestedName: unsavedPlace?.place.name ?? "", onSave: addUnsavedPlace
            )
        }
        .sheet(isPresented: $showLocationEditor) {
            LocationConditionEditor(reminder: reminder) {
                // A new place on a done reminder means it's wanted again.
                if reminder.isCompleted { reminder.reuse() }
                persist()
            }
        }
    }

    // MARK: - Interval

    private static let intervalChoices: [(String, Int)] = [
        ("Every 30 min", 30), ("Every hour", 60), ("Every 2 hours", 120),
        ("Every 3 hours", 180), ("Every 4 hours", 240),
    ]

    private var intervalSection: some View {
        Section("Repeats through the day") {
            Picker("How often", selection: intervalBinding) {
                ForEach(Self.intervalChoices, id: \.1) { label, minutes in
                    Text(label).tag(minutes)
                }
            }
            Picker("Start", selection: activeStartBinding) {
                ForEach(0..<24) { hour in
                    Text(Reminder.hourLabel(hour)).tag(hour)
                }
            }
            Picker("End", selection: activeEndBinding) {
                ForEach(0..<24) { hour in
                    Text(Reminder.hourLabel(hour)).tag(hour)
                }
            }
            Text("Fires from \(Reminder.hourLabel(reminder.activeStartHour)) to \(Reminder.hourLabel(reminder.activeEndHour)), so it won't wake you at night.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let effective = NotificationScheduler.effectiveIntervalMinutes(for: reminder),
               effective != reminder.intervalMinutes {
                Label(
                    "iPhone limits how many notifications an app can schedule, so to cover the whole day Waqt spaces this one to every \(Self.durationLabel(effective)).",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
    }

    private static func durationLabel(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        let h = hours == 1 ? "hour" : "\(hours) hours"
        return rest == 0 ? h : "\(hours)h \(rest)m"
    }

    private var intervalBinding: Binding<Int> {
        Binding(
            get: { reminder.intervalMinutes ?? 120 },
            set: { reminder.intervalMinutes = $0; persist() }
        )
    }

    private var activeStartBinding: Binding<Int> {
        Binding(
            get: { reminder.activeStartHour },
            set: {
                reminder.activeStartHour = $0
                if reminder.activeEndHour <= $0 { reminder.activeEndHour = min($0 + 1, 23) }
                persist()
            }
        )
    }

    private var activeEndBinding: Binding<Int> {
        Binding(
            get: { reminder.activeEndHour },
            set: {
                reminder.activeEndHour = max($0, reminder.activeStartHour + 1)
                persist()
            }
        )
    }

    // MARK: - Time

    private var timeSection: some View {
        Section("Time") {
            if let passed = passedTime {
                // The date picker can't show a time that has passed.
                LabeledContent("Was set for", value: passed.formatted(date: .abbreviated, time: .shortened))
                newTimeButtons
            } else if reminder.hasTimeCondition {
                DatePicker(
                    "Remind me at",
                    selection: fireDateBinding,
                    in: Date.now...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                if !reminder.hasLocationCondition {
                    Picker("Repeat", selection: repeatBinding) {
                        ForEach(RepeatRule.allCases) { rule in
                            Text(rule.label).tag(rule)
                        }
                    }
                }
                Button("Remove time", role: .destructive) {
                    reminder.fireDate = nil
                    reminder.timeFired = false
                    reminder.repeatRule = .none
                    persist()
                }
            } else {
                newTimeButtons
            }
        }
    }

    /// The old time of a done, one-time reminder.
    private var passedTime: Date? {
        guard reminder.isResolved, !reminder.isRepeating,
              let date = reminder.fireDate, date <= .now else { return nil }
        return date
    }

    @ViewBuilder
    private var newTimeButtons: some View {
        HStack(spacing: 8) {
            quickTimeButton("In 1 hour", date: .now.addingTimeInterval(3600))
            quickTimeButton("Tonight", date: tonight)
            quickTimeButton("Tomorrow 9 AM", date: tomorrowMorning)
        }
        Button {
            setFireDate(.now.addingTimeInterval(3600))
        } label: {
            Label("Pick date & time", systemImage: "calendar.badge.clock")
        }
    }

    /// Always shown, with the reason when it can't be used: a missing switch
    /// looks like a missing feature.
    private var alarmRow: some View {
        let problem = alarmProblem
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: alarmBinding) {
                Label("Ring as an alarm", systemImage: "alarm")
            }
            .disabled(problem != nil)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(Color.secondary)
            }
        }
    }

    /// Alarm was asked for on the Capture screen. Without a time or place there
    /// is nothing to ring yet, so it waits here until one is picked.
    private func startAlarm() {
        guard startWithAlarm, !didStart, AlarmScheduler.isSupported, reminder.canUseAlarm else { return }
        didStart = true
        alarmBinding.wrappedValue = true
    }

    private var alarmProblem: String? {
        if !AlarmScheduler.isSupported {
            if #available(iOS 26.0, *) { return "Alarms aren't included in this build of Waqt." }
            return "Alarms need iOS 26 or later."
        }
        if !reminder.hasTimeCondition && !reminder.hasLocationCondition {
            return startWithAlarm && !didStart
                ? "Pick a time or a place, and the alarm turns on."
                : "Pick a time or a place first."
        }
        if reminder.repeatRule == .monthly { return "Alarms can't repeat every month." }
        return nil
    }

    /// Non-optional bridge so the inline DatePicker can edit the optional date.
    private var fireDateBinding: Binding<Date> {
        Binding(
            get: { reminder.fireDate ?? .now.addingTimeInterval(3600) },
            set: { setFireDate($0) }
        )
    }

    private var alarmBinding: Binding<Bool> {
        Binding(
            get: { reminder.usesAlarm && reminder.canUseAlarm },
            set: { wanted in
                reminder.usesAlarm = wanted
                guard wanted else { return persist() }
                Task { @MainActor in
                    let allowed = await AlarmScheduler.requestAccess()
                    guard !reminder.isDeleted, reminder.modelContext != nil else { return }
                    if allowed {
                        persist()
                    } else {
                        reminder.usesAlarm = false
                        showAlarmDenied = true
                    }
                }
            }
        )
    }

    private var repeatBinding: Binding<RepeatRule> {
        Binding(
            get: { reminder.repeatRule },
            set: {
                reminder.repeatRule = $0
                reminder.timeFired = false
                persist()
            }
        )
    }

    private func quickTimeButton(_ label: String, date: Date) -> some View {
        Button(label) { setFireDate(date) }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
    }

    private func setFireDate(_ date: Date) {
        // A new time on a done reminder means it's wanted again.
        if reminder.isCompleted && date > .now { reminder.reuse() }
        reminder.fireDate = date
        reminder.timeFired = false
        persist()
    }

    private var tonight: Date {
        let today8pm = Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: .now) ?? .now
        return today8pm > .now ? today8pm : today8pm.addingTimeInterval(86400)
    }

    private var tomorrowMorning: Date {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    // MARK: - Location

    private var locationSection: some View {
        Section("Location") {
            if reminder.hasLocationCondition {
                if let coordinate = reminder.locationCoordinate {
                    Map(initialPosition: .region(MKCoordinateRegion(
                        center: coordinate,
                        latitudinalMeters: reminder.locationRadius * 6,
                        longitudinalMeters: reminder.locationRadius * 6
                    ))) {
                        Marker(reminder.locationName ?? "Pinned spot", coordinate: coordinate)
                            .tint(Color.tapBlue)
                        MapCircle(center: coordinate, radius: reminder.locationRadius)
                            .foregroundStyle(Color.tapBlue.opacity(0.14))
                            .stroke(Color.tapBlue, lineWidth: 1.5)
                    }
                    .frame(height: 150)
                    .allowsHitTesting(false)
                    .listRowInsets(EdgeInsets())
                    .id("\(coordinate.latitude)-\(coordinate.longitude)-\(reminder.locationRadius)")
                }
                HStack {
                    Label {
                        Text("\(reminder.triggerType == .leave ? "Leave" : "Arrive") · \(reminder.locationName ?? "Pinned spot")")
                    } icon: {
                        if let emoji = reminder.locationEmoji {
                            PlaceIcon(icon: emoji)
                        } else {
                            Image(systemName: "mappin.circle")
                        }
                    }
                    Spacer()
                    Button("Change") { showLocationEditor = true }
                        .font(.callout)
                }
                if !reminder.hasTimeCondition {
                    Picker("Remind me", selection: delayBinding) {
                        ForEach(delayChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Right away" : "\(Reminder.delayLabel(minutes)) later").tag(minutes)
                        }
                    }
                }
                Button("Remove location", role: .destructive) {
                    clearLocation()
                    persist()
                }
            } else {
                Button {
                    showLocationEditor = true
                } label: {
                    Label("Add location", systemImage: "plus.circle")
                }
            }
        }
    }

    private var delayChoices: [Int] {
        // Include a value typed on the Capture screen ("7 minutes after…").
        Set([0, 5, 10, 15, 30, 60, reminder.locationDelayMinutes ?? 0]).sorted()
    }

    private var delayBinding: Binding<Int> {
        Binding(
            get: { reminder.locationDelayMinutes ?? 0 },
            set: {
                reminder.locationDelayMinutes = $0 == 0 ? nil : $0
                persist()
            }
        )
    }

    /// One tap: the place is where the phone is.
    private func addCurrentSpot() {
        guard let unsavedPlace, !isLocating else { return }
        geofence.requestPermissions()
        isLocating = true
        noLocation = false
        Task { @MainActor in
            let here = await PlaceSearch.currentLocation()
            isLocating = false
            // Cancel, or picking on the map, may have come first.
            guard !reminder.isDeleted, reminder.modelContext != nil, !reminder.hasLocationCondition else { return }
            guard let here else {
                noLocation = true
                return
            }
            addUnsavedPlace(PickedSpot(name: unsavedPlace.place.name, coordinate: here.coordinate, radius: 150))
        }
    }

    /// Saves the new place and gives it to this reminder, as if it had been
    /// saved before the reminder was typed.
    private func addUnsavedPlace(_ spot: PickedSpot) {
        guard let unsavedPlace else { return }
        let place = SavedPlace(
            name: spot.name,
            latitude: spot.coordinate.latitude,
            longitude: spot.coordinate.longitude,
            radius: spot.radius,
            emoji: spot.emoji
        )
        // Read before inserting: the new place then shows up in `savedPlaces`.
        let known = savedPlaces
        context.insert(place)
        let before = CaptureParser.parse(unsavedPlace.words, savedPlaces: known)
        let after = CaptureParser.parse(unsavedPlace.words, savedPlaces: known + [place])
        reminder.savedPlace = place
        reminder.triggerType = unsavedPlace.place.trigger
        reminder.resetLocationFired()
        if after.savedPlace?.id == place.id {
            reminder.locationDelayMinutes = after.locationDelayMinutes
            // Drop "when I get home" from the text, unless it was edited since.
            if reminder.content == before.content { reminder.content = after.content }
        }
        geofence.requestPermissions()
        persist()
    }

    private func clearLocation() {
        geofence.stopMonitoring(reminder)
        reminder.savedPlace = nil
        reminder.adHocLatitude = nil
        reminder.adHocLongitude = nil
        reminder.adHocRadius = nil
        reminder.adHocName = nil
        reminder.triggerType = nil
        reminder.locationDelayMinutes = nil
        reminder.resetLocationFired()
    }

    private func remindAgain() {
        reminder.reuse()
        persist()
        NotificationScheduler.updateBadgeNow(context: context)
        Haptics.tap()
    }

    private func persist() {
        try? context.save()
        RaceCoordinator.activate(reminder, geofence: geofence)
    }
}

// MARK: - Location condition editor (saved place OR ad-hoc pin + arrive/leave)

struct LocationConditionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var savedPlaces: [SavedPlace]

    @Bindable var reminder: Reminder
    var onSave: () -> Void

    @State private var trigger: LocationTriggerType = .arrive
    @State private var useAdHoc = false
    @State private var spot: PickedSpot?
    @State private var showMap = false
    @State private var loaded = false
    @State private var selectedPlaceID: UUID?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Trigger", selection: $trigger) {
                    ForEach(LocationTriggerType.allCases) { t in
                        Text(t.label).tag(t)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Place type", selection: $useAdHoc) {
                    Text("Saved place").tag(false)
                    Text("New spot").tag(true)
                }
                .pickerStyle(.segmented)

                if useAdHoc {
                    Section("Spot") {
                        if let spot {
                            LabeledContent(
                                spot.name.isEmpty ? "Pinned spot" : spot.name, value: "\(Int(spot.radius)) m"
                            )
                        }
                        Button {
                            showMap = true
                        } label: {
                            Label(spot == nil ? "Search or pick on the map" : "Change", systemImage: "map")
                        }
                    }
                } else {
                    Section(savedPlaces.isEmpty ? "Saved places" : "Tap a place to choose it") {
                        if savedPlaces.isEmpty {
                            Text("No saved places yet — add them in the Places tab, or choose New spot instead.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(savedPlaces) { place in
                            Button {
                                selectedPlaceID = place.id
                            } label: {
                                HStack(spacing: 12) {
                                    // An empty circle shows there is something to pick.
                                    Image(systemName: selectedPlaceID == place.id ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(Color.tapBlue)
                                    PlaceIcon(icon: place.icon)
                                        .foregroundStyle(Color.primary)
                                        .frame(width: 28)
                                    Text(place.name).foregroundStyle(Color.primary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") { apply() }
                        .disabled(useAdHoc ? spot == nil : selectedPlaceID == nil)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear(perform: loadExisting)
            .fullScreenCover(isPresented: $showMap) {
                PlacePickerScreen(start: spot, nameRequired: false) { spot = $0 }
            }
        }
    }

    private func loadExisting() {
        // Closing the map can count as appearing again; keep the new choices.
        guard !loaded else { return }
        loaded = true
        trigger = reminder.triggerType ?? .arrive
        if let place = reminder.savedPlace {
            useAdHoc = false
            selectedPlaceID = place.id
        } else if let lat = reminder.adHocLatitude, let lon = reminder.adHocLongitude {
            useAdHoc = true
            spot = PickedSpot(
                name: reminder.adHocName ?? "",
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                radius: reminder.adHocRadius ?? 150
            )
        }
    }

    private func apply() {
        reminder.triggerType = trigger
        reminder.resetLocationFired()
        if useAdHoc, let spot {
            reminder.savedPlace = nil
            reminder.adHocLatitude = spot.coordinate.latitude
            reminder.adHocLongitude = spot.coordinate.longitude
            reminder.adHocRadius = spot.radius
            reminder.adHocName = spot.name.isEmpty ? "Pinned spot" : spot.name
        } else if let id = selectedPlaceID, let place = savedPlaces.first(where: { $0.id == id }) {
            reminder.savedPlace = place
            reminder.adHocLatitude = nil
            reminder.adHocLongitude = nil
            reminder.adHocRadius = nil
            reminder.adHocName = nil
        }
        onSave()
        dismiss()
    }
}
