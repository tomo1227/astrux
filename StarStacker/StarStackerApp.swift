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
        WindowGroup {
            HomeView()
                .environmentObject(store)
        }
    }
}
