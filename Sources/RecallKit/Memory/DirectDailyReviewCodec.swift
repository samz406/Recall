import Foundation

extension DirectDailyReviewEngine {
    struct DailyDraftDecodeFailure: Error {
        let field: String
    }

    /// Forgiving JSON decoder for daily review drafts: recovers harmless transport/wrapper/optional-field
    /// quirks (trailing commas, null overview/coverage, malformed optional UUIDs, status aliases, `quoteRef`)
    /// while keeping ownership and commitment defaults strictly conservative (`unknown` / `false`).
    func decodeDraft(_ text: String) throws -> DailyReviewDraft {
        func extractObject(_ value: Any?) -> [String: Any]? {
            if let dict = value as? [String: Any] {
                if dict["items"] != nil || dict["overview"] != nil { return dict }
                for key in ["result", "data"] {
                    if let nested = dict[key] as? [String: Any], nested["items"] != nil || nested["overview"] != nil { return nested }
                }
            }
            if let list = value as? [[String: Any]], list.count == 1 { return extractObject(list[0]) }
            return nil
        }

        let objects = ReviewJSONSupport.extractObjects(from: text, accept: extractObject)
        guard var object = objects.first else { throw DailyDraftDecodeFailure(field: "root") }
        if object["overview"] == nil || object["overview"] is NSNull { object["overview"] = "" }
        if let single = object["items"] as? [String: Any] { object["items"] = [single] }
        guard let rawItems = object["items"] as? [Any] else { throw DailyDraftDecodeFailure(field: "items") }

        func normalizeOptionalUUID(_ value: Any?) -> String? {
            guard let str = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !str.isEmpty, UUID(uuidString: str) != nil else { return nil }
            return str
        }
        func normalizeOwner(_ value: Any?) -> String {
            guard let str = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return "unknown" }
            switch str {
            case "user", "other", "unknown": return str
            default: return "unknown"
            }
        }
        func normalizeStatus(_ value: Any?) -> String {
            guard let str = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return "unknown" }
            if UnderstandingStatus(rawValue: str) != nil { return str }
            switch str.lowercased() {
            case "inprogress", "in_progress", "in-progress", "ongoing", "active": return "inProgress"
            case "completed", "done", "finished": return "completed"
            case "cancelled", "canceled": return "cancelled"
            case "pending", "todo", "open": return "pending"
            case "blocked", "block": return "blocked"
            default: return "unknown"
            }
        }
        func normalizeEvidence(_ value: Any) -> Any {
            guard var ev = value as? [String: Any] else { return value }
            if let ref = (ev["quoteRef"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
                ev["quoteRef"] = ref
                if ev["quote"] == nil || ev["quote"] is NSNull { ev["quote"] = "" }
            } else {
                ev.removeValue(forKey: "quoteRef")
            }
            return ev
        }
        func normalizeItem(_ value: Any) -> [String: Any]? {
            guard var item = value as? [String: Any] else { return nil }
            item["owner"] = normalizeOwner(item["owner"])
            item["status"] = normalizeStatus(item["status"])
            if !(item["explicitCommitment"] is Bool) { item["explicitCommitment"] = false }
            if let singleEvidence = item["evidence"] as? [String: Any] {
                item["evidence"] = [normalizeEvidence(singleEvidence)]
            } else if let list = item["evidence"] as? [Any] {
                item["evidence"] = list.map(normalizeEvidence)
            }
            if let validTopicID = normalizeOptionalUUID(item["topicID"]) { item["topicID"] = validTopicID } else { item.removeValue(forKey: "topicID") }
            if let validReminderID = normalizeOptionalUUID(item["reminderID"]) { item["reminderID"] = validReminderID } else { item.removeValue(forKey: "reminderID") }
            for key in ["condition", "topic", "kind", "category", "openQuestion", "principleCandidate"] {
                if let str = item[key] as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { item.removeValue(forKey: key) } else { item[key] = trimmed }
                } else {
                    item.removeValue(forKey: key)
                }
            }
            if let singleConcept = item["concepts"] as? String {
                let trimmed = singleConcept.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { item.removeValue(forKey: "concepts") } else { item["concepts"] = [trimmed] }
            } else if let list = item["concepts"] as? [Any] {
                let strings = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if strings.isEmpty { item.removeValue(forKey: "concepts") } else { item["concepts"] = strings }
            } else {
                item.removeValue(forKey: "concepts")
            }
            if var stance = item["stance"] as? [String: Any] {
                if !(stance["kind"] is String) { stance.removeValue(forKey: "kind") }
                if !(stance["statement"] is String) { stance.removeValue(forKey: "statement") }
                if !(stance["mentionedAlternatives"] is Bool) { stance.removeValue(forKey: "mentionedAlternatives") }
                item["stance"] = stance
            } else {
                item.removeValue(forKey: "stance")
            }
            return item
        }

        object["items"] = rawItems.map { normalizeItem($0) ?? $0 }
        if object["ledger"] is NSNull {
            object.removeValue(forKey: "ledger")
        } else if let singleLedger = object["ledger"] as? [String: Any] {
            if let normalized = normalizeItem(singleLedger),
               let data = try? JSONSerialization.data(withJSONObject: normalized),
               (try? JSONDecoder().decode(DailyReviewDraft.Item.self, from: data)) != nil {
                object["ledger"] = [normalized]
            } else {
                object.removeValue(forKey: "ledger")
            }
        } else if let rawLedger = object["ledger"] as? [Any] {
            let validLedger = rawLedger.compactMap { entry -> [String: Any]? in
                guard let normalized = normalizeItem(entry),
                      let data = try? JSONSerialization.data(withJSONObject: normalized),
                      (try? JSONDecoder().decode(DailyReviewDraft.Item.self, from: data)) != nil else { return nil }
                return normalized
            }
            if validLedger.isEmpty { object.removeValue(forKey: "ledger") } else { object["ledger"] = validLedger }
        } else {
            object.removeValue(forKey: "ledger")
        }

        if object["coverage"] == nil || object["coverage"] is NSNull {
            object["coverage"] = []
        } else if let singleCov = object["coverage"] as? [String: Any], singleCov["id"] is String {
            object["coverage"] = [singleCov]
        } else if let rawCov = object["coverage"] as? [Any] {
            object["coverage"] = rawCov.compactMap { entry -> [String: Any]? in
                guard let dict = entry as? [String: Any], dict["id"] is String, dict["disposition"] is String else { return nil }
                return dict
            }
        } else {
            object["coverage"] = []
        }

        do {
            let normalizedData = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(DailyReviewDraft.self, from: normalizedData)
        } catch let error as DecodingError {
            let path: [any CodingKey]
            switch error {
            case .keyNotFound(let key, let context): path = context.codingPath + [key]
            case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): path = context.codingPath
            @unknown default: path = []
            }
            let allowed = Set(["overview", "items", "ledger", "coverage", "section", "title", "detail", "owner", "status", "explicitCommitment", "evidence", "id", "quote", "quoteRef", "disposition"])
            let field = path.map { key in
                key.intValue.map { "[\($0)]" } ?? (allowed.contains(key.stringValue) ? key.stringValue : "field")
            }.joined(separator: ".")
            throw DailyDraftDecodeFailure(field: field.isEmpty ? "root" : field)
        } catch {
            throw DailyDraftDecodeFailure(field: "root")
        }
    }

    /// Trims overlong model-written prose at a natural sentence or clause boundary instead of rejecting the whole day.
    public static func fittedText(_ text: String, maxLength: Int, allowEllipsis: Bool = true) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > maxLength else { return value }
        let head = String(value.prefix(maxLength))
        let minCut = max(8, maxLength / 2)
        if let cut = head.lastIndex(where: { "。！？；!?;".contains($0) }),
           head.distance(from: head.startIndex, to: cut) + 1 >= minCut {
            return String(head[...cut])
        }
        if let cut = head.lastIndex(where: { "，、,:： ".contains($0) }),
           head.distance(from: head.startIndex, to: cut) >= minCut {
            let trimmed = String(head[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return allowEllipsis ? trimmed + "…" : trimmed
            }
        }
        if allowEllipsis {
            return String(value.prefix(max(1, maxLength - 1))) + "…"
        }
        return String(value.prefix(maxLength))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "….")))
    }

    /// An intermediate group has no overview, and a final one is at most 160 characters. A model that
    /// overshoots is trimmed at a sentence boundary instead of failing the whole day.
    public static func fittedOverview(_ text: String, final: Bool) -> String {
        guard final else { return "" }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > 160 else { return value }
        let head = String(value.prefix(160))
        if let cut = head.lastIndex(where: { "。！？；!?;".contains($0) }) { return String(head[...cut]) }
        return String(value.prefix(159)) + "…"
    }

    static func normalizedSection(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "progress", "actions", "insights": return value
        case "open", "blocked", "unfinished", "done", "completed", "summary", "matter": return "progress"
        case "notes", "note", "insight", "reference": return "insights"
        default: return raw
        }
    }

    /// Models often quote across line breaks, add stray whitespace, or overrun the length limit. Instead of
    /// failing the whole day, keep the evidence that locally resolves to real source text (including `quoteRef`
    /// on `basis == "summary"`) and make coverage exact.
    func sanitized(_ draft: DailyReviewDraft, documents: [DailyReviewDocument], final: Bool,
                   demoteOwnership: Bool) throws -> DailyReviewDraft {
        var result = draft
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        let summaryOnly = !documents.isEmpty && documents.allSatisfy { $0.basis == "summary" }
        var droppedForNarrative = false
        var droppedForOther = false

        func resolve(_ evidence: DailyReviewDraft.Evidence) -> [DailyReviewDraft.Evidence] {
            guard let doc = byID[evidence.id] else { return [] }
            // Fast, zero-drift resolution for `quoteRef: "q1" / "q2" ...` on `basis == "summary"` (and `raw` blocks).
            if let rawRef = evidence.quoteRef?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               rawRef.hasPrefix("q"),
               let index = Int(rawRef.dropFirst()),
               index >= 1, index <= doc.proofs.count {
                let candidate = String(doc.proofs[index - 1].text.prefix(180))
                if (4...180).contains(candidate.count), doc.proofs[index - 1].text.contains(candidate) {
                    return [.init(id: evidence.id, quote: candidate)]
                }
            }
            let pieces = evidence.quote.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .sorted(by: { $0.count > $1.count })
            for piece in pieces {
                let quote = String(piece.prefix(180))
                if quote.count >= 4, doc.proofs.contains(where: { $0.text.contains(quote) }) {
                    return [.init(id: evidence.id, quote: quote)]
                }
            }
            for piece in pieces {
                for proof in doc.proofs {
                    if let verbatim = Self.verbatimFragment(matching: piece, in: proof.text) {
                        return [.init(id: evidence.id, quote: verbatim)]
                    }
                }
            }
            // In multi-batch consolidation (`basis == "summary"`), each document is a pre-validated item
            // whose `proofs` already hold verbatim source quotes. If the model cited that item's summary
            // prose (`title：detail`) instead of `quotes`, rebind directly to its verified `proofs`.
            if doc.basis == "summary" {
                let narrative = doc.text.components(separatedBy: "；owner=").first ?? doc.text
                for piece in pieces where piece.count >= 6 {
                    if narrative.contains(piece) || Self.verbatimFragment(matching: piece, in: narrative, minNormalizedLength: 6) != nil {
                        let backed = doc.proofs.map(\.text).filter { (4...180).contains($0.count) }
                        if !backed.isEmpty {
                            return Array(backed.prefix(3)).map { .init(id: evidence.id, quote: $0) }
                        }
                    }
                }
            }
            return []
        }

        func cleaned(_ original: DailyReviewDraft.Item) -> DailyReviewDraft.Item? {
            var item = original
            item.section = Self.normalizedSection(item.section)
            item.title = Self.fittedText(clean(item.title), maxLength: 70)
            item.detail = Self.fittedText(clean(item.detail), maxLength: 300)
            if item.condition?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { item.condition = nil }
            var seen = Set<DailyReviewDraft.Evidence>()
            item.evidence = Array(item.evidence.flatMap(resolve).filter { seen.insert($0).inserted }.prefix(8))
            // Leave an unresolved highlight for the first validation pass so it gets a repair.
            if demoteOwnership, item.evidence.isEmpty { droppedForOther = true; return nil }
            let proofs = matched(item, documents: byID)
            let hasUserProof = Self.isOwnedByUser(.user, proofs: proofs)
            let allowDemote = demoteOwnership || (summaryOnly && item.section != "actions" && !item.evidence.isEmpty)
            if allowDemote, item.owner == .user, !hasUserProof {
                if item.section == "actions" { droppedForOther = true; return nil }
                item.owner = .unknown
                item.explicitCommitment = false
                item.kind = Self.cleanKind(item.kind, owned: false)
            }
            item = normalized(item, documents: byID)
            if demoteOwnership, item.section == "actions" {
                let finalProofs = matched(item, documents: byID)
                let hasCompletedOrCancelledProof = finalProofs.contains { $0.status == .completed || $0.status == .cancelled }
                if !hasCompletedOrCancelledProof {
                    let validAction = (item.kind == nil || item.kind == "matter")
                        && item.owner == .user
                        && item.status == .pending
                        && item.explicitCommitment
                        && (item.condition?.isEmpty ?? true)
                        && finalProofs.contains(where: \.allowsAction)
                    if !validAction {
                        if !hasUserProof { droppedForOther = true; return nil }
                        // After one repair attempt, demote non-qualifying user items (e.g. screen OCR
                        // `actionAllowed == false`, conditional follow-ups or non-pending states) to
                        // `progress` instead of failing the entire day.
                        item.section = "progress"
                        item.explicitCommitment = false
                        item.reminderID = nil
                        if item.status == .pending { item.status = .unknown }
                        item = normalized(item, documents: byID)
                    }
                }
            }
            if allowDemote, !hasUserProof,
               Self.claimsFirstPersonAction(item.title) || Self.claimsFirstPersonAction(item.detail) {
                droppedForOther = true
                return nil
            }
            // After one repair attempt, drop a single malformed highlight (e.g. title == detail or stub)
            // rather than throwing away the rest of the day's validated items.
            if demoteOwnership {
                let narrativeOK = ["progress", "actions", "insights"].contains(item.section)
                    && (3...70).contains(item.title.count)
                    && (8...300).contains(item.detail.count)
                    && item.title != item.detail
                if !narrativeOK {
                    droppedForNarrative = true
                    return nil
                }
            }
            return item
        }

        let limit = final ? 7 : 16
        let highlights = draft.items.compactMap(cleaned)
        let ledger = (Array(highlights.dropFirst(limit)) + (draft.ledger ?? []).compactMap(cleaned)).filter {
            (try? validateItem($0, documents: byID)) != nil
        }
        result.items = Array(highlights.prefix(limit))
        result.ledger = ledger.isEmpty ? nil : ledger
        if final { try promoteProgress(in: &result, documents: byID) }
        if result.items.isEmpty, !draft.items.isEmpty {
            throw ModelReviewError.validation(droppedForNarrative && !droppedForOther ? .narrative : .evidence)
        }
        let hasNarrative = result.items.contains { $0.section != "actions" }
        result.overview = Self.fittedOverview(clean(draft.overview), final: final && hasNarrative)

        let used = Set(result.allItems.flatMap { $0.evidence.map(\.id) })
        let dispositions = Dictionary(grouping: draft.coverage, by: \.id)
        result.coverage = documents.map { doc in
            if used.contains(doc.id) { return .init(id: doc.id, disposition: "used") }
            let declared = dispositions[doc.id] ?? []
            let background = !declared.isEmpty && declared.allSatisfy { $0.disposition == "background" }
            return .init(id: doc.id, disposition: background ? "background" : "uncertain")
        }
        result.localUncertainCount = result.coverage.filter { $0.disposition == "uncertain" }.count
        return result
    }

    /// Apply the same rules to highlights, ledger rows and verified progress recovered on regeneration.
    func normalized(_ original: DailyReviewDraft.Item, documents: [String: DailyReviewDocument]) -> DailyReviewDraft.Item {
        var item = original
        let proofs = matched(item, documents: documents).filter { !$0.isReference }
        let own = proofs.filter { $0.speaker == .user }
        let delegated = own.contains { $0.delegated } && own.allSatisfy {
            $0.delegated || $0.actionAllowed == false || ReviewRequest.acknowledgement($0.text)
        }
        let requestOnly = delegated && proofs.allSatisfy { $0.delegated || ReviewRequest.acknowledgement($0.text) }
        let wasAction = item.section == "actions"
        let kind = item.kind.flatMap(DailyItemKind.init(rawValue:))
        if delegated && (kind == .matter || kind == nil) {
            // Initiating a request can be my progress, but cannot close an existing personal reminder.
            item.reminderID = nil
            if wasAction || requestOnly {
                item.section = "progress"
                item.status = .unknown
            }
            let claimsAction = ["我承诺", "我明确承诺", "我将", "我计划"].contains { item.title.hasPrefix($0) }
            if wasAction || (requestOnly && claimsAction) {
                let action = DailySummaryContentFormatter.dailyTitle(item.title, kind: kind, action: true, detail: "")
                if action.hasPrefix("已请求") || action.hasPrefix("已提请") {
                    item.title = action
                } else {
                    item.title = action.count <= 67 ? "已请求" + action : "已发起请求"
                }
                if requestOnly && (item.detail.contains("我承诺") || item.detail.contains("我明确承诺")
                    || item.detail.hasPrefix("我将") || item.detail.hasPrefix("我计划")) {
                    item.detail = "已发出请求，暂未看到执行结果。"
                }
            }
        }
        if item.section != "actions" {
            item.explicitCommitment = false
            if item.status == .pending { item.status = .unknown }
        }
        if kind == nil || kind == .reference || kind == .matter {
            item.detail = DailySummaryContentFormatter.dailyDetail(item.detail, title: item.title)
        }
        item.title = Self.fittedText(
            DailySummaryContentFormatter.dailyTitle(item.title, kind: kind, action: item.section == "actions", detail: item.detail),
            maxLength: 70
        )
        item.detail = Self.fittedText(item.detail, maxLength: 300)
        return item
    }
}
