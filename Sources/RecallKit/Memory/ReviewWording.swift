import Foundation

/// Only negative evidence about a proposed personal action. A verb alone never creates a todo.
/// Look at the surrounding source too: a short model quote can omit "请你" or "帮我".
enum ReviewRequest {
    private static let delegation = try! NSRegularExpression(
        pattern: #"(?:^|[，。？！；：,;!?\s])(?:我(?:已(?:经)?)?)?(?:"# +
            #"你(?:能不能|能否|可以|再|先)?帮我|帮我|替我|麻烦(?:你|您)|请(?:你|您|帮忙|协助|安排)|"# +
            #"(?:请|让|要求|委托|麻烦)(?:他|她|运维|同事|开发人员|测试人员|对方|团队|AI|工具)|要求你|"# +
            #"你(?:再|先|去|把|给我|来|负责|看下|看一下|检查|排查|生成|提交|执行|分析|处理)|"# +
            #"(?:请|麻烦)(?:检查|排查|生成|提交|执行|分析|处理|发布)|已(?:请求|提请|委托|发起请求)|"# +
            #"(?:明确提出|提请|请求)(?:重新|发布|排查|检查|对方|运维|同事|AI)|(?:can you|could you|please)\s+)"#,
        options: [.caseInsensitive])
    private static let personalStep = try! NSRegularExpression(
        pattern: #"(?:^|[，。？！；：,;!?\s])(?:接下来|之后|后续|结果|剩下的)?(?:由我|我(?:自己|负责|来|会|明天|明早|稍后|再|承诺|将要))|交给我|\bI(?:'ll| will)\b"#,
        options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    static func delegated(_ quote: String, source: String? = nil) -> Bool {
        let context = (source ?? quote).replacingOccurrences(of: "[聊天·自己]", with: " ")
        guard matches(delegation, context) else { return false }
        // A mixed message may also contain an independent commitment. Keep the clause the quote identifies.
        let cited = quote.replacingOccurrences(of: "[聊天·自己]", with: " ")
        if matches(personalStep, cited) { return false }
        if matches(personalStep, context), let range = context.range(of: cited) {
            let clause = context[..<range.upperBound].split(whereSeparator: { "，。？！；,;!?".contains($0) }).last
            if let clause, matches(personalStep, String(clause)) { return false }
        }
        return true
    }

    static func delegated(_ entry: DailyKnowledgeEngine.Entry) -> Bool {
        delegated(entry.item.title) || entry.knowledge.quotes.contains { delegated($0) }
    }

    static func acknowledgement(_ text: String) -> Bool {
        let words = text.replacingOccurrences(of: "[聊天·对方]", with: "").replacingOccurrences(of: "[聊天·自己]", with: "")
        let value = words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        return ["好", "好的", "好的收到", "收到", "已收到", "了解", "知道了", "明白", "没问题", "ok", "got it"].contains(value)
    }
}

extension DailySummaryContentFormatter {
    // Render old reviews without touching the title used for matching, provenance or actions.
    public static func dailyDisplayTitle(_ title: String, kind: DailyItemKind?, detail: String) -> String {
        guard kind == nil || kind == .matter || kind == .reference else { return title }
        return removingPrefix(["我明确承诺", "我承诺"], from: title, detail: detail)
    }

    static func dailyTitle(_ title: String, kind: DailyItemKind?, action: Bool, detail: String) -> String {
        guard kind == nil || kind == .matter || kind == .reference else { return title }
        var value = dailyDisplayTitle(title, kind: kind, detail: detail)
        if action {
            value = removingPrefix(["我答应", "我计划", "我准备", "我将要", "我将"], from: value, detail: detail)
        } else if value.hasPrefix("我查阅了") || value.hasPrefix("我阅读了") {
            let candidate = "阅读" + String(value.dropFirst(4))
            if candidate.count >= 4 && candidate != detail { value = candidate }
        }
        return value
    }

    private static func removingPrefix(_ prefixes: [String], from title: String, detail: String) -> String {
        guard let prefix = prefixes.first(where: { title.hasPrefix($0) }) else { return title }
        let candidate = String(title.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...70).contains(candidate.count), candidate != detail, let first = candidate.first,
              !"的了过不未没着在是".contains(first), !first.isPunctuation else { return title }
        // 将 can also introduce an object ("我将旧域名切换…"). Only strip a clear future marker.
        if prefix == "我将" || prefix == "我准备" {
            guard ["检查", "核查", "排查", "跟进", "复核", "提交", "发布", "修复", "确认", "补充", "完成", "整理", "更新", "验证", "合并", "联系"]
                .contains(where: { candidate.hasPrefix($0) }) else { return title }
        }
        return candidate
    }

    static func dailyDetail(_ text: String, title: String) -> String {
        // Only known standalone boilerplate. Never trim arbitrary sentences about missing evidence.
        let suffixes = ["这些是所读资料的观点，不作为我已掌握或实践的结论。", "不作为我已掌握或实践的结论。", "不代表我已经掌握或实践。"]
        guard let suffix = suffixes.first(where: { text.hasSuffix($0) }) else { return text }
        let body = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = body.last, "。！？".contains(last), body.count >= 8, body != title else { return text }
        return body
    }
}
