import ApplicationServices
import Carbon.HIToolbox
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

    func typeText(_ text: String) throws {
        try ensureAccessibilityPermission()
        usleep(120_000)

        for character in text {
            let utf16 = Array(String(character).utf16)
            guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw AgentError.toolExecution("Failed to create keyboard text events.")
            }

            utf16.withUnsafeBufferPointer { buffer in
                keyDown.keyboardSetUnicodeString(
                    stringLength: buffer.count,
                    unicodeString: buffer.baseAddress
                )
                keyUp.keyboardSetUnicodeString(
                    stringLength: buffer.count,
                    unicodeString: buffer.baseAddress
                )
            }

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
            usleep(4_000)
        }
    }

    func pressKey(sequence: String) throws {
        try ensureAccessibilityPermission()
        let keyStroke = try KeyStroke(sequence: sequence)

        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: keyStroke.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: keyStroke.keyCode, keyDown: false) else {
            throw AgentError.toolExecution("Failed to create keyboard key events.")
        }

        keyDown.flags = keyStroke.flags
        keyUp.flags = keyStroke.flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        usleep(keyStroke.flags.isEmpty ? 80_000 : 350_000)
    }

    private func ensureAccessibilityPermission() throws {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            throw AgentError.permission("Accessibility permission is required for input control.")
        }
    }
}

private struct KeyStroke {
    let keyCode: CGKeyCode
    let flags: CGEventFlags

    init(sequence: String) throws {
        let parts = sequence
            .split(separator: "+")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let keyToken = parts.last else {
            throw AgentError.invalidArguments("`key` must name a key or key combination.")
        }

        var parsedFlags: CGEventFlags = []
        for modifierToken in parts.dropLast() {
            parsedFlags.insert(try Self.modifierFlag(for: modifierToken))
        }

        self.keyCode = try Self.keyCode(for: keyToken)
        self.flags = parsedFlags
    }

    private static func modifierFlag(for token: String) throws -> CGEventFlags {
        switch compact(token) {
        case "cmd", "command", "meta", "super":
            return .maskCommand
        case "ctrl", "control":
            return .maskControl
        case "option", "opt", "alt":
            return .maskAlternate
        case "shift":
            return .maskShift
        case "fn", "function":
            return .maskSecondaryFn
        default:
            throw AgentError.invalidArguments("Unsupported key modifier: \(token).")
        }
    }

    private static func keyCode(for token: String) throws -> CGKeyCode {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        let compacted = compact(trimmed)

        if let singleCharacter = lowered.first, lowered.count == 1 {
            switch singleCharacter {
            case "a": return CGKeyCode(kVK_ANSI_A)
            case "b": return CGKeyCode(kVK_ANSI_B)
            case "c": return CGKeyCode(kVK_ANSI_C)
            case "d": return CGKeyCode(kVK_ANSI_D)
            case "e": return CGKeyCode(kVK_ANSI_E)
            case "f": return CGKeyCode(kVK_ANSI_F)
            case "g": return CGKeyCode(kVK_ANSI_G)
            case "h": return CGKeyCode(kVK_ANSI_H)
            case "i": return CGKeyCode(kVK_ANSI_I)
            case "j": return CGKeyCode(kVK_ANSI_J)
            case "k": return CGKeyCode(kVK_ANSI_K)
            case "l": return CGKeyCode(kVK_ANSI_L)
            case "m": return CGKeyCode(kVK_ANSI_M)
            case "n": return CGKeyCode(kVK_ANSI_N)
            case "o": return CGKeyCode(kVK_ANSI_O)
            case "p": return CGKeyCode(kVK_ANSI_P)
            case "q": return CGKeyCode(kVK_ANSI_Q)
            case "r": return CGKeyCode(kVK_ANSI_R)
            case "s": return CGKeyCode(kVK_ANSI_S)
            case "t": return CGKeyCode(kVK_ANSI_T)
            case "u": return CGKeyCode(kVK_ANSI_U)
            case "v": return CGKeyCode(kVK_ANSI_V)
            case "w": return CGKeyCode(kVK_ANSI_W)
            case "x": return CGKeyCode(kVK_ANSI_X)
            case "y": return CGKeyCode(kVK_ANSI_Y)
            case "z": return CGKeyCode(kVK_ANSI_Z)
            case "0": return CGKeyCode(kVK_ANSI_0)
            case "1": return CGKeyCode(kVK_ANSI_1)
            case "2": return CGKeyCode(kVK_ANSI_2)
            case "3": return CGKeyCode(kVK_ANSI_3)
            case "4": return CGKeyCode(kVK_ANSI_4)
            case "5": return CGKeyCode(kVK_ANSI_5)
            case "6": return CGKeyCode(kVK_ANSI_6)
            case "7": return CGKeyCode(kVK_ANSI_7)
            case "8": return CGKeyCode(kVK_ANSI_8)
            case "9": return CGKeyCode(kVK_ANSI_9)
            case "-": return CGKeyCode(kVK_ANSI_Minus)
            case "=": return CGKeyCode(kVK_ANSI_Equal)
            case "[": return CGKeyCode(kVK_ANSI_LeftBracket)
            case "]": return CGKeyCode(kVK_ANSI_RightBracket)
            case "\\": return CGKeyCode(kVK_ANSI_Backslash)
            case ";": return CGKeyCode(kVK_ANSI_Semicolon)
            case "'": return CGKeyCode(kVK_ANSI_Quote)
            case "`": return CGKeyCode(kVK_ANSI_Grave)
            case ",": return CGKeyCode(kVK_ANSI_Comma)
            case ".": return CGKeyCode(kVK_ANSI_Period)
            case "/": return CGKeyCode(kVK_ANSI_Slash)
            default:
                break
            }
        }

        switch compacted {
        case "return", "enter":
            return CGKeyCode(kVK_Return)
        case "keypadenter", "numpadenter":
            return CGKeyCode(kVK_ANSI_KeypadEnter)
        case "escape", "esc":
            return CGKeyCode(kVK_Escape)
        case "tab":
            return CGKeyCode(kVK_Tab)
        case "space", "spacebar":
            return CGKeyCode(kVK_Space)
        case "delete", "backspace":
            return CGKeyCode(kVK_Delete)
        case "forwarddelete", "del":
            return CGKeyCode(kVK_ForwardDelete)
        case "left", "leftarrow", "arrowleft":
            return CGKeyCode(kVK_LeftArrow)
        case "right", "rightarrow", "arrowright":
            return CGKeyCode(kVK_RightArrow)
        case "up", "uparrow", "arrowup":
            return CGKeyCode(kVK_UpArrow)
        case "down", "downarrow", "arrowdown":
            return CGKeyCode(kVK_DownArrow)
        case "home":
            return CGKeyCode(kVK_Home)
        case "end":
            return CGKeyCode(kVK_End)
        case "pageup":
            return CGKeyCode(kVK_PageUp)
        case "pagedown":
            return CGKeyCode(kVK_PageDown)
        case "plus":
            return CGKeyCode(kVK_ANSI_Equal)
        default:
            if let functionKeyCode = functionKeyCode(for: compacted) {
                return functionKeyCode
            }
            throw AgentError.invalidArguments("Unsupported key: \(token).")
        }
    }

    private static func functionKeyCode(for token: String) -> CGKeyCode? {
        switch token {
        case "f1": return CGKeyCode(kVK_F1)
        case "f2": return CGKeyCode(kVK_F2)
        case "f3": return CGKeyCode(kVK_F3)
        case "f4": return CGKeyCode(kVK_F4)
        case "f5": return CGKeyCode(kVK_F5)
        case "f6": return CGKeyCode(kVK_F6)
        case "f7": return CGKeyCode(kVK_F7)
        case "f8": return CGKeyCode(kVK_F8)
        case "f9": return CGKeyCode(kVK_F9)
        case "f10": return CGKeyCode(kVK_F10)
        case "f11": return CGKeyCode(kVK_F11)
        case "f12": return CGKeyCode(kVK_F12)
        case "f13": return CGKeyCode(kVK_F13)
        case "f14": return CGKeyCode(kVK_F14)
        case "f15": return CGKeyCode(kVK_F15)
        case "f16": return CGKeyCode(kVK_F16)
        case "f17": return CGKeyCode(kVK_F17)
        case "f18": return CGKeyCode(kVK_F18)
        case "f19": return CGKeyCode(kVK_F19)
        case "f20": return CGKeyCode(kVK_F20)
        default: return nil
        }
    }

    private static func compact(_ token: String) -> String {
        token
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }
}
