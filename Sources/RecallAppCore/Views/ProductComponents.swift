import AppKit
import SwiftUI
import RecallKit

/// Semantic status tone shared across Memory, Today, and Reminders.
enum RecallStatusTone {
    case accent
    case warning
    case neutral
    case danger

    @MainActor
    var foreground: Color {
        switch self {
        case .accent: RecallPalette.accent
        case .warning: RecallPalette.warning
        case .neutral: RecallPalette.secondary
        case .danger: RecallPalette.danger
        }
    }

    @MainActor
    var background: Color {
        switch self {
        case .accent: RecallPalette.accent.opacity(0.12)
        case .warning: RecallPalette.warning.opacity(0.14)
        case .neutral: RecallPalette.border.opacity(0.45)
        case .danger: RecallPalette.danger.opacity(0.14)
        }
    }
}

/// Four display steps plus two supporting sizes. Use these instead of ad-hoc
/// `.system(size:)` literals so page, section and body text stay in scale.
enum RecallTypography {
    static let page = Font.system(size: 24, weight: .semibold)
    static let section = Font.system(size: 20, weight: .semibold)
    static let title = Font.system(size: 17, weight: .semibold)
    static let body = Font.system(size: 15)
    static let caption = Font.system(size: 13)
    static let annotation = Font.system(size: 12)
}

struct RecallFilterChip: View {
    let title: String
    let selected: Bool
    var capsule = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(RecallLocalization.text(title))
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .padding(.horizontal, capsule ? 10 : 11)
                .padding(.vertical, capsule ? 5 : 7)
                .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
                .background {
                    if capsule {
                        Capsule().fill(selected ? RecallPalette.selected : RecallPalette.border.opacity(0.32))
                    } else {
                        RoundedRectangle(cornerRadius: 8).fill(selected ? RecallPalette.selected : RecallPalette.border.opacity(0.28))
                    }
                }
                .overlay {
                    if capsule && selected {
                        Capsule().stroke(RecallPalette.accent.opacity(0.35), lineWidth: 1)
                    }
                }
        }.buttonStyle(.plain).focusEffectDisabled(false).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RecallStatusBadge: View {
    let title: String
    let tone: RecallStatusTone
    var compact = false
    var icon: String? = nil

    init(title: String, warning: Bool = false, icon: String? = nil) {
        self.title = title
        self.tone = warning ? .warning : .accent
        self.compact = false
        self.icon = icon
    }

    init(title: String, tone: RecallStatusTone, compact: Bool = false, icon: String? = nil) {
        self.title = title
        self.tone = tone
        self.compact = compact
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(RecallLocalization.text(title))
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, compact ? 7 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .foregroundStyle(tone.foreground)
        .background(tone.background, in: Capsule())
        .overlay {
            if tone == .warning || tone == .danger {
                Capsule().strokeBorder(tone.foreground.opacity(0.32), lineWidth: 1)
            }
        }
        .fixedSize()
    }
}

/// Weakened tonal button style (soft tinted background + accent foreground) for persistent
/// non-primary actions like "记下进展" so at most one solid primary button owns page focus.
struct RecallTonalButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(RecallPalette.accent)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                (configuration.isPressed || isHovered
                    ? RecallPalette.accent.opacity(0.16)
                    : RecallPalette.selected),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        RecallPalette.accent.opacity(isHovered ? 0.45 : 0.25),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
            .focusEffectDisabled(false)
    }
}

/// Unified expand/collapse toggle used across Today sections (extra queue items, handled/paused,
/// overflow checks/commitments, and extra context) so every disclosure has one predictable visual grammar.
struct RecallExpandToggle: View {
    let title: String
    var subtitle: String? = nil
    let isExpanded: Bool
    var prominentSurface: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(RecallPalette.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isHovered ? RecallPalette.text : RecallPalette.secondary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty, !isExpanded {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, prominentSurface ? 12 : 8)
            .padding(.vertical, prominentSurface ? 10 : 6)
            .background(
                RoundedRectangle(cornerRadius: prominentSurface ? 10 : 7, style: .continuous)
                    .fill(prominentSurface
                          ? (isHovered ? RecallPalette.selected : RecallPalette.surface)
                          : (isHovered ? RecallPalette.selected.opacity(0.75) : Color.clear))
            )
            .overlay {
                if prominentSurface {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isHovered ? RecallPalette.accent.opacity(0.35) : RecallPalette.border, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: prominentSurface ? 10 : 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(false)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? RecallLocalization.both("已展开", "Expanded") : RecallLocalization.both("已收起", "Collapsed"))
    }
}

/// Reusable pull-down menu trigger with explicit RecallPalette styling.
/// Avoids macOS default bezeled Menu rendering dark text on dark surfaces in Dark Mode.
struct RecallActionMenu<Content: View>: View {
    enum Size {
        case small
        case regular

        var font: Font {
            switch self {
            case .small: .system(size: 12, weight: .medium)
            case .regular: .system(size: 12.5, weight: .medium)
            }
        }

        var chevronSize: CGFloat {
            switch self {
            case .small: 8.5
            case .regular: 9
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .small: 10
            case .regular: 11
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .small: 4.5
            case .regular: 5.5
            }
        }
    }

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    let title: String
    var size: Size = .regular
    var subtle: Bool = false
    var textOnly: Bool = false
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        size: Size = .regular,
        subtle: Bool = false,
        textOnly: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.size = size
        self.subtle = subtle
        self.textOnly = textOnly
        self.content = content
    }

    private var foreground: Color {
        if textOnly || subtle {
            return isHovered ? RecallPalette.text : RecallPalette.secondary
        }
        return RecallPalette.text
    }

    private var fill: Color {
        if textOnly {
            return isHovered ? RecallPalette.selected : Color.clear
        }
        if subtle {
            return isHovered ? RecallPalette.border.opacity(0.55) : RecallPalette.border.opacity(0.28)
        }
        return isHovered ? RecallPalette.border.opacity(0.65) : RecallPalette.border.opacity(0.42)
    }

    private var stroke: Color {
        if textOnly {
            return Color.clear
        }
        if isHovered {
            return RecallPalette.accent.opacity(0.45)
        }
        return RecallPalette.border.opacity(subtle ? 0.75 : 1)
    }

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: size.chevronSize, weight: .semibold))
                    .foregroundStyle(textOnly || subtle ? foreground : RecallPalette.secondary)
            }
            .font(size.font)
            .foregroundStyle(foreground)
            .padding(.horizontal, textOnly ? 7 : size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .background(fill, in: RoundedRectangle(cornerRadius: textOnly ? 6 : 999, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: textOnly ? 6 : 999, style: .continuous).strokeBorder(stroke, lineWidth: textOnly ? 0 : 1))
            .contentShape(RoundedRectangle(cornerRadius: textOnly ? 6 : 999, style: .continuous))
        }
        // The custom label already draws the one trailing chevron; a plain button style keeps AppKit from adding its own.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .focusEffectDisabled(false)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }
}

/// Consistent `···` overflow menu button sized to pair cleanly with `.controlSize(.small)` buttons.
/// Keeps secondary and destructive actions accessible without cramming miniature pills into compact rows.
struct RecallOverflowMenu<Content: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    let accessibilityLabel: String
    var helpText: String? = nil
    @ViewBuilder let content: () -> Content

    init(
        accessibilityLabel: String = RecallLocalization.both("更多操作", "More actions"),
        helpText: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.helpText = helpText
        self.content = content
    }

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isHovered ? RecallPalette.text : RecallPalette.secondary)
                .frame(width: 28, height: 24)
                .background(
                    isHovered ? RecallPalette.border.opacity(0.55) : RecallPalette.border.opacity(0.32),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        isHovered ? RecallPalette.accent.opacity(0.45) : RecallPalette.border.opacity(0.8),
                        lineWidth: 1
                    )
                )
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .focusEffectDisabled(false)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .help(helpText ?? accessibilityLabel)
    }
}

struct RecallThinScrollerConfigurator: NSViewRepresentable {
    final class Coordinator {
        weak var lastScrollView: NSScrollView?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        .zero
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let scroll = nsView.enclosingScrollView,
           context.coordinator.lastScrollView === scroll,
           scroll.verticalScroller is RecallThinScroller,
           scroll.scrollerStyle == .overlay,
           scroll.autohidesScrollers,
           scroll.hasVerticalScroller {
            return
        }
        DispatchQueue.main.async {
            guard let scroll = nsView.enclosingScrollView else { return }
            context.coordinator.lastScrollView = scroll
            if scroll.scrollerStyle != .overlay {
                scroll.scrollerStyle = .overlay
            }
            if !scroll.autohidesScrollers {
                scroll.autohidesScrollers = true
            }
            if !(scroll.verticalScroller is RecallThinScroller) {
                let scroller = RecallThinScroller()
                scroller.scrollerStyle = .overlay
                scroll.verticalScroller = scroller
            }
            if !scroll.hasVerticalScroller {
                scroll.hasVerticalScroller = true
            }
        }
    }
}

private final class RecallThinScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        6
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob).insetBy(dx: 1, dy: 1)
        guard knob.width > 1, knob.height > 1 else { return }
        NSColor.labelColor.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: knob, xRadius: 3, yRadius: 3).fill()
    }
}

struct RecallListChoice: View {
    struct Status {
        let title: String
        let color: Color

        init(_ title: String, color: Color) {
            self.title = title
            self.color = color
        }
    }

    let title: String
    let detail: String
    let selected: Bool
    var warning: String? = nil
    var isRunning = false
    var isQueued = false
    /// Compact review rows use the same leading selection mark as the topic list.
    var plain = false
    var status: Status? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: plain ? 4 : 7) {
                HStack(spacing: 8) {
                    Text(RecallLocalization.text(title)).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if isRunning {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            RecallStatusBadge(title: RecallLocalization.both("生成中", "Generating"), tone: .accent, compact: true)
                        }
                    } else if isQueued {
                        RecallStatusBadge(title: RecallLocalization.both("排队中", "Queued"), tone: .neutral, compact: true)
                    } else if let warning {
                        RecallStatusBadge(title: warning, warning: true)
                    }
                    if let status {
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            Circle().fill(status.color).frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                            Text(status.title).font(.caption2).lineLimit(1)
                        }
                        .foregroundStyle(status.color).fixedSize()
                    }
                }
                Text(RecallLocalization.text(detail))
                    .font(plain ? RecallTypography.annotation : .caption)
                    .foregroundStyle(RecallPalette.secondary.opacity(plain ? 0.85 : 1))
                    .lineLimit(plain ? 1 : 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, plain ? 10 : 13)
            .padding(.vertical, plain ? 9 : 13)
            .foregroundStyle(plain && selected ? RecallPalette.accent : RecallPalette.text)
            .background(selected ? RecallPalette.selected : (plain ? Color.clear : RecallPalette.surface), in: RoundedRectangle(cornerRadius: plain ? 8 : 12))
            .overlay(alignment: .leading) {
                if plain && selected {
                    Capsule().fill(RecallPalette.accent).frame(width: 3).padding(.vertical, 6)
                } else if !plain {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? RecallPalette.accent : RecallPalette.border)
                }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RecallSwitchRow: View {
    let title: String
    var detail: String = ""
    @Binding var isOn: Bool
    var body: some View {
        SettingsRow(title: RecallLocalization.text(title), detail: detail.isEmpty ? "" : RecallLocalization.text(detail)) {
            Toggle(RecallLocalization.text(title), isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

extension View {
    func recallReviewCardSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        return background(RecallPalette.surface, in: shape)
            .overlay(shape.strokeBorder(RecallPalette.border, lineWidth: 1).allowsHitTesting(false))
    }

    func recallSurface(padding: CGFloat = 20) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
    }
}

struct RecallPageHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) { introduction; Spacer(minLength: 16); actions() }
            VStack(alignment: .leading, spacing: 16) { introduction; actions() }
        }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.background)
    }
    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(RecallLocalization.text(title)).font(RecallTypography.page)
            Text(RecallLocalization.text(subtitle)).font(.subheadline).foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(minWidth: 220, alignment: .leading)
    }
}

struct RecallTaskStatusView: View {
    @EnvironmentObject private var model: RecallAppModel
    let task: RecallTaskStatus
    var cancel: (() -> Void)? = nil
    /// Page banners show one line; the full message and details stay in the task list.
    var compact: Bool = false
    var showDetails: (() -> Void)? = nil
    var body: some View {
        if compact && !task.isRunning { compactBody } else { fullBody }
    }
    private var compactBody: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(task.state == .failed ? RecallPalette.warning : RecallPalette.accent)
            Text(task.phase).font(.callout).lineLimit(1).truncationMode(.tail).help(task.phase)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let showDetails, task.detail?.isEmpty == false {
                Button(RecallLocalization.text("查看详情"), action: showDetails).buttonStyle(.borderless)
            }
            retryButton
        }.padding(.horizontal, 16).padding(.vertical, 10).background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
    }
    @ViewBuilder private var retryButton: some View {
        if model.canRetryTask(task) {
            Button(RecallLocalization.text("重试")) { model.retryTask(task.id) }
                .disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.generatingTopicID != nil)
                .help(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.generatingTopicID != nil
                    ? RecallLocalization.both("另一份回顾正在生成，完成后才能重试。", "Another review is generating. Retry when it finishes.") : "")
        }
    }
    private var fullBody: some View {
        HStack(alignment: .top, spacing: 12) {
            if task.isRunning { ProgressView().controlSize(.small).frame(width: 22, height: 22) }
            else { Image(systemName: symbol).foregroundStyle(task.state == .failed ? RecallPalette.warning : RecallPalette.accent) }
            VStack(alignment: .leading, spacing: 5) {
                Text(task.kind + " · " + task.target).font(.subheadline.weight(.medium))
                Text(task.phase).font(.callout).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
                if task.isRunning {
                    TimelineView(.periodic(from: task.startedAt, by: 1)) { context in
                        let seconds = max(0, Int(context.date.timeIntervalSince(task.startedAt)))
                        Text(RecallLocalization.both("已用时 \(seconds) 秒", "Elapsed \(seconds)s"))
                            .font(.caption.monospacedDigit()).foregroundStyle(RecallPalette.secondary)
                    }
                }
                if let detail = task.detail, !detail.isEmpty {
                    DisclosureGroup(RecallLocalization.text("处理详情")) {
                        Text(RecallLocalization.text(detail)).font(.caption).foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 4)
                    }.font(.caption).foregroundStyle(RecallPalette.secondary)
                }
            }
            Spacer(minLength: 8)
            if task.isRunning, let cancel {
                Button(task.isCancelling ? "取消中…" : "取消", action: cancel).disabled(task.isCancelling)
            }
            retryButton
        }.padding(16).background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
    }
    private var symbol: String {
        switch task.state {
        case .running: "clock"
        case .cancelling: "xmark.circle"
        case .succeeded: "checkmark.circle"
        case .partial: "info.circle"
        case .failed: "exclamationmark.circle"
        case .cancelled: "xmark.circle"
        }
    }
}

struct RecallTaskHistory: View {
    @EnvironmentObject var model: RecallAppModel
    /// A regenerated or deleted result no longer has the saved ID, so the jump would do nothing.
    private func destinationExists(_ target: MemorySearchDestination) -> Bool {
        switch target {
        case .daily(let id): model.state.dailySummaries.contains { $0.id == id }
        case .review(let id): model.state.weeklyReports.contains { $0.id == id }
        default: true
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(RecallLocalization.text("最近的处理结果")).font(.headline)
                Spacer()
                Button(RecallLocalization.text("反馈记录")) { model.showsSummaryFeedbackHistory = true }
            }
            Text(RecallLocalization.text("保留本次打开应用后的任务；切换页面不会中断生成。"))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let message = model.weeklyReviewMessage, !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(RecallPalette.secondary)
                    }
                    if let pending = model.pendingPeriodReview {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pending.template.name + " · " + pending.period.readingLabel).font(.subheadline)
                                Text(RecallLocalization.both("等待每日回顾补齐", "Waiting for daily reviews"))
                                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                            }
                            Spacer()
                            Button(RecallLocalization.both("取消周期回顾", "Cancel period review")) { model.cancelPendingPeriodReview() }
                        }
                    }
                    if !model.queuedWeeklyReviews.isEmpty {
                        HStack {
                            Text(RecallLocalization.both("排队中", "Queued")).font(.subheadline.weight(.semibold))
                            Spacer()
                            Button(RecallLocalization.both("清空排队", "Clear queue")) { model.clearQueuedWeeklyReviews() }
                        }
                        ForEach(model.queuedWeeklyReviews) { request in
                            HStack {
                                Text(request.template.name + " · " + request.period.readingLabel).font(.caption)
                                Spacer()
                                Button(RecallLocalization.text("取消")) { model.cancelQueuedWeeklyReview(versionKey: request.versionKey) }
                            }
                        }
                        Divider()
                    }
                    if model.tasks.isEmpty && model.queuedWeeklyReviews.isEmpty && model.pendingPeriodReview == nil {
                        Text(RecallLocalization.text("暂时没有任务")).foregroundStyle(RecallPalette.secondary)
                    }
                    ForEach(model.tasks) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            if task.isRunning, task.weeklyVersionKey != nil {
                                RecallTaskStatusView(task: task, cancel: model.cancelWeeklyReview)
                            } else {
                                RecallTaskStatusView(task: task)
                            }
                            if let target = task.destination, destinationExists(target) {
                                Button(RecallLocalization.text("查看结果")) { model.destination = target }
                            }
                        }
                    }
                }
            }
        }.padding(20).frame(width: 420, height: 430)
    }
}

struct RecallSourcesView: View {
    @EnvironmentObject var model: RecallAppModel
    @Environment(\.dismiss) var dismiss
    let title: String
    let ids: [UUID]
    var quotes: [String] = []
    var context: String? = nil
    @State private var inspectingCapture: CaptureRecord?
    @State private var pendingExclusion: (source: CaptureRecord, kind: MatterCorrectionKind)?
    @State private var separatingSource: CaptureRecord?
    @State private var locallyHandledIDs: Set<UUID> = []

    private var cleanQuotes: [String] {
        SourceEvidenceExcerpt.cleanQuotes(quotes)
    }

    var body: some View {
        let idSet = Set(ids)
        let excludedByCorrection = Set(
            model.state.matterCorrections
                .filter { $0.kind == .notMine || $0.kind == .inaccurate }
                .flatMap(\.evidenceIDs)
        )
        let sources = model.state.captures
            .filter { idSet.contains($0.id) && !excludedByCorrection.contains($0.id) && !locallyHandledIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
        let matchedContext = context ?? title

        VStack(alignment: .leading, spacing: 0) {
            RecallPageHeader(title: "内容依据", subtitle: title) { Button(RecallLocalization.text("完成")) { dismiss() } }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !cleanQuotes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(RecallLocalization.both("关键依据", "Key quotes"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            ForEach(cleanQuotes, id: \.self) { quote in
                                Text("“\(quote)”")
                                    .font(RecallTypography.body)
                                    .foregroundStyle(RecallPalette.text.opacity(0.92))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RecallPalette.selected.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        if !sources.isEmpty {
                            Text(RecallLocalization.both("关联记录（\(sources.count)）", "Source records (\(sources.count))"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        if sources.isEmpty {
                            Text(RecallLocalization.both(
                                locallyHandledIDs.isEmpty ? "来源已删除或不再可用。" : "这里的来源均已更正或移出。",
                                locallyHandledIDs.isEmpty ? "Sources were deleted or are no longer available." : "All listed sources have been updated or excluded."
                            ))
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        ForEach(sources) { source in
                            SourceEvidenceCard(
                                source: source,
                                quotes: cleanQuotes,
                                context: matchedContext,
                                onInspect: {
                                    inspectingCapture = source
                                },
                                onLocateInTimeline: {
                                    dismiss()
                                    model.destination = .record(source.id)
                                },
                                onSeparate: {
                                    separatingSource = source
                                },
                                onExclude: { kind in
                                    pendingExclusion = (source, kind)
                                }
                            )
                        }
                    }
                }.padding(24)
            }.clipped()
        }
        .frame(minWidth: 620, idealWidth: 740, minHeight: 440, idealHeight: 660)
        .sheet(item: $inspectingCapture) { capture in
            CaptureDetailSheet(capture: capture).environmentObject(model)
        }
        .sheet(item: $separatingSource) { capture in
            SingleSourceSeparateSheet(source: capture) { targetTopic in
                model.correctMatter(MatterCorrection(evidenceIDs: [capture.id], kind: .separate, text: targetTopic))
                locallyHandledIDs.insert(capture.id)
                separatingSource = nil
            }
        }
        .confirmationDialog(
            RecallLocalization.both("确认排除这条来源记录？", "Exclude this source record?"),
            isPresented: Binding(get: { pendingExclusion != nil }, set: { if !$0 { pendingExclusion = nil } }),
            titleVisibility: .visible
        ) {
            Button(RecallLocalization.both("确认排除", "Exclude"), role: .destructive) {
                if let pending = pendingExclusion {
                    model.correctMatter(MatterCorrection(evidenceIDs: [pending.source.id], kind: pending.kind))
                    locallyHandledIDs.insert(pending.source.id)
                }
                pendingExclusion = nil
            }
            Button(RecallLocalization.text("取消"), role: .cancel) { pendingExclusion = nil }
        } message: {
            Text(RecallLocalization.both(
                "该记录将不再用于所有主题、回顾与问一问分析；如只是归错主题，建议改用“另归为一件事”。原始记录仍保留。",
                "This record will be excluded from all topics, reviews, and Ask answers. If it just belongs to another topic, use \"Move to another topic\" instead. The original record is kept."
            ))
        }
    }
}

private struct SingleSourceSeparateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: CaptureRecord
    let onSave: (String) -> Void
    @State private var topicName = ""

    private var trimmedTopic: String {
        topicName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(RecallLocalization.both("将这条来源另归为一件事", "Move this source to another topic"))
                .font(.title3.weight(.semibold))
            Text(RecallLocalization.both(
                "只调整这条记录的归属主题，不会排除原始记录，也不会影响其他主题对该记录的引用。",
                "Only changes which topic this record belongs to. The original record stays kept and usable."
            ))
            .font(.callout)
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)
            TextField(RecallLocalization.both("输入目标主题名称（至少 3 个字）", "Target topic name (at least 3 characters)"), text: $topicName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if trimmedTopic.count >= 3 { onSave(trimmedTopic) }
                }
            HStack {
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }
                Button(RecallLocalization.both("确认归入", "Move")) {
                    onSave(trimmedTopic)
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedTopic.count < 3)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

private struct SourceEvidenceCard: View {
    @EnvironmentObject var model: RecallAppModel
    let source: CaptureRecord
    let quotes: [String]
    let context: String?
    let onInspect: () -> Void
    let onLocateInTimeline: () -> Void
    let onSeparate: () -> Void
    let onExclude: (MatterCorrectionKind) -> Void
    @State private var thumbnail: NSImage?

    private var headerTitle: String {
        let app = source.sourceAppName ?? RecallLocalization.both("记录", "Record")
        let window = source.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !window.isEmpty,
              window != app,
              !LocalSummary.containsSessionPath(window) else {
            return app
        }
        return "\(app) · \(window)"
    }

    var body: some View {
        let excerpt = SourceEvidenceExcerpt.text(for: source, quotes: quotes, context: context)
        let rawText = (source.correctedText ?? source.ocrText).trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScreenshot = source.imageRelativePath != nil

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(headerTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(source.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize()
            }
            HStack(alignment: .top, spacing: 12) {
                if let thumbnail {
                    Button(action: onInspect) {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 108, height: 74)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(RecallPalette.border.opacity(0.6), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(RecallLocalization.both("点击查看原图与完整记录", "Click to view full screenshot and record"))
                    .accessibilityLabel(RecallLocalization.both("查看来源截图", "View source screenshot"))
                }
                Group {
                    if let excerpt {
                        Text(excerpt)
                            .font(RecallTypography.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(RecallLocalization.both(
                            "这条来源没有抽出可核对的正文，可查看原图或展开原始识别文本。",
                            "No checkable excerpt was extracted from this source. Open the screenshot or original text instead."
                        ))
                        .font(RecallTypography.body)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !rawText.isEmpty {
                DisclosureGroup(RecallLocalization.both("原始识别文本", "Original text")) {
                    Text(RecallLocalization.both(
                        "以下是当时保存的识别文本，可能包含界面文字和识别误差。",
                        "Saved recognition text. It can include interface labels and recognition errors."
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    Text(rawText)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            }
            HStack(spacing: 10) {
                Button(
                    RecallLocalization.both(
                        hasScreenshot ? "查看原图与详情" : "查看详情",
                        hasScreenshot ? "View screenshot & details" : "View details"
                    ),
                    action: onInspect
                )
                Button(RecallLocalization.both("去时间线定位", "Locate in timeline"), action: onLocateInTimeline)
                    .buttonStyle(.borderless)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer(minLength: 0)
                RecallActionMenu(RecallLocalization.text("更正这条记录"), size: .small) {
                    Button(RecallLocalization.both("另归为一件事…", "Move to another topic…")) { onSeparate() }
                    Divider()
                    Button(RecallLocalization.text("不是我说的"), role: .destructive) { onExclude(.notMine) }
                    Button(RecallLocalization.text("内容不准确"), role: .destructive) { onExclude(.inaccurate) }
                }
            }
            .font(.callout)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
        .task(id: source.id) {
            guard let path = source.imageRelativePath else { thumbnail = nil; return }
            thumbnail = NSImage(contentsOf: model.storage.screenshotURL(relativePath: path))
        }
    }
}
