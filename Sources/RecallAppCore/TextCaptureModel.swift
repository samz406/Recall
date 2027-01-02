import AppKit
import ApplicationServices
import Foundation
import RecallKit

package struct MenuBarRelatedContext: Equatable {
    package let appName: String
    package let windowTitle: String
    package let records: [CaptureRecord]
}

/// Ways to save something other than a screenshot. Each one is an explicit user action, goes
/// through the same privacy and suppression rules, and can be undone from the feedback panel.
extension RecallAppModel {
    /// Reads the selected text in the front app (or the last external working app when invoked from
    /// Recall's menu bar panel) through Accessibility. Never simulates ⌘C and never reads the clipboard.
    package func saveFrontSelection(targetOverride: CaptureTarget? = nil, backgroundFeedback: Bool = false) {
        guard !isRecording else { return }
        let current = targetOverride ?? CaptureTargetResolver.current()
        let resolved: CaptureTarget? = if let current, current.bundleIdentifier != Bundle.main.bundleIdentifier {
            current
        } else {
            lastExternalTarget
        }
        guard let target = resolved, target.bundleIdentifier != Bundle.main.bundleIdentifier else {
            let msg = RecallLocalization.both("请先切换到要保存文字的应用。", "Switch to the app with the selected text first.")
            if backgroundFeedback { captureFeedback.show(msg, target: nil) }
            else { noticeMessage = msg }
            return
        }
        guard AXIsProcessTrusted() else {
            captureFeedback.show(
                RecallLocalization.both(
                    "保存选中文字需要辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能。也可以用“服务”菜单或剪贴板保存。",
                    "Saving a selection needs Accessibility access (System Settings → Privacy & Security → Accessibility). The Services menu or clipboard also works."
                ),
                target: target
            )
            return
        }
        guard let text = Self.selectedText(processID: target.processID), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            captureFeedback.show(
                RecallLocalization.both(
                    "没有读到选中的文字。部分应用不提供选中内容，可改用“服务”菜单或复制后从菜单栏保存剪贴板。",
                    "No selected text was found. Some apps do not expose it; use the Services menu or save the clipboard instead."
                ),
                target: target
            )
            return
        }
        saveText(text, origin: .selectedText, appName: target.appName, bundleIdentifier: target.bundleIdentifier, target: target)
    }

    /// Saves the current clipboard text. Only on an explicit click; Recall never watches the clipboard.
    package func saveClipboard(backgroundFeedback: Bool = false) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = RecallLocalization.both("剪贴板里没有文字。", "The clipboard has no text.")
            if backgroundFeedback { captureFeedback.show(msg, target: lastExternalTarget) }
            else { noticeMessage = msg }
            return
        }
        let target = lastExternalTarget
        saveText(
            text,
            origin: .selectedText,
            appName: RecallLocalization.both("剪贴板", "Clipboard"),
            bundleIdentifier: "im.recall.clipboard",
            windowTitle: target.map { RecallLocalization.both("复制自 ", "Copied from ") + $0.appName },
            target: target
        )
    }

    /// Text handed over by the macOS Services menu ("Save to Recall").
    func saveServiceText(_ text: String) {
        let target = lastExternalTarget
        saveText(
            text,
            origin: .selectedText,
            appName: target?.appName ?? RecallLocalization.both("服务菜单", "Services"),
            bundleIdentifier: target?.bundleIdentifier ?? "im.recall.service",
            target: target
        )
    }

    func saveReference(_ draft: ReferenceDraft) async throws -> CaptureRecord {
        guard !showsOnboarding, !isRecording else { throw WorkflowError.changed }
        let source = draft.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = draft.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let privacy = PrivacyEngine()
        let label = source.isEmpty ? RecallLocalization.both("导入资料", "Reference") : privacy.redact(source)
        var metadata = TextImportMetadata(source: label, author: author.isEmpty ? nil : privacy.redact(author),
                                          occurredAt: draft.hasDate ? draft.date : nil)
        metadata.topicID = draft.topicID
        return try await pipeline.recordText(
            draft.text, origin: .importedText, sourceAppName: label, sourceBundleIdentifier: "im.recall.file",
            windowTitle: title.isEmpty ? nil : privacy.redact(title), note: draft.reason, metadata: metadata
        )
    }

    private func saveText(_ text: String, origin: CaptureTextOrigin, appName: String?, bundleIdentifier: String?, windowTitle: String? = nil, target: CaptureTarget? = nil) {
        guard !isRecording else { return }
        guard !showsOnboarding else {
            let msg = RecallLocalization.both("请先退出引导或样例，再保存真实记录。", "Finish onboarding before saving a real record.")
            captureFeedback.show(msg, target: target)
            noticeMessage = msg
            return
        }
        isRecording = true
        Task {
            defer { isRecording = false }
            do {
                let record = try await pipeline.recordText(
                    text,
                    origin: origin,
                    sourceAppName: appName,
                    sourceBundleIdentifier: bundleIdentifier,
                    windowTitle: windowTitle,
                    target: target
                )
                await publishSavedCapture()
                recordDiagnostic(.info, source: "TextCapture", message: "文字已保存", metadata: ["characters": "\(record.ocrText.count)"])
                showSavedFeedback(record, target: target)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? RecallLocalization.both("未能保存文字。", "Could not save the text.")
                recordDiagnostic(.warning, source: "TextCapture", message: "文字未保存", metadata: ["error": recallSafeErrorCode(error)])
                captureFeedback.show(message, target: target)
            }
        }
    }

    /// Feedback after any save: what was kept, how much text, plus Undo and pure-keyboard Add note.
    func showSavedFeedback(_ record: CaptureRecord, target: CaptureTarget?, suggestion: ReminderCandidate? = nil) {
        let binding = GlobalShortcutBinding.load("record", fallback: .record)
        let shortcutHint = binding.enabled ? binding.label : nil
        let appLabel = record.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = CapturePresentation(capture: record).title
        let subtitle: String? = {
            if !appLabel.isEmpty && !preview.isEmpty && preview != appLabel {
                return "\(appLabel) · \(preview)"
            }
            return !preview.isEmpty ? preview : (appLabel.isEmpty ? nil : appLabel)
        }()
        captureFeedback.show(
            Self.savedMessage(for: record),
            subtitle: subtitle,
            shortcutHint: shortcutHint,
            target: target,
            reminderTitle: suggestion.map { item in
                if let date = item.dueAt, Calendar.current.isDateInTomorrow(date) {
                    return RecallLocalization.both("设为明天提醒…", "Remind tomorrow…")
                }
                return RecallLocalization.both("设置提醒…", "Set reminder…")
            },
            reviewReminder: suggestion.map { item in
                { [weak self] in
                    guard let self, self.reminderDraft == nil,
                          self.state.captures.contains(where: { $0.id == record.id && $0.ocrText == record.ocrText }) else { return }
                    if self.reminder(for: item.title, sourceIDs: [record.id]) != nil {
                        self.prepareReminder(title: item.title, detail: item.detail, sourceIDs: [record.id])
                    } else {
                        self.reminderDraft = item
                    }
                }
            },
            undo: { [weak self] in self?.deleteCapture(record) },
            addNote: { [weak self] note in self?.setNote(record.id, note: note) }
        )
    }

    static func savedMessage(for record: CaptureRecord) -> String {
        let count = record.ocrText.count
        if count == 0 {
            return record.imageRelativePath == nil
                ? RecallLocalization.both("已保存，但没有识别到文字。", "Saved, but no text was recognized.")
                : RecallLocalization.both("已保存截图，但没有识别到文字。可在详情中查看原图。", "Screenshot saved, but no text was recognized. Open details to see it.")
        }
        let kind = record.imageRelativePath == nil ? RecallLocalization.both("已保存文字", "Text saved") : RecallLocalization.both("已保存截图", "Screenshot saved")
        return kind + RecallLocalization.both("，识别 \(count) 字", " · \(count) characters") + (record.isRedacted ? RecallLocalization.both("（已隐藏敏感内容）", " (sensitive text hidden)") : "")
    }

    func setNote(_ id: UUID, note: String?) {
        Task {
            do {
                try await store.setCaptureNote(id, note: note)
                await refresh()
                if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    noticeMessage = RecallLocalization.both("备注已保存，将参与搜索和今天接续。", "Note saved for search and Today context.")
                }
            } catch {
                recordError(error, source: "Note", message: "保存备注失败")
            }
        }
    }

    /// Pure local read-only lookup for the menu bar flashback banner: finds past records
    /// matching the user's current/last external window without capturing or sending anything.
    package func relatedMemoryContextForLastWindow() -> MenuBarRelatedContext? {
        guard !state.captures.isEmpty else { return nil }
        let current = CaptureTargetResolver.current()
        let external = (current?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : current) ?? lastExternalTarget
        guard let external else { return nil }
        let title = LiveCaptureContextReader.windowTitle(windowID: external.windowID)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }
        let matches = LocalBriefing.related(title: title, bundleIdentifier: external.bundleIdentifier, in: state)
        guard !matches.isEmpty else { return nil }
        return MenuBarRelatedContext(appName: external.appName, windowTitle: title, records: matches)
    }

    package func openRelatedContext(_ context: MenuBarRelatedContext) {
        lastTimeQuery = LastTimeQuery(title: context.windowTitle, appName: context.appName, records: context.records)
        openMainWindow?()
    }

    /// "How did I do this last time": past records related to the front window's title. Read-only.
    package func showLastTime() {
        let target = CaptureTargetResolver.current()
        let external = target?.bundleIdentifier == Bundle.main.bundleIdentifier ? lastExternalTarget : target
        let title = external.flatMap { LiveCaptureContextReader.windowTitle(windowID: $0.windowID) } ?? ""
        guard let external, !title.isEmpty else {
            noticeMessage = RecallLocalization.both("没有读到当前窗口标题，请切换到要查的窗口后再按快捷键。", "No window title found. Switch to the window you want to look up and try again.")
            openMainWindow?(); return
        }
        lastTimeQuery = LastTimeQuery(
            title: title,
            appName: external.appName,
            records: LocalBriefing.related(title: title, bundleIdentifier: external.bundleIdentifier, in: state)
        )
        openMainWindow?()
    }

    private static func selectedText(processID: Int32) -> String? {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused else { return nil }
        let element = focused as! AXUIElement
        // A secure field never exposes its value, but refuse anything that reports the secure role.
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &role)
        if (role as? String) == (kAXSecureTextFieldSubrole as String) { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}

struct LastTimeQuery: Identifiable {
    let id = UUID()
    let title: String
    let appName: String
    let records: [CaptureRecord]
}

/// Receives "Save to Recall" from the macOS Services menu.
@MainActor final class RecallServiceProvider: NSObject {
    weak var model: RecallAppModel?
    @objc func saveToRecall(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            error.pointee = RecallLocalization.both("没有可保存的文字。", "No text to save.") as NSString; return
        }
        guard let model else { error.pointee = RecallLocalization.both("Recall 仍在启动。", "Recall is still starting.") as NSString; return }
        model.saveServiceText(text)
    }
}
