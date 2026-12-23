import Foundation
import Combine
import RecallKit

/// Reuse source lookup across messages and unrelated published UI changes.
@MainActor
package final class ChatSourcesWorkspace: ObservableObject {
    @Published package private(set) var revision = UUID()
    private var captures: [CaptureRecord] = []
    private var dailySummaries: [DailySummary] = []
    private var excluded = Set<String>()
    private var invalid = Set<UUID>()
    private var index = ChatSourceIndex(captures: [])
    private var cachedIDs: [([UUID], [UUID])] = []
    package private(set) var buildCount = 0

    package init() {}

    package func update(_ state: RecallState) {
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = state.privacy.excludedBundleIdentifiers
        guard captures != state.captures || dailySummaries != state.dailySummaries || self.excluded != excluded || self.invalid != invalid else { return }
        captures = state.captures; dailySummaries = state.dailySummaries; self.excluded = excluded; self.invalid = invalid
        index = ChatSourceIndex(captures: PersonalMemoryContext.sourceRecords(in: state), reviews: state.dailySummaries)
        cachedIDs.removeAll(); buildCount += 1; revision = UUID()
    }
    package func availableIDs(_ citations: [UUID]) -> [UUID] {
        if let hit = cachedIDs.first(where: { $0.0 == citations }) { return hit.1 }
        let ids = index.availableIDs(citations)
        cachedIDs.insert((citations, ids), at: 0); cachedIDs = Array(cachedIDs.prefix(8))
        return ids
    }
    package func numberedEntries(for citations: [UUID]) -> [(number: Int, id: UUID, record: CaptureRecord?)] {
        index.numberedEntries(for: citations)
    }
    package func clusters(for citations: [UUID], citedNumbers: Set<Int>? = nil) -> [ChatSourceCluster] {
        index.clusters(for: citations, citedNumbers: citedNumbers)
    }
    package func row(for id: UUID, citationNumber: Int? = nil) -> ChatSourceRow? {
        index.row(for: id, citationNumber: citationNumber)
    }
    package func record(id: UUID) -> CaptureRecord? { index.record(id: id) }
    package func snapshot() -> ChatSourceIndex { index }
}
