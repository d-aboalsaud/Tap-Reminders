import SwiftUI
import SwiftData
import Combine
import UIKit

/// The capture screen. Sub-3-second philosophy: auto-commit, no confirm screen.
/// Live chips under the input show what the parser understood in real time;
/// the post-save detail sheet is the safety net for fixing mistakes.
struct CaptureView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var geofence: GeofenceManager
    @EnvironmentObject private var router: AppRouter
    @Query private var savedPlaces: [SavedPlace]

    @AppStorage("lastCaptureMode") private var lastModeRaw = CaptureMode.text.rawValue
    @AppStorage("appearanceMode") private var appearanceModeRaw = AppearanceMode.system.rawValue
    @StateObject private var voice = VoiceCaptureController()
    @State private var text = ""
    @State private var alarmChoice: Bool?
    /// Says what the clock in the text box is, for a moment after it's turned on.
    @State private var showsAlarmWord = false
    /// What was typed, so Cancel can put it back to be fixed.
    @State private var lastTyped = ""
    /// The reminder just saved should ring; its page asks for permission.
    @State private var savedWithAlarm = false
    /// The words of the reminder just saved, when they name an unsaved place.
    @State private var missingPlace: UnsavedPlace?
    @State private var justSaved: Reminder?
    @State private var hintIndex = 0
    @State private var keyboardTop: CGFloat = .infinity
    /// The screen has been up long enough for the keyboard to open correctly.
    @State private var hasSettled = false
    @State private var showActionButtonGuide = false
    /// The text before its last change, and when that was. See `wordsToSave`.
    @State private var textBefore = ""
    @State private var textChangedAt = Date.distantPast
    @FocusState private var textFocused: Bool

    private static let hints = [
        "buy milk at 6pm",
        "call mom when I get to Home",
        "take the trash out when I leave Home",
        "pay the bill in 20 minutes",
        "gym tomorrow at 7pm !!",
    ]
    private let hintTimer = Timer.publish(every: 3.5, on: .main, in: .common).autoconnect()

    private var mode: CaptureMode {
        CaptureMode(rawValue: lastModeRaw) ?? .text
    }

    enum CaptureMode: String { case voice, text }

    private var currentInput: String {
        mode == .voice ? voice.transcript : text
    }

    private var livePreview: ParsedCapture? {
        let trimmed = currentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var parsed = CaptureParser.parse(trimmed, savedPlaces: savedPlaces)
        if let alarmChoice { parsed.wantsAlarm = alarmChoice }
        return parsed
    }

    var body: some View {
        NavigationStack {
            GeometryReader { screen in
                // How much of this screen the keyboard covers. Measured rather
                // than left to iOS, which can miss the first keyboard after
                // launch; when iOS does move the screen up, this is zero.
                let covered = max(0, screen.frame(in: .global).maxY - keyboardTop)
                VStack(spacing: 0) {
                    GeometryReader { space in
                        ScrollView {
                            captureContent.frame(minHeight: space.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    // Outside the scrolling part, so tall content can't push it
                    // under the keyboard.
                    bottomBar
                }
                .padding(.bottom, covered)
            }
            .onReceive(Self.keyboardFrames) { keyboardTop = $0 }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Appearance", selection: $appearanceModeRaw) {
                            ForEach(AppearanceMode.allCases) { mode in
                                Label(mode.label, systemImage: mode.icon).tag(mode.rawValue)
                            }
                        }
                        if ActionButtonGuide.isAvailable {
                            Button("Open Waqt with the Action Button", systemImage: "button.vertical.left.press") {
                                showActionButtonGuide = true
                            }
                        }
                    } label: {
                        Image(systemName: "circle.lefthalf.filled")
                    }
                    .accessibilityLabel("Appearance")
                }
            }
            .onChange(of: lastModeRaw) { _, _ in
                hasSettled = true
                guard mode == .text else { return }
                // Stop listening, or it would save by itself while typing.
                // What was heard so far moves into the text box.
                let heard = voice.cancel()
                if text.isEmpty { text = heard }
            }
            .onChange(of: router.captureFocusRequest) { _, _ in
                // Fast-capture reset: refocus after the tab switch settles.
                guard mode == .text else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    textFocused = true
                }
            }
            .onReceive(router.$captureStart) { start in
                guard let start else { return }
                begin(start)
                // After this update: clearing it while it is being set would be lost.
                Task { @MainActor in router.captureStart = nil }
            }
            .sheet(isPresented: $showActionButtonGuide) { ActionButtonGuide() }
            .sheet(item: $justSaved) { reminder in
                NavigationStack {
                    ReminderDetailView(reminder: reminder, startWithAlarm: savedWithAlarm, unsavedPlace: missingPlace)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { discard(reminder) }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { justSaved = nil }
                            }
                        }
                }
                .presentationDetents([.large])
                // Swiping down left it unclear whether the reminder was kept.
                .interactiveDismissDisabled()
            }
        }
    }

    private var captureContent: some View {
        VStack(spacing: textFocused ? 12 : 24) {
            HStack {
                WaqtLogo(size: 40, textColor: .tapIndigo, pinColor: .tapBlue)
                    .welcomeTarget()
                Spacer()
            }

            Spacer(minLength: 0)

            if mode == .voice {
                voiceUI
            } else {
                textUI
            }

            // Animation scoped to the chips only — animating the whole
            // stack on every keystroke breaks TextField text rendering.
            liveChips
                .animation(.snappy(duration: 0.25), value: currentInput)
                .animation(.snappy(duration: 0.25), value: alarmChoice)

            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { textFocused = false }
    }

    /// Top edge of the keyboard on screen; infinity when it is hidden.
    private static let keyboardFrames: AnyPublisher<CGFloat, Never> = {
        let center = NotificationCenter.default
        let moved = Publishers.MergeMany(
            [
                UIResponder.keyboardWillShowNotification,
                UIResponder.keyboardDidShowNotification,
                UIResponder.keyboardWillChangeFrameNotification,
                UIResponder.keyboardDidChangeFrameNotification,
            ].map { center.publisher(for: $0) }
        )
        .compactMap { ($0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY }
        let hidden = center.publisher(for: UIResponder.keyboardDidHideNotification)
            .map { _ in CGFloat.infinity }
        return moved.merge(with: hidden).eraseToAnyPublisher()
    }()

    /// Started from the Action Button or Siri.
    private func begin(_ start: AppRouter.CaptureStart) {
        justSaved = nil
        lastModeRaw = (start == .voice ? CaptureMode.voice : .text).rawValue
        Task { @MainActor in
            // Let the screen for that mode appear first.
            try? await Task.sleep(for: .milliseconds(500))
            if start == .text {
                textFocused = true
            } else if !voice.isRecording {
                textFocused = false
                voice.start()
            }
        }
    }

    // MARK: - Live parse chips

    @ViewBuilder
    private var liveChips: some View {
        if let preview = livePreview {
            HStack(spacing: 8) {
                if preview.isUrgent {
                    ConditionChip(icon: "flame.fill", text: "Urgent", tint: .orange)
                        .transition(.scale.combined(with: .opacity))
                }
                if preview.wantsAlarm && AlarmScheduler.isSupported {
                    ConditionChip(
                        icon: "alarm.fill",
                        text: preview.fireDate == nil && preview.savedPlace == nil ? "Alarm needs a time" : "Alarm"
                    )
                    .transition(.scale.combined(with: .opacity))
                }
                if let date = preview.fireDate {
                    if preview.repeatRule != .none {
                        ConditionChip(icon: "repeat", text: preview.repeatRule.chipText(for: date))
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        ConditionChip(
                            icon: "clock.fill",
                            text: date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,
                                                 time: .shortened)
                        )
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                if let minutes = preview.intervalMinutes {
                    ConditionChip(
                        icon: "timer",
                        text: minutes % 60 == 0 ? "Every \(minutes / 60)h" : "Every \(minutes)m"
                    )
                    .transition(.scale.combined(with: .opacity))
                }
                if let place = preview.savedPlace {
                    ConditionChip(
                        icon: "mappin.circle.fill",
                        emoji: place.icon,
                        text: Reminder.locationChipText(
                            place: place.name, trigger: preview.triggerType, delay: preview.locationDelayMinutes
                        ),
                        tint: .tapIndigo
                    )
                    .transition(.scale.combined(with: .opacity))
                }
                if let missing = preview.missingPlace {
                    ConditionChip(icon: "mappin.slash", text: "\(missing.name) isn't saved yet", tint: .orange)
                        .transition(.opacity)
                } else if !preview.hasCondition {
                    ConditionChip(icon: "questionmark.circle", text: "No time or place yet", tint: .secondary)
                        .transition(.opacity)
                }
            }
            .frame(minHeight: 30)
        } else {
            Color.clear.frame(height: 30)
        }
    }

    // MARK: - Voice

    private var voiceUI: some View {
        VStack(spacing: 24) {
            Text(voice.transcript.isEmpty ? "Say your reminder…" : voice.transcript)
                .font(.title3)
                .foregroundStyle(voice.transcript.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 80)

            if let error = voice.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            Button {
                if voice.isRecording {
                    let transcript = voice.stop()
                    commit(transcript, spoken: true)
                } else {
                    Haptics.tap()
                    voice.start()
                }
            } label: {
                VoiceOrb(isRecording: voice.isRecording, level: voice.audioLevel)
            }
            .buttonStyle(.plain)

            // No text box to put it in here.
            if AlarmScheduler.isSupported {
                alarmButton {
                    Label("Alarm", systemImage: isAlarmOn ? "alarm.fill" : "alarm")
                        .font(.subheadline.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .onAppear {
            voice.onAutoStop = { transcript in
                commit(transcript, spoken: true)
            }
        }
    }

    // MARK: - Text

    private var typedText: Binding<String> {
        Binding(
            get: { text },
            set: { new in
                if new != text {
                    textBefore = text
                    textChangedAt = .now
                }
                text = new
            }
        )
    }

    /// Tapping Save makes iOS autocorrect the last word, which can turn the
    /// name of a saved place into another word. Then keep what was typed.
    private var wordsToSave: String {
        guard Date.now.timeIntervalSince(textChangedAt) < 0.5,
              !text.hasPrefix(textBefore), !textBefore.hasPrefix(text),
              CaptureParser.parse(text, savedPlaces: savedPlaces).savedPlace == nil,
              CaptureParser.parse(textBefore, savedPlaces: savedPlaces).savedPlace != nil
        else { return text }
        return textBefore
    }

    private var textUI: some View {
        VStack(spacing: 16) {
            HStack(spacing: 0) {
                TextField(Self.hints[hintIndex], text: typedText)
                    .onReceive(hintTimer) { _ in
                        // Swapping the placeholder while the field is focused can
                        // drop keyboard focus — only cycle while idle.
                        guard text.isEmpty, !textFocused else { return }
                        hintIndex = (hintIndex + 1) % Self.hints.count
                    }
                    .font(.title3)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("captureField")
                    .focused($textFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        if text.trimmingCharacters(in: .whitespaces).isEmpty {
                            textFocused = false
                        } else {
                            commit(wordsToSave, spoken: false)
                        }
                    }
                    .padding(.vertical)
                    .padding(.leading)
                    .padding(.trailing, AlarmScheduler.isSupported ? 4 : 16)
                if AlarmScheduler.isSupported {
                    alarmButton {
                        HStack(spacing: 6) {
                            if showsAlarmWord {
                                Text("Alarm")
                                    .font(.subheadline.weight(.semibold))
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                            Image(systemName: isAlarmOn ? "alarm.fill" : "alarm").font(.title3)
                        }
                        .padding(.horizontal, 12)
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .padding(.trailing, 4)
                    .task(id: showsAlarmWord) {
                        guard showsAlarmWord else { return }
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        withAnimation(.snappy(duration: 0.25)) { showsAlarmWord = false }
                    }
                }
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))

            Button {
                commit(wordsToSave, spoken: false)
            } label: {
                Label("Save", systemImage: "arrow.up.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient.tapBrand
                            .opacity(text.trimmingCharacters(in: .whitespaces).isEmpty ? 0.35 : 1),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("captureSubmit")
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .task {
            // Focusing before the screen has settled at launch opens the
            // keyboard without moving the layout up, hiding the switch.
            // Only then: coming from Voice, the keyboard should open at once.
            if !hasSettled {
                try? await Task.sleep(for: .milliseconds(350))
                // The keyboard would cover the welcome's landing.
                while WelcomeState.shared.isShowing, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard !Task.isCancelled else { return }
                hasSettled = true
            }
            textFocused = true
        }
    }

    /// The words can ask for an alarm; a tap wins over them, both ways.
    private var isAlarmOn: Bool {
        alarmChoice ?? livePreview?.wantsAlarm ?? false
    }

    private func alarmButton(@ViewBuilder label: () -> some View) -> some View {
        Button {
            let on = !isAlarmOn
            alarmChoice = on
            withAnimation(.snappy(duration: 0.25)) { showsAlarmWord = on }
            Haptics.tap()
        } label: {
            label().foregroundStyle(isAlarmOn ? Color.tapBlue : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isAlarmOn ? "Alarm on" : "Alarm off")
    }

    private var bottomBar: some View {
        modeToggle
            .frame(width: 220)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                if textFocused {
                    Button {
                        textFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Hide keyboard")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
    }

    private var modeToggle: some View {
        Picker("Input mode", selection: $lastModeRaw) {
            Label("Voice", systemImage: "mic").tag(CaptureMode.voice.rawValue)
            Label("Text", systemImage: "keyboard").tag(CaptureMode.text.rawValue)
        }
        .pickerStyle(.segmented)
    }

    /// Cancel on the page shown after saving: remove the reminder, keep the words.
    private func discard(_ reminder: Reminder) {
        justSaved = nil
        RaceCoordinator.deactivate(reminder, geofence: geofence)
        context.delete(reminder)
        try? context.save()
        if mode == .text { text = lastTyped }
    }

    // MARK: - Commit (auto-save, no confirm screen)

    private func commit(_ raw: String, spoken: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var parsed = CaptureParser.parse(trimmed, savedPlaces: savedPlaces)
        if let alarmChoice { parsed.wantsAlarm = alarmChoice }

        let reminder = Reminder(
            content: parsed.content,
            isUrgent: parsed.isUrgent,
            fireDate: parsed.fireDate,
            savedPlace: parsed.savedPlace,
            triggerType: parsed.triggerType
        )
        reminder.repeatRule = parsed.repeatRule
        reminder.intervalMinutes = parsed.intervalMinutes
        reminder.locationDelayMinutes = parsed.locationDelayMinutes
        context.insert(reminder)
        try? context.save()
        RaceCoordinator.activate(reminder, geofence: geofence)

        if spoken {
            voice.speak(parsed.spokenConfirmation)
        }
        Haptics.success()

        lastTyped = spoken ? "" : trimmed
        text = ""
        alarmChoice = nil
        showsAlarmWord = false
        savedWithAlarm = parsed.wantsAlarm
        missingPlace = parsed.missingPlace.map { UnsavedPlace(place: $0, words: trimmed) }
        // Land on the reminder's page so the parse can be checked and fixed.
        justSaved = reminder
    }
}

/// Pulsing gradient orb with a live waveform while recording.
struct VoiceOrb: View {
    let isRecording: Bool
    let level: Double

    private static let barMultipliers: [Double] = [0.45, 0.8, 1.0, 0.7, 0.5]

    var body: some View {
        ZStack {
            // Outer glow ring reacts to loudness.
            Circle()
                .fill(LinearGradient.tapBrand)
                .opacity(isRecording ? 0.18 : 0)
                .frame(width: 132, height: 132)
                .scaleEffect(1 + level * 0.35)
                .animation(.easeOut(duration: 0.12), value: level)

            Circle()
                .fill(LinearGradient.tapBrand)
                .frame(width: 104, height: 104)
                .shadow(color: .tapBlue.opacity(isRecording ? 0.45 : 0.25), radius: isRecording ? 18 : 10)
                .scaleEffect(isRecording ? 1.04 : 1)
                .animation(.spring(duration: 0.4), value: isRecording)

            if isRecording {
                HStack(spacing: 5) {
                    ForEach(0..<Self.barMultipliers.count, id: \.self) { i in
                        Capsule()
                            .fill(.white)
                            .frame(
                                width: 5,
                                height: 10 + CGFloat(level * 38 * Self.barMultipliers[i])
                            )
                            .animation(.easeOut(duration: 0.1), value: level)
                    }
                }
                .frame(height: 52)
            } else {
                Image(systemName: "mic.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 140, height: 140)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }
}
