//
//  SpeakerTyperApp.swift
//  speakertpyer
//
//  Created by 顏國明 on 2026/1/27.
//

import SwiftUI

@main
struct SpeakerTyperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    let persistenceController = PersistenceController.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(appDelegate: appDelegate)
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .environmentObject(appDelegate.settingsStore)
        } label: {
            MenuBarLabel(appDelegate: appDelegate)
        }

        Settings {
            SettingsView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .environmentObject(appDelegate.settingsStore)
        }
    }
}
