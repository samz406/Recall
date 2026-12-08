import RecallAppCore
import Foundation
import AppKit
import SwiftUI
import RecallKit

extension RecallLayoutPreviews {
    private enum ChatSourceFailure: Error { case failed(String) }
    @MainActor static func verifyChatSources() async throws {
        let records: [CaptureRecord] = (0..<6_351).map { i in
            var row = CaptureRecord(eventTemplate: .manualMoment, sourceAppName: "Synthetic Browser",
                sourceBundleIdentifier: "synthetic.browser", windowTitle: "合成来源标题 \(i)", contentHash: "source-\(i)", ocrText: "原始合成来源 \(i)")
            row.summary = "合成来源标题 \(i)"; return row
        }
        let ids = Array(records.suffix(452).map(\.id)), workspace = ChatSourcesWorkspace()
        var state = RecallState(captures: records)
        workspace.update(state)
        let builds = workspace.buildCount, revision = workspace.revision
        for i in 0..<30 {
            state.messages = [ConversationMessage(role: .user, content: "无关的合成消息 \(i)")]
            workspace.update(state)
            guard workspace.availableIDs(ids) == ids else { throw ChatSourceFailure.failed("重复刷新丢失引用") }
        }
        guard workspace.buildCount == builds, workspace.revision == revision else { throw ChatSourceFailure.failed("无关消息变化重建了来源索引") }
        let correctedID = ids[0], slot = state.captures.firstIndex { $0.id == correctedID }!
        state.captures[slot].correctedText = "用户更正后的来源标题"
        workspace.update(state)
        let updated = try workspace.snapshot().page(citations: ids)
        guard updated.rows.first?.title == "用户更正后的来源标题", workspace.revision != revision else {
            throw ChatSourceFailure.failed("同 ID 更正未失效来源缓存")
        }
        let reviewRevision = workspace.revision
        let reviewTargetID = ids[1]
        let reviewItem = DailySummaryItem(section: .progress, title: "每日回顾事项标题", detail: "详情", evidenceIDs: [reviewTargetID])
        state.dailySummaries = [DailySummary(day: .now, content: "", sourceCaptureIDs: [reviewTargetID], todos: [], generationKind: .cloud, items: [reviewItem])]
        workspace.update(state)
        guard workspace.revision != reviewRevision, workspace.row(for: reviewTargetID, citationNumber: 2)?.title == "每日回顾事项标题" else {
            throw ChatSourceFailure.failed("每日回顾更新未同步刷新来源标题缓存")
        }
        let priorSnapshot = workspace.snapshot()
        state.captures.removeAll { $0.id == correctedID }; workspace.update(state)
        guard workspace.record(id: correctedID) == nil, !workspace.availableIDs(ids).contains(correctedID),
              priorSnapshot.record(id: correctedID) != nil else { throw ChatSourceFailure.failed("删除后仍可通过缓存打开来源") }
        state.privacy.excludedBundleIdentifiers.insert("synthetic.browser"); workspace.update(state)
        guard workspace.availableIDs(ids).isEmpty else { throw ChatSourceFailure.failed("来源设置变化后缓存仍可访问") }

        let firstPhase = ChatThinkingWave.heights(phase: 0), nextPhase = ChatThinkingWave.heights(phase: 0.2)
        guard firstPhase.count == 5, firstPhase != nextPhase,
              (firstPhase + nextPhase).allSatisfy({ $0.isFinite && (4...13).contains($0) }) else { throw ChatSourceFailure.failed("波形不是连续、有界的五段状态") }
        let model = try RecallAppModel(previewState: RecallState())
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        model.state = RecallState(captures: Array(records.suffix(452)))
        if let validURL = URL(string: EvidenceLinkRouter.link(ids[1])) {
            model.openChatCitationURL(validURL)
            guard model.sourceToOpen?.id == ids[1] else { throw ChatSourceFailure.failed("点击正文引用链接未打开对应来源详情") }
        }
        model.sourceToOpen = nil
        if let missingURL = URL(string: EvidenceLinkRouter.link(UUID())) {
            model.openChatCitationURL(missingURL)
            guard model.sourceToOpen == nil, model.noticeMessage?.contains("已删除") == true else {
                throw ChatSourceFailure.failed("点击已删除引用链接未给出轻量提示")
            }
        }
        model.noticeMessage = nil
        let host = NSHostingView(rootView: ChatSourcesPopover(workspace: model.chatSources, citations: ids, onOpen: { _ in })
            .environmentObject(model).recallColors().frame(width: 430, height: 470))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 470), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let start = Date.now
        window.contentView = host; window.makeKeyAndOrderFront(nil); host.layoutSubtreeIfNeeded()
        let firstFrame = Int(Date.now.timeIntervalSince(start) * 1000)
        try await Task.sleep(for: .milliseconds(120)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        guard host.bitmapImageRepForCachingDisplay(in: host.bounds) != nil else { throw ChatSourceFailure.failed("来源弹层未能显示") }
        model.isThinking = true; model.stopChat()
        guard !model.isThinking else { throw ChatSourceFailure.failed("取消回答仍保留忙碌状态") }
        model.state.messages = [ConversationMessage(role: .user, content: "测试流式中断保留")]
        model.isThinking = true
        model.typingMessageContent = "已生成的前半段内容"
        model.stopChat()
        guard !model.isThinking,
              model.typingMessageContent.isEmpty,
              model.state.messages.last?.role == .assistant,
              model.state.messages.last?.content.contains("已生成的前半段内容") == true else {
            throw ChatSourceFailure.failed("停止流式回答未保留已输出正文")
        }
        model.state.messages = []
        try await verifyChatCommandMenuBounds(model: model)
        print("PASS: native chat-source cache reuse, same-ID correction, deletion/privacy invalidation, waveform, slash-command menu bounds and 452-source popover; first synthetic frame \(firstFrame) ms")
    }

    @MainActor private static func verifyChatCommandMenuBounds(model: RecallAppModel) async throws {
        final class Box { var frames: [ChatCommand: CGRect] = [:] }
        let box = Box()
        let viewport = NSSize(width: 760, height: 680)
        let host = NSHostingView(
            rootView: RecallRootView.previewPage("chat-commands")
                .onPreferenceChange(ChatCommandFramesKey.self) { frames in
                    Task { @MainActor in box.frames = frames }
                }
                .environmentObject(model)
                .recallColors()
                .frame(width: viewport.width, height: viewport.height)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()

        func findTextView(_ view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView { return textView }
            for subview in view.subviews {
                if let found = findTextView(subview) { return found }
            }
            return nil
        }
        guard let textView = findTextView(host) else {
            throw ChatSourceFailure.failed("未找到提问输入框视图")
        }
        let tvInHost = textView.convert(textView.bounds, to: host)
        let editorTopY = host.isFlipped ? tvInHost.minY : viewport.height - tvInHost.maxY

        var previousMaxY: CGFloat = 0
        for command in ChatCommand.allCases {
            guard let rect = box.frames[command] else {
                throw ChatSourceFailure.failed("命令浮层缺少 \(command.rawValue) 按钮")
            }
            guard rect.height >= 40,
                  rect.minY >= 0,
                  rect.maxY <= editorTopY,
                  rect.maxY <= viewport.height,
                  rect.minY >= previousMaxY - 1 else {
                throw ChatSourceFailure.failed("命令 \(command.rawValue) 位置异常或被截断：rect=\(rect) editorTopY=\(editorTopY) viewport=\(viewport)")
            }
            previousMaxY = rect.maxY
        }
    }
}
