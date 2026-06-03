import ApplicationServices
import CoreGraphics
import Foundation

final class InputAutomationService {
    func click(at point: CGPoint) throws {
        try ensureAccessibilityPermission()
        guard let mouseDown = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let mouseUp = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            throw AgentError.toolExecution("Failed to create mouse click events.")
        }

        mouseDown.setIntegerValueField(.mouseEventClickState, value: 1)
        mouseUp.setIntegerValueField(.mouseEventClickState, value: 1)
        mouseDown.post(tap: .cghidEventTap)
        mouseUp.post(tap: .cghidEventTap)
    }

    private func ensureAccessibilityPermission() throws {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            throw AgentError.permission("Accessibility permission is required for mouse control.")
        }
    }
}
