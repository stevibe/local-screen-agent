import Foundation
import LocalScreenAgentCore

struct ChatMessage: Identifiable, Equatable {
    enum Role {
        case user
        case assistant
        case thinking
        case tool
        case error
    }

    let id: UUID
    let role: Role
    var text: String
    var isCollapsed: Bool
    var isActive: Bool
    let date: Date

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        isCollapsed: Bool = false,
        isActive: Bool = false,
        date: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.isCollapsed = isCollapsed
        self.isActive = isActive
        self.date = date
    }
}

struct PendingTerminalApproval: Identifiable {
    let request: LocalScreenAgentTerminalCommandApprovalRequest
    let continuation: CheckedContinuation<Bool, Never>

    var id: UUID {
        request.id
    }
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = [
        ChatMessage(role: .assistant, text: "Ready.")
    ]
    @Published var input = ""
    @Published var isRunning = false
    @Published private(set) var pendingTerminalApproval: PendingTerminalApproval?
    private var currentTask: Task<Void, Never>?
    private var activeThinkingMessageID: UUID?
    private var activeAssistantMessageID: UUID?
    private var activeToolMessageID: UUID?

    func send(settings: LocalScreenAgentSettings) {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning else {
            return
        }

        input = ""
        messages.append(ChatMessage(role: .user, text: prompt))
        let thinkingID = UUID()
        activeThinkingMessageID = thinkingID
        activeAssistantMessageID = nil
        messages.append(ChatMessage(id: thinkingID, role: .thinking, text: "Starting...", isCollapsed: false))
        isRunning = true

        let task = Task {
            defer {
                finishRun()
            }

            do {
                let runtime = LocalScreenAgentRuntime(
                    settings: settings,
                    terminalApprovalHandler: { [weak self] request in
                        guard let self else {
                            return false
                        }
                        return await self.requestTerminalApproval(request)
                    }
                )
                let answer = try await runtime.run(prompt: prompt) { [weak self] event in
                    guard let self else {
                        return
                    }
                    switch event.kind {
                    case .status:
                        self.appendThinkingLine(event.text)
                    case .thinkingDelta:
                        self.appendThinkingDelta(event.text)
                    case .thinkingCompleted:
                        self.collapseThinking()
                    case .assistantDelta:
                        self.appendAssistantDelta(event.text)
                    case .tool:
                        self.appendToolEvent(event.text)
                    }
                }
                if activeAssistantMessageID == nil {
                    messages.append(ChatMessage(role: .assistant, text: answer))
                }
            } catch is CancellationError {
                messages.append(ChatMessage(role: .assistant, text: "Stopped."))
            } catch {
                messages.append(ChatMessage(role: .error, text: error.localizedDescription))
            }
        }
        currentTask = task
    }

    func stop() {
        guard isRunning else {
            return
        }

        currentTask?.cancel()
        resolveTerminalApproval(approved: false)
    }

    func clearHistory() {
        guard !isRunning else {
            return
        }
        messages = [
            ChatMessage(role: .assistant, text: "Ready.")
        ]
    }

    func toggleMessageCollapse(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        messages[index].isCollapsed.toggle()
    }

    func resolveTerminalApproval(approved: Bool) {
        guard let approval = pendingTerminalApproval else {
            return
        }
        pendingTerminalApproval = nil
        approval.continuation.resume(returning: approved)
    }

    private func requestTerminalApproval(_ request: LocalScreenAgentTerminalCommandApprovalRequest) async -> Bool {
        await withCheckedContinuation { continuation in
            if let existingApproval = pendingTerminalApproval {
                existingApproval.continuation.resume(returning: false)
            }
            pendingTerminalApproval = PendingTerminalApproval(
                request: request,
                continuation: continuation
            )
        }
    }

    private func appendThinkingLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        appendThinkingDelta("\n\(trimmed)\n")
    }

    private func appendThinkingDelta(_ delta: String) {
        guard !delta.isEmpty else {
            return
        }
        guard let id = activeThinkingMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else {
            let id = UUID()
            activeThinkingMessageID = id
            messages.append(ChatMessage(id: id, role: .thinking, text: delta, isCollapsed: false))
            return
        }

        if messages[index].text == "Starting..." {
            messages[index].text = delta.trimmingLeadingNewlines()
        } else {
            messages[index].text += delta
        }
    }

    private func appendAssistantDelta(_ delta: String) {
        guard !delta.isEmpty else {
            return
        }
        if let id = activeAssistantMessageID,
           let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index].text += delta
            return
        }

        let id = UUID()
        activeAssistantMessageID = id
        messages.append(ChatMessage(id: id, role: .assistant, text: delta))
    }

    private func appendToolEvent(_ text: String) {
        if text.hasPrefix("Calling ") {
            markActiveToolComplete()
            let id = UUID()
            activeToolMessageID = id
            messages.append(ChatMessage(id: id, role: .tool, text: text, isActive: true))
        } else {
            markActiveToolComplete()
            messages.append(ChatMessage(role: .tool, text: text))
        }
    }

    private func markActiveToolComplete() {
        guard let id = activeToolMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else {
            activeToolMessageID = nil
            return
        }
        messages[index].isActive = false
        activeToolMessageID = nil
    }

    private func collapseThinking() {
        guard let id = activeThinkingMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        messages[index].isCollapsed = true
    }

    private func finishRun() {
        collapseThinking()
        isRunning = false
        currentTask = nil
        activeThinkingMessageID = nil
        activeAssistantMessageID = nil
        markActiveToolComplete()
        if pendingTerminalApproval != nil {
            resolveTerminalApproval(approved: false)
        }
    }
}

private extension String {
    func trimmingLeadingNewlines() -> String {
        var result = self
        while result.first?.isNewline == true {
            result.removeFirst()
        }
        return result
    }
}
