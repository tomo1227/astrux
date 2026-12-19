#if os(macOS)
import SwiftUI

struct StackMemoryCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("スタック") {
            Button("メモリ設定...") {
                openWindow(id: "stack-memory-settings")
            }
        }
    }
}

struct StackMemorySettingsView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var mode: MacStackMemorySettings.Mode
    @State private var percent: String
    @State private var gigabytes: String

    init() {
        let settings = MacStackMemorySettings.load()
        _mode = State(initialValue: settings.mode)
        _percent = State(initialValue: String(settings.percent))
        _gigabytes = State(
            initialValue: settings.gigabytes.formatted(.number.precision(.fractionLength(0...9)).grouping(.never)))
    }

    private var validatedValue: Double? {
        MacStackMemorySettings.parseValue(mode == .percent ? percent : gigabytes, mode: mode)
    }

    var body: some View {
        Form {
            Picker("メモリ上限", selection: $mode) {
                Text("利用可能メモリの割合").tag(MacStackMemorySettings.Mode.percent)
                Text("固定容量").tag(MacStackMemorySettings.Mode.fixed)
            }
            if mode == .percent {
                HStack {
                    TextField("割合", text: $percent)
                    Text("%")
                }
                Text("1〜100%を指定できます。初期値は50%です。")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    TextField("固定容量", text: $gigabytes)
                    Text("GiB")
                }
                Text("0.1〜1024 GiBを指定できます。")
                    .foregroundStyle(.secondary)
            }
            if validatedValue == nil {
                Text("有効な範囲の数値を入力してください。")
                    .foregroundStyle(.red)
            }
            Text("安全のため、利用可能メモリの一部を残します。入力画像やCore Imageなどのメモリは上限に含まれません。")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("キャンセル") {
                    dismissWindow(id: "stack-memory-settings")
                }
                Button("保存") {
                    if let value = validatedValue {
                        let defaults = UserDefaults.standard
                        let key =
                            mode == .percent ? MacStackMemorySettings.percentKey : MacStackMemorySettings.gigabytesKey
                        defaults.set(value, forKey: key)
                        defaults.set(mode.rawValue, forKey: MacStackMemorySettings.modeKey)
                        dismissWindow(id: "stack-memory-settings")
                    }
                }
                .disabled(validatedValue == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            let settings = MacStackMemorySettings.load()
            mode = settings.mode
            percent = String(settings.percent)
            gigabytes = settings.gigabytes.formatted(.number.precision(.fractionLength(0...9)).grouping(.never))
        }
    }
}
#endif
