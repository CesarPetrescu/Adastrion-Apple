// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ContinuousTests: XCTestCase {
    func testRunControlsCarryTheRevisionTheViewerSaw() throws {
        let project = UUID().uuidString
        let create = try ContinuousAction.create(task:" Tidy notes ",title:"",model:"SmartModel",minutes:60,start:false).change(project:project)
        XCTAssertEqual(create.path,"/api/projects/\(project)/continuous")
        XCTAssertEqual(create.body?["task"] as? String,"Tidy notes")
        XCTAssertNil(create.body?["title"])
        XCTAssertThrowsError(try ContinuousAction.create(task:"",title:"",model:"m",minutes:60,start:true).change(project:project))
        let run = Record(["id":UUID().uuidString,"projectId":project,"state":"draft","revision":3,"canControl":true])
        let start = try ContinuousAction.control("start").change(project:project,run:run)
        XCTAssertEqual(start.path,"/api/continuous/\(run.id)/start")
        XCTAssertEqual(start.body?["expectedRevision"] as? Int,3)
        XCTAssertThrowsError(try ContinuousAction.control("stop").change(project:project,run:run))
        let stalled = run.merging(["state":"waiting","waitingReason":"stalled"])
        XCTAssertEqual(try ContinuousAction.control("retry").change(project:project,run:stalled).path,"/api/continuous/\(run.id)/resume")
        XCTAssertThrowsError(try ContinuousAction.delete.change(project:project,run:run.merging(["state":"running"])))
        XCTAssertThrowsError(try ContinuousAction.control("start").change(project:UUID().uuidString,run:run))
        XCTAssertEqual(ContinuousAction.controls(run.merging(["canControl":false])),[])
    }
}
