import RecallAppCore
import Foundation
import RecallKit

extension RecallLayoutPreviews {
    static let personaQuote = "我目前主要负责清结算后端重构与本地记忆工具开发。"

    static func personaFixtureState(seeded: Bool = false) -> RecallState {
        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        state.llmConfiguration = LLMConfiguration(provider: .openAICompatible, baseURLString: "https://synthetic.invalid/v1", model: "synthetic")
        state.llmConfiguration.credentialReference = UUID().uuidString
        let day = Calendar.current.startOfDay(for: .now).addingTimeInterval(-86_400)
        let record = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: day,
            sourceAppName: "Synthetic Notes",
            contentHash: "synthetic-about-me-0",
            ocrText: personaQuote,
            textOrigin: .userInput
        )
        var summary = DailySummary(day: day, content: "合成回顾", sourceCaptureIDs: [record.id], todos: [], generationKind: .cloud)
        summary.ledger = [
            DailyMatterLedgerEntry(
                topic: "个人职责梳理",
                kind: .preference,
                status: "completed",
                section: "insights",
                title: "我主要负责清结算后端重构与本地记忆工具开发",
                detail: personaQuote,
                ownedByUser: true,
                quotes: [DailyLedgerQuote(text: personaQuote, sourceIDs: [record.id], speaker: "user")],
                evidenceIDs: [record.id],
                occurredAt: day
            )
        ]
        state.captures = [record]
        state.dailySummaries = [summary]
        state.memoryKnowledge = MemoryKnowledgeEngine().reconcile(state, force: true)
        return state
    }

    @MainActor static func verifyPersonaProfileActions() async throws {
        enum Failure: Error { case failed(String) }
        let model = try RecallAppModel(previewState: personaFixtureState())
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }

        // 1. Background 30s persona polling stays disabled
        model.refreshPersonaProfileIfNeeded()
        guard !model.isRefreshingPersonaProfile, PersonaPersonalization.text(in: model.state).isEmpty else {
            throw Failure.failed("已下线的后台性格轮询仍在运行或注入")
        }

        // 2. Structured ResponseStylePreferences apply and respect pause switch
        model.updateResponsePreferences(ResponseStylePreferences(length: .concise, conclusionFirst: true, includeVerifiableSources: true, tone: .direct))
        for _ in 0..<200 {
            if !model.state.memoryKnowledgeSettings.effectiveResponsePreferences.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let resolved = PersonalMemoryContext.resolve(in: model.state, question: "下一步怎么安排")
        guard resolved.text.contains("先给结论"), resolved.appliedStyleBadges.count >= 3 else {
            throw Failure.failed("结构化回答偏好未生效或缺少展示标签")
        }

        // 3. Candidate confirmation & near-duplicate consolidation
        let portrait = AboutMePortraitEngine.build(in: model.state)
        guard let candidate = portrait.candidates.first else {
            throw Failure.failed("每日回顾中的有效个人背景未生成待确认候选")
        }
        _ = await model.updatePersonaProfile(.confirmCandidate(candidate, nil))
        guard model.state.memoryKnowledge.claims.contains(where: { $0.explicit && $0.usable() }) else {
            throw Failure.failed("待确认候选一键记住未生效")
        }

        _ = await model.saveMemoryAgreement(content: "所以，以后回答时先给结论，少铺垫，篇幅精简。", scope: .global)
        _ = await model.saveMemoryAgreement(content: "以后回答时先给结论，少铺垫，简幅精简，", scope: .global)
        let matching = model.state.memoryKnowledge.claims.filter {
            $0.explicit && $0.usable() && $0.content.contains("先给结论")
        }
        guard matching.count == 1, !matching[0].content.hasPrefix("所以") else {
            throw Failure.failed("错字/标点近义重复条目未合并或句首连接词未清理")
        }

        // 4. Reject meaningless input ("33333333") & absorb pure style input on UI path
        let invalidSaved = await model.saveMemoryAgreement(content: "33333333", scope: .global, absorbPureStylePreferences: true)
        guard !invalidSaved, model.lastPersonalMemoryValidationMessage != nil else {
            throw Failure.failed("纯数字噪声未被拦截或缺少校验提示")
        }
        model.updateResponsePreferences(ResponseStylePreferences())
        for _ in 0..<200 {
            if model.state.memoryKnowledgeSettings.effectiveResponsePreferences.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let absorbedSaved = await model.saveMemoryAgreement(content: "以后回答时先给结论，语气直接自然", scope: .global, absorbPureStylePreferences: true)
        guard absorbedSaved,
              model.state.memoryKnowledgeSettings.effectiveResponsePreferences.conclusionFirst,
              model.state.memoryKnowledgeSettings.effectiveResponsePreferences.tone == .direct else {
            throw Failure.failed("输入框纯风格表达未能同步开启顶部结构化开关")
        }

        // 5. Clear legacy observations persists across restart
        _ = await model.updatePersonaProfile(.clear)
        let reopened = try FileMemoryStore(storage: model.storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let after = await reopened.snapshot()
        guard after.personaTraitObservations.isEmpty, !after.personaProfileSettings.enabled, after.personaRefreshJobs.isEmpty else {
            throw Failure.failed("清理旧观察状态未持久化")
        }
        print("PASS: native About Me actions: structured preferences, retired background polling, candidate confirmation, typo-tolerant dedupe and clean persistence")
    }
}
