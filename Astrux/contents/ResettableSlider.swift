import SwiftUI

#if os(iOS)
import UIKit
#endif

struct ResettableSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let defaultValue: Double

    @ViewBuilder
    var body: some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            IPhoneResettableSlider(value: $value, range: range, step: step, defaultValue: defaultValue)
                .frame(height: 31)
                .accessibilityAction(named: Text("既定値に戻す")) { value = defaultValue }
        } else {
            standardSlider
        }
        #else
        standardSlider
        #endif
    }

    @ViewBuilder
    private var standardSlider: some View {
        if let step {
            Slider(value: $value, in: range, step: step)
                .resetSliderOnDoubleClick($value, to: defaultValue)
        } else {
            Slider(value: $value, in: range)
                .resetSliderOnDoubleClick($value, to: defaultValue)
        }
    }
}

#if os(iOS)
private struct IPhoneResettableSlider: UIViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let defaultValue: Double

    func makeCoordinator() -> Coordinator {
        Coordinator(value: $value, range: range, step: step, defaultValue: defaultValue)
    }

    func makeUIView(context: Context) -> SteppedSlider {
        let slider = SteppedSlider()
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.reset))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = context.coordinator
        slider.addGestureRecognizer(doubleTap)
        return slider
    }

    func updateUIView(_ slider: SteppedSlider, context: Context) {
        context.coordinator.value = $value
        context.coordinator.range = range
        context.coordinator.step = step
        context.coordinator.defaultValue = defaultValue
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(value)
        slider.isEnabled = isEnabled
        slider.accessibilityStep = step.map(Float.init)
    }

    final class SteppedSlider: UISlider {
        var accessibilityStep: Float?

        override func accessibilityIncrement() {
            guard let accessibilityStep else { return super.accessibilityIncrement() }
            value = min(value + accessibilityStep, maximumValue)
            sendActions(for: .valueChanged)
        }

        override func accessibilityDecrement() {
            guard let accessibilityStep else { return super.accessibilityDecrement() }
            value = max(value - accessibilityStep, minimumValue)
            sendActions(for: .valueChanged)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var value: Binding<Double>
        var range: ClosedRange<Double>
        var step: Double?
        var defaultValue: Double

        init(value: Binding<Double>, range: ClosedRange<Double>, step: Double?, defaultValue: Double) {
            self.value = value
            self.range = range
            self.step = step
            self.defaultValue = defaultValue
        }

        @objc func valueChanged(_ slider: UISlider) {
            let rawValue = Double(slider.value)
            let adjusted =
                step.map { range.lowerBound + ((rawValue - range.lowerBound) / $0).rounded() * $0 } ?? rawValue
            let clamped = min(max(adjusted, range.lowerBound), range.upperBound)
            value.wrappedValue = clamped
            slider.value = Float(clamped)
        }

        @objc func reset() {
            value.wrappedValue = defaultValue
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
#endif
