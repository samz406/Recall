import AppKit
import RecallKit
import SwiftUI
import UniformTypeIdentifiers

package extension RecallAppModel {
    func setKeepText(_ id: UUID, enabled: Bool) {
        Task {
            do { try await store.setKeepText(id: id, enabled: enabled); state = await store.snapshot() }
            catch { recordError(error, source: "Retention", message: "保存保留设置失败") }
        }
    }
    func localMaintenance(retry: Bool = false) async {
        do {
            if retry { try await store.retryArchiveBackup() }
            let result = try await store.retryPendingFileCleanup()
            pendingFileCleanupCount = result.pendingCount
            archiveBackupPending = await store.backupPending
            state = await store.snapshot()
        } catch { recordError(error, source: "Data", message: "本地备份或清理未完成，请重试") }
    }
}

struct LocalArchiveSafetyCard: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var backup: ArchiveBackup?
    @State private var working = false
    @State private var exportTask: Task<Void, Never>?
    @State private var isExportingJSON = false
    @State private var exportProgressText: String?
    @State private var lastExportedURL: URL?
    @State private var exportStatusMessage: String?

    var body: some View {
        SettingsCard(
            title: RecallLocalization.both("保存与清理", "Storage & cleanup"),
            subtitle: RecallLocalization.both("普通记录默认保留文字 90 天、截图 7 天。可在记录管理调整期限；重要记录可在详情中设为长期保留文字。", "By default, text is kept for 90 days and screenshots for 7 days. Change periods in Record management, or keep important text indefinitely from record details.")
        ) {
            SettingsStatusRow(
                symbol: "externaldrive.badge.checkmark",
                title: RecallLocalization.both(backup == nil || model.archiveBackupPending ? "自动备份待完成" : "已保存可校验的本地备份", backup == nil || model.archiveBackupPending ? "Local backup pending" : "Verified local backup saved"),
                detail: [backup?.createdAt.formatted(date: .abbreviated, time: .shortened), RecallLocalization.both("仅保留最新副本，不含 API Key；删除后不会保留可恢复的旧版本。", "Only the latest mirror is kept, without API keys. Deleted content is not retained in older restore points.")].compactMap { $0 }.joined(separator: " · "),
                tone: backup == nil || model.archiveBackupPending ? .warning : .normal
            ) {
                HStack(spacing: 8) {
                    if working { ProgressView().controlSize(.small) }
                    Button(RecallLocalization.text("重试")) { Task { await load(retry: true) } }
                        .settingsSecondaryButton()
                        .disabled(working)
                }
            }
            SettingsDivider()
            SettingsRow(
                title: RecallLocalization.both("导出便携 JSON", "Export portable JSON"),
                detail: exportStatusMessage ?? RecallLocalization.both(
                    "仅在点击后显式导出，不包含任何 API Key。导出后的独立文件不在 Recall 的删除追踪范围内，不再需要时请手动删除。",
                    "Runs only when you click Export and never includes API keys. Exported files live outside Recall's deletion tracking; delete them manually when no longer needed."
                )
            ) {
                HStack(spacing: 8) {
                    if isExportingJSON {
                        if let exportProgressText {
                            Text(exportProgressText)
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        Button(RecallLocalization.text("取消")) {
                            exportTask?.cancel()
                        }
                        .settingsSecondaryButton()
                    } else {
                        if let lastExportedURL {
                            Button(RecallLocalization.both("在访达中显示", "Reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([lastExportedURL])
                            }
                            .settingsSecondaryButton()
                        }
                        Button(RecallLocalization.both("导出 JSON…", "Export JSON…")) {
                            beginPortableJSONExport()
                        }
                        .settingsSecondaryButton()
                    }
                }
            }
            if model.pendingFileCleanupCount > 0 {
                SettingsDivider()
                SettingsStatusRow(
                    symbol: "exclamationmark.triangle",
                    title: RecallLocalization.both("仍有 \(model.pendingFileCleanupCount) 项文件清理未完成，将自动重试。", "\(model.pendingFileCleanupCount) file cleanup items remain. Recall will retry automatically."),
                    tone: .warning
                )
            }
        }
        .task { await load() }
        .onDisappear { exportTask?.cancel() }
    }

    @MainActor private func beginPortableJSONExport() {
        guard !isExportingJSON else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "recall-export.json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        isExportingJSON = true
        exportProgressText = RecallLocalization.both("正在导出…", "Exporting…")
        exportStatusMessage = nil
        let storage = model.storage

        exportTask = Task {
            do {
                let report = try await Task.detached(priority: .utility) {
                    try SQLiteArchiveMigration.exportPortableJSON(
                        storage: storage,
                        to: targetURL,
                        includeColdRecognitions: true
                    ) { done, total in
                        Task { @MainActor in
                            exportProgressText = total > 0 ? "\(done)/\(total)" : nil
                        }
                    }
                }.value
                lastExportedURL = report.outputURL
                exportStatusMessage = RecallLocalization.both(
                    "已导出 \(report.captureCount) 条记录至 \(report.outputURL.lastPathComponent)（不含 API Key；请按需自行保管或删除）。",
                    "Exported \(report.captureCount) records to \(report.outputURL.lastPathComponent) without API keys. Manage or delete this file manually."
                )
            } catch is CancellationError {
                exportStatusMessage = RecallLocalization.both("已取消导出，临时文件已清理。", "Export cancelled and temporary files removed.")
            } catch {
                exportStatusMessage = RecallLocalization.both("导出失败，主数据库未受影响：\(error.localizedDescription)", "Export failed without affecting the primary archive: \(error.localizedDescription)")
            }
            isExportingJSON = false
            exportProgressText = nil
            exportTask = nil
        }
    }

    @MainActor private func load(retry: Bool = false) async {
        guard !working else { return }
        working = true
        await model.localMaintenance(retry: retry)
        backup = await model.store.recoveryBackups().first
        working = false
    }
}
