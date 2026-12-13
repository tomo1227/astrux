#if os(macOS)
import AppKit
import Testing

@testable import Astrux

@MainActor
struct MacPreviewInputTests {
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private final class TestEvent: NSEvent {
        var targetWindow: NSWindow?
        var eventType: NSEvent.EventType = .scrollWheel
        var location: NSPoint = .zero
        var precise = true
        var delta = CGSize.zero
        var keyCharacters = ""
        var flags: NSEvent.ModifierFlags = []
        var scrollPhase: NSEvent.Phase = []
        var inertiaPhase: NSEvent.Phase = []

        override var window: NSWindow? { targetWindow }
        override var type: NSEvent.EventType { eventType }
        override var locationInWindow: NSPoint { location }
        override var hasPreciseScrollingDeltas: Bool { precise }
        override var scrollingDeltaX: CGFloat { delta.width }
        override var scrollingDeltaY: CGFloat { delta.height }
        override var charactersIgnoringModifiers: String? { keyCharacters }
        override var modifierFlags: NSEvent.ModifierFlags { flags }
        override var phase: NSEvent.Phase { scrollPhase }
        override var momentumPhase: NSEvent.Phase { inertiaPhase }
    }

    @Test func trackpadPansOnlyInsideAnEnlargedPreview() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var movement = CGSize.zero
        view.onPan = { movement = $0 }
        view.canPan = true

        let event = TestEvent()
        event.targetWindow = window
        event.location = NSPoint(x: 50, y: 50)
        event.delta = CGSize(width: 12, height: -8)
        #expect(view.handle(event) == nil)
        #expect(movement == event.delta)

        event.location = NSPoint(x: 150, y: 150)
        #expect(view.handle(event) != nil)
        event.location = NSPoint(x: 50, y: 50)
        event.precise = false
        #expect(view.handle(event) != nil)
        event.precise = true
        view.canPan = false
        #expect(view.handle(event) != nil)
    }

    @Test func resetSuppressesMomentumUntilTheNextGesture() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var movements = 0
        view.canPan = true
        view.canReset = true
        view.onPan = { _ in movements += 1 }
        let event = TestEvent()
        event.targetWindow = window
        event.location = NSPoint(x: 50, y: 50)
        event.eventType = .keyDown
        event.keyCharacters = " "
        #expect(view.handle(event) == nil)

        event.eventType = .scrollWheel
        event.inertiaPhase = .changed
        #expect(view.handle(event) == nil)
        #expect(movements == 0)
        event.inertiaPhase = []
        event.scrollPhase = .began
        #expect(view.handle(event) == nil)
        #expect(movements == 1)
    }

    @Test func spaceResetsOnlyWhenNotTyping() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var resets = 0
        view.canReset = true
        view.onReset = { resets += 1 }
        let event = TestEvent()
        event.targetWindow = window
        event.eventType = .keyDown
        event.keyCharacters = " "
        #expect(view.handle(event) == nil)
        #expect(resets == 1)

        event.flags = .command
        #expect(view.handle(event) != nil)
        event.flags = []
        let textView = NSTextView(frame: NSRect(x: 0, y: 100, width: 100, height: 50))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        #expect(view.handle(event) != nil)
        #expect(resets == 1)
    }
}
#endif
