import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@MainActor
final class PermissionStatusStore: ObservableObject {
    @Published private(set) var isScreenRecordingGranted = false
    @Published private(set) var isAccessibilityGranted = false

    init() {
        refresh()
    }

    func refresh() {
        isScreenRecordingGranted = CGPreflightScreenCaptureAccess()
        isAccessibilityGranted = AXIsProcessTrusted()
    }

    func openScreenRecordingSettings() {
        Task {
            let granted = await Task.detached(priority: .userInitiated) {
                CGRequestScreenCaptureAccess()
            }.value

            refresh()
            if !granted && !isScreenRecordingGranted {
                openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
        }
    }

    func openAccessibilitySettings() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func openSettingsPane(_ rawURL: String) {
        if let url = URL(string: rawURL), NSWorkspace.shared.open(url) {
            return
        }

        let settingsURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(settingsURL)
    }
}
