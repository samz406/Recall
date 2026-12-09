import RecallAppCore
import AppKit
import Combine
import Foundation
import RecallKit
import SwiftUI

extension RecallLayoutPreviews {
    private struct ReviewSwitchFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func verifyReviewSwitchPerformance() async throws {
        let state = try await makeReviewSwitchFixture()
        let model = try RecallAppModel(previewState: state)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        while model.isBuildingMatters {
            try await Task.sleep(for: .milliseconds(10))
        }

        let defaults = UserDefaults(suiteName: "im.recall.review-switch-bench")!
        defer { defaults.removePersistentDomain(forName: "im.recall.review-switch-bench") }
        defaults.set("reviews", forKey: "recall.today.tab")

        let root = TodayWorkspaceView()
            .environmentObject(model)
            .recallColors()
            .defaultAppStorage(defaults)
            .environment(\.controlActiveState, .key)
            .frame(width: 1180, height: 780)

        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(50))
        drainMainQueueAndLayout(host)

        guard findAccessibleText(in: host, containing: "当天主线集中在合成主线项目") else {
            let axTexts = collectAccessibleTexts(in: host).prefix(20).joined(separator: " | ")
            throw ReviewSwitchFailure(message: "初始按天回顾页面未完成渲染; ax=\(axTexts)")
        }

        guard let panes = findReviewPaneHost(in: host) else {
            throw ReviewSwitchFailure(message: "未找到保活的回顾面板")
        }

        guard let picker = findPeriodSegmentedControl(in: host) else {
            throw ReviewSwitchFailure(message: "未找到按天/按周切换控件")
        }

        selectSegment(1, on: picker)
        drainMainQueueAndLayout(host)
        guard findAccessibleText(in: host, containing: "本周围绕多项合成主线完成阶段性交付"),
              !findAccessibleText(in: host, containing: "当天主线集中在合成主线项目") else {
            throw ReviewSwitchFailure(message: "切换到按周后可见内容或隐藏状态不正确")
        }

        selectSegment(0, on: picker)
        drainMainQueueAndLayout(host)
        guard findAccessibleText(in: host, containing: "当天主线集中在合成主线项目"),
              !findAccessibleText(in: host, containing: "本周围绕多项合成主线完成阶段性交付") else {
            throw ReviewSwitchFailure(message: "切回按天后可见内容或隐藏状态不正确")
        }

        var modelChangeCount = 0
        let cancellable = model.objectWillChange.sink { _ in modelChangeCount += 1 }
        defer { _ = cancellable }

        let clock = ContinuousClock()
        var toWeeklySamples: [Double] = []
        var toDailySamples: [Double] = []
        var renderSamples: [Double] = []

        for iteration in 0..<10 {
            guard findReviewPaneHost(in: host) === panes,
                  findPeriodSegmentedControl(in: host) === picker else {
                throw ReviewSwitchFailure(message: "第 \(iteration) 轮切换销毁重建了回顾面板")
            }
            let t0 = clock.now
            selectSegment(1, on: picker)
            let toWeeklyMs = durationMs(from: t0, to: clock.now)
            guard isVisiblePeriod(weekly: true, in: panes) else {
                throw ReviewSwitchFailure(message: "按周未立即切到已经加载的面板")
            }
            drainMainQueueAndLayout(host)
            let weeklyRender = durationMs(from: t0, to: clock.now)

            let t1 = clock.now
            selectSegment(0, on: picker)
            let toDailyMs = durationMs(from: t1, to: clock.now)
            guard isVisiblePeriod(weekly: false, in: panes) else {
                throw ReviewSwitchFailure(message: "按天未立即切到已经加载的面板")
            }
            drainMainQueueAndLayout(host)
            let dailyRender = durationMs(from: t1, to: clock.now)

            if iteration >= 2 {
                toWeeklySamples.append(toWeeklyMs)
                toDailySamples.append(toDailyMs)
                renderSamples.append(contentsOf: [weeklyRender, dailyRender])
            }
        }

        guard modelChangeCount == 0 else {
            throw ReviewSwitchFailure(message: "按天/按周切换触发了 \(modelChangeCount) 次冗余全局模型广播")
        }

        let sortedWeekly = toWeeklySamples.sorted()
        let sortedDaily = toDailySamples.sorted()
        let medianToWeekly = sortedWeekly[sortedWeekly.count / 2]
        let medianToDaily = sortedDaily[sortedDaily.count / 2]
        let avgToWeekly = toWeeklySamples.reduce(0, +) / Double(max(1, toWeeklySamples.count))
        let avgToDaily = toDailySamples.reduce(0, +) / Double(max(1, toDailySamples.count))
        let maxToWeekly = sortedWeekly.last ?? 0
        let maxToDaily = sortedDaily.last ?? 0

        print(String(
            format: "PERF [review-switch]: pane reveal toWeekly p50=%.2fms avg=%.2fms max=%.2fms | toDaily p50=%.2fms avg=%.2fms max=%.2fms | with forced display avg=%.2fms | samples=%d",
            medianToWeekly, avgToWeekly, maxToWeekly, medianToDaily, avgToDaily, maxToDaily,
            renderSamples.reduce(0, +) / Double(max(1, renderSamples.count)), toWeeklySamples.count
        ))

        guard medianToWeekly < 10.0, medianToDaily < 10.0, avgToWeekly < 16.0, avgToDaily < 16.0 else {
            throw ReviewSwitchFailure(
                message: String(
                    format: "按天/按周切换耗时超标：toWeekly p50=%.2fms avg=%.2fms, toDaily p50=%.2fms avg=%.2fms",
                    medianToWeekly, avgToWeekly, medianToDaily, avgToDaily
                )
            )
        }

        // Verify deletability & cache invalidation across retained panes:
        // deleting all weekly reports while on Daily must immediately remove the old report when switching to Weekly.
        model.state.weeklyReports.removeAll()
        model.weeklyReportToOpen = nil
        selectSegment(1, on: picker)
        if isVisiblePeriod(weekly: true, in: panes),
           findAccessibleText(in: host, containing: "本周围绕多项合成主线完成阶段性交付") {
            throw ReviewSwitchFailure(message: "快速切换暴露了已删除的周期回顾")
        }
        drainMainQueueAndLayout(host)
        guard model.weeklyReviewsListSnapshot().groups.isEmpty,
              !findAccessibleText(in: host, containing: "本周围绕多项合成主线完成阶段性交付") else {
            let ax = collectAccessibleTexts(in: host).joined(separator: " | ")
            throw ReviewSwitchFailure(message: "删除周期回顾后保活面板仍残留旧内容: ax=\(ax)")
        }

        // Deleting all daily summaries while on Weekly must immediately remove the old summary when switching back to Daily.
        model.state.dailySummaries.removeAll()
        model.dailyToOpen = nil
        selectSegment(0, on: picker)
        drainMainQueueAndLayout(host)
        guard model.dailyReviewsListSnapshot().summaries.isEmpty,
              !findAccessibleText(in: host, containing: "当天主线集中在合成主线项目") else {
            let ax = collectAccessibleTexts(in: host).joined(separator: " | ")
            throw ReviewSwitchFailure(message: "删除每日回顾后保活面板仍残留旧内容: ax=\(ax)")
        }
    }

    @MainActor
    private static func drainMainQueueAndLayout(_ host: NSHostingView<some View>) {
        for _ in 0..<2 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.00005))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    private static func durationMs(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    @MainActor
    private static func selectSegment(_ index: Int, on control: NSSegmentedControl) {
        control.selectedSegment = index
        if let action = control.action {
            NSApp.sendAction(action, to: control.target, from: control)
        }
    }

    @MainActor
    private static func findPeriodSegmentedControl(in view: NSView) -> NSSegmentedControl? {
        if let segmented = view as? NSSegmentedControl, segmented.segmentCount == 2, !segmented.isHidden {
            let l0 = segmented.label(forSegment: 0) ?? ""
            let l1 = segmented.label(forSegment: 1) ?? ""
            if (l0.contains("按天") || l0.contains("Daily")) && (l1.contains("按周") || l1.contains("Weekly")) {
                return segmented
            }
        }
        for subview in view.subviews where !subview.isHidden {
            if let hit = findPeriodSegmentedControl(in: subview) { return hit }
        }
        return nil
    }

    @MainActor
    private static func findReviewPaneHost(in view: NSView) -> NSView? {
        if view.identifier?.rawValue == "recall.review-panes" { return view }
        for child in view.subviews where !child.isHidden {
            if let found = findReviewPaneHost(in: child) { return found }
        }
        return nil
    }

    @MainActor
    private static func isVisiblePeriod(weekly: Bool, in host: NSView) -> Bool {
        guard let day = host.subviews.first(where: { $0.identifier?.rawValue == "recall.daily-review-pane" }),
              let week = host.subviews.first(where: { $0.identifier?.rawValue == "recall.weekly-review-pane" }) else { return false }
        return day.isHidden == weekly && week.isHidden != weekly
    }

    @MainActor
    private static func collectAccessibleTexts(in root: Any) -> [String] {
        var texts: [String] = []
        var visited = Set<ObjectIdentifier>()
        func walk(_ element: Any) {
            let obj = element as AnyObject
            let id = ObjectIdentifier(obj)
            guard visited.insert(id).inserted else { return }
            if let ax = element as? NSAccessibilityProtocol {
                let candidates = [
                    ax.accessibilityLabel(),
                    ax.accessibilityTitle(),
                    ax.accessibilityValue() as? String
                ].compactMap { $0 }.filter { !$0.isEmpty }
                texts.append(contentsOf: candidates)
                if let children = ax.accessibilityChildren() {
                    for child in children { walk(child) }
                }
            }
            if let view = element as? NSView {
                for sub in view.subviews where !sub.isHidden && sub.alphaValue > 0.001 && (sub.layer?.opacity ?? 1) > 0.001 {
                    walk(sub)
                }
            }
        }
        walk(root)
        return texts
    }

    @MainActor
    private static func findAccessibleText(in root: Any, containing needle: String) -> Bool {
        collectAccessibleTexts(in: root).contains { $0.contains(needle) }
    }

    private static func decodeCoverage(sourceCount: Int, factCount: Int, uncertainBlockCount: Int) throws -> ModelReviewCoverage {
        let json = """
        {"version":1,"sourceCount":\(sourceCount),"factCount":\(factCount),"uncertainBlockCount":\(uncertainBlockCount),"createdAt":0}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(ModelReviewCoverage.self, from: Data(json.utf8))
    }

    private static func makeReviewSwitchFixture() async throws -> RecallState {
        let calendar = Calendar.current
        let now = Date.now
        let todayStart = calendar.startOfDay(for: now)

        var captures: [CaptureRecord] = []
        captures.reserveCapacity(2_400)
        let apps = ["Synthetic Studio", "Synthetic Browser", "Synthetic Terminal", "Synthetic Chat"]

        let seedNote = try ManualMatterNote(
            title: "Atlas 合成基准",
            detail: "完成了合成基准核对与验证。",
            status: .progressed,
            eventAt: now.addingTimeInterval(-3_600),
            reviewCategory: .work
        ).capture(recordedAt: now.addingTimeInterval(-3_600))
        captures.append(seedNote)

        for dayOffset in 0..<48 {
            let dayBase = calendar.date(byAdding: .day, value: -dayOffset, to: todayStart) ?? todayStart
            for index in 0..<50 {
                let createdAt = min(now.addingTimeInterval(-60), dayBase.addingTimeInterval(Double(index) * 600.0 + 28_800.0))
                let record = CaptureRecord(
                    eventTemplate: .workCheckpoint,
                    createdAt: createdAt,
                    sourceAppName: apps[(dayOffset + index) % apps.count],
                    sourceBundleIdentifier: "test.synthetic.app.\((dayOffset + index) % apps.count)",
                    windowTitle: "Synthetic Project \(dayOffset % 6) — Task \(index % 12)",
                    contentHash: "switch-bench-\(dayOffset)-\(index)",
                    ocrText: "合成性能测试记录 day=\(dayOffset) idx=\(index) commit_hash=a1b2c3d4e5 module_name=review_workspace_index 包含完整上下文说明用于模拟真实归档规模。",
                    textOrigin: index % 10 == 0 ? .userInput : .screenOCR
                )
                captures.append(record)
            }
        }

        let partialCoverage = try decodeCoverage(sourceCount: 24, factCount: 8, uncertainBlockCount: 1)
        let cleanCoverage = try decodeCoverage(sourceCount: 7, factCount: 12, uncertainBlockCount: 0)

        var summaries: [DailySummary] = []
        summaries.reserveCapacity(48)
        for dayOffset in 0..<48 {
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: todayStart) ?? todayStart
            let sliceStart = 1 + dayOffset * 50
            let dayCaptures = Array(captures[sliceStart..<(sliceStart + 24)])
            let dayIDs = dayCaptures.map(\.id)

            var items: [DailySummaryItem] = []
            var ledger: [DailyMatterLedgerEntry] = []
            var todos: [DailySummaryTodo] = []

            for k in 0..<8 {
                let section: DailySummarySection = k < 4 ? .progress : (k < 6 ? .insights : .actions)
                let evidence = [dayIDs[k * 2], dayIDs[k * 2 + 1]]
                let topic = "合成主线项目 \((dayOffset + k) % 9)"
                let status = section == .actions ? (k == 6 ? "pending" : "completed") : (k % 2 == 0 ? "inProgress" : "completed")
                let detail = "围绕 \(topic) 完成 review_workspace_view 与 period_review_index 校验（commit 9f8e7d6c5b），共涉及 11 个文件与 289 项自动化检查；剩余 UI 交互需在图形窗口继续观察。"
                let todoID = UUID()
                if section == .actions {
                    todos.append(DailySummaryTodo(
                        id: todoID,
                        title: "跟进 \(topic) 第 \(k) 项验收",
                        detail: detail,
                        status: status == "completed" ? .completed : .pending,
                        sourceCaptureIDs: evidence,
                        priority: .normal
                    ))
                }
                let knowledge = DailyItemKnowledge(
                    topic: topic,
                    kind: .matter,
                    status: status,
                    ownedByUser: true,
                    quotes: [dayCaptures[k * 2].ocrText],
                    category: k % 3 == 0 ? "personal" : "work"
                )
                items.append(DailySummaryItem(
                    section: section,
                    title: section == .actions ? "跟进 \(topic) 第 \(k) 项验收" : "\(topic) 阶段性进展 \(k + 1)",
                    detail: detail,
                    evidenceIDs: evidence,
                    actionCandidateID: section == .actions ? todoID : nil,
                    knowledge: knowledge
                ))
                ledger.append(DailyMatterLedgerEntry(
                    topic: topic,
                    kind: .matter,
                    status: status,
                    section: section.rawValue,
                    title: "\(topic) 账本记录 \(k + 1)",
                    detail: detail,
                    ownedByUser: true,
                    quotes: [DailyLedgerQuote(text: dayCaptures[k * 2].ocrText, sourceIDs: evidence, speaker: "user")],
                    evidenceIDs: evidence,
                    occurredAt: nil,
                    category: k % 3 == 0 ? "personal" : "work"
                ))
            }

            var summary = DailySummary(
                day: day,
                createdAt: min(now, day.addingTimeInterval(72_000)),
                content: "合成每日回顾正文",
                sourceCaptureIDs: dayIDs,
                todos: todos,
                generationKind: .cloud,
                items: items
            )
            summary.items = items
            summary.ledger = ledger
            summary.formatVersion = 2
            summary.modelOverview = "当天主线集中在合成主线项目推进、review_workspace_view 切换链路核对与自动化回归测试，已完成核心验证并保留待确认事项。"
            summary.modelCoverage = partialCoverage
            if dayOffset < 5 {
                summary.versions = [DailyReviewVersion(summary: summary)]
            }
            summaries.append(summary)
        }

        let seedState = RecallState(captures: [seedNote])
        let prototypeReport = try await WeeklyReviewEngine().generate(
            in: seedState,
            period: ReviewPeriod(start: now.addingTimeInterval(-7 * 86_400), end: now),
            template: ReviewTemplate(kind: .personal),
            now: now
        )

        var weeklyReports: [WeeklyReport] = []
        for weekIndex in 0..<8 {
            let end = calendar.date(byAdding: .day, value: -(weekIndex * 5), to: now) ?? now
            let start = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: end)) ?? end
            let period = ReviewPeriod(start: start, end: end)
            var reviewItems: [ReviewItem] = []
            for itemIdx in 0..<12 {
                let capture = captures[1 + weekIndex * 50 + itemIdx]
                let excerpt = ReviewExcerpt(
                    id: UUID(),
                    date: capture.createdAt,
                    text: capture.ocrText,
                    status: itemIdx % 3 == 0 ? .completed : .progressed,
                    sourceIDs: [capture.id]
                )
                let section: ReviewSection = [.progress, .open, .plans, .notes][itemIdx % 4]
                let summaryText = "完成了 synthetic_module_\(itemIdx) 的跨日合并与边界核对（版本号 a1b2c3d4），保留全部可追溯证据并推进下一阶段验证。"
                reviewItems.append(ReviewItem(
                    id: "topic:synthetic-\(weekIndex)-\(itemIdx)",
                    title: "合成周度事项 \(weekIndex + 1)-\(itemIdx + 1) 阶段汇总",
                    category: itemIdx % 3 == 0 ? .personal : .work,
                    section: section,
                    previous: nil,
                    excerpts: [excerpt],
                    featuredIDs: [excerpt.id],
                    nextAction: section == .plans ? "下周继续核对 synthetic_module_\(itemIdx) 的回归表现" : nil,
                    nextActionSourceIDs: section == .plans ? [capture.id] : [],
                    narrative: ReviewNarrative(
                        title: "合成周度事项 \(weekIndex + 1)-\(itemIdx + 1) 阶段汇总",
                        summary: summaryText,
                        evidenceIDs: [excerpt.id]
                    )
                ))
            }
            for version in 0..<2 {
                var report = prototypeReport
                report.id = UUID()
                report.createdAt = end.addingTimeInterval(Double(version) * 600 - 1_200)
                report.updatedAt = report.createdAt
                report.period = period
                report.template = ReviewTemplate(kind: weekIndex % 2 == 0 ? .personal : .work)
                report.scope = ReviewScope()
                report.items = reviewItems
                report.digestTopicIDs = nil
                report.sourceVersions = [:]
                report.modelAssisted = true
                report.dailySynthesisVersion = PeriodReviewFromDaily.synthesisVersion
                report.modelOverview = "本周围绕多项合成主线完成阶段性交付，解决了关键回归问题并明确了后续核对计划。"
                report.modelCoverage = cleanCoverage
                weeklyReports.append(report)
            }
        }

        var state = RecallState(
            captures: captures,
            dailySummaries: summaries,
            weeklyReports: weeklyReports
        )
        state.privacy.cloudUseEnabled = true
        state.matterCorrections = (0..<20).map { i in
            MatterCorrection(evidenceIDs: [captures[2_300 + i].id], kind: .inaccurate)
        }
        return state
    }
}
