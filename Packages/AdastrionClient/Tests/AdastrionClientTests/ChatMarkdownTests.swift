// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import AdastrionClient
final class ChatMarkdownTests: XCTestCase {
    func testTable() {
        XCTAssertEqual(ChatBlock.parse("| Name | Amount | Rate |\r\n|:---|---:|:---:|\r\n|café \\| 🍏| **$5** | $x^2$ |"),
                       [.grid([.left,.right,.center],[["Name","Amount","Rate"],["café | 🍏","**$5**","$x^2$"]])])
    }
    func testLists() {
        XCTAssertEqual(ChatBlock.parse("3. apple\n   - [x] 🍎\n   - [ ] other\n4. pear"),
          [.group("3.",[.paragraph("apple"),.group("☑",[.paragraph("🍎")]),.group("☐",[.paragraph("other")])]),.group("4.",[.paragraph("pear")])])
    }
    func testBlocks() {
        XCTAssertEqual(ChatBlock.parse("# Header\n\n---\n\n> quoted\n\n~~~swift\nlet a = 1\n~~~\n\n**Bold** \\(x\\)"),
            [.title(1,"Header"),.rule,.group("",[.paragraph("quoted")]),.code("swift","let a = 1\n"),.paragraph("**Bold** \\(x\\)")])
    }
    func testStreamingFenceAndMath() {
        XCTAssertEqual(ChatBlock.parse("$$\n\\frac{a}{b}\n$$\n\n"+String(repeating:"\u{60}",count:3)+"sh\necho hi"),[.paragraph("$$\n\\frac{a}{b}\n$$"),.code("sh","echo hi\n")])
    }
}
