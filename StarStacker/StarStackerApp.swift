//
//  StarStackerApp.swift
//  StarStacker
//
//  Created by Tomoki Ota on 2026/06/06.
//

import SwiftUI

@main
struct StarStackerApp: App {
    @StateObject private var store = ProjectStore()

    var body: some Scene {
        #if os(macOS)
        Window("StarStacker", id: "main") {
            home
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 1040, height: 700)
        .windowResizability(.contentMinSize)
        #else
        WindowGroup {
            home
        }
        #endif
    }

    private var home: some View {
        HomeView()
            .environmentObject(store)
    }
}
