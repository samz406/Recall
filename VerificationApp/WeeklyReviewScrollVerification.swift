import AppKit
import Combine
import Foundation
import RecallAppCore
import RecallKit
import SwiftUI

extension RecallLayoutPreviews {
    private struct WeeklyScrollFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func verifyWeeklyReviewScrollStability() async throws {
        let state = try await makeWeeklyScrollFixture()
        let model = try RecallAppModel(previewState: state)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        while model.isBuildingMatters {
            try await Task.sleep(for: .milliseconds(10))
        }

        let defaults = UserDefaults(suiteName: "im.recall.weekly-scroll-check")!
        defer { defaults.removePersistentDomain(forName: "im.recall.weekly-scroll-check") }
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
        try await settle(host, milliseconds: 80)

        guard let picker = findSegmented(in: host) else {
            throw WeeklyScrollFailure(message: "未找到按天/按周切换控件")
        }
        picker.selectedSegment = 1
        if let action = picker.action {
            NSApp.sendAction(action, to: picker.target, from: picker)
        }
        try await settle(host, milliseconds: 250)

        guard let weeklyPane = findView(identifier: "recall.weekly-review-pane", in: host) else {
            throw WeeklyScrollFailure(message: "未找到周回顾面板")
        }

        let scrollViews = collectScrollViews(in: weeklyPane)
        guard scrollViews.count >= 2 else {
            throw WeeklyScrollFailure(message: "周回顾面板内的 ScrollView 数量不足: \(scrollViews.count)")
        }

        // The narrower scroll view is the left history list; the wider one is the right reader.
        let sorted = scrollViews.sorted { $0.frame.width < $1.frame.width }
        let sidebarScroll = sorted[0]
        let readerScroll = sorted.last!

        let readerDocHeight = readerScroll.documentView?.bounds.height ?? 0
        let readerVisHeight = readerScroll.contentView.bounds.height
        guard readerDocHeight > readerVisHeight + 200 else {
            throw WeeklyScrollFailure(message: "周回顾正文未充分渲染或不够长: doc=\(readerDocHeight) vis=\(readerVisHeight)")
        }

        let sidebarDocHeight = sidebarScroll.documentView?.bounds.height ?? 0
        let sidebarVisHeight = sidebarScroll.contentView.bounds.height
        guard sidebarDocHeight > sidebarVisHeight + 40 else {
            throw WeeklyScrollFailure(message: "左侧周回顾列表不够长以测试滚动: doc=\(sidebarDocHeight) vis=\(sidebarVisHeight)")
        }

        // Scroll reader to the very bottom and sidebar partway down.
        let targetReaderY = max(0, readerDocHeight - readerVisHeight)
        let targetSidebarY = min(120, max(0, sidebarDocHeight - sidebarVisHeight))
        scroll(readerScroll, toY: targetReaderY)
        scroll(sidebarScroll, toY: targetSidebarY)
        try await settle(host, milliseconds: 60)

        let beforeReaderY = currentScrollY(readerScroll)
        let beforeSidebarY = currentScrollY(sidebarScroll)
        guard beforeReaderY > 150, beforeSidebarY > 30 else {
            throw WeeklyScrollFailure(message: "初始滚动未生效: readerY=\(beforeReaderY) sidebarY=\(beforeSidebarY)")
        }

        // Trigger 1: Idle 30s feedback worker with no pending jobs must not broadcast redundant state changes or move scroll.
        var idleChangeCount = 0
        let cancellable = model.objectWillChange.sink { _ in idleChangeCount += 1 }
        model.startSummaryFeedbackWorker()
        try await settle(host, milliseconds: 150)
        cancellable.cancel()
        if idleChangeCount > 0 {
            throw WeeklyScrollFailure(message: "空闲反馈轮询触发了 \(idleChangeCount) 次冗余全局状态刷新")
        }
        let afterIdleReaderY = currentScrollY(readerScroll)
        let afterIdleSidebarY = currentScrollY(sidebarScroll)
        if abs(afterIdleReaderY - beforeReaderY) > 20 || abs(afterIdleSidebarY - beforeSidebarY) > 20 {
            throw WeeklyScrollFailure(message: "空闲反馈轮询导致周回顾滚动偏移: reader \(beforeReaderY)->\(afterIdleReaderY), sidebar \(beforeSidebarY)->\(afterIdleSidebarY)")
        }

        // Trigger 2: Real state mutation (cognition/capture/reminder update) while reading must keep scroll position intact.
        var mutatedState = model.state
        mutatedState.cognition.revision = UUID()
        model.state = mutatedState
        try await settle(host, milliseconds: 250)
        let afterStateReaderY = currentScrollY(readerScroll)
        let afterStateSidebarY = currentScrollY(sidebarScroll)
        if abs(afterStateReaderY - beforeReaderY) > 20 {
            throw WeeklyScrollFailure(message: "状态更新导致周回顾正文自动跳回顶部: before=\(beforeReaderY) after=\(afterStateReaderY)")
        }
        if abs(afterStateSidebarY - beforeSidebarY) > 20 {
            throw WeeklyScrollFailure(message: "状态更新导致左侧列表滚动重置: before=\(beforeSidebarY) after=\(afterStateSidebarY)")
        }

        // Trigger 3: Background refresh() must also preserve reading scroll position.
        await model.refresh()
        try await settle(host, milliseconds: 250)
        let afterRefreshReaderY = currentScrollY(readerScroll)
        let afterRefreshSidebarY = currentScrollY(sidebarScroll)
        if abs(afterRefreshReaderY - beforeReaderY) > 20 {
            throw WeeklyScrollFailure(message: "后台刷新导致周回顾正文自动跳回顶部: before=\(beforeReaderY) after=\(afterRefreshReaderY)")
        }
        if abs(afterRefreshSidebarY - beforeSidebarY) > 20 {
            throw WeeklyScrollFailure(message: "后台刷新导致左侧列表滚动重置: before=\(beforeSidebarY) after=\(afterRefreshSidebarY)")
        }

        // Trigger 4: Explicitly switching to a different weekly report should reset the reader to top and render the new report.
        let secondReportID = state.weeklyReports[1].id
        model.weeklyReportToOpen = secondReportID
        try await settle(host, milliseconds: 250)
        let updatedScrollViews = collectScrollViews(in: weeklyPane).sorted { $0.frame.width < $1.frame.width }
        let switchedReader = updatedScrollViews.last!
        let switchedReaderY = currentScrollY(switchedReader)
        let switchedDocHeight = switchedReader.documentView?.bounds.height ?? 0
        guard switchedReaderY < 20, switchedDocHeight > readerVisHeight + 200 else {
            throw WeeklyScrollFailure(message: "切换到另一份周回顾后未回到顶部或未完成渲染: y=\(switchedReaderY) doc=\(switchedDocHeight)")
        }
    }

    @MainActor
    private static func settle(_ host: NSHostingView<some View>, milliseconds: Int) async throws {
        let steps = max(2, milliseconds / 20)
        for _ in 0..<steps {
            try await Task.sleep(for: .milliseconds(20))
            drainLayout(host)
        }
    }

    @MainActor
    private static func drainLayout(_ host: NSHostingView<some View>) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    @MainActor
    private static func scroll(_ scrollView: NSScrollView, toY y: CGFloat) {
        guard let doc = scrollView.documentView else { return }
        let flipped = doc.isFlipped
        let targetY = flipped ? y : max(0, doc.bounds.height - scrollView.contentView.bounds.height - y)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @MainActor
    private static func currentScrollY(_ scrollView: NSScrollView) -> CGFloat {
        guard let doc = scrollView.documentView else { return 0 }
        let visible = scrollView.contentView.documentVisibleRect
        if doc.isFlipped {
            return visible.origin.y
        }
        let maxOrigin = max(0, doc.bounds.height - visible.height)
        return max(0, maxOrigin - visible.origin.y)
    }

    @MainActor
    private static func collectScrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scroll = view as? NSScrollView, !scroll.isHidden {
            result.append(scroll)
        }
        for sub in view.subviews where !sub.isHidden {
            result.append(contentsOf: collectScrollViews(in: sub))
        }
        return result
    }

    @MainActor
    private static func findView(identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        for sub in view.subviews {
            if let hit = findView(identifier: identifier, in: sub) { return hit }
        }
        return nil
    }

    @MainActor
    private static func findSegmented(in view: NSView) -> NSSegmentedControl? {
        if let segmented = view as? NSSegmentedControl, segmented.segmentCount == 2, !segmented.isHidden {
            let l0 = segmented.label(forSegment: 0) ?? ""
            let l1 = segmented.label(forSegment: 1) ?? ""
            if (l0.contains("按天") || l0.contains("Daily")) && (l1.contains("按周") || l1.contains("Weekly")) {
                return segmented
            }
        }
        for sub in view.subviews where !sub.isHidden {
            if let hit = findSegmented(in: sub) { return hit }
        }
        return nil
    }

    private static func makeWeeklyScrollFixture() async throws -> RecallState {
        let calendar = Calendar.current
        let now = Date.now
        let todayStart = calendar.startOfDay(for: now)

        var captures: [CaptureRecord] = []
        for index in 0..<24 {
            let createdAt = now.addingTimeInterval(-Double(index + 1) * 3_600)
            captures.append(CaptureRecord(
                eventTemplate: .workCheckpoint,
                createdAt: createdAt,
                sourceAppName: "Synthetic App",
                sourceBundleIdentifier: "test.synthetic.app",
                windowTitle: "Synthetic Topic \(index)",
                contentHash: "weekly-scroll-\(index)",
                ocrText: "合成周回顾滚动测试记录 #\(index)：已完成需求梳理、文档核对与回归验证，后续需继续跟进部署与验收。",
                textOrigin: .userInput
            ))
        }

        let seedState = RecallState(captures: captures)
        let prototypeReport = try await WeeklyReviewEngine().generate(
            in: seedState,
            period: ReviewPeriod(start: now.addingTimeInterval(-7 * 86_400), end: now),
            template: ReviewTemplate(kind: .personal),
            now: now
        )

        var weeklyReports: [WeeklyReport] = []
        for weekIndex in 0..<18 {
            let end = calendar.date(byAdding: .day, value: -(weekIndex * 7), to: todayStart) ?? todayStart
            let start = calendar.date(byAdding: .day, value: -6, to: end) ?? end
            let period = ReviewPeriod(start: start, end: end.addingTimeInterval(86_399))
            var reviewItems: [ReviewItem] = []
            for itemIdx in 0..<10 {
                let capture = captures[(weekIndex + itemIdx) % captures.count]
                let excerpt = ReviewExcerpt(
                    id: UUID(),
                    date: capture.createdAt,
                    text: capture.ocrText,
                    status: itemIdx % 3 == 0 ? .blocked : (itemIdx % 2 == 0 ? .completed : .progressed),
                    sourceIDs: [capture.id]
                )
                let section: ReviewSection = [.progress, .open, .plans, .notes][itemIdx % 4]
                let summaryText = "本周围绕第 \(itemIdx + 1) 条主线完成了多轮梳理、代码实现、文档校验与边界检查，整理了完整的可追溯依据，并明确了下周需要优先核验的阻塞条件与下一步安排。"
                reviewItems.append(ReviewItem(
                    id: "topic:scroll-\(weekIndex)-\(itemIdx)",
                    title: "主线事项 \(itemIdx + 1)：周回顾正文长内容滚动稳定性测试标题",
                    category: itemIdx % 3 == 0 ? .personal : .work,
                    section: section,
                    previous: nil,
                    excerpts: [excerpt],
                    featuredIDs: [excerpt.id],
                    nextAction: section == .plans || section == .open ? "下周先确认主线事项 \(itemIdx + 1) 的阻塞条件是否发生变化，再决定是否继续推进。" : nil,
                    nextActionSourceIDs: [capture.id],
                    narrative: ReviewNarrative(
                        title: "主线事项 \(itemIdx + 1)：周回顾正文长内容滚动稳定性测试标题",
                        summary: summaryText,
                        evidenceIDs: [excerpt.id]
                    )
                ))
            }
            var report = prototypeReport
            report.id = UUID()
            report.createdAt = end
            report.updatedAt = end
            report.period = period
            report.template = ReviewTemplate(kind: .personal)
            report.scope = ReviewScope()
            report.items = reviewItems
            report.digestTopicIDs = nil
            report.dailySynthesisVersion = PeriodReviewFromDaily.synthesisVersion
            let validVersions = Dictionary(uniqueKeysWithValues: reviewItems.flatMap(\.sourceIDs).compactMap { id in
                WeeklyReviewEngine.sourceVersion(id: id, state: seedState).map { (id, $0) }
            })
            report.sourceVersions = validVersions
            report.modelAssisted = true
            report.modelOverview = "本周围绕多项合成主线完成阶段性推进。"
            weeklyReports.append(report)
        }

        var state = RecallState(captures: captures, weeklyReports: weeklyReports)
        state.privacy.cloudUseEnabled = true
        return state
    }
}
