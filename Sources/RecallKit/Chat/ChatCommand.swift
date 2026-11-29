import Foundation

/// Composer suggestions and local execution share the same command definitions.
public enum ChatCommand: String, CaseIterable, Identifiable, Sendable {
    case clear = "/clear"
    case compact = "/compact"
    case remind = "/remind"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .clear: RecallLocalization.both("清空会话", "Clear session")
        case .compact: RecallLocalization.both("压缩上下文", "Compact context")
        case .remind: RecallLocalization.both("创建定时提醒", "Schedule reminder")
        }
    }
    public var detail: String {
        switch self {
        case .clear: RecallLocalization.both("清空当前聊天记录和上下文", "Clear messages and context in this chat")
        case .compact: RecallLocalization.both("将当前对话压缩为摘要，保留记录并节省后续上下文", "Condense conversation into a summary while keeping messages")
        case .remind: RecallLocalization.both("直接安排提醒，如 /remind 明天 09:00 完成任务", "Schedule a reminder, e.g. /remind tomorrow 09:00 finish task")
        }
    }
    public var symbol: String {
        switch self {
        case .clear: "eraser"
        case .compact: "arrow.down.right.and.arrow.up.left"
        case .remind: "bell.badge"
        }
    }

    public static func parse(_ input: String) -> ChatCommand? {
        ChatCommand(rawValue: input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Parses `/compact` or `/compact <focus>` and returns the optional focus hint (`""` when omitted).
    public static func compactFocus(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isNewline) else { return nil }
        if trimmed.lowercased() == ChatCommand.compact.rawValue {
            return ""
        }
        let prefix = ChatCommand.compact.rawValue
        guard trimmed.lowercased().hasPrefix(prefix) else { return nil }
        let remainder = trimmed.dropFirst(prefix.count)
        guard let first = remainder.first, first.isWhitespace else { return nil }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func suggestions(for input: String) -> [ChatCommand] {
        guard !input.contains(where: \.isNewline) else { return [] }
        let query = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard query.hasPrefix("/"), !query.contains(where: \.isWhitespace) else { return [] }
        return allCases.filter { $0.rawValue.hasPrefix(query) }
    }

    public static func isCommandInput(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }
}
