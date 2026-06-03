import Foundation

enum AgentError: LocalizedError {
    case configuration(String)
    case invalidArguments(String)
    case toolExecution(String)
    case capture(String)
    case permission(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .configuration(let message),
             .invalidArguments(let message),
             .toolExecution(let message),
             .capture(let message),
             .permission(let message),
             .network(let message):
            return message
        }
    }
}
