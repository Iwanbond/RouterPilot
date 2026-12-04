import SwiftUI

/// Shared appear/dismiss timing for sign-in and command-progress sheets (#49).
enum OrbSheetMotion {
    static let appearDelay: Duration = .milliseconds(160)
    static let appearSpringDuration: CGFloat = 0.48
    static let appearBounce: CGFloat = 0.08
    static let appearScale: CGFloat = 0.35
    static let dismissScale: CGFloat = 0.35
    static let dismissEaseDuration: CGFloat = 0.24
    static let dismissSettle: Duration = .milliseconds(250)
    static let standardDisplaySize: CGFloat = 204
}

/// ThinkingOrb wrapper with the shared 204 pt entrance/exit used in sign-in and «Выполняю…».
struct AnimatedOrbView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: OrbState
    let label: String
    let isExiting: Bool
    var animateAppear: Bool = true
    @State private var appeared = false

    private var currentScale: CGFloat {
        if isExiting { return OrbSheetMotion.dismissScale }
        return (appeared || !animateAppear || reduceMotion) ? 1.0 : OrbSheetMotion.appearScale
    }

    private var currentOpacity: Double {
        if isExiting { return 0.0 }
        return (appeared || !animateAppear || reduceMotion) ? 1.0 : 0.0
    }

    var body: some View {
        ThinkingOrb(
            state: state,
            size: .px64,
            displaySize: OrbSheetMotion.standardDisplaySize,
            hdr: true
        )
        .accessibilityLabel(label)
        .scaleEffect(currentScale)
        .opacity(currentOpacity)
        .animation(reduceMotion ? nil : .easeIn(duration: OrbSheetMotion.dismissEaseDuration), value: isExiting)
        .task {
            if reduceMotion || !animateAppear {
                appeared = true
                return
            }
            try? await Task.sleep(for: OrbSheetMotion.appearDelay)
            guard !Task.isCancelled, !isExiting else { return }
            withAnimation(.spring(duration: OrbSheetMotion.appearSpringDuration, bounce: OrbSheetMotion.appearBounce)) {
                appeared = true
            }
        }
    }
}