import AppKit
import CoreImage
import Foundation

let inputURL = URL(fileURLWithPath: "./aaa.ARW")
let outputURL = URL(fileURLWithPath: "./output.jpg")

guard FileManager.default.fileExists(atPath: inputURL.path) else {
    print("入力ファイルが見つかりません: \(inputURL.path)")
    exit(1)
}

guard let rawFilter = CIRAWFilter(imageURL: inputURL) else {
    print("RAW画像を開けません: \(inputURL.lastPathComponent)")
    exit(1)
}

rawFilter.exposure = 0
rawFilter.boostAmount = 0

guard let ciImage = rawFilter.outputImage else {
    print("RAW画像の現像に失敗しました")
    exit(1)
}

let context = CIContext()

guard
    let cgImage = context.createCGImage(
        ciImage,
        from: ciImage.extent
    )
else {
    print("CGImage生成失敗")
    exit(1)
}

let bitmap = NSBitmapImageRep(cgImage: cgImage)

guard
    let png = bitmap.representation(
        using: .jpeg,
        properties: [.compressionFactor: 1.0]
    )
else {
    print("JPEG変換失敗")
    exit(1)
}

do {
    try png.write(to: outputURL)
} catch {
    print("JPEG書き込み失敗: \(error.localizedDescription)")
    exit(1)
}

print("Saved \(outputURL.path)")
