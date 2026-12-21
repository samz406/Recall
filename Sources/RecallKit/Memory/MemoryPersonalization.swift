import Foundation
import CryptoKit

/// A small reading taxonomy. Raw events and saved references belong to their own browsers.
public enum MemoryLibraryCategory: String, CaseIterable, Sendable {
    case all, preferences, agreements, people, experiences
    public var title: String {
        switch self { case .all: "全部记忆"; case .preferences: "偏好与习惯"; case .agreements: "目标与约定"; case .people: "人物信息"; case .experiences: "历史经验" }
    }
    public func includes(_ kind: MemoryClaimKind) -> Bool {
        switch self {
        case .all: return kind.isPersonal || kind == .experience
        case .preferences: return [.preference, .habit, .workflow].contains(kind)
        case .agreements: return [.goal, .constraint].contains(kind)
        case .people: return kind == .person
        case .experiences: return kind == .experience
        }
    }
}

/// Conservative local qualification, not a claim that keywords reveal a person's identity.
/// Temporary requests stay in the source archive, never become global personalization.
public enum MemoryPersonalization {
    public static func isTemporary(_ text: String) -> Bool {
        ["这次", "本次", "今天", "明天", "这周", "本周", "这月", "本月", "暂时", "目前", "近期", "这个版本", "这一版", "这个页面先"].contains(where: text.contains)
    }
    /// These words only shorten how many days a personal claim needs. They do not make one sentence active by themselves.
    static func durableCue(_ text: String) -> Bool {
        ["一直", "一贯", "长期", "以后", "今后", "老规矩", "通常"].contains(where: text.contains)
    }
    static func inferredScope(_ text: String) -> MemoryScope {
        if ["工作周报", "工作总结", "工作中", "工作时"].contains(where: text.contains) { return .work }
        if ["学习时", "学习中", "学英语", "英语练习"].contains(where: text.contains) { return .learning }
        if ["生活中", "个人回顾", "生活回顾", "家人"].contains(where: text.contains) { return .personal }
        return .global
    }
    /// Explicitly named context only. A source app/window title does not define a preference scope.
    static func namedContext(_ text: String) -> (id: String, name: String)? {
        let pattern = #"(?:针对|关于|对于|在)?\s*([A-Za-z][A-Za-z0-9_-]{1,30}|[\p{Han}]{2,12})\s*(?:项目|产品|应用|页面)(?=页面|配色|中|里|的|上|[，,：:\s]|采用|使用|设计|保持)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        var name = String(text[range])
        for prefix in ["我希望", "我要求", "我喜欢", "我偏好", "我在", "以后", "今后", "针对", "关于", "对于", "在"] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        guard name.count >= 2, !["这个", "当前", "所有", "全部", "任何", "每个", "一个", "主线", "核心", "重点", "目前", "主要", "长期", "个人"].contains(where: { name == $0 || name.hasSuffix($0) }) else { return nil }
        let digest = SHA256.hash(data: Data(MemoryDirective.normalized(name).utf8)).map { String(format: "%02x", $0) }.joined()
        return ("context:" + digest, name)
    }
    /// Resolving aliases/nearby text is deliberately not enough: require an explicit subject mention.
    static func context(_ text: String, entities: [MemoryEntity]) -> (id: String, name: String)? {
        if let match = entities.filter({ $0.kind == "topic" && $0.name.count >= 3 }).sorted(by: { $0.name.count > $1.name.count }).first(where: { entity in
            ([entity.name] + entity.aliases).contains { $0.count >= 3 && text.localizedCaseInsensitiveContains($0) }
        }) { return (match.id, match.name) }
        return namedContext(text)
    }
    static func polarityObject(_ text: String) -> String? {
        let patterns = ["我不再喜欢", "我不喜欢", "我一直喜欢", "我长期偏好", "我更喜欢", "我喜欢", "我偏好"]
        guard let marker = patterns.first(where: text.contains), let range = text.range(of: marker) else { return nil }
        let object = MemoryDirective.normalized(String(text[range.upperBound...]))
        return object.count >= 2 ? object : nil
    }
    static func isNegative(_ text: String) -> Bool { text.contains("我不喜欢") || text.contains("我不再喜欢") }
    static func questionScope(_ question: String) -> MemoryScope {
        if ["周报", "工作", "交付", "项目", "代码"].contains(where: question.contains) { return .work }
        if ["学习", "练习", "英语"].contains(where: question.contains) { return .learning }
        if ["生活", "个人回顾", "家人"].contains(where: question.contains) { return .personal }
        return .global
    }
    static func applies(_ claim: MemoryClaim, question: String, entities: Set<String>, conversationID: UUID?) -> Bool {
        switch claim.scope {
        case .global: return true
        case .conversation: return conversationID != nil && claim.scopeID == conversationID?.uuidString
        case .project: return claim.scopeID.map(entities.contains) ?? false
        default: return claim.scope == questionScope(question)
        }
    }
    static func preferenceSlot(_ content: String) -> String? {
        if ["简洁", "详细", "篇幅", "少换行", "精简", "简短"].contains(where: content.contains) { return "response-length" }
        if ["先给结论", "结论先行", "先说结论"].contains(where: content.contains) { return "response-conclusion-first" }
        if ["附上依据", "可核对的来源", "附上来源", "核对来源"].contains(where: content.contains) { return "response-sources" }
        if ["正式", "自然", "语气", "口吻"].contains(where: content.contains) { return "response-tone" }
        if ["中文", "英文", "语言"].contains(where: content.contains) { return "response-language" }
        return nil
    }
    static func effectiveScopeID(_ directive: MemoryDirective, entities: [MemoryEntity]) -> (MemoryScope, String?) {
        guard directive.scope == .global, directive.scopeExplicitlySet != true,
              let target = context(directive.content, entities: entities) else { return (directive.scope, directive.scopeID) }
        return (.project, target.id)
    }
}

public enum ResponseLengthPreference: String, Codable, CaseIterable, Hashable, Sendable {
    case standard
    case concise
    case detailed

    public var title: String {
        switch self {
        case .standard: RecallLocalization.both("默认", "Default")
        case .concise: RecallLocalization.both("精简", "Concise")
        case .detailed: RecallLocalization.both("详细", "Detailed")
        }
    }

    public var badgeTitle: String {
        switch self {
        case .standard: RecallLocalization.both("默认篇幅", "Default length")
        case .concise: RecallLocalization.both("篇幅精简", "Concise")
        case .detailed: RecallLocalization.both("详细展开", "Detailed")
        }
    }

    public var instruction: String? {
        switch self {
        case .standard: nil
        case .concise: RecallLocalization.both("回答篇幅精简，少铺垫、直入重点", "Keep responses concise with minimal preamble")
        case .detailed: RecallLocalization.both("回答适当展开背景、步骤与关键细节", "Expand on background, steps, and key details when helpful")
        }
    }
}

public enum ResponseTonePreference: String, Codable, CaseIterable, Hashable, Sendable {
    case standard
    case direct
    case formal

    public var title: String {
        switch self {
        case .standard: RecallLocalization.both("默认", "Default")
        case .direct: RecallLocalization.both("直接自然", "Direct & natural")
        case .formal: RecallLocalization.both("正式规范", "Formal")
        }
    }

    public var instruction: String? {
        switch self {
        case .standard: nil
        case .direct: RecallLocalization.both("语气直接自然，避免客套套话", "Use a direct, natural tone without filler")
        case .formal: RecallLocalization.both("措辞正式规范、结构严谨", "Use formal, structured phrasing")
        }
    }
}

public struct ResponseStylePreferences: Codable, Hashable, Sendable {
    public var length: ResponseLengthPreference = .standard
    public var conclusionFirst: Bool = false
    public var includeVerifiableSources: Bool = false
    public var tone: ResponseTonePreference = .standard

    public init(
        length: ResponseLengthPreference = .standard,
        conclusionFirst: Bool = false,
        includeVerifiableSources: Bool = false,
        tone: ResponseTonePreference = .standard
    ) {
        self.length = length
        self.conclusionFirst = conclusionFirst
        self.includeVerifiableSources = includeVerifiableSources
        self.tone = tone
    }

    public var isEmpty: Bool {
        length == .standard && !conclusionFirst && !includeVerifiableSources && tone == .standard
    }

    public var activeBadges: [String] {
        var result: [String] = []
        if conclusionFirst { result.append(RecallLocalization.both("先给结论", "Conclusion first")) }
        if length != .standard { result.append(length.badgeTitle) }
        if includeVerifiableSources { result.append(RecallLocalization.both("附可核对依据", "Verifiable sources")) }
        if tone != .standard { result.append(tone.title) }
        return result
    }

    public func instructions(excludingSlots: Set<String> = [], existingTexts: [String] = []) -> [String] {
        var lines: [String] = []
        if conclusionFirst
            && !excludingSlots.contains("response-conclusion-first")
            && !existingTexts.contains(where: { $0.contains("先给结论") || $0.contains("结论先行") }) {
            lines.append(RecallLocalization.both("先给结论，再按需补充关键原因", "Lead with the conclusion before supporting details"))
        }
        if let len = length.instruction,
           !excludingSlots.contains("response-length"),
           !existingTexts.contains(where: { MemoryPersonalization.preferenceSlot($0) == "response-length" }) {
            lines.append(len)
        }
        if includeVerifiableSources
            && !excludingSlots.contains("response-sources")
            && !existingTexts.contains(where: { $0.contains("可核对") || $0.contains("附上依据") || $0.contains("附上来源") }) {
            lines.append(RecallLocalization.both("给结论时附上事实依据与可核对的来源", "Include supporting facts and verifiable sources with conclusions"))
        }
        if let toneLine = tone.instruction,
           !excludingSlots.contains("response-tone"),
           !existingTexts.contains(where: { MemoryPersonalization.preferenceSlot($0) == "response-tone" }) {
            lines.append(toneLine)
        }
        return lines
    }

    /// Detects when a manually entered global sentence in "关于我" is purely setting structured response style,
    /// returning an updated `ResponseStylePreferences` if it can be absorbed without a free-text row.
    public func absorbingPureStyleInput(_ raw: String) -> ResponseStylePreferences? {
        let cleaned = AboutMeStatementNormalizer.cleanUserStatement(raw)
        var stripped = cleaned
        let styleTokens = [
            "记住", "请记住", "以后回答时", "以后整理和回答时", "以后回答", "回答时", "以后", "今后",
            "先给结论", "结论先行", "先说结论", "少铺垫", "不要铺垫",
            "篇幅精简", "简幅精简", "回答简洁一点", "简洁一点", "简短一点", "精简一点", "简洁", "精简",
            "回答详细一点", "详细展开", "展开细节", "详细一点",
            "给结论时附上依据和可核对的来源", "附上依据和可核对的来源", "附上可核对来源", "附上依据与来源", "附上来源", "附上依据",
            "语气直接自然", "语气自然一点", "直接自然", "措辞规范正式", "正式规范", "语气正式"
        ]
        var updated = self
        var matchedAny = false
        if cleaned.contains("先给结论") || cleaned.contains("结论先行") || cleaned.contains("先说结论") {
            updated.conclusionFirst = true; matchedAny = true
        }
        if ["篇幅精简", "简幅精简", "少铺垫", "简洁一点", "简短一点", "精简一点"].contains(where: cleaned.contains) {
            updated.length = .concise; matchedAny = true
        } else if ["详细展开", "展开细节", "详细一点"].contains(where: cleaned.contains) {
            updated.length = .detailed; matchedAny = true
        }
        if ["可核对的来源", "附上依据", "附上来源", "可核对来源"].contains(where: cleaned.contains) {
            updated.includeVerifiableSources = true; matchedAny = true
        }
        if ["直接自然", "语气自然"].contains(where: cleaned.contains) {
            updated.tone = .direct; matchedAny = true
        } else if ["规范正式", "正式规范", "语气正式"].contains(where: cleaned.contains) {
            updated.tone = .formal; matchedAny = true
        }
        guard matchedAny else { return nil }
        for token in styleTokens {
            stripped = stripped.replacingOccurrences(of: token, with: "")
        }
        let leftover = stripped.filter { $0.isLetter || $0.isNumber }
        // Only absorb if there is no extra domain/project/content meaning left over.
        return leftover.count <= 2 ? updated : nil
    }
}

public enum AboutMeStatementNormalizer {
    public static let starterTemplatePrefixes: [String] = [
        "我目前负责的核心方向与长期项目是",
        "我目前负责的核心方向是",
        "在我的记录里，「某人/某缩写」指的是",
        "在我的记录里",
        "在给我建议或整理回顾时请遵守",
        "整理回顾和回答时请遵守",
        "my primary role and long-term focus right now",
        "in my records, “x” refers to",
        "in my records",
        "when advising me or writing reviews, always follow"
    ]

    /// Strips leading conversational filler ("所以，", "然后，") and trailing broken punctuation (",", "，").
    public static func cleanUserStatement(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        while let range = text.range(
            of: #"^(?:所以说|所以|因此|然后|另外|还有|而且|总之|反正|就是说|也就是说|顺便说下|那)[，,、：:\s]+"#,
            options: .regularExpression
        ) {
            let candidate = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.count >= 4 else { break }
            text = candidate
        }
        while let range = text.range(
            of: #"^(?:补充一下|补充下|记一下|顺便提下)[，,、：:\s]+"#,
            options: .regularExpression
        ) {
            let candidate = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.count >= 6 else { break }
            text = candidate
        }
        while let last = text.last, ["，", ",", "；", ";", "、"].contains(String(last)) {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DailySummaryContentFormatter.normalizingSelfReference(in: text)
    }

    /// True when the input field contains real content beyond a bare starter prompt prefix.
    public static func isSubmittableDraft(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 800 else { return false }
        return !isUnfilledStarterTemplate(trimmed)
    }

    public static func isUnfilledStarterTemplate(_ raw: String) -> Bool {
        var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "：:，,。. \t\n"))
            .lowercased()
        if normalized.contains("某人/某缩写") || normalized.contains("“x” refers to") || normalized.contains("\"x\" refers to") {
            let strippedPlaceholder = normalized
                .replacingOccurrences(of: "「某人/某缩写」", with: "")
                .replacingOccurrences(of: "某人/某缩写", with: "")
                .replacingOccurrences(of: "指的是", with: "")
                .replacingOccurrences(of: "在我的记录里", with: "")
                .filter { $0.isLetter || $0.isNumber }
            if strippedPlaceholder.isEmpty { return true }
        }
        for prefix in starterTemplatePrefixes {
            if normalized == prefix {
                return true
            }
            if normalized.hasPrefix(prefix) {
                normalized.removeFirst(prefix.count)
                let remainder = normalized.filter { $0.isLetter || $0.isNumber }
                return remainder.isEmpty
            }
        }
        return false
    }

    /// Deterministic guardrail rejecting numbers-only, keyboard mash, single-word fragments, or unfilled templates
    /// before calling the model or writing to long-term personal memory.
    public static func validationFailureReason(for raw: String) -> String? {
        let cleaned = cleanUserStatement(raw)
        guard !cleaned.isEmpty else {
            return RecallLocalization.both("请输入要记住的具体背景或约定。", "Please enter a specific context or rule.")
        }
        guard cleaned.count <= 800 else {
            return RecallLocalization.both("单条背景请控制在 800 字以内。", "Keep a single entry under 800 characters.")
        }
        if isUnfilledStarterTemplate(cleaned) {
            return RecallLocalization.both(
                "请补充冒号后的具体角色、人物/术语含义或做事原则后再保存。",
                "Please complete the specific role, term definition, or rule before saving."
            )
        }
        let letters = cleaned.filter(\.isLetter)
        let alnum = cleaned.filter { $0.isLetter || $0.isNumber }
        if letters.isEmpty {
            return RecallLocalization.both(
                "请输入完整的背景说明（如角色职责、人物/术语含义或做事原则），不能只填数字或符号。",
                "Please enter a meaningful statement rather than numbers or symbols only."
            )
        }
        let lowerAlnum = alnum.lowercased()
        let uniqueChars = Set(lowerAlnum)
        let trivialTokens: Set<String> = [
            "test", "testing", "asdf", "asdfg", "qwer", "qwerty", "zxcv", "hello", "abc", "abcd",
            "测试", "测试一下", "试试", "随便", "随便写写", "你好", "哈哈", "哈哈哈", "啊啊", "啊啊啊"
        ]
        if trivialTokens.contains(lowerAlnum)
            || uniqueChars.count <= 1
            || (uniqueChars.count <= 2 && alnum.count >= 4) {
            return RecallLocalization.both(
                "这句话看起来像测试字符，请写成具体的角色方向、术语解释或做事原则。",
                "This looks like test text. Please describe a specific role, term, or principle."
            )
        }
        let containsCJK = cleaned.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        if containsCJK {
            if alnum.count < 4 || letters.count < 2 {
                return RecallLocalization.both(
                    "内容过短，请写成一句含义清楚的个人背景或约定（至少 4 个字）。",
                    "Too short—please write a complete context statement."
                )
            }
        } else {
            let wordCount = cleaned.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).count
            if wordCount < 2 || letters.count < 6 {
                return RecallLocalization.both(
                    "请写成一句完整的背景说明或规则，不要只填单个词。",
                    "Please enter a complete phrase or rule rather than a single word."
                )
            }
        }
        return nil
    }

    /// Detects third-person audit/log meta-narration invented by an LLM (e.g. "用户将…写入个人背景")
    /// that was not present in the user's original text.
    public static func containsMetaNarration(_ candidate: String, comparedTo original: String) -> Bool {
        let metaPhrases = [
            "用户将", "用户把", "用户写入", "用户输入", "用户添加", "用户记录", "用户提交",
            "写入个人背景", "记入个人背景", "存入个人背景", "添加到个人背景",
            "用户表示", "用户声称", "用户提到", "记录显示",
            "the user wrote", "the user entered", "the user added", "into personal background"
        ]
        let lowerCandidate = candidate.lowercased()
        let lowerOriginal = original.lowercased()
        for phrase in metaPhrases where lowerCandidate.contains(phrase) && !lowerOriginal.contains(phrase) {
            return true
        }
        if candidate.hasPrefix("用户") && !original.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("用户") {
            return true
        }
        return false
    }

    public static func dedupeFingerprint(_ raw: String) -> String {
        var text = cleanUserStatement(raw).lowercased()
        let prefixes = [
            "请记住：", "请记住:", "记住：", "记住:", "请记住", "记住",
            "以后整理和回答时：", "以后整理和回答时:", "以后整理和回答时",
            "以后回答时：", "以后回答时:", "以后回答时",
            "以后回答", "今后回答时", "今后", "以后", "从现在起"
        ]
        for prefix in prefixes where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(text.filter { $0.isLetter || $0.isNumber })
    }

    /// True when two personal statements express the same rule/fact (including minor OCR/input typos like 篇幅 vs 简幅),
    /// while never merging opposite polarities or opposing style values.
    public static func areNearDuplicates(_ lhs: String, _ rhs: String) -> Bool {
        if hasConflictingPolarity(lhs, rhs) { return false }
        let a = dedupeFingerprint(lhs)
        let b = dedupeFingerprint(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let charsA = Array(a)
        let charsB = Array(b)
        let maxLen = max(charsA.count, charsB.count)
        let minLen = min(charsA.count, charsB.count)
        guard minLen >= 7, Double(minLen) / Double(maxLen) >= 0.8 else { return false }
        let dist = editDistance(charsA, charsB)
        return Double(maxLen - dist) / Double(maxLen) >= 0.85
    }

    private static func hasConflictingPolarity(_ a: String, _ b: String) -> Bool {
        let negMarkers = ["不要", "不准", "禁止", "不能", "不喜欢", "不再喜欢", "不需要", "别"]
        let negA = negMarkers.contains(where: a.contains)
        let negB = negMarkers.contains(where: b.contains)
        if negA != negB { return true }
        let pairs: [([String], [String])] = [
            (["简洁", "精简", "简短", "少铺垫"], ["详细", "展开"]),
            (["正式", "严肃"], ["自然", "随性", "口语"]),
            (["中文"], ["英文"])
        ]
        for (left, right) in pairs {
            if (left.contains(where: a.contains) && right.contains(where: b.contains))
                || (right.contains(where: a.contains) && left.contains(where: b.contains)) {
                return true
            }
        }
        return false
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var curr = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                let cost = ca == cb ? 0 : 1
                curr[j + 1] = min(prev[j + 1] + 1, curr[j] + 1, prev[j] + cost)
            }
            prev = curr
        }
        return prev[b.count]
    }

    /// Identifies durable cross-task environment or prerequisite gotchas phrased with an explicit causal failure consequence.
    public static func isEnvironmentCausalGotcha(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let patterns = [
            #"has to be running.*(?:or|otherwise).*(?:fail|error|timeout)"#,
            #"must be (?:running|enabled|configured).*(?:or|otherwise)"#,
            #"(?:必须|一定得|需要先).{2,30}(?:否则|不然|要不然).{2,30}(?:失败|报错|超时|不可用|无法)"#
        ]
        return patterns.contains {
            trimmed.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// Detects one-off ticket progress, code identifiers, branch names, status enums, or colloquial CR fragments
    /// that should never enter long-term "About Me" memory.
    public static func containsTransientOrTicketImplementationNoise(
        _ raw: String,
        topic: String? = nil,
        allowLexiconDefinition: Bool = false
    ) -> Bool {
        if let topic {
            let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedTopic.range(of: #"^\s*\[?#?\d{4,}"#, options: .regularExpression) != nil
                || trimmedTopic.range(of: #"(?<!\d)\d{5,}(?!\d)"#, options: .regularExpression) != nil {
                return true
            }
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        if text.range(of: #"(?<!\d)\d{5,}(?!\d)"#, options: .regularExpression) != nil {
            return true
        }
        if text.range(of: #"(?:工单|需求|缺陷|单号|bug|issue|pr|mr)\s*[#：:]?\s*\d{3,}"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }

        let transientProgressMarkers = [
            "已开发完", "开发完成", "代码已提交", "已提交到", "已合入", "已合并到",
            "已提测", "已上线", "已发布", "联调通过", "已修复完"
        ]
        if transientProgressMarkers.contains(where: text.contains) {
            return true
        }

        if text.range(
            of: #"(?:^|[。；;！!？?\s])(?:区分下|区分一下|改一下|改下|调一下|调下|看下|看一下|注意下|不要顺手|别顺手)(?:[。，,：:\s]|把)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if text.contains("不要换在一起") || text.contains("别换在一起") {
            return true
        }

        if !allowLexiconDefinition {
            if text.range(
                of: #"(?<![A-Za-z0-9])(?:dev|feat|fix|hotfix|bugfix|release)[/_-][A-Za-z0-9_-]{2,}"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil {
                return true
            }
            if text.range(
                of: #"(?<![A-Za-z0-9])[a-z]{2,}_[a-z0-9_]{2,}(?![A-Za-z0-9])"#,
                options: .regularExpression
            ) != nil {
                return true
            }
            if text.range(
                of: #"(?<![A-Za-z0-9])[a-z]{2,}[A-Z][A-Za-z0-9]+(?![A-Za-z0-9])"#,
                options: .regularExpression
            ) != nil {
                return true
            }
            if text.range(
                of: #"[（(]\s*(?:UNKNOWN|NULL|NIL|ERROR|FAIL|FAILED|SUCCESS|TIMEOUT)\s*[）)]"#,
                options: .regularExpression
            ) != nil {
                return true
            }
        }
        return false
    }

    /// Strict admission gate for reusable principles / environment gotchas entering "About Me".
    public static func qualifiesAsReusablePrinciple(_ raw: String, topic: String? = nil) -> Bool {
        let cleaned = cleanUserStatement(raw)
        guard (8...180).contains(cleaned.count),
              validationFailureReason(for: cleaned) == nil else {
            return false
        }
        if containsTransientOrTicketImplementationNoise(cleaned, topic: topic, allowLexiconDefinition: false) {
            return false
        }
        if isEnvironmentCausalGotcha(cleaned) {
            return true
        }
        let implementationMarkers = [
            "失效时间", "设置为空", "设置为null", "设为null", "操作日志", "定时任务", "接口", "字段",
            "弹框", "弹窗", "生单", "表结构", "状态码", "返回值", "入参", "出参", "数据库", "索引",
            "重试次数", "幂等", "鉴权", "报错", "回调", "新建 pnr", "新建pnr", "补出票", "补单", "订单停在"
        ]
        let durablePrincipleCues = [
            "我的原则", "个人原则", "原则是", "铁律是", "红线是", "踩坑经验", "跨项目", "所有项目",
            "以后都", "今后都", "以后不要", "今后不要", "一律按", "一律不",
            "回答时", "整理回顾", "周报", "总结时", "希望 recall"
        ]
        let lower = cleaned.lowercased()
        guard durablePrincipleCues.contains(where: lower.contains) else {
            return false
        }
        let hasImplMarker = implementationMarkers.contains(where: lower.contains)
        if hasImplMarker && !["跨项目", "所有项目", "我的原则", "原则是", "铁律是", "回答", "回顾", "总结", "希望 recall"].contains(where: lower.contains) {
            return false
        }
        return true
    }

    /// Filters out ticket-specific business logic / code implementation rules (e.g. "定时任务不需要操作日志",
    /// "生效后把失效时间设置为空…") from being promoted into global "About Me" personal principles.
    public static func qualifiesAsPersonalBackground(
        title: String,
        detail: String,
        quotes: [String],
        kind: DailyItemKind,
        topic: String?
    ) -> Bool {
        let cleanedTitle = cleanUserStatement(title)
        guard (4...180).contains(cleanedTitle.count) else { return false }
        let isLexiconOrPerson = kind == .person || AboutMeCategoryFilter.isLexiconText(cleanedTitle)
        if containsTransientOrTicketImplementationNoise(cleanedTitle, topic: topic, allowLexiconDefinition: isLexiconOrPerson) {
            return false
        }
        let combined = ([cleanedTitle, detail] + quotes).joined(separator: " ")

        if kind == .person {
            // Person / terminology explanations must not be raw SQL/API error snippets.
            let codeNoise = ["null", "exception", "select ", "update ", "insert ", "http://", "https://"]
            return !codeNoise.contains(where: { combined.lowercased().contains($0) })
        }

        // Business/implementation rules inside a ticket often lack any personal or assistant cue while containing
        // field/API/job/UI implementation words.
        let implementationMarkers = [
            "失效时间", "设置为空", "设置为null", "设为null", "操作日志", "定时任务", "接口", "字段",
            "弹框", "弹窗", "生单", "表结构", "状态码", "返回值", "入参", "出参", "数据库", "索引",
            "重试次数", "幂等", "鉴权", "报错", "回调"
        ]
        let personalOrAssistantCues = [
            "我", "本人", "回答", "回顾", "周报", "总结", "提问", "给我", "帮我", "希望 recall",
            "我的角色", "我负责", "主线", "原则", "红线", "习惯", "偏好", "指的是", "简称", "代号"
        ]
        let lowerCombined = combined.lowercased()
        let lowerTitle = cleanedTitle.lowercased()
        let hasPersonalCue = personalOrAssistantCues.contains(where: { lowerTitle.contains($0) || lowerCombined.contains($0) })
        let hasImplMarker = implementationMarkers.contains(where: { lowerTitle.contains($0) })

        if !hasPersonalCue { return false }
        if hasImplMarker && !["回答", "回顾", "总结", "我负责", "我的角色", "指的是", "简称"].contains(where: lowerTitle.contains) {
            return false
        }
        // Reject ticket-numbered topics masquerading as global rules
        if let topic, topic.range(of: #"^\d{4,}"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }
}
