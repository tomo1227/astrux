import SwiftUI
import Testing

@testable import Astrux

@MainActor
struct FrameSwipeTests {
    @Test func switchesOnlyForHorizontalSwipesAndOutwardSwipesAtZoomedEdges() {
        let size = CGSize(width: 200, height: 100)
        let swipe = AlignmentZoomPreview<EmptyView>.swipeDirection
        #expect(swipe(CGSize(width: -80, height: 10), .zero, size, 1) == 1)
        #expect(swipe(CGSize(width: 80, height: 10), .zero, size, 1) == -1)
        #expect(swipe(CGSize(width: 59, height: 0), .zero, size, 1) == nil)
        #expect(swipe(CGSize(width: 80, height: 60), .zero, size, 1) == nil)
        #expect(swipe(CGSize(width: -80, height: 0), .zero, size, 2) == nil)
        #expect(swipe(CGSize(width: -80, height: 0), CGSize(width: -100, height: 0), size, 2) == 1)
        #expect(swipe(CGSize(width: 80, height: 0), CGSize(width: 100, height: 0), size, 2) == -1)
        #expect(swipe(CGSize(width: 80, height: 0), CGSize(width: -100, height: 0), size, 2) == nil)
        #expect(swipe(CGSize(width: -80, height: 0), .zero, .zero, 2) == nil)
    }
}
