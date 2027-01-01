import SwiftUI
import AppKit
import CoreGraphics
import UniformTypeIdentifiers
import RecallKit

struct FirstMomentView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var sample: Bool
    @State private var sampleStep = 0
    @State private var wizardStep = 0
    @State private var source: CaptureRecord?
    @State private var screenGranted = CGPreflightScreenCaptureAccess()
    @State private var initialCaptureCount = 0
    @State private var usingErgonomicShortcuts = GlobalShortcutBinding.load("record", fallback: .record) == .ergonomicRecord
    @State private var localServers: [LocalModelServer] = []
    @State private var scanningLocal = false
    @State private var showsCloudEditor = false
    @State private var enableAutoDailyReview = true
    @State private var enableMeetingBrief = false

    private let records = DemoWorkspace.records()

    init(sampleMode: Bool = false) {
        _sample = State(initialValue: sampleMode)
    }

    private func t(_ zh: String, _ en: String) -> String { RecallLocalization.both(zh, en) }

    private var recordShortcutLabel: String {
        GlobalShortcutBinding.load("record", fallback: .record).label
    }

    private var capturedRealRecord: Bool {
        model.state.captures.count > initialCaptureCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center) {
                HStack(spacing: 10) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(RecallPalette.accent)
                    Text(sample ? t("静态样例 · 不会写入你的记忆", "Sample · Separate from your memory") : t("快速上手 Recall", "Get started with Recall"))
                        .font(.title2.bold())
                }
                Spacer()
                if sample {
                    Button(t("返回激活向导", "Back to setup")) { sample = false }
                        .buttonStyle(.plain)
                        .foregroundStyle(RecallPalette.accent)
                } else {
                    Button(t("先看静态样例", "Try static sample")) { sample = true }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Button(t("完成", "Done")) { finishAndApplyOptions() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if sample {
                sampleContent
            } else {
                stepIndicator
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch wizardStep {
                        case 0: permissionStep
                        case 1: capturePracticeStep
                        default: intelligenceStep
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                wizardFooter
            }
        }
        .padding(28)
        .frame(width: 740, height: 590)
        .background(RecallPalette.background)
        .onAppear {
            initialCaptureCount = model.state.captures.count
            screenGranted = CGPreflightScreenCaptureAccess()
            model.isShowingOnboardingSample = sample
            enableMeetingBrief = model.state.meetingBriefSettings.enabled
        }
        .onChange(of: sample) { _, isSample in
            model.isShowingOnboardingSample = isSample
        }
        .onChange(of: wizardStep) { _, next in
            if next == 0 { screenGranted = CGPreflightScreenCaptureAccess() }
            if next == 2 && localServers.isEmpty && !scanningLocal {
                Task { await scanLocalModels() }
            }
        }
        .onDisappear {
            model.isShowingOnboardingSample = false
        }
        .sheet(item: $source) { record in
            VStack(alignment: .leading, spacing: 16) {
                Text(t("样例 · ", "Sample · ") + (record.windowTitle ?? t("记录", "Record")))
                    .font(.headline)
                ScrollView {
                    Text(record.ocrText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    Button(t("完成", "Done")) { source = nil }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(28)
            .frame(width: 560, height: 360)
        }
        .sheet(isPresented: $showsCloudEditor) {
            ModelConnectionEditorSheet(
                configuration: model.state.llmConfiguration,
                savedKeyExists: model.state.llmConfiguration.hasCredential && !model.state.llmConfiguration.isLocalEndpoint
            ) { configuration, key in
                model.saveModelConnection(
                    configuration: configuration,
                    apiKey: key,
                    excludedBundleIdentifiers: model.state.privacy.excludedBundleIdentifiers,
                    enableDailyAutoReview: enableAutoDailyReview
                )
            }
        }
    }

    // MARK: - 3-Step Real Activation Wizard

    private var stepIndicator: some View {
        let titles = [
            t("1. 权限就绪", "1. Permissions"),
            t("2. 试抓第一条", "2. First capture"),
            t("3. 选择智能模式", "3. AI mode")
        ]
        return HStack(spacing: 10) {
            ForEach(Array(titles.enumerated()), id: \.offset) { idx, title in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { wizardStep = idx }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: stepCompleted(idx) ? "checkmark.circle.fill" : (wizardStep == idx ? "circle.inset.filled" : "circle"))
                            .font(.caption)
                        Text(title)
                            .font(.subheadline.weight(wizardStep == idx ? .semibold : .regular))
                    }
                    .foregroundStyle(wizardStep == idx ? RecallPalette.accent : (stepCompleted(idx) ? RecallPalette.text : RecallPalette.secondary))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(wizardStep == idx ? RecallPalette.selected : RecallPalette.surface, in: Capsule())
                    .overlay(Capsule().stroke(wizardStep == idx ? RecallPalette.accent.opacity(0.4) : RecallPalette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private func stepCompleted(_ idx: Int) -> Bool {
        switch idx {
        case 0: return screenGranted
        case 1: return capturedRealRecord
        default: return model.state.isModelReady
        }
    }

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(t("不连续录屏，不录音。只有在你按下快捷键的那一秒才截一张。", "No continuous recording. No audio. Recall captures one window only when you press the shortcut."))
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: screenGranted ? "checkmark.shield.fill" : "rectangle.dashed.badge.record")
                        .font(.title2)
                        .foregroundStyle(screenGranted ? RecallPalette.accent : RecallPalette.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(screenGranted ? t("屏幕录制权限已就绪", "Screen Recording permission granted") : t("需要授予「屏幕与系统音频录制」权限", "Screen Recording permission needed"))
                            .font(.headline)
                        Text(screenGranted
                             ? t("现在你可以在任意工作窗口按下快捷键保存截图与本机 OCR 文字。", "You can now press the shortcut in any app to save a window snapshot and local OCR.")
                             : t("用于在你触发「记录此刻」时读取当前窗口画面并在本机做中英文 OCR。授权后 macOS 通常需要重启 Recall 生效。", "Used only when you explicitly capture a window for local OCR. macOS usually requires relaunching Recall after granting."))
                            .font(.callout)
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !screenGranted {
                    HStack(spacing: 10) {
                        Button(t("去系统设置允许", "Open System Settings")) {
                            model.requestScreenRecordingAccess()
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button(t("重新检查状态", "Check again")) {
                            screenGranted = CGPreflightScreenCaptureAccess()
                        }
                        .buttonStyle(.bordered)

                        Button(t("授权后重启 Recall", "Relaunch Recall")) {
                            relaunchApplication()
                        }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    }
                }
            }
            .recallSurface()

            Text(t("如果你暂时不想截屏，也可以直接跳过这步，只用文字、剪贴板或导入文件来使用 Recall。", "Prefer text-only for now? Skip this step and use Quick Capture, clipboard, or file import instead."))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
        }
    }

    private var capturePracticeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(t("2 秒肌肉记忆：按一下留现场，再按一下补半句备注", "2-second muscle memory: press once to capture, press again to add a note"))
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("当前「记录此刻」全局快捷键", "Current “Record a moment” shortcut"))
                            .font(.subheadline.weight(.semibold))
                        Text(t("浮窗出现的 6 秒内再按一次，即可直接打字写备注、回车回原窗口，全程不用碰鼠标。", "Press again within 6 seconds while the toast is up to type a quick note and hit Return — hands never leave the keyboard."))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Text(recordShortcutLabel)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(RecallPalette.accent)
                }

                Divider()

                HStack(spacing: 10) {
                    Button(usingErgonomicShortcuts
                           ? t("✓ 正在使用顺手双键（⌃⌥R 等）", "✓ Using ergonomic shortcuts (⌃⌥R)")
                           : t("切换为更顺手的双键（⌃⌥R 等）", "Switch to ergonomic 2-modifier shortcuts (⌃⌥R)")) {
                        usingErgonomicShortcuts.toggle()
                        model.applyShortcutPreset(ergonomic: usingErgonomicShortcuts)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(t("或现在手写第一条记录", "Or write my first record")) {
                        model.finishOnboarding()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            model.showsTextEntry = true
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
            }
            .recallSurface()

            HStack(spacing: 12) {
                Image(systemName: capturedRealRecord ? "checkmark.circle.fill" : "hand.tap")
                    .font(.title3)
                    .foregroundStyle(capturedRealRecord ? RecallPalette.accent : RecallPalette.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(capturedRealRecord
                         ? t("太棒了！你的第一条真实记录已经存入本机时间线与「今天」页。", "Nice! Your first real record is saved locally and visible in Today.")
                         : t("试试切到浏览器或任意工作窗口，按下 \(recordShortcutLabel) 抓一张试试看。", "Try switching to any working window and pressing \(recordShortcutLabel) to capture your first moment."))
                        .font(.callout.weight(capturedRealRecord ? .semibold : .regular))
                        .foregroundStyle(capturedRealRecord ? RecallPalette.accent : RecallPalette.text)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((capturedRealRecord ? RecallPalette.accent : RecallPalette.border).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var intelligenceStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(t("选择如何整理你的记忆（可随时切换或暂停）", "Choose how Recall organizes your memory (switch or pause anytime)"))
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(t("本机 AI 模型（Ollama / LM Studio · 数据完全不出本机）", "On-device AI (Ollama / LM Studio · stays on this Mac)"), systemImage: "desktopcomputer")
                        .font(.headline)
                    Spacer()
                    Button(scanningLocal ? t("查找中…", "Scanning…") : t("重新扫描", "Rescan")) {
                        Task { await scanLocalModels() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(scanningLocal)
                }

                if model.state.llmConfiguration.isLocalEndpoint && model.state.isModelReady {
                    Label(t("已连接本机模型：\(model.state.llmConfiguration.model)（无需云端开关）", "Connected local model: \(model.state.llmConfiguration.model)"), systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                } else if localServers.isEmpty {
                    Text(scanningLocal
                         ? t("正在检测本机 11434 / 1234 端口…", "Checking local ports 11434 / 1234…")
                         : t("未检测到运行中的 Ollama 或 LM Studio。启动后随时可在「设置 → 模型连接」一键接入。", "No running Ollama or LM Studio detected. You can connect one anytime in Settings."))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                } else {
                    ForEach(localServers) { server in
                        HStack {
                            Text(server.name).font(.subheadline.weight(.medium))
                            Spacer()
                            ForEach(server.models.prefix(3), id: \.self) { name in
                                Button(name) {
                                    var next = LLMConfiguration(provider: .openAICompatible, baseURLString: server.baseURL, model: name)
                                    next.maxOutputTokens = model.state.llmConfiguration.maxOutputTokens
                                    model.saveModelConnection(
                                        configuration: next,
                                        apiKey: "",
                                        excludedBundleIdentifiers: model.state.privacy.excludedBundleIdentifiers,
                                        enableDailyAutoReview: enableAutoDailyReview
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .recallSurface()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(t("云端 AI 模型（自备 Key · 仅发脱敏片段）", "Cloud AI (BYOK · minimal redacted text)"), systemImage: "cloud")
                        .font(.subheadline.weight(.semibold))
                    Text(t("支持 OpenAI / Anthropic 兼容接口，截图永远留在本机。", "OpenAI or Anthropic compatible. Screenshots never leave this Mac."))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(model.state.isModelReady && !model.state.llmConfiguration.isLocalEndpoint ? t("已配置 · 修改", "Configured · Edit") : t("配置 API Key…", "Configure API Key…")) {
                    showsCloudEditor = true
                }
                .buttonStyle(.bordered)
            }
            .recallSurface(padding: 14)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(t("连接模型后自动生成每日回顾（隔天打开「今天」直接接续）", "Automatically generate daily reviews once a model is connected"), isOn: $enableAutoDailyReview)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                Toggle(t("开启会前 5 分钟简报（仅只读本机日历，有相关记录时轻提醒）", "Enable 5-minute pre-meeting briefs (read-only calendar, local match only)"), isOn: $enableMeetingBrief)
                    .toggleStyle(.checkbox)
                    .font(.callout)
            }
            .padding(.horizontal, 4)
        }
    }

    private var wizardFooter: some View {
        HStack {
            if wizardStep > 0 {
                Button(t("上一步", "Back")) {
                    withAnimation(.easeInOut(duration: 0.15)) { wizardStep -= 1 }
                }
                .buttonStyle(.bordered)
            } else {
                Text(t("本地优先 · 随时可在设置中暂停或清空", "Local-first · Pause or clear anytime in Settings"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
            Spacer()
            if wizardStep < 2 {
                Button(t("下一步", "Next")) {
                    withAnimation(.easeInOut(duration: 0.15)) { wizardStep += 1 }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button(t("开始使用 Recall", "Start using Recall")) {
                    finishAndApplyOptions()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func finishAndApplyOptions() {
        if enableMeetingBrief != model.state.meetingBriefSettings.enabled {
            model.setMeetingBrief(enabled: enableMeetingBrief, minutesBefore: max(5, model.state.meetingBriefSettings.minutesBefore))
        }
        if enableAutoDailyReview && model.state.isModelReady && !model.state.dailySummarySettings.isEnabled {
            var daily = model.state.dailySummarySettings
            daily.isEnabled = true
            model.updateDailySummarySettings(daily)
        }
        model.isShowingOnboardingSample = false
        model.finishOnboarding()
    }

    @MainActor
    private func scanLocalModels() async {
        scanningLocal = true
        localServers = await LocalModelDiscovery.discover()
        scanningLocal = false
    }

    private func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            model.noticeMessage = t("当前为命令行直接启动，请重新运行 ./scripts/run-app.sh。", "Launched outside a .app bundle; please re-run ./scripts/run-app.sh.")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    // MARK: - Static Sample Mode (Fully Localized)

    private var sampleContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker(t("样例步骤", "Sample step"), selection: $sampleStep) {
                Text(t("1. 记录", "1. Record")).tag(0)
                Text(t("2. 每日回顾", "2. Daily Review")).tag(1)
                Text(t("3. 问一问", "3. Ask")).tag(2)
            }
            .pickerStyle(.segmented)

            Label(t("合成数据与预置结果，不会写入你的真实记忆，也不调用模型。", "Synthetic records and saved sample results — separate from your real memory."), systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if sampleStep == 0 {
                        ForEach(records) { record in
                            Button { source = record } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(record.windowTitle ?? t("记录", "Record")).font(.headline)
                                    Text(record.ocrText).foregroundStyle(RecallPalette.secondary).multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .recallSurface()
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Text(sampleStep == 1 ? DemoWorkspace.review : DemoWorkspace.answer)
                            .font(.system(size: 16))
                            .lineSpacing(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .recallSurface()
                        Text(t("点击查看原始依据", "Open a source"))
                            .font(.headline)
                        ForEach(records) { record in
                            Button((record.sourceAppName ?? "") + " · " + (record.windowTitle ?? "")) { source = record }
                        }
                        if sampleStep == 1 {
                            Label(t("有明确承诺时，你可以一键确认为待办；样例不会创建真实待办。", "A clear commitment can be confirmed as a to-do. This sample never creates a real to-do."), systemImage: "checklist")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                    }
                }
            }

            HStack {
                Button(t("重置样例", "Reset sample")) { sampleStep = 0 }
                Spacer()
                if sampleStep < 2 {
                    Button(t("下一步", "Next")) { sampleStep += 1 }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(t("去开启真实体验", "Start real setup")) { sample = false }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct TextEvidenceEntrySheet: View {
    @EnvironmentObject private var model: RecallAppModel

    var body: some View {
        QuickProgressSheet(draft: QuickProgressDraft(topicTitle: "", lockedTopic: false),
                           recentTopics: model.matterFiles.prefix(5).map(\.title), quick: true) {
            await model.saveManualMatter($0)
        }
    }
}

struct ReferenceRequest: Identifiable {
    let id = UUID()
    var urls: [URL] = []
}

struct ReferenceDraft: Identifiable {
    let id = UUID()
    var text = ""
    var title = ""
    var source = ""
    var author = ""
    var reason = ""
    var topicID: String?
    var hasDate = false
    var date = Date.now
    var warning: String?
    var acceptsPartialText = false
    var failure: String?
    var savedID: UUID?

    var canSave: Bool {
        savedID == nil && (warning == nil || acceptsPartialText) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf8.count <= 250_000 && reason.count <= 500
    }
}

private func refText(_ zh: String, _ en: String) -> String { RecallLocalization.both(zh, en) }

struct ReferenceFields: View {
    @EnvironmentObject private var model: RecallAppModel
    @Binding var draft: ReferenceDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(refText("资料标题（可选）", "Title (optional)"), text: $draft.title)
            TextField(refText("为什么保存这份资料？（可选）", "Why save this? (optional)"), text: $draft.reason)
            if !model.matterFiles.isEmpty {
                Picker(refText("关联主题", "Topic"), selection: $draft.topicID) {
                    Text(refText("不关联", "None")).tag(Optional<String>.none)
                    ForEach(model.matterFiles) { file in Text(file.title).tag(Optional(file.id)) }
                }.frame(maxWidth: 380)
            }
            DisclosureGroup(refText("来源、作者和原始时间", "Source, author and date")) {
                HStack {
                    TextField(refText("来源", "Source"), text: $draft.source)
                    TextField(refText("原作者", "Author"), text: $draft.author)
                }.padding(.top, 6)
                HStack {
                    Toggle(refText("指定时间", "Set date"), isOn: $draft.hasDate)
                    if draft.hasDate {
                        DatePicker(refText("原始时间", "Original date"), selection: $draft.date).labelsHidden()
                    }
                    Spacer()
                }
            }
            Text(refText("按外部资料保存，文中的承诺不会自动算到你名下。", "Saved as reference material. Commitments in it are not attributed to you."))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
        }.textFieldStyle(.roundedBorder)
    }
}

struct ReferenceImportSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let request: ReferenceRequest
    @State private var drafts = [ReferenceDraft()]
    @State private var selected = 0
    @State private var busy = false
    @State private var progress: String?
    @State private var message: String?
    @State private var reading: Task<Void, Never>?
    @State private var opened: CaptureRecord?
    @State private var started = false
    @State private var confirmDiscard = false
    @FocusState private var editing: Bool

    private var ready: Int { drafts.lazy.filter(\.canSave).count }
    private var saved: Int { drafts.lazy.filter { $0.savedID != nil }.count }
    private var empty: Bool {
        guard drafts.count == 1, let item = drafts.first else { return false }
        return item.text.isEmpty && item.title.isEmpty && item.reason.isEmpty && item.source.isEmpty
            && item.author.isEmpty && item.topicID == nil && !item.hasDate && item.failure == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(refText("添加资料", "Add reference")).font(.title2.bold())
                Spacer()
                Button(refText("粘贴文字", "Paste text")) { paste() }
                Button(refText("选择文件…", "Choose files…")) { chooseFiles() }
            }.disabled(busy || reading != nil)
            Text(refText("支持图片、PDF、TXT 和 Markdown。仅保存预览中的文字，不复制原文件。", "Images, PDF, TXT and Markdown. Only previewed text is saved, not the original files."))
                .foregroundStyle(RecallPalette.secondary).font(.callout)
            if let progress {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout)
                    if reading != nil {
                        Button(refText("停止读取", "Stop reading")) { reading?.cancel() }
                    }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(RecallPalette.warning) }
            if drafts.count > 1 { selection }
            if drafts.indices.contains(selected) {
                let id = drafts[selected].id
                preview(binding(for: id)).id(id)
            }
            Divider()
            HStack {
                Text(refText("已保存 \(saved) / \(drafts.count)", "Saved \(saved) of \(drafts.count)"))
                    .foregroundStyle(RecallPalette.secondary).font(.callout)
                Spacer()
                Button(saved == drafts.count ? refText("完成", "Done") : refText("关闭", "Close")) {
                    if drafts.contains(where: { $0.savedID == nil && !$0.text.isEmpty }) {
                        confirmDiscard = true
                    } else {
                        reading?.cancel()
                        dismiss()
                    }
                }.keyboardShortcut(.cancelAction).disabled(busy)
                if saved < drafts.count {
                    Button(drafts.count == 1 ? refText("保存资料", "Save reference") : refText("保存可用的 \(ready) 份资料", "Save \(ready) ready items")) {
                        saveReady()
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(busy || reading != nil || ready == 0)
                }
            }
        }
        .padding(22).frame(width: 640)
        .interactiveDismissDisabled(busy || drafts.contains { $0.savedID == nil && !$0.text.isEmpty })
        .confirmationDialog(refText("放弃未保存的资料？", "Discard unsaved references?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(refText("放弃未保存的内容", "Discard unsaved text"), role: .destructive) {
                reading?.cancel()
                dismiss()
            }
            Button(refText("继续编辑", "Keep editing"), role: .cancel) {}
        }
        .onAppear {
            guard !started else { return }
            started = true
            if request.urls.isEmpty { editing = true } else { read(request.urls) }
        }
        .onDisappear { reading?.cancel() }
        .sheet(item: $opened) { CaptureDetailSheet(capture: $0).environmentObject(model) }
    }

    // Bind by identity so removing a preview cannot redirect editor updates to its neighbour.
    private func binding(for id: UUID) -> Binding<ReferenceDraft> {
        Binding(get: { drafts.first { $0.id == id } ?? ReferenceDraft() }, set: { updated in
            if let i = drafts.firstIndex(where: { $0.id == id }), drafts[i].savedID == nil {
                drafts[i] = updated
            }
        })
    }

    private var selection: some View {
        HStack {
            Picker(refText("预览", "Preview"), selection: $selected) {
                ForEach(drafts.indices, id: \.self) { i in
                    let item = drafts[i]
                    let name = item.title.isEmpty ? refText("文字", "Text") : item.title
                    let prefix = item.savedID != nil ? "✓ " : (item.failure == nil && item.warning == nil ? "" : "⚠ ")
                    Text("\(prefix)\(i + 1) · \(name)").tag(i)
                }
            }
            Button(refText("上一份", "Previous")) { selected -= 1 }.disabled(selected == 0)
            Button(refText("下一份", "Next")) { selected += 1 }.disabled(selected + 1 >= drafts.count)
            if drafts[selected].savedID == nil {
                Button(refText("移出", "Remove")) {
                    drafts.remove(at: selected)
                    selected = min(selected, drafts.count - 1)
                }.disabled(busy || reading != nil)
            }
        }
    }

    private func preview(_ item: Binding<ReferenceDraft>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let id = item.wrappedValue.savedID {
                Label(refText("已保存，可在时间线和搜索中找回。", "Saved to Timeline and searchable."), systemImage: "checkmark.circle")
                    .foregroundStyle(RecallPalette.accent)
                Button(refText("查看保存的记录", "View saved record")) { opened = model.liveCapturesByID[id] }
                    .disabled(model.liveCapturesByID[id] == nil)
            } else {
                if let failure = item.wrappedValue.failure {
                    Text(failure).foregroundStyle(RecallPalette.danger).font(.callout)
                }
                if let warning = item.wrappedValue.warning {
                    Text(warning).foregroundStyle(RecallPalette.warning).font(.callout)
                    Toggle(refText("仅保存预览中的部分文字", "Save only the partial text shown"), isOn: item.acceptsPartialText)
                        .toggleStyle(.checkbox)
                }
                TextEditor(text: item.text)
                    .focused($editing).font(.body).scrollContentBackground(.hidden)
                    .frame(height: 145).padding(8)
                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(editing ? RecallPalette.accent : RecallPalette.border))
                    .accessibilityLabel(refText("资料正文，可粘贴或编辑", "Reference text, paste or edit"))
                if item.wrappedValue.text.utf8.count > 250_000 || item.wrappedValue.reason.count > 500 {
                    Text(refText("正文最多 250 KB，备注最多 500 字。", "Maximum 250 KB of text and 500 characters of notes.")).foregroundStyle(RecallPalette.danger)
                }
                ReferenceFields(draft: item)
            }
        }.disabled(busy || reading != nil)
    }

    private func paste() {
        guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
            message = refText("剪贴板里没有文字。", "No text on the clipboard.")
            return
        }
        message = nil
        if drafts[selected].savedID != nil {
            guard drafts.count < 20 else { message = limitMessage; return }
            drafts.append(ReferenceDraft())
            selected = drafts.count - 1
        }
        let separator = drafts[selected].text.isEmpty ? "" : "\n"
        drafts[selected].text += separator + value
        drafts[selected].failure = nil
        editing = true
    }

    private var limitMessage: String { refText("一次最多添加 20 份资料，请分批选择。", "Choose up to 20 items per batch.") }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .pdf, .plainText, .text] + ["md", "markdown", "csv", "log"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { read(panel.urls) }
    }

    private func read(_ urls: [URL]) {
        guard !urls.isEmpty, reading == nil else { return }
        guard urls.count + (empty ? 0 : drafts.count) <= 20 else { message = limitMessage; return }
        message = nil
        reading = Task { @MainActor in
            defer { reading = nil; progress = nil }
            let importer = FileTextImporter()
            for (offset, url) in urls.enumerated() {
                guard !Task.isCancelled else { break }
                progress = refText("正在读取 \(offset + 1)/\(urls.count) · ", "Reading \(offset + 1)/\(urls.count) · ") + url.lastPathComponent
                var draft = ReferenceDraft()
                draft.title = url.lastPathComponent
                draft.source = refText("导入文件", "Imported file")
                do {
                    let result = try await importer.preview(from: url)
                    draft.text = result.text
                    if result.truncated || result.omittedPages > 0 || result.unreadablePages > 0 {
                        draft.warning = result.truncated
                            ? refText("文字过长，预览只包含开头部分。请核对后再保存。", "Only the beginning of the text fits. Review it before saving.")
                            : refText("仅提取了部分文字。未读取 \(result.omittedPages) 页，未识别到文字 \(result.unreadablePages) 页。请核对预览。",
                                                "Partial extraction. \(result.omittedPages) pages skipped, \(result.unreadablePages) without text. Review the preview.")
                    }
                } catch { draft.failure = error.localizedDescription }
                guard !Task.isCancelled else { break }
                if empty { drafts[0] = draft } else { drafts.append(draft) }
                selected = drafts.count - 1
            }
            if Task.isCancelled {
                message = refText("已停止读取。已读取的资料仍可预览和保存。", "Stopped reading. Loaded items are still available.")
            }
            if let i = drafts.firstIndex(where: { $0.savedID == nil && ($0.warning != nil || $0.failure != nil) }) {
                selected = i
            }
        }
    }

    private func saveReady() {
        guard !busy, reading == nil, ready > 0 else { return }
        busy = true
        let indices = drafts.indices.filter { drafts[$0].canSave }
        Task { @MainActor in
            defer { busy = false; progress = nil }
            for (offset, i) in indices.enumerated() {
                progress = refText("正在保存 \(offset + 1)/\(indices.count)", "Saving \(offset + 1)/\(indices.count)")
                do {
                    let record = try await model.saveReference(drafts[i])
                    drafts[i].savedID = record.id
                    drafts[i].failure = nil
                } catch { drafts[i].failure = error.localizedDescription }
            }
            await model.refresh()
            selected = drafts.firstIndex { $0.savedID == nil } ?? 0
        }
    }
}
