import Foundation

public struct ChatReminderIntent: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var dueAt: Date
    public var recurrence: ReminderRecurrence
    public var hasExplicitTime: Bool
    public var sourceCaptureIDs: [UUID]

    public init(
        title: String,
        detail: String = "",
        dueAt: Date,
        recurrence: ReminderRecurrence = .none,
        hasExplicitTime: Bool,
        sourceCaptureIDs: [UUID] = []
    ) {
        self.title = title
        self.detail = detail
        self.dueAt = dueAt
        self.recurrence = recurrence
        self.hasExplicitTime = hasExplicitTime
        self.sourceCaptureIDs = sourceCaptureIDs
    }
}

/// Parses explicit reminder-creation requests in 问一问 (`/remind ...` and natural-language requests such as
/// "明天上午 9 点提醒我完成任务"), resolving deictic references against the active topic scope and cited records.
public enum ChatReminderParser {
    public static func isSlashRemindCommand(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "/remind" || trimmed.hasPrefix("/remind ") || trimmed.hasPrefix("/remind\t")
    }

    public static func parse(
        _ input: String,
        in state: RecallState,
        scope: MemoryQueryScope = .all,
        previousSourceIDs: [UUID] = [],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> ChatReminderIntent? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { return nil }

        let isSlash = isSlashRemindCommand(trimmed)
        let body: String
        if isSlash {
            body = String(trimmed.dropFirst("/remind".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            guard matchesNaturalReminderCreation(trimmed) else { return nil }
            body = trimmed
        }

        let preferredHour = state.reminderLearningProfile.preferredHour
        let schedule = parseSchedule(in: body, preferredHour: preferredHour, now: now, calendar: calendar)
        let topicContext = resolveTopicContext(in: state, scope: scope, previousSourceIDs: previousSourceIDs)
        let rawAction = extractActionTitle(from: body, isSlash: isSlash)
        let resolved = composeTitleAndDetail(
            rawAction: rawAction,
            topicTitle: topicContext.title,
            recentAssistantHint: latestTopicHint(in: state.messages)
        )

        return ChatReminderIntent(
            title: resolved.title,
            detail: resolved.detail,
            dueAt: schedule.dueAt,
            recurrence: schedule.recurrence,
            hasExplicitTime: schedule.hasExplicitTime,
            sourceCaptureIDs: topicContext.sourceIDs
        )
    }

    // MARK: - Intent Guardrails

    private static let inquiryRejections = [
        "有哪些提醒", "有什么提醒", "什么提醒", "几个提醒", "多少提醒", "查看提醒", "列出提醒",
        "查一下提醒", "查下提醒", "提醒列表", "提醒历史", "提醒弹框", "提醒弹窗", "提醒功能怎么",
        "提醒为什么", "有没有提醒", "谁提醒", "没提醒我", "没有提醒我", "忘了提醒我",
        "他提醒我", "她提醒我", "对方提醒我", "系统提醒我"
    ]

    private static let politeQuestionSuffixes = [
        "好吗", "可以吗", "行吗", "好么", "可以么", "行么", "好不好", "行不行", "可以不"
    ]

    private static let creationVerbPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:给我|帮我|替我|为我|请|麻烦|那你|你给我|你帮我|顺便)?(?:设置|设一个|设个|设条|创建|新建|添加|加个|加一个|定个|定一个|安排一个|安排个|建个|建一个)(?:一个|一条)?(?:定时|闹钟|待办)?提醒"#
    )

    private static func matchesNaturalReminderCreation(_ text: String) -> Bool {
        guard !text.hasPrefix("/") else { return false }
        let lower = text.lowercased()
        if inquiryRejections.contains(where: { lower.contains($0) }) { return false }

        let strippedPunct = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n。！!？?～~"))
        if text.hasSuffix("？") || text.hasSuffix("?") || strippedPunct.hasSuffix("吗") || strippedPunct.hasSuffix("么") || strippedPunct.hasSuffix("呢") {
            let isPoliteRequest = politeQuestionSuffixes.contains { strippedPunct.hasSuffix($0) }
            if !isPoliteRequest { return false }
        }

        let nsRange = NSRange(location: 0, length: (text as NSString).length)
        let hasCreationPhrase = creationVerbPattern?.firstMatch(in: text, range: nsRange) != nil
        let hasRemindMe = text.contains("提醒我")
        return hasCreationPhrase || hasRemindMe
    }

    // MARK: - Schedule & Explicit Time Resolution

    private struct ParsedSchedule {
        var dueAt: Date
        var recurrence: ReminderRecurrence
        var hasExplicitTime: Bool
    }

    private static func parseSchedule(
        in text: String,
        preferredHour: Int,
        now: Date,
        calendar: Calendar
    ) -> ParsedSchedule {
        let recurrence = parseRecurrence(in: text)

        if text.contains("半小时后") || text.contains("半个小时后") {
            return ParsedSchedule(
                dueAt: now.addingTimeInterval(30 * 60),
                recurrence: recurrence,
                hasExplicitTime: true
            )
        }
        if text.contains("一刻钟后") {
            return ParsedSchedule(
                dueAt: now.addingTimeInterval(15 * 60),
                recurrence: recurrence,
                hasExplicitTime: true
            )
        }
        if let rel = firstMatch(#"(?<!\d)(\d+|[一二两三四五六七八九十]{1,3})\s*(分钟|分|小时|个小时|天)后"#, in: text),
           let amount = Int(rel[1]) ?? chineseNumber(rel[1]),
           amount > 0 {
            let unit = rel[2]
            if unit == "分钟" || unit == "分" {
                return ParsedSchedule(
                    dueAt: calendar.date(byAdding: .minute, value: amount, to: now) ?? now.addingTimeInterval(Double(amount) * 60),
                    recurrence: recurrence,
                    hasExplicitTime: true
                )
            }
            if unit == "小时" || unit == "个小时" {
                return ParsedSchedule(
                    dueAt: calendar.date(byAdding: .hour, value: amount, to: now) ?? now.addingTimeInterval(Double(amount) * 3_600),
                    recurrence: recurrence,
                    hasExplicitTime: true
                )
            }
            if unit == "天" {
                let targetBase = calendar.date(byAdding: .day, value: amount, to: calendar.startOfDay(for: now)) ?? now
                let clock = parseExplicitClockTime(in: text)
                let fallbackHour = defaultHourForPeriod(in: text, preferredHour: preferredHour)
                let due = calendar.date(
                    bySettingHour: clock?.hour ?? fallbackHour,
                    minute: clock?.minute ?? 0,
                    second: 0,
                    of: targetBase
                ) ?? targetBase
                return ParsedSchedule(dueAt: due, recurrence: recurrence, hasExplicitTime: clock != nil && due > now)
            }
        }

        let explicitClock = parseExplicitClockTime(in: text)
        let fallbackHour = defaultHourForPeriod(in: text, preferredHour: preferredHour)
        let hour = explicitClock?.hour ?? fallbackHour
        let minute = explicitClock?.minute ?? 0

        let todayStart = calendar.startOfDay(for: now)
        if let calendarDay = parseExplicitCalendarDay(in: text, base: now, calendar: calendar) {
            let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendarDay) ?? calendarDay
            if candidate > now {
                return ParsedSchedule(dueAt: candidate, recurrence: recurrence, hasExplicitTime: explicitClock != nil)
            }
            let fallback = fallbackFutureDate(preferredHour: preferredHour, now: now, calendar: calendar)
            return ParsedSchedule(dueAt: fallback, recurrence: recurrence, hasExplicitTime: false)
        }

        let lower = text.lowercased()
        var explicitDayAnchor: Date?
        var namedTodayExplicitly = false

        if text.contains("大后天") {
            explicitDayAnchor = calendar.date(byAdding: .day, value: 3, to: todayStart)
        } else if text.contains("后天") {
            explicitDayAnchor = calendar.date(byAdding: .day, value: 2, to: todayStart)
        } else if text.contains("明天") || text.contains("明日") || text.contains("明早") || text.contains("明晚") || lower.contains("tomorrow") {
            explicitDayAnchor = calendar.date(byAdding: .day, value: 1, to: todayStart)
        } else if text.contains("今天") || text.contains("今日") || text.contains("今晚") || lower.contains("today") {
            explicitDayAnchor = todayStart
            namedTodayExplicitly = true
        } else if let weekdayDay = parseWeekday(in: text, base: now, calendar: calendar) {
            explicitDayAnchor = weekdayDay
        } else if text.contains("下周") || lower.contains("next week") {
            explicitDayAnchor = calendar.date(byAdding: .day, value: 7, to: todayStart)
        }

        if let dayAnchor = explicitDayAnchor {
            var candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayAnchor) ?? dayAnchor
            if candidate <= now {
                if !namedTodayExplicitly, let nextWeek = calendar.date(byAdding: .day, value: 7, to: candidate), text.contains("周") || text.contains("星期") || text.contains("礼拜") {
                    candidate = nextWeek
                } else {
                    let fallback = fallbackFutureDate(preferredHour: hour, now: now, calendar: calendar)
                    return ParsedSchedule(dueAt: fallback, recurrence: recurrence, hasExplicitTime: false)
                }
            }
            return ParsedSchedule(dueAt: candidate, recurrence: recurrence, hasExplicitTime: explicitClock != nil)
        }

        // No explicit date word (e.g. "每天晚上 8 点提醒我复盘" or "晚上 10 点提醒我提交代码")
        if let clock = explicitClock {
            var candidate = calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: todayStart) ?? now
            if candidate <= now {
                candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? now.addingTimeInterval(86_400)
            }
            return ParsedSchedule(dueAt: candidate, recurrence: recurrence, hasExplicitTime: true)
        }

        let fallback = fallbackFutureDate(preferredHour: fallbackHour, now: now, calendar: calendar)
        return ParsedSchedule(dueAt: fallback, recurrence: recurrence, hasExplicitTime: false)
    }

    private static func fallbackFutureDate(preferredHour: Int, now: Date, calendar: Calendar) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let candidate = calendar.date(bySettingHour: min(max(preferredHour, 0), 23), minute: 0, second: 0, of: tomorrow) ?? tomorrow
        return max(candidate, now.addingTimeInterval(300))
    }

    private static func parseRecurrence(in text: String) -> ReminderRecurrence {
        if text.contains("每天") || text.contains("每日") { return .daily }
        if text.contains("每周") || text.contains("每星期") || text.contains("每礼拜") { return .weekly }
        if text.contains("每月") || text.contains("每个月") { return .monthly }
        return .none
    }

    private static func defaultHourForPeriod(in text: String, preferredHour: Int) -> Int {
        if text.contains("明早") || text.contains("早上") || text.contains("上午") { return 9 }
        if text.contains("中午") { return 12 }
        if text.contains("下午") { return 15 }
        if text.contains("晚上") || text.contains("今晚") || text.contains("明晚") { return 20 }
        return min(max(preferredHour, 0), 23)
    }

    private static func parseExplicitClockTime(in text: String) -> (hour: Int, minute: Int)? {
        // Strip YYYY-MM-DD / MM-DD dates before matching numeric HH:mm so dates aren't misread as clock hours.
        let cleaned = text
            .replacingOccurrences(of: #"\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}[日号]?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\d{1,2}月\d{1,2}[日号]?"#, with: " ", options: .regularExpression)

        if let parts = firstMatch(#"(上午|早上|明早|凌晨|中午|下午|傍晚|晚上|今晚|明晚)?\s*(?<!\d)(\d{1,2})\s*(?:[:：点时])\s*(\d{1,2}|半|一刻|三刻)?\s*分?"#, in: cleaned),
           let rawHour = Int(parts[2]), (0...23).contains(rawHour) {
            let period = parts[1]
            let minuteToken = parts.count > 3 ? parts[3] : ""
            let minute = parseMinuteToken(minuteToken)
            let hour = adjustHour(rawHour, period: period, fullText: text)
            return (hour, minute)
        }

        if let parts = firstMatch(#"(上午|早上|明早|凌晨|中午|下午|傍晚|晚上|今晚|明晚)?\s*([零〇一二两三四五六七八九十]{1,3})\s*[点时]\s*(半|一刻|三刻|[零〇一二两三四五六七八九十]{1,3}分?)?"#, in: cleaned),
           let rawHour = chineseNumber(parts[2]), (0...23).contains(rawHour) {
            let period = parts[1]
            let minuteToken = parts.count > 3 ? parts[3] : ""
            let minute = parseMinuteToken(minuteToken)
            let hour = adjustHour(rawHour, period: period, fullText: text)
            return (hour, minute)
        }
        return nil
    }

    private static func adjustHour(_ rawHour: Int, period: String, fullText: String) -> Int {
        var hour = min(max(rawHour, 0), 23)
        let marker = period.isEmpty ? fullText : period
        if ["下午", "傍晚", "晚上", "今晚", "明晚"].contains(where: marker.contains), hour < 12 {
            hour += 12
        } else if marker.contains("中午"), hour < 11 {
            hour += 12
        } else if marker.contains("凌晨"), hour == 12 {
            hour = 0
        }
        return min(max(hour, 0), 23)
    }

    private static func parseMinuteToken(_ token: String) -> Int {
        let trimmed = token.replacingOccurrences(of: "分", with: "").trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 0 }
        switch trimmed {
        case "半": return 30
        case "一刻": return 15
        case "三刻": return 45
        default:
            if let numeric = Int(trimmed) { return min(max(numeric, 0), 59) }
            if let cn = chineseNumber(trimmed) { return min(max(cn, 0), 59) }
            return 0
        }
    }

    private static func parseExplicitCalendarDay(in text: String, base: Date, calendar: Calendar) -> Date? {
        if let parts = firstMatch(#"(?<!\d)(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})[日号]?"#, in: text),
           let y = Int(parts[1]), let m = Int(parts[2]), let d = Int(parts[3]),
           (1...12).contains(m), (1...31).contains(d) {
            return calendar.date(from: DateComponents(year: y, month: m, day: d))
        }
        if let parts = firstMatch(#"(?<!\d)(\d{1,2})月(\d{1,2})[日号]?"#, in: text),
           let m = Int(parts[1]), let d = Int(parts[2]),
           (1...12).contains(m), (1...31).contains(d) {
            let baseYear = calendar.component(.year, from: base)
            if let candidate = calendar.date(from: DateComponents(year: baseYear, month: m, day: d)) {
                if candidate < calendar.startOfDay(for: base) {
                    return calendar.date(from: DateComponents(year: baseYear + 1, month: m, day: d))
                }
                return candidate
            }
        }
        return nil
    }

    private static func parseWeekday(in text: String, base: Date, calendar: Calendar) -> Date? {
        guard let parts = firstMatch(#"(下周|下星期|下礼拜|本周|这周|周|星期|礼拜)([一二三四五六日天])"#, in: text) else { return nil }
        let prefix = parts[1]
        let targetWeekday: Int = switch parts[2] {
        case "一": 2
        case "二": 3
        case "三": 4
        case "四": 5
        case "五": 6
        case "六": 7
        default: 1
        }
        let today = calendar.startOfDay(for: base)
        if prefix.hasPrefix("下") {
            guard let weekInterval = calendar.dateInterval(of: .weekOfYear, for: today),
                  let nextWeekStart = calendar.date(byAdding: .day, value: 7, to: weekInterval.start) else { return nil }
            for offset in 0..<7 {
                if let d = calendar.date(byAdding: .day, value: offset, to: nextWeekStart),
                   calendar.component(.weekday, from: d) == targetWeekday {
                    return d
                }
            }
        }
        for offset in 0...7 {
            if let d = calendar.date(byAdding: .day, value: offset, to: today),
               calendar.component(.weekday, from: d) == targetWeekday {
                if offset == 0 && !prefix.hasPrefix("本") && !prefix.hasPrefix("这") { continue }
                return d
            }
        }
        return nil
    }

    // MARK: - Title & Topic Scope Resolution

    private static let genericTaskPhrases: Set<String> = [
        "", "完成任务", "这个任务", "这项任务", "任务", "这件事", "这件事情", "这个", "那件事",
        "跟进", "跟进一下", "跟进这件事", "处理", "处理一下", "处理这件事", "推进", "继续推进",
        "完成它", "做完它", "完成", "做完", "看一下", "看下", "继续"
    ]

    private static func extractActionTitle(from source: String, isSlash: Bool) -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)

        // If the sentence says "...提醒我<action>", prefer the clause right after "提醒我" unless empty.
        if !isSlash, let range = text.range(of: "提醒我", options: .backwards) {
            let after = cleanActionFragment(String(text[range.upperBound...]))
            if !after.isEmpty {
                return after
            }
            text = String(text[..<range.lowerBound])
        }

        // Strip time/recurrence/creation prefixes when user wrote "/remind 明天 09:00 交周报" or "帮我设置提醒：交周报".
        let patterns = [
            #"^(?:那你|请你|麻烦你|你给我|你帮我|给我|帮我|替我|为我|请|麻烦|顺便)+\s*"#,
            #"(?:给我|帮我|替我|为我|请|麻烦)?(?:设置|设一个|设个|设条|创建|新建|添加|加个|加一个|定个|定一个|安排一个|安排个|建个|建一个)(?:一个|一条)?(?:定时|闹钟|待办)?提醒\s*[:：，,]?\s*"#,
            #"(?:每天|每日|每周[一二三四五六日天]?|每星期[一二三四五六日天]?|每礼拜[一二三四五六日天]?|每月|每个月)\s*"#,
            #"(?:\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}[日号]?|\d{1,2}月\d{1,2}[日号]?)\s*"#,
            #"(?:大后天|后天|明天|明日|明早|明晚|今天|今日|今晚|tomorrow|today)\s*"#,
            #"(?:(?:下周|下星期|下礼拜|本周|这周|周|星期|礼拜)[一二三四五六日天]|下周|next\s+week)\s*"#,
            #"(?:半小时后|半个小时后|一刻钟后|(?:\d+|[一二两三四五六七八九十]{1,3})\s*(?:分钟|分|小时|个小时|天)后)\s*"#,
            #"(?:上午|早上|明早|凌晨|中午|下午|傍晚|晚上|今晚|明晚)?\s*(?:\d{1,2}|[零〇一二两三四五六七八九十]{1,3})\s*(?:[:：点时])\s*(?:\d{1,2}|半|一刻|三刻|[零〇一二两三四五六七八九十]{1,3})?\s*分?\s*"#,
            #"(?:上午|早上|中午|下午|晚上)\s*"#,
            #"(?:提醒我|叫我)\s*"#
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return cleanActionFragment(text)
    }

    private static func cleanActionFragment(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: #"(?:好吗|可以吗|行吗|好么|可以么|行么|好不好|行不行|谢谢|哈|吧|呀|哦|啦)[。！!？?～~\s]*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:去|要|记得|别忘了|务必|一下)\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n，,。！!？?：:；;、“”\"'"))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if cleaned.count > 80 {
            cleaned = String(cleaned.prefix(80))
        }
        return cleaned
    }

    private static func composeTitleAndDetail(
        rawAction: String,
        topicTitle: String?,
        recentAssistantHint: String?
    ) -> (title: String, detail: String) {
        let cleanTopic = topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedAction = rawAction.replacingOccurrences(of: " ", with: "")
        let isGeneric = genericTaskPhrases.contains(normalizedAction)

        if !cleanTopic.isEmpty {
            if rawAction.isEmpty {
                return (
                    title: RecallLocalization.both("跟进：\(cleanTopic)", "Follow up: \(cleanTopic)"),
                    detail: RecallLocalization.both("来自「问一问」主题对话", "Created from topic chat in Ask")
                )
            }
            if isGeneric {
                return (
                    title: "\(cleanTopic)：\(rawAction)",
                    detail: RecallLocalization.both("来自「问一问」主题对话", "Created from topic chat in Ask")
                )
            }
            if rawAction.localizedCaseInsensitiveContains(cleanTopic) {
                return (title: rawAction, detail: "")
            }
            return (
                title: rawAction,
                detail: RecallLocalization.both("关联主题：\(cleanTopic)", "Topic: \(cleanTopic)")
            )
        }

        if isGeneric, let hint = recentAssistantHint, !hint.isEmpty {
            let suffix = rawAction.isEmpty ? RecallLocalization.both("跟进事项", "Follow up") : rawAction
            return (title: "\(hint)：\(suffix)", detail: "")
        }

        if rawAction.isEmpty {
            return (title: RecallLocalization.both("待办提醒", "Reminder"), detail: "")
        }
        return (title: rawAction, detail: "")
    }

    private static func resolveTopicContext(
        in state: RecallState,
        scope: MemoryQueryScope,
        previousSourceIDs: [UUID]
    ) -> (title: String?, sourceIDs: [UUID]) {
        let usableIDs = Set(EvidenceAccess.records(state).map(\.id))
        var resolvedTitle: String?
        var scopedSources: [UUID] = []

        if let topicID = scope.topicID {
            if let registered = state.topicRegistry.resolvedTopic(id: topicID) {
                resolvedTitle = registered.title
            } else if let group = state.topicGroups.first(where: { $0.id == topicID }) {
                resolvedTitle = group.title
            } else if let claim = state.memoryKnowledge.claims.first(where: { $0.subjectID == topicID && !$0.title.isEmpty }) {
                resolvedTitle = claim.title
            } else if let entity = state.memoryKnowledge.entities.first(where: { $0.id == topicID }) {
                resolvedTitle = entity.name
            } else if let file = DailyKnowledgeEngine().matterFiles(in: state).first(where: { state.canonicalTopicID($0.id) == state.canonicalTopicID(topicID) || $0.id == topicID }) {
                resolvedTitle = file.title
                scopedSources.append(contentsOf: file.latest.evidenceIDs)
            } else if topicID.hasPrefix("topic:") {
                let raw = String(topicID.dropFirst("topic:".count))
                if UUID(uuidString: raw) == nil && !raw.isEmpty { resolvedTitle = raw }
            }
            if let explicitEvidence = scope.topicEvidenceIDs {
                scopedSources.append(contentsOf: explicitEvidence)
            }
        }

        let orderedSources = (previousSourceIDs + scopedSources)
            .filter(usableIDs.contains)
            .memoryUnique()
        return (resolvedTitle, Array(orderedSources.prefix(6)))
    }

    private static func latestTopicHint(in messages: [ConversationMessage]) -> String? {
        guard let lastUser = messages.reversed().first(where: { $0.role == .user })?.content else { return nil }
        if let quoted = firstMatch(#"[“"《]([^”"》]{2,28})[”"》]"#, in: lastUser) {
            return quoted[1]
        }
        return nil
    }

    private static func chineseNumber(_ source: String) -> Int? {
        guard !source.isEmpty else { return nil }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        if source == "十" { return 10 }
        if let ten = source.firstIndex(of: "十") {
            let left = source[..<ten].first.flatMap { digits[$0] } ?? 1
            let rightStart = source.index(after: ten)
            let right = rightStart < source.endIndex ? (digits[source[rightStart]] ?? 0) : 0
            return left * 10 + right
        }
        var total = 0
        var matchedAny = false
        for ch in source {
            guard let v = digits[ch] else { return nil }
            matchedAny = true
            total = total * 10 + v
        }
        return matchedAny ? total : nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { idx in
            let r = match.range(at: idx)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}
