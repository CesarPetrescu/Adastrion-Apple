// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A piece of chat Markdown: text to style as before, or a TeX formula.
public enum MathSegment: Equatable, Sendable {
    case text(String)
    case formula(String, display: Bool)
}

/// Finds TeX in chat text by the Android rules: `$…$` and `\(…\)` inline, `$$…$$` and `\[…\]` display.
/// Code spans, escaped dollars, prices (`$5`) and unfinished formulas stay text.
public enum MathText {
    /// The app stands this in for an inline formula while it styles the Markdown around it,
    /// so text that already holds one gets no math.
    public static let mark: Character = "\u{FFFC}"
    static let paragraphLimit = 32_768, formulaLimit = 4_096, formulasPerParagraph = 64

    /// Splits Markdown text without code fences, paragraph by paragraph. Text with no formula comes back unchanged
    /// as one text segment; neighbouring text segments are merged.
    public static func segments(_ text: String) -> [MathSegment] {
        guard !text.contains(mark), text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return [.text(text)] }
        var out: [MathSegment] = [], start = text.startIndex
        func add(_ segment: MathSegment) {
            if case .text(let more) = segment, case .text(let last)? = out.last { out[out.count - 1] = .text(last + more) }
            else { out.append(segment) }
        }
        func addParagraph(to end: String.Index) {
            let part = String(text[start..<end])
            (paragraph(part) ?? [.text(part)]).forEach(add)
        }
        for match in blankLines.matches(in:text, range:NSRange(text.startIndex..., in:text)) {
            guard let range = Range(match.range, in:text) else { continue }
            addParagraph(to:range.lowerBound)
            add(.text(String(text[range])))
            start = range.upperBound
        }
        addParagraph(to:text.endIndex)
        return out
    }
    private static let blankLines = try! NSRegularExpression(pattern:#"\n(?:[ \t]*\n)+"#)

    /// One paragraph's segments, or nil when it has no formula or breaks a limit.
    static func paragraph(_ raw: String) -> [MathSegment]? {
        let s = Array(raw)
        guard s.count <= paragraphLimit else { return nil }
        func has(_ token: String, at index: Int) -> Bool {
            index + token.count <= s.count && s[index..<index + token.count].elementsEqual(token)
        }
        var out: [MathSegment] = [], text = "", count = 0, i = 0
        while i < s.count {
            if s[i] == "`" {
                // A code span of n backticks runs to the next n backticks; unclosed, only the backticks are copied.
                var n = i + 1
                while n < s.count, s[n] == "`" { n += 1 }
                let ticks = String(s[i..<n])
                var next = n
                while next < s.count, !has(ticks, at:next) { next += 1 }
                next = next < s.count ? next + ticks.count : n
                text += String(s[i..<next])
                i = next
                continue
            }
            let close: String
            if has("\\(", at:i) { close = "\\)" }
            else if has("\\[", at:i) { close = "\\]" }
            else if s[i] == "\\", i + 1 < s.count {
                text += s[i + 1] == "$" ? "$" : String(s[i...i + 1])
                i += 2
                continue
            }
            else if has("$$", at:i) { close = "$$" }
            else if s[i] == "$", i + 1 < s.count, s[i + 1].unicodeScalars.first?.properties.generalCategory == .decimalNumber {
                text += "$"
                i += 1
                continue
            }
            else if s[i] == "$", i + 1 < s.count, !s[i + 1].isWhitespace { close = "$" }
            else {
                text.append(s[i])
                i += 1
                continue
            }
            let start = i + close.count
            var end = start
            while end < s.count, end - start <= formulaLimit, !has(close, at:end) {
                if close == "$", s[end].isNewline || s[end] == "`" { break }
                end += s[end] == "\\" ? 2 : 1
            }
            guard has(close, at:end), end > start, end - start <= formulaLimit,
                  close != "$" || !s[end - 1].isWhitespace else {
                text += String(s[i..<start])
                i = start
                continue
            }
            if count == formulasPerParagraph { return nil }
            count += 1
            if !text.isEmpty { out.append(.text(text)) }
            text = ""
            out.append(.formula(String(s[start..<end]).trimmingCharacters(in:.whitespacesAndNewlines),
                                display:close == "$$" || close == "\\]"))
            i = end + close.count
        }
        guard count > 0 else { return nil }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }
}
