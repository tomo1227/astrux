import SwiftUI
import UniformTypeIdentifiers

struct SharpeningStepView: View {
    @Binding var methods: [SharpeningMethod]
    @Binding var showBeforeAfter: Bool
    let hasStack: Bool
    let applied: [SharpeningMethod]
    let isProcessing: Bool
    let canCancelProcessing: Bool
    let isCancellingProcessing: Bool
    let externalMethod: SharpeningMethod?
    let onApply: () -> Void
    let onCancelProcessing: () -> Void
    let onReset: () -> Void
    let onExport: () async throws -> Data
    let onImport: (URL) -> Void
    let onCancel: () -> Void
    let onError: (Error) -> Void

    @State private var document: SharpeningTIFF?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var preparingTIFF = false

    private let available: [SharpeningMethod] = [
        .unsharp, .atrous, .multiscaleLinear, .multiscaleMedian,
        .blurXTerminator, .cosmicClarity,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !hasStack {
                Label("スタックを実行すると鮮鋭化できます。", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else if let externalMethod {
                Text("\(externalMethod.rawValue)でTIFFを処理し、同じピクセル数のリニアTIFFを書き出して読み込んでください。")
                Button("処理用TIFFを書き出す", systemImage: "square.and.arrow.up") {
                    preparingTIFF = true
                    Task {
                        defer { preparingTIFF = false }
                        do {
                            document = SharpeningTIFF(data: try await onExport())
                            showingExporter = true
                        } catch {
                            onError(error)
                        }
                    }
                }
                .disabled(isProcessing || preparingTIFF)
                Button("処理後のTIFFを読み込んで続ける", systemImage: "square.and.arrow.down") {
                    showingImporter = true
                }
                .disabled(isProcessing || preparingTIFF)
                Button {
                    if isProcessing {
                        onCancelProcessing()
                    } else {
                        onCancel()
                    }
                } label: {
                    Label(
                        isProcessing
                            ? (canCancelProcessing ? (isCancellingProcessing ? "キャンセル中…" : "鮮鋭化を中止") : "鮮鋭化結果を保存中…")
                            : "処理を中止",
                        systemImage: isProcessing && canCancelProcessing ? "xmark" : "xmark.circle"
                    )
                }
                .tint(!isProcessing || canCancelProcessing ? .red : nil)
                .disabled(
                    isProcessing
                        ? (!canCancelProcessing || isCancellingProcessing)
                        : preparingTIFF
                )
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("上から順に画像全体に適用します。元のスタックは保持されます。")
                        .foregroundStyle(.secondary)
                    ForEach(Array(methods.enumerated()), id: \.element) { index, method in
                        HStack {
                            Text("\(index + 1). \(method.rawValue)")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("上へ：\(method.rawValue)", systemImage: "arrow.up") {
                                methods.swapAt(index, index - 1)
                            }
                            .disabled(index == 0)
                            Button("下へ：\(method.rawValue)", systemImage: "arrow.down") {
                                methods.swapAt(index, index + 1)
                            }
                            .disabled(index == methods.count - 1)
                            Button {
                                methods.remove(at: index)
                            } label: {
                                Label("削除：\(method.rawValue)", systemImage: "minus.circle")
                                    .foregroundStyle(.red)
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    Menu("方式を追加", systemImage: "plus") {
                        ForEach(available.filter { !methods.contains($0) }) { method in
                            Button(method.isExternal ? "\(method.rawValue)（外部）" : method.rawValue) {
                                methods.append(method)
                            }
                        }
                    }
                    .disabled(available.allSatisfy(methods.contains))
                }
                .disabled(isProcessing)
                Button(action: isProcessing ? onCancelProcessing : onApply) {
                    Label(
                        isProcessing
                            ? (canCancelProcessing ? (isCancellingProcessing ? "キャンセル中…" : "鮮鋭化を中止") : "鮮鋭化結果を保存中…")
                            : "処理を適用",
                        systemImage: isProcessing && canCancelProcessing ? "xmark" : "sparkles"
                    )
                    .prominentButtonForeground()
                }
                .buttonStyle(.borderedProminent)
                .tint(isProcessing && canCancelProcessing ? .red : nil)
                .disabled(isProcessing ? (!canCancelProcessing || isCancellingProcessing) : methods.isEmpty)
            }
            if !applied.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("適用済み：\(applied.map(\.rawValue).joined(separator: " → "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("処理前後を比較", isOn: $showBeforeAfter)
                    if externalMethod == nil {
                        Button("鮮鋭化前に戻す", action: onReset)
                    }
                }
                .disabled(isProcessing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fileExporter(
            isPresented: $showingExporter, document: document, contentTypes: [.tiff],
            defaultFilename: "Astrux-Linear"
        ) { result in
            document = nil
            if case .failure(let error) = result { onError(error) }
        } onCancellation: {
            document = nil
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.tiff]) { result in
            switch result {
            case .success(let url): onImport(url)
            case .failure(let error): onError(error)
            }
        }
    }
}

private nonisolated struct SharpeningTIFF: FileDocument {
    static var readableContentTypes: [UTType] { [.tiff] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
