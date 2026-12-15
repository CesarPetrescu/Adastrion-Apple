// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Markdown

/// Block layout from the GFM parser. Preserve each inline source span for MathText
/// (serializing the syntax tree again would consume LaTeX escapes).
public enum ChatBlock: Equatable, Sendable {
    public enum Column: Sendable { case left, center, right }
    case paragraph(String), title(Int, String), code(String, String), rule
    case group(String, [ChatBlock]), grid([Column], [[String]])
    public static func parse(_ raw: String) -> [ChatBlock] {
        let text = raw.replacingOccurrences(of:"\r\n", with:"\n").replacingOccurrences(of:"\r", with:"\n")
        guard text.utf8.count <= 512 * 1024 else { return [.paragraph(raw)] }
        let lines = text.split(separator:"\n",omittingEmptySubsequences:false)
        func inline(_ node: Markup) -> String {
            let spans: [Markup] = node is Table.Cell ? [node] : Array(node.children)
            guard let first = spans.first?.range?.lowerBound,
                  let last = spans.last?.range?.upperBound,
                  first.line > 0, last.line <= lines.count, last.line >= first.line else {
                return node.children.map { $0.format() }.joined()
            }
            return (first.line...last.line).map { line in
                let bytes = lines[line - 1].utf8
                let start = line == first.line ? max(0, first.column - 1) : 0
                let end = line == last.line ? last.column - 1 : bytes.count
                return String(decoding: bytes.prefix(max(0,end)).dropFirst(start),as:UTF8.self)
            }.joined(separator:"\n")
        }
        func blocks(_ node: Markup, _ depth: Int) -> [ChatBlock] {
            var out: [ChatBlock] = []
            for part in node.children {
                switch part {
                case let p as Paragraph: out.append(.paragraph(inline(p)))
                case let h as Heading: out.append(.title(h.level,inline(h)))
                case let code as CodeBlock: out.append(.code(code.language ?? "",code.code))
                case is ThematicBreak: out.append(.rule)
                case let table as Table:
                    let columns: [Column] = table.columnAlignments.map {
                        switch $0 { case .center: return .center; case .right: return .right; default: return .left }
                    }
                    func cell(_ value: Table.Cell) -> String { inline(value).trimmingCharacters(in:.whitespaces).replacingOccurrences(of:"\\|",with:"|") }
                    out.append(.grid(columns, [table.head.cells.map(cell)] + table.body.rows.map { $0.cells.map(cell) }))
                case is BlockQuote where depth < 10: out.append(.group("",blocks(part,depth + 1)))
                case is OrderedList, is UnorderedList:
                    let first = (part as? OrderedList)?.startIndex
                    for (n,item) in part.children.enumerated() {
                        let label = (item as? ListItem)?.checkbox.map { $0 == .checked ? "☑" : "☐" }
                            ?? first.map { "\($0 + UInt(n))." } ?? "•"
                        out.append(.group(label,depth < 10 ? blocks(item,depth + 1) : [.paragraph(item.format())]))
                    }
                default: out.append(.paragraph(part.format()))
                }
            }
            return out
        }
        return blocks(Document(parsing:text),0)
    }
}
