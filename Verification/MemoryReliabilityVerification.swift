import Foundation
import RecallKit

@MainActor
enum MemoryReliabilityVerification {
    struct Failure: LocalizedError { var errorDescription: String? }
    static func expect(_ value: Bool, _ message: String) throws { if !value { throw Failure(errorDescription: message) } }
    static func storage() throws -> RecallStorage { try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-reliability-" + UUID().uuidString)) }
    static func record(_ text: String, age: TimeInterval = 0) -> CaptureRecord {
        CaptureRecord(eventTemplate: .manualMoment, createdAt: .now.addingTimeInterval(-age), sourceAppName: "Synthetic", sourceBundleIdentifier: "example.reliability", contentHash: UUID().uuidString, ocrText: text, textOrigin: .userInput)
    }
    static func run() async throws {
        try await damagedArchiveRecovery()
        try await deletionNeverResurrects()
        try await cleanupSurvivesRestart()
        try await conflictingWritersDoNotLoseRecords()
        try await pinnedRetention()
        try await groundingMatrix()
        try await verifiedAnswersAndPrivacy()
        print("PASS: 7 memory reliability suites (damage recovery, deletion retry, writer conflict, retention, hostile claims, audit fallback and privacy revocation)")
    }
    static func damagedArchiveRecovery() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage), source = record("Synthetic Atlas release test, not yet deployed")
        try await store.addCapture(source)
        try await store.retryArchiveBackup()
        let backups = ArchiveReliability.backups(storage)
        try expect(backups.count == 1 && backups[0].captureCount == 1, "A valid latest mirror was not created")
        try FileManager.default.removeItem(at: storage.primaryDatabaseURL)
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: storage.primaryDatabaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: side.path) { try? FileManager.default.removeItem(at: side) }
        }
        do { _ = try verificationStore(storage: storage); throw Failure(errorDescription: "Missing primary silently became blank memory") }
        catch ArchiveReliabilityError.missingPrimary {}
        try ArchiveReliability.restore(backups[0], storage: storage)
        do { _ = try ArchiveReliability.decode(Data("{}".utf8)); throw Failure(errorDescription: "Incomplete JSON became blank memory") }
        catch ArchiveReliabilityError.invalidArchive {}
        let damaged = Data("{broken-primary".utf8)
        try damaged.write(to: storage.primaryDatabaseURL, options: .atomic)
        do { _ = try verificationStore(storage: storage); throw Failure(errorDescription: "A corrupt archive was opened as blank memory") }
        catch ArchiveReliabilityError.invalidArchive {}
        try expect(try Data(contentsOf: storage.primaryDatabaseURL) == damaged, "Failed startup overwrote the damaged file")
        try ArchiveReliability.restore(backups[0], storage: storage)
        let recovered = try verificationStore(storage: storage)
        try expect(await recovered.snapshot().captures.map(\.id) == [source.id], "Verified backup did not restore records")
        let isolated = try FileManager.default.contentsOfDirectory(at: storage.rootURL.appendingPathComponent("Damaged Archives"), includingPropertiesForKeys: nil)
        try expect(isolated.contains(where: { (try? Data(contentsOf: $0)) == damaged }), "Damaged bytes were not preserved before recovery")
        let mirror = storage.rootURL.appendingPathComponent("Recovery/" + ArchiveReliability.backups(storage)[0].id)
        try Data("{}".utf8).write(to: mirror)
        try expect(ArchiveReliability.backups(storage).isEmpty, "Checksum-damaged backup was offered for recovery")
        do { _ = try ArchiveReliability.decode(Data("{\"schemaVersion\":999}".utf8)); throw Failure(errorDescription: "Future schema was accepted") }
        catch ArchiveReliabilityError.unsupportedVersion {}
    }
    static func deletionNeverResurrects() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        var source = record("Synthetic private token to delete")
        source.imageRelativePath = try storage.saveScreenshot(Data("synthetic-png".utf8), captureID: source.id)
        try await store.addCapture(source)
        let old = try Data(contentsOf: storage.primaryDatabaseURL)
        let legacy = storage.rootURL.appendingPathComponent("recall-state.backup-synthetic.json")
        try old.write(to: legacy)
        try await store.clearAllMemoryData()
        try expect(!FileManager.default.fileExists(atPath: legacy.path), "Managed legacy backup survived clear-all")
        try expect(!FileManager.default.fileExists(atPath: storage.screenshotURL(relativePath: source.imageRelativePath!).path), "Screenshot survived a successful clear-all")
        let backup = ArchiveReliability.backups(storage)[0]
        try expect(backup.captureCount == 0, "A pre-deletion restore point survived clear-all")
        try Data("broken".utf8).write(to: storage.primaryDatabaseURL)
        try ArchiveReliability.restore(backup, storage: storage)
        let reopened = try verificationStore(storage: storage)
        try expect(await reopened.snapshot().captures.isEmpty, "Recovery resurrected a deleted record")
    }
    static func cleanupSurvivesRestart() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        var source = record("Synthetic cleanup retry")
        source.imageRelativePath = try storage.saveScreenshot(Data("synthetic-png".utf8), captureID: source.id)
        try await store.addCapture(source)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: storage.screenshotsURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage.screenshotsURL.path) }
        try await store.clearAllMemoryData()
        let cleared = await store.snapshot()
        try expect(cleared.captures.isEmpty && !(cleared.pendingFileDeletions ?? []).isEmpty, "Failed file deletion was silently forgotten")
        let reopened = try verificationStore(storage: storage)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage.screenshotsURL.path)
        let retry = try await reopened.retryPendingFileCleanup()
        try expect(retry.pendingCount == 0 && !FileManager.default.fileExists(atPath: storage.screenshotURL(relativePath: source.imageRelativePath!).path), "Durable cleanup queue did not retry after restart")
        let orphan = try storage.saveScreenshot(Data("orphan".utf8), captureID: UUID())
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: storage.screenshotURL(relativePath: orphan).path)
        let inFlight = try storage.saveScreenshot(Data("in-flight".utf8), captureID: UUID())
        try expect(try await reopened.queueOrphanScreenshots() == 1, "Orphan cleanup did not distinguish abandoned and in-flight images")
        _ = try await reopened.retryPendingFileCleanup()
        try expect(!FileManager.default.fileExists(atPath: storage.screenshotURL(relativePath: orphan).path) && FileManager.default.fileExists(atPath: storage.screenshotURL(relativePath: inFlight).path), "Orphan cleanup removed a fresh capture or left abandoned bytes")
    }
    static func conflictingWritersDoNotLoseRecords() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let first = try verificationStore(storage: storage), stale = try verificationStore(storage: storage, deferMaintenance: true)
        let source = record("Synthetic record from writer one")
        try await first.addCapture(source)
        do { try await stale.addCapture(record("Stale overwrite")); throw Failure(errorDescription: "A stale writer overwrote newer records") }
        catch ArchiveReliabilityError.changedExternally {}
        let reopened = try verificationStore(storage: storage)
        try expect(await reopened.snapshot().captures.map(\.id) == [source.id], "Writer conflict lost committed data")
        try expect(await stale.snapshot().captures.isEmpty, "Failed write left an uncommitted record in memory")
    }
    static func pinnedRetention() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        var pinned = record("Synthetic important old work", age: 120 * 86_400)
        pinned.imageRelativePath = try storage.saveScreenshot(Data("synthetic-png".utf8), captureID: pinned.id)
        try await store.addCapture(pinned)
        try await store.setKeepText(id: pinned.id, enabled: true)
        let expired = record("Synthetic expiring old work", age: 120 * 86_400)
        try await store.addCapture(expired)
        _ = try await store.prune()
        let kept = await store.snapshot().captures
        try expect(kept.map(\.id) == [pinned.id] && kept[0].imageRelativePath == nil, "Pin did not preserve text independently of screenshot retention")
        let reopened = try verificationStore(storage: storage)
        try expect(await reopened.snapshot().captures.first?.keepTextIndefinitely == true, "Long-term retention was not persisted")
        try await reopened.setKeepText(id: pinned.id, enabled: false)
        _ = try await reopened.prune()
        try expect(await reopened.snapshot().captures.isEmpty, "Unpinning did not restore the original expiry policy")
    }
    /// The check removes unsupported sentences and keeps everything else as written.
    static func groundingMatrix() async throws {
        let source = record("[聊天·自己] Atlas 测试通过，尚未上线，等审批后发布。")
        let item = AnswerGrounding.testEntry(text: "Atlas 测试通过，等审批后发布（进行中）", sourceIDs: [source.id])
        let silent = SilentAudit()
        let bad = ["Atlas 已上线。[1]", "Atlas 将在 2028 年上线。[1]", "Atlas 将在周五上线。[1]", "Atlas 已完成。[1]", "伪造来源。[7]"]
        for sentence in bad {
            let result = try await AnswerGrounding.verify(draft: "Atlas 测试通过。[1]\n" + sentence, question: "Atlas", entries: [item], responder: silent)
            try expect(result.removedCount == 1 && result.content.contains("Atlas 测试通过") && !result.content.contains(sentence.dropLast(3)), "Unsupported sentence passed the local gate: \(sentence)")
        }
        let layout = "Atlas 有一项进展。[1]\n\n- Atlas 测试通过 [1]\n- Atlas 已上线 [1]"
        let kept = try await AnswerGrounding.verify(draft: layout, question: "Atlas", entries: [item], responder: silent)
        try expect(kept.content == "Atlas 有一项进展。[1]\n\n- Atlas 测试通过 [1]" && kept.sourceIDs == [source.id], "Removing one line rewrote the rest of the answer")
        let none = try await AnswerGrounding.verify(draft: "Atlas 已上线。[1]", question: "Atlas", entries: [item], responder: silent)
        try expect(none.content.contains("Atlas 测试通过") && none.content.contains("[1]") && !none.content.contains("已上线"), "Fallback did not show the interpreted item")
        try expect(!none.content.contains("[聊天·自己]"), "Fallback showed raw screen text")
    }
    static func verifiedAnswersAndPrivacy() async throws {
        let storage = try storage(); defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let source = record("[聊天·自己] Atlas 测试通过 3 项，尚未上线。")
        try await store.addCapture(source)
        try await store.updatePrivacy(PrivacySettings(cloudUseEnabled: true))
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, baseURLString: "https://example.test/v1", model: "synthetic", apiKey: "synthetic"))
        let model = ReliabilityModel(source: source)
        var visibleDraft = false
        let answer = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: model, onPartial: { _ in visibleDraft = true })
        try expect(!answer.content.contains("试用") && answer.content.contains("尚未上线") && answer.citations == [source.id] && !visibleDraft, "Unsupported sentence was displayed")
        let mixed = ReliabilityModel(source: source, mixedAudit: true)
        let repaired = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: mixed)
        try expect(repaired.content.contains("测试通过 3 项，尚未上线") && !repaired.content.contains("试用"), "An out-of-range audit index discarded valid sentences")
        let offline = ReliabilityModel(source: source, auditFailure: true)
        let offlineAnswer = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: offline)
        try expect(offlineAnswer.content.contains("尚未上线") && !offlineAnswer.content.contains("[聊天·自己]"), "Offline verification discarded locally checked sentences")
        let delayed = ReliabilityModel(source: source, auditDelay: true)
        let beforeCancel = await store.snapshot().messages.filter { $0.role == .assistant }.count
        let task = Task { try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: delayed) }
        for _ in 0..<200 { if await delayed.calls >= 2 { break }; try await Task.sleep(for: .milliseconds(2)) }
        task.cancel()
        do { _ = try await task.value; throw Failure(errorDescription: "Cancelled verification still returned") }
        catch is CancellationError {}
        try expect(await store.snapshot().messages.filter { $0.role == .assistant }.count == beforeCancel, "Cancelled verification persisted an answer")
        let badAudit = ReliabilityModel(source: source, invalidAudit: true)
        let fallback = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: badAudit)
        try expect(fallback.content.contains("尚未上线") && !fallback.content.contains("[聊天·自己]"), "Invalid audit dropped locally checked sentences or showed raw text")
        let revoke = ReliabilityModel(source: source, revoke: store)
        do { _ = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: revoke); throw Failure(errorDescription: "Revoked privacy did not stop later calls") }
        catch is LLMError {}
        try expect(await revoke.calls == 1, "Verification sent data after cloud permission was revoked")
        try await store.clearAllMemoryData()
        // Offline / cloud-disabled empty archive: zero model calls, no fabricated evidence.
        try await store.updatePrivacy(PrivacySettings(cloudUseEnabled: false))
        let offlineEmpty = ReliabilityModel(source: source)
        let offlineMissing = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: offlineEmpty)
        try expect(await offlineEmpty.calls == 0 && offlineMissing.citations.isEmpty && offlineMissing.content.contains("离线"),
                   "Offline empty scope called a model or failed to explain local-search mode")
        // Cloud-enabled empty archive: rogue model attempting to fabricate citations/answers is still blocked cleanly.
        try await store.updatePrivacy(PrivacySettings(cloudUseEnabled: true))
        let empty = ReliabilityModel(source: source)
        let missing = try await MemoryAssistant(store: store).ask("Atlas 是否上线", model: empty)
        try expect(missing.content == AnswerGrounding.noEvidence && missing.citations.isEmpty,
                   "Empty scope allowed fabricated citations or ungrounded event claims")
        try await store.addCapture(source)
        _ = try await MemoryAssistant(store: store).ask("记住：以后回答简洁一点，先给结论")
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, baseURLString: "https://example.test/v1", model: "synthetic", apiKey: "synthetic"))
        let unrelated = try await MemoryAssistant(store: store).ask("SyntheticMissingPerson", model: NoMatchModel())
        try expect(unrelated.content == AnswerGrounding.noEvidence && unrelated.citations.isEmpty,
                   "A style preference became evidence for a missing person")
        let valid = ConversationMessage(role: .assistant, content: "Synthetic fact [1]", citations: [source.id])
        let legacy = ConversationMessage(role: .assistant, content: AnswerGrounding.noEvidence, citations: [UUID()])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([valid, legacy]).write(to: storage.conversationURL, options: .atomic)
        let reopened = try verificationStore(storage: storage)
        let restored = await reopened.snapshot().messages
        try expect(restored.count == 2 && restored.first?.citations == [source.id] && restored.last?.citations == [],
                   "Reloading a no-result answer kept unrelated sources or cleared a supported citation")

    }
}

private struct NoMatchModel: LLMResponding {
    func answer(to request: LLMRequest) async throws -> LLMAnswer {
        LLMAnswer(content: #"{"answer":"No relevant evidence"}"#, citedCaptureIDs: [])
    }
}

private actor ReliabilityModel: LLMResponding {
    let source: CaptureRecord
    let invalidAudit: Bool
    let mixedAudit: Bool
    let auditFailure: Bool
    let auditDelay: Bool
    let revoke: FileMemoryStore?
    var calls = 0
    init(source: CaptureRecord, invalidAudit: Bool = false, mixedAudit: Bool = false, auditFailure: Bool = false, auditDelay: Bool = false, revoke: FileMemoryStore? = nil) { self.source = source; self.invalidAudit = invalidAudit; self.mixedAudit = mixedAudit; self.auditFailure = auditFailure; self.auditDelay = auditDelay; self.revoke = revoke }
    func answer(to request: LLMRequest) async throws -> LLMAnswer {
        calls += 1
        if request.purpose == .answerVerification {
            if auditFailure { throw URLError(.notConnectedToInternet) }
            if auditDelay { try await Task.sleep(for: .seconds(30)) }
            if invalidAudit { return LLMAnswer(content: "not-json", citedCaptureIDs: []) }
            // Mixed: one valid index and one that names no sentence of this draft.
            return LLMAnswer(content: mixedAudit ? #"{"unsupported":[1, 99]}"# : #"{"unsupported":[1]}"#, citedCaptureIDs: [])
        }
        if let revoke { try await revoke.updatePrivacy(PrivacySettings(cloudUseEnabled: false)) }
        // Both sentences pass the local gate (the number is in the material); only the model check can remove sentence 1.
        return LLMAnswer(content: #"{"answer":"Atlas 测试通过 3 项，尚未上线。[1] Atlas 有 3 位用户试用。[1]"}"#, citedCaptureIDs: [source.id])
    }
}

private struct SilentAudit: LLMResponding {
    func answer(to request: LLMRequest) async throws -> LLMAnswer { LLMAnswer(content: #"{"unsupported":[]}"#, citedCaptureIDs: []) }
}
