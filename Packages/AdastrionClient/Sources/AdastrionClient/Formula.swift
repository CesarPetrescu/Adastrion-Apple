// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The formula language of generated visuals (show_ui): arithmetic over input values, parsed and evaluated here,
/// never run as code. Web and Android follow the same rules. Where text is drawn, a failing formula shows "—".
public enum Formula {
    /// A formula result. Nothing converts implicitly between the three kinds.
    public enum Value: Equatable {
        case number(Double), text(String), bool(Bool)
        var isText: Bool { if case .text = self { true } else { false } }
    }
    public typealias Env = [String: Value]
    public struct Failure: Error, Equatable { public let message: String }

    static let functions: [String: ClosedRange<Int>] = ["round": 1...2, "floor": 1...1, "ceil": 1...1, "abs": 1...1,
        "sqrt": 1...1, "pow": 2...2, "min": 1...20, "max": 1...20, "clamp": 3...3, "log": 1...1, "exp": 1...1, "num": 2...2, "if": 3...3]
    static let constants = ["pi": Double.pi, "e": 2.718281828459045]
    static let reserved = Set(functions.keys).union(["x", "pi", "e", "true", "false"])
    static let currencies: Set = ["$", "€", "£", "¥", "₹", "₩", "₽", "₺", "₪", "฿", "₦", "₱", "R$", "A$", "C$", "CHF", "kr"]
    static let digits = "0123456789".unicodeScalars, letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_".unicodeScalars
    /// Rounds half up; the excess absorbs binary artifacts such as 2.345 * 100 = 234.49999999999997.
    static let half = 0.5 + 1e-9
    /// UTF-8 caps on text a spec builds: one value or one filled-in template, and all named values together.
    /// Past one, that value or field fails ("—") instead of growing; doubling a string 30 times would need 4 GiB.
    static let textBytes = 65_536, valueBytes = 262_144

    // MARK: Values and text

    /// The value of a formula, which may also be wrapped in {{ }}.
    public static func evaluate(_ source: String, _ env: Env) throws -> Value {
        try eval(compile(source), env)
    }

    /// A formula's tree, without the {{ }} it may be wrapped in: parse once, evaluate it for many environments.
    static func compile(_ source: String) throws -> Node {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return try parse(trimmed.hasPrefix("{{") && trimmed.hasSuffix("}}") ? String(trimmed.dropFirst(2).dropLast(2)) : source)
    }

    /// Replaces each {{formula}} in text with its value; a failing formula shows "—".
    public static func interpolate(_ text: String, _ env: Env) -> String {
        var out = "", rest = text[...], filled = false
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            filled = true
            out += rest[..<open.lowerBound]
            out += (try? display(eval(parse(String(rest[open.upperBound..<close.lowerBound])), env))) ?? "—"
            guard out.utf8.count <= textBytes else { return "—" }
            rest = rest[close.upperBound...]
        }
        out += rest
        return filled && out.utf8.count > textBytes ? "—" : out
    }

    /// A text field with its {{formulas}} filled in; a plain number or yes/no shows as its value. Empty otherwise.
    public static func show(_ field: Any?, _ env: Env) -> String {
        switch value(field) {
        case .text(let text): return interpolate(text, env)
        case let v?: return (try? display(v)) ?? "—"
        case nil: return ""
        }
    }

    /// A number-or-formula field (chart values, points, domain): a finite number, or nil when it can't be computed.
    public static func number(_ field: Any?, _ env: Env) -> Double? {
        switch value(field) {
        case .number(let n): return n.isFinite ? n : nil
        case .text(let source):
            guard case .number(let n)? = try? evaluate(source, env), n.isFinite else { return nil }
            return n
        default: return nil
        }
    }

    /// A JSON string, number or boolean as a value; JSON true/false are booleans and 0/1 stay numbers.
    public static func value(_ json: Any?) -> Value? {
        if let text = json as? String { return .text(text) }
        guard let number = json as? NSNumber else { return nil }
        #if canImport(Darwin)
        let boolean = CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        let boolean = String(cString: number.objCType) == "c"
        #endif
        return boolean ? .bool(number.boolValue) : .number(number.doubleValue)
    }

    /// Numbers as formatNumber shows them, yes/no as "Yes"/"No", text unchanged.
    public static func display(_ v: Value) throws -> String {
        switch v {
        case .number(let n): return try format(n)
        case .bool(let b): return b ? "Yes" : "No"
        case .text(let s): return s
        }
    }

    /// Number text without locale: up to `decimals` places (exactly that many when `exact`), and thousands
    /// separators only from five integer digits on, so years stay "2026".
    public static func format(_ x: Double, decimals: Int = 2, exact: Bool = false) throws -> String {
        guard x.isFinite else { throw Failure(message: "Result is not a finite number") }
        guard abs(x) < 1e15 else { throw Failure(message: "Number is too large to show") }
        var d = decimals
        while d > 0 && abs(x) * pow(10, Double(d)) >= 9e15 { d -= 1 }
        let p = pow(10, Double(d)), r = (abs(x) * p + half).rounded(.down), whole = (r / p).rounded(.down)
        var fraction = d > 0 ? String(Int64(r - whole * p)) : ""
        fraction = String(repeating: "0", count: max(0, d - fraction.count)) + fraction
        if !exact { while fraction.hasSuffix("0") { fraction.removeLast() } }
        var integer = String(Int64(whole))
        if integer.count >= 5 {
            for at in stride(from: integer.count - 3, to: 0, by: -3) { integer.insert(",", at: integer.index(integer.startIndex, offsetBy: at)) }
        }
        return (x < 0 && r != 0 ? "-" : "") + integer + (fraction.isEmpty ? "" : "." + fraction)
    }

    /// A readout with its unit: currencies go first ("$1900", "-€12.5"), "%" attaches, other units follow a space.
    public static func withUnit(_ n: Double, _ unit: String) -> String {
        let shown = (try? format(n)) ?? "—"
        if unit.isEmpty { return shown }
        if currencies.contains(unit) { return shown.hasPrefix("-") ? "-" + unit + shown.dropFirst() : unit + shown }
        return unit == "%" ? shown + "%" : shown + " " + unit
    }

    // MARK: Specs

    /// Inputs plus the named values computed from them in dependency order (by name among the ready ones, so the result
    /// never depends on hashing). A failing or circular value, one named like an input, or text past the shared budget
    /// is left out (so formulas using it show "—") and listed in `failed`; numbers and yes/no never use the budget.
    public static func values(_ formulas: [String: Any], _ inputs: Env) -> (env: Env, failed: Set<String>) {
        var env = inputs, failed = Set<String>(), pending: [String: Node] = [:], bytes = 0
        for (name, source) in formulas {
            if inputs[name] == nil, let source = source as? String, let node = try? parse(source) { pending[name] = node } else { failed.insert(name) }
        }
        var progress = true
        while progress && !pending.isEmpty {
            progress = false
            for name in pending.keys.sorted() {
                guard let node = pending[name], names(node).allSatisfy({ $0 == name || pending[$0] == nil }) else { continue }
                pending[name] = nil
                progress = true
                guard let v = try? eval(node, env) else { failed.insert(name); continue }
                if case .text(let text) = v {
                    guard bytes + text.utf8.count <= valueBytes else { failed.insert(name); continue }
                    bytes += text.utf8.count
                }
                env[name] = v
            }
        }
        return (env, failed.union(pending.keys))
    }

    /// The environment a spec's text is drawn with: starting inputs, the user's changes over them, then `values`.
    public static func environment(_ spec: Record, touched: Env = [:]) -> Env {
        values(spec.object("values").fields, inputs(spec).merging(touched) { $1 }).env
    }

    /// Each input's starting value by id: the spec's value, else a select's first option, a number's min, then 0.
    public static func inputs(_ spec: Record) -> Env {
        var env: Env = [:]
        let blocks = spec.records("blocks").flatMap { b in
            [b] + (b.text("type") == "tabs" ? b.records("tabs") : b.text("type") == "columns" ? b.records("columns") : []).flatMap { $0.records("blocks") }
        }
        for b in blocks where b.text("type") == "input" && isName(b.text("id")) {
            let start = value(b.fields["value"])
            switch b.text("kind") {
            case "toggle": env[b.text("id")] = .bool(start == .bool(true))
            case "select": env[b.text("id")] = .text(b.fields["value"] as? String ?? options(b).first?.value ?? "")
            default:
                if case .number(let n)? = start { env[b.text("id")] = .number(n) }
                else if case .number(let n)? = value(b.fields["min"]) { env[b.text("id")] = .number(n) }
                else { env[b.text("id")] = .number(0) }
            }
        }
        return env
    }

    /// A select's options; each is a string or {value, label}.
    public static func options(_ block: Record) -> [(value: String, label: String)] {
        (block.fields["options"] as? [Any] ?? []).compactMap { option -> (value: String, label: String)? in
            if let text = option as? String { return (text, text) }
            let o = Record(option as? [String: Any] ?? [:])
            guard let value = o.fields["value"] as? String else { return nil }
            return (value, o.text("label", value))
        }
    }

    /// The points of a function series `fn` of x over a chart domain {from, to, step}, at most 501 of them;
    /// points that fail or aren't numbers are left out.
    public static func curve(_ fn: String, domain: Record, _ env: Env) -> [(x: Double, y: Double)] {
        guard let from = number(domain.fields["from"], env), let to = number(domain.fields["to"], env),
              let step = number(domain.fields["step"], env), step > 0, to > from else { return [] }
        guard let series = try? compile(fn) else { return [] }
        var out: [(x: Double, y: Double)] = [], scope = env
        for i in 0...500 {
            let x = from + Double(i) * step
            guard x <= to + step * 1e-9 else { break }
            scope["x"] = .number(x)
            if case .number(let y)? = try? eval(series, scope), y.isFinite { out.append((x, y)) }
        }
        return out
    }

    static func isName(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, !digits.contains(first), id.unicodeScalars.count <= 32, !reserved.contains(id) else { return false }
        return id.unicodeScalars.allSatisfy { letters.contains($0) || digits.contains($0) }
    }

    // MARK: Parsing

    indirect enum Node {
        case value(Value), name(String), unary(String, Node), binary(String, Node, Node), cond(Node, Node, Node), call(String, [Node])
    }

    static func tokens(_ source: String) throws -> [String] {
        guard source.utf16.count <= 600 else { throw Failure(message: "Formula is longer than 600 characters") }
        let s = Array(source.unicodeScalars)
        func digit(_ j: Int) -> Bool { j < s.count && digits.contains(s[j]) }
        func skipDigits(_ j: Int) -> Int { var j = j; while digit(j) { j += 1 }; return j }
        var out: [String] = [], i = 0
        while i < s.count {
            if s[i].properties.isWhitespace { i += 1; continue }
            var j = i + 1
            if digit(i) || s[i] == "." && digit(i + 1) {
                j = skipDigits(s[i] == "." ? i + 1 : i)
                if s[i] != ".", j < s.count, s[j] == ".", digit(j + 1) { j = skipDigits(j + 1) }
                if j < s.count, s[j] == "e" || s[j] == "E" {
                    let sign = j + 1 < s.count && (s[j + 1] == "+" || s[j + 1] == "-") ? j + 2 : j + 1
                    if digit(sign) { j = skipDigits(sign) }
                }
            } else if letters.contains(s[i]) {
                while j < s.count, letters.contains(s[j]) || digits.contains(s[j]) { j += 1 }
            } else if s[i] == "'" || s[i] == "\"" {
                guard let close = s[(i + 1)...].firstIndex(of: s[i]) else { throw Failure(message: "Unclosed text") }
                j = close + 1
            } else if i + 1 < s.count, ["<=", ">=", "==", "!=", "&&", "||"].contains(String(s[i]) + String(s[i + 1])) {
                j = i + 2
            } else if !"-+*/%^<>!?:(),".unicodeScalars.contains(s[i]) {
                throw Failure(message: "Unexpected \"\(s[i])\"")
            }
            out.append(String(String.UnicodeScalarView(s[i..<j])))
            i = j
        }
        return out
    }

    static func parse(_ source: String) throws -> Node {
        var parser = Parser(tokens: try tokens(source))
        guard !parser.tokens.isEmpty else { throw Failure(message: "Empty formula") }
        let node = try parser.expression()
        if let extra = parser.peek { throw Failure(message: "Unexpected \"\(extra)\"") }
        return node
    }

    /// Recursive descent, lowest precedence first: ?: || && (== !=) (< <= > >=) (+ -) (* / %) prefix ^ primary.
    struct Parser {
        let tokens: [String]
        var i = 0, depth = 0
        var peek: String? { i < tokens.count ? tokens[i] : nil }

        mutating func take(_ expected: String? = nil) throws -> String {
            guard let token = peek else { throw Failure(message: "Formula ends too early") }
            if let expected, token != expected { throw Failure(message: "Expected \"\(expected)\" but found \"\(token)\"") }
            i += 1
            return token
        }
        mutating func enter() throws {
            depth += 1
            if depth > 40 { throw Failure(message: "Formula is nested too deeply") }
        }
        mutating func expression() throws -> Node {
            try enter(); defer { depth -= 1 }
            let condition = try binary(5)
            guard peek == "?" else { return condition }
            i += 1
            let yes = try expression()
            _ = try take(":")
            return .cond(condition, yes, try expression())
        }
        static let levels: [Set<String>] = [["*", "/", "%"], ["+", "-"], ["<", "<=", ">", ">="], ["==", "!="], ["&&"], ["||"]]
        mutating func binary(_ level: Int) throws -> Node {
            var a = try level == 0 ? unary() : binary(level - 1)
            while let op = peek, Self.levels[level].contains(op) {
                i += 1
                a = .binary(op, a, try level == 0 ? unary() : binary(level - 1))
            }
            return a
        }
        mutating func unary() throws -> Node {
            guard let op = peek, ["-", "+", "!"].contains(op) else {
                let base = try primary()
                guard peek == "^" else { return base }
                i += 1
                return .binary("^", base, try unary())
            }
            try enter(); defer { depth -= 1 }
            i += 1
            return .unary(op, try unary())
        }
        mutating func primary() throws -> Node {
            try enter(); defer { depth -= 1 }
            let token = try take()
            let first = token.unicodeScalars.first!
            if digits.contains(first) || first == "." {
                guard let n = Double(token) else { throw Failure(message: "Bad number \(token)") }
                return .value(.number(n))
            }
            if first == "'" || first == "\"" { return .value(.text(String(String.UnicodeScalarView(token.unicodeScalars.dropFirst().dropLast())))) }
            if token == "(" { let inner = try expression(); _ = try take(")"); return inner }
            guard letters.contains(first) else { throw Failure(message: "Unexpected \"\(token)\"") }
            if token == "true" || token == "false" { return .value(.bool(token == "true")) }
            guard peek == "(" else { return .name(token) }
            guard let arity = functions[token] else { throw Failure(message: "Unknown function \"\(token)\"") }
            i += 1
            var args: [Node] = []
            if peek != ")" { args.append(try expression()) }
            while peek == "," && !args.isEmpty { i += 1; args.append(try expression()) }
            _ = try take(")")
            guard arity.contains(args.count) else { throw Failure(message: "\(token)() takes \(arity.lowerBound)–\(arity.upperBound) arguments") }
            return .call(token, args)
        }
    }

    // MARK: Evaluation

    static func names(_ node: Node) -> Set<String> {
        switch node {
        case .value: return []
        case .name(let name): return [name]
        case .unary(_, let a): return names(a)
        case .binary(_, let a, let b): return names(a).union(names(b))
        case .cond(let c, let a, let b): return names(c).union(names(a)).union(names(b))
        case .call(_, let args): return args.reduce(into: []) { $0.formUnion(names($1)) }
        }
    }

    static func truthy(_ v: Value) -> Bool {
        switch v {
        case .number(let n): return n != 0
        case .text(let s): return !s.isEmpty
        case .bool(let b): return b
        }
    }

    static func numeric(_ v: Value, _ what: String) throws -> Double {
        guard case .number(let n) = v else { throw Failure(message: "\(what) needs a number") }
        return n
    }

    static func finite(_ n: Double) throws -> Value {
        guard n.isFinite else { throw Failure(message: "Result is not a finite number") }
        return .number(n)
    }

    static let arithmetic: [String: @Sendable (Double, Double) -> Double] = ["+": { $0 + $1 }, "-": { $0 - $1 }, "*": { $0 * $1 },
        "/": { $0 / $1 }, "%": { $0.truncatingRemainder(dividingBy: $1) }, "^": { pow($0, $1) }]
    static let comparisons: [String: @Sendable (Double, Double) -> Bool] = ["<": { $0 < $1 }, "<=": { $0 <= $1 }, ">": { $0 > $1 }, ">=": { $0 >= $1 }]

    static func eval(_ node: Node, _ env: Env) throws -> Value {
        switch node {
        case .value(let v): return v
        case .name(let name):
            if let v = env[name] { return v }
            if let c = constants[name] { return .number(c) }
            throw Failure(message: "Unknown name \"\(name)\"")
        case .unary(let op, let a):
            let v = try eval(a, env)
            if op == "!" { return .bool(!truthy(v)) }
            let n = try numeric(v, op)
            return .number(op == "-" ? -n : n)
        case .cond(let c, let a, let b):
            return try eval(truthy(eval(c, env)) ? a : b, env)
        case .binary(let op, let a, let b):
            if op == "&&" { return .bool(try truthy(eval(a, env)) && truthy(eval(b, env))) }
            if op == "||" { return .bool(try truthy(eval(a, env)) || truthy(eval(b, env))) }
            let x = try eval(a, env), y = try eval(b, env)
            if op == "==" { return .bool(x == y) }
            if op == "!=" { return .bool(x != y) }
            if op == "+" && (x.isText || y.isText) {
                let a = try display(x), b = try display(y)
                guard a.utf8.count + b.utf8.count <= textBytes else { throw Failure(message: "Text is too long") }
                return .text(a + b)
            }
            let p = try numeric(x, op), q = try numeric(y, op)
            if let arithmetic = arithmetic[op] { return try finite(arithmetic(p, q)) }
            return .bool(comparisons[op]!(p, q))
        case .call(let fn, let args):
            if fn == "if" { return try eval(truthy(eval(args[0], env)) ? args[1] : args[2], env) }
            let v = try args.map { try numeric(eval($0, env), fn + "()") }
            let places = v.count > 1 ? v[1] : 0
            if fn == "round" || fn == "num", places != places.rounded() || places < 0 || places > 10 {
                throw Failure(message: "\(fn)() decimals must be 0–10")
            }
            switch fn {
            case "round": return try finite(((v[0] * pow(10, places)) + half).rounded(.down) / pow(10, places))
            case "floor": return .number(v[0].rounded(.down))
            case "ceil": return .number(v[0].rounded(.up))
            case "abs": return .number(abs(v[0]))
            case "sqrt": return try finite(v[0].squareRoot())
            case "pow": return try finite(pow(v[0], v[1]))
            case "min": return .number(v.min()!)
            case "max": return .number(v.max()!)
            case "clamp": return .number(min(max(v[0], v[1]), v[2]))
            case "log": return try finite(log(v[0]))
            case "exp": return try finite(exp(v[0]))
            default: return .text(try format(v[0], decimals: Int(places), exact: true))
            }
        }
    }
}
