import Foundation
import os

/// 保留每条原始消息的说话人；句号/分号之后仍属于同一人，下一行无标记则恢复未知。
/// 不通过来源应用名猜测说话人，也不把“手动截图”当成用户输入。
package struct RecordedText: Sendable {
    package enum Speaker: Sendable, Equatable { case user, other, unknown, unattributed }

    package struct Segment: Sendable {
        package let text: String
        package let speaker: Speaker
        package let ordinal: Int
    }

    private struct CacheStore {
        var current: [UInt64: [Segment]] = [:]
        var backup: [UInt64: [Segment]] = [:]
    }

    private static let cache = OSAllocatedUnfairLock(initialState: CacheStore())
    private static let channelSpeakerTimeRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:\[(?:频道|发言者|时间)·[^\]]*\]\s*)+"#
    )
    private static let bracketPairs: [Character: Character] = [
        "（": "）", "(": ")", "【": "】", "[": "]", "“": "”", "‘": "’", "「": "」", "《": "》"
    ]

    package static func segments(in record: CaptureRecord) -> [Segment] {
        let gen = record._rawSourceGeneration
        let hit: [Segment]? = cache.withLock { store in
            if let v = store.current[gen] { return v }
            if let v = store.backup[gen] { store.current[gen] = v; return v }
            return nil
        }
        if let hit { return hit }

        var result: [Segment] = []
        let isUserInput = record.textOrigin == .userInput
        for rawLine in record.ocrText.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let speaker: Speaker
            if line.hasPrefix("[聊天·自己]") {
                speaker = .user
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.hasPrefix("[聊天·对方]") {
                speaker = .other
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.hasPrefix("[聊天·角色未知]") {
                speaker = .unknown
                line = String(line.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                speaker = isUserInput ? .user : .unattributed
            }
            if line.hasPrefix("[") {
                line = channelSpeakerTimeRegex.stringByReplacingMatches(
                    in: line,
                    range: NSRange(line.startIndex..., in: line),
                    withTemplate: ""
                )
            }
            // Saved/forwarded material and file cards remain searchable evidence,
            // but cannot create personal facts, work completion or user reminders.
            if line.hasPrefix("[内容·资料]") || line.hasPrefix("[内容·附件]") || line.contains("[内容·系统]") || line.contains("[内容·片段]") { continue }
            var buffer = ""
            var closing: [Character] = []
            for character in line {
                buffer.append(character)
                if let end = bracketPairs[character] { closing.append(end) }
                else if closing.last == character { closing.removeLast() }
                if closing.isEmpty && "。！？!?；;".contains(character) {
                    append(buffer, speaker: speaker, to: &result)
                    buffer = ""
                }
            }
            append(buffer, speaker: speaker, to: &result)
        }
        let computed = result
        cache.withLock { store in
            if store.current.count >= 8_192 {
                store.backup = store.current
                store.current.removeAll(keepingCapacity: true)
            }
            store.current[gen] = computed
        }
        return computed
    }

    private static func append(_ text: String, speaker: Speaker, to result: inout [Segment]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { result.append(Segment(text: trimmed, speaker: speaker, ordinal: result.count)) }
    }
}
