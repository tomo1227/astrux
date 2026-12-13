#if os(macOS)
import AppKit
import Carbon.HIToolbox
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
        var hardwareKeyCode: UInt16 = 0
        var repeated = false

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
        override var keyCode: UInt16 { hardwareKeyCode }
        override var isARepeat: Bool { repeated }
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

    @Test func tabMovesBetweenStepsWithoutInterruptingControls() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var directions: [Int] = []
        view.onStep = {
            directions.append($0)
            return true
        }
        let event = TestEvent()
        event.targetWindow = window
        event.eventType = .keyDown
        event.hardwareKeyCode = 48
        #expect(view.handle(event) == nil)
        event.flags = .shift
        #expect(view.handle(event) == nil)
        #expect(directions == [1, -1])

        event.flags = .command
        #expect(view.handle(event) != nil)
        event.flags = []
        view.onStep = { _ in false }
        #expect(view.handle(event) != nil)
        view.onStep = {
            directions.append($0)
            return true
        }
        let textView = NSTextView(frame: NSRect(x: 0, y: 100, width: 100, height: 50))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        #expect(view.handle(event) != nil)
        let button = NSButton(frame: NSRect(x: 100, y: 100, width: 80, height: 30))
        window.contentView?.addSubview(button)
        #expect(window.makeFirstResponder(button))
        #expect(view.handle(event) != nil)
        #expect(directions == [1, -1])
    }

    @Test func keyboardStepRespectsBoundariesAndProcessing() {
        #expect(ContentView.keyboardStep(from: 1, direction: 1, maximum: 8, isProcessing: false) == 2)
        #expect(ContentView.keyboardStep(from: 1, direction: -1, maximum: 8, isProcessing: false) == 0)
        #expect(ContentView.keyboardStep(from: 0, direction: -1, maximum: 8, isProcessing: false) == nil)
        #expect(ContentView.keyboardStep(from: 8, direction: 1, maximum: 8, isProcessing: false) == nil)
        #expect(ContentView.keyboardStep(from: 2, direction: 1, maximum: 2, isProcessing: false) == nil)
        #expect(ContentView.keyboardStep(from: 0, direction: 1, maximum: 0, isProcessing: false) == nil)
        #expect(ContentView.keyboardStep(from: 1, direction: 1, maximum: 8, isProcessing: true) == nil)
    }

    @Test func arrowKeysSelectPhotosWithoutInterruptingControls() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var directions: [Int] = []
        view.onPhoto = {
            directions.append($0)
            return true
        }
        let event = TestEvent()
        event.targetWindow = window
        event.eventType = .keyDown
        event.flags = [.numericPad, .function]
        event.hardwareKeyCode = UInt16(kVK_LeftArrow)
        #expect(view.handle(event) == nil)
        event.hardwareKeyCode = UInt16(kVK_RightArrow)
        #expect(view.handle(event) == nil)
        #expect(directions == [-1, 1])

        event.flags = [.numericPad, .function, .shift]
        #expect(view.handle(event) != nil)
        event.flags = [.numericPad, .function, .command]
        #expect(view.handle(event) != nil)
        event.flags = [.numericPad, .function]
        event.hardwareKeyCode = UInt16(kVK_UpArrow)
        #expect(view.handle(event) != nil)
        event.hardwareKeyCode = UInt16(kVK_RightArrow)
        view.onPhoto = { _ in false }
        #expect(view.handle(event) != nil)
        view.onPhoto = {
            directions.append($0)
            return true
        }
        let textView = NSTextView(frame: NSRect(x: 0, y: 100, width: 100, height: 50))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        #expect(view.handle(event) != nil)
        let button = NSButton(frame: NSRect(x: 100, y: 100, width: 80, height: 30))
        window.contentView?.addSubview(button)
        #expect(window.makeFirstResponder(button))
        #expect(view.handle(event) != nil)
        #expect(directions == [-1, 1])
    }

    @Test func overviewShortcutAvoidsTypingAndKeyRepeats() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var shown = true
        view.onToggleOverview = { shown.toggle() }
        let event = TestEvent()
        event.targetWindow = window
        event.eventType = .keyDown
        event.keyCharacters = "o"
        #expect(view.handle(event) == nil)
        #expect(!shown)
        event.repeated = true
        #expect(view.handle(event) == nil)
        #expect(!shown)
        event.repeated = false
        event.flags = .capsLock
        event.keyCharacters = "O"
        #expect(view.handle(event) == nil)
        #expect(shown)

        event.flags = .command
        #expect(view.handle(event) != nil)
        event.flags = .shift
        #expect(view.handle(event) != nil)
        event.flags = []
        event.keyCharacters = "p"
        #expect(view.handle(event) != nil)
        event.keyCharacters = "o"
        view.onToggleOverview = nil
        #expect(view.handle(event) != nil)
        view.onToggleOverview = { shown.toggle() }
        let textView = NSTextView(frame: NSRect(x: 0, y: 100, width: 100, height: 50))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        #expect(view.handle(event) != nil)
        let button = NSButton(frame: NSRect(x: 100, y: 100, width: 80, height: 30))
        window.contentView?.addSubview(button)
        #expect(window.makeFirstResponder(button))
        #expect(view.handle(event) != nil)
        #expect(shown)
    }

    @Test func historyShortcutsPreserveTextEditing() {
        let window = TestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = MacPreviewInput.InputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        var actions: [Bool] = []
        view.onHistory = {
            actions.append($0)
            return true
        }
        let event = TestEvent()
        event.targetWindow = window
        event.eventType = .keyDown
        event.keyCharacters = "z"
        event.flags = .command
        #expect(view.handle(event) == nil)
        event.keyCharacters = "Z"
        event.flags = [.command, .shift]
        #expect(view.handle(event) == nil)
        #expect(actions == [false, true])

        event.flags = [.command, .option]
        #expect(view.handle(event) != nil)
        event.flags = []
        #expect(view.handle(event) != nil)
        event.flags = .command
        event.keyCharacters = "x"
        #expect(view.handle(event) != nil)
        event.keyCharacters = "z"
        view.onHistory = { _ in false }
        #expect(view.handle(event) != nil)
        view.onHistory = {
            actions.append($0)
            return true
        }
        let textView = NSTextView(frame: NSRect(x: 0, y: 100, width: 100, height: 50))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        #expect(view.handle(event) != nil)
        let button = NSButton(frame: NSRect(x: 100, y: 100, width: 80, height: 30))
        window.contentView?.addSubview(button)
        #expect(window.makeFirstResponder(button))
        #expect(view.handle(event) == nil)
        #expect(actions == [false, true, false])
    }
}
#endif
