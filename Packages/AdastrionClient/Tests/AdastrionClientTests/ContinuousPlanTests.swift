// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ContinuousPlanTests: XCTestCase {
    private func milestones(_ statuses: String...) -> [Record] {
        statuses.enumerated().map { Record(["id":"M\($0.offset + 1)","text":"Item","status":$0.element]) }
    }
    /// A check: `ok` nil before it ran; `status` nil for one the owner set up.
    private func check(_ id: String, _ status: String? = nil, ok: Bool? = nil) -> Record {
        var fields: [String:Any] = ["id":id,"name":"Check " + id,"command":"swift test","last":NSNull()]
        if let ok { fields["last"] = ["ok":ok,"exitCode":ok ? 0 : 1,"output":"","at":"2026-11-30T19:00:00.000Z"] }
        if let status { fields["status"] = status }
        return Record(fields)
    }
    private func message(_ work: @autoclosure () throws -> Change) -> String? {
        do { _ = try work(); return nil } catch { return (error as? CoreError)?.message }
    }
    private let run = Record(["id":UUID().uuidString,"revision":7,"state":"running","canControl":true,
                               "requirements":[["id":"M1","text":"Tests pass","status":"met","evidence":"swift test: 0 failures"]],
                               "checks":[["id":"C1","name":"Tests","command":"swift test","status":"proposed","last":NSNull()],
                                         ["id":"C2","name":"Lint","command":"swiftlint","last":NSNull()]]])

    func testMilestoneWords() {
        XCTAssertEqual(ContinuousPlan.milestonesLine([]),"No milestones")
        XCTAssertEqual(ContinuousPlan.milestonesLine(milestones("met","open")),"1 of 2 milestones done")
        XCTAssertEqual(ContinuousPlan.milestonesLine(milestones("met")),"1 of 1 milestones done")
        XCTAssertEqual(ContinuousPlan.milestonesLine(milestones("blocked","open","met","met")),"2 of 4 milestones done")
        XCTAssertEqual(ContinuousPlan.planShort([]),"Plan")
        XCTAssertEqual(ContinuousPlan.planShort(milestones("met","met","blocked")),"Plan 2/3")
        XCTAssertEqual(milestones("met","blocked","open","").map(ContinuousPlan.milestoneStatus),
                       [.init(label:"Done",tone:.ok),.init(label:"Blocked",tone:.danger),.init(label:"Open",tone:.neutral),.init(label:"Open",tone:.neutral)])
    }

    func testChecksLineNeverCountsDismissedChecks() {
        XCTAssertEqual(ContinuousPlan.checksLine([]),"No checks")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","dismissed",ok:true)]),"No checks")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved")]),"1 check not run yet")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved"),check("C2")]),"2 checks not run yet")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1",ok:true)]),"1 of 1 check passed")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved",ok:true),check("C2","approved",ok:false),check("C3","approved")]),
                       "1 of 3 checks passed · 1 failed")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved",ok:false),check("C2",ok:false)]),"0 of 2 checks passed · 2 failed")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved",ok:true),check("C2","proposed"),check("C3","dismissed")]),
                       "1 of 1 check passed · 1 suggested")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","approved"),check("C2","proposed"),check("C3","proposed")]),"1 check not run yet · 2 suggested")
        XCTAssertEqual(ContinuousPlan.checksLine([check("C1","proposed")]),"1 check suggested")
        XCTAssertEqual(ContinuousPlan.checksLine((1...1_200).map { check("C\($0)","proposed") }),"1,200 checks suggested")
        XCTAssertEqual([0,999,1_000,1_234_567].map(ContinuousPlan.digits),["0","999","1,000","1,234,567"])
    }

    func testCheckStatusAndOrder() {
        let all = [check("C1","dismissed",ok:true),check("C2",ok:true),check("C3","proposed"),check("C4","approved",ok:false),
                   check("C5","approved"),check("C6","proposed")]
        XCTAssertEqual(all.map { ContinuousPlan.checkStatus($0).label },["Dismissed","Passed","Suggested","Failed","Not run yet","Suggested"])
        XCTAssertEqual(all.map { ContinuousPlan.checkStatus($0).tone },[.neutral,.ok,.warn,.danger,.neutral,.warn])
        XCTAssertEqual(ContinuousPlan.ordered(all).map(\.id),["C3","C6","C2","C4","C5","C1"])
        XCTAssertNil(ContinuousPlan.last(check("C1")))
        XCTAssertEqual(ContinuousPlan.last(check("C1",ok:false))?.number("exitCode"),1)
    }

    func testOnlyAControllerOfAnOpenRunEditsThePlan() {
        XCTAssertTrue(ContinuousPlan.canEdit(run))
        XCTAssertTrue(ContinuousPlan.canEdit(run.merging(["state":"paused"])))
        XCTAssertNil(ContinuousPlan.closedReason(run.merging(["state":"draft"])))
        XCTAssertEqual(ContinuousPlan.closedReason(run.merging(["state":"finished"])),"This run has ended.")
        XCTAssertEqual(ContinuousPlan.closedReason(run.merging(["state":"stopping"])),"This run is stopping.")
        XCTAssertEqual(ContinuousPlan.closedReason(run.merging(["canControl":false])),"You can no longer control this run.")
    }

    func testMilestoneEditCarriesTheRevisionAndTheTextItOpenedWith() throws {
        let edit = try ContinuousPlanChange.editMilestone(id:"M1",text:"  Tests and lint pass \n",seen:"Tests pass").change(run:run)
        XCTAssertEqual(edit.path,"/api/continuous/\(run.id)")
        XCTAssertEqual(edit.method,"PATCH")
        XCTAssertEqual(edit.body?["expectedRevision"] as? Int,7)
        XCTAssertEqual(edit.body?["editMilestone"] as? [String:String],["id":"M1","text":"Tests and lint pass"])
        XCTAssertNil(edit.body?["decideCheck"])
        // the text moved since the editor opened: nothing is sent
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:"New",seen:"Old text").change(run:run)),ContinuousPlan.stale)
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:" \n ",seen:"Tests pass").change(run:run)),"Describe the milestone.")
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:"Tests pass ",seen:"Tests pass").change(run:run)),
                       "Change the milestone before saving.")
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:String(repeating:"a",count:1_001),seen:"Tests pass").change(run:run)),
                       "Use up to 1,000 characters.")
        XCTAssertNoThrow(try ContinuousPlanChange.editMilestone(id:"M1",text:String(repeating:"a",count:1_000),seen:"Tests pass").change(run:run))
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M9",text:"New",seen:"Tests pass").change(run:run)),
                       "This milestone is no longer in the plan.")
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:"New",seen:"Tests pass").change(run:run.merging(["state":"finished"]))),
                       "This run has ended.")
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:"New",seen:"Tests pass").change(run:run.merging(["revision":NSNull()]))),
                       "Refresh this run and try again.")
        XCTAssertEqual(message(try ContinuousPlanChange.editMilestone(id:"M1",text:"New",seen:"Tests pass").change(run:run.merging(["id":"run"]))),
                       "Refresh this run and try again.")
    }

    func testOnlyASuggestedCheckIsDecided() throws {
        let approve = try ContinuousPlanChange.decideCheck(id:"C1",approve:true).change(run:run)
        XCTAssertEqual(approve.path,"/api/continuous/\(run.id)")
        XCTAssertEqual(approve.method,"PATCH")
        XCTAssertEqual(approve.body?["expectedRevision"] as? Int,7)
        XCTAssertEqual(approve.body?["decideCheck"] as? [String:String],["id":"C1","decision":"approve"])
        XCTAssertEqual(try ContinuousPlanChange.decideCheck(id:"C1",approve:false).change(run:run).body?["decideCheck"] as? [String:String],
                       ["id":"C1","decision":"dismiss"])
        XCTAssertEqual(message(try ContinuousPlanChange.decideCheck(id:"C2",approve:true).change(run:run)),"This check is no longer waiting for a decision.")
        XCTAssertEqual(message(try ContinuousPlanChange.decideCheck(id:"C1",approve:true).change(run:run.merging(["state":"stopping"]))),
                       "This run is stopping.")
        XCTAssertEqual(message(try ContinuousPlanChange.decideCheck(id:"C1",approve:true).change(run:run.merging(["canControl":false]))),
                       "You can no longer control this run.")
    }
}
