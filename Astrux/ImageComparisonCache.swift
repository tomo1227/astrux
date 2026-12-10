#if os(macOS)
import CoreGraphics
import ImageIO
#else
import UIKit
#endif

nonisolated struct ImageComparisonKey: Hashable {
    private let before: ImageIdentity
    private let after: ImageIdentity

    init(before: StackImage, after: StackImage) {
        self.before = ImageIdentity(before)
        self.after = ImageIdentity(after)
    }

    var hasLiveImages: Bool {
        before.object != nil && after.object != nil
    }

    private struct ImageIdentity: Hashable {
        weak var object: AnyObject?
        let identifier: ObjectIdentifier
        let orientation: Int

        init(_ image: StackImage) {
            #if os(macOS)
            let object = image.cgImage
            orientation = Int(image.orientation.rawValue)
            #else
            let object = image
            orientation = image.imageOrientation.rawValue
            #endif
            self.object = object
            identifier = ObjectIdentifier(object)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identifier == rhs.identifier && lhs.orientation == rhs.orientation
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(identifier)
            hasher.combine(orientation)
        }
    }
}

@MainActor
final class ImageComparisonCache<Value> {
    private var entry: (key: ImageComparisonKey, value: Value)?

    func value(
        for key: ImageComparisonKey,
        shouldCache: (Value) -> Bool = { _ in true },
        generate: () async -> Value?
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let entry, entry.key.hasLiveImages, entry.key == key {
            return entry.value
        }

        entry = nil
        guard let value = await generate(), !Task.isCancelled else { return nil }
        if key.hasLiveImages, shouldCache(value) {
            entry = (key, value)
        }
        return value
    }
}
