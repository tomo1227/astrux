"""A18: 修正を1つずつ元の誤りに戻し、対応するテストが失敗することを確かめる。

使い方: python3 mutations.py <作業ディレクトリ>
リポジトリをコピーしてから書き換えるので、本体は変更しない。誤りは互いに別のテストを狙うため、1回のビルドにまとめる。
"""
import pathlib, re, subprocess, sys
root = pathlib.Path(__file__).resolve().parents[3]; work = pathlib.Path(sys.argv[1]).resolve() / "mutated"
P = "Astrux/processing/"
# 指摘, ファイル, 修正後のコード, 元の誤り, 失敗するはずのテスト
M = [
    ("A01", P + "StarAlignment.swift", "let image = image.insertingIntermediate(cache: false)", "let image = image", "movingAnEncodedStarKeepsItsLight"),
    ("A02", "Astrux/StackImage.swift", "        filter.boostAmount = 0\n", "", "stacksRawValuesInProportionToSensorLevels"),
    ("A03", P + "StarAlignment.swift", "distortion.distort(mapping.project(distortion.undistort(point)))", "distortion.distort(mapping.project(point))", "estimatesTheCoefficientSharedByBothPhotos"),
    ("A04色", P + "StackBackgroundNormalizer.swift", "differences.map { StackPixelCombiner.quantile($0.sorted(), percentile: 0.5) })", "differences.map { _ in StackPixelCombiner.quantile(differences[1].sorted(), percentile: 0.5) })", "matchesEachColorChannelToTheBase"),
    ("A04透過率", P + "StarPhotometry.swift", "        return median\n", "        return 1\n", "keepsColorAndStarLightThroughDriftAndHaze"),
    ("A05", P + "OutputDepth.swift", "guard let availableBytes else { return .sixteen }", "guard let availableBytes else { return .eight }", "stackKeepsTonesFinerThanEightBits"),
    ("A05書き出し", "Astrux/PSDExporter.swift", "cgImage.bitsPerComponent > 8 ? 2 : 1", "1", "exportsKeepSixteenBits"),
    ("A06", P + "StackRejectionGuide.swift", "!rejectsOneOutlier(mode, frameCount: frameCount", "rejectsOneOutlier(mode, frameCount: frameCount", "warnsOnlyWhenTheMethodCannotWorkAndNamesOnesThatCan"),
    ("A07", P + "StackPixelCombiner.swift", "let lower = 0.25 * Float(sorted.count)\n        let upper = 0.75 *", "let lower = 0.15 * Float(sorted.count)\n        let upper = 0.65 *", "horizonPoliciesClipBeforeAveragingTheMiddleHalfOfRanks"),
    ("A08", P + "StarProtection.swift", "var sampling: Sampling = .bicubic", "var sampling: Sampling = .bilinear", "defaultSamplingKeepsStarsNarrow"),
    ("A09", P + "StackNoiseWeights.swift", "return 1 / (scaled * scaled)", "return 1 / scaled", "weightsPhotosByTheInverseOfTheirNoiseVariance"),
    ("A10", P + "StackRejection.swift", "low: center - radius, high: center + radius)\n        return kept.isEmpty ? Float(center)", "low: center - radius, high: center + radius / 2)\n        return kept.isEmpty ? Float(center)", "integratesUsingTheSelectedSirilInspiredPolicy"),
    ("A11", P + "StackRejectionParameters.swift", "var linearFitFactor = 5.0", "var linearFitFactor = 2.5", "linearFitClippingKeepsMostCleanSamples"),
    ("A12", P + "ImageNoise.swift", "        pixel = deviation(differences) / Float(2).squareRoot()\n", "        pixel = 0.03\n", "laterDenoisingUsesTheNoiseLeftByEarlierDenoising"),
    ("A13", P + "ImageStretchProcessor.swift", "max(0, (channelMedian - blackPoint) / range)", "max(0, channelMedian - blackPoint)", "blanshanMovesTheBackgroundToTheTarget"),
    ("A14", P + "ImageStretchProcessor.swift", "Int(Swift.Float16(min(max(value, 0), 1)).magnitude.bitPattern)", "Int(Swift.Float16((min(max(value, 0), 1) * 4095).rounded(.down) / 4095).bitPattern)", "measuresTheNoiseOfDarkStacks"),
    ("A15", P + "ChromaticRegistration.swift", "return max(abs(correction.x), abs(correction.y)) <= 1 ? shift : nil", "return max(abs(correction.x), abs(correction.y)) <= 1 ? shift.rounded(.toNearestOrAwayFromZero) : nil", "registersColorChannelsUsingSelectedStars"),
    ("A17", P + "StackPixelCombiner.swift", "tileOutput[offset] = rgb.x * alpha\n", "tileOutput[offset] = rgb.x * alpha + 1e-6 * Float(worker)\n", "workerCountDoesNotChangeASingleBit"),
    ("A19", P + "ImageStretchProcessor.swift", "blanshanTargetBackground = encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)", "blanshanTargetBackground = encoded", "backgroundAppearsAtTheDisplayedLevel"),
    ("A20", P + "StarAlignment.swift", "isMildDeformation(within: extent) || isCameraRotation(within: extent)", "isMildDeformation(within: extent)", "acceptsLongSkyRotationOfAFixedCamera"),
    ("A21", P + "StackFrameQuality.swift", "luminance.map { $0 - background }, side: side", "luminance.map { $0 - background > 2 * noise ? $0 - background : 0 }, side: side", "starShapeDoesNotDependOnBrightness"),
    ("A22", P + "LinearStackImage.swift", "guard let availableBytes else { return .full }", "guard let availableBytes else { return .half }", "linearPixelsFallBackToHalfPrecisionOnlyWhenMemoryIsShort"),
    ("A23", P + "StackRejection.swift", "guard encodedStep > 0 else { return 0 }", "guard encodedStep > 1 else { return 0 }", "keepsNeighboringTonesOfEightBitPhotos"),
    ("A24", P + "StackPixelCombiner.swift", "/ Float(values.count - 1)", "/ Float(values.count)", "sigmaMethodsShareOneDefinitionOfTheDeviation"),
    ("A25", P + "StackResamplingKernel.metal", "return mix(value, max(value, low), clamp((contrast - 4.0f) / 4.0f, 0.0f, 1.0f));", "return value;", "resamplingLeavesNoDarkRingAroundStars"),
]
subprocess.run(["rsync", "-a", "--delete", *(f"--exclude={x}" for x in ("/.git", "/.build", "/output", "/apm_modules", "/rust", "/tools")), f"{root}/", f"{work}/"], check=True)
for name, path, fixed, wrong, _ in M:
    f = work / path; s = f.read_text(); assert s.count(fixed) == 1, (name, s.count(fixed)); f.write_text(s.replace(fixed, wrong))
suites = sorted({re.findall(r"^(?:final class|struct) (\w+Tests)\b", s[:s.index("func " + t)], re.M)[-1] for *_, t in M for s in [next(f.read_text() for f in (work / "AstruxTests").glob("*.swift") if "func " + t in f.read_text())]})
r = subprocess.run(["xcodebuild", "-project", "Astrux.xcodeproj", "-scheme", "Astrux", "-destination", "platform=macOS", "-derivedDataPath", str(work / ".build"), "CODE_SIGN_IDENTITY=-", *(f"-only-testing:AstruxTests/{s}" for s in suites if s != "StackRegistrationTests"), *(f"-only-testing:AstruxTests/StackRegistrationTests/{t}(focal:minutes:)" for *_, t in M if t.startswith("acceptsLong")), "test"], cwd=work, capture_output=True, text=True)
assert "Test run with" in r.stdout, r.stdout[-3000:]
failed = set(re.findall(r"✘ Test (\w+)\(", r.stdout)); missed = [m for m in M if m[4] not in failed]
for m in M: print(m[0], "検出" if m[4] in failed else "見逃し", m[4])
print(f"{len(M) - len(missed)}/{len(M)}件を検出"); sys.exit(bool(missed))
