// 監査用CLI。本番のSwift関数をそのまま呼び、float32のバイナリで入出力する。
import CoreImage
import Foundation
import ImageIO
import simd
import SwiftUI

// アセットカタログから生成されるシンボルの代用(表示専用で、計算には使わない)。
extension ShapeStyle where Self == Color { static var launchBackground: Color { .black } }

let a = CommandLine.arguments
func readF(_ p: String) -> [Float] {
    let d = try! Data(contentsOf: URL(fileURLWithPath: p))
    return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}
func readD(_ p: String) -> [Double] {
    let d = try! Data(contentsOf: URL(fileURLWithPath: p))
    return d.withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
}
func writeF(_ v: [Float], _ p: String) {
    try! v.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: p))
}
let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
let ctx = CIContext(options: [.cacheIntermediates: false])
func ci(_ rgba: ArraySlice<Float>, _ w: Int, _ h: Int) -> CIImage {
    CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
        size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space)
}
func out(_ i: CIImage, _ r: CGRect) -> [Float] {
    var v = [Float](repeating: 0, count: Int(r.width * r.height) * 4)
    ctx.render(i, toBitmap: &v, rowBytes: Int(r.width) * 16, bounds: r, format: .RGBAf, colorSpace: space)
    return v
}
let modes: [String: StackMode] = Dictionary(uniqueKeysWithValues: StackMode.allCases.map { ($0.rawValue, $0) })
func matches(_ d: [Double]) -> [StarAlignment.Match] {
    stride(from: 0, to: d.count, by: 4).map {
        .init(reference: CGPoint(x: d[$0], y: d[$0 + 1]), moving: CGPoint(x: d[$0 + 2], y: d[$0 + 3])) }
}
let samplings: [String: StarProtection.Sampling] = [
    "automatic": StarProtection().sampling, "bilinear": .bilinear, "bicubic": .bicubic, "lanczos3": .lanczos3, "lanczos4": .lanczos4,
    "drizzle2": .drizzle2, "drizzle3": .drizzle3]

switch a[1] {
case "combine":  // modes(comma) N W H k p in outPrefix workers [weights]
    let (n, w, h) = (Int(a[3])!, Int(a[4])!, Int(a[5])!)
    let data = readF(a[8])
    let images = (0..<n).map { ci(data[($0 * w * h * 4)..<(($0 + 1) * w * h * 4)], w, h) }
    let weights = a.count > 11 ? a[11].split(separator: ",").map { Float($0)! } : Array(repeating: 1, count: n)
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    for m in a[2].split(separator: ",") {
        let t = DispatchTime.now()
        let image = StackPixelCombiner.combine(images, weights: weights, mode: modes[String(m)]!,
            percentile: Double(a[7])!, sigma: Double(a[6])!,
            rejection: StackRejectionParameters(linearFitFactor: Double(a[6])!),
            encodedStep: a.count > 12 ? Double(a[12])! : 0, extent: r, context: ctx,
            workerLimit: a[10] == "0" ? nil : Int(a[10])!)!
        let s = Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9
        writeF(out(image, r), a[9] + String(m) + ".f32")
        print("\(m) \(s)")
    }
case "normalize":  // N W H in out
    let (n, w, h) = (Int(a[2])!, Int(a[3])!, Int(a[4])!)
    let data = readF(a[5])
    let images = (0..<n).map { ci(data[($0 * w * h * 4)..<(($0 + 1) * w * h * 4)], w, h) }
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    let v = StackBackgroundNormalizer.normalize(images, mask: nil, extent: r, context: ctx)!
    writeF(v.flatMap { out($0, r) }, a[6])
    print(StackNoiseWeights.inverseVariance(of: images, mask: nil, extent: r, context: ctx).map { "\($0)" }.joined(separator: ","))
case "rawscales":  // files... (実写で推定した透過率の倍率)
    let images = a[2...].map { StackImage(data: try! Data(contentsOf: URL(fileURLWithPath: $0)), fileName: $0)! }
    let p = try! await ImageStackProcessor.makeAlignmentPreview(from: images, groundBrushMask: [], brushMaskResolution: 8)
    let t = DispatchTime.now()
    let scales = p.estimates.enumerated().map { i, e in e.map { StarPhotometry.scale(reference: images[0].stackingCIImage, moving: images[i + 1].stackingCIImage, matches: $0.matches, context: ctx) } ?? .nan }
    print("倍率 \(scales) 1枚あたり \(Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9 / Double(scales.count))秒")
case "warp":  // W H in matches samplings(comma) outPrefix reduceDistortion(0/1)
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    var image = ci(readF(a[4])[...], w, h)
    // 任意: アプリの読込結果と同じ「ガンマ符号化された16bit CGImage」にしてから変形する。
    if a.count > 9, a[9] != "linear" {
        image = CIImage(cgImage: ctx.createCGImage(image, from: r, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
        // 改善案の確認: 変形の前に線形の中間画像へ描画する。
        if a[9] == "srgb-linearized" { image = ci(out(image, r)[...], w, h) }
    }
    let al = StarAlignment.refineGlobally(matches(readD(a[5])), coarse: .identity, extent: r)!
    print("model \(al.model) p90 \(al.validationP90)")
    for s in a[6].split(separator: ",") {
        let m = samplings[String(s)]!
        let o = StackResampler.warp(image, alignment: al, extent: r, sampling: m)!
        let rr = r.applying(CGAffineTransform(scaleX: m.scale, y: m.scale))
        let t = DispatchTime.now()
        let v = out(o, rr)
        print("\(s) \(Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9)")
        writeF(v, a[7] + String(s) + ".f32")
    }
case "centroid":  // W H in seeds(double xy) radius
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    let s = readD(a[5])
    let pts = stride(from: 0, to: s.count, by: 2).map { CGPoint(x: s[$0], y: s[$0 + 1]) }
    for p in StarCentroid.measure(in: ci(readF(a[4])[...], w, h), near: pts, searchRadius: Double(a[6])!, context: ctx) {
        print(p.map { "\($0.x) \($0.y)" } ?? "nan nan")
    }
case "align":  // W H matches [solver]
    let r = CGRect(x: 0, y: 0, width: Double(a[2])!, height: Double(a[3])!)
    let m = matches(readD(a[4]))
    let solver: AlignmentLeastSquaresSolver = a.count > 5 && a[5] == "svd" ? .svd : a.count > 5 && a[5] == "normal" ? .normalEquations : .qr
    guard let al = StarAlignment.refineGlobally(m, coarse: .identity, extent: r, solver: solver) else { print("nil"); break }
    let lens = StarAlignment.estimateDistortion([al], extent: r)
    let al2 = lens.map { al.corrected(for: $0, extent: r, solver: solver) } ?? al
    func after(_ x: StarAlignment) -> String { let e = m.map { p -> Double in let q = x.project(p.moving); return hypot(q.x - p.reference.x, q.y - p.reference.y) }.sorted(); return String(format: "P90 %.3f max %.2f", e[e.count * 9 / 10], e.last!) }
    let e = m.map { p -> Double in let q = al.project(p.moving); return hypot(q.x - p.reference.x, q.y - p.reference.y) }.sorted()
    let k = "\(lens?.coefficient ?? 0) | 全対応: 補正前 \(after(al)) 補正後 \(after(al2))"
    print("\(al.model) inliers \(al.matches.count)/\(m.count) p90 \(al.validationP90) med \(e[e.count / 2]) max \(e.last!) k \(k)")
case "register":  // W H ref(float xy) mov
    func st(_ p: String) -> [StarPoint] { let v = readD(p); return stride(from: 0, to: v.count, by: 2).map { StarPoint(x: Float(v[$0]), y: Float(v[$0 + 1]), brightness: 1) } }
    let tol = Float(2 * max(Double(a[2])!, Double(a[3])!) / 1024)
    let e = StarRegistration(reference: st(a[4]), tolerance: tol).estimate(moving: st(a[5]))
    print(e.map { "matches \($0.matches.count) rms \($0.rmsError) matrix \($0.matrix)" } ?? "nil")
    if a.count > 6 {  // 反復回数を渡すと、照合1回あたりの時間も出す
        let n = Int(a[6])!, r = StarRegistration(reference: st(a[4]), tolerance: tol), m = st(a[5]), t = DispatchTime.now()
        for _ in 0..<n { _ = r.estimate(moving: m) }
        print("時間 \(Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e6 / Double(n))ms")
    }
case "detect":  // W H in
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    for s in ImageStackProcessor.detectStars(in: ci(readF(a[4])[...], w, h), maskPixels: nil, scale: 1, bounds: r, context: ctx, maximumCount: 100000) { print(s.x, s.y, s.brightness) }
case "quality":  // W H in seeds
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    let s = readD(a[5])
    let pts = stride(from: 0, to: s.count, by: 2).map { CGPoint(x: s[$0], y: s[$0 + 1]) }
    print(StackFrameQuality.measure(ci(readF(a[4])[...], w, h), at: pts, context: ctx).map { "\($0)" } ?? "nil")
case "blanshan":  // W H in target curve clip
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    var half = Data(count: w * h * 8)
    half.withUnsafeMutableBytes { ctx.render(ci(readF(a[4])[...], w, h), toBitmap: $0.baseAddress!, rowBytes: w * 8, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAh, colorSpace: space) }
    let l = LinearStackImage(width: w, height: h, pixels: half)!
    var p = StretchParameters()
    p.blanshanTargetBackground = Double(a[5])!; p.blanshanCurve = Double(a[6])!; p.blanshanClip = Double(a[7])!
    let s = try! ImageStretchProcessor.channelStatistics(l)
    let m = s[0]
    let trueMedian = Float(a[8])!
    let o = ImageStretchProcessor.blanshanTransfer(trueMedian, channelMedian: m.median, channelDeviation: m.medianAbsoluteDeviation, parameters: p)
    print("median \(m.median) mad \(m.medianAbsoluteDeviation) f(median) \(o)")
case "filter":  // method side in out
    let side = Int(a[3])!
    let m = SharpeningMethod.allCases.first { "\($0)" == a[2] }!
    writeF(try! SharpeningProcessor.filter(readF(a[4]), method: m, side: side, spectrum: nil), a[5])
case "chroma":  // W H in stars(double xy, 左上原点の0〜1) out  (RGB位置合わせを16bit画像に適用)
    let (w, h) = (Int(a[2])!, Int(a[3])!)
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    let source = StackImage(cgImage: ctx.createCGImage(ci(readF(a[4])[...], w, h), from: r, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
    let s = readD(a[5])
    let stars = stride(from: 0, to: s.count, by: 2).map { CGPoint(x: s[$0], y: s[$0 + 1]) }
    let o = try! await SharpeningProcessor.apply([.rgbRegistration], to: source, stars: stars)
    writeF(out(CIImage(cgImage: o.cgImage), r), a[6])
case "raw":  // file outPrefix  (アプリの読込経路 と CIRAWFilterの線形設定を比較)
    let url = URL(fileURLWithPath: a[2])
    let d = try! Data(contentsOf: url)
    let im = StackImage(data: d, fileName: url.lastPathComponent)!
    print("app: \(im.cgImage.width)x\(im.cgImage.height) bpc \(im.cgImage.bitsPerComponent) bitmapInfo \(im.cgImage.bitmapInfo.rawValue) space \(im.cgImage.colorSpace?.name as String? ?? "-")")
    let f = CIRAWFilter(imageData: d, identifierHint: "com.sony.arw-raw-image")!
    print("CIRAWFilter default: boost \(f.boostAmount) shadow \(f.boostShadowAmount) baseline \(f.baselineExposure) exposure \(f.exposure) contrast \(f.contrastAmount) gamut \(f.isGamutMappingEnabled) lumNR \(f.luminanceNoiseReductionAmount) colNR \(f.colorNoiseReductionAmount) sharp \(f.sharpnessAmount) moire \(f.moireReductionAmount) detail \(f.detailAmount) localTone \(f.localToneMapAmount) lens \(f.isLensCorrectionEnabled) edr \(f.extendedDynamicRangeAmount)")
    func small(_ i: CIImage) -> [Float] {
        let e = i.extent
        let t = i.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        return out(t, CGRect(x: 1000, y: 1000, width: 1024, height: 1024)) + out(t, CGRect(x: 4000, y: 2500, width: 1024, height: 1024))
    }
    writeF(small(CIImage(cgImage: im.cgImage)), a[3] + "app.f32")
    writeF(small(f.outputImage!), a[3] + "def.f32")
    f.boostAmount = 0; f.boostShadowAmount = 0; f.contrastAmount = 0; f.isGamutMappingEnabled = false
    f.localToneMapAmount = 0; f.luminanceNoiseReductionAmount = 0; f.colorNoiseReductionAmount = 0
    f.sharpnessAmount = 0; f.detailAmount = 0; f.moireReductionAmount = 0; f.baselineExposure = 0
    writeF(small(f.outputImage!), a[3] + "lin.f32")
case "full":  // N W H in out skyMode sampling sigma weighting(none/psf) reduceDistortion [outHalfScale]
    let (n, w, h) = (Int(a[2])!, Int(a[3])!, Int(a[4])!)
    let data = readF(a[5])
    let r = CGRect(x: 0, y: 0, width: w, height: h)
    let images = (0..<n).map { StackImage(cgImage: ctx.createCGImage(ci(data[($0 * w * h * 4)..<(($0 + 1) * w * h * 4)], w, h), from: r, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!) }
    var sp = StarProtection()
    sp.sampling = samplings[a[8]]!
    if a[10] == "psf" { sp.weighting = .psfSignal }
    sp.reduceDistortion = a[11] == "1"
    let t = DispatchTime.now()
    guard let v = try! ImageStackProcessor.buildStackedImage(from: images, skyMode: modes[a[7]]!, groundMode: .mean,
        blendPolicy: .hardMask, percentile: 0.5, sigmaClipSigma: Double(a[9])!, weightedStarBoost: 1, featherRadius: 0.01,
        exposureCompensation: 0, preserveForeground: false, detectedStars: [], groundBrushMask: [], brushMaskResolution: 0,
        starProtection: sp) else { print("nil"); break }
    print("included \(v.includedFrameCount) of \(n) seconds \(Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9) displayBits \(v.image.cgImage.bitsPerComponent)")
    writeF(out(v.linearImage.ciImage, CGRect(x: 0, y: 0, width: v.linearImage.width, height: v.linearImage.height)), a[6])
case "frames":  // N W H in (コマごとの位置合わせの採否)
    let (n, w, h) = (Int(a[2])!, Int(a[3])!, Int(a[4])!)
    let data = readF(a[5]), r = CGRect(x: 0, y: 0, width: w, height: h)
    let images = (0..<n).map { StackImage(cgImage: ctx.createCGImage(ci(data[($0 * w * h * 4)..<(($0 + 1) * w * h * 4)], w, h), from: r, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!) }
    let p = try! await ImageStackProcessor.makeAlignmentPreview(from: images, groundBrushMask: [], brushMaskResolution: 8)
    print(p.estimates.map { $0.map { "\($0.matches.count)/\(String(format: "%.2f", $0.validationP90))" } ?? "-" }.joined(separator: " "))
case "rawquality":  // files... (実写の対応星で測ったフレーム品質)
    let images = a[2...].map { StackImage(data: try! Data(contentsOf: URL(fileURLWithPath: $0)), fileName: $0)! }
    let p = try! await ImageStackProcessor.makeAlignmentPreview(from: images, groundBrushMask: [], brushMaskResolution: 8)
    for (i, e) in p.estimates.enumerated() {
        guard let e else { print("-"); continue }
        print(i + 1, "対応星 \(e.matches.count)", StackFrameQuality.measure(images[i + 1].stackingCIImage, at: e.matches.map(\.moving), context: ctx).map { "FWHM \($0.fwhm) HFD \($0.hfd) 真円度 \($0.roundness) SNR \($0.snr) PSF \($0.concentration) 測定 \($0.count)" } ?? "nil")
    }
case "rawstack":  // N files... (実写RAWの全工程の時間)
    let n = Int(a[2])!
    let images = a[3..<(3 + n)].map { StackImage(data: try! Data(contentsOf: URL(fileURLWithPath: $0)), fileName: $0)! }
    let t = DispatchTime.now()
    let v = try! ImageStackProcessor.buildStackedImage(from: images, skyMode: .sigmaClipMean, groundMode: .mean,
        blendPolicy: .hardMask, percentile: 0.5, sigmaClipSigma: 2.5, weightedStarBoost: 1, featherRadius: 0.01,
        exposureCompensation: 0, preserveForeground: false, detectedStars: [], groundBrushMask: [], brushMaskResolution: 0)
    print(v.map { "included \($0.includedFrameCount) of \(n)" } ?? "nil", Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9)
case "rawdistort":  // files... (実写の対応星で歪曲モデルを比べる。対応星は半分ずつ推定と検証に使われる)
    let images = a[2...].map { StackImage(data: try! Data(contentsOf: URL(fileURLWithPath: $0)), fileName: $0)! }
    let p = try! await ImageStackProcessor.makeAlignmentPreview(from: images, groundBrushMask: [], brushMaskResolution: 8)
    let t = DispatchTime.now()
    let lens = StarAlignment.estimateDistortion(p.estimates.compactMap { $0 }, extent: p.extent)
    print("k \(lens?.coefficient as Any) 推定時間 \(Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9)")
    for (i, e) in p.estimates.enumerated() {
        guard let e else { print(i + 1, "nil"); continue }
        let c = lens.map { e.corrected(for: $0, extent: p.extent, solver: .qr) } ?? e
        print(i + 1, e.model, "matches \(e.matches.count) rms \(e.rmsError) → \(c.rmsError)")
    }
default: fatalError("unknown command")
}
