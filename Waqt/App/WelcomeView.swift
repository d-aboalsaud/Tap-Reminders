import SwiftUI

/// The short welcome when Waqt opens fresh: the pin starts in the middle of the
/// screen and lands as the q of the logo on the Capture screen.
@MainActor
final class WelcomeState: ObservableObject {
    static let shared = WelcomeState()

    @Published var isShowing = true
    /// Where the Capture screen's logo and its pin are, in window coordinates.
    @Published private(set) var target: WaqtLogoFrames?

    func report(_ frames: WaqtLogoFrames) {
        guard isShowing, target != frames else { return }
        target = frames
    }
}

struct WaqtLogoFrames: Equatable {
    var logo: CGRect
    var pin: CGRect
}

struct WelcomeView: View {
    @ObservedObject var welcome: WelcomeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasLanded = false
    @State private var showsText = false

    private static let startScale: CGFloat = 3.2

    var body: some View {
        GeometryReader { screen in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                if let target = welcome.target {
                    logo(target, in: screen.frame(in: .global))
                }
            }
        }
        .ignoresSafeArea()
        // The app underneath can already be used.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task { await play() }
    }

    /// The same logo as on the Capture screen, in the same spot. Until it lands
    /// it is moved and enlarged around its pin, with the letters hidden.
    private func logo(_ target: WaqtLogoFrames, in screen: CGRect) -> some View {
        let logo = target.logo, pin = target.pin
        let landed = hasLanded || reduceMotion
        let anchor = UnitPoint(
            x: (pin.midX - logo.minX) / max(logo.width, 1),
            y: (pin.midY - logo.minY) / max(logo.height, 1)
        )
        return WaqtLogo(
            size: 40, textColor: .tapIndigo, pinColor: .tapBlue,
            textOpacity: showsText || reduceMotion ? 1 : 0
        )
        .fixedSize()
        .scaleEffect(landed ? 1 : Self.startScale, anchor: anchor)
        .offset(
            x: landed ? 0 : screen.midX - pin.midX,
            y: landed ? 0 : screen.midY - pin.midY
        )
        .position(x: logo.midX - screen.minX, y: logo.midY - screen.minY)
    }

    /// About one second. It always ends, because the keyboard waits for it.
    private func play() async {
        try? await Task.sleep(for: .milliseconds(300))
        if !reduceMotion {
            withAnimation(.spring(duration: 0.55, bounce: 0.15)) { hasLanded = true }
            withAnimation(.easeOut(duration: 0.25).delay(0.3)) { showsText = true }
            try? await Task.sleep(for: .milliseconds(600))
        }
        withAnimation(.easeOut(duration: 0.2)) { welcome.isShowing = false }
    }
}

extension View {
    /// Tells the welcome where this logo is, so its pin can land there.
    @MainActor func welcomeTarget() -> some View {
        overlayPreferenceValue(WaqtPinBounds.self) { bounds in
            GeometryReader { logo in
                let frame = logo.frame(in: .global)
                let pin = bounds.map { logo[$0].offsetBy(dx: frame.minX, dy: frame.minY) } ?? frame
                Color.clear
                    .onChange(of: WaqtLogoFrames(logo: frame, pin: pin), initial: true) { _, frames in
                        WelcomeState.shared.report(frames)
                    }
            }
            .allowsHitTesting(false)
        }
    }
}
