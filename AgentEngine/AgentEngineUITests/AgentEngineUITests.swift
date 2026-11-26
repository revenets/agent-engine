//
//  AgentEngineUITests.swift
//  AgentEngineUITests
//
//  Created by Dmitrij Revenets on 03.09.2026.
//

import XCTest

final class AgentEngineUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchesWithoutTouchingUserFiles() throws {
        let app = makeApp()
        app.launch()
        XCTAssertNotEqual(app.state, .notRunning)
        app.terminate()
    }

    /// Mirrors `AppServices.uiTestingArgument`; without it the app would load real sessions and rewrite real hook files.
    private func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("-AgentEngineUITesting")
        return app
    }
}
