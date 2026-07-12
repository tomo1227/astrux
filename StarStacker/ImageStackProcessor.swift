//
//  ImageStackProcessor.swift
//  StarStacker
//

import UIKit

struct ImageStackProcessor {
    nonisolated static func detectStarsDoG(from image: UIImage, maxDimension: Int) -> [StarPoint] {
        StarStackProcessor.detectStarsDoG(from: image, maxDimension: maxDimension)
    }

    nonisolated static func buildStackedImage(
        from uiImages: [UIImage],
        referenceIndex: Int,
        skyMode: StackMode,
        groundMode: StackMode,
        blendPolicy: BlendPolicy,
        percentile: Double,
        sigmaClipSigma: Double,
        weightedStarBoost: Double,
        featherRadius: Double,
        exposureCompensation: Double,
        preserveForeground: Bool,
        selectedDetectedStars: [DetectedStarState],
        groundBrushMask: [UInt8],
        brushMaskResolution: Int
    ) -> UIImage? {
        StarStackProcessor.buildStackedImage(
            from: uiImages,
            referenceIndex: referenceIndex,
            skyMode: skyMode,
            groundMode: groundMode,
            blendPolicy: blendPolicy,
            percentile: percentile,
            sigmaClipSigma: sigmaClipSigma,
            weightedStarBoost: weightedStarBoost,
            featherRadius: featherRadius,
            exposureCompensation: exposureCompensation,
            preserveForeground: preserveForeground,
            selectedDetectedStars: selectedDetectedStars,
            groundBrushMask: groundBrushMask,
            brushMaskResolution: brushMaskResolution
        )
    }

    nonisolated static func makeBrushOverlayImage(from mask: [UInt8], resolution: Int) -> UIImage? {
        StarStackProcessor.makeBrushOverlayImage(from: mask, resolution: resolution)
    }
}
