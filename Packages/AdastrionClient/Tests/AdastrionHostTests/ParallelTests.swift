// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import XCTest
@testable import AdastrionHost

final class ParallelTests: XCTestCase {
    let a = AgentSlots.Agent("a","a","one","/work")
    let b = AgentSlots.Agent("b","b","two","/other")
    let c = AgentSlots.Agent("c","c","sub","/work/sub")
    let helper = AgentSlots.Agent("helper","a","one","/work")
    let paths = ["one":"/work","two":"/other","sub":"/work/sub"]
    func testComputerLimitsRetryOrderAndTimeout() throws {
        var s = AgentSlots()
        s.negotiated = true
        s.settings = try .init(["revision":1,"agentsAtOnce":1,"folders":[Frame]()])
        XCTAssertEqual(s.claim(b,active:[a],paths:paths)?.kind,"computer")
        XCTAssertEqual(s.claim(helper,active:[a],paths:paths)?.ahead,1)
        XCTAssertNotNil(s.claim(helper,active:[],paths:paths))
        XCTAssertNil(s.claim(b,active:[],paths:paths))
        s.expire(Date().addingTimeInterval(46))
        XCTAssertTrue(s.waiting.isEmpty)
    }
    func testOverlappingFoldersAndSharedSlots() throws {
        var s = AgentSlots()
        XCTAssertEqual(s.claim(c,active:[a],paths:paths)?.kind,"folder")
        XCTAssertNil(s.claim(helper,active:[a],paths:paths))
        s.settings = try .init(["revision":2,"agentsAtOnce":4,"folders":[["workspaceId":"one","agents":2]]])
        s.negotiated = true
        XCTAssertNil(s.claim(c,active:[a,helper],paths:paths))
        XCTAssertEqual(s.claim(.init("d","d","one","/work"),active:[a,helper,c],paths:paths)?.kind,"folder")
    }
    func testHoldSurvivesBetweenTurns() {
        var s = AgentSlots()
        let now = Date()
        s.holds["lead"] = (a,now.addingTimeInterval(3))
        XCTAssertEqual(s.claim(c,active:[],paths:paths)?.kind,"folder")
        XCTAssertNil(s.claim(helper,active:[],paths:paths))
        XCTAssertNil(s.claim(c,active:[],paths:paths,now:now.addingTimeInterval(4)))
    }
    func testValidationAndSavedLimits() throws {
        for limit in [-1,0,51] { XCTAssertThrowsError(try AgentSlots.Settings(["revision":1,"agentsAtOnce":limit,"folders":[Frame]()])) }
        let s = try AgentSlots.Settings(["revision":2,"agentsAtOnce":NSNull(),"folders":[["workspaceId":"one","agents":2]]])
        let copy = try JSONDecoder().decode(AgentSlots.Settings.self,from:JSONEncoder().encode(s))
        XCTAssertNil(copy.agentsAtOnce)
        XCTAssertEqual(copy.folders["one"],2)
        XCTAssertGreaterThan(AgentSlots.automatic,0)
    }
}
#endif
