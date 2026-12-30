import Foundation
import CryptoKit

public enum ReviewCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case unclassified, work, personal, learning
    public var id: String { rawValue }
    public var title: String {
        switch self { case .unclassified: "未分类"; case .work: "工作"; case .personal: "生活"; case .learning: "学习" }
    }
}

public enum ReviewTemplateKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case personal, work, project, learning
    public var id: String { rawValue }
    public var title: String {
        switch self { case .personal: "我的一周"; case .work: "工作周报"; case .project: "项目与交付"; case .learning: "学习回顾" }
    }
    public var subtitle: String {
        switch self {
        case .personal: "工作与生活，留下值得记住的变化"
        case .work: "整理成果、问题与已明确的安排"
        case .project: "围绕项目，回看交付和后续约定"
        case .learning: "区分学过的内容与实际练习成果"
        }
    }
    public var symbol: String {
        switch self { case .personal: "leaf"; case .work: "briefcase"; case .project: "square.stack.3d.up"; case .learning: "book" }
    }
    public var requiresWorkScope: Bool { self == .work || self == .project }
    public func includes(category: ReviewCategory, topicID: String, scope: ReviewScope) -> Bool {
        if scope.useSelectedTopics && !scope.topicIDs.contains(topicID) { return false }
        if requiresWorkScope {
            return category != .personal && category != .learning
                && (category == .work || (scope.useSelectedTopics && scope.topicIDs.contains(topicID)))
        }
        return self != .learning || category == .learning || (scope.useSelectedTopics && scope.topicIDs.contains(topicID))
    }
    /// All categories reach the model. Only an explicitly selected topic scope restricts input;
    /// historical or locally inferred labels never decide which daily items the model sees.
    public func includesForModelReview(category: ReviewCategory, topicID: String, scope: ReviewScope) -> Bool {
        !scope.useSelectedTopics || scope.topicIDs.contains(topicID)
    }
}

public enum ReviewSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case progress, open, plans, notes
    public var id: String { rawValue }
    public var symbol: String {
        switch self { case .progress: "checkmark.seal"; case .open: "flag"; case .plans: "arrow.up.right"; case .notes: "bookmark" }
    }
}

public enum ReviewLength: String, Codable, CaseIterable, Identifiable, Sendable {
    case brief, standard, detailed
    public var id: String { rawValue }
    public var title: String { switch self { case .brief: "简洁"; case .standard: "适中"; case .detailed: "详细" } }
    public var excerptLimit: Int { switch self { case .brief: 1; case .standard: 3; case .detailed: Int.max } }
}

public enum ReviewTone: String, Codable, CaseIterable, Identifiable, Sendable {
    case natural, formal
    public var id: String { rawValue }
    public var title: String { self == .natural ? "自然" : "正式" }
}

/// A report snapshots its template. Changing a saved format never rewrites history.
public struct ReviewTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: ReviewTemplateKind
    public var name: String
    public var sections: [ReviewSection]
    public var headings: [String: String]
    public var length: ReviewLength
    public var tone: ReviewTone
    public var version: Int
    /// 可选：在周期回顾末尾附上由认知层信号本地拼装的「认知变化与下周值得想的事」，默认关闭。
    public var includesCognition: Bool

    public init(kind: ReviewTemplateKind, id: String? = nil, includesCognition: Bool = false) {
        self.id = id ?? kind.rawValue; self.kind = kind; name = kind.title
        sections = ReviewSection.allCases; headings = [:]; length = .standard
        tone = kind.requiresWorkScope ? .formal : .natural; version = 1
        self.includesCognition = includesCognition
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, sections, headings, length, tone, version, includesCognition
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(ReviewTemplateKind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        sections = try c.decode([ReviewSection].self, forKey: .sections)
        headings = try c.decodeIfPresent([String: String].self, forKey: .headings) ?? [:]
        length = try c.decode(ReviewLength.self, forKey: .length)
        tone = try c.decode(ReviewTone.self, forKey: .tone)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        includesCognition = try c.decodeIfPresent(Bool.self, forKey: .includesCognition) ?? false
    }
    public static var builtIns: [ReviewTemplate] { ReviewTemplateKind.allCases.map { ReviewTemplate(kind: $0) } }
    public func heading(_ section: ReviewSection) -> String {
        if let custom = headings[section.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        switch (kind, section) {
        case (.work, .progress): return "本周成果与进展"
        case (.project, .progress): return "项目进展与交付"
        case (.learning, .progress): return "练习与实际产出"
        case (_, .progress): return "这一周发生的变化"
        case (.work, .open): return "待解决问题与协助"
        case (.learning, .open): return "还没有弄清的问题"
        case (_, .open): return "尚未解决的事情"
        case (.work, .plans): return "后续已明确的安排"
        case (.project, .plans): return "后续约定"
        case (.learning, .plans): return "接着学习的内容"
        case (_, .plans): return "还想接续的事情"
        case (.learning, .notes): return "学习与阅读记录"
        case (.project, .notes): return "项目记录与反馈"
        case (.work, .notes): return "补充记录"
        case (_, .notes): return "值得记住的经历"
        }
    }
    public var isValid: Bool {
        (1...40).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count)
            && sections.count == ReviewSection.allCases.count
            && Set(sections).count == ReviewSection.allCases.count
            && headings.values.allSatisfy { $0.count <= 40 }
    }
}

public enum ReviewPeriodKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case currentWeek, previousWeek, recentSeven, currentMonth, previousMonth, custom
    public var id: String { rawValue }
    public var title: String {
        switch self { case .currentWeek: "本周截至现在"; case .previousWeek: "上一个完整周"; case .recentSeven: "最近七天"; case .currentMonth: "本月截至现在"; case .previousMonth: "上一个完整月"; case .custom: "自选日期" }
    }
    /// Monthly and custom ranges are paused while weekly reviews are being stabilized. They stay
    /// available behind "More ranges"; saved schedules and reports using them keep working.
    public var isStable: Bool { self == .currentWeek || self == .previousWeek || self == .recentSeven }
    public static let stableCases: [ReviewPeriodKind] = allCases.filter(\.isStable)
}

public struct ReviewPeriod: Codable, Equatable, Sendable {
    public var start: Date
    /// Half-open boundary: a record at Monday 00:00 belongs only to the next week.
    public var end: Date
    public var timeZoneIdentifier: String
    /// Month-to-date can be shorter than one week. Nil preserves legacy and custom intervals.
    public var monthlyIntent: Bool? = nil
    public init(start: Date, end: Date, timeZoneIdentifier: String = TimeZone.current.identifier) {
        self.start = start; self.end = end; self.timeZoneIdentifier = timeZoneIdentifier
    }
    public var isValid: Bool {
        guard TimeZone(identifier: timeZoneIdentifier) != nil,
              let limit = calendar.date(byAdding: .day, value: 31, to: start) else { return false }
        return start < end && end <= limit
    }
    public func contains(_ date: Date) -> Bool { date >= start && date < end }
    public var calendar: Calendar {
        ReviewPeriodFormattingCache.shared.calendar(for: timeZoneIdentifier)
    }
    public var label: String {
        ReviewPeriodFormattingCache.shared.label(start: start, end: end, timeZoneIdentifier: timeZoneIdentifier)
    }
    /// The stored interval is half-open. A midnight end belongs to the preceding reading day.
    public var inclusiveEnd: Date {
        end > start && calendar.startOfDay(for: end) == end ? end.addingTimeInterval(-1) : end
    }
    public var readingLabel: String {
        let calendar = calendar
        let lastDay = inclusiveEnd
        var full = Date.FormatStyle().year().month(.abbreviated).day().locale(RecallLocalization.locale)
        full.timeZone = calendar.timeZone
        full.calendar = calendar
        var short = Date.FormatStyle().month(.abbreviated).day().locale(RecallLocalization.locale)
        short.timeZone = calendar.timeZone
        short.calendar = calendar
        if calendar.isDate(start, inSameDayAs: lastDay) { return start.formatted(full) }
        let lastLabel = calendar.isDate(start, equalTo: lastDay, toGranularity: .year)
            ? lastDay.formatted(short) : lastDay.formatted(full)
        return start.formatted(full) + " — " + lastLabel
    }
    /// Month and day only, for narrow lists. A boundary that lands on midnight belongs to the previous day.
    public var compactLabel: String {
        ReviewPeriodFormattingCache.shared.compactRangeLabel(start: start, end: end, timeZoneIdentifier: timeZoneIdentifier)
    }
    /// Collapses progressive snapshots within the same calendar week (or month) into one review group,
    /// while keeping rolling/custom ranges keyed by their exact boundaries.
    var versionBucketKey: String {
        let cal = calendar
        let startStamp = Int(start.timeIntervalSince1970)
        if monthlyIntent == true { return "month:\(startStamp)" }
        if let weekInterval = cal.dateInterval(of: .weekOfYear, for: start),
           weekInterval.start == start,
           let weekEnd = cal.date(byAdding: .day, value: 7, to: start),
           end > start, end <= weekEnd {
            return "week:\(startStamp)"
        }
        if let monthInterval = cal.dateInterval(of: .month, for: start),
           monthInterval.start == start,
           let weekAfterStart = cal.date(byAdding: .day, value: 7, to: start),
           end > weekAfterStart, end <= monthInterval.end {
            return "month:\(startStamp)"
        }
        return "\(startStamp)|\(Int(end.timeIntervalSince1970))"
    }
    public static func make(_ kind: ReviewPeriodKind, at now: Date = .now, calendar input: Calendar = .current) -> ReviewPeriod {
        var calendar = input; calendar.firstWeekday = 2; calendar.minimumDaysInFirstWeek = 4
        let day = calendar.startOfDay(for: now)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? day
        let start: Date
        let end: Date
        switch kind {
        case .previousWeek:
            start = calendar.date(byAdding: .day, value: -7, to: week) ?? week; end = week
        case .recentSeven:
            start = calendar.date(byAdding: .day, value: -6, to: day) ?? day; end = now
        case .currentMonth: start = calendar.dateInterval(of: .month, for: now)?.start ?? day; end = now
        case .previousMonth:
            let month = calendar.dateInterval(of: .month, for: now)?.start ?? day
            start = calendar.date(byAdding: .month, value: -1, to: month) ?? month; end = month
        case .currentWeek, .custom: start = week; end = now
        }
        var period = ReviewPeriod(start: start, end: end, timeZoneIdentifier: calendar.timeZone.identifier)
        if kind == .currentMonth || kind == .previousMonth { period.monthlyIntent = true }
        return period
    }
}

public struct ReviewScope: Codable, Equatable, Sendable {
    /// Empty means all eligible topics, never all personal content for a work template.
    public var topicIDs: Set<String>
    public var useSelectedTopics: Bool
    public init(topicIDs: Set<String> = [], useSelectedTopics: Bool = false) {
        self.topicIDs = topicIDs; self.useSelectedTopics = useSelectedTopics || !topicIDs.isEmpty
    }
}

public struct ReviewExcerpt: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var text: String
    public var status: WorkEpisodeStatus
    public var sourceIDs: [UUID]
    public var eventTimeKnown: Bool?
    public init(id: UUID, date: Date, text: String, status: WorkEpisodeStatus, sourceIDs: [UUID], eventTimeKnown: Bool? = nil) {
        self.id = id; self.date = date; self.text = text; self.status = status; self.sourceIDs = sourceIDs; self.eventTimeKnown = eventTimeKnown
    }
}

public struct ReviewNarrative: Codable, Equatable, Sendable {
    public var title: String
    public var summary: String
    public var evidenceIDs: [UUID]
    public init(title: String, summary: String, evidenceIDs: [UUID]) {
        self.title = title; self.summary = summary; self.evidenceIDs = evidenceIDs
    }
}

public struct ReviewItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var category: ReviewCategory
    public var section: ReviewSection
    public var previous: ReviewExcerpt?
    public var excerpts: [ReviewExcerpt]
    public var featuredIDs: [UUID]
    public var nextAction: String?
    public var nextActionSourceIDs: [UUID]
    public var narrative: ReviewNarrative? = nil
    public var memberTopicIDs: [String]? = nil
    public var consolidatedRequiredIDs: [UUID]? = nil
    public var locallyGrouped: Bool? = nil
    /// Stable local topic supported by the daily evidence. Absent on older or ambiguous items.
    public var reviewTopicID: UUID? = nil
    public var interpretation: PeriodInterpretation? = nil
    public init(id: String, title: String, category: ReviewCategory, section: ReviewSection, previous: ReviewExcerpt?,
                excerpts: [ReviewExcerpt], featuredIDs: [UUID], nextAction: String?, nextActionSourceIDs: [UUID],
                narrative: ReviewNarrative? = nil, memberTopicIDs: [String]? = nil,
                consolidatedRequiredIDs: [UUID]? = nil, locallyGrouped: Bool? = nil) {
        self.id = id; self.title = title; self.category = category; self.section = section; self.previous = previous
        self.excerpts = excerpts; self.featuredIDs = featuredIDs; self.nextAction = nextAction; self.nextActionSourceIDs = nextActionSourceIDs
        self.narrative = narrative; self.memberTopicIDs = memberTopicIDs; self.consolidatedRequiredIDs = consolidatedRequiredIDs; self.locallyGrouped = locallyGrouped
    }
    public var displayTitle: String { narrative?.title ?? title }
    public var sourceIDs: [UUID] { Array(Set(excerpts.flatMap(\.sourceIDs) + (previous?.sourceIDs ?? []) + nextActionSourceIDs)).sorted { $0.uuidString < $1.uuidString } }
    public var requiredExcerptIDs: [UUID] {
        if let consolidatedRequiredIDs { return consolidatedRequiredIDs }
        var ids = excerpts.last.map { [$0.id] } ?? []
        if let outcome = excerpts.last(where: { $0.status == .completed }), !ids.contains(outcome.id) { ids.append(outcome.id) }
        return ids
    }
    public func featured(for length: ReviewLength) -> [ReviewExcerpt] {
        if length == .detailed { return excerpts }
        var ids = requiredExcerptIDs
        let limit = max(length.excerptLimit, ids.count)
        for id in featuredIDs + excerpts.reversed().map(\.id) where ids.count < limit {
            if !ids.contains(id) { ids.append(id) }
        }
        return excerpts.filter { ids.contains($0.id) }
    }
    /// Importance is based on the evidence, never a hash or source application name.
    public var importance: Int {
        if section == .open { return 4 }
        if excerpts.contains(where: { $0.status == .completed }) { return 3 }
        if section == .progress { return 2 }
        return section == .plans ? 1 : 0
    }

}

public struct WeeklyReport: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var createdAt: Date
    public var updatedAt: Date
    public var period: ReviewPeriod
    public var template: ReviewTemplate
    public var scope: ReviewScope
    public var items: [ReviewItem]
    public var sourceVersions: [UUID: String]
    /// Local per-item choices travel with the report and disappear when its sources are invalidated.
    public internal(set) var weeklyRatings: [String: WeeklyRating]? = nil
    public var editedMarkdown: String?
    public var invalidatedAt: Date?
    public var modelAssisted: Bool = false
    public var modelCoverage: ModelReviewCoverage? = nil
    public var modelOverview: String? = nil
    /// Complete synthesis of daily reviews: length controls detail, never which workstreams survive.
    /// Nil is a legacy highlight report and remains readable until explicitly regenerated.
    public var dailySynthesisVersion: Int? = nil
    public var topicGrouping: [MemoryTopicGroup]? = nil
    /// Selected reading topics; all candidates/evidence remain in items. Nil denotes a legacy report.
    public var digestTopicIDs: [String]? = nil
    public var feedbackRevision: String? = nil
    public var refinementPending: Bool = false
    public var scheduleID: UUID?
    public var scheduledFor: Date?
    /// Never auto-replace an edited draft or repeatedly rebuild the same scheduled occurrence.
    var automaticRecoveryClosed: Bool? = nil
    public var refinementAttempts: Int? = nil
    public var refinementRetryAfter: Date? = nil
    public var refinementDeadline: Date? = nil

    public func canRefine(at now: Date) -> Bool {
        isReadable && editedMarkdown == nil && refinementPending && (refinementAttempts ?? 0) < 3
            && now < (refinementDeadline ?? createdAt.addingTimeInterval(86_400))
            && now >= (refinementRetryAfter ?? createdAt.addingTimeInterval(300))
    }
    public mutating func recordRefinementAttempt(at now: Date) {
        let count = (refinementAttempts ?? 0) + 1
        refinementAttempts = count
        refinementDeadline = refinementDeadline ?? createdAt.addingTimeInterval(86_400)
        refinementRetryAfter = now.addingTimeInterval(min(3_600, 300 * pow(2, Double(count - 1))))
    }
    public var sourceIDs: Set<UUID> { Set(sourceVersions.keys) }
    public var isReadable: Bool { invalidatedAt == nil }
    /// Readable but nothing reaches the body: everything went to related records, or nothing was found.
    public var hasNoBody: Bool { isReadable && editedMarkdown == nil && readingRows.isEmpty }
    /// Reports of the same calendar week/month (or exact custom range), template and scope are versions of one review.
    public static func versionKey(period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope) -> String {
        let topics = scope.topicIDs.sorted().joined(separator: ",")
        return "\(period.versionBucketKey)|\(period.timeZoneIdentifier)|\(template.id)|\(scope.useSelectedTopics)|\(topics)"
    }
    public var versionKey: String {
        Self.versionKey(period: period, template: template, scope: scope)
    }
    public var overview: String { isReadable ? (modelOverview ?? (modelCoverage == nil ? digestOverview : "")) : "" }

    public var displayName: String {
        let long = (period.calendar.dateComponents([.day], from: period.start, to: period.end).day ?? 0) > 7 || period.calendar.dateInterval(of: .month, for: period.start)?.start == period.start
        guard long else { return template.name }
        if template.name == "我的一周" { return period.monthlyIntent == true ? "我的月度回顾" : "我的回顾" }
        if template.name == "工作周报" { return "工作回顾" }
        return template.name
    }
    public func heading(_ section: ReviewSection) -> String {
        let heading = template.heading(section)
        guard template.headings[section.rawValue] == nil else { return heading }
        return ((period.calendar.dateComponents([.day], from: period.start, to: period.end).day ?? 0) > 7 || period.calendar.dateInterval(of: .month, for: period.start)?.start == period.start)
            ? heading.replacingOccurrences(of: "本周", with: "本期").replacingOccurrences(of: "这一周", with: "这段时间") : heading
    }
    public var markdown: String {
        guard isReadable else { return "原始记录已删除或更正，请重新生成这份回顾。" }
        if let editedMarkdown { return editedMarkdown }
        let digest = readingRows
        var lines = ["# \(displayName)", "", period.label]
        if !readingOverview.isEmpty {
            lines += ["", readingOverview]
        }
        lines.append("")
        let hasCustomNotesHeading = template.headings[ReviewSection.notes.rawValue]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let splitSourceNotes = !separatesSupplementaryRecords && !hasCustomNotesHeading
        var deferredReferenceRows: [ReviewDigestRow] = []
        for section in template.sections {
            let rows = digest.filter { $0.item.section == section }
            let separate = section == .notes && splitSourceNotes
            if separate { deferredReferenceRows += rows.filter(\.isSourceOnly) }
            for group in readingGroups(separate ? rows.filter { !$0.isSourceOnly } : rows, section: section) {
                lines += ["## " + group.title, ""]
                for row in group.rows {
                    let suffix = row.isSourceOnly ? RecallLocalization.both("（资料记录）", " (Source record)") : ""
                    lines += ["### " + row.title + suffix, ""]
                    if !row.summary.isEmpty { lines += [row.summary, ""] }
                    if let reason = row.decisionReason { lines += [reason, ""] }
                    if let action = row.action { lines += ["已明确的后续安排：" + action, ""] }
                }
            }
        }
        // One checklist for every conclusion that still needs a hands-on check, titles only.
        var pending: [String] = []
        for row in digest where row.item.interpretation?.needsAcceptance == true && !row.isSourceOnly {
            if !pending.contains(row.title) { pending.append(row.title) }
        }
        if !pending.isEmpty {
            lines += ["## " + RecallLocalization.both("待验收清单", "Pending acceptance"), ""]
            lines += pending.map { "- [ ] " + $0 }
            lines.append("")
        }
        if !deferredReferenceRows.isEmpty {
            lines += ["## " + RecallLocalization.both("留存的资料与参考", "Saved References & Notes"), ""]
            for row in deferredReferenceRows {
                if row.summary.isEmpty {
                    lines.append("- **" + row.title + "**")
                } else {
                    lines.append("- **" + row.title + "**：" + row.summary)
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// 在启用了周期回顾认知栏目（模板勾选或认知层设置开启）时，纯本地附加上期认知变化与下周值得想的问题。
    public func markdown(in state: RecallState, now: Date = .now) -> String {
        let base = markdown
        guard isReadable,
              editedMarkdown == nil,
              state.cognition.settings.isRunningAllowed,
              template.includesCognition || state.cognition.settings.includeInPeriodReview else {
            return base
        }
        let entries = CognitionDetectors.periodReviewEntries(for: period, scope: scope, in: state, now: now)
        let insights = template.kind == .personal ? PersonalReviewLens(in: state, report: self, now: now).insights : []
        guard !entries.isEmpty || !insights.isEmpty else { return base }
        var extra = entries.isEmpty ? [] : ["", "## " + period.cognitionHeading, ""]
        for entry in entries {
            extra += [
                "### " + entry.headline + "（" + entry.kindTitle + "）",
                "",
                entry.body,
                "",
                RecallLocalization.both("思考问题：", "Question: ") + entry.question,
                ""
            ]
        }
        if !insights.isEmpty {
            extra += ["", "## " + RecallLocalization.both("Recall 的观察 · 待核对", "Recall observations · For review"), ""]
            for insight in insights {
                let dates = Set(insight.evidence.map { period.calendar.startOfDay(for: $0.eventAt ?? $0.recordedAt) }).sorted()
                let labels = ReviewPeriodFormattingCache.shared.shortMonthDayStrings(for: dates, timeZone: period.calendar.timeZone)
                extra += ["### " + insight.title, "", insight.body, "", RecallLocalization.both("依据日期 · ", "Evidence dates · ") + labels.joined(separator: "、"), ""]
            }
        }
        return base + "\n" + extra.joined(separator: "\n")
    }
    /// Remove dependent text, including user edits, instead of merely concealing it in the UI.
    public mutating func invalidate(at date: Date = .now) {
        if editedMarkdown != nil { automaticRecoveryClosed = true }
        weeklyRatings = nil
        items = []; digestTopicIDs = nil; editedMarkdown = nil; modelOverview = nil; modelCoverage = nil; sourceVersions = [:]; invalidatedAt = date; refinementPending = false
    }
}

public struct ReviewSchedule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var isEnabled: Bool = true
    public var weekday: Int = 1
    public var monthDay: Int? = nil
    public var hour: Int = 21
    public var minute: Int = 0
    public var timeZoneIdentifier: String = TimeZone.current.identifier
    public var periodKind: ReviewPeriodKind = .currentWeek
    public var template: ReviewTemplate
    public var scope: ReviewScope
    public var useModel: Bool = true
    public var notifyWhenReady: Bool = false
    public var nextRunAt: Date?
    public var retryAfter: Date?
    public var failureCount: Int = 0
    public var lastReportID: UUID?
    public init(template: ReviewTemplate, scope: ReviewScope = ReviewScope()) {
        self.template = template; self.scope = scope; name = template.name
    }
    public var isValid: Bool {
        template.isValid && (monthDay == nil || (1...28).contains(monthDay!)) && (1...7).contains(weekday) && (0...23).contains(hour) && (0...59).contains(minute)
            && TimeZone(identifier: timeZoneIdentifier) != nil && periodKind != .custom && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        c.firstWeekday = 2; c.minimumDaysInFirstWeek = 4; return c
    }
    private var triggerComponents: DateComponents {
        if let monthDay { return DateComponents(day: monthDay, hour: hour, minute: minute) }
        return DateComponents(hour: hour, minute: minute, weekday: weekday)
    }
    public func nextTrigger(after date: Date) -> Date? {
        guard isValid else { return nil }
        return calendar.nextDate(after: date, matching: triggerComponents, matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }
    public func isDue(at now: Date) -> Bool {
        isEnabled && isValid && nextRunAt.map { $0 <= now } == true
            && (retryAfter == nil || retryAfter! <= now || (effectiveTrigger(at: now) ?? .distantPast) > (nextRunAt ?? .distantFuture))
    }
    public func period(at trigger: Date) -> ReviewPeriod {
        let selected = ReviewPeriod.make(periodKind, at: trigger, calendar: calendar)
        // Monday 00:00 has no current-week evidence yet: close the week that just ended.
        if selected.start == selected.end && periodKind == .currentMonth {
            return ReviewPeriod.make(.previousMonth, at: trigger, calendar: calendar)
        }
        return selected.start == selected.end && periodKind == .currentWeek
            ? ReviewPeriod.make(.previousWeek, at: trigger, calendar: calendar) : selected
    }
    /// An invalidated scheduled report can be rebuilt before the next occurrence. Never move
    /// the schedule backwards, revive deleted reports, or update a superseded version.
    package func recoveryTarget(in state: RecallState, at now: Date) -> WeeklyReport? {
        guard isEnabled, useModel, isValid, state.allowsModelTextProcessing,
              let nextRunAt, now < nextRunAt, (retryAfter ?? .distantPast) <= now,
              let lastReportID, let last = state.weeklyReports.first(where: { $0.id == lastReportID }),
              !last.isReadable, last.automaticRecoveryClosed != true, last.editedMarkdown == nil,
              last.dailySynthesisVersion != nil, last.scheduleID == id,
              last.template == template, last.scope == scope,
              let trigger = last.scheduledFor, trigger <= now, nextTrigger(after: trigger) == nextRunAt,
              last.period == period(at: trigger) else { return nil }
        let key = last.versionKey
        guard !state.weeklyReports.contains(where: {
            $0.id != last.id && $0.createdAt >= last.createdAt && $0.versionKey == key
        }) else { return nil }
        return last
    }

    public func effectiveTrigger(at now: Date) -> Date? {
        guard let due = nextRunAt, due <= now else { return nil }
        let latest = calendar.nextDate(after: now.addingTimeInterval(0.001),
            matching: triggerComponents,
            matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .backward) ?? due
        return max(due, latest)
    }
}

/// New periods always take precedence. Refinement belongs to a saved report, never the schedule cursor.
public enum WeeklyReviewWork: Sendable {
    case generate(ReviewSchedule, Date)
    case recover(WeeklyReport, ReviewSchedule)
    case refine(WeeklyReport, ReviewSchedule)
    public static func next(in state: RecallState, at now: Date, modelAvailable: Bool) -> WeeklyReviewWork? {
        if let plan = state.reviewSchedules.filter({ $0.isDue(at: now) })
            .sorted(by: { ($0.nextRunAt ?? .distantFuture) < ($1.nextRunAt ?? .distantFuture) }).first,
           let trigger = plan.effectiveTrigger(at: now) { return .generate(plan, trigger) }
        guard modelAvailable, state.allowsModelTextProcessing else { return nil }
        for plan in state.reviewSchedules {
            guard let last = plan.recoveryTarget(in: state, at: now) else { continue }
            // A recovery only consumes saved daily reviews. Do not silently re-create removed days.
            let gaps = PeriodReviewFromDaily.gaps(in: state, period: last.period, now: now)
            if gaps.reviewedDayCount > 0 && !gaps.hasActionableGaps { return .recover(last, plan) }
        }
        for report in state.weeklyReports where report.canRefine(at: now) {
            if let plan = state.reviewSchedules.first(where: {
                $0.id == report.scheduleID && $0.lastReportID == report.id && $0.isEnabled && $0.useModel
                    && $0.template == report.template && $0.scope == report.scope
            }) { return .refine(report, plan) }
        }
        return nil
    }
}

public enum WeeklyReviewError: Error, LocalizedError, Equatable {
    case noEvidence, invalidPeriod, invalidTemplate, changedSources, cancelled, noWorkScope, noDailyReviews
    /// Generation succeeded but nothing belongs in this template's body. Nothing is saved.
    case noReadableContent(template: String, relatedCount: Int)
    public var errorDescription: String? {
        switch self {
        case .noEvidence: "这段时间没有符合范围的记录，可以换一个时间范围或补充记录。"
        case .invalidPeriod: "请选择不超过 31 天、且已发生的有效日期范围。"
        case .invalidTemplate: "请填写模板名称，并保留四类内容的栏目设置。"
        case .changedSources: "生成期间来源或设置发生了变化，请重新生成。"
        case .cancelled: "已取消本次生成。"
        case .noWorkScope: "所选日期内暂未识别出明确的工作内容，可以改用“我的一周”回顾全部内容。"
        case .noDailyReviews: "这段时间还没有可用的每日回顾。周期回顾基于每日回顾生成，请先在“每日回顾”里生成或重新生成这些天，再回来。"
        case .noReadableContent(let template, let related):
            related > 0
                ? "这段时间没有可写入“\(template)”的内容；有 \(related) 条相关记录不属于这个模板，未保存新回顾。可以改用“我的一周”，或补生成缺失的天。"
                : "这段时间没有可写入“\(template)”的内容，未保存新回顾。可以换个时间范围或模板。"
        }
    }
}

/// A week is built from primary evidence, never by concatenating seven generated summaries.
/// Optional composition is checked against the same ledger before replacing extractive text.
/// Ownership, dates, outcomes and explicit next actions remain source-bound.
public struct WeeklyReviewEngine: Sendable {
    public init() {}

    public func topics(in state: RecallState, matterFiles: [MatterFile]? = nil) -> [MatterFile] {
        var input = state
        input.captures.removeAll { state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }
        let safe = input.correctedForAnalysis()
        let allowed = Set(safe.captures.map(\.id))
        var files = (matterFiles ?? MatterMemoryEngine().files(in: input)).filter { Set($0.evidenceIDs).isSubset(of: allowed) }
        let originals = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0.createdAt) })
        // Reading/learning/life records do not need a work-progress verb. Still require
        // an explicit first-person action; a saved article or unknown chat role is not one.
        for record in safe.captures.sorted(by: { $0.createdAt < $1.createdAt }) where record.eventTemplate != .dailyReview {
            guard record.manualMatter == nil else { continue }
            for segment in RecordedText.segments(in: record) where segment.speaker == .user {
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (8...420).contains(text.count), !text.contains("…"), !text.contains("..."),
                      !text.contains("http"), !text.contains("["),
                      let pair = personalSubject(text) else { continue }
                let key = "life:" + MatterEvidence.key(pair.0)
                var event = MatterEvent(id: MatterEvidence.eventID(source: record.id, topic: key, ordinal: segment.ordinal), title: pair.0, detail: text,
                    recordedAt: originals[record.id] ?? record.createdAt,
                    eventAt: state.matterCorrections.last(where: { $0.kind == .eventDate && $0.evidenceIDs.contains(record.id) })?.eventAt,
                    status: .explored, evidenceIDs: [record.id])
                event.sequence = segment.ordinal
                if let i = files.firstIndex(where: { $0.id == key }) {
                    if let j = files[i].events.firstIndex(where: {
                        MatterEvidence.key($0.detail) == MatterEvidence.key(text)
                            && $0.eventAt == event.eventAt
                    }) {
                        files[i].events[j].evidenceIDs = Array(Set(files[i].events[j].evidenceIDs + [record.id])).sorted { $0.uuidString < $1.uuidString }
                    } else { files[i].events.append(event) }
                } else { files.append(MatterFile(id: key, title: pair.0, events: [event])) }
            }
        }
        files += MatterMemoryEngine().sourceReferences(in: input)
        for i in files.indices {
            files[i].events.sort { $0.date == $1.date ? $0.sequence < $1.sequence : $0.date < $1.date }
            // Scope/category settings must not retain a deleted person's name or original
            // topic sentence inside an identifier. Only opaque stable IDs leave the ledger.
            files[i].id = Self.topicID(for: files[i])
        }
        return files.sorted { $0.latest.date > $1.latest.date }
    }

    public static func topicID(for file: MatterFile) -> String {
        let prefix = file.id.hasPrefix("reference:") ? "reference:" : (file.id.hasPrefix("life:") ? "life:" : "topic:")
        return prefix + SHA256.hash(data: Data(file.id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func category(for file: MatterFile, in state: RecallState) -> ReviewCategory {
        ReviewCategoryIndex(state: state).category(for: file)
    }

    public func items(in state: RecallState, period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope) throws -> [ReviewItem] {
        guard period.isValid else { throw WeeklyReviewError.invalidPeriod }
        guard template.isValid else { throw WeeklyReviewError.invalidTemplate }
        let files = topics(in: state)
        let categories = ReviewCategoryIndex(state: state)
        if template.kind.requiresWorkScope && scope.topicIDs.isEmpty && !files.contains(where: { categories.category(for: $0) == .work }) {
            throw WeeklyReviewError.noWorkScope
        }
        var result: [ReviewItem] = []
        for file in files {
            let category = categories.category(for: file)
            guard template.kind.includes(category: category, topicID: file.id, scope: scope) else { continue }
            let changes = file.events.filter { period.contains($0.date) }
            guard let last = changes.last else { continue }
            let previous = file.events.last { $0.date < period.start }
            let actual = changes.filter { $0.status != .pending || $0.nextAction != nil }
            let separatedAction = last.status == .pending && last.nextAction == nil && !actual.isEmpty
            let visible = separatedAction ? actual : changes
            let current = visible.last ?? last
            let section: ReviewSection
            if current.status == .blocked { section = .open }
            else if current.status == .pending && current.nextAction == nil { section = .plans }
            else if current.status == .explored { section = .notes }
            else { section = .progress }
            let excerpts = visible.map { excerpt($0) }
            // Always retain the latest state. Preserve meaningful earlier outcomes rather
            // than blindly taking only the last three screenshots.
            var featured = [current.id]
            if let outcome = visible.last(where: { $0.status == .completed }), outcome.id != current.id { featured.append(outcome.id) }
            if let first = visible.first, !featured.contains(first.id) { featured.append(first.id) }
            let action = separatedAction ? last.detail : last.nextAction
            result.append(ReviewItem(id: file.id, title: clean(file.title), category: category, section: section,
                previous: previous.map(excerpt), excerpts: excerpts, featuredIDs: featured,
                nextAction: action.map(clean), nextActionSourceIDs: action == nil ? [] : last.evidenceIDs))
        }
        return result.sorted { lhs, rhs in
            let left = lhs.excerpts.last?.date ?? .distantPast, right = rhs.excerpts.last?.date ?? .distantPast
            return left == right ? lhs.id < rhs.id : left > right
        }
    }

    public func generate(in state: RecallState, period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope = ReviewScope(),
                         responder: (any LLMResponding)? = nil, now: Date = .now, onPhase: (@Sendable (String) async -> Void)? = nil) async throws -> WeeklyReport {
        guard period.end <= now.addingTimeInterval(1) else { throw WeeklyReviewError.invalidPeriod }
        await onPhase?("整理主题变化")
        var items = ReviewConsolidation.local(try items(in: state, period: period, template: template, scope: scope))
        guard !items.isEmpty else { throw WeeklyReviewError.noEvidence }
        try Task.checkCancellation()
        var assisted = false, pending = false
        var selectedIDs = ReviewDigest.candidates(items, period: period, limit: items.count)
            .filter { ReviewDigest.row($0, length: template.length) != nil }
            .prefix(template.length.itemLimit).map(\.id)
        if let responder, state.allowsModelTextProcessing {
            await onPhase?("撰写并核对回顾")
            let composed = try await WeeklyReviewComposition().compose(items: items, state: state, period: period,
                template: template, responder: responder)
            items = composed.items; assisted = composed.assisted; pending = composed.pending
            selectedIDs = composed.selectedIDs
        }
        await onPhase?("核验来源")
        var ids = Set(items.flatMap(\.sourceIDs))
        if state.allowsModelTextProcessing && responder != nil {
            let questionScope = template.kind.requiresWorkScope ? "工作周报" : (template.kind == .learning ? "学习回顾" : "个人回顾")
            let resolved = PersonalMemoryContext.resolve(in: state, question: questionScope, topicIDs: Set(items.map(\.id)))
            ids.formUnion(resolved.sourceIDs)
        }
        let versions = Dictionary(uniqueKeysWithValues: ids.compactMap { id in Self.sourceVersion(id: id, state: state).map { (id, $0) } })
        var report = WeeklyReport(createdAt: now, updatedAt: now, period: period, template: template, scope: scope,
            items: items, sourceVersions: versions, modelAssisted: assisted, refinementPending: pending)
        report.feedbackRevision = SummaryFeedbackLearning.revision(in: state)
        report.topicGrouping = state.topicGroups
        report.digestTopicIDs = selectedIDs
        return report
    }

    public func refine(_ original: WeeklyReport, in state: RecallState, responder: any LLMResponding,
                       now: Date = .now) async throws -> WeeklyReport {
        guard original.isReadable, original.editedMarkdown == nil, state.allowsModelTextProcessing,
              Self.sourcesUnchanged(original, in: state) else { throw WeeklyReviewError.changedSources }
        let result = try await WeeklyReviewComposition().compose(items: original.items, state: state,
            period: original.period, template: original.template, responder: responder, selectedIDs: original.modelAssisted ? original.digestTopicIDs : nil)
        var report = original
        report.items = result.items; report.updatedAt = now
        report.digestTopicIDs = result.selectedIDs
        report.modelAssisted = report.digestRows.contains { !$0.isExtractive }
        report.refinementPending = result.pending
        return report
    }

    public static func sourceVersion(id: UUID, state: RecallState) -> String? {
        guard let source = state.captures.first(where: { $0.id == id }) else { return nil }
        return sourceVersion(source, state: state)
    }

    static func sourceVersion(_ source: CaptureRecord, state: RecallState, matchingCorrections: [MatterCorrection]? = nil) -> String {
        let adjusted = SummaryFeedbackLearning.adjusted(source, in: state)
        // Status-only completion marks (topic/item marked done later) are current lifecycle overlays,
        // not retroactive edits to historical evidence; exclude them so completing a topic never wipes past weekly reports.
        let evidenceCorrections: [MatterCorrection]
        if let matchingCorrections {
            evidenceCorrections = matchingCorrections.filter { $0.kind != .completed }
        } else {
            evidenceCorrections = state.matterCorrections.filter { $0.kind != .completed && $0.evidenceIDs.contains(source.id) }
        }
        return "memory2:" + MemoryKnowledgeEngine.version(of: adjusted, matchingCorrections: evidenceCorrections)
    }

    /// Legacy compatibility matcher for already-saved reports whose `sourceVersions` included a pre-existing `.completed` mark.
    private static func legacyCompletedInclusiveSourceVersion(_ source: CaptureRecord, state: RecallState, matchingCorrections: [MatterCorrection]? = nil) -> String {
        let adjusted = SummaryFeedbackLearning.adjusted(source, in: state)
        if let matchingCorrections {
            return "memory2:" + MemoryKnowledgeEngine.version(of: adjusted, matchingCorrections: matchingCorrections)
        }
        return "memory2:" + MemoryKnowledgeEngine.version(of: adjusted, corrections: state.matterCorrections)
    }

    private static func matchesSourceVersion(_ storedVersion: String, source: CaptureRecord, state: RecallState, matchingCorrections: [MatterCorrection]? = nil) -> Bool {
        if sourceVersion(source, state: state, matchingCorrections: matchingCorrections) == storedVersion {
            return true
        }
        let hasCompletion = matchingCorrections?.contains(where: { $0.kind == .completed })
            ?? state.matterCorrections.contains(where: { $0.kind == .completed && $0.evidenceIDs.contains(source.id) })
        guard hasCompletion else { return false }
        return legacyCompletedInclusiveSourceVersion(source, state: state, matchingCorrections: matchingCorrections) == storedVersion
    }

    private static func legacySourceVersion(id: UUID, state: RecallState, capturesByID: [UUID: CaptureRecord]? = nil) -> String? {
        guard let source = capturesByID?[id] ?? state.captures.first(where: { $0.id == id }) else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(source)) ?? Data()
        let corrections = (try? encoder.encode(state.matterCorrections.filter { $0.evidenceIDs.contains(id) })) ?? Data()
        return RecallHex.encode(SHA256.hash(data: data + corrections))
    }

    public static func sourcesUnchanged(_ report: WeeklyReport, in state: RecallState, knowledge: MemoryKnowledge? = nil) -> Bool {
        sourcesUnchanged(report, in: state, knowledge: knowledge, capturesByID: nil, correctionsByCapture: nil, usabilityIndex: nil)
    }

    static func sourcesUnchanged(
        _ report: WeeklyReport,
        in state: RecallState,
        knowledge: MemoryKnowledge?,
        capturesByID: [UUID: CaptureRecord]?,
        correctionsByCapture: [UUID: [MatterCorrection]]?,
        usabilityIndex: MemoryKnowledgeEngine.SourceUsabilityIndex? = nil
    ) -> Bool {
        if report.dailySynthesisVersion != nil, report.sourceVersions.values.allSatisfy({ $0.hasPrefix("memory2:") }) {
            let ids = report.sourceIDs
            let lookup = capturesByID ?? Dictionary(uniqueKeysWithValues: state.captures.filter { ids.contains($0.id) }.map { ($0.id, $0) })
            guard report.sourceVersions.allSatisfy({ id, version in
                guard let source = lookup[id] else { return false }
                return matchesSourceVersion(version, source: source, state: state, matchingCorrections: correctionsByCapture?[id])
            }) else { return false }
            return MemoryKnowledgeEngine().dailyReviewSourcesUsable(ids, in: state, knowledge: knowledge, capturesByID: capturesByID, usabilityIndex: usabilityIndex)
        }
        let groupingMatches: Bool = {
            guard let saved = report.topicGrouping else { return true }
            return relevantTopicGroups(saved, for: report) == relevantTopicGroups(state.topicGroups, for: report)
        }()
        let lookup = capturesByID ?? Dictionary(state.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return groupingMatches && report.sourceVersions.allSatisfy { id, version in
            if version.hasPrefix("memory2:") {
                guard let source = lookup[id] else { return false }
                return matchesSourceVersion(version, source: source, state: state, matchingCorrections: correctionsByCapture?[id])
            }
            return legacySourceVersion(id: id, state: state, capturesByID: lookup) == version
        } && (knowledge.map { MemoryKnowledgeEngine().sourcesUsable(report.sourceIDs, in: state, knowledge: $0, capturesByID: lookup, usabilityIndex: usabilityIndex) }
            ?? MemoryKnowledgeEngine().sourcesUsable(report.sourceIDs, in: state))
    }

    private static func relevantTopicGroups(_ groups: [MemoryTopicGroup], for report: WeeklyReport) -> [MemoryTopicGroup] {
        let reportSources = report.sourceIDs
        let reportItemIDs = Set(report.items.map(\.id))
        return groups.filter { group in
            if reportItemIDs.contains(group.id) || !reportItemIDs.isDisjoint(with: group.memberIDs) {
                return true
            }
            if let sourceIDs = group.sourceIDs {
                return !reportSources.isDisjoint(with: sourceIDs)
            }
            return true
        }
    }

    private func excerpt(_ event: MatterEvent) -> ReviewExcerpt {
        ReviewExcerpt(id: event.id, date: event.date,
            text: (event.isReference ? "保存的内容（归属与实际状态未确认）：\n" : "") + clean(event.detail), status: event.resultStatus ?? event.status,
            sourceIDs: event.evidenceIDs, eventTimeKnown: event.eventAt != nil)
    }
    private func clean(_ text: String) -> String {
        DailySummaryContentFormatter.cleanDisplayText(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let personalSubjectRegexes: [(NSRegularExpression, String, ReviewCategory)] = [
        (try! NSRegularExpression(pattern: #"^(?:我|今天我|本周我|今天|昨天)(?:读完|阅读了|学习了|练习了)(.{3,65}?)(?=[，。；！]|$)"#), "学习", .learning),
        (try! NSRegularExpression(pattern: #"^(?:我|今天我|本周我|今天|昨天)(?:陪|参加了|去了|跑完了|记录了)(.{3,65}?)(?=[，。；！]|$)"#), "经历", .personal)
    ]
    private func personalSubject(_ text: String) -> (String, ReviewCategory)? {
        let nsRange = NSRange(text.startIndex..., in: text)
        for (regex, prefix, category) in Self.personalSubjectRegexes {
            guard let match = regex.firstMatch(in: text, range: nsRange),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            return (prefix + " · " + text[range], category)
        }
        return nil
    }
}

/// Reports of the same period, template and scope shown as one review with versions.
/// Storage keeps each version as its own report, so deletion, restore and schedules stay per version.
public struct ReviewVersionGroup: Identifiable, Sendable {
    /// Newest first.
    public let versions: [WeeklyReport]
    public var id: String { versions[0].versionKey }
    public var latest: WeeklyReport { versions[0] }
    /// 1-based, oldest is 1.
    public func number(of id: UUID) -> Int? {
        versions.firstIndex { $0.id == id }.map { versions.count - $0 }
    }
    /// Groups in the order of each group's newest report.
    public static func groups(_ reports: [WeeklyReport]) -> [ReviewVersionGroup] {
        var order: [String] = [], members: [String: [WeeklyReport]] = [:]
        for report in reports.sorted(by: { $0.createdAt > $1.createdAt }) {
            let key = report.versionKey
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(report)
        }
        return order.map { ReviewVersionGroup(versions: members[$0]!) }
    }
}

final class ReviewPeriodFormattingCache: @unchecked Sendable {
    static let shared = ReviewPeriodFormattingCache()
    private let lock = NSLock()
    private var calendars: [String: Calendar] = [:]
    private var labelFormatters: [String: DateFormatter] = [:]
    private var shortDayFormatters: [String: DateFormatter] = [:]
    private var compactDayFormatters: [String: DateFormatter] = [:]
    private var compactYearFormatters: [String: DateFormatter] = [:]

    private func makeCalendar(for timeZoneIdentifier: String) -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = 2
        value.minimumDaysInFirstWeek = 4
        value.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        return value
    }

    func calendar(for timeZoneIdentifier: String) -> Calendar {
        let key = TimeZone(identifier: timeZoneIdentifier)?.identifier ?? TimeZone.current.identifier
        lock.lock()
        defer { lock.unlock() }
        if let existing = calendars[key] { return existing }
        let created = makeCalendar(for: key)
        calendars[key] = created
        return created
    }

    func label(start: Date, end: Date, timeZoneIdentifier: String) -> String {
        let key = TimeZone(identifier: timeZoneIdentifier)?.identifier ?? TimeZone.current.identifier
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let existing = labelFormatters[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "zh_CN")
            created.timeZone = TimeZone(identifier: key) ?? .current
            created.dateFormat = "yyyy.MM.dd HH:mm"
            labelFormatters[key] = created
            formatter = created
        }
        return formatter.string(from: start) + " — " + formatter.string(from: end)
    }

    func compactRangeLabel(start: Date, end: Date, timeZoneIdentifier: String) -> String {
        let key = TimeZone(identifier: timeZoneIdentifier)?.identifier ?? TimeZone.current.identifier
        lock.lock()
        defer { lock.unlock() }
        let zone = TimeZone(identifier: key) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let inclusiveEnd: Date
        if end > start, calendar.startOfDay(for: end) == end, let previous = calendar.date(byAdding: .second, value: -1, to: end) {
            inclusiveEnd = previous
        } else {
            inclusiveEnd = end
        }
        let dayFormatter = compactFormatter(key: key, zone: zone, year: false)
        let startYear = calendar.component(.year, from: start)
        let endYear = calendar.component(.year, from: inclusiveEnd)
        let startText = startYear == endYear
            ? dayFormatter.string(from: start)
            : compactFormatter(key: key, zone: zone, year: true).string(from: start)
        if calendar.isDate(start, inSameDayAs: inclusiveEnd) { return startText }
        return startText + " – " + dayFormatter.string(from: inclusiveEnd)
    }

    private func compactFormatter(key: String, zone: TimeZone, year: Bool) -> DateFormatter {
        let store = year ? compactYearFormatters : compactDayFormatters
        if let existing = store[key] { return existing }
        let created = DateFormatter()
        created.locale = Locale(identifier: "zh_CN")
        created.timeZone = zone
        created.dateFormat = year ? "yyyy.M.d" : "M.d"
        if year { compactYearFormatters[key] = created } else { compactDayFormatters[key] = created }
        return created
    }

    func shortMonthDayStrings(for days: [Date], timeZone: TimeZone) -> [String] {
        guard !days.isEmpty else { return [] }
        let key = timeZone.identifier
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let existing = shortDayFormatters[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "zh_CN")
            created.timeZone = timeZone
            created.dateFormat = "M/d"
            shortDayFormatters[key] = created
            formatter = created
        }
        return days.map { formatter.string(from: $0) }
    }
}
