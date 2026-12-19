//
//  AstruxApp.swift
//  Astrux
//
//  Created by Tomoki Ota on 2026/06/06.
//

import SwiftUI

@main
struct AstruxApp: App {
    @StateObject private var store = ProjectStore()
    @State private var didFinishLaunch = false

    var body: some Scene {
        #if os(macOS)
        Window("Astrux", id: "main") {
            home
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 1040, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            StackMemoryCommands()
        }

        Window("スタックのメモリ設定", id: "stack-memory-settings") {
            StackMemorySettingsView()
        }
        .windowResizability(.contentSize)
        #else
        WindowGroup {
            home
        }
        #endif
    }

    private var home: some View {
        HomeView()
            .environmentObject(store)
            .modifier(LaunchPresentation(didFinish: $didFinishLaunch))
    }
}
