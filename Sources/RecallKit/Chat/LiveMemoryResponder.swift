import Foundation

/// Recheck privacy between planning, reads and verification, not just at the start of a multi-call answer.
struct LiveMemoryResponder: LLMResponding {
    let base: any LLMResponding
    let store: FileMemoryStore
    let original: RecallState
    /// Capture content revision at the time `original` was read. Unchanged means the slow
    /// per-capture text comparison below can be skipped entirely.
    let originalCaptureRevision: UInt64
    private func validate() async throws {
        try await store.validateLiveMemoryAccess(
            original: original,
            originalCaptureRevision: originalCaptureRevision
        )
    }
    func answer(to request: LLMRequest) async throws -> LLMAnswer {
        try await validate()
        return try await base.answerCancellably(to: request)
    }
    func answerStream(to request: LLMRequest, onText: @escaping @Sendable (String) async -> Void) async throws -> LLMAnswer {
        try await validate()
        return try await base.answerStream(to: request, onText: onText)
    }
}
