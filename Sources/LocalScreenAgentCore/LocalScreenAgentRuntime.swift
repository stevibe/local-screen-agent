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
    public var groundingOutputType: String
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
        groundingOutputType: String = "point",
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
        self.groundingOutputType = groundingOutputType
        self.maxToolIterations = maxToolIterations
    }
}

public final class LocalScreenAgentRuntime {
    public typealias EventHandler = @Sendable (LocalScreenAgentRuntimeEvent) -> Void

    private let settings: LocalScreenAgentSettings
    private let toolExecutor: AppToolExecutor

    public init(settings: LocalScreenAgentSettings) {
        self.settings = settings
        self.toolExecutor = AppToolExecutor(settings: settings)
    }

    public func run(prompt: String, eventHandler: @escaping EventHandler = { _ in }) async throws -> String {
        let client = MainModelToolClient(settings: settings)
        return try await client.run(prompt: prompt, toolExecutor: toolExecutor, eventHandler: eventHandler)
    }
}

public struct LocalScreenAgentRuntimeEvent: Sendable {
    public enum Kind: Sendable {
        case status
        case tool
    }

    public let kind: Kind
    public let text: String

    public static func status(_ text: String) -> LocalScreenAgentRuntimeEvent {
        LocalScreenAgentRuntimeEvent(kind: .status, text: text)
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
                "content": Self.systemPrompt,
            ],
            [
                "role": "user",
                "content": prompt,
            ],
        ]

        eventHandler(.tool("Calling observe_screen"))
        let initialObservation = try toolExecutor.observeScreen(reason: "Initial full-screen state before responding to the user request.")
        eventHandler(.tool(initialObservation.summary))
        messages.append([
            "role": "user",
            "content": """
            Initial screen observation from an automatic full 1x screenshot:
            \(initialObservation.json)

            Use this current state before deciding which UI targets to locate or click.
            """,
        ])

        for iteration in 1...settings.maxToolIterations {
            eventHandler(.status("Main model step \(iteration)"))
            let response = try await complete(messages: messages)
            let content = response.content

            if response.toolCalls.isEmpty {
                return content.isEmpty ? "Done." : content
            }

            messages.append(response.sanitizedAssistantMessage)

            for toolCall in response.toolCalls {
                eventHandler(.tool("Calling \(toolCall.name)"))
                let toolResult = try await toolExecutor.execute(name: toolCall.name, arguments: toolCall.arguments)
                eventHandler(.tool(toolResult.summary))
                messages.append([
                    "role": "tool",
                    "tool_call_id": toolCall.id,
                    "content": toolResult.json,
                ])
            }
        }

        return "Stopped after \(settings.maxToolIterations) tool iteration(s)."
    }

    private func complete(messages: [[String: Any]]) async throws -> ModelResponse {
        let requestURL = try chatCompletionsURL(from: settings.mainEndpoint)
        let payload: [String: Any] = [
            "model": settings.mainModel,
            "temperature": settings.mainTemperature,
            "max_tokens": settings.mainMaxTokens,
            "messages": messages,
            "tools": Self.toolDefinitions(),
            "tool_choice": "auto",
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

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AgentError.network("Main model call returned a non-HTTP response.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let responseBody = String(data: data, encoding: .utf8) ?? "<non-utf8 response>"
            throw AgentError.network("Main model call failed with HTTP \(httpResponse.statusCode): \(responseBody)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw AgentError.network("Main model response did not include `choices[0].message`.")
        }

        return ModelResponse(message: message)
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

    private static let systemPrompt = """
    You are controlling the user's visible macOS screen through tools.

    The runtime automatically captures the full current screen before your first model step and provides that observation in the conversation.
    Use that initial screen observation before deciding what to locate or click.
    If the visible screen changes after a click or if you are unsure what is currently visible, call `observe_screen` before choosing the next target.
    Use `locate_region` to find visible UI targets from natural language. It captures the full screen downsampled to 1x and returns coordinates in 1x screenshot pixels.
    For the first search for a target, omit `region` so `locate_region` searches the full 1x screenshot.
    Use `click_screen` to click returned 1x screenshot coordinates. Pass the absolute `recommended_click` point from `locate_region` directly as `x` and `y`.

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
                            "region": regionSchema(),
                        ],
                        "required": ["phrase"],
                    ],
                ],
            ],
            [
                "type": "function",
                "function": [
                    "name": "click_screen",
                    "description": "Click an absolute 1x screenshot coordinate returned by locate_region.",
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
}

private struct ModelResponse {
    let message: [String: Any]

    var content: String {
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

    var toolCalls: [ToolCall] {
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
}

private struct ToolExecutionResult {
    let summary: String
    let json: String
}

private final class AppToolExecutor {
    private let settings: LocalScreenAgentSettings
    private let captureService: ScreenCaptureService
    private let inputAutomation = InputAutomationService()
    private let groundingClient: GroundingClient

    init(settings: LocalScreenAgentSettings) {
        self.settings = settings
        self.captureService = ScreenCaptureService()
        self.groundingClient = LocateAnythingClient(configuration: .init(settings: settings))
    }

    func execute(name: String, arguments: [String: Any]) async throws -> ToolExecutionResult {
        switch name {
        case "observe_screen":
            return try observeScreen(reason: optionalString(named: "reason", in: arguments))
        case "locate_region":
            return try await locateRegion(arguments: arguments)
        case "click_screen":
            return try clickScreen(arguments: arguments)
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
        let outputType = optionalString(named: "output_type", in: arguments) ?? settings.groundingOutputType
        let context = try captureContext()
        let region = try regionRect(named: "region", in: arguments, boundedBy: context.fullRect) ?? context.fullRect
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

        let payload: [String: Any] = [
            "tool": "locate_region",
            "phrase": phrase,
            "screen": rectObject(context.fullRect),
            "source_region": rectObject(region),
            "answer": result.answer,
            "local_points": result.points.map { pointObject($0.point) },
            "absolute_points": absolutePoints.map { pointObject($0.point) },
            "local_boxes": result.boxes.map { boxObject($0) },
            "absolute_boxes": absoluteBoxes.map { boxObject($0) },
            "recommended_click": recommendedPoint.map(pointObject(_:)) ?? NSNull(),
        ]
        let json = try jsonString(payload)
        let summary = recommendedPoint.map { "Located `\(phrase)` at \(format(point: $0))." } ?? "LocateAnything returned no target for `\(phrase)`."
        return ToolExecutionResult(summary: summary, json: json)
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
        guard let rawWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        return rawWindows.compactMap { window -> [String: Any]? in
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

            return [
                "owner": owner ?? NSNull(),
                "title": title ?? NSNull(),
                "bounds": rectObject(oneXScreenRect(fromDisplayRect: rect, context: context)),
            ]
        }
        .prefix(12)
        .map { $0 }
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
