import SwiftUI

struct ManualView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var path: [ManualTopic]

    init(initialTopic: ManualTopic? = nil) {
        _path = State(initialValue: initialTopic.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                topicLink(.gettingStarted)

                Section("編集工程") {
                    ForEach(ManualTopic.editorSteps) { topic in
                        topicLink(topic)
                    }
                }

                Section("設定") {
                    topicLink(.settings)
                }
            }
            .navigationTitle("マニュアル")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { closeToolbar }
            .navigationDestination(for: ManualTopic.self) { topic in
                chapter(for: topic)
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 620, minHeight: 440, idealHeight: 580)
        #endif
    }

    private func topicLink(_ topic: ManualTopic) -> some View {
        NavigationLink(value: topic) {
            Label(topic.title, systemImage: topic.systemImage)
        }
    }

    private func chapter(for topic: ManualTopic) -> some View {
        let sections = topic.sections
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(sections.indices, id: \.self) { index in
                    let section = sections[index]
                    VStack(alignment: .leading, spacing: 16) {
                        Text(section.title)
                            .font(.title3.bold())
                            .accessibilityAddTraits(.isHeader)

                        ForEach(section.entries.indices, id: \.self) { entryIndex in
                            let entry = section.entries[entryIndex]
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title)
                                    .font(.headline)
                                    .accessibilityAddTraits(.isHeader)
                                Text(entry.body)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
            .textSelection(.enabled)
        }
        .navigationTitle(topic.title)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { closeToolbar }
    }

    private var closeToolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("閉じる", systemImage: "xmark") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
}
