import Foundation

public struct TimelineDayCount: Identifiable, Sendable {
    public let day: Date
    public let count: Int
    public var id: Date { day }
}

public struct TimelineQuery: Hashable, Sendable {
    public static func datedSearch(_ raw: String, now: Date = .now) -> (span: DateInterval, label: String, text: String)? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["上个月", "上月", "本月", "上周", "近30天", "最近30天", "前天", "last month ", "本周", "昨天", "今天", "近7天", "最近7天", "last week ", "yesterday ", "today "] where clean.lowercased().hasPrefix(prefix) {
            let span: DateInterval?
            switch prefix {
            case "上个月", "上月", "本月", "last month ":
                let anchor = calendar.date(byAdding: .month, value: prefix == "本月" ? 0 : -1, to: today) ?? today
                span = calendar.dateInterval(of: .month, for: anchor)
            case "近30天", "最近30天":
                span = calendar.date(byAdding: .day, value: -29, to: today).map { DateInterval(start: $0, end: end) }
            case "前天":
                span = calendar.date(byAdding: .day, value: -2, to: today).flatMap { calendar.dateInterval(of: .day, for: $0) }
            case "上周", "last week ", "本周":
                var week = calendar
                if prefix != "last week " { week.firstWeekday = 2 }
                let anchor = week.date(byAdding: .day, value: prefix == "本周" ? 0 : -7, to: today) ?? today
                span = week.dateInterval(of: .weekOfYear, for: anchor)
            case "昨天", "yesterday ":
                span = calendar.date(byAdding: .day, value: -1, to: today).map { DateInterval(start: $0, end: today) }
            case "今天", "today ": span = DateInterval(start: today, end: end)
            default: span = calendar.date(byAdding: .day, value: -6, to: today).map { DateInterval(start: $0, end: end) }
            }
            guard let span else { break }
            var terms = String(clean.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            for filler in ["我为什么决定", "我提到的", "我讨论的", "我记录的", "讨论过的", "讨论的", "提到的", "关于", "的"] where terms.hasPrefix(filler) {
                terms.removeFirst(filler.count)
                break
            }
            return (span, prefix, terms.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    public var day: Date
    public var searchText = ""
    public var searchAllDates = false
    public var interval: DateInterval?
    public var rangeLabel: String?
    public var interpretedText: String?
    public var source = ""
    public var collapseDuplicates = true
    public var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public init(day: Date = Calendar.current.startOfDay(for: .now)) { self.day = day }
}

public struct TimelineActivity: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let app: String
    public let start: Date
    public let end: Date
    public let clusters: [TimelineRecordCluster]
    public let count: Int
}

public struct TimelineHour: Identifiable, Sendable {
    public let date: Date
    public let clusters: [TimelineRecordCluster]
    public var id: Date { date }
}

public struct TimelineQueryResult: Sendable {
    public let captures: [CaptureRecord]
    public let hours: [TimelineHour]
    public let clusterCount: Int
    public let sourceSummary: String
    public var activities: [TimelineActivity] = []
    public static let empty = Self(captures: [], hours: [], clusterCount: 0, sourceSummary: "")
}

/// An in-memory date index. Build once per source change, away from SwiftUI's body.
/// It holds the existing record values; no OCR parsing, disk reads or model calls.
public struct TimelineIndex: Sendable {
    public let days: [TimelineDayCount]
    public let sources: [String]
    public let maximumDayCount: Int
    private let records: [CaptureRecord]
    private let byDay: [Date: [CaptureRecord]]
    private let calendar: Calendar

    public init(captures: [CaptureRecord], calendar: Calendar = .current) throws {
        self.calendar = calendar
        try Task.checkCancellation()
        records = captures.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
        var groups: [Date: [CaptureRecord]] = [:]
        var applications = Set<String>()
        for (offset, record) in records.enumerated() {
            if offset.isMultiple(of: 256) { try Task.checkCancellation() }
            groups[calendar.startOfDay(for: record.createdAt), default: []].append(record)
            if let app = record.sourceAppName { applications.insert(app) }
        }
        byDay = groups
        days = groups.keys.sorted(by: >).map { TimelineDayCount(day: $0, count: groups[$0]!.count) }
        maximumDayCount = days.map(\.count).max() ?? 1
        sources = applications.sorted()
    }

    // Records are newest first. The first strictly earlier date gives both
    // bounds of [start, end), even when multiple records share a timestamp.
    private func firstBefore(_ date: Date) -> Int {
        var low = 0, high = records.count
        while low < high {
            let middle = low + (high - low) / 2
            if records[middle].createdAt >= date { low = middle + 1 }
            else { high = middle }
        }
        return low
    }

    public func result(for query: TimelineQuery) throws -> TimelineQueryResult {
        try Task.checkCancellation()
        let pool: [CaptureRecord]
        if let interval = query.interval {
            pool = Array(records[firstBefore(interval.end)..<firstBefore(interval.start)])
        } else {
            pool = query.searchAllDates ? records : (byDay[calendar.startOfDay(for: query.day)] ?? [])
        }
        let terms = query.interpretedText ?? query.searchText
        let scoped = query.source.isEmpty ? pool : pool.filter { $0.sourceAppName == query.source }
        // Search preserves the established matching semantics; browsing preserves time order.
        let hasKeywords = !terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let matches = hasKeywords
            ? MemorySearchEngine().search(MemorySearchQuery(text: terms), in: scoped, limit: Int.max).map(\.capture)
            : scoped
        try Task.checkCancellation()
        let ordered = hasKeywords ? matches.sorted { $0.createdAt > $1.createdAt } : matches
        let clusters = TimelineRecordCluster.make(ordered, enabled: query.collapseDuplicates)
        let grouped = Dictionary(grouping: clusters) {
            calendar.dateInterval(of: .hour, for: $0.records[0].createdAt)?.start ?? $0.records[0].createdAt
        }
        let hours = grouped.keys.sorted(by: >).map { TimelineHour(date: $0, clusters: grouped[$0]!) }
        var counts: [String: Int] = [:]
        for record in matches { counts[record.sourceAppName ?? "其他", default: 0] += 1 }
        let entries: [(name: String, count: Int)] = counts.map { (name: $0.key, count: $0.value) }
        let ranked = entries.sorted { lhs, rhs in
            if lhs.count == rhs.count { return lhs.name < rhs.name }
            return lhs.count > rhs.count
        }
        let labels: [String] = ranked.prefix(4).map { entry in "\(entry.name) \(entry.count)" }
        let summary = labels.joined(separator: " · ")
        try Task.checkCancellation()
        var result = TimelineQueryResult(captures: matches, hours: hours, clusterCount: clusters.count, sourceSummary: summary)
        if query.collapseDuplicates {
            result.activities = try activities(clusters)
        }
        return result
    }
    private func activities(_ clusters: [TimelineRecordCluster]) throws -> [TimelineActivity] {
        var result: [TimelineActivity] = []
        var run: [TimelineRecordCluster] = []
        func flush() {
            guard let first = run.first?.records.first, let last = run.last?.records.last else { return }
            result.append(TimelineActivity(id: first.id, title: first.windowTitle ?? "",
                app: first.sourceAppName ?? "", start: last.createdAt, end: first.createdAt,
                clusters: run, count: run.reduce(0) { $0 + $1.records.count }))
            run.removeAll(keepingCapacity: true)
        }
        for cluster in clusters {
            try Task.checkCancellation()
            guard let current = cluster.records.first else { continue }
            if let previous = run.last?.records.last,
               current.windowTitle?.isEmpty != false || previous.windowTitle != current.windowTitle
                || previous.sourceAppName != current.sourceAppName
                || previous.sourceBundleIdentifier != current.sourceBundleIdentifier
                || !calendar.isDate(previous.createdAt, inSameDayAs: current.createdAt)
                || previous.createdAt.timeIntervalSince(current.createdAt) > 15 * 60 {
                flush()
            }
            run.append(cluster)
        }
        flush()
        return result
    }
}
