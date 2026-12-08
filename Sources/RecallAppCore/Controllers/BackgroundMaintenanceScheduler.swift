import Foundation
import Observation

/// Unified, pausable, cancellable scheduler that replaces the nine separate `Timer`
/// instances previously scattered across `RecallAppModel` and adds idle SQLite
/// recovery-mirror scheduling.
@Observable
@MainActor
package final class BackgroundMaintenanceScheduler {
    package enum JobID: String, CaseIterable, Hashable, Sendable {
        case dailySummary
        case scheduledDailyRetry
        case weeklySchedule
        case recentlyDeleted
        case memoryMaintenance
        case captureUnderstanding
        case summaryFeedback
        case meetingBrief
        case personaProfile
        case idleRecoveryMirror
    }

    private struct Registration {
        let interval: TimeInterval
        let repeats: Bool
        let action: @MainActor () async -> Void
    }

    package private(set) var isPaused = false
    @ObservationIgnored private var tasks: [JobID: Task<Void, Never>] = [:]
    @ObservationIgnored private var registrations: [JobID: Registration] = [:]

    package init() {}

    package func isScheduled(_ id: JobID) -> Bool {
        registrations[id] != nil
    }

    /// Schedules a one-shot or repeating job under `id`, cancelling any previous job with the same ID.
    package func schedule(
        id: JobID,
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @MainActor () async -> Void
    ) {
        tasks[id]?.cancel()
        tasks[id] = nil
        let clamped = max(interval, 0.25)
        let registration = Registration(interval: clamped, repeats: repeats, action: action)
        registrations[id] = registration
        guard !isPaused else { return }
        startTask(for: id, registration: registration)
    }

    /// Cancels and removes the job registered under `id`.
    package func cancel(id: JobID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        registrations[id] = nil
    }

    /// Pauses all scheduled jobs without discarding their registrations.
    package func pause() {
        guard !isPaused else { return }
        isPaused = true
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
    }

    /// Resumes all registered jobs after a pause.
    package func resume() {
        guard isPaused else { return }
        isPaused = false
        for (id, registration) in registrations {
            startTask(for: id, registration: registration)
        }
    }

    /// Cancels and clears every registered job (used on clear-all or teardown).
    package func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        registrations.removeAll()
    }

    private func startTask(for id: JobID, registration: Registration) {
        tasks[id]?.cancel()
        tasks[id] = Task { [weak self] in
            repeat {
                do {
                    try await Task.sleep(for: .seconds(registration.interval))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, !self.isPaused else { return }
                if !registration.repeats {
                    self.registrations[id] = nil
                    self.tasks[id] = nil
                }
                await registration.action()
            } while registration.repeats && !Task.isCancelled
        }
    }
}
