import AppKit
import CoreGraphics
import Foundation

public struct LocalScreenAgentSettings: Codable, Equatable, Sendable {
    public var mainEndpoint: String
    public var mainAPIKey: String
    public var mainModel: String
    public var mainTemperature: Double
    public var mainMaxTokens: Int
    public var requestTimeoutSeconds: Double
    public var groundingEndpoint: String
    public var groundingTemperature: Double
    public var groundingGenerationMode: String
    public var groundingMaxNewTokens: Int
    public var maxToolIterations: Int

    public init(
        mainEndpoint: String = "http://localhost:11434/v1",
        mainAPIKey: String = "",
        mainModel: String = "qwen3.5:0.8b",
        mainTemperature: Double = 0,
        mainMaxTokens: Int = 1024,
        requestTimeoutSeconds: Double = 90,
        groundingEndpoint: String = "http://localhost:8000",
        groundingTemperature: Double = 0,
        groundingGenerationMode: String = "hybrid",
        groundingMaxNewTokens: Int = 8192,
        maxToolIterations: Int = 12
    ) {
        self.mainEndpoint = mainEndpoint
        self.mainAPIKey = mainAPIKey
        self.mainModel = mainModel
        self.mainTemperature = mainTemperature
        self.mainMaxTokens = mainMaxTokens
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.groundingEndpoint = groundingEndpoint
        self.groundingTemperature = groundingTemperature
        self.groundingGenerationMode = groundingGenerationMode
        self.groundingMaxNewTokens = groundingMaxNewTokens
        self.maxToolIterations = maxToolIterations
    }
}

public struct LocalScreenAgentTerminalCommandApprovalRequest: Identifiable, Sendable {
    public let id: UUID
    public let command: String
    public let workingDirectory: String
    public let timeoutSeconds: Double

    public init(
        id: UUID = UUID(),
        command: String,
        workingDirectory: String,
        timeoutSeconds: Double
    ) {
        self.id = id
        self.command = command
        self.workingDirectory = workingDirectory
        self.timeoutSeconds = timeoutSeconds
    }
}

public final class LocalScreenAgentRuntime {
    public typealias EventHandler = @MainActor @Sendable (LocalScreenAgentRuntimeEvent) -> Void
    public typealias TerminalApprovalHandler = @MainActor @Sendable (LocalScreenAgentTerminalCommandApprovalRequest) async -> Bool

    private let settings: LocalScreenAgentSettings
    private let toolExecutor: AppToolExecutor

    public init(
        settings: LocalScreenAgentSettings,
        terminalApprovalHandler: @escaping TerminalApprovalHandler = { _ in false }
    ) {
        self.settings = settings
        self.toolExecutor = AppToolExecutor(
            settings: settings,
            terminalApprovalHandler: terminalApprovalHandler
        )
    }

    public func run(prompt: String, eventHandler: @escaping EventHandler = { _ in }) async throws -> String {
        let client = MainModelToolClient(settings: settings)
        return try await client.run(prompt: prompt, toolExecutor: toolExecutor, eventHandler: eventHandler)
    }
}

public struct LocalScreenAgentRuntimeEvent: Sendable {
    public enum Kind: Sendable {
        case status
        case thinkingDelta
        case thinkingCompleted
        case assistantDelta
        case tool
    }

    public let kind: Kind
    public let text: String

    public static func status(_ text: String) -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .status, text: text)
    }

    public static func thinkingDelta(_ text: String) -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .thinkingDelta, text: text)
    }

    public static func thinkingCompleted() -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .thinkingCompleted, text: "")
    }

    public static func assistantDelta(_ text: String) -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .assistantDelta, text: text)
    }

    public static func tool(_ text: String) -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .tool, text: text)
    }
}

private final class MainModelToolClient {
    private let settings: LocalScreenAgentSettings

    init(settings: LocalScreenAgentSettings) {
        self.settings = settings
    }

    func run(prompt: String, toolExecutor: AppToolExecutor, eventHandler: @escaping LocalScreenAgentRuntime.EventHandler) async throws -> String {
        var messages: [[String: Any]] = [
            [
                "role": "system",
                "content": systemPrompt(),
            ],
            [
                "role": "user",
                "content": prompt,
            ],
        ]

        let maxToolIterations = min(max(settings.maxToolIterations, 1), 500)

        for iteration in 1...maxToolIterations {
            try Task.checkCancellation()
            await eventHandler(.status("Main model step \(iteration)"))
            let response = try await complete(messages: messages, eventHandler: eventHandler)
            let content = response.content

            if response.toolCalls.isEmpty {
                await eventHandler(.thinkingCompleted())
                return content.isEmpty ? "Done." : content
            }

            messages.append(response.sanitizedAssistantMessage)
            var imageAttachments: [ToolImageAttachment] = []

            for toolCall in response.toolCalls {
                try Task.checkCancellation()
                await eventHandler(.tool("Calling \(toolCall.name)\nParameters:\n\(toolCall.prettyArgumentsJSON)"))
                let toolResult = try await toolExecutor.execute(name: toolCall.name, arguments: toolCall.arguments)
                await eventHandler(.tool(toolResult.summary))
                messages.append([
                    "role": "tool",
                    "tool_call_id": toolCall.id,
                    "content": toolResult.json,
                ])
                if let imageAttachment = toolResult.imageAttachment {
                    imageAttachments.append(imageAttachment)
                }
            }

            for imageAttachment in imageAttachments {
                messages.append(imageAttachment.message)
            }
        }

        await eventHandler(.thinkingCompleted())
        return "Stopped after \(maxToolIterations) tool iteration(s)."
    }

    private func complete(
        messages: [[String: Any]],
        eventHandler: @escaping LocalScreenAgentRuntime.EventHandler
    ) async throws -> ModelResponse {
        let requestURL = try chatCompletionsURL(from: settings.mainEndpoint)
        let payload: [String: Any] = [
            "model": settings.mainModel,
            "temperature": settings.mainTemperature,
            "max_tokens": settings.mainMaxTokens,
            "messages": messages,
            "tools": Self.toolDefinitions(),
            "tool_choice": "auto",
            "stream": true,
        ]

        if settings.mainModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AgentError.configuration("Main model name cannot be empty.")
        }

        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.timeoutInterval = settings.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !settings.mainAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(settings.mainAPIKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AgentError.network("Main model call returned a non-HTTP response.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            var responseBody = ""
            for try await line in bytes.lines {
                responseBody += line
            }
            throw AgentError.network("Main model call failed with HTTP \(httpResponse.statusCode): \(responseBody)")
        }

        return try await parseStreamingResponse(bytes: bytes, eventHandler: eventHandler)
    }

    private func parseStreamingResponse(
        bytes: URLSession.AsyncBytes,
        eventHandler: @escaping LocalScreenAgentRuntime.EventHandler
    ) async throws -> ModelResponse {
        var content = ""
        var fallbackBody = ""
        var toolCallBuilders: [Int: StreamingToolCallBuilder] = [:]

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix(":") else {
                continue
            }

            guard line.hasPrefix("data:") else {
                fallbackBody += rawLine
                continue
            }

            let dataText = line.dropFirst("data:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if dataText == "[DONE]" {
                break
            }

            guard let data = dataText.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]] else {
                continue
            }

            for choice in choices {
                guard let delta = choice["delta"] as? [String: Any] else {
                    continue
                }

                if let reasoning = delta["reasoning_content"] as? String ?? delta["reasoning"] as? String,
                   !reasoning.isEmpty {
                    await eventHandler(.thinkingDelta(reasoning))
                }

                if let contentDelta = delta["content"] as? String, !contentDelta.isEmpty {
                    content += contentDelta
                    await eventHandler(.assistantDelta(contentDelta))
                }

                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                    for rawToolCall in toolCalls {
                        let index = intValue(rawToolCall["index"]) ?? toolCallBuilders.count
                        var builder = toolCallBuilders[index] ?? StreamingToolCallBuilder(index: index)
                        if let id = rawToolCall["id"] as? String {
                            builder.id = id
                        }
                        if let type = rawToolCall["type"] as? String {
                            builder.type = type
                        }
                        if let function = rawToolCall["function"] as? [String: Any] {
                            if let name = function["name"] as? String {
                                builder.name += name
                            }
                            if let arguments = function["arguments"] as? String {
                                builder.argumentsJSON += arguments
                            }
                        }
                        toolCallBuilders[index] = builder
                    }
                }
            }
        }

        if !fallbackBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let fallbackResponse = try parseNonStreamingResponse(fallbackBody) {
            return fallbackResponse
        }

        let toolCalls = toolCallBuilders
            .sorted { $0.key < $1.key }
            .map { $0.value.toolCall }
        return ModelResponse(content: content.trimmingCharacters(in: .whitespacesAndNewlines), toolCalls: toolCalls)
    }

    private func parseNonStreamingResponse(_ body: String) throws -> ModelResponse? {
        guard let data = body.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            return nil
        }
        return ModelResponse(message: message)
    }

    private func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int {
            return value
        }
        if let value = value as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private func chatCompletionsURL(from rawBaseURL: String) throws -> URL {
        guard var url = URL(string: rawBaseURL) else {
            throw AgentError.configuration("Invalid main endpoint: \(rawBaseURL)")
        }
        if url.path.hasSuffix("/chat/completions") {
            return url
        }
        url.appendPathComponent("chat")
        url.appendPathComponent("completions")
        return url
    }

    private func systemPrompt() -> String {
        """
        \(Self.baseSystemPrompt)

        Current system information:
        - Operating system: macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        - Architecture: \(Self.architectureName)
        - Locale: \(Locale.current.identifier)
        - Language: \(Locale.current.language.languageCode?.identifier ?? "unknown")
        - Preferred languages: \(Locale.preferredLanguages.joined(separator: ", "))
        - Time zone: \(TimeZone.current.identifier)
        - Terminal shell: /bin/zsh -lc
        - Default terminal working directory: \(FileManager.default.homeDirectoryForCurrentUser.path)
        - Main model: \(settings.mainModel)
        """
    }

    private static var architectureName: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static let baseSystemPrompt = """
    You are controlling the user's visible macOS screen through tools.

    The runtime does not automatically attach screenshots. Call the screen tools only when you need current screen information.
    Use `observe_screen` to get screen dimensions, cursor position, frontmost app, and visible window metadata without attaching an image.
    Use `take_screenshot` when a multimodal/vision model needs to validate what is visible. Prefer a window screenshot over a full-screen screenshot when possible.
    If the visible screen changes after a click or if you are unsure what is currently visible, call `observe_screen` before choosing the next target.
    When doing multiple actions, re-observe or re-locate the screen before the next step because the previous action may have changed the UI, focus, window position, or available controls. Do not reuse old coordinates after an action unless the screen is known to be unchanged.
    Use `locate_region` to find visible UI targets from natural language. It captures the full screen downsampled to 1x and returns coordinates in 1x screenshot pixels.
    Use `locate_region_window` to locate a target inside a specific visible window. Prefer this over `locate_region` when you know the app/window because it sends a smaller image and returns absolute click coordinates.
    For the first search for a target, omit `region` so `locate_region` searches the full 1x screenshot.
    Use `click_screen` to click returned 1x screenshot coordinates. Pass the absolute `recommended_click` point from `locate_region` directly as `x` and `y`.
    When filling a text input that is labeled, such as email composer `To`, `Cc`, `Bcc`, `Subject`, or message body fields, locate and click the editable input area, not the static label text. Use `target_kind: "text_input"` and phrases like `the editable recipient input area immediately after the To label`.
    Use `type_text` only after the actual editable field or text editor is focused.
    Use `press_key` for special keys and keyboard shortcuts, such as `Enter`, `Esc`, `Tab`, `Cmd+Tab`, or `Cmd+Shift+P`.
    After opening transient system UI such as Spotlight, Launchpad search, command palettes, or app switchers with a keyboard shortcut, call `wait` for about 0.3 to 0.8 seconds before typing or observing. These UIs often need a short focus-settling delay.
    When the goal is to open or switch to an application, prefer `run_terminal_command` with `open -a "App Name"` or `open "/Applications/App Name.app"` instead of using Spotlight search. This is more reliable for app launching than typing into Spotlight.
    Use `run_terminal_command` only when a shell command is useful for the user's task. The app will show the exact command and wait for user approval before running it. Keep terminal commands non-interactive and bounded.

    Work step by step from the current screen state. Prefer specific target phrases, such as `the Appearance row in the System Settings sidebar` or `the Light appearance option`.
    Only pass `region` when it comes from a previous tool result in the `one_x_screen_pixels` coordinate space and fits within the `screen` bounds.
    If a broad target can match text outside the intended app, call `locate_region` with a valid 1x screenshot `region` from a previous result or use a more specific phrase.
    Do not invent coordinates. Use tool results.
    When the task is complete, reply briefly with what changed.
    """

    private static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": "observe_screen",
                    "description": "Capture the full current screen downsampled to 1x and return screenshot dimensions, cursor position, frontmost app, and visible window metadata. Use this after UI changes or when the current visible state is unclear.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "reason": [
                                "type": "string",
                                "description": "Short reason for observing the current screen.",
                            ],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "locate_region",
                    "description": "Locate a visible GUI target on the full 1x screenshot, or within a 1x screenshot region, using LocateAnything.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "phrase": [
                                "type": "string",
                                "description": "Natural-language description of the visible target to locate.",
                            ],
                            "output_type": [
                                "type": "string",
                                "enum": ["point", "box"],
                                "description": "Use point for clicking and box when a region is needed.",
                            ],
                            "target_kind": targetKindSchema(),
                            "region": regionSchema(),
                        ],
                        "required": ["phrase"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "locate_region_window",
                    "description": "Locate a visible GUI target inside one visible app window using LocateAnything. This is faster than full-screen locating and returns absolute 1x screen coordinates suitable for click_screen.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "phrase": [
                                "type": "string",
                                "description": "Natural-language description of the visible target to locate inside the window.",
                            ],
                            "window_id": [
                                "type": "number",
                                "description": "Window id from observe_screen visible_windows. Prefer this when available.",
                            ],
                            "app_name": [
                                "type": "string",
                                "description": "Visible app owner name to match when window_id is not available.",
                            ],
                            "window_title": [
                                "type": "string",
                                "description": "Optional visible window title substring to refine the match.",
                            ],
                            "output_type": [
                                "type": "string",
                                "enum": ["point", "box"],
                                "description": "Use point for clicking and box when a region is needed.",
                            ],
                            "target_kind": targetKindSchema(),
                        ],
                        "required": ["phrase"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "take_screenshot",
                    "description": "Attach a current screenshot for multimodal/vision validation. Capture the full screen or a specific visible window; prefer window scope when possible.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "scope": [
                                "type": "string",
                                "enum": ["full_screen", "window"],
                                "description": "Screenshot scope. Use window when targeting one app/window.",
                            ],
                            "window_id": [
                                "type": "number",
                                "description": "Window id from observe_screen visible_windows when scope is window.",
                            ],
                            "app_name": [
                                "type": "string",
                                "description": "Visible app owner name to match when scope is window and window_id is not available.",
                            ],
                            "window_title": [
                                "type": "string",
                                "description": "Optional visible window title substring to refine a window match.",
                            ],
                            "include_image": [
                                "type": "boolean",
                                "description": "Whether to attach the PNG image to the next model message. Defaults to true.",
                            ],
                        ],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "click_screen",
                    "description": "Click an absolute 1x screenshot coordinate returned by locate_region or locate_region_window.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "x": ["type": "number"],
                            "y": ["type": "number"],
                        ],
                        "required": ["x", "y"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "type_text",
                    "description": "Type plain text into the currently focused UI element. Use press_key for special keys and shortcuts.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "text": [
                                "type": "string",
                                "description": "Text to type into the focused field or editor.",
                            ],
                        ],
                        "required": ["text"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "press_key",
                    "description": "Press a special key or keyboard combination. Examples: Enter, Esc, Tab, Cmd+Tab, Cmd+Shift+P, Option+Left.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "key": [
                                "type": "string",
                                "description": "A key name or combination separated by plus signs, such as Enter, Esc, Cmd+Tab, or Cmd+Shift+P.",
                            ],
                        ],
                        "required": ["key"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "wait",
                    "description": "Pause briefly before the next action. Use after opening transient UI such as Spotlight, launchers, command palettes, app switchers, menus, sheets, or after UI changes that need time to settle.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "seconds": [
                                "type": "number",
                                "minimum": 0.1,
                                "maximum": 5,
                                "description": "How long to wait. Use 0.3-0.8 seconds for Spotlight or command palettes.",
                            ],
                            "reason": [
                                "type": "string",
                                "description": "Short reason for waiting.",
                            ],
                        ],
                        "required": ["seconds"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "run_terminal_command",
                    "description": "Run a non-interactive local shell command after explicit user approval in the app.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "command": [
                                "type": "string",
                                "description": "Exact shell command to run with /bin/zsh -lc after the user approves it.",
                            ],
                            "working_directory": [
                                "type": "string",
                                "description": "Directory where the command should run. Defaults to the user's home directory.",
                            ],
                            "timeout_seconds": [
                                "type": "number",
                                "minimum": 1,
                                "maximum": 300,
                                "description": "Maximum runtime before termination. Defaults to 30 seconds.",
                            ],
                        ],
                        "required": ["command"],
                    ],
                ],
            ],
        ]
    }

    private static func regionSchema() -> [String: Any] {
        [
            "type": "object",
            "description": "Optional absolute region in 1x screenshot coordinates.",
            "properties": [
                "x": ["type": "number"],
                "y": ["type": "number"],
                "width": ["type": "number"],
                "height": ["type": "number"],
            ],
            "required": ["x", "y", "width", "height"],
        ]
    }

    private static func targetKindSchema() -> [String: Any] {
        [
            "type": "string",
            "enum": ["generic", "text_input", "button", "menu_item", "checkbox", "link"],
            "description": "Optional target hint. Use text_input for editable fields, especially when a visible label sits next to the real input area.",
        ]
    }
}

private struct ModelResponse {
    let content: String
    let toolCalls: [ToolCall]

    init(content: String, toolCalls: [ToolCall]) {
        self.content = content
        self.toolCalls = toolCalls
    }

    init(message: [String: Any]) {
        self.content = Self.content(from: message)
        self.toolCalls = Self.toolCalls(from: message)
    }

    private static func content(from message: [String: Any]) -> String {
        if let content = message["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    var sanitizedAssistantMessage: [String: Any] {
        var sanitized: [String: Any] = [
            "role": "assistant",
            "content": content,
        ]

        let calls = toolCalls.map { toolCall in
            [
                "id": toolCall.id,
                "type": "function",
                "function": [
                    "name": toolCall.name,
                    "arguments": toolCall.argumentsJSON,
                ],
            ]
        }
        if !calls.isEmpty {
            sanitized["tool_calls"] = calls
        }

        return sanitized
    }

    private static func toolCalls(from message: [String: Any]) -> [ToolCall] {
        guard let rawToolCalls = message["tool_calls"] as? [[String: Any]] else {
            return []
        }

        return rawToolCalls.compactMap { item in
            guard let id = item["id"] as? String,
                  let function = item["function"] as? [String: Any],
                  let name = function["name"] as? String else {
                return nil
            }

            let rawArguments = function["arguments"] as? String ?? "{}"
            let argumentsData = Data(rawArguments.utf8)
            let arguments = (try? JSONSerialization.jsonObject(with: argumentsData)) as? [String: Any] ?? [:]
            return ToolCall(id: id, name: name, arguments: arguments, argumentsJSON: rawArguments)
        }
    }
}

private struct ToolCall {
    let id: String
    let name: String
    let arguments: [String: Any]
    let argumentsJSON: String

    var prettyArgumentsJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return argumentsJSON.isEmpty ? "{}" : argumentsJSON
        }
        return text
    }
}

private struct StreamingToolCallBuilder {
    let index: Int
    var id: String?
    var type: String = "function"
    var name: String = ""
    var argumentsJSON: String = ""

    var toolCall: ToolCall {
        let argumentsData = Data((argumentsJSON.isEmpty ? "{}" : argumentsJSON).utf8)
        let arguments = (try? JSONSerialization.jsonObject(with: argumentsData)) as? [String: Any] ?? [:]
        return ToolCall(
            id: id ?? "tool-\(index)",
            name: name,
            arguments: arguments,
            argumentsJSON: argumentsJSON.isEmpty ? "{}" : argumentsJSON
        )
    }
}

private struct ToolExecutionResult {
    let summary: String
    let json: String
    let imageAttachment: ToolImageAttachment?

    init(summary: String, json: String, imageAttachment: ToolImageAttachment? = nil) {
        self.summary = summary
        self.json = json
        self.imageAttachment = imageAttachment
    }
}

private struct ToolImageAttachment {
    let description: String
    let pngData: Data

    var message: [String: Any] {
        [
            "role": "user",
            "content": [
                [
                    "type": "text",
                    "text": description,
                ],
                [
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/png;base64,\(pngData.base64EncodedString())",
                    ],
                ],
            ],
        ]
    }
}

private final class AppToolExecutor {
    private let settings: LocalScreenAgentSettings
    private let captureService: ScreenCaptureService
    private let inputAutomation = InputAutomationService()
    private let terminalService = TerminalCommandService()
    private let groundingClient: GroundingClient
    private let terminalApprovalHandler: LocalScreenAgentRuntime.TerminalApprovalHandler

    init(
        settings: LocalScreenAgentSettings,
        terminalApprovalHandler: @escaping LocalScreenAgentRuntime.TerminalApprovalHandler
    ) {
        self.settings = settings
        self.captureService = ScreenCaptureService()
        self.groundingClient = LocateAnythingClient(configuration: .init(settings: settings))
        self.terminalApprovalHandler = terminalApprovalHandler
    }

    func execute(name: String, arguments: [String: Any]) async throws -> ToolExecutionResult {
        switch name {
        case "observe_screen":
            return try observeScreen(reason: optionalString(named: "reason", in: arguments))
        case "locate_region":
            return try await locateRegion(arguments: arguments)
        case "locate_region_window":
            return try await locateRegionWindow(arguments: arguments)
        case "take_screenshot":
            return try takeScreenshot(arguments: arguments)
        case "click_screen":
            return try clickScreen(arguments: arguments)
        case "type_text":
            return try typeText(arguments: arguments)
        case "press_key":
            return try pressKey(arguments: arguments)
        case "wait":
            return try await wait(arguments: arguments)
        case "run_terminal_command":
            return try await runTerminalCommand(arguments: arguments)
        default:
            throw AgentError.invalidArguments("Unknown app tool: \(name)")
        }
    }

    func observeScreen(reason: String? = nil) throws -> ToolExecutionResult {
        let context = try captureContext()
        let cursor = captureService.currentCursorLocation()
        let frontmostApplication = NSWorkspace.shared.frontmostApplication?.localizedName
        let payload: [String: Any] = [
            "tool": "observe_screen",
            "reason": reason ?? NSNull(),
            "coordinate_space": "one_x_screen_pixels",
            "screen": rectObject(context.fullRect),
            "main_display": [
                "display_bounds": rectObject(context.geometry.bounds),
                "native_pixel_width": rounded(context.geometry.pixelSize.width),
                "native_pixel_height": rounded(context.geometry.pixelSize.height),
                "backing_scale": backingScale(for: context),
            ],
            "cursor": cursor.map { pointObject(oneXScreenPoint(fromDisplayPoint: $0, context: context)) } ?? NSNull(),
            "frontmost_application": frontmostApplication ?? NSNull(),
            "visible_windows": visibleWindowSummaries(in: context),
        ]
        let json = try jsonString(payload)
        let summary = "Observed full 1x screenshot \(context.screenImage.width)x\(context.screenImage.height), frontmost app: \(frontmostApplication ?? "unknown")."
        return ToolExecutionResult(summary: summary, json: json)
    }

    private func locateRegion(arguments: [String: Any]) async throws -> ToolExecutionResult {
        let phrase = try nonEmptyString(named: "phrase", in: arguments)
        let targetKind = optionalString(named: "target_kind", in: arguments) ?? "generic"
        let groundingPhrase = groundingPhrase(for: phrase, targetKind: targetKind)
        let outputType = optionalString(named: "output_type", in: arguments) ?? "point"
        let context = try captureContext()
        let region = try regionRect(named: "region", in: arguments, boundedBy: context.fullRect) ?? context.fullRect
        let located = try await locateInRegion(phrase: groundingPhrase, outputType: outputType, region: region, context: context)

        let payload: [String: Any] = [
            "tool": "locate_region",
            "phrase": phrase,
            "target_kind": targetKind,
            "grounding_phrase": groundingPhrase,
            "screen": rectObject(context.fullRect),
            "source_region": rectObject(region),
            "answer": located.result.answer,
            "local_points": located.result.points.map { pointObject($0.point) },
            "absolute_points": located.absolutePoints.map { pointObject($0.point) },
            "local_boxes": located.result.boxes.map { boxObject($0) },
            "absolute_boxes": located.absoluteBoxes.map { boxObject($0) },
            "recommended_click": located.recommendedPoint.map(pointObject(_:)) ?? NSNull(),
        ]
        let json = try jsonString(payload)
        let summary = located.recommendedPoint.map { "Located `\(phrase)` at \(format(point: $0))." } ?? "LocateAnything returned no target for `\(phrase)`."
        return ToolExecutionResult(summary: summary, json: json)
    }

    private func locateRegionWindow(arguments: [String: Any]) async throws -> ToolExecutionResult {
        let phrase = try nonEmptyString(named: "phrase", in: arguments)
        let targetKind = optionalString(named: "target_kind", in: arguments) ?? "generic"
        let groundingPhrase = groundingPhrase(for: phrase, targetKind: targetKind)
        let outputType = optionalString(named: "output_type", in: arguments) ?? "point"
        let context = try captureContext()
        let window = try resolveWindow(in: arguments, context: context)
        let located = try await locateInRegion(phrase: groundingPhrase, outputType: outputType, region: window.oneXRect, context: context)

        let payload: [String: Any] = [
            "tool": "locate_region_window",
            "phrase": phrase,
            "target_kind": targetKind,
            "grounding_phrase": groundingPhrase,
            "screen": rectObject(context.fullRect),
            "window": windowObject(window),
            "source_region": rectObject(window.oneXRect),
            "answer": located.result.answer,
            "local_points": located.result.points.map { pointObject($0.point) },
            "absolute_points": located.absolutePoints.map { pointObject($0.point) },
            "local_boxes": located.result.boxes.map { boxObject($0) },
            "absolute_boxes": located.absoluteBoxes.map { boxObject($0) },
            "recommended_click": located.recommendedPoint.map(pointObject(_:)) ?? NSNull(),
        ]
        let json = try jsonString(payload)
        let windowLabel = window.owner ?? window.title ?? "window"
        let summary = located.recommendedPoint.map {
            "Located `\(phrase)` in \(windowLabel) at \(format(point: $0))."
        } ?? "LocateAnything returned no target for `\(phrase)` in \(windowLabel)."
        return ToolExecutionResult(summary: summary, json: json)
    }

    private func takeScreenshot(arguments: [String: Any]) throws -> ToolExecutionResult {
        let scope = optionalString(named: "scope", in: arguments) ?? "full_screen"
        let includeImage = optionalBool(named: "include_image", in: arguments) ?? true
        let context = try captureContext()

        let sourceRegion: CGRect
        let window: VisibleWindow?
        switch scope {
        case "full_screen":
            sourceRegion = context.fullRect
            window = nil
        case "window":
            let resolvedWindow = try resolveWindow(in: arguments, context: context)
            sourceRegion = resolvedWindow.oneXRect
            window = resolvedWindow
        default:
            throw AgentError.invalidArguments("`scope` must be `full_screen` or `window`.")
        }

        let image = sourceRegion == context.fullRect
            ? context.screenImage
            : try captureService.crop(context.screenImage, to: sourceRegion)
        let pngData = try captureService.pngData(for: image)
        let payload: [String: Any] = [
            "tool": "take_screenshot",
            "scope": scope,
            "coordinate_space": "one_x_screen_pixels",
            "screen": rectObject(context.fullRect),
            "source_region": rectObject(sourceRegion),
            "window": window.map(windowObject(_:)) ?? NSNull(),
            "image_width": image.width,
            "image_height": image.height,
            "image_attached": includeImage,
        ]

        let summary = scope == "window"
            ? "Captured window screenshot \(image.width)x\(image.height).\(includeImage ? " Image attached to model." : "")"
            : "Captured full-screen screenshot \(image.width)x\(image.height).\(includeImage ? " Image attached to model." : "")"

        let attachment = includeImage
            ? ToolImageAttachment(
                description: "Screenshot from `take_screenshot` in 1x screen coordinates. Source region: \(rectObject(sourceRegion)).",
                pngData: pngData
            )
            : nil

        return ToolExecutionResult(
            summary: summary,
            json: try jsonString(payload),
            imageAttachment: attachment
        )
    }

    private func locateInRegion(
        phrase: String,
        outputType: String,
        region: CGRect,
        context: AppCaptureContext
    ) async throws -> LocatedRegionResult {
        let image = try captureService.crop(context.screenImage, to: region)
        let pngData = try captureService.pngData(for: image)
        let result = try await groundingClient.locateGUI(pngData: pngData, phrase: phrase, outputType: outputType)

        let absoluteBoxes = result.boxes.map { box in
            GroundingBox(
                x1: region.origin.x + box.x1,
                y1: region.origin.y + box.y1,
                x2: region.origin.x + box.x2,
                y2: region.origin.y + box.y2
            )
        }
        let absolutePoints = result.points.map { point in
            GroundingPoint(x: region.origin.x + point.x, y: region.origin.y + point.y)
        }
        let recommendedPoint: CGPoint? = absolutePoints.first?.point ?? absoluteBoxes.first.map { box in
            CGPoint(x: box.rect.midX, y: box.rect.midY)
        }

        return LocatedRegionResult(
            result: result,
            absoluteBoxes: absoluteBoxes,
            absolutePoints: absolutePoints,
            recommendedPoint: recommendedPoint
        )
    }

    private func groundingPhrase(for phrase: String, targetKind: String) -> String {
        switch targetKind {
        case "text_input":
            return """
            \(phrase). Locate the editable text input area where typed text appears. Do not locate the static label text; if there is a label, choose the blank/editable area immediately after or below that label.
            """
        default:
            return phrase
        }
    }

    private func clickScreen(arguments: [String: Any]) throws -> ToolExecutionResult {
        let context = try geometryContext()
        let fullRect = CGRect(origin: .zero, size: context.screenSize)
        let absolutePoint = try point(xKey: "x", yKey: "y", in: arguments, bounds: fullRect.size)
        let screenPoint = screenPoint(forImagePoint: absolutePoint, imageSize: context.screenSize, geometry: context.geometry)
        try inputAutomation.click(at: screenPoint)

        let payload: [String: Any] = [
            "tool": "click_screen",
            "screen": rectObject(fullRect),
            "absolute_point": pointObject(absolutePoint),
            "status": "clicked",
        ]
        return ToolExecutionResult(
            summary: "Clicked \(format(point: absolutePoint)).",
            json: try jsonString(payload)
        )
    }

    private func typeText(arguments: [String: Any]) throws -> ToolExecutionResult {
        let text = try nonEmptyString(named: "text", in: arguments)
        try inputAutomation.typeText(text)

        let payload: [String: Any] = [
            "tool": "type_text",
            "character_count": text.count,
            "status": "typed",
        ]
        return ToolExecutionResult(
            summary: "Typed \(text.count) character(s).",
            json: try jsonString(payload)
        )
    }

    private func pressKey(arguments: [String: Any]) throws -> ToolExecutionResult {
        let key = try nonEmptyString(named: "key", in: arguments)
        try inputAutomation.pressKey(sequence: key)

        let payload: [String: Any] = [
            "tool": "press_key",
            "key": key,
            "status": "pressed",
        ]
        return ToolExecutionResult(
            summary: "Pressed \(key).",
            json: try jsonString(payload)
        )
    }

    private func wait(arguments: [String: Any]) async throws -> ToolExecutionResult {
        let seconds = optionalDouble(named: "seconds", in: arguments) ?? 0.5
        guard seconds >= 0.1, seconds <= 5 else {
            throw AgentError.invalidArguments("`seconds` must be between 0.1 and 5.")
        }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))

        let payload: [String: Any] = [
            "tool": "wait",
            "seconds": seconds,
            "reason": optionalString(named: "reason", in: arguments) ?? NSNull(),
            "status": "waited",
        ]
        return ToolExecutionResult(
            summary: "Waited \(String(format: "%.1f", seconds))s.",
            json: try jsonString(payload)
        )
    }

    private func runTerminalCommand(arguments: [String: Any]) async throws -> ToolExecutionResult {
        let command = try nonEmptyString(named: "command", in: arguments)
        let workingDirectory = try workingDirectory(from: arguments)
        let timeoutSeconds = try terminalTimeoutSeconds(from: arguments)
        let approvalRequest = LocalScreenAgentTerminalCommandApprovalRequest(
            command: command,
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds
        )

        guard await terminalApprovalHandler(approvalRequest) else {
            let payload: [String: Any] = [
                "tool": "run_terminal_command",
                "approved": false,
                "command": command,
                "working_directory": workingDirectory,
                "timeout_seconds": timeoutSeconds,
                "status": "denied_by_user",
            ]
            return ToolExecutionResult(
                summary: "Terminal command denied by user.",
                json: try jsonString(payload)
            )
        }

        let result = try await terminalService.run(
            command: command,
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds
        )

        let payload: [String: Any] = [
            "tool": "run_terminal_command",
            "approved": true,
            "command": command,
            "working_directory": workingDirectory,
            "timeout_seconds": timeoutSeconds,
            "exit_code": Int(result.exitCode),
            "timed_out": result.timedOut,
            "stdout": result.stdout,
            "stderr": result.stderr,
            "stdout_truncated": result.stdoutTruncated,
            "stderr_truncated": result.stderrTruncated,
        ]
        return ToolExecutionResult(
            summary: terminalSummary(command: command, result: result),
            json: try jsonString(payload)
        )
    }

    private func captureContext() throws -> AppCaptureContext {
        let snapshot = try captureService.captureMainDisplay()
        let geometry = captureService.mainDisplayGeometry()
        let oneXImage = try captureService.resizedToExactSize(snapshot.image, size: geometry.bounds.size)
        return AppCaptureContext(
            geometry: geometry,
            screenImage: oneXImage,
            fullRect: CGRect(origin: .zero, size: CGSize(width: oneXImage.width, height: oneXImage.height))
        )
    }

    private func geometryContext() throws -> AppGeometryContext {
        let geometry = captureService.mainDisplayGeometry()
        return AppGeometryContext(
            geometry: geometry,
            screenSize: geometry.bounds.size
        )
    }

    private func screenPoint(forImagePoint imagePoint: CGPoint, imageSize: CGSize, geometry: DisplayGeometry) -> CGPoint {
        let normalizedX = imagePoint.x / imageSize.width
        let normalizedY = imagePoint.y / imageSize.height
        return CGPoint(
            x: geometry.bounds.minX + (normalizedX * geometry.bounds.width),
            y: geometry.bounds.minY + (normalizedY * geometry.bounds.height)
        )
    }

    private func regionRect(named key: String, in arguments: [String: Any], boundedBy bounds: CGRect) throws -> CGRect? {
        guard let rawRegion = arguments[key] else {
            return nil
        }
        guard let region = rawRegion as? [String: Any] else {
            throw AgentError.invalidArguments("`\(key)` must be an object with x, y, width, and height.")
        }

        let rect = CGRect(
            x: try number(named: "x", in: region),
            y: try number(named: "y", in: region),
            width: try positiveNumber(named: "width", in: region),
            height: try positiveNumber(named: "height", in: region)
        )
        let boundedRect = rect.intersection(bounds)
        guard !boundedRect.isNull,
              boundedRect.width > 0,
              boundedRect.height > 0 else {
            return bounds
        }
        return boundedRect.integral
    }

    private func point(xKey: String, yKey: String, in arguments: [String: Any], bounds: CGSize) throws -> CGPoint {
        let x = try number(named: xKey, in: arguments)
        let y = try number(named: yKey, in: arguments)
        guard x >= 0, y >= 0, x <= bounds.width, y <= bounds.height else {
            throw AgentError.invalidArguments("Point \(x), \(y) is outside the target region.")
        }
        return CGPoint(x: x, y: y)
    }

    private func resolveWindow(in arguments: [String: Any], context: AppCaptureContext) throws -> VisibleWindow {
        let windows = visibleWindows(in: context)
        guard !windows.isEmpty else {
            throw AgentError.toolExecution("No visible windows were found.")
        }

        if let requestedWindowID = optionalInt(named: "window_id", in: arguments) {
            guard let window = windows.first(where: { $0.id == requestedWindowID }) else {
                throw AgentError.invalidArguments("No visible window matched window_id \(requestedWindowID).")
            }
            return window
        }

        let appName = optionalString(named: "app_name", in: arguments)
        let windowTitle = optionalString(named: "window_title", in: arguments)
        let frontmostApplication = NSWorkspace.shared.frontmostApplication?.localizedName

        let effectiveAppName = appName ?? frontmostApplication
        let matches = windows.filter { window in
            let ownerMatches = effectiveAppName.map { expected in
                window.owner?.localizedCaseInsensitiveContains(expected) == true
            } ?? true
            let titleMatches = windowTitle.map { expected in
                window.title?.localizedCaseInsensitiveContains(expected) == true
            } ?? true
            return ownerMatches && titleMatches
        }

        guard let match = matches.first else {
            let appDescription = effectiveAppName ?? "any app"
            let titleDescription = windowTitle ?? "any title"
            throw AgentError.invalidArguments("No visible window matched app `\(appDescription)` and title `\(titleDescription)`.")
        }
        return match
    }

    private func workingDirectory(from arguments: [String: Any]) throws -> String {
        let rawDirectory = optionalString(named: "working_directory", in: arguments)
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let expandedDirectory = (rawDirectory as NSString).expandingTildeInPath

        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: expandedDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AgentError.invalidArguments("`working_directory` must be an existing directory.")
        }

        return expandedDirectory
    }

    private func terminalTimeoutSeconds(from arguments: [String: Any]) throws -> Double {
        let timeout = optionalDouble(named: "timeout_seconds", in: arguments) ?? 30
        guard timeout >= 1, timeout <= 300 else {
            throw AgentError.invalidArguments("`timeout_seconds` must be between 1 and 300.")
        }
        return timeout
    }

    private func optionalInt(named key: String, in dictionary: [String: Any]) -> Int? {
        if let value = dictionary[key] as? Int {
            return value
        }
        if let value = dictionary[key] as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private func optionalBool(named key: String, in dictionary: [String: Any]) -> Bool? {
        if let value = dictionary[key] as? Bool {
            return value
        }
        if let value = dictionary[key] as? NSNumber {
            return value.boolValue
        }
        return nil
    }

    private func number(named key: String, in dictionary: [String: Any]) throws -> CGFloat {
        if let value = dictionary[key] as? Double {
            return CGFloat(value)
        }
        if let value = dictionary[key] as? Int {
            return CGFloat(value)
        }
        if let value = dictionary[key] as? NSNumber {
            return CGFloat(value.doubleValue)
        }
        throw AgentError.invalidArguments("`\(key)` must be a number.")
    }

    private func optionalDouble(named key: String, in dictionary: [String: Any]) -> Double? {
        if let value = dictionary[key] as? Double {
            return value
        }
        if let value = dictionary[key] as? Int {
            return Double(value)
        }
        if let value = dictionary[key] as? NSNumber {
            return value.doubleValue
        }
        return nil
    }

    private func positiveNumber(named key: String, in dictionary: [String: Any]) throws -> CGFloat {
        let value = try number(named: key, in: dictionary)
        guard value > 0 else {
            throw AgentError.invalidArguments("`\(key)` must be greater than zero.")
        }
        return value
    }

    private func nonEmptyString(named key: String, in dictionary: [String: Any]) throws -> String {
        guard let value = optionalString(named: key, in: dictionary) else {
            throw AgentError.invalidArguments("`\(key)` must be a non-empty string.")
        }
        return value
    }

    private func optionalString(named key: String, in dictionary: [String: Any]) -> String? {
        guard let value = dictionary[key] as? String else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func rectObject(_ rect: CGRect) -> [String: Any] {
        [
            "x": rounded(rect.origin.x),
            "y": rounded(rect.origin.y),
            "width": rounded(rect.width),
            "height": rounded(rect.height),
        ]
    }

    private func pointObject(_ point: CGPoint) -> [String: Any] {
        [
            "x": rounded(point.x),
            "y": rounded(point.y),
        ]
    }

    private func boxObject(_ box: GroundingBox) -> [String: Any] {
        [
            "x1": rounded(box.x1),
            "y1": rounded(box.y1),
            "x2": rounded(box.x2),
            "y2": rounded(box.y2),
            "rect": rectObject(box.rect),
        ]
    }

    private func visibleWindowSummaries(in context: AppCaptureContext) -> [[String: Any]] {
        visibleWindows(in: context).map(windowObject(_:))
    }

    private func visibleWindows(in context: AppCaptureContext) -> [VisibleWindow] {
        guard let rawWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        return rawWindows.compactMap { window -> VisibleWindow? in
            let layer = intValue(window[kCGWindowLayer as String])
            guard layer == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = windowRect(from: bounds),
                  rect.intersects(context.geometry.bounds) else {
                return nil
            }

            let owner = window[kCGWindowOwnerName as String] as? String
            let title = window[kCGWindowName as String] as? String
            guard owner != nil || title != nil else {
                return nil
            }

            return VisibleWindow(
                id: intValue(window[kCGWindowNumber as String]),
                owner: owner,
                title: title,
                displayRect: rect,
                oneXRect: oneXScreenRect(fromDisplayRect: rect, context: context)
            )
        }
        .prefix(12)
        .map { $0 }
    }

    private func windowObject(_ window: VisibleWindow) -> [String: Any] {
        [
            "window_id": window.id ?? NSNull(),
            "owner": window.owner ?? NSNull(),
            "title": window.title ?? NSNull(),
            "display_bounds": rectObject(window.displayRect),
            "bounds": rectObject(window.oneXRect),
        ]
    }

    private func oneXScreenRect(fromDisplayRect rect: CGRect, context: AppCaptureContext) -> CGRect {
        let displayBounds = context.geometry.bounds
        let fullRect = context.fullRect
        guard displayBounds.width > 0, displayBounds.height > 0 else {
            return fullRect
        }

        let scaled = CGRect(
            x: ((rect.minX - displayBounds.minX) / displayBounds.width) * fullRect.width,
            y: ((rect.minY - displayBounds.minY) / displayBounds.height) * fullRect.height,
            width: (rect.width / displayBounds.width) * fullRect.width,
            height: (rect.height / displayBounds.height) * fullRect.height
        )
        let bounded = scaled.intersection(fullRect)
        return bounded.isNull ? fullRect : bounded.integral
    }

    private func oneXScreenPoint(fromDisplayPoint point: CGPoint, context: AppCaptureContext) -> CGPoint {
        let displayBounds = context.geometry.bounds
        let fullRect = context.fullRect
        guard displayBounds.width > 0, displayBounds.height > 0 else {
            return .zero
        }
        return CGPoint(
            x: ((point.x - displayBounds.minX) / displayBounds.width) * fullRect.width,
            y: ((point.y - displayBounds.minY) / displayBounds.height) * fullRect.height
        )
    }

    private func backingScale(for context: AppCaptureContext) -> Double {
        guard context.geometry.bounds.width > 0 else {
            return 1
        }
        let scale = context.geometry.pixelSize.width / context.geometry.bounds.width
        return Double(round(scale * 100) / 100)
    }

    private func windowRect(from bounds: [String: Any]) -> CGRect? {
        guard let x = numberValue(bounds["X"]),
              let y = numberValue(bounds["Y"]),
              let width = numberValue(bounds["Width"]),
              let height = numberValue(bounds["Height"]),
              width > 0,
              height > 0 else {
            return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int {
            return value
        }
        if let value = value as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private func numberValue(_ value: Any?) -> CGFloat? {
        if let value = value as? Double {
            return CGFloat(value)
        }
        if let value = value as? Int {
            return CGFloat(value)
        }
        if let value = value as? NSNumber {
            return CGFloat(value.doubleValue)
        }
        return nil
    }

    private func rounded(_ value: CGFloat) -> Int {
        Int(value.rounded())
    }

    private func format(point: CGPoint) -> String {
        "(\(rounded(point.x)), \(rounded(point.y)))"
    }

    private func terminalSummary(command: String, result: TerminalCommandResult) -> String {
        let status = result.timedOut
            ? "timed out with exit code \(result.exitCode)"
            : "exited with code \(result.exitCode)"
        var lines = [
            "Terminal command \(status).",
            "$ \(command)",
        ]

        if result.stdout.isEmpty && result.stderr.isEmpty {
            lines.append("No output.")
        }
        if !result.stdout.isEmpty {
            lines.append("stdout:\n\(summaryOutput(result.stdout, truncated: result.stdoutTruncated))")
        }
        if !result.stderr.isEmpty {
            lines.append("stderr:\n\(summaryOutput(result.stderr, truncated: result.stderrTruncated))")
        }

        return lines.joined(separator: "\n")
    }

    private func summaryOutput(_ text: String, truncated: Bool) -> String {
        let maxCharacters = 2_000
        let clipped: String
        if text.count > maxCharacters {
            let endIndex = text.index(text.startIndex, offsetBy: maxCharacters)
            clipped = String(text[..<endIndex])
        } else {
            clipped = text
        }

        if truncated || text.count > maxCharacters {
            return "\(clipped)\n[truncated]"
        }
        return clipped
    }

    private func jsonString(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

private struct AppCaptureContext {
    let geometry: DisplayGeometry
    let screenImage: CGImage
    let fullRect: CGRect
}

private struct AppGeometryContext {
    let geometry: DisplayGeometry
    let screenSize: CGSize
}

private struct VisibleWindow {
    let id: Int?
    let owner: String?
    let title: String?
    let displayRect: CGRect
    let oneXRect: CGRect
}

private struct LocatedRegionResult {
    let result: GroundingResult
    let absoluteBoxes: [GroundingBox]
    let absolutePoints: [GroundingPoint]
    let recommendedPoint: CGPoint?
}

private extension LocateAnythingConfiguration {
    init(settings: LocalScreenAgentSettings) {
        self.init(
            requestTimeoutSeconds: settings.requestTimeoutSeconds,
            baseURL: settings.groundingEndpoint,
            groundingTemperature: settings.groundingTemperature,
            groundingGenerationMode: settings.groundingGenerationMode,
            groundingMaxNewTokens: settings.groundingMaxNewTokens
        )
    }
}
