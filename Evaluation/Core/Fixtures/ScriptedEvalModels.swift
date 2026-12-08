import CryptoKit
import Foundation
import RecallKit

public enum EvalFixtureID {
    /// Generates a deterministic UUID from a synthetic seed string (never uses real user data).
    public static func make(_ seed: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(("recall-eval-v1|" + seed).utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Deterministic offline model double for Grounding & AskAgent evaluation.
/// Never opens a network socket or reads credentials.
public struct ScriptedEvalResponder: LLMResponding {
    private let auditUnsupportedIndices: [Int]
    private let answerText: String
    private let planJSON: String

    public init(
        answerText: String = "",
        auditUnsupportedIndices: [Int] = [],
        planJSON: String = #"{"done":true,"calls":[]}"#
    ) {
        self.answerText = answerText
        self.auditUnsupportedIndices = auditUnsupportedIndices
        self.planJSON = planJSON
    }

    public func answer(to request: LLMRequest) async throws -> LLMAnswer {
        try Task.checkCancellation()
        switch request.purpose {
        case .answerVerification:
            let payload: [String: Any] = ["unsupported": auditUnsupportedIndices]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return LLMAnswer(content: String(decoding: data, as: UTF8.self), citedCaptureIDs: [])
        case .chatPlanning:
            return LLMAnswer(content: planJSON, citedCaptureIDs: [])
        default:
            return LLMAnswer(content: answerText, citedCaptureIDs: [])
        }
    }
}

/// Optional loopback-only adapter for `--live-local`.
/// Strictly refuses non-loopback hosts and never reads Keychain or real user archives.
public enum LoopbackLocalEvalError: LocalizedError {
    case nonLoopbackHost(String)
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackHost(let host):
            return "安全边界拦截：--live-local 仅允许连接本机回环地址（127.0.0.1 / localhost / ::1），拒绝访问 \(host)"
        case .invalidURL(let raw):
            return "无效的本机模型地址：\(raw)"
        }
    }
}

public struct LoopbackLocalEvalAdapter {
    public static func makeResponder(baseURLString: String, model: String) throws -> CompatibleLLM {
        guard let url = URL(string: baseURLString), let host = url.host?.lowercased() else {
            throw LoopbackLocalEvalError.invalidURL(baseURLString)
        }
        let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
        guard allowedHosts.contains(host) else {
            throw LoopbackLocalEvalError.nonLoopbackHost(host)
        }
        let config = LLMConfiguration(
            provider: .openAICompatible,
            baseURLString: baseURLString,
            model: model,
            apiKey: ""
        )
        return CompatibleLLM(configuration: config, apiKey: "")
    }
}
