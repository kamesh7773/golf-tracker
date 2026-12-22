import XCTest

/// Runs the app on a real clip. Pass its path as TEST_RUNNER_CLIP when running the tests.
final class ShotTests: XCTestCase {
    private func launch(_ clip: String?) -> XCUIApplication {
        let app = XCUIApplication()
        if let clip { app.launchArguments = ["-openVideo", clip] }
        app.launch()
        return app
    }

    func testHomeOffersToChooseAVideo() {
        XCTAssertTrue(launch(nil).buttons["choose"].waitForExistence(timeout: 20))
    }

    func testDrawsTheFlightAndGoesBack() throws {
        let clip = try XCTUnwrap(ProcessInfo.processInfo.environment["CLIP"], "Set TEST_RUNNER_CLIP to a video")
        let app = launch(clip)
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 180))
        app.buttons["another"].tap()
        XCTAssertTrue(app.buttons["choose"].waitForExistence(timeout: 10))
    }

    func testFinishesAfterTheAppWasLeftDuringTheWork() throws {
        let clip = try XCTUnwrap(ProcessInfo.processInfo.environment["CLIP"], "Set TEST_RUNNER_CLIP to a video")
        let app = launch(clip)
        XCTAssertTrue(app.buttons["cancel"].waitForExistence(timeout: 20))
        XCUIDevice.shared.press(.home)
        sleep(8)
        app.activate()
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 180))
    }

    /// Needs a golf clip as the newest video in the simulator's Photos: xcrun simctl addmedia booted clip.mp4
    func testPickFromPhotosCancelPickAgainAndSave() throws {
        let app = launch(nil)
        pickNewestVideo(app)
        XCTAssertTrue(app.buttons["cancel"].waitForExistence(timeout: 30))
        app.buttons["cancel"].tap()
        pickNewestVideo(app)
        XCTAssertTrue(app.buttons["save"].waitForExistence(timeout: 180))
        app.buttons["save"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 30))
    }

    private func pickNewestVideo(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["choose"].waitForExistence(timeout: 20))
        app.buttons["choose"].tap()
        let video = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        // The picker belongs to the system, so its cells can be seen but not tapped directly.
        sleep(1)
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testSaysSoWhenAFileIsNotAVideo() {
        XCTAssertTrue(launch("/nothing/here.mov").staticTexts["problem"].waitForExistence(timeout: 20))
    }
}
