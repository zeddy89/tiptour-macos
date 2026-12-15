import AppKit

// A running process can keep seeing the pre-grant result until it exits.
// The probe checks only macOS authorization, never screen pixels or windows.
nonisolated enum ScreenRecordingProbe {
    static let argument = "--check-screen-recording"

    static func check() async -> Bool? {
        guard let executable = Bundle.main.executableURL else { return nil }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = [argument]
            process.terminationHandler = { finished in
                guard finished.terminationReason == .exit, [0, 1].contains(finished.terminationStatus) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: finished.terminationStatus == 0)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }
}

nonisolated struct ScreenRecordingGrantTracker {
    private var lastGrant: Bool?
    private var settingsWasActive = false
    private var nextProbe = Date.distantPast
    private var watchUntil = Date.distantPast
    private(set) var needsRestart = false

    mutating func requested(at now: Date) {
        watchUntil = now.addingTimeInterval(90)
        nextProbe = now
    }

    mutating func shouldProbe(at now: Date, settingsActive: Bool) -> Bool {
        let returned = settingsWasActive && !settingsActive
        if settingsActive && !settingsWasActive { requested(at: now) }
        settingsWasActive = settingsActive
        guard !needsRestart, returned || (now < watchUntil && now >= nextProbe) else { return false }
        nextProbe = now.addingTimeInterval(3)
        return true
    }

    // Return true exactly once per grant. An initial grant is normal on relaunch.
    mutating func observe(currentAccess: Bool, freshAccess: Bool? = nil) -> Bool {
        if currentAccess || freshAccess == true {
            let justGranted = lastGrant == false
            lastGrant = true
            needsRestart = !currentAccess
            watchUntil = .distantPast
            return justGranted
        }
        if !needsRestart || freshAccess == false {
            lastGrant = false
            needsRestart = false
        }
        return false
    }
}

@MainActor
enum ScreenRecordingRestart {
    static let resumeArgument = "--resume-permissions"

    static func offer() {
        let alert = NSAlert()
        alert.messageText = "Restart TipTour Basalt?"
        alert.informativeText = "Screen Recording is now allowed. Restart TipTour to apply the change and continue setup."
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { restart() }
    }

    static func restart() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = [resumeArgument]
        Task {
            do {
                let replacement = try await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration
                )
                guard replacement.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                    throw CocoaError(.executableLoad)
                }
                NSApp.terminate(nil)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t restart TipTour Basalt"
                alert.informativeText = "Quit and reopen this copy of the app to finish setup. " + error.localizedDescription
                alert.runModal()
            }
        }
    }
}
