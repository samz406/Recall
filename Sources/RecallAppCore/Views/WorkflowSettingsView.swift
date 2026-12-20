import SwiftUI
import AppKit
import Carbon
import UniformTypeIdentifiers
import RecallKit

private func w(_ chinese: String, _ english: String) -> String { RecallLocalization.both(chinese, english) }

struct WorkflowSettingsView: View {
    @EnvironmentObject private var model: RecallAppModel
    @AppStorage(RecallLocalization.languageKey) private var language = "system"
    @AppStorage(RecallLocalization.outputKey) private var outputLanguage = "system"
    @State private var recordShortcut = GlobalShortcutBinding.load("record", fallback: .record)
    @State private var askShortcut = GlobalShortcutBinding.load("ask", fallback: .ask)
    @State private var selectionShortcut = GlobalShortcutBinding.load("saveSelection", fallback: .saveSelection)
    @State private var searchShortcut = GlobalShortcutBinding.load("search", fallback: .search)
    @State private var lastTimeShortcut = GlobalShortcutBinding.load("lastTime", fallback: .lastTime)
    @State private var identityCapture: UUID?
    @State private var sender = ""
    @FocusState private var senderFocused: Bool
    @State private var showsAdvanced = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let warning = model.credentialMaintenanceWarning {
                SettingsCard(title: w("凭据维护", "Credential maintenance")) {
                    SettingsCallout(text: warning)
                    Button(w("重试凭据迁移与备份清理", "Retry credential migration & cleanup")) {
                        Task { do { try await model.store.retryCredentialMaintenance(); model.credentialMaintenanceWarning = nil; await model.refresh() }
                               catch { model.noticeMessage = error.localizedDescription } }
                    }
                    .settingsSecondaryButton()
                    .padding(.bottom, 8)
                }
            }
            languageSection
            shortcutSection
            DisclosureGroup(isExpanded: $showsAdvanced) {
                identitySection.padding(.top, 8)
            } label: {
                Text(w("聊天身份", "Chat identity"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .settingsSurface()
        }
    }
    private var languageSection: some View {
        SettingsCard(title: w("使用偏好", "Preferences"), subtitle: w("仅影响新生成的内容，原文与历史回顾保持不变。", "Applies to new output. Original quotes and saved reviews stay unchanged.")) {
            SettingsRow(title: w("界面语言", "Interface language")) {
                SettingsChoice(label: w("界面语言", "Interface language"), value: $language, options: AppLanguage.allCases.map(\.rawValue)) { raw in
                    AppLanguage(rawValue: raw)?.label ?? raw
                }
            }
            SettingsDivider()
            SettingsRow(title: w("回顾输出语言", "Review language")) {
                SettingsChoice(label: w("回顾输出语言", "Review language"), value: $outputLanguage, options: ["system", "en", "zh-Hans"]) { raw in
                    switch raw {
                    case "en": "English"
                    case "zh-Hans": "简体中文"
                    default: w("跟随界面", "Follow interface")
                    }
                }
            }
            SettingsDivider()
            SettingsRow(title: w("快速开始", "Start here")) {
                HStack(spacing: 8) {
                    Button(w("快速记一句", "Quick capture")) { model.showsTextEntry = true }.settingsSecondaryButton()
                    Button(w("重新打开上手向导", "Open setup wizard")) { model.showsOnboarding = true }.settingsLinkButton()
                }
            }
        }
    }
    private var shortcutSection: some View {
        let isErgonomic = recordShortcut == .ergonomicRecord
        return SettingsCard(title: w("全局快捷键", "Global shortcuts"), subtitle: w("点击组合后按新组合，至少包含 ⌘ 或 ⌃。记录截图后 6 秒内再按一次「记录此刻」，可直接打字补备注。应用退出后快捷键停止。", "Click a shortcut and press a new combination including ⌘ or ⌃. Press Record again within 6s to type a quick note without touching the mouse.")) {
            SettingsRow(
                title: w("快捷键预设", "Shortcut preset"),
                detail: w("四键组合不易冲突；若觉得单手难按，可一键切换为更顺手的双修饰键（⌃⌥R 等）。", "Switch between classic 3-modifier combos and ergonomic 2-modifier combos (⌃⌥R, etc.).")
            ) {
                HStack(spacing: 8) {
                    Button(w("顺手双键（⌃⌥R）", "Ergonomic (⌃⌥R)")) {
                        model.applyShortcutPreset(ergonomic: true)
                        reloadShortcuts()
                    }
                    .settingsSecondaryButton()
                    .disabled(isErgonomic)
                    Button(w("默认四键（⌃⌥⌘R）", "Classic (⌃⌥⌘R)")) {
                        model.applyShortcutPreset(ergonomic: false)
                        reloadShortcuts()
                    }
                    .settingsLinkButton()
                    .disabled(!isErgonomic)
                }
            }
            SettingsDivider()
            shortcutRow(w("记录此刻", "Record a moment"), binding: $recordShortcut, action: "record")
            SettingsDivider()
            shortcutRow(w("打开问一问", "Open Ask Recall"), binding: $askShortcut, action: "ask")
            SettingsDivider()
            shortcutRow(w("保存选中文字", "Save selected text"), binding: $selectionShortcut, action: "saveSelection")
            SettingsDivider()
            shortcutRow(w("快速搜索", "Quick search"), binding: $searchShortcut, action: "search")
            SettingsDivider()
            shortcutRow(w("我上次怎么做的", "How did I do this last time"), binding: $lastTimeShortcut, action: "lastTime")
            SettingsDivider()
            SettingsStatusRow(
                symbol: model.shortcutsReady ? "checkmark.circle" : "exclamationmark.triangle",
                title: model.shortcutsReady ? w("快捷键已注册", "Shortcuts registered") : w("快捷键未注册或有冲突，请更换组合。", "A shortcut could not be registered. Try another combination."),
                tone: model.shortcutsReady ? .normal : .warning
            )
        }
    }
    private func reloadShortcuts() {
        recordShortcut = GlobalShortcutBinding.load("record", fallback: .record)
        askShortcut = GlobalShortcutBinding.load("ask", fallback: .ask)
        selectionShortcut = GlobalShortcutBinding.load("saveSelection", fallback: .saveSelection)
        searchShortcut = GlobalShortcutBinding.load("search", fallback: .search)
        lastTimeShortcut = GlobalShortcutBinding.load("lastTime", fallback: .lastTime)
    }
    private func shortcutRow(_ title: String, binding: Binding<GlobalShortcutBinding>, action: String) -> some View {
        SettingsRow(title: title) {
            HStack(spacing: 8) {
                ShortcutRecorder(binding: binding, save: { model.saveShortcut($0, action: action) }, editing: { model.setShortcutRecording($0) }).frame(width: 148, height: 32)
                Toggle(title, isOn: binding.enabled).labelsHidden().onChange(of: binding.wrappedValue.enabled) { _, _ in model.saveShortcut(binding.wrappedValue, action: action) }
            }
        }
    }
    private var identityOptions: [UUID?] { [nil] + identitySources.map(\.id) }
    private func identityTitle(_ id: UUID?) -> String {
        guard let id, let record = identitySources.first(where: { $0.id == id }) else { return w("选择已记录的聊天窗口", "Choose a saved chat window") }
        return (record.sourceAppName ?? "App") + " · " + (record.windowTitle ?? "")
    }
    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(w("只对你选择的应用与窗口生效。填写截图中准确的发言者名称；同名或无法定位时保留未知，不把其他人的话当作你的承诺。", "Applies only to the selected app and window. Enter your exact visible sender name. Unclear or ambiguous authors remain unknown."))
                .font(.system(size: 13))
                .foregroundStyle(RecallPalette.secondary)
                .frame(maxWidth: 600, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            SettingsRow(title: w("来源窗口", "Source window")) {
                SettingsChoice(label: w("来源窗口", "Source window"), value: $identityCapture, options: identityOptions, title: identityTitle)
            }
            SettingsDivider()
            SettingsRow(title: w("我的发言者名称", "My sender name")) {
                HStack(spacing: 8) {
                    SettingsTextField(prompt: w("我的发言者名称", "My sender name"), text: $sender, focused: $senderFocused)
                        .frame(width: 220)
                    Button(w("确认身份", "Confirm identity")) { if let id = identityCapture { model.saveIdentity(captureID: id, sender: sender); sender = "" } }
                        .settingsSecondaryButton()
                        .disabled(identityCapture == nil || sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            ForEach(model.state.workflow.identityBindings) { identity in
                SettingsDivider()
                SettingsRow(title: identity.sender, detail: identity.windowTitle) {
                    Button(w("撤销", "Revoke"), role: .destructive) { model.removeIdentity(identity.id) }
                        .settingsDangerButton()
                }
            }
        }
    }
    private var identitySources: [CaptureRecord] {
        var seen = Set<String>()
        return model.state.captures.filter {
            guard $0.windowTitle != nil, $0.sourceBundleIdentifier != nil else { return false }
            let profile = SourceProfile.resolve(app: $0.sourceAppName, bundle: $0.sourceBundleIdentifier, title: $0.windowTitle)
            return [.slack, .teams].contains(profile) && seen.insert(($0.sourceBundleIdentifier ?? "") + "\n" + ($0.windowTitle ?? "")).inserted
        }
    }
}

struct MCPSettingsView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var client = ""
    @State private var from = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
    @State private var through = Date.now
    @State private var reviews = true
    @State private var allowedApp = ""
    @State private var confirmMCP = false
    @State private var confirmRevoke = false
    @State private var mcpClient = MCPClientConfig.Client.claudeDesktop
    @FocusState private var clientNameFocused: Bool

    var body: some View {
        SettingsCard(
            title: w("Agent 只读访问", "Read-only access for agents"),
            subtitle: w("仅开放所选范围的文本，不提供图片、密钥或写入工具。客户端名称只是标签，访问令牌才是授权，请仅交给信任的本机客户端。", "Expose only text within your chosen scope. No images, credentials or write tools. Client names are labels; protect the access token and share it only with a trusted local client.")
        ) {
            SettingsCallout(text: w("Agent 收到文字后可能发给它使用的模型。", "An agent may send that text to the model it uses."))
            if let grant = model.state.workflow.mcpGrant {
                SettingsDivider()
                SettingsStatusRow(symbol: "lock.open", title: grant.clientName, detail: grant.from.formatted() + " — " + grant.through.formatted(), tone: .normal)
                SettingsDivider()
                clientRow
                SettingsDivider()
                SettingsRow(
                    title: w("连接配置", "Connection"),
                    detail: mcpClient.whereToPaste + " " + (MCPClientConfig.bundledCLI() == nil ? w("未在构建目录找到 recall-cli，复制时会请你选择。", "recall-cli was not found in the build directory; you will be asked to choose it.") : w("已自动找到 recall-cli。", "recall-cli was found automatically."))
                ) {
                    HStack(spacing: 8) {
                        Button(w("复制连接配置", "Copy connection config")) { confirmRevoke = false; copyMCP(grant) }
                            .settingsSecondaryButton()
                        Button(confirmRevoke ? w("再点一次确认", "Click again to confirm") : w("撤销访问", "Revoke access"), role: .destructive) {
                            if confirmRevoke { model.revokeMCP(); confirmRevoke = false } else { confirmRevoke = true }
                        }
                        .settingsDangerButton()
                    }
                }
            } else {
                SettingsDivider()
                clientRow
                    .onChange(of: mcpClient) { _, value in if !value.suggestedName.isEmpty { client = value.suggestedName } }
                SettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(w("客户端名称", "Client name")).font(.system(size: 15, weight: .medium)).foregroundStyle(RecallPalette.text)
                    Text(w("须与 MCP clientInfo.name 一致。预填的名称是常见值；若连接被拒绝，以客户端实际报告的名称为准修改。", "Must match MCP clientInfo.name. The prefilled name is a common value. If the connection is refused, change it to the name the client actually reports."))
                        .font(.system(size: 13)).foregroundStyle(RecallPalette.secondary)
                        .frame(maxWidth: 600, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    SettingsTextField(prompt: w("客户端名称", "Client name"), text: $client, focused: $clientNameFocused)
                        .frame(maxWidth: 600)
                }
                .padding(.vertical, 16)
                SettingsDivider()
                CalendarDateTimeField(title: w("从", "From"), date: $from, alignsControl: true)
                SettingsDivider()
                CalendarDateTimeField(title: w("至", "Through"), date: $through, alignsControl: true)
                SettingsDivider()
                SettingsRow(title: w("应用范围", "Application scope")) {
                    SettingsChoice(label: w("应用范围", "Application scope"), value: $allowedApp, options: [""] + apps.map(\.0)) { id in
                        id.isEmpty ? w("全部可用来源", "All eligible sources") : (apps.first { $0.0 == id }?.1 ?? id)
                    }
                }
                SettingsDivider()
                RecallSwitchRow(title: w("允许读取此范围的每日回顾", "Allow daily reviews in this scope"), isOn: $reviews)
                SettingsDivider()
                SettingsRow(title: w("授权此范围", "Authorize this scope")) {
                    Button(w("授权此范围", "Authorize this scope")) { confirmMCP = true }
                        .settingsSecondaryButton()
                        .disabled(client.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || from > through)
                }
            }
        }
        .confirmationDialog(w("允许本机 Agent 读取这些内容？", "Allow a local agent to read this scope?"), isPresented: $confirmMCP, titleVisibility: .visible) {
            Button(w("授权", "Authorize")) { model.setMCP(client: client, from: from, through: through, reviews: reviews, appIdentifiers: allowedApp.isEmpty ? [] : [allowedApp]) }
            Button(w("取消", "Cancel"), role: .cancel) {}
        }
    }
    private var clientRow: some View {
        SettingsRow(title: w("客户端", "Client")) {
            SettingsChoice(label: w("客户端", "Client"), value: $mcpClient, options: MCPClientConfig.Client.allCases) { $0.title }
        }
    }
    private var apps: [(String, String)] {
        var seen = Set<String>()
        return model.state.captures.compactMap { record in
            guard let id = record.sourceBundleIdentifier, seen.insert(id).inserted else { return nil }; return (id, record.sourceAppName ?? id)
        }.sorted { $0.1 < $1.1 }
    }
    /// Finds recall-cli next to the running app (same build products directory); asks only if it is not there.
    private func copyMCP(_ grant: MCPGrant) {
        var executable = MCPClientConfig.bundledCLI()
        if executable == nil {
            let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
            panel.message = w("没有在构建目录找到 recall-cli，请选择你构建的可执行文件", "recall-cli was not found next to the app. Choose your locally built executable")
            guard panel.runModal() == .OK, let url = panel.url, FileManager.default.isExecutableFile(atPath: url.path) else { return }
            executable = url
        }
        guard let executable, let text = MCPClientConfig.json(for: mcpClient, executable: executable, dataDir: model.storage.rootURL, token: grant.token) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        model.noticeMessage = w("已复制 \(mcpClient.title) 的连接配置。其中含访问令牌，只粘贴到你信任的客户端。", "Copied the \(mcpClient.title) config. It contains an access token; paste it only into a client you trust.")
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    @Binding var binding: GlobalShortcutBinding
    let save: (GlobalShortcutBinding) -> Void
    let editing: (Bool) -> Void
    func makeNSView(context: Context) -> ShortcutField { let v = ShortcutField(); updateNSView(v, context: context); return v }
    func updateNSView(_ view: ShortcutField, context: Context) { view.restingTitle = binding.label; if !view.isRecording { view.title = binding.label }; view.changed = { binding = $0; save($0) }; view.editing = editing }
    static func dismantleNSView(_ view: ShortcutField, coordinator: ()) { if view.isRecording { view.editing?(false) } }
}
private final class ShortcutField: NSButton {
    var changed: ((GlobalShortcutBinding) -> Void)?
    var editing: ((Bool) -> Void)?
    var restingTitle = ""
    var isRecording = false
    override var acceptsFirstResponder: Bool { true }
    override init(frame frameRect: NSRect) { super.init(frame: frameRect); bezelStyle = .rounded; target = self; action = #selector(beginRecording) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func beginRecording() { window?.makeFirstResponder(self); isRecording = true; editing?(true); title = "⌘ / ⌃ + …" }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result && isRecording { isRecording = false; title = restingTitle; editing?(false) }
        return result
    }
    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { window?.makeFirstResponder(nil); return }
        guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) else { NSSound.beep(); return }
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        changed?(GlobalShortcutBinding(keyCode: UInt32(event.keyCode), modifiers: modifiers)); window?.makeFirstResponder(nil)
    }
}

struct MeetingMomentsSection: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var meetingTitle = ""
    @State private var meetingToDelete: UUID?
    @FocusState private var titleFocused: Bool
    var body: some View {
        SettingsCard(title: w("会议记录", "Meeting moments"), subtitle: w("只在你点击开始和结束时各记录一帧，不录音、不自动参会。先切到会议窗口，再回到这里。", "Save one frame when you start and one when you finish. No audio or meeting bot. Switch to the meeting window, then return here.")) {
            if let target = model.lastExternalTarget {
                SettingsStatusRow(symbol: "macwindow", title: w("将记录：", "Capture target: ") + target.appName, tone: .normal)
                SettingsDivider()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(w("会议名称", "Meeting title")).font(.system(size: 15, weight: .medium)).foregroundStyle(RecallPalette.text)
                HStack(spacing: 8) {
                    SettingsTextField(prompt: w("会议名称", "Meeting title"), text: $meetingTitle, focused: $titleFocused)
                    Button(w("开始并记录", "Start & save")) { model.startMeeting(meetingTitle); meetingTitle = "" }
                        .settingsSecondaryButton()
                        .disabled(meetingTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.lastExternalTarget == nil || model.state.privacy.screenCapturePaused)
                }
                .frame(maxWidth: 600, alignment: .leading)
            }
            .padding(.vertical, 16)
            ForEach(model.state.workflow.meetings) { meeting in
                SettingsDivider()
                SettingsRow(title: meeting.title, detail: meeting.startedAt.formatted() + (meeting.endedAt == nil ? "" : " · " + w("已结束", "Finished"))) {
                    HStack(spacing: 8) {
                        if meeting.endedAt == nil {
                            Button(w("结束并记录", "Finish & save")) { model.endMeeting(meeting.id) }
                                .settingsSecondaryButton()
                                .disabled(model.lastExternalTarget == nil || model.state.privacy.screenCapturePaused || model.isRecording)
                        }
                        Button(role: .destructive) { meetingToDelete = meeting.id } label: { Image(systemName: "trash") }
                            .settingsDangerButton()
                            .accessibilityLabel(w("删除", "Delete"))
                    }
                }
            }
            SettingsDivider()
            SettingsRow(title: w("会议纪要", "Meeting notes")) {
                Button(w("粘贴或导入纪要", "Paste or import notes")) {
                    if model.showsMeetingPanel { model.showsMeetingPanel = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { model.showsTextEntry = true } }
                    else { model.showsTextEntry = true }
                }
                .settingsLinkButton()
            }
        }
        .confirmationDialog(w("删除这场会议的全部记录和纪要？", "Delete all records and notes for this meeting?"), isPresented: Binding(get: { meetingToDelete != nil }, set: { if !$0 { meetingToDelete = nil } }), titleVisibility: .visible) {
            Button(w("移到最近删除", "Move to Recently Deleted"), role: .destructive) { if let id = meetingToDelete { model.deleteMeeting(id) }; meetingToDelete = nil }
            Button(w("取消", "Cancel"), role: .cancel) { meetingToDelete = nil }
        }
    }

}
struct MeetingMomentsSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            HStack { Text(w("会议记录", "Meeting moments")).font(.title2.bold()); Spacer(); Button(w("完成", "Done")) { dismiss() } }
            ScrollView { MeetingMomentsSection() }
            if let message = model.noticeMessage { Text(message).font(.callout).foregroundStyle(RecallPalette.secondary) }
        }.padding(26).frame(width: 740, height: 650).background(RecallPalette.background)
    }
}
