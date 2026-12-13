//
//  SupportViews.swift
//  Astrux
//

import SwiftUI

#if !os(macOS)
import UIKit
#endif

extension View {
    func prominentButtonForeground(isProminent: Bool = true) -> some View {
        modifier(ProminentButtonForeground(isProminent: isProminent))
    }

    @ViewBuilder
    func resetSliderOnDoubleClick(_ value: Binding<Double>, to defaultValue: Double) -> some View {
        #if os(macOS)
        simultaneousGesture(TapGesture(count: 2).onEnded { value.wrappedValue = defaultValue })
            .accessibilityAction(named: Text("既定値に戻す")) { value.wrappedValue = defaultValue }
        #else
        self
        #endif
    }
}

private struct ProminentButtonForeground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    let isProminent: Bool

    func body(content: Content) -> some View {
        if isProminent && isEnabled && colorScheme == .dark {
            content.foregroundStyle(.black)
        } else {
            content
        }
    }
}

enum TwoFingerPanPhase {
    case began
    case changed
    case ended
    case cancelled
}

struct BeforeAfterSplitView: View {
    let beforeImage: StackImage
    let afterImage: StackImage
    let isDragEnabled: Bool
    @Binding var split: Double

    private var usesHorizontalDivider: Bool {
        beforeImage.size.height > beforeImage.size.width
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)
            let clampedSplit = min(max(split, 0), 1)
            let splitX = width * clampedSplit
            let splitY = height * clampedSplit

            ZStack(alignment: usesHorizontalDivider ? .top : .leading) {
                Image(stackImage: afterImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)

                Image(stackImage: beforeImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                    .mask(alignment: usesHorizontalDivider ? .top : .leading) {
                        if usesHorizontalDivider {
                            Rectangle().frame(height: splitY)
                        } else {
                            Rectangle().frame(width: splitX)
                        }
                    }

                Rectangle()
                    .fill(.white.opacity(0.9))
                    .frame(width: usesHorizontalDivider ? width : 2, height: usesHorizontalDivider ? 2 : height)
                    .position(
                        x: usesHorizontalDivider ? width / 2 : splitX, y: usesHorizontalDivider ? splitY : height / 2
                    )
                    .shadow(radius: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let normalized =
                            usesHorizontalDivider ? (value.location.y / height) : (value.location.x / width)
                        split = min(max(normalized, 0), 1)
                    },
                isEnabled: isDragEnabled
            )
        }
    }
}

struct GroundOverviewOverlay: View {
    let points: [Double]
    let showGround: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let boundary = boundaryPath(width: width, height: height)

            ZStack(alignment: .topLeading) {
                if showGround {
                    groundFillPath(width: width, height: height)
                        .fill(Color.black.opacity(0.20))
                }

                boundary
                    .stroke(.white.opacity(0.95), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }

    private func boundaryPath(width: CGFloat, height: CGFloat) -> Path {
        guard points.count >= 2 else { return Path() }
        var path = Path()
        for i in points.indices {
            let x = width * CGFloat(i) / CGFloat(points.count - 1)
            let y = height * CGFloat(min(max(points[i], 0), 1))
            if i == points.startIndex {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }

    private func groundFillPath(width: CGFloat, height: CGFloat) -> Path {
        guard points.count >= 2 else { return Path() }
        var path = Path()
        for i in points.indices {
            let x = width * CGFloat(i) / CGFloat(points.count - 1)
            let y = height * CGFloat(min(max(points[i], 0), 1))
            if i == points.startIndex {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }

        path.addLine(to: CGPoint(x: width, y: height))
        path.addLine(to: CGPoint(x: 0, y: height))
        path.closeSubpath()
        return path
    }
}

struct GroundEditorOverlay: View {
    @Binding var points: [Double]
    let onEditStart: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)

            ForEach(points.indices, id: \.self) { index in
                let x = width * CGFloat(index) / CGFloat(max(points.count - 1, 1))
                let y = height * CGFloat(min(max(points[index], 0), 1))

                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(.blue, lineWidth: 2))
                    .frame(width: 16, height: 16)
                    .position(x: x, y: y)
                    .shadow(radius: 1)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                onEditStart()
                                let normalizedY = value.location.y / height
                                points[index] = min(max(normalizedY, 0.02), 0.98)
                            }
                    )
            }
        }
    }
}

#if !os(macOS)
struct BrushPaintOverlay: UIViewRepresentable {
    let onPaint: (CGPoint, CGSize) -> Void
    let onPaintEnd: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPaint: onPaint, onPaintEnd: onPaintEnd)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let recognizer = UIPanGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        recognizer.minimumNumberOfTouches = 1
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)

        context.coordinator.hostView = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.hostView = uiView
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let onPaint: (CGPoint, CGSize) -> Void
        let onPaintEnd: () -> Void
        weak var hostView: UIView?

        init(onPaint: @escaping (CGPoint, CGSize) -> Void, onPaintEnd: @escaping () -> Void) {
            self.onPaint = onPaint
            self.onPaintEnd = onPaintEnd
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = hostView else { return }
            let location = recognizer.location(in: view)
            let size = view.bounds.size

            switch recognizer.state {
            case .began, .changed:
                onPaint(location, size)
            case .ended:
                onPaintEnd()
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

struct TwoFingerPanOverlay: UIViewRepresentable {
    let onPan: (CGSize, CGSize, TwoFingerPanPhase) -> Void
    let onPinch: (CGFloat, CGPoint, CGSize, TwoFingerPanPhase) -> Void
    let onSingleFingerDrag: ((CGPoint, CGSize) -> Void)?
    let onSingleFingerDragEnd: (() -> Void)?
    let onSingleFingerTap: ((CGPoint, CGSize) -> Void)?

    init(
        onPan: @escaping (CGSize, CGSize, TwoFingerPanPhase) -> Void,
        onPinch: @escaping (CGFloat, CGPoint, CGSize, TwoFingerPanPhase) -> Void,
        onSingleFingerDrag: ((CGPoint, CGSize) -> Void)? = nil,
        onSingleFingerDragEnd: (() -> Void)? = nil,
        onSingleFingerTap: ((CGPoint, CGSize) -> Void)? = nil
    ) {
        self.onPan = onPan
        self.onPinch = onPinch
        self.onSingleFingerDrag = onSingleFingerDrag
        self.onSingleFingerDragEnd = onSingleFingerDragEnd
        self.onSingleFingerTap = onSingleFingerTap
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onPan: onPan,
            onPinch: onPinch,
            onSingleFingerDrag: onSingleFingerDrag,
            onSingleFingerDragEnd: onSingleFingerDragEnd,
            onSingleFingerTap: onSingleFingerTap
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let recognizer = UIPanGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        recognizer.minimumNumberOfTouches = 2
        recognizer.maximumNumberOfTouches = 2
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)

        let pinchRecognizer = UIPinchGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinchRecognizer.cancelsTouchesInView = false
        pinchRecognizer.delegate = context.coordinator
        view.addGestureRecognizer(pinchRecognizer)

        let singleFingerRecognizer = UIPanGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleSingleFingerPan(_:)))
        singleFingerRecognizer.minimumNumberOfTouches = 1
        singleFingerRecognizer.maximumNumberOfTouches = 1
        singleFingerRecognizer.cancelsTouchesInView = false
        singleFingerRecognizer.delegate = context.coordinator
        view.addGestureRecognizer(singleFingerRecognizer)

        let singleFingerTapRecognizer = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleSingleFingerTap(_:)))
        singleFingerTapRecognizer.numberOfTouchesRequired = 1
        singleFingerTapRecognizer.cancelsTouchesInView = false
        singleFingerTapRecognizer.delegate = context.coordinator
        view.addGestureRecognizer(singleFingerTapRecognizer)

        context.coordinator.hostView = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.hostView = uiView
        context.coordinator.onSingleFingerDrag = onSingleFingerDrag
        context.coordinator.onSingleFingerDragEnd = onSingleFingerDragEnd
        context.coordinator.onSingleFingerTap = onSingleFingerTap
        context.coordinator.onPan = onPan
        context.coordinator.onPinch = onPinch
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPan: (CGSize, CGSize, TwoFingerPanPhase) -> Void
        var onPinch: (CGFloat, CGPoint, CGSize, TwoFingerPanPhase) -> Void
        var onSingleFingerDrag: ((CGPoint, CGSize) -> Void)?
        var onSingleFingerDragEnd: (() -> Void)?
        var onSingleFingerTap: ((CGPoint, CGSize) -> Void)?
        weak var hostView: UIView?
        private var isPanActive = false
        private var isPinchActive = false
        private var suppressPanUntilEnd = false

        init(
            onPan: @escaping (CGSize, CGSize, TwoFingerPanPhase) -> Void,
            onPinch: @escaping (CGFloat, CGPoint, CGSize, TwoFingerPanPhase) -> Void,
            onSingleFingerDrag: ((CGPoint, CGSize) -> Void)?,
            onSingleFingerDragEnd: (() -> Void)?,
            onSingleFingerTap: ((CGPoint, CGSize) -> Void)?
        ) {
            self.onPan = onPan
            self.onPinch = onPinch
            self.onSingleFingerDrag = onSingleFingerDrag
            self.onSingleFingerDragEnd = onSingleFingerDragEnd
            self.onSingleFingerTap = onSingleFingerTap
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = hostView else { return }

            let translation = recognizer.translation(in: view)
            let translationSize = CGSize(width: translation.x, height: translation.y)
            let canvasSize = view.bounds.size

            let phase: TwoFingerPanPhase
            switch recognizer.state {
            case .began: phase = .began
            case .changed: phase = .changed
            case .ended: phase = .ended
            case .cancelled, .failed: phase = .cancelled
            default: return
            }

            if phase == .began {
                isPanActive = true
                if isPinchActive {
                    suppressPanUntilEnd = true
                }
            }
            if !isPinchActive && !suppressPanUntilEnd {
                onPan(translationSize, canvasSize, phase)
            }
            if phase == .ended || phase == .cancelled {
                isPanActive = false
                suppressPanUntilEnd = false
            }
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let view = hostView else { return }

            let phase: TwoFingerPanPhase
            switch recognizer.state {
            case .began: phase = .began
            case .changed: phase = .changed
            case .ended: phase = .ended
            case .cancelled, .failed: phase = .cancelled
            default: return
            }

            if phase == .began {
                isPinchActive = true
                if isPanActive {
                    suppressPanUntilEnd = true
                }
            }
            onPinch(recognizer.scale, recognizer.location(in: view), view.bounds.size, phase)
            if phase == .ended || phase == .cancelled {
                isPinchActive = false
                if !isPanActive {
                    suppressPanUntilEnd = false
                }
            }
        }

        @objc func handleSingleFingerPan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = hostView else { return }

            switch recognizer.state {
            case .began, .changed:
                guard let onSingleFingerDrag else { return }
                let location = recognizer.location(in: view)
                onSingleFingerDrag(location, view.bounds.size)
            case .ended:
                onSingleFingerDragEnd?()
            default:
                break
            }
        }

        @objc func handleSingleFingerTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = hostView else { return }
            guard recognizer.state == .ended else { return }
            guard let onSingleFingerTap else { return }
            let location = recognizer.location(in: view)
            onSingleFingerTap(location, view.bounds.size)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            true
        }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
