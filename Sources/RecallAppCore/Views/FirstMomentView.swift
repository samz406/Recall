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

/// Unified 5-in-1 Quick Capture composer: replaces having to choose between separate forms for
/// free text, topic progress, backdated entries, thoughts/questions, and imported reference notes.
struct TextEvidenceEntrySheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss

    enum CaptureMode: Int, CaseIterable {
        case noteOrProgress = 0
        case thoughtOrQuestion = 1
        case importedReference = 2
    }

    @State private var mode: CaptureMode = .noteOrProgress
    @State private var text = ""
    @State private var title = ""
    @State private var status: WorkEpisodeStatus = .progressed
    @State private var thoughtIsQuestion = true
    @State private var source = "Plain text"
    @State private var author = ""
    @State private var hasDate = false
    @State private var occurredAt = Date.now
    @State private var meetingID: UUID?
    @State private var importError: String?
    @State private var isSaving = false

    private func t(_ zh: String, _ en: String) -> String { RecallLocalization.both(zh, en) }

    private var recentTopics: [String] {
        Array(
            TopicListPresentation.workspaceBuckets(model.matterFiles, registry: model.state.topicRegistry)
                .active
                .map(\.title)
                .prefix(5)
        )
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !isSaving && !trimmedText.isEmpty && text.utf8.count <= 250_000
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            quickCaptureHeader
            modePicker
            titleSection
            modeSpecificControls
            editorSection
            backdateRow
            privacyFootnote
            if let importError {
                Text(importError).font(.caption).foregroundStyle(RecallPalette.warning)
            }
            footerRow
        }
        .padding(24)
        .frame(width: 680, height: mode == .importedReference ? 640 : 520)
        .background(RecallPalette.background)
    }

    private var quickCaptureHeader: some View {
        HStack {
            Text(t("快速记一句", "Quick capture"))
                .font(.title2.bold())
            Spacer()
            Button(t("取消", "Cancel")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var modePicker: some View {
        Picker(t("记录类型", "Capture type"), selection: $mode) {
            Text(t("随手记 / 进展", "Note / Progress")).tag(CaptureMode.noteOrProgress)
            Text(t("想法 / 问题", "Thought / Question")).tag(CaptureMode.thoughtOrQuestion)
            Text(t("资料 / 纪要", "Reference / Notes")).tag(CaptureMode.importedReference)
        }
        .pickerStyle(.segmented)
    }

    private var titlePlaceholder: String {
        switch mode {
        case .noteOrProgress:
            return t("关联主题或标题（选填；填了会串联到对应主题并出现在「今天」）", "Topic or title (optional; links to Topics & Today)")
        case .thoughtOrQuestion:
            return t("相关主题（选填）", "Related topic (optional)")
        case .importedReference:
            return t("资料标题（选填）", "Reference title (optional)")
        }
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(titlePlaceholder, text: $title)
                .textFieldStyle(.roundedBorder)

            if mode != .importedReference && !recentTopics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(recentTopics, id: \.self) { recent in
                            Button(recent) { title = (title == recent) ? "" : recent }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .foregroundStyle(title == recent ? RecallPalette.accent : RecallPalette.secondary)
                                .background(title == recent ? RecallPalette.selected : RecallPalette.border.opacity(0.28), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var modeSpecificControls: some View {
        if mode == .noteOrProgress && !trimmedTitle.isEmpty {
            HStack(spacing: 8) {
                Text(t("状态", "Status"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                ForEach([WorkEpisodeStatus.progressed, .blocked, .completed, .explored], id: \.self) { item in
                    RecallFilterChip(
                        title: item == .explored ? t("仅作记录", "Note only") : item.progressChoiceLabel,
                        selected: status == item
                    ) {
                        status = item
                    }
                }
            }
        } else if mode == .thoughtOrQuestion {
            Picker(t("形态", "Kind"), selection: $thoughtIsQuestion) {
                Text(t("待想的问题（持续追踪）", "Open question")).tag(true)
                Text(t("当下判断 / 观点（日后复盘）", "Judgment / stance")).tag(false)
            }
            .pickerStyle(.segmented)
        } else if mode == .importedReference {
            importFields
        }
    }

    private var editorSection: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RecallPalette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(RecallPalette.border, lineWidth: 1))
                .frame(minHeight: 170)
            if text.isEmpty {
                Text(placeholderText)
                    .font(.system(size: 14))
                    .foregroundStyle(RecallPalette.secondary.opacity(0.7))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var backdateRow: some View {
        if mode != .importedReference {
            HStack(spacing: 12) {
                Toggle(t("补记更早发生的时间", "Backdate occurred time"), isOn: $hasDate)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                if hasDate {
                    DatePicker("", selection: $occurredAt, in: ...Date.now)
                        .labelsHidden()
                }
                Spacer()
            }
        }
    }

    private var privacyFootnote: some View {
        Text(mode == .importedReference
             ? t("导入资料不等于本人承诺。保存后可查看、纠正或删除；不会自动发送给模型。", "Imported material is not your personal commitment. Saving never triggers an automatic model call.")
             : t("仅保存在本机，随时可在时间线追溯或删除。", "Saved locally only; traceable and deletable anytime in Timeline."))
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)
    }

    private var footerRow: some View {
        HStack(spacing: 10) {
            Button(t("贴入剪贴板", "Paste clipboard")) { pasteClipboard() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button(t("导入 .txt / .md", "Import .txt / .md")) { importFile() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Spacer()
            Button(isSaving ? t("正在保存…", "Saving…") : t("保存到记忆", "Save to memory")) { submit() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!canSave)
        }
    }

    private var placeholderText: String {
        switch mode {
        case .noteOrProgress:
            return t("写下刚才推进了什么、答应了什么，或留一句「下一步：…」给下次的自己…", "Jot down what moved forward, a commitment, or “Next step: …” for next time…")
        case .thoughtOrQuestion:
            return t("写下你正在纠结的问题、取舍或当下的判断，未来可随时对照后续事实复盘…", "Write an open question or judgment you want to revisit against future evidence…")
        case .importedReference:
            return t("粘贴会议纪要、文章摘录或他人发来的背景资料…", "Paste meeting notes, excerpts, or reference text…")
        }
    }

    private var importFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(t("来源", "Source"), selection: $source) {
                    ForEach(["Plain text", "Granola", "Otter", "Teams", "Zoom", "Other"], id: \.self) { Text($0) }
                }
                TextField(t("原作者（选填）", "Original author (optional)"), text: $author)
                    .textFieldStyle(.roundedBorder)
            }
            Picker(t("关联会议", "Related meeting"), selection: $meetingID) {
                Text(t("不关联", "None")).tag(Optional<UUID>.none)
                ForEach(model.state.workflow.meetings) { Text($0.title).tag(Optional($0.id)) }
            }
            Toggle(t("指定原始时间", "Set original date"), isOn: $hasDate)
            if hasDate {
                DatePicker(t("原始时间", "Original date"), selection: $occurredAt)
            }
        }
    }

    private func pasteClipboard() {
        guard let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else {
            importError = t("剪贴板里当前没有文字。", "The clipboard currently has no text.")
            return
        }
        importError = nil
        text = text.isEmpty ? clip : (text + "\n" + clip)
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 250_000 else { throw WorkflowError.invalid }
            text = try String(contentsOf: url, encoding: .utf8)
            title = url.deletingPathExtension().lastPathComponent
            mode = .importedReference
            importError = nil
        } catch {
            importError = t("仅支持 250 KB 以内的 UTF-8 文本。", "Choose a UTF-8 text file smaller than 250 KB.")
        }
    }

    private func submit() {
        guard canSave else { return }
        importError = nil
        switch mode {
        case .noteOrProgress:
            if trimmedTitle.count >= 2 && trimmedTitle.count <= 80 {
                isSaving = true
                let note = ManualMatterNote(
                    title: trimmedTitle,
                    detail: trimmedText,
                    status: status,
                    eventAt: hasDate ? occurredAt : .now,
                    nextAction: ManualMatterNote.extractedNextAction(from: trimmedText)
                )
                Task { @MainActor in
                    let ok = await model.saveManualMatter(note)
                    isSaving = false
                    if ok { dismiss() }
                    else { importError = t("保存失败，请检查内容后重试。", "Could not save. Please check the entry and retry.") }
                }
            } else {
                model.saveTextEntry(
                    trimmedText,
                    title: trimmedTitle,
                    imported: false,
                    source: "Plain text",
                    author: "",
                    occurredAt: hasDate ? occurredAt : nil,
                    meetingID: nil
                )
            }
        case .thoughtOrQuestion:
            isSaving = true
            let input = CognitionThoughtInput(
                mode: thoughtIsQuestion ? .openQuestion : .thoughtOrStance,
                text: trimmedText,
                topicTitle: trimmedTitle.isEmpty ? nil : trimmedTitle
            )
            Task { @MainActor in
                let ok = await model.submitCognitionThought(input)
                isSaving = false
                if ok { dismiss() }
                else { importError = t("保存想法失败，请重试。", "Could not save this thought. Please retry.") }
            }
        case .importedReference:
            model.saveTextEntry(
                trimmedText,
                title: trimmedTitle,
                imported: true,
                source: source,
                author: author,
                occurredAt: hasDate ? occurredAt : nil,
                meetingID: meetingID
            )
        }
    }
}
