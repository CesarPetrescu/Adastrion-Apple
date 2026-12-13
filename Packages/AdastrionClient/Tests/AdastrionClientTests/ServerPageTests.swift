// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ServerPageTests: XCTestCase {
    let site = try! Origin("https://team.example.invalid:9443")
    func testSessionIsolationAndExternalNavigation() throws {
        let session = CoreAPI(origin:site,cookie:"fixture-session")
        let cookie = try session.webSession()
        XCTAssertTrue(cookie.isHTTPOnly && cookie.isSecure)
        XCTAssertEqual(cookie.domain,"team.example.invalid")
        XCTAssertThrowsError(try CoreAPI(origin:site).webSession())
        XCTAssertThrowsError(try CoreAPI(origin:site,cookie:"value; Domain=example.invalid").webSession())
        for address in ["https://team.example.invalid/","http://team.example.invalid:9443","https://team.example.invalid.fake.org:9443","https://other.example.invalid:9443","https://me@team.example.invalid:9443"] {
            XCTAssertFalse(site.contains(try XCTUnwrap(URL(string:address))))
        }
    }
    func testRoleChecksAndDestinationPaths() throws {
        XCTAssertThrowsError(try ServerPage.admin.url(on:site,admin:false))
        XCTAssertThrowsError(try ServerPage.chat("../admin").url(on:site,admin:true))
        let id = UUID().uuidString
        XCTAssertEqual(try ServerPage.task(id).url(on:site,admin:false).path, "/agents/tasks/" + id)
        XCTAssertEqual(try ServerPage.profile(id).url(on:site,admin:false).path, "/team/@" + id + "/about")
        XCTAssertEqual(try ServerPage.settings(.mcps).url(on:site,admin:false).query, "tab=mcps")
        for page in [ServerPage.inbox,.skills,.research,.schedules,.agent(id),.code,.chat(id),.project(id),.board(id),.continuous(id),.coordinator(id),.codeChat(id),.group(id,id),.admin] {
            XCTAssertTrue(site.contains(try page.url(on:site,admin:true)))
        }
    }
}
