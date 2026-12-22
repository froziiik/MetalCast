import XCTest
@testable import MetalCast

final class AppStateTests: XCTestCase {
    func testHUDSettingsFromOlderVersionsKeepUserChoices() throws {
        let old = Data(#"{"isVisible":true,"showFPS":false,"showResolution":true,"showLatency":true,"showGPUTime":true,"showFrameTimeGraph":false,"corner":"Bottom Right"}"#.utf8)
        let hud = try JSONDecoder().decode(HUDSettings.self, from: old)
        XCTAssertTrue(hud.isVisible)
        XCTAssertFalse(hud.showFPS)
        XCTAssertEqual(hud.corner, .bottomRight)
        XCTAssertFalse(hud.showPacing)
    }
}
