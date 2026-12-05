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
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RecallStatusBadge: View {
    let title: String
    let tone: RecallStatusTone
    var compact = false

    init(title: String, warning: Bool = false) {
        self.title = title
        self.tone = warning ? .warning : .accent
        self.compact = false
    }

    init(title: String, tone: RecallStatusTone, compact: Bool = false) {
        self.title = title
        self.tone = tone
        self.compact = compact
    }

    var body: some View {
        Text(RecallLocalization.text(title))
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, compact ? 7 : 8)
            .padding(.vertical, compact ? 2 : 3)
            .foregroundStyle(tone.foreground)
            .background(tone.background, in: Capsule())
    }
}

struct RecallThinScrollerConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let scroll = nsView.enclosingScrollView else { return }
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            if !(scroll.verticalScroller is RecallThinScroller) {
                let scroller = RecallThinScroller()
                scroller.scrollerStyle = .overlay
                scroll.verticalScroller = scroller
            }
            scroll.hasVerticalScroller = true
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
    let title: String
    let detail: String
    let selected: Bool
    var warning: String? = nil
    var isRunning = false
    var isQueued = false
    /// `plain` drops the border and summary line on unselected rows, so a long
    /// list reads as text instead of a wall of boxes. Selection stays visible.
    var plain = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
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
                }
                Text(RecallLocalization.text(detail))
                    .font(plain ? RecallTypography.annotation : .caption)
                    .foregroundStyle(RecallPalette.secondary.opacity(plain ? 0.85 : 1))
                    .lineLimit(plain ? 1 : 2)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .foregroundStyle(RecallPalette.text)
                .background(selected ? RecallPalette.selected.opacity(0.7) : (plain ? Color.clear : RecallPalette.surface), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? RecallPalette.accent : (plain ? Color.clear : RecallPalette.border), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 12))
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
                    if model.tasks.isEmpty { Text(RecallLocalization.text("暂时没有任务")).foregroundStyle(RecallPalette.secondary) }
                    ForEach(model.tasks) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            RecallTaskStatusView(task: task)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecallPageHeader(title: "内容依据", subtitle: title) { Button(RecallLocalization.text("完成")) { dismiss() } }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    let sources = model.state.captures.filter { ids.contains($0.id) }
                    if sources.isEmpty { Text(RecallLocalization.text("来源已删除或不再可用。")) }
                    ForEach(sources) { source in
                        SourceEvidenceCard(source: source) {
                            dismiss()
                            model.destination = .record(source.id)
                        } onCorrect: { kind in
                            model.correctMatter(MatterCorrection(evidenceIDs: [source.id], kind: kind))
                            dismiss()
                        }
                    }
                }.padding(24)
            }.clipped()
        }.frame(minWidth: 600, idealWidth: 720, minHeight: 430, idealHeight: 650)
    }
}

private struct SourceEvidenceCard: View {
    @EnvironmentObject var model: RecallAppModel
    let source: CaptureRecord
    let onOpen: () -> Void
    let onCorrect: (MatterCorrectionKind) -> Void
    @State private var thumbnail: NSImage?

    var body: some View {
        let excerpt = SourceEvidenceExcerpt.text(for: source)
        VStack(alignment: .leading, spacing: 10) {
            Text((source.sourceAppName ?? "记录") + " · " + source.createdAt.formatted())
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            HStack(alignment: .top, spacing: 12) {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 88, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(RecallLocalization.both("来源截图", "Source screenshot"))
                }
                Group {
                    if let excerpt {
                        Text(excerpt)
                            .font(RecallTypography.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(RecallLocalization.both(
                            "这条来源没有抽出可核对的正文。",
                            "Nothing in this source could be checked against the point."
                        ))
                        .font(RecallTypography.body)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !source.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DisclosureGroup(RecallLocalization.both("原始记录", "Original text")) {
                    Text(RecallLocalization.both(
                        "以下是当时保存的识别文本，可能包含界面文字和识别误差。",
                        "Saved recognition text. It can include interface labels and recognition errors."
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    Text(source.ocrText)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            }
            HStack {
                Button(RecallLocalization.both("打开这条记忆", "Open this memory"), action: onOpen)
                Menu(RecallLocalization.text("更正这条记录")) {
                    Button(RecallLocalization.text("不是我说的")) { onCorrect(.notMine) }
                    Button(RecallLocalization.text("内容不准确")) { onCorrect(.inaccurate) }
                }
            }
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
