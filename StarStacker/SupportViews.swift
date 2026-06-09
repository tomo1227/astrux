//
//  SupportViews.swift
//  StarStacker
//

import SwiftUI

struct BeforeAfterSplitView: View {
    let beforeImage: UIImage
    let afterImage: UIImage
    @Binding var split: Double

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let clampedSplit = min(max(split, 0), 1)
            let splitX = width * clampedSplit

            ZStack(alignment: .leading) {
                Image(uiImage: afterImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height)

                Image(uiImage: beforeImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: splitX)
                    }

                Rectangle()
                    .fill(.white.opacity(0.9))
                    .frame(width: 2)
                    .position(x: splitX, y: proxy.size.height / 2)
                    .shadow(radius: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let normalized = value.location.x / width
                        split = min(max(normalized, 0), 1)
                    }
            )
        }
        .aspectRatio(beforeImage.size, contentMode: .fit)
    }
}

struct GroundOverviewOverlay: View {
    let points: [Double]
    let feather: Double
    let showGround: Bool
    let showFeather: Bool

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

                if showFeather {
                    boundary
                        .stroke(.yellow.opacity(0.22), style: StrokeStyle(lineWidth: max(2, height * CGFloat(feather)), lineCap: .round, lineJoin: .round))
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

struct BrushPaintOverlay: View {
    let onPaint: (CGPoint, CGSize) -> Void
    let onPaintEnd: () -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            onPaint(value.location, proxy.size)
                        }
                        .onEnded { _ in
                            onPaintEnd()
                        }
                )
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
