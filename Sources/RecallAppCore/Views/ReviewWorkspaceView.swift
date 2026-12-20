import AppKit
import RecallKit
import SwiftUI

@MainActor
final class ReviewWorkspaceBridge: ObservableObject {
    @Published var composing = false
    @Published var dailySelectedID: UUID?
    @Published var dailySelectedDate: Date = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
    @Published var dailyHasInitializedSelection = false
    @Published var dailyConfirmingRegeneration = false
    @Published var weeklyActivationRevision: UInt64 = 0
    fileprivate weak var paneHost: DualReviewContainerNSView?
}

/// One place for time-based reading, with saved content before generation controls.
struct ReviewWorkspaceView: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var bridge = ReviewWorkspaceBridge()
    @State private var period: Bool
    @State private var hasMountedDaily: Bool
    @State private var hasMountedWeekly: Bool

    var initialPeriod = false
    var showsHeader = true

    init(initialPeriod: Bool = false, showsHeader: Bool = true) {
        self.initialPeriod = initialPeriod
        self.showsHeader = showsHeader
        _period = State(initialValue: initialPeriod)
        _hasMountedDaily = State(initialValue: !initialPeriod)
        _hasMountedWeekly = State(initialValue: initialPeriod)
    }

    var body: some View {
        let mountDaily = hasMountedDaily || !period
        let mountWeekly = hasMountedWeekly || period

        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                RecallPageHeader(title: "回顾", subtitle: "回看一天、一周或一个月里值得记住的变化") { EmptyView() }
            }
            ReviewWorkspaceToolbar(period: $period, bridge: bridge)

            DualReviewPaneHost(
                showWeekly: period,
                mountDaily: mountDaily,
                mountWeekly: mountWeekly,
                dataRevision: model.todayInputsRevision,
                colorScheme: colorScheme,
                model: model,
                bridge: bridge
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            let shouldOpenWeekly = initialPeriod || model.weeklyReportToOpen != nil || model.reviewTopicToOpen != nil || model.openWeeklyComposerRequested
            if period != shouldOpenWeekly {
                period = shouldOpenWeekly
            }
            if shouldOpenWeekly && !hasMountedWeekly {
                hasMountedWeekly = true
            } else if !shouldOpenWeekly && !hasMountedDaily {
                hasMountedDaily = true
            }
            if model.openWeeklyComposerRequested {
                bridge.composing = true
                bridge.weeklyActivationRevision &+= 1
                model.openWeeklyComposerRequested = false
            }
        }
        .onChange(of: model.openWeeklyComposerRequested) { _, requested in
            guard requested else { return }
            if !hasMountedWeekly { hasMountedWeekly = true }
            if !period { period = true }
            bridge.composing = true
            bridge.weeklyActivationRevision &+= 1
            model.openWeeklyComposerRequested = false
        }
        .task {
            // Pre-warm the sibling review pane on an idle main-runloop turn so even the very first
            // click between 按天 and 按周 only flips NSView.isHidden without cold-mounting views.
            try? await Task.sleep(for: .milliseconds(15))
            guard !Task.isCancelled else { return }
            if !hasMountedDaily { hasMountedDaily = true }
            if !hasMountedWeekly { hasMountedWeekly = true }
        }
        .onChange(of: period) { _, isWeekly in
            if isWeekly {
                if !hasMountedWeekly { hasMountedWeekly = true }
                if model.reviewTopicToOpen != nil || bridge.composing {
                    bridge.weeklyActivationRevision &+= 1
                }
            } else if !hasMountedDaily {
                hasMountedDaily = true
            }
        }
        .onChange(of: model.reviewTopicToOpen) { _, id in
            if id != nil {
                if !hasMountedWeekly { hasMountedWeekly = true }
                if !period { period = true }
                bridge.weeklyActivationRevision &+= 1
            }
        }
        .onChange(of: model.navigationRevision) { _, _ in
            if case .daily = model.destination {
                if !hasMountedDaily { hasMountedDaily = true }
                if period { period = false }
            }
            if case .review = model.destination {
                if !hasMountedWeekly { hasMountedWeekly = true }
                if !period { period = true }
            }
        }
        .onChange(of: model.dailyToOpen) { _, id in
            if id != nil {
                if !hasMountedDaily { hasMountedDaily = true }
                if period { period = false }
            }
        }
    }
}

private struct ReviewWorkspaceToolbar: View {
    @EnvironmentObject private var model: RecallAppModel
    @Binding var period: Bool
    @ObservedObject var bridge: ReviewWorkspaceBridge

    var body: some View {
        HStack(spacing: 16) {
            ReviewPeriodPicker(isPeriod: $period) { weekly in
                bridge.paneHost?.revealPreparedPane(showWeekly: weekly, dataRevision: model.todayInputsRevision)
            }.fixedSize()
            Spacer()
            if period {
                let count = model.weeklyReviewsListSnapshot().groups.count
                Text(RecallLocalization.both("已保存 \(count) 份", "\(count) saved"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                Button { bridge.composing = true } label: {
                    Label(RecallLocalization.both("新建回顾", "New review"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                DailySummariesActionBar(
                    selectedID: $bridge.dailySelectedID,
                    selectedDate: $bridge.dailySelectedDate,
                    hasInitializedSelection: $bridge.dailyHasInitializedSelection,
                    isConfirmingRegeneration: $bridge.dailyConfirmingRegeneration
                )
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .padding(.horizontal, 24)
    }
}

/// Hosts Daily and Weekly panes in dedicated AppKit NSHostingViews so toggling `showWeekly`
/// flips `NSView.isHidden` in O(1) without invalidating SwiftUI subtrees, destroying NSScrollViews,
/// or broadcasting `@Environment(\.isEnabled)` across dozens of controls.
private struct DualReviewPaneHost: NSViewRepresentable {
    let showWeekly: Bool
    let mountDaily: Bool
    let mountWeekly: Bool
    let dataRevision: UInt64
    let colorScheme: ColorScheme
    let model: RecallAppModel
    let bridge: ReviewWorkspaceBridge

    func makeNSView(context: Context) -> DualReviewContainerNSView {
        let container = DualReviewContainerNSView()
        container.identifier = NSUserInterfaceItemIdentifier("recall.review-panes")
        bridge.paneHost = container
        container.sync(
            showWeekly: showWeekly,
            mountDaily: mountDaily,
            mountWeekly: mountWeekly,
            dataRevision: dataRevision,
            colorScheme: colorScheme,
            model: model,
            bridge: bridge
        )
        return container
    }

    func updateNSView(_ container: DualReviewContainerNSView, context: Context) {
        container.sync(
            showWeekly: showWeekly,
            mountDaily: mountDaily,
            mountWeekly: mountWeekly,
            dataRevision: dataRevision,
            colorScheme: colorScheme,
            model: model,
            bridge: bridge
        )
    }
}

@MainActor
private final class DualReviewContainerNSView: NSView {
    private var dailyHost: NSHostingView<DailyHostedRoot>?
    private var weeklyHost: NSHostingView<WeeklyHostedRoot>?
    private var lastDataRevision: UInt64?
    private var dailyDirtyWhileHidden = false
    private var weeklyDirtyWhileHidden = false
    private var appliedColorScheme: ColorScheme?
    private weak var appliedModel: RecallAppModel?

    func revealPreparedPane(showWeekly: Bool, dataRevision: UInt64) {
        // Never reveal a retained pane until the SwiftUI host has refreshed changed sources.
        guard dataRevision == lastDataRevision, let dailyHost, let weeklyHost,
              showWeekly ? !weeklyDirtyWhileHidden : !dailyDirtyWhileHidden else { return }
        if dailyHost.isHidden != showWeekly { dailyHost.isHidden = showWeekly }
        if weeklyHost.isHidden == showWeekly { weeklyHost.isHidden = !showWeekly }
    }

    override func layout() {
        super.layout()
        if let dailyHost, dailyHost.frame != bounds {
            dailyHost.frame = bounds
        }
        if let weeklyHost, weeklyHost.frame != bounds {
            weeklyHost.frame = bounds
        }
    }

    func sync(
        showWeekly: Bool,
        mountDaily: Bool,
        mountWeekly: Bool,
        dataRevision: UInt64,
        colorScheme: ColorScheme,
        model: RecallAppModel,
        bridge: ReviewWorkspaceBridge
    ) {
        let envChanged = appliedColorScheme != colorScheme || appliedModel !== model
        if envChanged {
            appliedColorScheme = colorScheme
            appliedModel = model
        }

        if lastDataRevision != dataRevision {
            if lastDataRevision != nil {
                if dailyHost?.isHidden == true { dailyDirtyWhileHidden = true }
                if weeklyHost?.isHidden == true { weeklyDirtyWhileHidden = true }
            }
            lastDataRevision = dataRevision
        }

        if mountDaily && dailyHost == nil {
            let host = NSHostingView(rootView: makeDailyRoot(revision: dataRevision, colorScheme: colorScheme, model: model, bridge: bridge))
            host.identifier = NSUserInterfaceItemIdentifier("recall.daily-review-pane")
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            host.isHidden = showWeekly
            addSubview(host)
            dailyHost = host
            dailyDirtyWhileHidden = false
        }

        if mountWeekly && weeklyHost == nil {
            let host = NSHostingView(rootView: makeWeeklyRoot(revision: dataRevision, colorScheme: colorScheme, model: model, bridge: bridge))
            host.identifier = NSUserInterfaceItemIdentifier("recall.weekly-review-pane")
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            host.isHidden = !showWeekly
            addSubview(host)
            weeklyHost = host
            weeklyDirtyWhileHidden = false
        }

        if !showWeekly, let existing = dailyHost, (envChanged || dailyDirtyWhileHidden) {
            existing.rootView = makeDailyRoot(revision: dataRevision, colorScheme: colorScheme, model: model, bridge: bridge)
            existing.layoutSubtreeIfNeeded()
            dailyDirtyWhileHidden = false
        }
        if showWeekly, let existing = weeklyHost, (envChanged || weeklyDirtyWhileHidden) {
            existing.rootView = makeWeeklyRoot(revision: dataRevision, colorScheme: colorScheme, model: model, bridge: bridge)
            existing.layoutSubtreeIfNeeded()
            weeklyDirtyWhileHidden = false
        }
        if dailyHost?.isHidden != showWeekly { dailyHost?.isHidden = showWeekly }
        if weeklyHost?.isHidden != !showWeekly { weeklyHost?.isHidden = !showWeekly }
    }

    private func makeDailyRoot(revision: UInt64, colorScheme: ColorScheme, model: RecallAppModel, bridge: ReviewWorkspaceBridge) -> DailyHostedRoot {
        DailyHostedRoot(bridge: bridge, model: model, colorScheme: colorScheme, revision: revision)
    }

    private func makeWeeklyRoot(revision: UInt64, colorScheme: ColorScheme, model: RecallAppModel, bridge: ReviewWorkspaceBridge) -> WeeklyHostedRoot {
        WeeklyHostedRoot(bridge: bridge, model: model, colorScheme: colorScheme, revision: revision)
    }
}

private struct DailyHostedRoot: View {
    @ObservedObject var bridge: ReviewWorkspaceBridge
    let model: RecallAppModel
    let colorScheme: ColorScheme
    let revision: UInt64
    var body: some View {
        let _ = revision
        DailySummariesView(
            embedded: true,
            showsEmbeddedToolbar: false,
            dataRevision: revision,
            externalSelectedID: $bridge.dailySelectedID,
            externalSelectedDate: $bridge.dailySelectedDate,
            externalHasInitialized: $bridge.dailyHasInitializedSelection,
            externalConfirmingRegeneration: $bridge.dailyConfirmingRegeneration
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environmentObject(model)
        .tint(RecallPalette.accent)
        .accentColor(RecallPalette.accent)
        .foregroundStyle(RecallPalette.text)
        .background(RecallPalette.background)
        .environment(\.colorScheme, colorScheme)
    }
}

private struct WeeklyHostedRoot: View {
    @ObservedObject var bridge: ReviewWorkspaceBridge
    let model: RecallAppModel
    let colorScheme: ColorScheme
    let revision: UInt64
    var body: some View {
        let _ = revision
        WeeklyReviewView(
            showsComposer: $bridge.composing,
            activationRevision: bridge.weeklyActivationRevision,
            dataRevision: revision
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environmentObject(model)
        .tint(RecallPalette.accent)
        .accentColor(RecallPalette.accent)
        .foregroundStyle(RecallPalette.text)
        .background(RecallPalette.background)
        .environment(\.colorScheme, colorScheme)
    }
}

/// A native segmented control keeps keyboard navigation and selection in sync with the retained panes.
struct ReviewPeriodPicker: NSViewRepresentable {
    @Binding var isPeriod: Bool
    var revealPreparedPane: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(selection: $isPeriod) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.selectPeriod(_:)))
        control.controlSize = .small
        control.segmentStyle = .rounded
        control.selectedSegmentBezelColor = NSColor(RecallPalette.accent)
        control.setWidth(64, forSegment: 0)
        control.setWidth(64, forSegment: 1)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $isPeriod
        context.coordinator.revealPreparedPane = revealPreparedPane
        let day = RecallLocalization.both("按天", "Daily")
        let week = RecallLocalization.both("按周", "Weekly")
        if control.label(forSegment: 0) != day { control.setLabel(day, forSegment: 0) }
        if control.label(forSegment: 1) != week { control.setLabel(week, forSegment: 1) }
        control.setAccessibilityLabel(RecallLocalization.both("回顾范围", "Review range"))
        let segment = isPeriod ? 1 : 0
        if control.selectedSegment != segment { control.selectedSegment = segment }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<Bool>
        var revealPreparedPane: ((Bool) -> Void)?
        init(selection: Binding<Bool>) { self.selection = selection }

        @objc func selectPeriod(_ sender: NSSegmentedControl) {
            let isWeekly = sender.selectedSegment == 1
            guard selection.wrappedValue != isWeekly else { return }
            revealPreparedPane?(isWeekly)
            selection.wrappedValue = isWeekly
        }
    }
}
