import Foundation

public enum DailySummaryGenerationKind: String, Codable, Sendable {
    case cloud
    case localFallback
}

public enum DailySummaryContentFormatter {
    private static let citationMarkerRegex = try! NSRegularExpression(
        pattern: #"[ \t]*\[(?:\d+[ \t,，、\-–—]*)+\]"#
    )

    /// 每日总结的证据关联保存在 `sourceCaptureIDs`，正文不再显示干扰阅读的 `[1][2]` 编号。
    public static func removingCitationMarkers(from content: String) -> String {
        guard content.contains("[") else { return content }
        let range = NSRange(location: 0, length: (content as NSString).length)
        return citationMarkerRegex.stringByReplacingMatches(in: content, range: range, withTemplate: "")
    }

    /// 结构化条目最终由 SwiftUI `Text` 展示，不再经过 Markdown 渲染。
    /// 模型偶尔仍会返回 `**标题**`，因此在进入数据模型时统一移除强调标记。
    public static func removingMarkdownEmphasisMarkers(from content: String) -> String {
        guard content.contains("**") else { return content }
        return content.replacingOccurrences(of: "**", with: "")
    }

    private static let selfReferenceAllowedSinglePrefixes: Set<Character> = Set(
        "由为向对给经从自跟和与同把将被让请替帮代供在于以按据依凭因若如但而且并即仍均亦也又再先后已未不仅只须需待要应可能会想愿是系属获归交找问等含及或则故遂便就才都全更最较很暂尚正刚曾另除"
    )

    private static let selfReferenceAllowedDoublePrefixes: [String] = [
        "并非", "不是", "没有", "需要", "等待", "确认", "通知", "提醒", "告知", "建议", "要求",
        "询问", "反馈", "回复", "涉及", "围绕", "结合", "按照", "根据", "依赖", "代表", "体现",
        "反映", "符合", "适合", "满足", "影响", "帮助", "协助", "支持", "方便", "保留", "记录",
        "包含", "包括", "超出", "联系", "沟通", "征求", "经过", "触发", "推进", "关于", "对于",
        "针对", "属于", "来自", "发给", "交给", "转给", "留给", "带给", "用于"
    ]

    private static let selfReferenceBlockedSuffixPrefixes: [String] = [
        "身份证", "证件", "实名", "人脸", "活体", "签收", "代领", "办理", "到场", "名下",
        "手机号", "银行卡", "账户", "账号", "持证", "授权书", "签字", "签名", "亲笔",
        "操作校验", "操作验证"
    ]

    /// 将总结正文里指代当前用户的第三人称“本人”转为更亲切的第一人称“我”。
    /// 仅在安全语境替换：保留他人同位语（如“对方本人”“张三本人”“Alex 本人”）、“我本人/你本人/非本人”
    /// 以及业务身份核验术语（如“本人实名”“本人身份证”）；不应用于逐字原文引用（quote）。
    public static func normalizingSelfReference(in content: String) -> String {
        guard content.contains("本人") else { return content }
        var output = ""
        output.reserveCapacity(content.count)
        var cursor = content.startIndex

        while let range = content.range(of: "本人", range: cursor..<content.endIndex) {
            output.append(contentsOf: content[cursor..<range.lowerBound])
            let prefix = content[..<range.lowerBound]
            let suffix = content[range.upperBound...]

            let blockedSuffix = selfReferenceBlockedSuffixPrefixes.contains { suffix.hasPrefix($0) }
            let allowedPrefix: Bool
            if let prev = prefix.last {
                if prev.isNewline || prev.isPunctuation || prev.isSymbol {
                    allowedPrefix = true
                } else if prev.isWhitespace {
                    // 空白前若是行首、标点或符号（如“· 本人提出”），可安全替换；
                    // 若是英文名/词尾（如“Alex 本人”），保留原样。
                    let trimmedBeforeSpace = prefix.drop { _ in false }
                    if let lastNonSpace = trimmedBeforeSpace.last(where: { !$0.isWhitespace || $0.isNewline }) {
                        allowedPrefix = lastNonSpace.isNewline || lastNonSpace.isPunctuation || lastNonSpace.isSymbol
                    } else {
                        allowedPrefix = true
                    }
                } else if selfReferenceAllowedDoublePrefixes.contains(where: { prefix.hasSuffix($0) }) {
                    allowedPrefix = true
                } else if prev == "非" {
                    // 单独的“非本人”（如“非本人代领/非本人操作”）多为业务或归属标签，保留；“并非本人”已由上面双字前缀匹配。
                    allowedPrefix = false
                } else {
                    allowedPrefix = selfReferenceAllowedSinglePrefixes.contains(prev)
                }
            } else {
                allowedPrefix = true
            }

            if allowedPrefix && !blockedSuffix {
                output.append("我")
            } else {
                output.append("本人")
            }
            cursor = range.upperBound
        }

        output.append(contentsOf: content[cursor..<content.endIndex])
        return output
    }

    /// 总结正文统一展示清理：移除引用编号、移除 Markdown 强调标记、将指代自己的“本人”转为“我”。
    public static func cleanDisplayText(_ content: String) -> String {
        normalizingSelfReference(
            in: removingMarkdownEmphasisMarkers(from: removingCitationMarkers(from: content))
        )
    }

    /// 兼容旧版 Markdown：把“未闭环/待办/近 14 天/下一步”统一归入行动事项，
    /// 并过滤“今天”“继续”这类无法执行的占位词。
    public static func normalizingNextActionSection(
        in content: String,
        fallbackActions: [String] = []
    ) -> String {
        let lines = removingAbstractCarryOverItems(
            from: removingCitationMarkers(from: content)
        ).components(separatedBy: .newlines)
        var body: [String] = []
        var modelActions: [String] = []
        var readingActions = false

        for line in lines {
            if let heading = markdownHeadingTitle(line) {
                if isActionHeading(heading) {
                    readingActions = true
                    continue
                }
                readingActions = false
            }
            if readingActions {
                modelActions.append(line)
            } else {
                body.append(line)
            }
        }

        while body.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            body.removeLast()
        }
        let actions = validatedNextActions(from: modelActions + fallbackActions)
        guard !actions.isEmpty else { return body.joined(separator: "\n") }
        return (body + ["", "## 接下来要处理", ""] + actions.map { "- \($0)" }).joined(separator: "\n")
    }

    public static func validatedNextActions(from candidates: [String], limit: Int = 3) -> [String] {
        var seen: Set<String> = []
        return candidates.compactMap { candidate in
            guard isUsableAction(title: candidate) else { return nil }
            return normalizedAction(candidate)
        }
            .filter { action in
                let key = action
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
                    .lowercased()
                return seen.insert(key).inserted
            }
            .prefix(max(limit, 1))
            .map { $0 }
    }

    /// “接下来要处理”只接收用户确实可以执行并能判断是否完成的事项。
    /// 这里是模型、本地简报和规则提醒共同经过的最后一道质量门，避免文章观点、
    /// 助手追问或“下一步是修复”这类缺少对象的残句进入每日总结。
    public static func isUsableAction(title: String, detail: String = "") -> Bool {
        let title = removingMarkdownEmphasisMarkers(from: removingCitationMarkers(from: title))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = removingMarkdownEmphasisMarkers(from: removingCitationMarkers(from: detail))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [title, detail].filter { !$0.isEmpty }.joined(separator: "；")
        guard !title.isEmpty,
              !looksLikeAdviceOrPrompt(combined),
              !looksLikeUnassignedPolicyOrChat(title: title, detail: detail),
              !looksCompletedOrMetadata(title: title, detail: detail),
              !isIncompleteAction(title),
              !isGenericActionFragment(title) else { return false }
        return normalizedAction(title) != nil || (!detail.isEmpty && normalizedAction(detail) != nil)
    }

    private static func markdownHeadingTitle(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        return trimmed
            .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isActionHeading(_ heading: String) -> Bool {
        let normalized = heading.replacingOccurrences(of: #"[\s：:]"#, with: "", options: .regularExpression)
        return [
            "接下来要处理", "尚未闭环", "未闭环", "待办与提醒", "待办", "近14天提醒与建议",
            "需要继续跟进", "下一步", "下一步行动", "建议先做", "明天先做"
        ].contains(normalized)
    }

    private static func removingAbstractCarryOverItems(from content: String) -> String {
        let abstractDirections = ["产品方向", "改进方向", "设计理念", "愿景", "以系统流程为中心", "以用户为中心"]
        var readingCarryOver = false
        return content.components(separatedBy: .newlines).filter { line in
            if let heading = markdownHeadingTitle(line) {
                let normalized = heading.replacingOccurrences(of: #"[\s：:]"#, with: "", options: .regularExpression)
                readingCarryOver = ["近14天提醒与建议", "需要继续跟进"].contains(normalized)
                return true
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard readingCarryOver, trimmed.hasPrefix("-") || trimmed.hasPrefix("*") else { return true }
            return !abstractDirections.contains(where: line.contains)
        }.joined(separator: "\n")
    }

    private static func normalizedAction(_ candidate: String) -> String? {
        var action = candidate
            .replacingOccurrences(of: #"^\s*(?:[-*•]+|\d+[.、)])\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n:：·-—"))
        let parts = action.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0 == "：" }).map(String.init)
        if parts.count == 2, isNoiseTitle(parts[0]) {
            action = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let compact = action.replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
        guard compact.count >= 4, compact.count <= 120 else { return nil }
        let generic = ["今天", "明天", "后天", "本周", "下周", "近期", "以后", "后续", "继续", "处理", "推进", "看看", "待办", "待确认", "暂无", "没有", "无"]
        guard !generic.contains(compact) else { return nil }
        let abstractDirections = ["产品方向", "改进方向", "设计理念", "愿景", "以系统流程为中心", "以用户为中心"]
        guard !abstractDirections.contains(where: action.contains) else { return nil }
        guard compact.range(
            of: #"^(?:今天|明天|后天|本周|下周|近期|以后|后续)(?:再)?(?:继续|处理|推进|看看|确认)?$"#,
            options: .regularExpression
        ) == nil else { return nil }
        // English is a shape/quality check only; ownership and commitment still require model evidence.
        if let range = action.range(of: #"(?i)^(?:(?:I(?: will|'ll| need to| have to)|todo:|action:)\s+)?(?:send|submit|review|verify|check|fix|update|write|prepare|schedule|book|contact|call|reply to|follow up on|publish|deploy|implement|finish|complete|confirm|test|read|practice|migrate|archive|pay|renew)\s+(.{4,})$"#, options: .regularExpression) {
            let body = String(action[range]).lowercased()
            let noise = ["network error", "please try again", "check your network", "how to", "for example", "an article", "if approved", "already completed"]
            if !noise.contains(where: body.contains), ![" it", " this", " that", " something", " stuff"].contains(where: body.hasSuffix) { return action }
        }
        let actionCues = [
            "完成", "修复", "确认", "联系", "回复", "提交", "评审", "复核", "核对", "验证", "整理", "安排", "决定", "选择", "下单",
            "输出", "拆分", "关闭", "更新", "跟进", "检查", "创建", "推进", "解决", "补充", "复盘", "记录", "归档",
            "预约", "约", "购买", "发送", "实现", "优化", "发布", "测试", "接入", "迁移", "准备", "讨论", "调研",
            "编写", "阅读", "学习", "练习", "补全", "补偿", "扫描", "复现", "回访", "到期", "过期"
        ]
        guard actionCues.contains(where: action.contains) else { return nil }
        return action
    }

    private static func looksLikeAdviceOrPrompt(_ text: String) -> Bool {
        let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let advicePatterns = [
            "不要问", "而要问", "你应该问", "建议思考", "文章提到", "文中提到", "举例来说",
            "底层原则", "目标不是完成任务", "解释为什么", "脑子同时挂着", "的一条"
        ]
        let promptPatterns = [
            "你想怎么处理", "您想怎么处理", "问下你", "请告诉我", "你希望我", "您希望我",
            "需要我怎么", "接下来想做什么", "还有什么需要处理"
        ]
        let systemMessages = [
            "网络异常", "网络错误", "连接失败", "请求失败", "服务异常", "请检查网络", "稍后重试"
        ]
        return advicePatterns.contains(where: compact.contains)
            || promptPatterns.contains(where: compact.contains)
            || compact.range(of: #"(?:你|您)?(?:确认|同意|批准|允许)(?:之)?后[，,\s]*(?:我|再由我)|(?:等|等待)(?:你|您)(?:确认|同意)|(?:我可以|需要我|要我)(?:帮你|为你)?"#, options: .regularExpression) != nil
            || systemMessages.contains(where: compact.contains)
            || compact.hasSuffix("：")
            || compact.hasSuffix(":")
            || compact.hasSuffix("？")
            || compact.hasSuffix("?")
    }

    private static func isIncompleteAction(_ text: String) -> Bool {
        let pairs: [(Character, Character)] = [("（", "）"), ("(", ")"), ("【", "】"), ("[", "]"), ("“", "”"), ("「", "」"), ("《", "》")]
        if pairs.contains(where: { pair in text.filter { $0 == pair.0 }.count != text.filter { $0 == pair.1 }.count }) { return true }
        if text.hasSuffix("…") || text.hasSuffix("...") { return true }
        return text.range(of: #"(?:按照|根据|以及|或者|和|与|把|将|的|并|再)$"#, options: .regularExpression) != nil
    }

    private static func isGenericActionFragment(_ text: String) -> Bool {
        let compact = text
            .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
            .lowercased()
        let generic = [
            "下一步是修复", "下一步修复", "下一步是处理", "下一步处理", "继续修复", "继续处理",
            "需要修复", "需要处理", "待修复", "待处理", "修复问题", "处理问题"
        ]
        return generic.contains(compact)
    }

    private static func looksLikeUnassignedPolicyOrChat(title: String, detail: String) -> Bool {
        let combined = "\(title)；\(detail)"
        if title.hasPrefix("[聊天·对方]") || title.hasPrefix("[聊天·角色未知]") { return true }
        if title.range(of: #"^(?:若|如果|假如).{0,24}(?:就|则|才)"#, options: .regularExpression) != nil { return true }
        let policyTerms = ["无操作", "登录一次", "登录态", "session", "token", "ttl", "cookie", "缓存过期"]
        if policyTerms.contains(where: { combined.localizedCaseInsensitiveContains($0) }),
           ["过期", "分钟", "小时", "每天"].contains(where: combined.contains),
           !["待办：", "提醒我", "我需要", "我要", "明天修复", "明天确认"].contains(where: combined.contains) {
            return true
        }
        if title.hasPrefix("准备工作是") || title.hasPrefix("准备工作很") { return true }
        return false
    }

    private static func looksCompletedOrMetadata(title: String, detail: String) -> Bool {
        let combined = [title, detail].filter { !$0.isEmpty }.joined(separator: "；")
        let openStateMarkers = ["待办", "待完成", "未完成", "尚未", "下一步", "需要", "需在", "计划", "准备", "截止", "提醒"]
        let hasOpenState = openStateMarkers.contains(where: combined.contains)
        let completedMarkers = [
            "已完成", "已经完成", "完成了", "已提交", "已经提交", "提交完成", "已合并", "已经合并",
            "测试通过", "验收完成", "已经发布", "已发布", "收尾完成"
        ]
        let isVerificationQuestion = combined.contains("是否") || combined.contains("有没有")
        if completedMarkers.contains(where: combined.contains), !hasOpenState, !isVerificationQuestion { return true }

        let compactTitle = title.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let lowercasedTitle = compactTitle.lowercased()
        if lowercasedTitle.range(of: #"^(?:更新|提交|合并|update|commit|merge)[:：\s]*[a-f0-9]{6,40}(?:\.{2,3}|…)[a-f0-9]{6,40}"#, options: .regularExpression) != nil { return true }
        if compactTitle.range(of: #"[:：].*(?:关闭|开启|启用|禁用|开|关)[>》→]+(?:关闭|开启|启用|禁用|开|关)$"#, options: .regularExpression) != nil { return true }
        let metadataPrefixes = ["发布日期", "发布时间", "提交记录", "提交哈希", "提交ID", "commit记录", "commitid"]
        if metadataPrefixes.contains(where: { lowercasedTitle.hasPrefix($0.lowercased()) }) { return true }
        if compactTitle.range(of: #"^(?:commit|提交记录)[:：]?[a-f0-9]{6,40}[a-z]?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }

        // “完成 X”在没有待办、计划、截止等开放状态证据时，属于结果陈述而不是下一步。
        if compactTitle.hasPrefix("完成"), !hasOpenState { return true }
        return false
    }

    fileprivate static func isNoiseTitle(_ text: String) -> Bool {
        let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return compact.range(of: #"^[A-Za-z0-9]$"#, options: .regularExpression) != nil
    }
}

public enum DailySummaryTodoPriority: String, Codable, Hashable, Sendable {
    case high
    case normal

    public var title: String {
        switch self {
        case .high: "建议先做"
        case .normal: "待办"
        }
    }
}

public enum DailySummaryActionStatus: String, Codable, Hashable, Sendable {
    case pending
    case inProgress
    case completed
    case ignored
}

/// 每日总结中的统一行动事项。截止时间、提醒时间和优先级是事项属性，
/// 不再各自生成一个内容板块。类型名保留 `Todo`，以兼容已经保存的数据。
public struct DailySummaryTodo: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var status: DailySummaryActionStatus
    public var dueAt: Date?
    public var reminderAt: Date?
    public var sourceCaptureIDs: [UUID]
    public var priority: DailySummaryTodoPriority
    public var firstSeenAt: Date?
    public var updatedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        status: DailySummaryActionStatus = .pending,
        dueAt: Date? = nil,
        reminderAt: Date? = nil,
        sourceCaptureIDs: [UUID] = [],
        priority: DailySummaryTodoPriority,
        firstSeenAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
        self.dueAt = dueAt
        self.reminderAt = reminderAt
        self.sourceCaptureIDs = sourceCaptureIDs
        self.priority = priority
        self.firstSeenAt = firstSeenAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, detail, status, dueAt, reminderAt, sourceCaptureIDs, priority, firstSeenAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        status = try container.decodeIfPresent(DailySummaryActionStatus.self, forKey: .status) ?? .pending
        dueAt = try container.decodeIfPresent(Date.self, forKey: .dueAt)
        reminderAt = try container.decodeIfPresent(Date.self, forKey: .reminderAt)
        sourceCaptureIDs = try container.decodeIfPresent([UUID].self, forKey: .sourceCaptureIDs) ?? []
        priority = try container.decodeIfPresent(DailySummaryTodoPriority.self, forKey: .priority) ?? .normal
        firstSeenAt = try container.decodeIfPresent(Date.self, forKey: .firstSeenAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

public enum DailySummarySection: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// 新版每日总结只写入并展示这三个维度。
    case actions
    case headline
    case progress
    case openLoops
    case insights
    case todos
    case recent
    case nextActions

    public var id: String { rawValue }

    public static var displaySections: [DailySummarySection] { [.progress, .actions, .insights] }

    public var canonical: DailySummarySection {
        switch self {
        case .headline, .progress: .progress
        case .openLoops, .todos, .recent, .nextActions, .actions: .actions
        case .insights: .insights
        }
    }

    public var title: String {
        switch self {
        case .headline, .progress: "当天进展"
        case .openLoops, .todos, .recent, .nextActions, .actions: "接下来要处理"
        case .insights: "值得留意"
        }
    }

    public var systemImage: String {
        switch self {
        case .headline: "scope"
        case .progress: "checkmark.seal.fill"
        case .openLoops: "circle.dashed"
        case .insights: "sparkles"
        case .todos, .actions: "checklist"
        case .recent: "calendar.badge.clock"
        case .nextActions: "arrow.up.right.circle.fill"
        }
    }
}

public struct DailySummaryItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var section: DailySummarySection
    public var title: String
    public var detail: String
    public var evidenceIDs: [UUID]
    /// 模型只能核准/改写已提取的具体行动，不能通过自由文本新增待办。
    public var actionCandidateID: UUID?
    /// 当天回顾由模型一次性给出的结构化理解，主题、周期回顾和长期记忆都以它为输入。
    /// 旧数据没有这些字段，读取时为 nil。
    public var knowledge: DailyItemKnowledge?

    public init(
        id: UUID = UUID(),
        section: DailySummarySection,
        title: String,
        detail: String = "",
        evidenceIDs: [UUID] = [],
        actionCandidateID: UUID? = nil,
        knowledge: DailyItemKnowledge? = nil
    ) {
        self.id = id
        self.section = section
        self.title = title
        self.detail = detail
        self.evidenceIDs = evidenceIDs
        self.actionCandidateID = actionCandidateID
        self.knowledge = knowledge
    }
}

/// 类型：事项进展、偏好、约定、人物、资料。只有模型能依据原文判断归属，本地规则不再猜测。
public enum DailyItemKind: String, Codable, CaseIterable, Sendable {
    case matter, preference, agreement, person, reference
}

/// One attributable matter kept beside the short highlight list. Topics, long-term memory and period
/// reviews read this list; the review page still shows only the selected highlights.
public struct DailyLedgerQuote: Codable, Hashable, Sendable {
    public var text: String
    public var sourceIDs: [UUID]
    public var speaker: String
    public init(text: String, sourceIDs: [UUID], speaker: String) {
        self.text = text
        self.sourceIDs = sourceIDs
        self.speaker = speaker
    }
}

/// 每日回顾在单次请求中顺带产出的轻量认知线索（全部可选，旧存档解码为 nil）。
public struct DailyCognitionHint: Codable, Hashable, Sendable {
    /// 仅当该事项包含跨天值得持续追问的未决核心问题时填写（<=50字），琐碎单步操作留空
    public var openQuestion: String?
    /// 仅当包含我明确作出的判断、前提假设或路线取舍时填写：judgment | assumption | decision
    public var stanceKind: StanceSnapshot.Kind?
    public var stanceStatement: String?
    public var mentionedAlternatives: Bool?
    /// 模型判定该判断是否具备跨天复盘价值（false 时不进入历史判断账本；旧存档解码为 nil 按兼容规则处理）
    public var reviewable: Bool?
    /// 1–2 个去除了“修复/优化/推进”等通用动词后的领域专有概念名（如“稀疏激活”“注意力预算”）
    public var concepts: [String]
    /// 仅当原文包含我明确总结的跨任务工作原则、AI 协作边界或已验证的踩坑铁律时填写（独立陈述句，<=120字）
    public var principleCandidate: String?

    public init(
        openQuestion: String? = nil,
        stanceKind: StanceSnapshot.Kind? = nil,
        stanceStatement: String? = nil,
        mentionedAlternatives: Bool? = nil,
        reviewable: Bool? = nil,
        concepts: [String] = [],
        principleCandidate: String? = nil
    ) {
        self.openQuestion = openQuestion
        self.stanceKind = stanceKind
        self.stanceStatement = stanceStatement
        self.mentionedAlternatives = mentionedAlternatives
        self.reviewable = reviewable
        self.concepts = concepts
        self.principleCandidate = principleCandidate
    }

    private enum CodingKeys: String, CodingKey {
        case openQuestion, stanceKind, stanceStatement, mentionedAlternatives, reviewable, concepts, principleCandidate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        openQuestion = try c.decodeIfPresent(String.self, forKey: .openQuestion)
        stanceKind = try c.decodeIfPresent(StanceSnapshot.Kind.self, forKey: .stanceKind)
        stanceStatement = try c.decodeIfPresent(String.self, forKey: .stanceStatement)
        mentionedAlternatives = try c.decodeIfPresent(Bool.self, forKey: .mentionedAlternatives)
        reviewable = try c.decodeIfPresent(Bool.self, forKey: .reviewable)
        concepts = try c.decodeIfPresent([String].self, forKey: .concepts) ?? []
        principleCandidate = try c.decodeIfPresent(String.self, forKey: .principleCandidate)
    }
}

public struct DailyMatterLedgerEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var topic: String?
    public var topicID: UUID?
    public var kind: DailyItemKind
    public var status: String
    public var section: String
    public var title: String
    public var detail: String
    public var ownedByUser: Bool
    public var quotes: [DailyLedgerQuote]
    public var evidenceIDs: [UUID]
    public var occurredAt: Date?
    public var category: String?
    public var cognitionHint: DailyCognitionHint?
    public init(
        id: UUID = UUID(),
        topic: String?,
        topicID: UUID? = nil,
        kind: DailyItemKind,
        status: String,
        section: String,
        title: String,
        detail: String,
        ownedByUser: Bool,
        quotes: [DailyLedgerQuote],
        evidenceIDs: [UUID],
        occurredAt: Date?,
        category: String? = nil,
        cognitionHint: DailyCognitionHint? = nil
    ) {
        self.id = id
        self.topic = topic
        self.topicID = topicID
        self.kind = kind
        self.status = status
        self.section = section
        self.title = title
        self.detail = detail
        self.ownedByUser = ownedByUser
        self.quotes = quotes
        self.evidenceIDs = evidenceIDs
        self.occurredAt = occurredAt
        self.category = category
        self.cognitionHint = cognitionHint
    }
}

public struct DailyItemKnowledge: Codable, Hashable, Sendable {
    /// Optional for old reports. Only the daily model may link an existing reminder.
    public var reminderID: UUID? = nil
    public var reminderRevision: String? = nil
    public var sourceVersions: [String: String]? = nil
    public var explicitCommitment: Bool? = nil
    public var condition: String? = nil
    /// 事项所属主题，跨天用同一名字；资料类可为空。
    public var topic: String?
    /// 登记表里的稳定主题 ID；模型归入已有主题时写入。
    public var topicID: UUID? = nil
    public var kind: DailyItemKind
    public var status: String
    /// 模型认为这是用户本人（而非资料、对方或助手）的事项。
    public var ownedByUser: Bool
    /// 逐字引用，用于回到截图与来源核对。
    public var quotes: [String]
    /// 模型依据当天原文判断的类别：work / personal / learning；拿不准为 nil。
    public var category: String?
    /// 每日回顾顺带产出的轻量认知线索（旧数据为 nil）。
    public var cognitionHint: DailyCognitionHint? = nil
    public init(
        topic: String?,
        kind: DailyItemKind,
        status: String,
        ownedByUser: Bool,
        quotes: [String],
        category: String? = nil,
        cognitionHint: DailyCognitionHint? = nil
    ) {
        self.topic = topic; self.kind = kind; self.status = status; self.ownedByUser = ownedByUser; self.quotes = quotes; self.category = category; self.cognitionHint = cognitionHint
    }
}

public enum DailySummaryItemParser {
    /// 新版模型协议使用结构化 JSON；字段缺失或模型包裹了代码块时也能安全解析。
    public static func itemsFromModelResponse(
        _ content: String,
        defaultEvidenceIDs: [UUID],
        strictEvidence: Bool = false
    ) -> [DailySummaryItem]? {
        guard let start = content.firstIndex(of: "{"),
              let end = content.lastIndex(of: "}"),
              start <= end,
              let data = String(content[start...end]).data(using: .utf8),
              let response = try? JSONDecoder().decode(DailySummaryModelResponse.self, from: data) else {
            return nil
        }
        var items: [DailySummaryItem] = []
        let progress = response.progress.compactMap { value -> DailySummaryItem? in
            let indices = Set(value.evidenceIndices ?? [])
            guard indices.allSatisfy({ $0 >= 1 && $0 <= defaultEvidenceIDs.count }), !strictEvidence || !indices.isEmpty else { return nil }
            let ids = indices.isEmpty ? defaultEvidenceIDs : indices.sorted().map { defaultEvidenceIDs[$0 - 1] }
            return modelItem(value, section: .progress, evidenceIDs: ids)
        }
        if let headline = response.headline?.trimmingCharacters(in: .whitespacesAndNewlines), !headline.isEmpty,
           !strictEvidence || !progress.isEmpty {
            let ids = strictEvidence ? Array(Set(progress.flatMap(\.evidenceIDs))).sorted { $0.uuidString < $1.uuidString } : defaultEvidenceIDs
            items.append(DailySummaryItem(section: .progress, title: headline, evidenceIDs: ids))
        }
        items.append(contentsOf: progress)
        items.append(contentsOf: response.actions.compactMap { value in
            modelItem(value, section: .actions, evidenceIDs: defaultEvidenceIDs)
        })
        items.append(contentsOf: response.insights.compactMap { value in
            let indices = Set(value.evidenceIndices ?? [])
            guard (value.confidence ?? 0) >= 0.75, indices.count >= 2,
                  indices.allSatisfy({ $0 >= 1 && $0 <= defaultEvidenceIDs.count }) else { return nil }
            return modelItem(value, section: .insights, evidenceIDs: indices.sorted().map { defaultEvidenceIDs[$0 - 1] })
        })
        let sanitizedItems = sanitized(items)
        // 合法空数组就是有效的“没有内容”，不能触发本地兜底把弱候选重新塞回去。
        return sanitizedItems
    }

    /// 将模型 Markdown 转成可单项治理的数据。旧总结会在首次加载时自动完成迁移。
    public static func items(from content: String, defaultEvidenceIDs: [UUID]) -> [DailySummaryItem] {
        var currentSection: DailySummarySection?
        var result: [DailySummaryItem] = []
        for rawLine in DailySummaryContentFormatter.removingCitationMarkers(from: content).components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                currentSection = section(for: line.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces))
                continue
            }
            guard let currentSection else { continue }
            let cleaned = line.replacingOccurrences(of: #"^[-*+]\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^\d+[\.、]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 2, !isPlaceholder(cleaned) else { continue }
            let parts = ReviewContentQuality.titleAndDetail(cleaned)
            // 单句就是完整事项，不再按字符数猜测标题。只有明确存在“标题：说明”时才拆分。
            var title = parts.count == 2 ? parts[0] : cleaned
            var detail = parts.count == 2 ? parts[1] : ""
            if DailySummaryContentFormatter.isNoiseTitle(title), !detail.isEmpty {
                title = detail
                detail = ""
            }
            result.append(DailySummaryItem(
                section: currentSection,
                title: title,
                detail: detail,
                evidenceIDs: defaultEvidenceIDs
            ))
        }
        return result
    }

    public static func items(
        from content: String,
        briefing: DailyBriefing?,
        todos: [DailySummaryTodo],
        defaultEvidenceIDs: [UUID]
    ) -> [DailySummaryItem] {
        var parsed = items(from: content, defaultEvidenceIDs: defaultEvidenceIDs)
        var evidence: [(text: String, ids: [UUID])] = todos.map { ("\($0.title) \($0.detail)", $0.sourceCaptureIDs) }
        if let briefing {
            evidence.append(contentsOf: briefing.progress.map { ("\($0.title) \($0.detail)", $0.evidenceIDs) })
            evidence.append(contentsOf: briefing.openLoops.map { ("\($0.title) \($0.detail)", $0.evidenceIDs) })
            evidence.append(contentsOf: briefing.nextActions.map { ("\($0.title) \($0.detail)", $0.evidenceIDs) })
            evidence.append(contentsOf: briefing.insights.map { ("\($0.title) \($0.detail)", $0.evidenceIDs) })
        }
        for index in parsed.indices {
            let itemText = normalized("\(parsed[index].title) \(parsed[index].detail)")
            guard let match = evidence.first(where: { candidate in
                let candidateText = normalized(candidate.text)
                return candidate.ids.isEmpty == false && (
                    candidateText.contains(itemText) || itemText.contains(candidateText) ||
                    overlap(itemText, candidateText) >= 2
                )
            }) else { continue }
            parsed[index].evidenceIDs = match.ids
        }
        return parsed
    }

    public static func markdown(from items: [DailySummaryItem]) -> String {
        let items = sanitized(items)
        return DailySummarySection.displaySections.compactMap { section in
            let values = items.filter { $0.section == section }
            guard !values.isEmpty else { return nil }
            let lines = values.map { item in
                item.detail.isEmpty || item.detail == item.title
                    ? "- \(item.title)"
                    : "- \(item.title)：\(item.detail)"
            }
            return "## \(section.title)\n\n" + lines.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }

    /// 将旧版七类总结迁移到三个用户维度，并在迁移过程中清理重复和算法术语。
    /// Model-reviewed text has already passed semantic checks. Do not reclassify it
    /// with the legacy keyword heuristics or repair titles by slicing the body.
    public static func modelValidated(_ items: [DailySummaryItem]) -> [DailySummaryItem] {
        var seen: Set<String> = []
        return items.compactMap { original in
            var item = original
            item.section = item.section.canonical
            item.title = sanitizedText(item.title).trimmingCharacters(in: .whitespacesAndNewlines)
            item.detail = sanitizedText(item.detail).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.title.isEmpty, !item.evidenceIDs.isEmpty,
                  seen.insert(item.section.rawValue + "|" + item.title + "|" + item.detail).inserted else { return nil }
            return item
        }
    }
    public static func reviewedMarkdown(from items: [DailySummaryItem]) -> String {
        DailySummarySection.displaySections.compactMap { section in
            let lines = modelValidated(items).filter { $0.section == section }.map { item in
                item.detail.isEmpty ? "- \(item.title)" : "- \(item.title)：\(item.detail)"
            }
            return lines.isEmpty ? nil : "## \(section.title)\n\n" + lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    public static func sanitized(_ items: [DailySummaryItem]) -> [DailySummaryItem] {
        var result: [DailySummaryItem] = []
        for original in items {
            var item = original
            item.section = item.section.canonical
            item.title = sanitizedText(item.title)
            item.detail = sanitizedText(item.detail)
            repairLegacyPrefixDuplication(in: &item)
            if DailySummaryContentFormatter.isNoiseTitle(item.title), !item.detail.isEmpty {
                item.title = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                item.detail = ""
            }
            if item.section == .actions {
                item.title = item.title.replacingOccurrences(
                    of: #"^(?:【(?:优先处理|建议先做|待办)】\s*|(?:未闭环|阻塞|建议)\s*[·：:]\s*)"#,
                    with: "",
                    options: .regularExpression
                )
                if isCategoricalActionTitle(item.title), !item.detail.isEmpty {
                    item.title = item.detail
                    item.detail = ""
                }
                guard DailySummaryContentFormatter.isUsableAction(title: item.title, detail: item.detail) else {
                    continue
                }
            }
            if item.section == .insights, isAlgorithmLabel(item.title) {
                guard isConcreteInsight(item.detail) else { continue }
                item.title = item.detail
                item.detail = ""
            }
            if item.section == .insights, isLowValueInsight(item) || !ReviewContentQuality.usefulInsight(title: item.title, detail: item.detail) { continue }
            item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            item.detail = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            repairLegacyPrefixDuplication(in: &item)
            guard !item.title.isEmpty else { continue }

            if let duplicateIndex = result.firstIndex(where: { isDuplicate($0, item) }) {
                var existing = result[duplicateIndex]
                if item.detail.count > existing.detail.count { existing.detail = item.detail }
                existing.evidenceIDs = Array(Set(existing.evidenceIDs + item.evidenceIDs))
                result[duplicateIndex] = existing
            } else {
                result.append(item)
            }
        }
        let actions = result.filter { $0.section == .actions }
        return result.filter { item in
            item.section != .insights || !actions.contains(where: { hasSameMeaning($0, item) })
        }
    }

    /// 模型 JSON、旧版 Markdown 和本地简报最终都会进入结构化条目；
    /// 在这一层统一清理展示标记，避免某条生成路径遗漏引用编号、Markdown 符号或第三人称“本人”。
    private static func sanitizedText(_ text: String) -> String {
        DailySummaryContentFormatter.cleanDisplayText(text)
    }

    /// 旧版曾把无冒号的长句截成前 42 个字符作为标题，同时把完整句子放进详情。
    /// 已保存的数据仍会带着这个形态；加载时恢复完整标题并清空重复详情。
    private static func repairLegacyPrefixDuplication(in item: inout DailySummaryItem) {
        guard !item.detail.isEmpty else { return }
        if item.detail == item.title || item.detail.hasPrefix(item.title) {
            item.title = item.detail
            item.detail = ""
        } else if item.title.hasPrefix(item.detail) {
            item.detail = ""
        }
    }

    private static func isCategoricalActionTitle(_ title: String) -> Bool {
        let normalized = title.replacingOccurrences(of: #"[\s\p{P}\p{S}]"#, with: "", options: .regularExpression)
        return ["未闭环", "阻塞", "建议", "下一步", "待办"].contains(normalized)
    }

    private static func isAlgorithmLabel(_ title: String) -> Bool {
        let normalized = title.replacingOccurrences(of: #"[\s\p{P}\p{S}]"#, with: "", options: .regularExpression)
        return normalized == "跨证据比较" || normalized.hasPrefix("行为模式") || normalized.hasPrefix("推断")
    }

    private static func isConcreteInsight(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let noise = ["证据不足", "暂无", "无明确", "跨证据", "行为模式"]
        return trimmed.count >= 8 && !noise.contains(where: trimmed.hasPrefix)
    }

    private static func isLowValueInsight(_ item: DailySummaryItem) -> Bool {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = "\(title)；\(item.detail)"
        if title == "可能" || title.hasPrefix("可能：") || title.hasPrefix("可能:") { return true }
        if title.contains("很可能") || title.contains("疑似") { return true }
        if item.detail.contains("同一天出现") && (title.contains("同一条") || title.contains("同一问题") || item.detail.contains("表明同一")) { return true }
        // 旧本地算法曾把 OCR 半句当成项目名，拼出“的、……已连续多日没有新进展”。
        if title.range(of: #"^(?:的|和|与|及|、|，|,|：|:)[、，,\s]"#, options: .regularExpression) != nil { return true }
        if title.contains("已连续多日没有新进展") || combined.contains("最近三天没有新的可追溯记录") { return true }
        // 截图数量不能证明真实工作切换，旧版按片段计数生成的判断不应继续展示。
        if title.contains("上下文切换偏多") && item.detail.contains("工作片段") { return true }
        if item.detail.contains("×|") || item.detail.contains("|×") { return true }
        let progressOnly = ["今天完成", "今天形成", "流程跑通", "已经提交", "已提交", "完成并提交"]
        let decisionSignals = ["风险", "连续", "多次", "反复", "异常", "冲突", "依赖", "停滞", "变化", "趋势"]
        return progressOnly.contains(where: combined.contains)
            && !decisionSignals.contains(where: combined.contains)
    }

    private static func isDuplicate(_ lhs: DailySummaryItem, _ rhs: DailySummaryItem) -> Bool {
        guard lhs.section == rhs.section else { return false }
        return hasSameMeaning(lhs, rhs)
    }

    private static func hasSameMeaning(_ lhs: DailySummaryItem, _ rhs: DailySummaryItem) -> Bool {
        let leftTitle = normalizedKey(lhs.title)
        let rightTitle = normalizedKey(rhs.title)
        if leftTitle == rightTitle { return true }
        let left = normalizedKey("\(lhs.title)\(lhs.detail)")
        let right = normalizedKey("\(rhs.title)\(rhs.detail)")
        return min(left.count, right.count) >= 8 && (left.contains(right) || right.contains(left))
    }

    private static func normalizedKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
            .lowercased()
    }

    private static func section(for heading: String) -> DailySummarySection? {
        let compact = heading.replacingOccurrences(of: " ", with: "")
        if compact.contains("当天进展") || compact.contains("今天推进了什么") { return .progress }
        if compact.contains("接下来要处理") { return .actions }
        if compact.contains("值得留意") { return .insights }
        if compact.contains("主线") { return .headline }
        if compact.contains("真正完成") || compact == "进展" { return .progress }
        if compact.contains("尚未闭环") || compact.contains("未闭环") { return .openLoops }
        if compact.contains("发现") { return .insights }
        if compact.contains("待办") { return .todos }
        if compact.contains("14天") || compact.contains("十四天") { return .recent }
        if compact.contains("下一步") { return .nextActions }
        return nil
    }

    private static func isPlaceholder(_ text: String) -> Bool {
        ["未发现明确待办", "暂无需要主动打断你的建议", "无需要继续跟进的明确事项"].contains(text)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased()
    }

    private static func overlap(_ lhs: String, _ rhs: String) -> Int {
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let left = Set(lhs.components(separatedBy: separators).filter { $0.count >= 2 })
        let right = Set(rhs.components(separatedBy: separators).filter { $0.count >= 2 })
        return left.intersection(right).count
    }

    private static func modelItem(
        _ value: DailySummaryModelItem,
        section: DailySummarySection,
        evidenceIDs: [UUID]
    ) -> DailySummaryItem? {
        let title = value.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail = value.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }
        return DailySummaryItem(section: section, title: title, detail: detail, evidenceIDs: evidenceIDs, actionCandidateID: section == .actions ? value.candidateID : nil)
    }
}

private struct DailySummaryModelResponse: Decodable {
    var headline: String?
    var progress: [DailySummaryModelItem]
    var actions: [DailySummaryModelItem]
    var insights: [DailySummaryModelItem]

    private enum CodingKeys: String, CodingKey { case headline, progress, actions, insights }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.progress) || container.contains(.actions) || container.contains(.insights) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a daily summary response"))
        }
        headline = try container.decodeIfPresent(String.self, forKey: .headline)
        progress = try container.decodeIfPresent([DailySummaryModelItem].self, forKey: .progress) ?? []
        actions = try container.decodeIfPresent([DailySummaryModelItem].self, forKey: .actions) ?? []
        insights = try container.decodeIfPresent([DailySummaryModelItem].self, forKey: .insights) ?? []
    }
}

private struct DailySummaryModelItem: Decodable {
    var title: String?
    var detail: String?
    var confidence: Double?
    var candidateID: UUID?
    var evidenceIndices: [Int]?
}

public struct DailySummary: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// 总结所对应的本地自然日，始终归一化为当天零点。
    public var day: Date
    public var createdAt: Date
    public var content: String
    public var sourceCaptureIDs: [UUID]
    /// 兼容旧存储键名；新代码应将其理解为统一行动事项，而不只是“待办”栏目。
    public var todos: [DailySummaryTodo]
    public var actions: [DailySummaryTodo] { todos }
    public var generationKind: DailySummaryGenerationKind
    /// 模型可用时 `content` 是主要展示；结构化简报用于本地兜底与后台状态整理。
    public var briefing: DailyBriefing?
    /// 结构化展示与条目级删除的数据源。Markdown 仅作为兼容与导出格式保留。
    public var items: [DailySummaryItem]
    /// 当天全部可接续事项。旧回顾没有这份列表时为空，读取方改用精选条目。
    public var ledger: [DailyMatterLedgerEntry] = []
    public var formatVersion: Int? = 2
    public var versions: [DailyReviewVersion]? = nil
    public var modelCoverage: ModelReviewCoverage? = nil
    public var modelOverview: String? = nil

    public init(
        id: UUID = UUID(),
        day: Date,
        createdAt: Date = .now,
        content: String,
        sourceCaptureIDs: [UUID],
        todos: [DailySummaryTodo],
        generationKind: DailySummaryGenerationKind,
        briefing: DailyBriefing? = nil,
        items: [DailySummaryItem]? = nil
    ) {
        self.id = id
        self.day = Calendar.current.startOfDay(for: day)
        self.createdAt = createdAt
        self.content = content
        self.sourceCaptureIDs = sourceCaptureIDs
        self.todos = todos.filter {
            DailySummaryContentFormatter.isUsableAction(title: $0.title, detail: $0.detail)
        }
        self.generationKind = generationKind
        self.briefing = briefing
        let persistedItems = items ?? []
        let resolvedItems = persistedItems.isEmpty && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? DailySummaryItemParser.items(
                from: content,
                briefing: briefing,
                todos: todos,
                defaultEvidenceIDs: sourceCaptureIDs
            )
            : persistedItems
        self.items = DailySummaryItemParser.sanitized(resolvedItems)
        self.ledger = []
    }

    private enum CodingKeys: String, CodingKey {
        case id, day, createdAt, content, sourceCaptureIDs, todos, generationKind, briefing, items, ledger, formatVersion, versions, modelCoverage, modelOverview
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        versions = try container.decodeIfPresent([DailyReviewVersion].self, forKey: .versions)
        modelCoverage = try container.decodeIfPresent(ModelReviewCoverage.self, forKey: .modelCoverage)
        modelOverview = try container.decodeIfPresent(String.self, forKey: .modelOverview)
        formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion)
        id = try container.decode(UUID.self, forKey: .id)
        day = Calendar.current.startOfDay(for: try container.decode(Date.self, forKey: .day))
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        content = try container.decode(String.self, forKey: .content)
        sourceCaptureIDs = try container.decodeIfPresent([UUID].self, forKey: .sourceCaptureIDs) ?? []
        let decodedTodos = try container.decodeIfPresent([DailySummaryTodo].self, forKey: .todos) ?? []
        todos = modelCoverage == nil ? decodedTodos.filter {
            DailySummaryContentFormatter.isUsableAction(title: $0.title, detail: $0.detail)
        } : decodedTodos
        generationKind = try container.decodeIfPresent(DailySummaryGenerationKind.self, forKey: .generationKind) ?? .localFallback
        briefing = try container.decodeIfPresent(DailyBriefing.self, forKey: .briefing)
        let persistedItems = try container.decodeIfPresent([DailySummaryItem].self, forKey: .items) ?? []
        let decodedItems = persistedItems.isEmpty && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? DailySummaryItemParser.items(
                from: content,
                briefing: briefing,
                todos: todos,
                defaultEvidenceIDs: sourceCaptureIDs
            )
            : persistedItems
        items = modelCoverage == nil ? DailySummaryItemParser.sanitized(decodedItems) : DailySummaryItemParser.modelValidated(decodedItems)
        ledger = try container.decodeIfPresent([DailyMatterLedgerEntry].self, forKey: .ledger) ?? []
    }

    /// Matches a ledger row corresponding to a highlight item, covering both newly generated
    /// summaries (shared UUID) and previously persisted summaries (independent UUIDs).
    public static func ledgerEntry(_ entry: DailyMatterLedgerEntry, matches item: DailySummaryItem) -> Bool {
        if entry.id == item.id { return true }
        let entryTitle = DailyReviewPresentation.key(entry.title)
        let itemTitle = DailyReviewPresentation.key(item.title)
        guard !entryTitle.isEmpty, entryTitle == itemTitle else { return false }
        let sameSection = DailySummarySection(rawValue: entry.section)?.canonical == item.section.canonical
        let entrySources = Set(entry.evidenceIDs)
        let itemSources = Set(item.evidenceIDs)
        let sharesEvidence = (!entrySources.isEmpty && !itemSources.isEmpty && !entrySources.isDisjoint(with: itemSources))
            || (entrySources.isEmpty && itemSources.isEmpty)
        if sameSection && sharesEvidence { return true }
        let entryTopic = entry.topic.map(DailyReviewPresentation.key) ?? ""
        let itemTopic = item.knowledge?.topic.map(DailyReviewPresentation.key) ?? ""
        return sameSection && entryTopic == itemTopic
            && DailySummaryContentFormatter.normalizingSelfReference(in: entry.detail)
                == DailySummaryContentFormatter.normalizingSelfReference(in: item.detail)
    }

    /// Returns true when the day's overview appears to mention the given item's title or topic.
    public static func overview(_ overview: String?, mentions item: DailySummaryItem) -> Bool {
        guard let overview, !overview.isEmpty else { return false }
        let overviewKey = DailyReviewPresentation.key(overview)
        guard !overviewKey.isEmpty else { return false }
        let titleKey = DailyReviewPresentation.key(item.title)
        if titleKey.count >= 4, overviewKey.contains(titleKey) { return true }
        if let topic = item.knowledge?.topic {
            let topicKey = DailyReviewPresentation.key(topic)
            if topicKey.count >= 2, overviewKey.contains(topicKey) { return true }
        }
        return false
    }
}

public enum DailySummaryTargetDay: String, Codable, CaseIterable, Hashable, Sendable {
    case previousDay
    case sameDay

    public var title: String {
        switch self {
        case .previousDay: RecallLocalization.both("前一天（适合早间）", "Previous day (morning)")
        case .sameDay: RecallLocalization.both("当天（适合晚间）", "Same day (evening)")
        }
    }
}

public struct DailySummarySettings: Codable, Hashable, Sendable {
    public static let automaticLookbackDays = 14
    /// 开机/唤醒补跑时，对「已有回顾但新增了未纳入记录」的日期的回看天数，避免突然重跑两周前的旧回顾。
    public static let automaticRefreshLookbackDays = 3
    public var isEnabled: Bool
    public var hour: Int
    public var minute: Int
    /// 默认关闭；只有用户在设置中明确打开后才请求通知权限。
    public var notifyWhenReady: Bool?
    /// 自动汇总的目标日期：默认 `previousDay`（汇总前一天，兼容历史配置）；用户可切换为 `sameDay`（晚间汇总当天）。
    public var targetDay: DailySummaryTargetDay?

    public var resolvedTargetDay: DailySummaryTargetDay { targetDay ?? .previousDay }

    public init(
        isEnabled: Bool = false,
        hour: Int = 0,
        minute: Int = 5,
        notifyWhenReady: Bool = false,
        targetDay: DailySummaryTargetDay? = nil
    ) {
        self.isEnabled = isEnabled
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.notifyWhenReady = notifyWhenReady
        self.targetDay = targetDay
    }

    public func triggerDate(on day: Date, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// Returns the wall-clock date/time when an automatic review for `targetDay` becomes due.
    public func scheduledTriggerDate(forTargetDay targetDay: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: targetDay)
        switch resolvedTargetDay {
        case .previousDay:
            let nextDay = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            return triggerDate(on: nextDay, calendar: calendar)
        case .sameDay:
            return triggerDate(on: start, calendar: calendar)
        }
    }
}

public struct DailySummaryGeneration: Sendable {
    public var content: String
    public var sourceCaptureIDs: [UUID]
    public var todos: [DailySummaryTodo]
    public var actions: [DailySummaryTodo] { todos }
    public var items: [DailySummaryItem]
    public var formatVersion: Int? = 2
    public var versions: [DailyReviewVersion]? = nil
    public var modelCoverage: ModelReviewCoverage? = nil
    public var modelOverview: String? = nil
    public var generationKind: DailySummaryGenerationKind
    public var briefing: DailyBriefing
    public var consolidation: IntelligenceConsolidation
    public var modelIssue: LLMResponseFailure?

    public init(
        content: String,
        sourceCaptureIDs: [UUID],
        todos: [DailySummaryTodo],
        items: [DailySummaryItem] = [],
        generationKind: DailySummaryGenerationKind,
        briefing: DailyBriefing,
        consolidation: IntelligenceConsolidation,
        modelIssue: LLMResponseFailure? = nil
    ) {
        self.content = content
        self.sourceCaptureIDs = sourceCaptureIDs
        self.todos = todos
        self.items = items
        self.generationKind = generationKind
        self.briefing = briefing
        self.consolidation = consolidation
        self.modelIssue = modelIssue
    }
}

/// Kept so existing verifier fixtures can still exercise the old excerpt path. The app does not call it.
/// Formal daily reviews are produced by DirectDailyReviewEngine.
/// 调用方必须自行确认用户已启用云端文本使用；本类型不会读取截图或写入持久化存储。
public struct DailySummaryGenerator: Sendable {
    public let maxRecords: Int
    public let maxCharactersPerRecord: Int
    public let maxRecentSummaries: Int
    public let maxCharactersPerRecentSummary: Int
    private let intelligenceEngine: PersonalIntelligenceEngine

    public init(
        maxRecords: Int = 36,
        maxCharactersPerRecord: Int = 720,
        maxRecentSummaries: Int = 14,
        maxCharactersPerRecentSummary: Int = 1_000,
        intelligenceEngine: PersonalIntelligenceEngine = PersonalIntelligenceEngine()
    ) {
        self.maxRecords = max(maxRecords, 1)
        self.maxCharactersPerRecord = max(maxCharactersPerRecord, 120)
        self.maxRecentSummaries = min(max(maxRecentSummaries, 1), 14)
        self.maxCharactersPerRecentSummary = max(maxCharactersPerRecentSummary, 240)
        self.intelligenceEngine = intelligenceEngine
    }

    public func sourceRecords(for day: Date, from captures: [CaptureRecord], calendar: Calendar = .current) -> [CaptureRecord] {
        let scopeIDs = Set(captures.map(\.id))
        let candidates = captures.map { $0.scopingUnderstanding(to: scopeIDs) }
            .filter { $0.eventTemplate != .dailyReview && calendar.isDate($0.createdAt, inSameDayAs: day) }
            .sorted { $0.createdAt < $1.createdAt }
        let selected: [CaptureRecord]
        if candidates.count <= maxRecords {
            selected = candidates
        } else {
            // 时间覆盖 + 重要性采样，避免旧实现只取上午前 24 条而丢失当天后半段。
            let anchorCount = min(6, maxRecords / 3)
            let anchors = Array(candidates.prefix(anchorCount)) + Array(candidates.suffix(anchorCount))
            let remaining = candidates
                .filter { candidate in !anchors.contains(where: { $0.id == candidate.id }) }
                .sorted { recordImportance($0) > recordImportance($1) }
                .prefix(maxRecords - anchors.count)
            selected = (anchors + remaining).sorted { $0.createdAt < $1.createdAt }
        }

        return selected.map { record in
            var minimized = record
            minimized.imageRelativePath = nil
            minimized.windowTitle = nil
            if record.understanding != nil {
                minimized.ocrText = CaptureUnderstandingEngine.context(record, limit: maxCharactersPerRecord * 3)
                minimized.summary = nil; minimized.recognition = nil
                return minimized
            }
            let rawExcerpt = String(record.ocrText.prefix(maxCharactersPerRecord))
            // 聊天角色标签比旧的本地纯文本摘要更可靠；不能让摘要再次抹掉“谁说的”。
            if !record.ocrText.contains("[聊天·"),
               let summary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                minimized.ocrText = "本地摘要：\(String(summary.prefix(280)))\n原始摘录：\(rawExcerpt)"
            } else {
                minimized.ocrText = rawExcerpt
            }
            minimized.summary = nil
            return minimized
        }
    }

    /// 仅选择目标日前的十四个自然日中已保存的总结；当天和更早数据均不参与。
    public func recentSummaries(for day: Date, from summaries: [DailySummary], calendar: Calendar = .current) -> [DailySummary] {
        let targetDay = calendar.startOfDay(for: day)
        let earliestDay = calendar.date(byAdding: .day, value: -14, to: targetDay) ?? targetDay
        return summaries
            .filter { $0.day >= earliestDay && $0.day < targetDay }
            .sorted { $0.day > $1.day }
            .prefix(maxRecentSummaries)
            .map { summary in
                var minimized = summary
                minimized.content = String(summary.content.prefix(maxCharactersPerRecentSummary))
                return minimized
            }
    }

    public func todos(from records: [CaptureRecord], existingReminders: [ReminderCandidate] = []) -> [DailySummaryTodo] {
        let closed = existingReminders.filter { [.completed, .cancelled, .dismissed].contains($0.status) }
        let candidates = ReminderExtractor().candidates(from: records, existing: closed)
        return candidates.map { candidate in
            // 识别把握和存在日期都不等于重要程度。只有来源明确标注紧急才提高优先级。
            let priority: DailySummaryTodoPriority = ["紧急", "优先处理", "务必先"].contains(where: candidate.detail.contains) ? .high : .normal
            return DailySummaryTodo(
                id: candidate.id,
                title: candidate.title,
                detail: actionDetail(for: candidate),
                status: candidate.status == .completed ? .completed : (candidate.status == .dismissed || candidate.status == .cancelled ? .ignored : .pending),
                dueAt: candidate.dueAt,
                reminderAt: candidate.scheduledAt,
                sourceCaptureIDs: candidate.sourceCaptureIDs,
                priority: priority,
                firstSeenAt: candidate.createdAt,
                updatedAt: candidate.updatedAt
            )
        }
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority == .high }
            switch (lhs.dueAt, rhs.dueAt) {
            case let (left?, right?): return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.title < rhs.title
            }
        }
    }

    private func actionDetail(for candidate: ReminderCandidate) -> String {
        var excerpt = candidate.detail.components(separatedBy: .newlines).dropFirst().joined(separator: "\n")
            .replacingOccurrences(of: #"^(?:待办|任务|todo|下一步)\s*[:：\-]\s*|^(?:请)?(?:提醒我|记得|别忘|务必)\s*[:：，,]?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n。；;"))
        if excerpt.hasPrefix(candidate.title) {
            excerpt = String(excerpt.dropFirst(candidate.title.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n，,；;。"))
        }
        if candidate.title == "待" + excerpt { excerpt = "" }
        let provenance = candidate.detail.hasPrefix("对方请求") ? "对方提出的请求，尚未确认完成。" : ""
        return provenance + excerpt
    }

    public func generate(
        day: Date,
        from captures: [CaptureRecord],
        previousSummaries: [DailySummary] = [],
        existingEpisodes: [WorkEpisode] = [],
        previousProjects: [ProjectState] = [],
        existingMemories: [UserMemory] = [],
        previousInsights: [PersonalInsight] = [],
        feedback: [InsightFeedback] = [],
        feedbackInstructions: String = "",
        feedbackRejectedActions: [SummaryFeedbackItem] = [],
        existingRoutines: [LearnedRoutine] = [],
        existingReminders: [ReminderCandidate] = [],
        memoryKnowledge: MemoryKnowledge = MemoryKnowledge(),
        memoryKnowledgeSettings: MemoryKnowledgeSettings = MemoryKnowledgeSettings(),
        responder: (any LLMResponding)? = nil,
        beforeModelCall: @Sendable (Set<UUID>) async throws -> Void = { _ in },
        calendar: Calendar = .current
    ) async throws -> DailySummaryGeneration {
        let records = sourceRecords(for: day, from: captures, calendar: calendar)
        let originalDayRecords = captures.filter {
            $0.eventTemplate != .dailyReview && calendar.isDate($0.createdAt, inSameDayAs: day)
        }
        let priorityTodos = todos(from: originalDayRecords, existingReminders: existingReminders).filter { candidate in
            !feedbackRejectedActions.contains { item in
                item.title.filter { $0.isLetter || $0.isNumber }.lowercased() == candidate.title.filter { $0.isLetter || $0.isNumber }.lowercased()
                    && !Set(item.sourceIDs).isDisjoint(with: candidate.sourceCaptureIDs)
            }
        }
        let extractedConsolidation = intelligenceEngine.consolidate(
            day: day,
            records: captures,
            existingEpisodes: existingEpisodes,
            previousProjects: previousProjects,
            existingMemories: existingMemories,
            previousInsights: previousInsights,
            feedback: feedback,
            existingRoutines: existingRoutines,
            calendar: calendar
        )
        var evidenceState = RecallState(captures: captures, episodes: existingEpisodes, projects: previousProjects,
            userMemories: existingMemories, memoryKnowledge: memoryKnowledge, memoryKnowledgeSettings: memoryKnowledgeSettings)
        evidenceState.memoryKnowledge = MemoryKnowledgeEngine().reconcile(evidenceState)
        let consolidation = MemoryKnowledgeEngine().canonicalConsolidation(day: day, state: evidenceState,
            fallback: extractedConsolidation, calendar: calendar)
        guard !records.isEmpty else {
            let content = emptyDaySummary(for: day)
            return DailySummaryGeneration(
                content: content,
                sourceCaptureIDs: [],
                todos: [],
                items: DailySummaryItemParser.items(from: content, defaultEvidenceIDs: []),
                generationKind: .localFallback,
                briefing: consolidation.briefing,
                consolidation: consolidation
            )
        }

        guard let responder else {
            let extractedItems = localItems(
                briefing: consolidation.briefing,
                todos: priorityTodos,
                defaultEvidenceIDs: records.map(\.id)
            )
            let actions = Array(priorityTodos.prefix(3))
            let items = replacingActionItems(in: extractedItems, with: actions)
            return DailySummaryGeneration(
                content: DailySummaryItemParser.markdown(from: items),
                sourceCaptureIDs: records.map(\.id),
                todos: actions,
                items: items,
                generationKind: .localFallback,
                briefing: consolidation.briefing,
                consolidation: consolidation
            )
        }

        let sentEvidenceIDs = Set(records.map(\.id))
        let reviewableActions = Array(priorityTodos.filter { !Set($0.sourceCaptureIDs).isDisjoint(with: sentEvidenceIDs) }.prefix(12))
        let activeProjectKeys = Set(consolidation.episodes.map(\.projectKey))
        let scopeClaimIDs = Set(evidenceState.memoryKnowledge.claims.filter {
            $0.usable() && ($0.scope == .global || ($0.scope == .project && activeProjectKeys.contains($0.scopeID ?? "")))
        }.map(\.id))
        let contextualMemories = Array(consolidation.memories.filter { scopeClaimIDs.contains($0.id) }.prefix(8))
        let earliestContextDay = calendar.date(byAdding: .day, value: -14, to: calendar.startOfDay(for: day)) ?? day
        let contextualProjects = Array(previousProjects.filter {
            activeProjectKeys.contains($0.projectKey) && $0.lastActiveAt >= earliestContextDay && isUsableHistoricalProject($0)
        }.prefix(8))
        let contextualSourceIDs = Set(contextualMemories.flatMap(\.evidenceIDs) + contextualProjects.flatMap(\.evidenceIDs))
        let modelSourceIDs = Set(records.map(\.id)).union(contextualSourceIDs)
        let question = cloudPrompt(for: day, todos: reviewableActions) + (feedbackInstructions.isEmpty ? "" : "\n" + PrivacyEngine().redact(feedbackInstructions))
        let background = structuredContext(targetDay: day, activeProjectKeys: activeProjectKeys,
            previousProjects: contextualProjects, memories: contextualMemories, calendar: calendar)
        var structuredItems: [DailySummaryItem]?
        var modelIssue: LLMResponseFailure?
        // A fresh bounded attempt, never an appended continuation of partial JSON/reasoning.
        // The caller rechecks privacy and source versions before every external request.
        for attempt in 0..<2 {
            try Task.checkCancellation()
            try await beforeModelCall(modelSourceIDs)
            do {
                let repair = attempt == 0 ? "" : "\n上次未完成本任务。本次只返回规定的完整 JSON 对象，保留必要事实与来源编号，不要输出解释、推理过程或 Markdown。"
                let answer = try await responder.answer(to: LLMRequest(question: question + repair,
                    context: records, supplementaryContext: background, purpose: .dailySummary,
                    outputTokenLimit: attempt == 0 ? 6_000 : 8_000))
                if let parsed = DailySummaryItemParser.itemsFromModelResponse(answer.content,
                    defaultEvidenceIDs: records.map(\.id), strictEvidence: true) {
                    structuredItems = parsed; modelIssue = nil; break
                }
                modelIssue = LLMResponseFailure(reason: .structuredFormat)
            } catch let failure as LLMResponseFailure where attempt == 0 && [.truncated, .reasoningOnly].contains(failure.reason) {
                modelIssue = failure
            }
        }
        // Failed regeneration must not replace a user's existing report with a weaker fallback.
        if structuredItems == nil, previousSummaries.contains(where: { calendar.isDate($0.day, inSameDayAs: day) }) {
            throw modelIssue ?? LLMResponseFailure(reason: .structuredFormat)
        }
        let modelItems = structuredItems ?? []
        let fallbackItems = localItems(
            briefing: consolidation.briefing,
            todos: priorityTodos,
            defaultEvidenceIDs: records.map(\.id)
        )
        let hasValidModelResponse = structuredItems != nil
        let evidenceByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, actionKey($0.ocrText)) })
        let groundedModelItems = modelItems.filter { item in
            guard item.section == .insights else { return true }
            // 旧 Markdown 没有逐项来源协议，不能用整份请求的来源冒充该结论的证据。
            guard structuredItems != nil else { return false }
            let independentTexts = Set(item.evidenceIDs.compactMap { evidenceByID[$0] }.filter { !$0.isEmpty })
            return independentTexts.count >= 2
        }
        let extractedItems = hasValidModelResponse ? limited(groundedModelItems) : fallbackItems
        let actions = hasValidModelResponse
            ? unifiedActions(from: modelItems, ruleActions: reviewableActions, now: day)
            : Array(priorityTodos.prefix(3))
        let finalItems = replacingActionItems(in: extractedItems, with: actions)
        if !feedbackInstructions.isEmpty {
            let auditPrompt = """
            独立核对以下每日回顾是否忠于提供的事实、归属、日期、完成状态，且解决了用户在相同范围内提出的要求；不得将历史更正泛化为新事实。任何不符或不确定都拒绝。
            只输出 {"accepted":true} 或 {"accepted":false}。
            用户要求数据：\(PrivacyEngine().redact(feedbackInstructions))
            待核验回顾数据：\(PrivacyEngine().redact(DailySummaryItemParser.markdown(from: finalItems)))
            """
            struct Audit: Decodable { let accepted: Bool }
            var accepted: Bool?
            for attempt in 0..<2 {
                try Task.checkCancellation()
                try await beforeModelCall(modelSourceIDs)
                do {
                    let checked = try await responder.answer(to: LLMRequest(question: auditPrompt,
                        context: records, purpose: .summaryFeedbackAudit, outputTokenLimit: attempt == 0 ? 4_000 : 8_000))
                    if let a = checked.content.firstIndex(of: "{"), let b = checked.content.lastIndex(of: "}"), a <= b,
                       let data = String(checked.content[a...b]).data(using: .utf8),
                       let result = try? JSONDecoder().decode(Audit.self, from: data) {
                        accepted = result.accepted; break
                    }
                } catch let failure as LLMResponseFailure where attempt == 0 && [.truncated, .reasoningOnly].contains(failure.reason) { continue }
            }
            guard accepted == true else { throw SummaryFeedbackError.rejected }
        }
        return DailySummaryGeneration(
            content: DailySummaryItemParser.markdown(from: finalItems),
            sourceCaptureIDs: Array(Set(records.map(\.id)).union(contextualSourceIDs)).sorted { $0.uuidString < $1.uuidString },
            todos: actions,
            items: finalItems,
            generationKind: hasValidModelResponse ? .cloud : .localFallback,
            briefing: consolidation.briefing,
            consolidation: consolidation,
            modelIssue: modelIssue
        )
    }

    public func localSummary(
        for day: Date,
        briefing: DailyBriefing,
        todos: [DailySummaryTodo],
        recentSummaries: [DailySummary]
    ) -> String {
        let items = localItems(briefing: briefing, todos: todos, defaultEvidenceIDs: [])
        return DailySummaryItemParser.markdown(from: items)
    }

    private func emptyDaySummary(for day: Date) -> String {
        "## 今天推进了什么\n\n- 当天没有可汇总的显式记录。"
    }

    private func localItems(
        briefing: DailyBriefing,
        todos: [DailySummaryTodo],
        defaultEvidenceIDs: [UUID]
    ) -> [DailySummaryItem] {
        var items: [DailySummaryItem] = []
        let headline = briefing.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        if !headline.isEmpty {
            items.append(DailySummaryItem(section: .progress, title: headline, evidenceIDs: defaultEvidenceIDs))
        }
        items.append(contentsOf: briefing.progress.map {
            DailySummaryItem(section: .progress, title: $0.title, detail: $0.detail, evidenceIDs: $0.evidenceIDs)
        })

        let activeTodos = todos.filter { $0.status == .pending || $0.status == .inProgress }
        items.append(contentsOf: activeTodos.map { todo in
            DailySummaryItem(section: .actions, title: todo.title, detail: todo.detail, evidenceIDs: todo.sourceCaptureIDs)
        })
        // 工作片段里的“未闭环”只按关键词推断，不具有待办主体/动作的证据强度。
        // 行动栏目由逐条原始记录核准的规则候选驱动。

        items.append(contentsOf: briefing.insights.compactMap { insight in
            guard insight.confidence >= 0.75 else { return nil }
            return DailySummaryItem(section: .insights, title: insight.title, detail: insight.detail, evidenceIDs: insight.evidenceIDs)
        })
        return limited(DailySummaryItemParser.sanitized(items))
    }

    private func limited(_ items: [DailySummaryItem]) -> [DailySummaryItem] {
        DailySummarySection.displaySections.flatMap { section in
            let limit = section == .progress ? 4 : 3
            return Array(items.filter { $0.section == section }.prefix(limit))
        }
    }

    private func unifiedActions(
        from items: [DailySummaryItem],
        ruleActions: [DailySummaryTodo],
        now: Date
    ) -> [DailySummaryTodo] {
        let eligible = ruleActions.filter {
            ($0.status == .pending || $0.status == .inProgress)
                && DailySummaryContentFormatter.isUsableAction(title: $0.title, detail: $0.detail)
        }
        var result: [DailySummaryTodo] = []
        // 模型有否决权。候选 ID 保留原始证据与时间；旧 Markdown 仅支持标题完全一致的候选。
        for item in items where item.section == .actions {
            guard var action = eligible.first(where: {
                item.actionCandidateID == nil
                    ? actionKey($0.title) == actionKey(item.title)
                    : $0.id == item.actionCandidateID
            }), !result.contains(where: { $0.id == action.id }),
                  sameActionSubject(action.title, item.title),
                  DailySummaryContentFormatter.isUsableAction(title: item.title, detail: item.detail) else { continue }
            action.title = item.title
            action.detail = item.detail
            action.updatedAt = now
            result.append(action)
        }
        return Array(result.prefix(3))
    }

    private func sameActionSubject(_ original: String, _ rewritten: String) -> Bool {
        let left = actionKey(original), right = actionKey(rewritten)
        if left == right { return true }
        func pairs(_ value: String) -> Set<String> {
            let chars = Array(value)
            guard chars.count > 1 else { return [] }
            return Set((0..<(chars.count - 1)).map { String(chars[$0...($0 + 1)]) })
        }
        let a = pairs(left), b = pairs(right)
        let shared = a.intersection(b).count
        return shared >= 3 && Double(shared) / Double(max(min(a.count, b.count), 1)) >= 0.4
    }

    private func actionKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
            .lowercased()
    }

    private func replacingActionItems(
        in items: [DailySummaryItem],
        with actions: [DailySummaryTodo]
    ) -> [DailySummaryItem] {
        let nonActions = items.filter { $0.section != .actions }
        let actionItems = actions.map { action in
            let timing = [
                action.dueAt.map { "截止：\($0.formatted(date: .abbreviated, time: .shortened))" },
                action.reminderAt.map { "提醒：\($0.formatted(date: .abbreviated, time: .shortened))" }
            ].compactMap { $0 }.joined(separator: "；")
            return DailySummaryItem(
                section: .actions,
                title: action.title,
                detail: [action.detail, timing].filter { !$0.isEmpty }.joined(separator: "；"),
                evidenceIDs: action.sourceCaptureIDs
            )
        }
        return limited(DailySummaryItemParser.sanitized(nonActions + actionItems))
    }

    private func structuredContext(
        targetDay: Date,
        activeProjectKeys: Set<String>,
        previousProjects: [ProjectState],
        memories: [UserMemory],
        calendar: Calendar
    ) -> String? {
        guard !previousProjects.isEmpty || !memories.isEmpty else { return nil }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_Hans_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let earliestDay = calendar.date(byAdding: .day, value: -14, to: calendar.startOfDay(for: targetDay)) ?? targetDay
        let projects = previousProjects
            .filter { activeProjectKeys.contains($0.projectKey) }
            .filter { $0.lastActiveAt >= earliestDay }
            .filter { isUsableHistoricalProject($0) }
            .prefix(8)
            .map { project in
            "- \(project.displayName)（最近活动 \(dateFormatter.string(from: project.lastActiveAt))）：\(project.currentState)；已记录动作：\(project.nextAction ?? "无")"
        }
        let memoryLines = memories
            .filter { $0.status == .confirmed }
            .prefix(8)
            .map { "- \($0.kind.title)：\($0.content)" }
        return [
            "当天仍在推进项目的历史状态（只用于解释当天变化，不得直接当作当天事实或提醒）：\n\(projects.isEmpty ? "无" : projects.joined(separator: "\n"))",
            "后台长期记忆（只用于理解用户，不得直接写成当天进展或待办）：\n\(memoryLines.isEmpty ? "无" : memoryLines.joined(separator: "\n"))"
        ].joined(separator: "\n\n")
    }

    private func isUsableCarryOverTodo(_ todo: DailySummaryTodo) -> Bool {
        let title = todo.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...100).contains(title.count) else { return false }
        let abstractDirections = ["产品方向", "改进方向", "设计理念", "愿景", "以系统流程为中心", "以用户为中心"]
        if todo.dueAt == nil, abstractDirections.contains(where: title.contains) { return false }
        return todo.dueAt != nil || !DailySummaryContentFormatter.validatedNextActions(from: [title], limit: 1).isEmpty
    }

    private func isUsableHistoricalProject(_ project: ProjectState) -> Bool {
        guard (2...42).contains(project.displayName.count),
              !project.projectKey.hasPrefix("app:"),
              !project.projectKey.hasPrefix("unresolved:") else { return false }
        let normalizedName = project.displayName
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
            .lowercased()
        let tools = ["微信", "企业微信", "wechat", "wecom", "chrome", "safari", "xcode", "terminal", "zsh", "chatgpt", "claude", "codex", "localmcp"]
        if tools.contains(normalizedName) { return false }
        if normalizedName.range(of: #"^[a-f0-9]{6,12}[a-z]?$"#, options: .regularExpression) != nil { return false }
        let text = "\(project.displayName) \(project.currentState)"
        let noise = ["通讯录", "微盘", "工作台", "标签页", "200keeper", "×", "|S", "Q 搜索"]
        return noise.filter(text.contains).count < 2
    }

    private func cloudPrompt(for day: Date, todos: [DailySummaryTodo]) -> String {
        let date = day.formatted(.dateTime.year().month().day())
        let knownTodos: String
        if todos.isEmpty {
            knownTodos = "无通过来源准入的候选。本次 actions 必须为空数组。"
        } else {
            knownTodos = todos.map { todo in
                let due = todo.dueAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "未推断时间"
                return "- candidateID=\(todo.id.uuidString)：\(todo.title)（\(due)）；上下文：\(todo.detail)"
            }.joined(separator: "\n")
        }
        return """
        请基于已提供的、仅属于 \(date) 的记忆证据，生成一份高密度的简体中文个人简报。不要按时间逐条复述操作，不能补充证据之外的事实。你的工作是从嘈杂 OCR 中恢复少量有价值的具体事情，而不是转录屏幕文字。

        只输出一个合法 JSON 对象，不要输出 Markdown、代码围栏或解释文字。结构必须是：
        {
          "headline": "一句话概括今天真正推进的具体事情",
          "progress": [{"title": "具体成果", "detail": "实际变化或可验证结果", "evidenceIndices": [1]}],
          "actions": [{"candidateID": "对应候选的 UUID", "title": "对象明确的可执行动作", "detail": "状态、截止或判断完成的标准"}],
          "insights": [{"title": "具体的新规律、风险或决策线索", "detail": "为什么值得留意", "confidence": 0.0, "evidenceIndices": [1, 2]}]
        }

        页面最终只回答三个问题：今天推进了什么、接下来要处理什么、有什么值得留意。不要把“尚未闭环、待办、下一步、提醒、近14天”拆成并列分类；它们都是 action 的状态、优先级、通知方式或筛选条件。同一事项只能出现一次。actions 最多 3 条；没有明确动作就返回空数组。不自行赋予优先级。

        应用名、工具名和网站名（例如微信、企业微信、Chrome、IDE、终端）只能作为证据来源，绝不能直接充当“主线”“进展”“尚未闭环”“发现”或行动建议的事项名称。每项结论必须落到可验证的具体事情，例如某个项目、功能、问题、交付物、决定或下一步动作；无法从证据中识别具体事情时，明确写“证据不足”，不要用工具名代替，也不要猜测。

        先做证据清洗：丢弃菜单、通讯录、标签页列表、搜索词列表、终端噪声、单独的 commit 哈希、截断乱码和重复截图；证据中出现非 \(date) 的旧日期时，不得把旧内容当作当天进展。只有“完成/合并/提交”却没有说明完成了什么，也不得列为进展。最多保留 3 条主线，每条用“具体事项 + 实际变化/结果 + 下一步”表达；多条证据指向同一事项时必须合并，禁止把互不相关的 OCR 片段拼成一个标题。

        聊天证据中的“[聊天·自己]”表示已识别为用户发送的内容（不一定在右侧），“[聊天·对方]”表示联系人或助手的内容，“[聊天·角色未知]”表示无法可靠判断。只有“自己”的表达才能作为用户的决定、承诺、偏好、经历或已完成事项；“对方”的请求可以形成用户待处理动作，但必须明确是对方提出，绝不能改写成用户已经决定或完成；角色未知时不得推断说话人。Slack 等频道中的发言者姓名只表示显示名称，不能据此认定是当前用户；频道日期与时间标记是可见聊天时间，系统事件和截断片段不能当成用户的行动或个人事实。附有“[内容·资料]”或“[内容·附件]”的内容只是保存、引用的材料或文件卡片，即使由自己发送，也不得据此推断用户的偏好、经历、承诺或完成事项；应使用相邻的明确个人表达作为依据。

        insights 最多 3 项，只写跨记录比较后才成立且对用户有决策价值的判断；单条记录、网页标签、导航文字和模型回复不得直接当作用户事实。不得用知识笔记中的观点解释用户当天的心理或行为，不得因为同一天跑通一两次流程就声称“稳定、可复用”或形成长期方法；这类内容应留在 progress。两件事同日出现不代表同一根因，不得把生产超时与其他功能问题仅凭时间接近推为同一链路。只有跨时间重复出现且证据确实支持的风险、异常、冲突、停滞、稳定规律或会改变后续决策的信号才进入 insights。不要根据截图数量或片段数量推断用户的工作节奏。title 必须独立概括具体对象和变化；不能截取 detail 的前半段，detail 不能重复 title；时间（如 19:48）、URL、文件名和括号内内容不能按冒号拆开。title 必须是完整、可独立阅读的结论，不能是截断半句、以连接词开头或原始 OCR 残片；detail 只写支撑结论的事实，不要附带伪造的“下一步”。confidence 是仅供后台过滤的 0 到 1 数值，低于 0.75 必须返回空数组，正文标题禁止出现“可能”“置信度”“跨证据比较”“行为模式”等算法术语；证据不足时返回空数组。

        actions 采用“默认不成立”的严格准入：只有证据明确表达为用户的待办、提醒、承诺，或同时包含明确日历时间与用户可执行动作时才输出。每条必须同时包含对象、动作和可判断的结果，例如“补充退款幂等测试并提交 PR”。技术规则中的 TTL、30 分钟无操作过期、每天最多登录一次、系统配置时长不是用户的截止时间，绝不能推算为明天 9:00 的提醒。对方陈述、助手回答、条件句“若业务确认就……”和已完成事项也不属于用户的待办。禁止仅因出现“任务、完成、需要、检查”等词就推断行动；禁止把文章/笔记观点、知识内容、系统错误提示（如“网络异常，请检查后重试”）、助手向用户提出的问题、缺少对象的残句写入 actions。没有足够明确的行动时必须返回空数组，页面会隐藏整个“接下来要处理”模块。不要从旧总结快照复制行动事项。

        insights 与 actions 必须互斥。insights 表示会影响判断的事实、风险、规律或已形成的共识，不要求用户立即执行；如果一条内容已经能写成明确行动，只放入 actions，不要在 insights 重复。insights 的 title 要直接写结论，不写“跨证据比较”“行为模式”或算法评分。

        actions 只核查下方给出的候选，不得新增。逐个结合完整上下文判断主体是否为用户、是否已经完成/取消、是否只是助手提议；不成立就删除，允许全部删除。保留时原样返回 candidateID，title 可改写为自然完整的动作，detail 仅补充必要信息，不重复 title，不新增日期。insights 必须给出至少两条实际支撑结论的不同记忆编号 evidenceIndices；同一段文字的重复截图不算独立证据。缺少采集记录不等于项目没有进展，不能据此推断停滞。

        progress 每项必须给出实际支撑它的记忆编号 evidenceIndices，不得把整份请求的来源一律挂给每个结论。

        总长度控制在 1,200 个汉字以内。

        规则识别到的待办线索（仍需以证据为准）：
        \(knownTodos)
        """
    }

    private func recordImportance(_ record: CaptureRecord) -> Double {
        let text = record.ocrText.lowercased()
        let cues = ["完成", "通过", "决定", "结论", "待办", "下一步", "阻塞", "失败", "merged", "passed"]
        var score = record.eventTemplate == .taskCommitment || record.eventTemplate == .documentMilestone ? 0.7 : 0.35
        if cues.contains(where: text.contains) { score += 0.25 }
        if record.windowTitle != nil { score += 0.05 }
        return min(score, 1)
    }
}

