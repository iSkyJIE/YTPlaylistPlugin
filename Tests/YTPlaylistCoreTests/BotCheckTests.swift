import Foundation
import XCTest
@testable import YTPlaylistCore

// Bot-check classification (CI run 47773729733): YouTube answers
// datacenter IPs with "Sign in to confirm you're not a bot" instead of
// data. These tests cover the detection without any network.
final class BotCheckTests: XCTestCase {

    func testDetectsBotCheckPage() {
        let html = """
            <html><body><div>Sign in to confirm you're not a bot</div></body></html>
            """.data(using: .utf8)!
        XCTAssertTrue(InnerTubeClient.isBotCheckResponse(data: html))
    }

    func testDetectsBotCheckInsideJSONError() {
        // A player error body that carries the phrase still counts.
        let body = """
            {"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you're not a bot"}}
            """.data(using: .utf8)!
        XCTAssertTrue(InnerTubeClient.isBotCheckResponse(data: body))
    }

    func testNormalJSONIsNotBotCheck() {
        let body = """
            {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[]}}}
            """.data(using: .utf8)!
        XCTAssertFalse(InnerTubeClient.isBotCheckResponse(data: body))
        XCTAssertFalse(InnerTubeClient.isBotCheckResponse(data: Data()))
    }

    func testBotCheckErrorCarriesClearMessage() {
        let error = PlaylistError.botCheck
        XCTAssertTrue(error.errorDescription?.contains("BOT_CHECK") == true)
        XCTAssertTrue(error.errorDescription?.contains("not a bot") == true)
        // The plugin UI shows the existing network string for it.
        XCTAssertEqual(error.localizationKey, "playlist.error.network")
    }

    func testLiveTestClassifier() {
        XCTAssertTrue(LiveVerificationTests.isBotCheck(PlaylistError.botCheck))
        XCTAssertTrue(LiveVerificationTests.isBotCheck(
            PlaylistError.playability("Sign in to confirm you're not a bot")))
        XCTAssertFalse(LiveVerificationTests.isBotCheck(PlaylistError.noTracks))
        XCTAssertFalse(LiveVerificationTests.isBotCheck(PlaylistError.networkFailure("boom")))
    }
}
