import SwiftUI

struct HomeView: View {
    private struct ProjectSelection: Identifiable, Hashable {
        let id: UUID
    }

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var openedProject: ProjectSelection?
    @State private var editingProject: ProjectSelection?
    @State private var showingAppSettings = false
    @State private var showingManual = false
    @State private var pendingDeleteOffsets: IndexSet?
    @State private var showingNewProjectEditor = false
    @State private var draftProject = StackProject.makeDefault(name: "")
    @State private var hasPerformedInitialAutoOpen = false

    private var prominentButtonForeground: AnyShapeStyle {
        colorScheme == .dark ? AnyShapeStyle(.black) : AnyShapeStyle(.foreground)
    }

    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }

    var body: some View {
        NavigationStack {
            List {
                Section("プロジェクト") {
                    if store.projects.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("保存済みプロジェクトはありません")
                                .font(.subheadline.weight(.semibold))
                            Text("右上の新規ボタンから作成してください。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    }

                    ForEach(store.projects) { project in
                        let snrGain = project.settings.idealSnrGain
                        let snrLabel = String(format: "%.1f", snrGain)

                        VStack(alignment: .leading, spacing: 10) {
                            Text(project.name)
                                .font(.headline)

                            Text("更新: \(dateFormatter.string(from: project.updatedAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("理想S/N: x\(snrLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 10) {
                                Button {
                                    openedProject = ProjectSelection(id: project.id)
                                } label: {
                                    Text("開く")
                                        .foregroundStyle(prominentButtonForeground)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)

                                Button {
                                    editingProject = ProjectSelection(id: project.id)
                                } label: {
                                    Label("設定", systemImage: "slider.horizontal.3")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)

                                Menu {
                                    Button("複製") {
                                        store.duplicateProject(project)
                                    }
                                    #if os(macOS)
                                    Button("削除", role: .destructive) {
                                        requestDelete(for: project.id)
                                    }
                                    #endif
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.title3)
                                        .padding(.horizontal, 4)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                requestDelete(for: project.id)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: settingsButtonPlacement) {
                    Button("マニュアル", systemImage: "book") {
                        showingManual = true
                    }
                }

                ToolbarItem(placement: settingsButtonPlacement) {
                    Button {
                        showingAppSettings = true
                    } label: {
                        Label("全体設定", systemImage: "gearshape")
                    }
                }

                ToolbarItem(placement: newProjectButtonPlacement) {
                    Button {
                        draftProject = makeDraftProject()
                        showingNewProjectEditor = true
                    } label: {
                        Label("新規", systemImage: "plus")
                            .foregroundStyle(prominentButtonForeground)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.accentColor)
                }
            }
            .editorDestination(item: $openedProject) { selection in
                if let index = store.projects.firstIndex(where: { $0.id == selection.id }) {
                    ContentView(
                        project: $store.projects[index],
                        appSettings: $store.appSettings,
                        isNewProject: false,
                        onSaveNewProject: nil
                    )
                } else {
                    Text("プロジェクトが見つかりません")
                        .padding()
                }
            }
            .sheet(item: $editingProject) { selection in
                if let index = store.projects.firstIndex(where: { $0.id == selection.id }) {
                    ProjectSettingsView(project: $store.projects[index])
                } else {
                    Text("プロジェクトが見つかりません")
                        .padding()
                }
            }
            .sheet(isPresented: $showingAppSettings) {
                AppSettingsView(appSettings: $store.appSettings)
            }
            .sheet(isPresented: $showingManual) {
                ManualView()
            }
            .editorDestination(isPresented: $showingNewProjectEditor) {
                ContentView(
                    project: $draftProject,
                    appSettings: $store.appSettings,
                    isNewProject: true,
                    onSaveNewProject: { project in
                        if let index = store.projects.firstIndex(where: { $0.id == project.id }) {
                            store.projects[index] = project
                        } else {
                            store.projects.insert(project, at: 0)
                        }
                    }
                )
            }
            .alert(
                "プロジェクトを削除しますか？",
                isPresented: Binding(
                    get: { pendingDeleteOffsets != nil },
                    set: { if !$0 { pendingDeleteOffsets = nil } }
                )
            ) {
                Button("削除", role: .destructive) {
                    if let offsets = pendingDeleteOffsets {
                        store.deleteProjects(at: offsets)
                    }
                    pendingDeleteOffsets = nil
                }
                Button("キャンセル", role: .cancel) {
                    pendingDeleteOffsets = nil
                }
            } message: {
                Text("この操作は取り消せません。")
            }
            .onAppear {
                openInitialProjectIfNeeded()
            }
        }
    }

    private var settingsButtonPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .automatic
        #else
        .topBarLeading
        #endif
    }

    private var newProjectButtonPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }

    private func requestDelete(at offsets: IndexSet) {
        if store.appSettings.confirmBeforeDeletingProject {
            pendingDeleteOffsets = offsets
        } else {
            store.deleteProjects(at: offsets)
        }
    }

    private func requestDelete(for projectID: UUID) {
        guard let index = store.projects.firstIndex(where: { $0.id == projectID }) else { return }
        requestDelete(at: IndexSet(integer: index))
    }

    private func makeDraftProject() -> StackProject {
        let prefix = store.appSettings.defaultProjectNamePrefix
        let name = "\(prefix)\(store.projects.count)"

        var project = StackProject.makeDefault(name: name)
        if let seed = store.projects.first?.settings {
            project.settings = seed
        }
        return project
    }

    private func openInitialProjectIfNeeded() {
        guard !hasPerformedInitialAutoOpen else { return }
        hasPerformedInitialAutoOpen = true

        guard openedProject == nil, let firstProject = store.projects.first else { return }
        openedProject = ProjectSelection(id: firstProject.id)
    }
}

extension View {
    fileprivate func editorDestination<Item: Identifiable & Hashable, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        #if os(macOS)
        navigationDestination(item: item, destination: destination)
        #else
        fullScreenCover(item: item, content: destination)
        #endif
    }

    fileprivate func editorDestination<Destination: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        #if os(macOS)
        navigationDestination(isPresented: isPresented, destination: destination)
        #else
        fullScreenCover(isPresented: isPresented, content: destination)
        #endif
    }
}

struct ProjectSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var project: StackProject

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("プロジェクト名", text: $project.name)
                    TextField("メモ", text: $project.notes, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("理想S/N設定") {
                    Stepper(value: $project.settings.idealSnrGain, in: 2...20, step: 0.5) {
                        Text(
                            "理想S/N比: x\(project.settings.idealSnrGain.formatted(.number.precision(.fractionLength(1))))"
                        )
                    }

                    let idealFrameCount = Int(ceil(project.settings.idealSnrGain * project.settings.idealSnrGain))
                    Text("目安枚数: \(idealFrameCount)枚")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("処理デフォルト") {
                    Picker("合成方式", selection: $project.settings.defaultStackMode) {
                        ForEach(StackMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Toggle("地上保護を初期ON", isOn: $project.settings.defaultProtectForeground)

                    Picker("既定の書き出し形式", selection: $project.settings.defaultExportFormat) {
                        ForEach(ExportFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 460, minHeight: 360)
            #endif
            .navigationTitle("プロジェクト設定")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        project.updatedAt = Date()
                        dismiss()
                    }
                }
            }
        }
    }
}

struct AppSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var appSettings: AppSettings

    private var defaultPresetToken: Binding<String> {
        Binding(
            get: {
                if appSettings.defaultPresetSource == .custom,
                    let customID = appSettings.defaultCustomPresetID,
                    appSettings.customStackPresets.contains(where: { $0.id == customID })
                {
                    return "custom:\(customID.uuidString)"
                }
                return "beginner:\(appSettings.defaultBeginnerPreset.rawValue)"
            },
            set: { token in
                if token.hasPrefix("custom:") {
                    let idText = String(token.dropFirst("custom:".count))
                    if let id = UUID(uuidString: idText),
                        appSettings.customStackPresets.contains(where: { $0.id == id })
                    {
                        appSettings.defaultPresetSource = .custom
                        appSettings.defaultCustomPresetID = id
                        return
                    }
                }

                let rawValue = String(token.dropFirst("beginner:".count))
                if let preset = BeginnerPreset(rawValue: rawValue) {
                    appSettings.defaultPresetSource = .beginner
                    appSettings.defaultBeginnerPreset = preset
                    appSettings.defaultCustomPresetID = nil
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("編集画面") {
                    Stepper(value: $appSettings.maxImportSelectionCount, in: 20...300, step: 10) {
                        Text("最大選択枚数: \(appSettings.maxImportSelectionCount)枚")
                    }

                    Stepper(value: $appSettings.defaultStarDetectionMaxDimension, in: 512...4096, step: 64) {
                        Text("星検出の既定解像度: \(Int(appSettings.defaultStarDetectionMaxDimension.rounded()))")
                    }

                    Toggle("詳細メトリクスを表示", isOn: $appSettings.showAdvancedMetrics)
                    Toggle("ステータスメッセージを表示", isOn: $appSettings.showStatusMessageInEditor)
                }

                Section("ホーム") {
                    TextField("新規プロジェクト名プレフィックス", text: $appSettings.defaultProjectNamePrefix)
                    Toggle("削除前に確認ダイアログ", isOn: $appSettings.confirmBeforeDeletingProject)
                }

                Section("スタックプリセット") {
                    Picker("既定プリセット", selection: defaultPresetToken) {
                        ForEach(BeginnerPreset.allCases) { preset in
                            Text("標準: \(preset.displayName)")
                                .tag("beginner:\(preset.rawValue)")
                        }

                        if !appSettings.customStackPresets.isEmpty {
                            Divider()
                            ForEach(appSettings.customStackPresets) { preset in
                                Text("カスタム: \(preset.name)")
                                    .tag("custom:\(preset.id.uuidString)")
                            }
                        }
                    }

                    Button {
                        let seed = appSettings.defaultBeginnerPreset.recommendation
                        let name = "カスタム\(appSettings.customStackPresets.count + 1)"
                        let newPreset = UserStackPreset(name: name, recommendation: seed)
                        appSettings.customStackPresets.append(newPreset)
                    } label: {
                        Label("プリセットを追加", systemImage: "plus")
                    }

                    if appSettings.customStackPresets.isEmpty {
                        Text("カスタムプリセットはありません。編集画面のStep4から現在設定を保存できます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($appSettings.customStackPresets) { $preset in
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("プリセット名", text: $preset.name)
                                Text(
                                    "\(preset.recommendation.skyStackMode.displayName) / \(preset.recommendation.groundStackMode.displayName) / \(preset.recommendation.blendPolicy.displayName)"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            #if os(macOS)
                            .contextMenu {
                                if let index = appSettings.customStackPresets.firstIndex(where: { $0.id == preset.id })
                                {
                                    Button("上に移動") {
                                        appSettings.customStackPresets.move(
                                            fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                                    }
                                    .disabled(index == 0)
                                    Button("下に移動") {
                                        appSettings.customStackPresets.move(
                                            fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                                    }
                                    .disabled(index == appSettings.customStackPresets.count - 1)
                                    Button("削除", role: .destructive) {
                                        deletePresets(at: IndexSet(integer: index))
                                    }
                                }
                            }
                            #endif
                        }
                        .onDelete(perform: deletePresets)
                        .onMove { from, to in
                            appSettings.customStackPresets.move(fromOffsets: from, toOffset: to)
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 520, minHeight: 440)
            #endif
            .navigationTitle("全体設定")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if !os(macOS)
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                #endif

                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }

    private func deletePresets(at offsets: IndexSet) {
        let removedIDs = offsets.map { appSettings.customStackPresets[$0].id }
        appSettings.customStackPresets.remove(atOffsets: offsets)
        if removedIDs.contains(where: { $0 == appSettings.defaultCustomPresetID }) {
            appSettings.defaultPresetSource = .beginner
            appSettings.defaultCustomPresetID = nil
        }
    }
}
