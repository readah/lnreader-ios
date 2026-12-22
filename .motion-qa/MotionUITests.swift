import XCTest

@MainActor
final class MotionUITests: XCTestCase {
    func snap(_ message: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = message; attachment.lifetime = .keepAlways; add(attachment)
    }
    func match(_ app: XCUIApplication, _ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@",value)).firstMatch
    }
    func testCoverReuseAndArtwork() {
        let app = XCUIApplication()
        app.launchArguments = ["-probeCoverReuse"]
        app.launch()
        let value = app.staticTexts["verdict"]
        XCTAssertTrue(value.waitForExistence(timeout: 18))
        let expect = expectation(for: NSPredicate(format: "label BEGINSWITH 'PASS:'"), evaluatedWith: value)
        let result = XCTWaiter.wait(for: [expect], timeout: 15)
        snap("tile ownership after A to B and new artwork", app)
        XCTAssertEqual(result, .completed, value.label)
        print("simulator ownership result:", value.label)
    }
    func testRealLibraryCategoryOpenAndInteractiveBack() {
        let app = XCUIApplication()
        app.launch()
        let amber = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Amber shelf")).firstMatch
        let violet = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Violet shelf")).firstMatch
        XCTAssertTrue(amber.waitForExistence(timeout: 18),app.debugDescription)
        XCTAssertTrue(violet.exists)
        amber.tap(); snap("01 real library amber shelf",app)
        violet.tap()
        let target = match(app,"Violet Almanac")
        XCTAssertTrue(target.waitForExistence(timeout: 8),app.debugDescription)
        target.tap()
        let chapter = match(app,"Local chapter Violet Almanac")
        XCTAssertTrue(chapter.waitForExistence(timeout: 12),app.debugDescription)
        snap("02 destination opened from filtered cover", app)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx:0,dy:0.49)).withOffset(CGVector(dx:2,dy:0))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx:0.86,dy:0.50))
        start.press(forDuration:0.12,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.03)
        XCTAssertTrue(violet.waitForExistence(timeout: 9),app.debugDescription)
        XCTAssertFalse(chapter.exists)
        snap("03 returned to filtered library by edge pan",app)
        amber.tap()
        XCTAssertTrue(match(app,"Ochre Atlas").waitForExistence(timeout: 5))
        snap("04 library remains interactive after return",app)
    }
}
