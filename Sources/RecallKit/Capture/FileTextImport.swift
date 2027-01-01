import Foundation
import AppKit
import PDFKit
import UniformTypeIdentifiers

public enum FileTextImportError: LocalizedError {
    case unsupported, unreadable, empty, tooLarge
    public var errorDescription: String? {
        let description = switch self {
        case .unsupported: "不支持这种文件。可以拖入图片、PDF、纯文本或 Markdown。"
        case .unreadable: "无法读取这个文件。"
        case .empty: "文件中没有可识别的文字。"
        case .tooLarge: "文件超过 25 MB，未导入。"
        }
        return RecallLocalization.text(description)
    }
}

/// Turns a file the user dropped into text. Only text is kept: the original file is never copied
/// into the archive, and images are recognized on this Mac.
public struct FileTextImporter: Sendable {
    public static let maximumBytes = 25 * 1024 * 1024
    public static let maximumPDFPages = 200
    private let recognizer: any TextRecognizing
    public init(recognizer: any TextRecognizing = VisionTextRecognizer()) { self.recognizer = recognizer }

    public enum Kind: Sendable, Equatable { case image, pdf, text }

    public static func kind(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .plainText) || type.conforms(to: .sourceCode) || ["md", "markdown", "csv", "log"].contains(url.pathExtension.lowercased()) { return .text }
        return nil
    }

    public struct Preview: Sendable {
        public let text: String
        public let omittedPages: Int
        public let unreadablePages: Int
        public let truncated: Bool
    }

    public func text(from url: URL) async throws -> String {
        try await preview(from: url).text
    }

    public func preview(from url: URL) async throws -> Preview {
        try Task.checkCancellation()
        var omitted = 0, unreadable = 0
        var truncated = false
        guard let kind = Self.kind(of: url) else { throw FileTextImportError.unsupported }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maximumBytes else { throw FileTextImportError.tooLarge }
        let text: String
        switch kind {
        case .text:
            guard let data = try? Data(contentsOf: url) else { throw FileTextImportError.unreadable }
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
        case .pdf:
            guard let document = PDFDocument(url: url) else { throw FileTextImportError.unreadable }
            guard !document.isLocked else { throw FileTextImportError.unreadable }
            var parts: [String] = []
            var bytes = 0
            let count = min(document.pageCount, Self.maximumPDFPages)
            omitted = document.pageCount - count
            for index in 0..<count {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { unreadable += 1; continue }
                var value = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if value.isEmpty {
                    let imageData = autoreleasepool {
                        page.thumbnail(of: CGSize(width: 1600, height: 2100), for: .mediaBox).tiffRepresentation
                    }
                    if let imageData {
                        value = (try? await recognizer.recognizeText(in: imageData, context: .document)) ?? ""
                    }
                    try Task.checkCancellation()
                    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        unreadable += 1
                        continue
                    }
                }
                parts.append(value)
                bytes += value.utf8.count + 1
                if bytes > 250_000 {
                    omitted += count - index - 1
                    break
                }
            }
            text = parts.joined(separator: "\n")
        case .image:
            guard let data = try? Data(contentsOf: url) else { throw FileTextImportError.unreadable }
            text = try await recognizer.recognizeText(in: data, context: .document)
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw FileTextImportError.empty }
        var limited = String(clean.prefix(240_000))
        if limited.utf8.count > 250_000 {
            var bytes = limited.utf8.prefix(250_000)
            while !bytes.isEmpty && String(bytes: bytes, encoding: .utf8) == nil {
                    bytes = bytes.dropLast()
                }
            limited = String(decoding: bytes, as: UTF8.self)
        }
        truncated = limited.utf8.count < clean.utf8.count
        return Preview(text: limited, omittedPages: omitted, unreadablePages: unreadable, truncated: truncated)
    }
}
