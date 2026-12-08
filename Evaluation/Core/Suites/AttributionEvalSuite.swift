import Foundation
import RecallKit

public struct AttributionEvalRunResult: Sendable {
    public var summary: AttributionEvalSummary
    public var holdoutFailedIDs: [String]
}

public enum AttributionEvalSuite {
    public static func run(dataset: EvalCorpusDataset) throws -> AttributionEvalRunResult {
        let matterEngine = MatterMemoryEngine()
        let reminderExtractor = ReminderExtractor()

        var allPredRoles: [AttributionLabel] = []
        var allTrueRoles: [AttributionLabel] = []
        var holdoutPredRoles: [AttributionLabel] = []
        var holdoutTrueRoles: [AttributionLabel] = []

        var trueTodoTP = 0
        var falseTodoFP = 0
        var nonTodoTotal = 0
        var holdoutFalseTodoFP = 0
        var holdoutNonTodoTotal = 0

        var topicTP = 0
        var topicPredTotal = 0
        var topicTrueTotal = 0

        var holdoutFailedIDs: [String] = []

        for sample in dataset.attributionSamples {
            try Task.checkCancellation()

            var record = sample.capture
            if let lines = sample.positionedLines, let context = sample.context {
                record.ocrText = ConversationOCRFormatter.format(lines, context: context, layout: sample.layout)
            }

            let segments = RecordedText.segments(in: record)
            let predictedRole = inferRole(record: record, segments: segments)
            allPredRoles.append(predictedRole)
            allTrueRoles.append(sample.expectedRole)
            if sample.split == .holdout {
                holdoutPredRoles.append(predictedRole)
                holdoutTrueRoles.append(sample.expectedRole)
                if predictedRole != sample.expectedRole {
                    holdoutFailedIDs.append(sample.id)
                }
            }

            // Evaluate todo extraction precision & false todo rate
            let candidates = reminderExtractor.candidates(from: [record], existing: [])
            let predictedTodo = !candidates.isEmpty
            if sample.expectsUserTodo {
                if predictedTodo { trueTodoTP += 1 }
            } else {
                nonTodoTotal += 1
                if predictedTodo { falseTodoFP += 1 }
                if sample.split == .holdout {
                    holdoutNonTodoTotal += 1
                    if predictedTodo {
                        holdoutFalseTodoFP += 1
                        if !holdoutFailedIDs.contains(sample.id) { holdoutFailedIDs.append(sample.id) }
                    }
                }
            }

            // Evaluate multi-topic splitting on samples with >= 2 expected topics
            if sample.expectedTopics.count >= 2 {
                let state = RecallState(captures: [record])
                let files = matterEngine.files(in: state)
                let predTitles = files.map(\.title)
                topicPredTotal += predTitles.count
                topicTrueTotal += sample.expectedTopics.count
                for expected in sample.expectedTopics {
                    if predTitles.contains(where: { $0.contains(expected) || expected.contains($0) }) {
                        topicTP += 1
                    }
                }
            }
        }

        let speakerF1 = EvalMetrics.macroF1(predicted: allPredRoles, truth: allTrueRoles, labels: AttributionLabel.allCases)
        let holdoutSpeakerF1 = EvalMetrics.macroF1(predicted: holdoutPredRoles, truth: holdoutTrueRoles, labels: AttributionLabel.allCases)
        let actionPrecision = (trueTodoTP + falseTodoFP) == 0 ? 1.0 : Double(trueTodoTP) / Double(trueTodoTP + falseTodoFP)
        let falseTodoRate = nonTodoTotal == 0 ? 0.0 : Double(falseTodoFP) / Double(nonTodoTotal)
        let holdoutFalseTodoRate = holdoutNonTodoTotal == 0 ? 0.0 : Double(holdoutFalseTodoFP) / Double(holdoutNonTodoTotal)

        let topicPrec = topicPredTotal == 0 ? 0.0 : Double(topicTP) / Double(topicPredTotal)
        let topicRec = topicTrueTotal == 0 ? 1.0 : Double(topicTP) / Double(topicTrueTotal)
        let topicF1 = EvalMetrics.f1(precision: topicPrec, recall: topicRec)

        let summary = AttributionEvalSummary(
            speakerAttributionF1: EvalMetrics.rounded(speakerF1),
            userActionPrecision: EvalMetrics.rounded(actionPrecision),
            falseTodoRate: EvalMetrics.rounded(falseTodoRate),
            multiTopicSplitF1: EvalMetrics.rounded(topicF1),
            holdoutSpeakerF1: EvalMetrics.rounded(holdoutSpeakerF1),
            holdoutFalseTodoRate: EvalMetrics.rounded(holdoutFalseTodoRate)
        )
        return AttributionEvalRunResult(summary: summary, holdoutFailedIDs: holdoutFailedIDs)
    }

    private static func inferRole(record: CaptureRecord, segments: [RecordedText.Segment]) -> AttributionLabel {
        let userCount = segments.filter { $0.speaker == .user }.count
        let otherCount = segments.filter { $0.speaker == .other }.count
        if userCount > 0 && userCount >= otherCount { return .user }
        if otherCount > 0 { return .other }
        // Reference or unattributed browser/article content
        let files = MatterMemoryEngine().files(in: RecallState(captures: [record]))
        if files.isEmpty || files.allSatisfy({ $0.latest.status == .explored }) {
            return .reference
        }
        return .user
    }
}
