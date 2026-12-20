import XCTest
import SwiftUI
@testable import MarginGraphCore

final class TechnicalMarkupTests: XCTestCase, @unchecked Sendable {
    func testEquationsExcludePricesEscapesAndLiteralCode() {
        let line = #"成本 $100 and $20, \$7.50, `$x$`, ~$y$~ and =\(z\)=. Use $2x+1$ and \(\alpha_i\) or $$E=mc^2$$."#
        let ranges = TechnicalMarkup.equations(line)
        XCTAssertEqual(ranges.map { String(line[$0]) }, ["$2x+1$", #"\(\alpha_i\)"#, "$$E=mc^2$$"])
        XCTAssertTrue(TechnicalMarkup.equations(#"Price $100, \$100, $20.00. Missing $end"#).isEmpty)
        XCTAssertTrue(TechnicalMarkup.equations(#"Price $20 to $30"#).isEmpty)
        XCTAssertTrue(TechnicalMarkup.equations("`` $x$ ``").isEmpty)
        XCTAssertEqual(TechnicalMarkup.equations(#"$x\$y$"#).count, 1)
    }

    func testFencesAndMultilineDisplayWithMarkupInside() throws {
        let source = #"""
        $$
        \frac{\sum_i x_i}{n}
        $$
        ````cpp title
          // $100 and $x$
        ```

          int x = 42;
        ````
        ~~~{.Python}
        print("$x$")
        ~~~
        \[ y = x^2 \]
        """#
        XCTAssertEqual(try TechnicalMarkup.blocks(source), [
            .display("$$\n\\frac{\\sum_i x_i}{n}\n$$"),
            .code(language: "cpp", source: "  // $100 and $x$\n```\n\n  int x = 42;"),
            .code(language: "python", source: #"print("$x$")"#), .display(#"\[ y = x^2 \]"#)
        ])
        XCTAssertEqual(try TechnicalMarkup.blocks("```unknown\nabc"), [.code(language: "unknown", source: "abc")])
    }

    func testCodeColorsAreLosslessAndLanguageSpecific() {
        for (language, token) in ["swift":"func", "python":"def", "cpp":"constexpr", "c":"typedef",
                                  "elisp":"defun", "bash":"echo", "sql":"SELECT", "json":"true"] {
            let source = token + " 42 \"🙂 ~name~\""
            let tinted = CodeTint.highlight(source, language: language)
            XCTAssertEqual(String(tinted.characters), source)
            XCTAssertEqual(tinted.runs.first?.foregroundColor, .purple, language)
            XCTAssertEqual(tinted.runs.compactMap(\.foregroundColor), [.purple, .blue, .teal])
        }
        XCTAssertNil(CodeTint.highlight("func", language: "unknown").runs.first?.foregroundColor)
        XCTAssertEqual(CodeTint.highlight("// return 2", language: "swift").runs.first?.foregroundColor, .secondary)
    }

    func testNativeBitmapAndCache() async throws {
        let cache = FormulaCache()
        let equation = #"$$\frac{1}{n}\sum_{i=1}^{n}(x_i-\mu)^2$$"#
        let first = await cache.render(equation, size: 18)
        let result = try XCTUnwrap(first)
        XCTAssertGreaterThan(result.pixels.width, result.pixels.height)
        XCTAssertGreaterThan(result.descent, 1)
        let data = try XCTUnwrap(result.pixels.dataProvider?.data) as Data
        XCTAssertTrue(data.contains { $0 != 0 })
        let second = await cache.render(equation, size: 18)
        XCTAssertTrue(result.pixels === second?.pixels)
        let larger = await cache.render(equation, size: 24)
        XCTAssertGreaterThan(try XCTUnwrap(larger).pixels.width, result.pixels.width)
    }

    func testMalformedAndExcessiveMathFallsBackVerbatim() async {
        for source in [#"$\unknowncommand{x}$"#, #"$\frac{x$"#, "$x^$", "$}$", "$$$$",
                       "$" + String(repeating: "{", count: 32) + "x" + String(repeating: "}", count: 32) + "$",
                       "$" + String(repeating: "x", count: 1024) + "$"] {
            let result = await FormulaCache.shared.render(source, size: 16)
            XCTAssertNil(result, source)
            XCTAssertEqual(TechnicalRun.formula(source, result).label, source)
        }
    }

    func testRenderedPreviewKeepsLinksAndOriginalCode() async throws {
        let id = UUID()
        let source = "# Fit $x_i$ with [[id:\(id)][data]]\n```swift\nlet x = \"$x$\"\n```"
        let result = try await ZettelProse.render(ZettelProse.parse(source), size: 16)
        XCTAssertEqual(result.map(\.style), [.heading(1), .code("swift")])
        XCTAssertEqual(result[0].runs.map(\.label).joined(), "Fit $x_i$ with data")
        guard case .formula(_, .some) = result[0].runs[1], case .text(let link) = result[0].runs.last
        else { return XCTFail("Missing inline math or link") }
        XCTAssertEqual(link.runs.compactMap(\.link).first?.lastPathComponent, id.uuidString)
        XCTAssertEqual(String(result[1].text.characters), #"let x = "$x$""#)
        let plain = try ZettelProse.parse("2. **plain** $x$", plain: true)
        XCTAssertEqual(plain[0].runs.map(\.label).joined(), "2. **plain** $x$")
    }
}
