import Foundation
import PDFKit

enum LocalDocumentReader {
    static func read(_ url: URL) throws -> (text: String, pages: Int) {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8 * 1024 * 1024 else { throw AssistantError.message("单个文件不能超过 8 MB，请使用较小的文字版资料。") }
        let data = try Data(contentsOf: url)
        guard data.count <= 8 * 1024 * 1024 else { throw AssistantError.message("文件超过 8 MB。") }
        if url.pathExtension.lowercased() != "pdf" {
            let bytes = [UInt8](data.prefix(2))
            let encoding: String.Encoding = bytes == [255, 254] ? .utf16LittleEndian : bytes == [254, 255] ? .utf16BigEndian : .utf8
            guard let decoded = String(data: data, encoding: encoding) else { throw AssistantError.message("文本编码无法识别，请另存为 UTF-8 的 TXT 或 Markdown。") }
            let text = decoded.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
            guard !text.isEmpty, !text.contains("\0") else { throw AssistantError.message("文件没有有效文字，请检查文件格式。") }
            guard text.utf16.count <= 200000 else { throw AssistantError.message("文字超过单份 20 万字符限制，请拆分资料。") }
            return (text, 0)
        }
        guard let doc = PDFDocument(data: data) else { throw AssistantError.message("PDF 已损坏或格式无效，请重新导出。") }
        guard !doc.isLocked else { throw AssistantError.message("PDF 有密码保护，请解锁后再添加。") }
        guard doc.pageCount <= 100 else { throw AssistantError.message("PDF 超过 100 页，请拆分资料。") }
        var parts: [String] = []; var length = 0; var characters = 0
        for index in 0..<doc.pageCount {
            let text = (doc.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            characters += text.filter { !$0.isWhitespace }.count
            let part = "PAGE \(index + 1)\n" + (text.isEmpty ? "[本页没有可提取文字，可能是图片或空白页]" : text)
            length += part.utf16.count
            guard length <= 200000 else { throw AssistantError.message("PDF 文字超过单份 20 万字符限制，请拆分资料。") }
            parts.append(part)
        }
        guard characters >= 40 else { throw AssistantError.message("PDF 没有足够的可提取文字。扫描版需先进行文字识别（OCR），再重新添加。") }
        return (parts.joined(separator: "\n\n"), doc.pageCount)
    }
}
