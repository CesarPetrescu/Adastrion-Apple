// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class VisualDataTests: XCTestCase {

    func testTableAndPath() throws {
        XCTAssertEqual(try VisualData.path("/workspace/./data.csv"),"data.csv")
        for bad in ["../secret","/tmp/x","/workspace/../../x",""] { XCTAssertThrowsError(try VisualData.path(bad)) }
        let v = try VisualData(data:Data("\u{FEFF}t,x,y\r\n\"A, B\",1,\"2\"\"x\"\r\nb,3".utf8),path:"a.csv")
        let b = try v.materialize(Record(["type":"table","columns":["y","t"]]))
        XCTAssertEqual(b.fields["rows"] as? [[String]],[["2\"x","A, B"],["","b"]])
    }
    func testScatter() throws {
        let v = try VisualData(data:Data(#"{"rows":[{"a":2,"b":4},{"a":1,"b":null}]}"#.utf8),path:"x.json")
        let b = try v.materialize(Record(["x":"a","kind":"scatter","series":[["column":"b"]]]))
        XCTAssertEqual(b.records("series")[0].fields["points"] as? [[Double]],[[2,4]])
    }
    func testBounds() throws {
        XCTAssertThrowsError(try VisualData(data:Data(count:2_000_001),path:"a.csv"))
        XCTAssertThrowsError(try VisualData(data:Data("a\n\"open".utf8),path:"a.csv"))
        let t = try VisualData(data:Data("a\tb\nJan\t3\nFeb\tinvalid".utf8),path:"a.tsv")
        let b = try t.materialize(Record(["x":"a","series":[["column":"b"]]]))
        XCTAssertEqual(b.strings("labels"),["Jan","Feb"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(b.fields))
    }
}
