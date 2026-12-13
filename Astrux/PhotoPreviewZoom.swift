import CoreGraphics

nonisolated enum PhotoPreviewZoom {
    static let maximumScale: CGFloat = 32

    static func offsetAfterPinch(
        startingOffset: CGSize,
        startScale: CGFloat,
        endScale: CGFloat,
        normalizedAnchor: CGPoint,
        anchorMovement: CGSize = .zero,
        canvasSize: CGSize
    ) -> CGSize {
        guard startScale > 0 else { return startingOffset }

        let scaleRatio = endScale / startScale
        let anchorFromCenter = CGPoint(
            x: canvasSize.width * (normalizedAnchor.x - 0.5),
            y: canvasSize.height * (normalizedAnchor.y - 0.5)
        )
        return CGSize(
            width: startingOffset.width * scaleRatio + (1 - scaleRatio) * anchorFromCenter.x + anchorMovement.width,
            height: startingOffset.height * scaleRatio + (1 - scaleRatio) * anchorFromCenter.y + anchorMovement.height
        )
    }
}
