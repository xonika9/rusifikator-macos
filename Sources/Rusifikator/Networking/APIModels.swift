import Foundation

struct ChatCompletionRequest: Codable, Sendable {
    let model: String
    let messages: [Message]
    let stream: Bool

    struct Message: Codable, Sendable {
        let role: Role
        let content: String
    }

    enum Role: String, Codable, Sendable {
        case system
        case user
    }
}

struct ChatCompletionResponse: Decodable, Sendable {
    let choices: [Choice]

    struct Choice: Decodable, Sendable {
        let index: Int
        let message: Message
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index
            case message
            case finishReason = "finish_reason"
        }
    }

    struct Message: Decodable, Sendable {
        let content: String
        let toolCalls: [IgnoredValue]?
        let functionCall: IgnoredValue?

        enum CodingKeys: String, CodingKey {
            case content
            case toolCalls = "tool_calls"
            case functionCall = "function_call"
        }
    }

    struct IgnoredValue: Decodable, Sendable {}
}

enum ChatCompletionValidation {
    static let acceptedFinishReason = "stop"

    static func validateChoice(
        index: Int,
        hasToolCalls: Bool,
        hasFunctionCall: Bool,
        error: APIError
    ) throws {
        guard index == 0, !hasToolCalls, !hasFunctionCall else {
            throw error
        }
    }

    static func validateFinishReason(_ reason: String, error: APIError) throws {
        guard reason == acceptedFinishReason else {
            throw error
        }
    }

    static func validateFinalChoice(
        index: Int,
        finishReason: String?,
        hasToolCalls: Bool,
        hasFunctionCall: Bool,
        error: APIError
    ) throws {
        try validateChoice(
            index: index,
            hasToolCalls: hasToolCalls,
            hasFunctionCall: hasFunctionCall,
            error: error
        )
        guard let finishReason else {
            throw error
        }
        try validateFinishReason(finishReason, error: error)
    }
}
