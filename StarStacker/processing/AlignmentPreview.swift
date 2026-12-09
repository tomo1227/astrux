import CoreGraphics

nonisolated struct AlignmentPreview: Sendable {
    let referenceImage: CGImage
    let extent: CGRect
    let referenceStarCount: Int
    let estimates: [StarAlignment?]
}
