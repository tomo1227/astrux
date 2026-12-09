import CoreText
import OSLog
import SwiftUI

struct LaunchWordmark: View, Animatable {
    var progress: Double

    @ScaledMetric(relativeTo: .largeTitle) private var wordmarkWidth = 180.0

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        if let outline = Self.outline {
            Canvas { context, size in
                guard progress > 0 else { return }
                let scale = size.width / outline.boundingRect.width
                context.scaleBy(x: scale, y: scale)
                if progress < 1 {
                    context.clip(to: penMask)
                }
                context.fill(outline, with: .foreground)
            }
            .aspectRatio(outline.boundingRect.width / outline.boundingRect.height, contentMode: .fit)
            .frame(maxWidth: wordmarkWidth)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: Self.name))
        } else {
            Text(verbatim: Self.name)
                .font(.custom("RockSalt-Regular", size: 42, relativeTo: .largeTitle))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .opacity(progress)
        }
    }

    private var penMask: Path {
        var remaining = Self.strokeLength * progress
        var mask = Path()
        for stroke in Self.strokes {
            guard remaining > 0 else { break }
            mask.addPath(stroke.path.trimmedPath(from: 0, to: min(1, remaining / stroke.length)))
            remaining -= stroke.length
        }
        return mask.strokedPath(StrokeStyle(lineWidth: 19, lineCap: .round, lineJoin: .round))
    }

    private static let name = "Astrux"

    private static let outline: Path? = {
        guard let url = Bundle.main.url(forResource: "RockSalt-Regular", withExtension: "ttf"),
            let provider = CGDataProvider(url: url as CFURL),
            let graphicsFont = CGFont(provider)
        else {
            Logger(subsystem: "Astrux", category: "Launch").error("Could not load the Rock Salt wordmark font")
            return nil
        }

        let font = CTFontCreateWithGraphicsFont(graphicsFont, 100, nil, nil)
        let text = NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(text)
        let glyphs = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            for index in 0..<CTRunGetGlyphCount(run) {
                var glyph = CGGlyph()
                var position = CGPoint.zero
                let range = CFRange(location: index, length: 1)
                CTRunGetGlyphs(run, range, &glyph)
                CTRunGetPositions(run, range, &position)
                if let path = CTFontCreatePathForGlyph(font, glyph, nil) {
                    glyphs.addPath(path, transform: .init(translationX: position.x, y: position.y))
                }
            }
        }
        let bounds = glyphs.boundingBoxOfPath
        guard !bounds.isEmpty, !bounds.isNull else {
            Logger(subsystem: "Astrux", category: "Launch").error("Could not outline the Rock Salt wordmark")
            return nil
        }
        let scale = 360 / bounds.width
        return Path(glyphs).applying(
            CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: -bounds.minX * scale, ty: bounds.maxY * scale)
        )
    }()

    // Pen centerlines in the normalized 360-point Rock Salt outline, in drawing order.
    private static let strokes: [(path: Path, length: Double)] = [
        [
            (5, 115), (11, 102), (20, 78), (27, 51), (31, 26), (31, 5), (38, 17), (44, 41), (48, 66), (53, 88),
            (63, 103), (74, 106),
        ],
        [(4, 93), (18, 92), (36, 89), (51, 86)],
        [
            (92, 32), (82, 38), (72, 47), (67, 56), (69, 62), (80, 66), (98, 69), (105, 74), (103, 80), (94, 85),
            (82, 88),
        ],
        [(130, 43), (132, 57), (131, 71), (135, 79), (141, 75)],
        [(111, 45), (129, 42), (151, 39), (176, 34)],
        [(187, 38), (184, 48), (183, 64), (185, 79), (190, 86)],
        [
            (172, 43), (190, 36), (218, 32), (232, 33), (234, 39), (230, 48), (219, 59), (206, 69), (205, 75),
            (218, 79), (233, 77), (250, 75),
        ],
        [
            (260, 40), (255, 51), (254, 64), (257, 76), (263, 78), (274, 71), (283, 57), (289, 43), (290, 55),
            (290, 66), (294, 74), (298, 74),
        ],
        [(309, 42), (314, 51), (322, 63), (331, 70), (342, 76), (356, 76)],
        [(307, 84), (311, 77), (323, 64), (339, 46), (355, 25)],
    ].map { (coordinates: [(Double, Double)]) in
        let points = coordinates.map { CGPoint(x: $0.0, y: $0.1) }
        let length = zip(points, points.dropFirst()).reduce(0.0) { sum, pair in
            sum + hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        return (Path { $0.addLines(points) }, length)
    }

    private static let strokeLength = strokes.reduce(0) { $0 + $1.length }
}
