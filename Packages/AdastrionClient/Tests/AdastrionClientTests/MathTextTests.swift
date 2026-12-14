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

    /// Review 05 #1, #2, #4, #8: what SwiftMath 1.7.3 traps on, or silently drops, never reaches it.
    func testSafeTeXKeepsCrashersFromSwiftMath() {
        let crashers = [#"\begin{matrix}{a\\b\\c\end{matrix}"#, #"\begin{matrix}a^\\b\\c\end{matrix}"#,
                        #"\begin{matrix}\frac\over a\\b\\c\end{matrix}"#, #"\begin{matrix}\left(\frac\right)\\x\\y\end{matrix}"#,
                        #"\begin{matrix}\sqrt[a\\b]{c}\\d\end{matrix}"#, #"\left( a \\ b \right)"#, "{a & b}",
                        "x" + String(repeating:"\u{E0100}", count:4700), "e\u{301}\u{302}", #"x\color{#zz-1}{y}"#,
                        #"\begin{matrix}a\end{pmatrix}"#, "a}", "\\", #"\1"#,
                        String(repeating:"{", count:40) + "x" + String(repeating:"}", count:40)]
        for tex in crashers { XCTAssertNil(MathText.safeTeX(tex), String(tex.prefix(60))) }
        // colour commands go with their colour, and what they coloured stays: an empty one traps the typesetter
        XCTAssertEqual(MathText.safeTeX(#"x\textcolor{#FF0000}{}"#), "x {}")
        XCTAssertEqual(MathText.safeTeX(#"\color{red}{x}+\colorbox{ yellow }{y}"#), " {x}+ {y}")
        // Unicode a model writes becomes TeX; anything else SwiftMath would drop shows the source
        XCTAssertEqual(MathText.safeTeX("x≤y−π"), #"x{\leq}y-{\pi}"#)
        XCTAssertEqual(MathText.safeTeX("x²³+a₁=1°"), #"x^{23}+a_{1}=1^{\circ}"#)
        XCTAssertEqual(MathText.safeTeX("f′(x)\u{00A0}→ ∞"), #"f^{\prime}(x) {\rightarrow} {\infty}"#)
        XCTAssertEqual(MathText.safeTeX(#"\text{café} ж"#), #"\text{café} ж"#)
        XCTAssertNil(MathText.safeTeX("x ⊕ y"))
        XCTAssertNil(MathText.safeTeX("日本"))
        XCTAssertNil(MathText.safeTeX(String(repeating:"x", count:MathText.formulaBytes + 1)))
        for tex in [#"x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}"#, #"\begin{pmatrix}a & b \\ c & d\end{pmatrix}"#, #"\sqrt[3]{x}"#, #"a\\b"#,
                    #"\begin{cases} 1 & x > 0 \\ 0 & \text{otherwise}\end{cases}"#, #"\left(\frac{a}{b}\right)^2"#, #"{a \over b}"#,
                    #"\sum_{i=1}^{n} i"#, #"x^{\begin{matrix}1\\2\end{matrix}}"#, #"\int_0^\infty e^{-x}\,dx"#] {
            XCTAssertEqual(MathText.safeTeX(tex), tex, "ordinary TeX passes unchanged")
        }
    }

    /// Review 05 #5: a formula image is never allocated past 4 million pixels.
    func testFormulaBitmapIsCapped() {
        XCTAssertEqual(MathText.bitmap(width:200, height:40.2, scale:3).map { [$0.width, $0.height] }, [600, 121])
        XCTAssertNil(MathText.bitmap(width:5_000, height:9_000, scale:3), "the review's 451-row matrix, about 1.5 GiB")
        XCTAssertNil(MathText.bitmap(width:2_000, height:1_000, scale:3))
        XCTAssertNil(MathText.bitmap(width:9_000, height:10, scale:1), "8192 a side")
        XCTAssertNil(MathText.bitmap(width:.infinity, height:1, scale:2))
        XCTAssertNil(MathText.bitmap(width:0, height:10, scale:2))
    }

    /// Review 05 #12: unclosed openers cost one pass, not a scan each.
    func testUnclosedOpenersScanOnce() {
        let text = String(repeating:"\\(", count:16_000) + " $x$"
        let start = Date()
        XCTAssertEqual(formulas(text), [.formula("x", display:false)])
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    /// Review 05 #14: a price with a leading decimal neither opens nor closes a formula.
    func testLeadingDecimalPricesStayText() {
        for plain in ["Pay $.50–$1.00 today", "From $a+$5 on", "Tip $.5 or $2"] { XCTAssertEqual(MathText.segments(plain), [.text(plain)], plain) }
        XCTAssertEqual(formulas("Costs $.50, and $x$ is math"), [.formula("x", display:false)])
    }

    /// Verify 05 new 1: SwiftMath 1.7.3 draws `\varsigma` as ρ, so a final sigma keeps the source.
    func testFinalSigmaKeepsItsSource() {
        XCTAssertNil(MathText.safeTeX("σ+ς"))
        XCTAssertEqual(MathText.safeTeX("σ"), #"{\sigma}"#)
    }

    /// Verify 05 new 3: an unmatched `$` before a price stops at the price instead of swallowing it.
    func testAPriceEndsAnOpenDollar() {
        XCTAssertEqual(MathText.segments("Quote $XYZ at $5 ($x$ fee)"),
                       [.text("Quote $XYZ at $5 ("), .formula("x", display:false), .text(" fee)")])
    }
}
