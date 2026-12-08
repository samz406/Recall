import Foundation
import NaturalLanguage

public struct ConceptVectorRecord: Sendable, Equatable {
    public var conceptID: String
    public var sourceIDs: [UUID]
    public var provider: String
    public var vector: [Float]
    public var updatedAt: Date

    public init(conceptID: String, sourceIDs: [UUID], provider: String, vector: [Float], updatedAt: Date = .now) {
        self.conceptID = conceptID
        self.sourceIDs = sourceIDs
        self.provider = provider
        self.vector = vector
        self.updatedAt = updatedAt
    }
}

public struct ConceptBenchmarkReport: Sendable, Equatable {
    public var contextualAssetsAvailable: Bool
    public var positiveMeanSimilarity: Double
    public var negativeMeanSimilarity: Double
    public var separationMargin: Double
    public var passedContextualCheck: Bool
    public var activeBackend: String
}

/// 本地概念向量计算与区分度评测器。
/// 优先使用已就绪的 `NLContextualEmbedding`（绝不在后台自动触发系统资源下载），
/// 未就绪或区分度未达标时自动回退到 `NLEmbedding.wordEmbedding` 与词项/二元组相似度。
public final class ConceptEmbeddingEngine: @unchecked Sendable {
    public static let shared = ConceptEmbeddingEngine()

    private let lock = NSLock()
    private var zhContextual: NLContextualEmbedding?
    private var enContextual: NLContextualEmbedding?
    private var didAttemptLoad = false
    private var cachedBenchmark: ConceptBenchmarkReport?

    public init() {}

    /// P2 前置评测：用合成的中文跨领域与同义概念对检验本地向量区分度。
    public func evaluateChinesePairs() -> ConceptBenchmarkReport {
        lock.lock()
        if let cachedBenchmark {
            lock.unlock()
            return cachedBenchmark
        }
        lock.unlock()

        let positivePairs: [(String, String)] = [
            ("本地优先存储与离线索引", "SQLite 离线数据库缓存"),
            ("注意力机制与稀疏激活", "稀疏检索与注意力预算"),
            ("间隔重复记忆曲线", "长期知识复习与遗忘率"),
            ("反馈闭环与阈值自适应", "根据评价自动调节推送频率")
        ]
        let negativePairs: [(String, String)] = [
            ("本地优先存储与离线索引", "厨房装修瓷砖选购"),
            ("注意力机制与稀疏激活", "周末露营帐篷防水涂层"),
            ("间隔重复记忆曲线", "阳台番茄浇水施肥"),
            ("SQLite 离线数据库缓存", "儿童绘本色彩搭配")
        ]

        var posScores: [Double] = []
        var negScores: [Double] = []
        var assetsAvailable = false

        let allTexts = Array(Set(positivePairs.flatMap { [$0.0, $0.1] } + negativePairs.flatMap { [$0.0, $0.1] })).sorted()
        var rawVectors: [String: [Float]] = [:]
        for text in allTexts {
            if let v = rawContextualVector(for: text) {
                rawVectors[text] = v
                assetsAvailable = true
            }
        }

        if rawVectors.count == allTexts.count {
            let centered = Self.meanCentered(rawVectors)
            for (a, b) in positivePairs {
                if let va = centered[a], let vb = centered[b] {
                    posScores.append(Self.cosine(va, vb))
                }
            }
            for (a, b) in negativePairs {
                if let va = centered[a], let vb = centered[b] {
                    negScores.append(Self.cosine(va, vb))
                }
            }
        }

        let posMean = posScores.isEmpty ? 0 : posScores.reduce(0, +) / Double(posScores.count)
        let negMean = negScores.isEmpty ? 0 : negScores.reduce(0, +) / Double(negScores.count)
        let margin = posMean - negMean
        let passed = assetsAvailable && !posScores.isEmpty && margin >= 0.12 && posMean > negMean

        let report = ConceptBenchmarkReport(
            contextualAssetsAvailable: assetsAvailable,
            positiveMeanSimilarity: posMean,
            negativeMeanSimilarity: negMean,
            separationMargin: margin,
            passedContextualCheck: passed,
            activeBackend: passed ? "NLContextualEmbedding" : "TermAndWordFallback"
        )
        lock.lock()
        cachedBenchmark = report
        lock.unlock()
        return report
    }

    /// 仅对新增或文本变化的概念计算原始单位向量（存入 SQLite 时用 `nl-contextual-raw`，读取时再在内存中统一中心化）。
    public func buildRawVectors(for changedConcepts: [ConceptNode], now: Date = .now) -> [ConceptVectorRecord] {
        guard !changedConcepts.isEmpty else { return [] }
        let benchmark = evaluateChinesePairs()
        var records: [ConceptVectorRecord] = []
        records.reserveCapacity(changedConcepts.count)
        for concept in changedConcepts {
            let descriptor = ([concept.label] + concept.aliases.prefix(3)).joined(separator: " ")
            if benchmark.passedContextualCheck, let vec = rawContextualVector(for: descriptor) {
                records.append(ConceptVectorRecord(
                    conceptID: concept.id,
                    sourceIDs: concept.sourceIDs,
                    provider: "nl-contextual-raw",
                    vector: vec,
                    updatedAt: now
                ))
            } else {
                let hashed = Self.hashedTermVector(for: descriptor)
                records.append(ConceptVectorRecord(
                    conceptID: concept.id,
                    sourceIDs: concept.sourceIDs,
                    provider: "term-hash",
                    vector: hashed,
                    updatedAt: now
                ))
            }
        }
        return records
    }

    /// 一次性在内存中对同源原始上下文向量求均值并中心化归一化（千条 512 维向量 < 1 ms）。
    public static func centerVectors(_ records: [String: ConceptVectorRecord]) -> [String: ConceptVectorRecord] {
        guard !records.isEmpty else { return [:] }
        var output = records
        let rawContextual = records.values.filter { $0.provider == "nl-contextual-raw" && !$0.vector.isEmpty }
        guard !rawContextual.isEmpty else { return output }

        let byDimension = Dictionary(grouping: rawContextual, by: { $0.vector.count })
        for (_, group) in byDimension {
            let rawMap = Dictionary(uniqueKeysWithValues: group.map { ($0.conceptID, $0.vector) })
            let centeredMap = rawMap.count >= 8 ? meanCentered(rawMap) : rawMap
            for rec in group {
                var updated = rec
                updated.provider = "nl-contextual"
                if let vec = centeredMap[rec.conceptID] {
                    updated.vector = vec
                }
                output[rec.conceptID] = updated
            }
        }
        return output
    }

    /// 概念向量增量同步指纹：仅当标签、别名或来源集合变化时才需要重算该概念向量。
    public static func vectorDigest(for concept: ConceptNode) -> String {
        let descriptor = ([concept.label] + concept.aliases.prefix(3)).joined(separator: "|")
        let sources = concept.sourceIDs.map(\.uuidString).joined(separator: ",")
        return CognitionHash.sha256("v2|\(concept.id)|\(descriptor)|\(sources)")
    }

    /// 为一组概念生成可写入 SQLite 投影的向量记录（不包含任何未授权外发）。
    public func buildVectors(for concepts: [ConceptNode], now: Date = .now) -> [ConceptVectorRecord] {
        let raw = buildRawVectors(for: concepts, now: now)
        let byID = Dictionary(uniqueKeysWithValues: raw.map { ($0.conceptID, $0) })
        let centered = Self.centerVectors(byID)
        return concepts.compactMap { centered[$0.id] }
    }

    /// 计算两个概念之间的综合语义相似度（优先同源向量余弦相似度，辅以词项重叠防噪）。
    public func similarity(
        between lhs: ConceptNode,
        and rhs: ConceptNode,
        storedVectors: [String: ConceptVectorRecord] = [:]
    ) -> Double {
        let termSim = Self.termSimilarity(lhs, rhs)
        if let va = storedVectors[lhs.id], let vb = storedVectors[rhs.id],
           va.provider == vb.provider, va.vector.count == vb.vector.count, !va.vector.isEmpty {
            let vecSim = Self.cosine(va.vector, vb.vector)
            if va.provider == "nl-contextual" || va.provider == "nl-contextual-raw" {
                // Contextual vectors after mean-centering sit in [-1, 1]; map into [0, 1] scale aligned with θ ~ 0.78
                let scaled = min(1.0, max(0.0, 0.55 + vecSim * 0.45))
                return max(scaled, termSim * 0.92)
            }
            return max(vecSim, termSim)
        }
        let benchmark = evaluateChinesePairs()
        if benchmark.passedContextualCheck,
           let va = rawContextualVector(for: ([lhs.label] + lhs.aliases.prefix(2)).joined(separator: " ")),
           let vb = rawContextualVector(for: ([rhs.label] + rhs.aliases.prefix(2)).joined(separator: " ")) {
            let rawCos = Self.cosine(va, vb)
            return max(rawCos, termSim * 0.92)
        }
        return termSim
    }

    /// 可选本机回环 Ollama 嵌入接口（仅允许 localhost/127.0.0.1/::1，绝不发往外部地址）。
    public func loopbackEmbedding(
        for text: String,
        baseURLString: String,
        model: String,
        session: URLSession = .shared
    ) async -> [Float]? {
        guard LLMConfiguration.isLoopback(baseURLString),
              let url = URL(string: baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/embeddings") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 3.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["model": model, "input": String(PrivacyEngine().redact(text).prefix(200))]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        request.httpBody = body
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let embedding = list.first?["embedding"] as? [Double],
              !embedding.isEmpty else {
            return nil
        }
        return Self.l2Normalized(embedding.map(Float.init))
    }

    // MARK: - Private Helpers

    private func rawContextualVector(for text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        loadContextualIfAvailableUnlocked()

        let hasHan = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let model = hasHan ? zhContextual : (enContextual ?? zhContextual)
        guard let model else { return nil }
        let lang: NLLanguage = hasHan ? .simplifiedChinese : .english
        guard let result = try? model.embeddingResult(for: trimmed, language: lang) else { return nil }

        var sum = Array(repeating: 0.0, count: model.dimension)
        var count = 0
        result.enumerateTokenVectors(in: trimmed.startIndex..<trimmed.endIndex) { tokenVec, _ in
            let limit = min(tokenVec.count, sum.count)
            for i in 0..<limit { sum[i] += tokenVec[i] }
            count += 1
            return true
        }
        guard count > 0 else { return nil }
        return Self.l2Normalized(sum.map { Float($0 / Double(count)) })
    }

    private func loadContextualIfAvailableUnlocked() {
        guard !didAttemptLoad else { return }
        didAttemptLoad = true
        if let zh = NLContextualEmbedding(language: .simplifiedChinese), zh.hasAvailableAssets {
            if (try? zh.load()) != nil {
                zhContextual = zh
            }
        }
        if let en = NLContextualEmbedding(language: .english), en.hasAvailableAssets {
            if (try? en.load()) != nil {
                enContextual = en
            }
        }
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Double = 0
        var na: Double = 0
        var nb: Double = 0
        for i in 0..<a.count {
            let x = Double(a[i])
            let y = Double(b[i])
            dot += x * y
            na += x * x
            nb += y * y
        }
        let denom = sqrt(na) * sqrt(nb)
        guard denom > 1e-9 else { return 0 }
        return dot / denom
    }

    public static func l2Normalized(_ v: [Float]) -> [Float] {
        var normSq: Double = 0
        for x in v { normSq += Double(x) * Double(x) }
        let norm = sqrt(normSq)
        guard norm > 1e-9 else { return v }
        return v.map { Float(Double($0) / norm) }
    }

    private static func meanCentered(_ map: [String: [Float]]) -> [String: [Float]] {
        guard let first = map.values.first, !first.isEmpty, map.count >= 2 else { return map }
        let dim = first.count
        var mean = Array(repeating: Double(0), count: dim)
        var validCount = 0
        for vec in map.values where vec.count == dim {
            for i in 0..<dim { mean[i] += Double(vec[i]) }
            validCount += 1
        }
        guard validCount >= 2 else { return map }
        for i in 0..<dim { mean[i] /= Double(validCount) }
        var output: [String: [Float]] = [:]
        for (k, vec) in map where vec.count == dim {
            let centered = (0..<dim).map { Float(Double(vec[$0]) - mean[$0]) }
            output[k] = l2Normalized(centered)
        }
        return output
    }

    /// 确定性特征哈希向量（128 维），用于在无 NL 资产的沙箱环境下提供稳定的回退余弦相似度。
    public static func hashedTermVector(for text: String, dimensions: Int = 128) -> [Float] {
        let terms = QuestionTerms.documentTerms(text)
        var vec = Array(repeating: Float(0), count: dimensions)
        guard !terms.isEmpty else { return vec }
        for term in terms {
            let hash = CognitionHash.sha256(term)
            let bytes = Array(hash.utf8)
            let bucket = bytes.prefix(4).reduce(0) { ($0 * 31 + Int($1)) % dimensions }
            let sign: Float = (bytes[4] % 2 == 0) ? 1.0 : -1.0
            let weight: Float = term.count >= 3 ? 1.5 : 1.0
            vec[bucket] += sign * weight
        }
        return l2Normalized(vec)
    }

    public static func termSimilarity(_ lhs: ConceptNode, _ rhs: ConceptNode) -> Double {
        let leftText = ([lhs.label] + lhs.aliases + lhs.evidence.prefix(2).map(\.quote)).joined(separator: " ")
        let rightText = ([rhs.label] + rhs.aliases + rhs.evidence.prefix(2).map(\.quote)).joined(separator: " ")
        let leftTerms = Set(QuestionTerms.topicTerms(leftText))
        let rightTerms = Set(QuestionTerms.topicTerms(rightText))
        guard !leftTerms.isEmpty, !rightTerms.isEmpty else { return 0 }
        let intersection = leftTerms.intersection(rightTerms)
        let denom = sqrt(Double(leftTerms.count * rightTerms.count))
        guard denom > 0 else { return 0 }
        let lexical = Double(intersection.count) / denom
        if let wordEmb = NLEmbedding.wordEmbedding(for: .simplifiedChinese) {
            var bestWordSim = 0.0
            for lt in leftTerms.prefix(6) where lt.count >= 2 {
                for rt in rightTerms.prefix(6) where rt.count >= 2 {
                    let dist = wordEmb.distance(between: lt, and: rt)
                    if dist < 1.8 {
                        bestWordSim = max(bestWordSim, max(0, 1.0 - dist / 2.0))
                    }
                }
            }
            return min(1.0, max(lexical, bestWordSim * 0.88 + lexical * 0.25))
        }
        return min(1.0, lexical)
    }
}
