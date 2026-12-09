import SwiftUI

struct LaunchOverlay: View {
    let onFinished: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    @State private var hasActivated = false
    @State private var wordmarkProgress = 0.0
    @State private var drawsGalaxy = false
    @State private var isFading = false

    var body: some View {
        Color(.launchBackground)
            .ignoresSafeArea()
            .overlay {
                LaunchWordmark(progress: wordmarkProgress)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 24)
                    .overlay(alignment: .bottom) {
                        LaunchGalaxy(isDrawn: drawsGalaxy)
                            .alignmentGuide(.bottom) { $0[.top] - 8 }
                            .accessibilityHidden(true)
                    }
                    .offset(y: -14)
            }
            .opacity(isFading ? 0 : 1)
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active {
                    hasActivated = true
                }
            }
            .task(id: hasActivated) {
                guard hasActivated else { return }
                withAnimation(.easeInOut(duration: 0.70)) {
                    wordmarkProgress = 1
                }
                withAnimation(.easeOut(duration: 0.58)) {
                    drawsGalaxy = true
                }
                guard (try? await Task.sleep(for: .milliseconds(720))) != nil, !Task.isCancelled else {
                    return
                }
                withAnimation(.easeInOut(duration: 0.23), completionCriteria: .removed) {
                    isFading = true
                } completion: {
                    onFinished()
                }
            }
    }
}
