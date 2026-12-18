//
//  ElementsApp.swift
//  Elements
//
//  Created by Yousef Jawdat on 12/01/2026.
//

import SwiftUI

@main
struct ElementsApp: App {
    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            ContentView()
                .frame(minWidth: 1024, minHeight: 760)
        }
        .windowStyle(.hiddenTitleBar)
        #else
        WindowGroup {
            ContentView()
        }
        #endif
    }
}
