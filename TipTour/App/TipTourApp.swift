//
//  TipTourApp.swift
//  TipTour
//
//  Menu bar-only companion app. No dock icon, no main window — just an
//  always-available status item in the macOS menu bar. Clicking the icon
//  opens a floating panel with companion voice controls.
//

import SwiftUI

@main
enum TipTourEntryPoint {
    static func main() {
        if CommandLine.arguments.dropFirst().first == ScreenRecordingProbe.argument {
            exit(CGPreflightScreenCaptureAccess() ? 0 : 1)
        }
        TipTourApp.main()
    }
}

struct TipTourApp: App {
    @NSApplicationDelegateAdaptor(CompanionAppDelegate.self) var appDelegate

    var body: some Scene {
        // The app lives entirely in the menu bar panel managed by the AppDelegate.
        // This empty Settings scene satisfies SwiftUI's requirement for at least
        // one scene but is never shown (LSUIElement=true removes the app menu).
        Settings {
            EmptyView()
        }
    }
}

/// Manages the companion lifecycle: creates the menu bar panel and starts
/// the companion voice pipeline on launch.
@MainActor
final class CompanionAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarPanelManager: MenuBarPanelManager?
    private lazy var companionManager = CompanionManager()
    private var harnessServer: TipTourHarnessServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("🎯 TipTour: Starting...")
        print("🎯 TipTour: Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")")

        TipTourDefaults.registerDefaults()

        menuBarPanelManager = MenuBarPanelManager(companionManager: companionManager)
        companionManager.start()
        let harnessServer = TipTourHarnessServer(tipTourEngine: companionManager.tipTourEngine)
        harnessServer.start()
        self.harnessServer = harnessServer
        // Auto-open the panel if the user still needs to do something:
        // either they haven't onboarded yet, or permissions were revoked.
        Task {
            await companionManager.waitForProviderCheck()
            if !companionManager.hasCompletedOnboarding || !companionManager.hasVoiceKey || !companionManager.allPermissionsGranted {
                menuBarPanelManager?.showPanelOnLaunch()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        harnessServer?.stop()
        companionManager.stop()
    }
}
