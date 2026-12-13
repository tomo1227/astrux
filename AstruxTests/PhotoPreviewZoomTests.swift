import CoreGraphics
import Testing

@testable import Astrux

struct PhotoPreviewZoomTests {
    @Test func pinchKeepsTheStartingAnchorInPlace() {
        let canvasSize = CGSize(width: 400, height: 300)
        let anchor = CGPoint(x: 0.25, y: 0.75)
        let startingOffset = CGSize(width: 20, height: -10)

        let offset = PhotoPreviewZoom.offsetAfterPinch(
            startingOffset: startingOffset,
            startScale: 2,
            endScale: 4,
            normalizedAnchor: anchor,
            canvasSize: canvasSize
        )

        #expect(offset == CGSize(width: 140, height: -95))
    }

    @Test func pinchIncludesMidpointMovement() {
        let offset = PhotoPreviewZoom.offsetAfterPinch(
            startingOffset: .zero,
            startScale: 1,
            endScale: 2,
            normalizedAnchor: CGPoint(x: 0.25, y: 0.75),
            anchorMovement: CGSize(width: 12, height: -8),
            canvasSize: CGSize(width: 400, height: 300)
        )

        #expect(offset == CGSize(width: 112, height: -83))
    }
}
