import Foundation
import LocalScreenAgentCore

struct ChatMessage: Identifiable, Equatable {
    enum Role {
        case user
        case assistant
        case tool
        case error
    }

    let id = UUID()
    let role: Role
    let text: String
    let date = Date()
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = [
        ChatMessage(role: .assistant, text: "Ready.")
    ]
    @Published var input = ""
    @Published var isRunning = false

    func send(settings: LocalScreenAgentSettings) {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning else {
            return
        }

        input = ""
        messages.append(ChatMessage(role: .user, text: prompt))
        isRunning = true

        Task {
            do {
                let runtime = LocalScreenAgentRuntime(settings: settings)
                let answer = try await runtime.run(prompt: prompt) { [weak self] event in
                    Task { @MainActor in
                        switch event.kind {
                        case .status:
                            break
                        case .tool:
                            self?.messages.append(ChatMessage(role: .tool, text: event.text))
                        }
                    }
                }
                messages.append(ChatMessage(role: .assistant, text: answer))
            } catch {
                messages.append(ChatMessage(role: .error, text: error.localizedDescription))
            }
            isRunning = false
        }
    }
}
