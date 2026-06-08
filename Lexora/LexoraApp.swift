//
//  LexoraApp.swift
//  Lexora
//

import SwiftUI

@main
struct LexoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
