// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class MathTextTests: XCTestCase {
    private func formulas(_ text: String) -> [MathSegment] {
        MathText.segments(text).filter { if case .formula = $0 { return true } else { return false } }
    }

    func testAndroidVectors() {
        for plain in ["Prices $5 and $10. Code `$x$`.", "Inline `$x$`, escaped \\$x\\$ and unmatched $y"] {
            XCTAssertEqual(MathText.segments(plain), [.text(plain)])
        }
        XCTAssertEqual(MathText.segments("Area $x^2$ · $$\\frac{1}{3}$$ · \\(\\pi\\) · \\[x_i\\]"), [
            .text("Area "), .formula("x^2", display:false), .text(" · "), .formula("\\frac{1}{3}", display:true),
            .text(" · "), .formula("\\pi", display:false), .text(" · "), .formula("x_i", display:true)])
        XCTAssertEqual(formulas(String(repeating:"$x$ ", count:64)).count, 64)
        XCTAssertEqual(formulas(String(repeating:"$x$ ", count:65)), [])
    }

    func testCurrencyBeforeARealFormula() {
        XCTAssertEqual(MathText.segments("It costs $5, and $x^2$ is math"),
                       [.text("It costs $5, and "), .formula("x^2", display:false), .text(" is math")])
    }

    func testBackslashDelimitersAndUnmatchedOpeners() {
        XCTAssertEqual(MathText.segments("\\(a+b\\) then \\[ \\sum_i x_i \\]"),
                       [.formula("a+b", display:false), .text(" then "), .formula("\\sum_i x_i", display:true)])
        for unmatched in ["$$x and \\(y and \\[z", "a \\(b\\] c", "end $"] {
            XCTAssertEqual(MathText.segments(unmatched), [.text(unmatched)])
        }
    }

    func testSingleDollarWhitespaceNewlinesAndBackticks() {
        for plain in ["a $ x$ b", "a $x $ b", "a $x\ny$ b", "a $x`y$ b"] {
            XCTAssertEqual(MathText.segments(plain), [.text(plain)], plain)
        }
        XCTAssertEqual(MathText.segments("$$a\nb$$"), [.formula("a\nb", display:true)])
        XCTAssertEqual(MathText.segments("$a\\$b$"), [.formula("a\\$b", display:false)])
    }

    func testCodeSpansAndEscapedDollars() {
        XCTAssertEqual(MathText.segments("Code ``a ` $x$ `` and $y$"),
                       [.text("Code ``a ` $x$ `` and "), .formula("y", display:false)])
        XCTAssertEqual(MathText.segments("Cost \\$x, \\*kept\\* and $y$"),
                       [.text("Cost $x, \\*kept\\* and "), .formula("y", display:false)])
    }

    func testParagraphsAndLimits() {
        XCTAssertEqual(MathText.segments("$$a\n\nb$$"), [.text("$$a\n\nb$$")])
        XCTAssertEqual(MathText.segments("One $x$\n \n\nTwo $y$"),
                       [.text("One "), .formula("x", display:false), .text("\n \n\nTwo "), .formula("y", display:false)])
        let crowded = String(repeating:"$x$ ", count:65)
        XCTAssertEqual(MathText.segments(crowded + "\n\n$y$"), [.text(crowded + "\n\n"), .formula("y", display:false)])
        XCTAssertEqual(formulas(String(repeating:"$x$ ", count:64) + "\n\n" + String(repeating:"$y$ ", count:64)).count, 128)
        let long = "$" + String(repeating:"x", count:4_097) + "$"
        XCTAssertEqual(MathText.segments(long), [.text(long)])
        XCTAssertEqual(formulas("$" + String(repeating:"x", count:4_096) + "$").count, 1)
        let huge = String(repeating:"a", count:32_768) + "$x$"
        XCTAssertEqual(MathText.segments(huge), [.text(huge)])
        XCTAssertEqual(MathText.segments("\u{FFFC} $x$"), [.text("\u{FFFC} $x$")])
    }
}
