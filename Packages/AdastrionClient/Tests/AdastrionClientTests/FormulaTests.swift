// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class FormulaTests: XCTestCase {
    private func assertValue(_ source: String, _ env: Formula.Env, _ expected: Formula.Value, line: UInt = #line) {
        guard let got = try? Formula.evaluate(source, env) else { return XCTFail("\(source) failed", line: line) }
        if case .number(let a) = got, case .number(let b) = expected { XCTAssertEqual(a, b, accuracy: 1e-9, source, line: line) }
        else { XCTAssertEqual(got, expected, source, line: line) }
    }

    func testExpressions() {
        let numbers: [(String, Double)] = [("1 + 2 * 3", 7), ("(1 + 2) * 3", 9), ("2 ^ 3 ^ 2", 512), ("-2 ^ 2", -4), ("2 ^ -1", 0.5),
            ("-7 % 3", -1), ("10 % 4", 2), (".5 + .25", 0.75), ("2.5e3 / 10", 250), ("round(2.345, 2)", 2.35), ("round(2.5)", 3),
            ("round(-2.5)", -2), ("floor(-1.5)", -2), ("ceil(1.2)", 2), ("abs(-3)", 3), ("min(3, 1, 2)", 1), ("max(3, 1, 2)", 3),
            ("clamp(15, 0, 10)", 10), ("sqrt(16) + pow(2, 10)", 1028), ("log(e)", 1), ("exp(0)", 1), ("pi * 2", 2 * .pi), ("{{ 3 * 2 }}", 6)]
        for (source, value) in numbers { assertValue(source, [:], .number(value)) }
        assertValue("guests > 4 ? 'big' : guests > 2 ? 'medium' : 'small'", ["guests": .number(3)], .text("medium"))
        assertValue("if(veg, \"Tofu\", \"Lamb\")", ["veg": .bool(true)], .text("Tofu"))
        assertValue("'Each pays ' + total / people", ["total": .number(100), "people": .number(3)], .text("Each pays 33.33"))
        assertValue("num(1234.5, 2)", [:], .text("1234.50"))
        assertValue("num(12345.678, 1)", [:], .text("12,345.7"))
        assertValue("0 || ''", [:], .bool(false))
        assertValue("1 == true", [:], .bool(false))
        assertValue("a && !b", ["a": .bool(true), "b": .bool(false)], .bool(true))
        assertValue("size == 'large'", ["size": .text("large")], .bool(true))
        assertValue("principal * pow(1 + rate/100, years)", ["principal": .number(1000), "rate": .number(5), "years": .number(2)], .number(1102.5))
        assertValue("pi", ["pi": .number(3)], .number(3))
        assertValue("true ? 1 : 1 / 0", [:], .number(1))
        assertValue("if(false, sqrt(-1), 2)", [:], .number(2))
    }

    func testErrors() {
        let errors = ["1 / 0", "sqrt(-1)", "foo(1)", "round()", "round(1, 2, 3)", "round(1.5, 11)", "round(1, 0.5)", "missing + 1", "1 +",
                      "(1 + 2", "1 2", "'a' * 2", "toString", "constructor(1)", "1 $ 2", "", "  ", "1e400 * 10", "a < 'b'", "1.", "1 < 2 < 3",
                      "'open", "log(0)", "7 % 0", String(repeating: "1+", count: 300) + "1", String(repeating: "(", count: 50) + "1" + String(repeating: ")", count: 50)]
        for source in errors { XCTAssertThrowsError(try Formula.evaluate(source, ["a": .number(1)]), source) }
    }

    func testFormatNumber() throws {
        let cases: [(Double, Int, Bool, String)] = [(1234567.891, 2, false, "1,234,567.89"), (2026, 2, false, "2026"), (0.5, 2, true, "0.50"),
            (-12345.5, 0, false, "-12,346"), (1.005, 2, false, "1.01"), (999.999, 2, false, "1000"), (0, 2, false, "0"), (12345, 0, false, "12,345"),
            (-0.001, 2, true, "0.00"), (-0.001, 2, false, "0"), (0.1, 3, false, "0.1"), (12345.678, 2, false, "12,345.68")]
        for (value, decimals, exact, out) in cases { XCTAssertEqual(try Formula.format(value, decimals: decimals, exact: exact), out) }
        XCTAssertThrowsError(try Formula.format(1e15))
        XCTAssertThrowsError(try Formula.format(.infinity))
        XCTAssertEqual(try Formula.display(.bool(false)), "No")
    }

    func testTemplates() {
        let cases: [(String, Formula.Env, String)] = [("Serves {{guests}}", ["guests": .number(4)], "Serves 4"),
            ("{{round(0.4 * guests, 1)}} kg", ["guests": .number(3)], "1.2 kg"), ("Total {{price * qty}}", ["price": .number(0.1), "qty": .number(3)], "Total 0.3"),
            ("{{12345.678}}", [:], "12,345.68"), ("{{missing}} left", [:], "— left"), ("{{-0.001}}", [:], "0"), ("Done: {{done}}", ["done": .bool(true)], "Done: Yes"),
            ("€{{num(total / people, 2)}} each", ["total": .number(90), "people": .number(4)], "€22.50 each"), ("No formulas {not one}", [:], "No formulas {not one}"),
            ("{{ 1 + 1 }} and {{2*3}}", [:], "2 and 6"), ("{{}} {{1}", [:], "— {{1}"), ("{{1e400}}", [:], "—")]
        for (text, env, out) in cases { XCTAssertEqual(Formula.interpolate(text, env), out, text) }
        XCTAssertEqual(Formula.show(12345.678, [:]), "12,345.68")
        XCTAssertEqual(Formula.show(true, [:]), "Yes")
        XCTAssertEqual(Formula.show(1, [:]), "1", "a number is not a yes/no")
        XCTAssertEqual(Formula.show(nil, [:]), "")
        let json = try! JSONSerialization.jsonObject(with: Data(#"[true, 1, 0, 2.5, "{{1+1}}"]"#.utf8)) as! [Any]
        XCTAssertEqual(json.map { Formula.show($0, [:]) }, ["Yes", "1", "0", "2.5", "2"])
    }

    func testValuesComputeInDependencyOrderAndDropCycles() {
        let loan = Formula.values(["monthly": "loan * 0.01", "loan": "price * 0.8"], ["price": .number(1000)])
        XCTAssertEqual(loan.env, ["price": .number(1000), "loan": .number(800), "monthly": .number(8)])
        let cycle = Formula.values(["a": "b + 1", "b": "a + 1", "c": "2"], [:])
        XCTAssertEqual(cycle.env, ["c": .number(2)])
        XCTAssertEqual(cycle.failed, ["a", "b"])
        let broken = Formula.values(["bad": "1 / 0", "uses_bad": "bad + 1", "ok": "3", "self": "self + 1", "price": "1", "n": 4], ["price": .number(5)])
        XCTAssertEqual(broken.env, ["ok": .number(3), "price": .number(5)])
        XCTAssertEqual(broken.failed, ["bad", "uses_bad", "self", "price", "n"])
        XCTAssertEqual(Formula.values(["label": "'Total ' + total", "total": "price * qty"], ["price": .number(2.5), "qty": .number(4)]).env["label"], .text("Total 10"))
    }

    func testSpecInputsEnvironmentAndCurves() {
        let spec = Record(["values": ["total": "guests * price"], "blocks": [
            ["type": "input", "id": "guests", "kind": "stepper", "value": 4, "min": 1],
            ["type": "input", "id": "price", "kind": "slider", "min": 2, "max": 9],
            ["type": "input", "id": "pi", "kind": "stepper", "value": 1],
            ["type": "tabs", "tabs": [["label": "A", "blocks": [["type": "input", "id": "veg", "kind": "toggle", "value": true]]],
                                      ["label": "B", "blocks": [["type": "input", "id": "size", "kind": "select", "options": [["value": "l", "label": "Large"], "s"]]]]]],
            ["type": "columns", "columns": [["blocks": [["type": "input", "id": "rate", "kind": "stepper"]]]]]]])
        XCTAssertEqual(Formula.inputs(spec), ["guests": .number(4), "price": .number(2), "veg": .bool(true), "size": .text("l"), "rate": .number(0)])
        XCTAssertEqual(Formula.environment(spec, touched: ["guests": .number(5)])["total"], .number(10))
        XCTAssertEqual(Formula.options(spec.records("blocks")[3].records("tabs")[1].records("blocks")[0]).map { $0.label }, ["Large", "s"])

        let line = Formula.curve("{{x * x * k}}", domain: Record(["from": 0, "to": "k", "step": 0.5]), ["k": .number(2)])
        XCTAssertEqual(line.map { $0.x }, [0, 0.5, 1, 1.5, 2])
        XCTAssertEqual(line.map { $0.y }, [0, 0.5, 2, 4.5, 8])
        XCTAssertEqual(Formula.curve("sqrt(x)", domain: Record(["from": -1, "to": 1, "step": 1]), [:]).map { $0.y }, [0, 1], "failing points are dropped")
        XCTAssertEqual(Formula.curve("x", domain: Record(["from": 0, "to": 1e6, "step": 1]), [:]).count, 501)
        XCTAssertTrue(Formula.curve("x", domain: Record(["from": 1, "to": 0, "step": 1]), [:]).isEmpty)
        XCTAssertEqual(Formula.number("{{ a * 2 }}", ["a": .number(3)]), 6)
        XCTAssertNil(Formula.number("'text'", [:]))
        XCTAssertNil(Formula.number(true, [:]))
    }

    func testUnitsAndNumberInputSteps() {
        XCTAssertEqual(Formula.withUnit(1900, "$"), "$1900")
        XCTAssertEqual(Formula.withUnit(-12.5, "€"), "-€12.5")
        XCTAssertEqual(Formula.withUnit(3, "CHF"), "CHF3")
        XCTAssertEqual(Formula.withUnit(5, "%"), "5%")
        XCTAssertEqual(Formula.withUnit(20, "yr"), "20 yr")
        XCTAssertEqual(Formula.withUnit(12345.678, ""), "12,345.68")

        let input = { (fields: [String: Any]) in NumberInput(Record(fields))! }
        XCTAssertEqual(input(["kind": "slider", "min": 0, "max": 2, "value": 1]).step, 0.01)
        XCTAssertEqual(input(["kind": "slider", "min": 0, "max": 3, "value": 1]).step, 1)
        XCTAssertEqual(input(["kind": "stepper", "min": 0, "max": 1, "value": 1]).step, 1)
        let rate = input(["kind": "slider", "min": 0, "max": 1, "value": 0.5])
        XCTAssertEqual(rate.settle(0.1 + 0.2), 0.3)
        XCTAssertEqual(rate.settle(0.123456), 0.12)
        XCTAssertEqual(rate.settle(1.7), 1)
        let tenths = input(["kind": "stepper", "min": -1, "max": 10, "step": 0.1, "value": 0])
        XCTAssertEqual(tenths.settle(0.7 + 0.1), 0.8)
        XCTAssertEqual(tenths.settle(-0.25), -0.2, "half rounds up")
        XCTAssertEqual(tenths.settle(-5), -1)
        XCTAssertEqual(input(["kind": "stepper", "value": 3]).settle(1e300), 1e300)
    }

    /// Review 05 #3: doubling a string cannot grow past the caps; the field fails instead.
    func testTextIsCappedByBytes() {
        var values: [String: Any] = ["v0": "on ? 'abcdefgh' : ''"]
        for n in 1...15 { values["v\(n)"] = "v\(n - 1) + v\(n - 1)" }
        let spec = Record(["values": values, "blocks": [["type": "input", "id": "on", "kind": "toggle", "value": false]]])
        let env = Formula.environment(spec, touched: ["on": .bool(true)])
        guard case .text(let largest)? = env["v13"] else { return XCTFail("v13 is 64 KiB") }
        XCTAssertEqual(largest.utf8.count, 65_536)
        XCTAssertNil(env["v14"], "128 KiB is past the cap")
        XCTAssertNil(env["v15"])
        XCTAssertEqual(Formula.interpolate("{{v13}}{{v13}}", env), "—")
        XCTAssertEqual(Formula.interpolate("{{v12}}", env).utf8.count, 32_768)
        let wide = Formula.values(["a": "s + ''", "b": "s + ''", "c": "s + ''", "d": "s + ''", "e": "s + ''"],
                                  ["s": .text(String(repeating: "x", count: 60_000))])
        XCTAssertEqual(wide.failed.count, 1, "a fifth 60 KB value is past 256 KB in all")
    }

    /// Review 05 #13: a series is parsed once per curve, not once per point.
    func testCurveParsesItsSeriesOnce() {
        let fn = "x" + String(repeating: " ", count: 590)   // slow to read, quick to evaluate
        let domain = Record(["from": 0, "to": 500, "step": 1])
        func time(_ work: () -> Void) -> TimeInterval { let start = Date(); work(); return Date().timeIntervalSince(start) }
        let perPoint = time { for i in 0...500 { _ = try? Formula.evaluate(fn, ["x": .number(Double(i))]) } }
        var points = 0
        let once = time { points = Formula.curve(fn, domain: domain, [:]).count }
        XCTAssertEqual(points, 501)
        XCTAssertLessThan(once * 10, perPoint)
    }

    /// Verify 05 #3: the text after the last formula counts toward the cap too.
    func testTextAfterTheLastFormulaCounts() {
        let env: Formula.Env = ["v13": .text(String(repeating: "x", count: 65_536))]
        XCTAssertEqual(Formula.interpolate("{{v13}}!", env), "—")
        XCTAssertEqual(Formula.interpolate("{{v13}}", env).utf8.count, 65_536)
    }

    /// Verify 05 new 2: text past the budget fails alone; numbers never use it, and the result is the same every time.
    func testTextBudgetSparesNumbersAndIsStable() {
        var formulas: [String: Any] = ["v0": "'abcdefgh'", "ready": "v13 != '' ? 1 : 0", "score": "ready + 6"]
        for n in 1...13 { formulas["v\(n)"] = "v\(n - 1) + v\(n - 1)" }
        for n in 1...5 { formulas["a\(n)"] = "v13" }   // 128 KiB of chain plus 5 × 64 KiB: past 256 KiB
        for _ in 0..<50 {
            let (env, failed) = Formula.values(formulas, [:])
            XCTAssertEqual(env["ready"], .number(1))
            XCTAssertEqual(env["score"], .number(7))
            XCTAssertEqual(failed, ["a3", "a4", "a5"])
        }
    }
}
