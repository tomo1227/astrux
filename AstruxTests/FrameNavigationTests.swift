#if os(macOS)
import SwiftUI
import Testing

@testable import Astrux

@MainActor
struct FrameNavigationTests {
    @Test func movesWithinGridWithoutWrappingOrEnteringEmptyCells() {
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 1, direction: .left, count: 8) == 0)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 1, direction: .right, count: 8) == 2)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 1, direction: .down, count: 8) == 4)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 4, direction: .up, count: 8) == 1)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 3, direction: .left, count: 8) == nil)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 2, direction: .right, count: 8) == nil)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 2, direction: .up, count: 8) == nil)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 5, direction: .down, count: 8) == nil)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 7, direction: .right, count: 8) == nil)
        #expect(StarProtectionSettingsView.nextFrameIndex(from: 0, direction: .right, count: 0) == nil)
    }
}
#endif
