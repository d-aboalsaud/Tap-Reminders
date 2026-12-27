import SwiftUI

/// How to open Waqt with the iPhone's Action Button. iOS lets only the user
/// choose what that button does, so the app can explain but not set it.
struct ActionButtonGuide: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let steps = [
        "Tap Open Settings below. It opens Waqt's page.",
        "Tap the back arrow until you see the main Settings list, then tap Action Button.",
        "Swipe sideways until you see Shortcut.",
        "Tap Choose a Shortcut, then find Waqt.",
        "Pick Say a Reminder or Type a Reminder.",
    ]

    /// iPhone 15 Pro and every model since the iPhone 16 have the button.
    static var isAvailable: Bool {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return hasActionButton(model: model)
    }

    /// `model` is Apple's code: "iPhone16,1" is the iPhone 15 Pro.
    static func hasActionButton(model: String) -> Bool {
        guard model.hasPrefix("iPhone"),
              let major = Int(model.dropFirst(6).prefix { $0.isNumber }) else { return false }
        return major >= 16
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        Label(step, systemImage: "\(index + 1).circle.fill")
                    }
                } header: {
                    Text("Add reminders with one press")
                } footer: {
                    Text("The Action Button is on the left side, above the volume buttons. Press and hold it to open Waqt.")
                }
                Section {
                    // The closest page iOS lets an app open; there is no
                    // allowed link to the Action Button page itself.
                    Button("Open Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            .navigationTitle("Action Button")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A small row pointing to the guide, until the user closes it.
struct ActionButtonTip: View {
    @AppStorage("actionButtonTipDone") private var isDone = false
    let onOpen: () -> Void

    var body: some View {
        if ActionButtonGuide.isAvailable && !isDone {
            Section {
                HStack(spacing: 12) {
                    Button(action: onOpen) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Want to make Waqt easier to use?").foregroundStyle(Color.primary)
                            Text("Open it with your iPhone's Action Button. Tap to see how.")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)

                    Button {
                        isDone = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Hide this tip")
                }
            }
        }
    }
}
