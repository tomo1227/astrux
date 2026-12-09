import SwiftUI

struct LaunchPresentation: ViewModifier {
    @Binding var didFinish: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let isPresenting = !didFinish && !reduceMotion

        content
            .allowsHitTesting(!isPresenting)
            .accessibilityHidden(isPresenting)
            .overlay {
                if isPresenting {
                    LaunchOverlay {
                        didFinish = true
                    }
                }
            }
            .onChange(of: reduceMotion, initial: true) {
                if reduceMotion {
                    didFinish = true
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background {
                    didFinish = true
                }
            }
    }
}
