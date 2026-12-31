import Foundation

/// Shared tolerant JSON extraction utilities for model-written review payloads.
/// Recovers transport wrappers (JSON-encoded strings, markdown prose) and trailing commas,
/// never inventing missing facts, quotes or closing braces.
enum ReviewJSONSupport {
    static func topLevelRanges(in bytes: [UInt8]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start: Int?
        var depth = 0
        var quoted = false
        var escaped = false
        for (i, byte) in bytes.enumerated() {
            if depth > 0 && quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if depth > 0 && byte == 34 { quoted = true; continue }
            if byte == 123 || byte == 91 {
                if depth == 0 { start = i }
                depth += 1
            } else if byte == 125 || byte == 93, depth > 0 {
                depth -= 1
                if depth == 0, let begin = start { ranges.append(begin..<(i + 1)) }
            }
        }
        return ranges
    }

    static func removingTrailingCommas(_ data: Data) -> Data {
        let bytes = Array(data)
        var result: [UInt8] = []
        var quoted = false
        var escaped = false
        for (i, byte) in bytes.enumerated() {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true }
            else if byte == 44 {
                let next = bytes[(i + 1)...].first { ![9, 10, 13, 32].contains($0) }
                if next == 93 || next == 125 { continue }
            }
            result.append(byte)
        }
        return Data(result)
    }

    static func extractObjects(from text: String, accept: (Any?) -> [String: Any]?) -> [[String: Any]] {
        let bytes = Array(text.utf8)
        if let value = try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed),
           let nested = value as? String, nested != text {
            return extractObjects(from: nested, accept: accept)
        }
        var objects: [[String: Any]] = []
        for range in topLevelRanges(in: bytes) {
            let data = Data(bytes[range])
            let value = (try? JSONSerialization.jsonObject(with: data))
                ?? (try? JSONSerialization.jsonObject(with: removingTrailingCommas(data)))
            if let object = accept(value) { objects.append(object) }
        }
        return objects
    }
}
