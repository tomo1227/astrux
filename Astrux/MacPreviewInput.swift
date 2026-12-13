#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MacPreviewInput: NSViewRepresentable {
    let canPan: Bool
    let canReset: Bool
    let onPan: (CGSize) -> Void
    let onReset: () -> Void
    var onStep: ((Int) -> Bool)?
    var onPhoto: ((Int) -> Bool)?
    var onToggleOverview: (() -> Void)?
    var onHistory: ((Bool) -> Bool)?

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.canPan = canPan
        view.canReset = canReset
        view.onPan = onPan
        view.onReset = onReset
        view.onStep = onStep
        view.onPhoto = onPhoto
        view.onToggleOverview = onToggleOverview
        view.onHistory = onHistory
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class InputView: NSView {
        var canPan = false
        var canReset = false
        var onPan: (CGSize) -> Void = { _ in }
        var onReset: () -> Void = {}
        var onStep: ((Int) -> Bool)?
        var onPhoto: ((Int) -> Bool)?
        var onToggleOverview: (() -> Void)?
        var onHistory: ((Bool) -> Bool)?
        private var monitor: Any?
        private var suppressOngoingScroll = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                !isHiddenOrHasHiddenAncestor
            else { return event }

            if event.type == .scrollWheel {
                let location = convert(event.locationInWindow, from: nil)
                guard canPan, event.hasPreciseScrollingDeltas,
                    bounds.contains(location), visibleRect.contains(location)
                else { return event }
                if event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
                    suppressOngoingScroll = false
                }
                guard !suppressOngoingScroll else { return nil }
                onPan(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
                return nil
            }

            if event.type == .keyDown, event.keyCode == kVK_Tab,
                !(window.firstResponder is NSTextView), !(window.firstResponder is NSControl),
                !NSWorkspace.shared.isVoiceOverEnabled
            {
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
                if modifiers.isEmpty || modifiers == .shift,
                    onStep?(modifiers.contains(.shift) ? -1 : 1) == true
                {
                    return nil
                }
                return event
            }

            if event.type == .keyDown, event.keyCode == kVK_LeftArrow || event.keyCode == kVK_RightArrow,
                event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
                !(window.firstResponder is NSTextView), !(window.firstResponder is NSControl),
                !NSWorkspace.shared.isVoiceOverEnabled
            {
                let direction = event.keyCode == kVK_LeftArrow ? -1 : 1
                if onPhoto?(direction) == true {
                    return nil
                }
                return event
            }

            if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "o",
                event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
                !(window.firstResponder is NSTextView), !(window.firstResponder is NSControl),
                !NSWorkspace.shared.isVoiceOverEnabled, let onToggleOverview
            {
                if !event.isARepeat {
                    onToggleOverview()
                }
                return nil
            }

            if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z",
                !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField)
            {
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
                if modifiers == .command || modifiers == [.command, .shift],
                    onHistory?(modifiers.contains(.shift)) == true
                {
                    return nil
                }
                return event
            }

            guard event.type == .keyDown, canReset, event.charactersIgnoringModifiers == " ",
                event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                !(window.firstResponder is NSTextView), !(window.firstResponder is NSControl)
            else { return event }
            suppressOngoingScroll = true
            onReset()
            return nil
        }
    }
}
#endif
