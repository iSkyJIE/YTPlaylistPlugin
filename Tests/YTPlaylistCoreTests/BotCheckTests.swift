import Foundation
import XCTest
@testable import YTPlaylistCore

// Bot-check classification (CI run 47773729733): YouTube answers
// datacenter IPs with "Sign in to confirm you're not a bot" instead of
// data. Build #11 added a second shape: HTTP 403 with no body at all
// from the player/browse endpoints. These tests cover the detection
// without any network.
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

    // MARK: - HTTP 403 classification (CI Build #11)

    func testHTTP403IsBotCheck() {
        // A 403 carries no JSON body to inspect — the status alone is
        // the signal, even with an empty body or an error JSON.
        XCTAssertEqual(InnerTubeClient.botCheckError(statusCode: 403, data: Data()), .botCheck)
        let body = "{\"error\":{\"code\":403}}".data(using: .utf8)!
        XCTAssertEqual(InnerTubeClient.botCheckError(statusCode: 403, data: body), .botCheck)
    }

    func testBotCheckErrorOn200Body() {
        let html = "<div>Sign in to confirm you're not a bot</div>".data(using: .utf8)!
        XCTAssertEqual(InnerTubeClient.botCheckError(statusCode: 200, data: html), .botCheck)
    }

    func testBotCheckErrorNilOtherwise() {
        let json = "{\"contents\":{}}".data(using: .utf8)!
        XCTAssertNil(InnerTubeClient.botCheckError(statusCode: 200, data: json))
        // Other non-2xx statuses are NOT bot-checks; the caller still
        // reports them as plain .httpStatus.
        XCTAssertNil(InnerTubeClient.botCheckError(statusCode: 404, data: Data()))
        XCTAssertNil(InnerTubeClient.botCheckError(statusCode: 500, data: Data()))
        XCTAssertNil(InnerTubeClient.botCheckError(statusCode: 429, data: Data()))
    }

    func testBotCheckMessageMentions403() {
        let error = PlaylistError.botCheck
        XCTAssertTrue(error.errorDescription?.contains("BOT_CHECK") == true)
        XCTAssertTrue(error.errorDescription?.contains("403") == true)
        XCTAssertTrue(error.errorDescription?.contains("not a bot") == true)
    }
}
