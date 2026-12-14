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
    /// UTF-8 caps beside the character caps: one character can hold thousands of scalars.
    static let paragraphBytes = 4 * paragraphLimit, formulaBytes = 4 * formulaLimit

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
        guard raw.utf8.count <= paragraphBytes else { return nil }
        let s = Array(raw)
        guard s.count <= paragraphLimit else { return nil }
        func has(_ token: String, at index: Int) -> Bool {
            index + token.count <= s.count && s[index..<index + token.count].elementsEqual(token)
        }
        func digit(_ j: Int) -> Bool { j < s.count && s[j].unicodeScalars.first?.properties.generalCategory == .decimalNumber }
        /// A price (`$5`, `$.50`): neither opens nor closes a formula.
        func price(_ j: Int) -> Bool { s[j] == "$" && (digit(j + 1) || j + 1 < s.count && s[j + 1] == "." && digit(j + 2)) }
        /// Where the scan for `close` starting at an index stops (stepping over escaped characters), or -1. Built once
        /// per closer, so a paragraph of unclosed openers costs one pass rather than one scan per opener.
        var closers: [String: [Int]] = [:]
        func closer(_ close: String, from start: Int) -> Int {
            if closers[close] == nil {
                var next = [Int](repeating: -1, count: s.count + 2)
                for p in stride(from: s.count - 1, through: 0, by: -1) {
                    if has(close, at:p) && (close != "$" || !price(p)) { next[p] = p }
                    else if close == "$" && (s[p].isNewline || s[p] == "`" || price(p)) { next[p] = -1 }   // a price ends the search
                    else { next[p] = next[p + (s[p] == "\\" ? 2 : 1)] }
                }
                closers[close] = next
            }
            return closers[close]![start]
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
            else if price(i) {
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
            let start = i + close.count, end = closer(close, from:start)
            guard end > start, end - start <= formulaLimit, close != "$" || !s[end - 1].isWhitespace,
                  String(s[start..<end]).utf8.count <= formulaBytes else {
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

    /// A formula image's pixel size, or nil past 4 million pixels (16 MB of RGBA) or 8192 a side: the source shows instead.
    public static func bitmap(width: Double, height: Double, scale: Double) -> (width: Int, height: Int)? {
        let w = (width * scale).rounded(.up), h = (height * scale).rounded(.up)
        guard w.isFinite, h.isFinite, w >= 1, h >= 1, w <= 8192, h <= 8192, w * h <= 4_000_000 else { return nil }
        return (Int(w), Int(h))
    }

    // MARK: What SwiftMath may see

    /// The TeX to hand SwiftMath (1.7.3), or nil to show the formula's source instead. SwiftMath traps on a row break or
    /// cell break that a nested group or argument reads, on a character of more than one scalar, and on laying out
    /// some colour groups, and it silently drops characters it has no glyph for; a trap on a reply would repeat each
    /// time its chat opens. So only a conservative subset gets through: single-scalar characters it draws, common
    /// Unicode symbols rewritten as TeX, colour commands dropped (their content stays), and breaks only at the top of an
    /// environment or the formula.
    public static func safeTeX(_ tex: String) -> String? {
        guard tex.utf8.count <= formulaBytes else { return nil }
        var out = "", sup = "", sub = ""
        func flush() {
            if !sup.isEmpty { out += "^{" + sup + "}"; sup = "" }
            if !sub.isEmpty { out += "_{" + sub + "}"; sub = "" }
        }
        for ch in tex.precomposedStringWithCanonicalMapping {
            if let d = superscripts[ch] { if !sub.isEmpty { flush() }; sup.append(d); continue }
            if let d = subscripts[ch] { if !sup.isEmpty { flush() }; sub.append(d); continue }
            flush()
            if ch.isNewline || ch == "\t" { out += " "; continue }
            guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return nil }
            if (0x20...0x7E).contains(v) || (0x410...0x44F).contains(v) || accented.contains(ch) { out.append(ch) }
            else if let tex = symbols[ch] { out += tex }
            else { return nil }
        }
        flush()
        guard out.utf8.count <= formulaBytes else { return nil }
        return structured(out)
    }

    static let superscripts: [Character: Character] = ["⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9"]
    static let subscripts: [Character: Character] = ["₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9"]
    /// Letters SwiftMath draws besides ASCII and Cyrillic.
    static let accented = Set("áéíóúýàèìòùâêîôûäëïöüÿãñõçøåæœßÁÉÍÓÚÝÀÈÌÒÙÂÊÎÔÛÄËÏÖÜÃÑÕÇØÅÆŒ")
    /// Unicode a model writes in TeX, as TeX. Braces keep a command apart from a letter after it. No final sigma:
    /// SwiftMath 1.7.3's `\varsigma` draws ρ.
    static let symbols: [Character: String] = {
        var map: [Character: String] = ["≤": "\\leq", "≥": "\\geq", "≠": "\\neq", "±": "\\pm", "∓": "\\mp", "×": "\\times", "÷": "\\div",
            "·": "\\cdot", "⋅": "\\cdot", "∞": "\\infty", "→": "\\rightarrow", "←": "\\leftarrow", "↔": "\\leftrightarrow",
            "⇒": "\\Rightarrow", "⇔": "\\Leftrightarrow", "≈": "\\approx", "≡": "\\equiv", "∈": "\\in", "∉": "\\notin",
            "⊂": "\\subset", "⊆": "\\subseteq", "∪": "\\cup", "∩": "\\cap", "∀": "\\forall", "∃": "\\exists", "∂": "\\partial",
            "∇": "\\nabla", "∑": "\\sum", "∏": "\\prod", "∫": "\\int", "…": "\\ldots",
            "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta", "ε": "\\varepsilon", "ϵ": "\\epsilon", "ζ": "\\zeta",
            "η": "\\eta", "θ": "\\theta", "ϑ": "\\vartheta", "ι": "\\iota", "κ": "\\kappa", "λ": "\\lambda", "μ": "\\mu", "ν": "\\nu",
            "ξ": "\\xi", "π": "\\pi", "ϖ": "\\varpi", "ρ": "\\rho", "ϱ": "\\varrho", "σ": "\\sigma", "τ": "\\tau",
            "υ": "\\upsilon", "φ": "\\varphi", "ϕ": "\\phi", "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega", "Γ": "\\Gamma", "Δ": "\\Delta",
            "Θ": "\\Theta", "Λ": "\\Lambda", "Ξ": "\\Xi", "Π": "\\Pi", "Σ": "\\Sigma", "Υ": "\\Upsilon", "Φ": "\\Phi", "Ψ": "\\Psi",
            "Ω": "\\Omega", "′": "^{\\prime}", "″": "^{\\prime\\prime}", "°": "^{\\circ}"].mapValues { $0.hasPrefix("\\") ? "{" + $0 + "}" : $0 }
        for (greek, latin) in zip("ΑΒΕΖΗΙΚΜΝΟΡΤΧο", "ABEZHIKMNOPTXo") { map[greek] = String(latin) }
        for space in "\u{00A0}\u{2002}\u{2003}\u{2009}\u{200A}\u{202F}" { map[space] = " " }
        for minus in "−–" { map[minus] = "-" }
        return map
    }()

    /// SwiftMath's commands that read arguments (beyond `\sqrt`'s optional degree): fonts, accents, and the rest.
    static let oneArgument: Set = ["mathnormal", "mathrm", "textrm", "rm", "mathbf", "bf", "textbf", "mathcal", "cal", "mathtt", "texttt",
        "mathit", "textit", "mit", "mathsf", "textsf", "mathfrak", "frak", "mathbb", "mathbfit", "bm", "text", "grave", "acute", "hat",
        "tilde", "bar", "breve", "dot", "ddot", "check", "vec", "widehat", "widetilde", "overline", "underline"]
    static let maxDepth = 32

    /// Follows the parse SwiftMath will make: which group, `\left…\right`, `\sqrt[…]` or environment each token is
    /// in, and which command arguments are still unread. A row break (`\\`, `\cr`) or cell break (`&`) passes only
    /// at the top of an environment or of the formula with no argument pending; `\right`, `\end`, `]` and `\over`
    /// likewise. Colour commands go, with their colour. Nil for anything else this does not follow.
    static func structured(_ tex: String) -> String? {
        enum Frame: Equatable {
            case top, group, bracket, left, env(String)
            var breaks: Bool { if case .env = self { return true }; return self == .top }
        }
        struct Level { let frame: Frame; let argument: Bool; var waiting: [Int] = [] }
        let s = Array(tex)
        var levels = [Level(frame:.top, argument:false)], out = "", i = 0
        var last: Level { levels[levels.count - 1] }
        var breaks: Bool { last.waiting.isEmpty && last.frame.breaks }
        /// As SwiftMath skips before a delimiter, an environment's or a colour's name: spaces and anything not ASCII.
        func skipSpaces() { while i < s.count, !(0x21...0x7E).contains(s[i].unicodeScalars.first!.value) { i += 1 } }
        func letters() -> String {
            var name = ""
            while i < s.count, s[i].isLowercase || s[i].isUppercase { name.append(s[i]); i += 1 }
            return name
        }
        func expect(_ c: Character) -> Bool {
            skipSpaces()
            guard i < s.count, s[i] == c else { return false }
            i += 1
            return true
        }
        /// An argument, or an atom, was read: the command waiting for it takes it, and so on up while each completes.
        func took() {
            while let n = levels[levels.count - 1].waiting.popLast() {
                if n > 1 { levels[levels.count - 1].waiting.append(n - 1); return }
            }
        }
        func open(_ frame: Frame, argument: Bool) -> Bool {
            levels.append(Level(frame:frame, argument:argument))
            return levels.count + levels.reduce(0) { $0 + $1.waiting.count } <= maxDepth
        }
        func close() { if levels.removeLast().argument { took() } }
        func waits(_ n: Int) -> Bool {
            levels[levels.count - 1].waiting.append(n)
            return levels.count + levels.reduce(0) { $0 + $1.waiting.count } <= maxDepth
        }
        func delimiter() -> Bool {
            skipSpaces()
            guard i < s.count else { return false }
            i += 1
            if s[i - 1] == "\\" { _ = command() }
            return true
        }
        func command() -> String {
            if i < s.count, "{}$#%_| ,>;!\\".contains(s[i]) { i += 1; return String(s[i - 1]) }
            return letters()
        }
        func environment() -> String? {
            guard expect("{") else { return nil }
            skipSpaces()
            let name = letters()
            return !name.isEmpty && expect("}") ? name : nil
        }
        while i < s.count {
            let at = i, c = s[i]
            i += 1
            switch c {
            case " ", "#", "$", "%", "~": break      // SwiftMath skips these: they fill no argument
            case "{": guard open(.group, argument:!last.waiting.isEmpty) else { return nil }
            case "}":
                levels[levels.count - 1].waiting = []    // an unread argument ends empty at a closing brace
                guard last.frame == .group else { return nil }
                close()
            case "^", "_":
                levels[levels.count - 1].waiting = []
                guard waits(1) else { return nil }
            case "&": guard breaks else { return nil }
            case "]" where last.frame == .bracket:
                guard last.waiting.isEmpty else { return nil }
                close()
            case "\\":
                let name = command()
                switch name {
                case "": return nil
                case "\\", "cr": guard breaks else { return nil }
                case "over", "atop", "choose", "brack", "brace": guard last.waiting.isEmpty else { return nil }
                case "limits", "nolimits": break
                case "color", "textcolor", "colorbox":
                    guard expect("{") else { return nil }
                    skipSpaces()
                    while i < s.count, s[i] == "#" || s[i].isASCII && (s[i].isLetter || s[i].isNumber) { i += 1 }
                    guard expect("}") else { return nil }
                    out += " "
                    continue
                case "left": guard open(.left, argument:!last.waiting.isEmpty), delimiter() else { return nil }
                case "right":
                    guard last.frame == .left, last.waiting.isEmpty, delimiter() else { return nil }
                    close()
                case "begin": guard let env = environment(), open(.env(env), argument:!last.waiting.isEmpty) else { return nil }
                case "end":
                    guard case .env(let env) = last.frame, last.waiting.isEmpty, environment() == env else { return nil }
                    close()
                case "frac", "binom": guard waits(2) else { return nil }
                case "sqrt":
                    guard waits(1) else { return nil }
                    if i < s.count, s[i] == "[" {
                        i += 1
                        guard open(.bracket, argument:false) else { return nil }
                    }
                case _ where oneArgument.contains(name): guard waits(1) else { return nil }
                default: took()   // a symbol; SwiftMath refuses an unknown name
                }
            default: took()
            }
            out += String(s[at..<i])
        }
        return levels.count == 1 ? out : nil
    }
}
