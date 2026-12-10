import Foundation
import XCTest
@testable import AlohaCore

// The range decision table and `Content-Range` parsing (1.0.80):
// what a ranged fetch answered, and what the transfer does about
// it — Yingxia `Receiver.accept`
// (`Sources/TVCore/DownloadTransfer.swift:388-404`) and
// `Transfer.total` (`:464-467`). Pure logic, so these run on Linux
// with no network. They pin the new contract; there is no old
// decision table to fail against.

final class DownloadResumeTests: XCTestCase {

    // MARK: - decide

    func test206Proceeds() {
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 206, requestedRange: true), .proceed)
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 206, requestedRange: false), .proceed)
    }

    func test200WithoutRangeProceeds() {
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 200, requestedRange: false), .proceed)
    }

    func test200ToRangeRequestRestarts() {
        // The server ignored the range: the part on disk is for a
        // file it will not resume — Yingxia `rangeLost`
        // (`DownloadTransfer.swift:80`).
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 200, requestedRange: true), .restart)
    }

    func test416ToRangeRequestRestarts() {
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 416, requestedRange: true), .restart)
    }

    func test416ToPlainRequestIsHTTPError() {
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 416, requestedRange: false), .http(416))
    }

    func testExpiredStatusesRenew() {
        for code in [401, 403, 404, 410] {
            XCTAssertEqual(
                DownloadRangeDecision.decide(statusCode: code, requestedRange: true), .expired(code))
            XCTAssertEqual(
                DownloadRangeDecision.decide(statusCode: code, requestedRange: false), .expired(code))
            XCTAssertTrue(PlaylistError.httpStatus(code).isExpiredLink)
        }
    }

    func testOtherStatusesAreHTTPFailures() {
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 500, requestedRange: true), .http(500))
        XCTAssertEqual(
            DownloadRangeDecision.decide(statusCode: 429, requestedRange: false), .http(429))
        XCTAssertFalse(PlaylistError.httpStatus(500).isExpiredLink)
        XCTAssertFalse(PlaylistError.httpStatus(200).isExpiredLink)
        XCTAssertFalse(PlaylistError.networkFailure("x").isExpiredLink)
    }

    // MARK: - Content-Range

    func testTotalFromContentRange() {
        XCTAssertEqual(DownloadRangeDecision.total(fromContentRange: "bytes 0-99/1000"), 1000)
        XCTAssertEqual(DownloadRangeDecision.total(fromContentRange: "bytes 500-999/1000"), 1000)
        XCTAssertEqual(DownloadRangeDecision.total(fromContentRange: "bytes */1000"), 1000)
        XCTAssertNil(DownloadRangeDecision.total(fromContentRange: nil))
        XCTAssertNil(DownloadRangeDecision.total(fromContentRange: "bytes 0-99/*"))
        XCTAssertNil(DownloadRangeDecision.total(fromContentRange: "garbage"))
    }

    func testStartFromContentRange() {
        XCTAssertEqual(DownloadRangeDecision.start(fromContentRange: "bytes 0-99/1000"), 0)
        XCTAssertEqual(DownloadRangeDecision.start(fromContentRange: "bytes 500-999/1000"), 500)
        XCTAssertNil(DownloadRangeDecision.start(fromContentRange: "bytes */1000"))
        XCTAssertNil(DownloadRangeDecision.start(fromContentRange: nil))
        XCTAssertNil(DownloadRangeDecision.start(fromContentRange: "garbage"))
    }
}
