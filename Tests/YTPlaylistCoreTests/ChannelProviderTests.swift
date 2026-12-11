import Foundation
import XCTest
@testable import AlohaCore

// Channel response parsing (pure functions, no network): one
// fixture per provider, plus the Migu unscramble round-trip, the
// tier-retone transform, and the ID split.

final class ChannelProviderTests: XCTestCase {

    private func json(_ text: String) -> [String: Any] {
        // swiftlint:disable:next force_cast
        try! JSONSerialization.jsonObject(with: text.data(using: .utf8)!) as! [String: Any]
    }

    // MARK: vkeys (QQ)

    func testVKeysParse() throws {
        let stream = try VKeysProvider.parse(json("""
        {"code": 0, "data": {"url": "https://example.com/a.flac", "kbps": "999"}}
        """))
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/a.flac")
        XCTAssertEqual(stream.upstream, "vkeys")
        XCTAssertEqual(stream.claimedQuality, "999")
    }

    func testVKeysNoResource() {
        XCTAssertThrowsError(try VKeysProvider.parse(json("""
        {"code": 404, "message": "not found"}
        """))) { error in
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    func testVKeysRateLimited() {
        XCTAssertThrowsError(try VKeysProvider.parse(json("""
        {"code": -1, "message": "请求频繁"}
        """))) { error in
            if case .rateLimited = error as? SourceError { return }
            XCTFail("expected rateLimited, got \(error)")
        }
    }

    func testVKeysUpstreamRisk() {
        XCTAssertThrowsError(try VKeysProvider.parse(json("""
        {"code": -1, "message": "风控"}
        """))) { error in
            XCTAssertEqual(error as? SourceError, .upstreamRisk)
        }
    }

    // MARK: gdstudio (NetEase)

    func testGDStudioParse() throws {
        let stream = try GDStudioProvider.parse(json("""
        {"url": "https://example.com/b.mp3", "br": "320"}
        """))
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/b.mp3")
        XCTAssertEqual(stream.upstream, "gdstudio")
        XCTAssertEqual(stream.claimedQuality, "br 320")
    }

    func testGDStudioNoResource() {
        XCTAssertThrowsError(try GDStudioProvider.parse(json("{}"))) { error in
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    func testGDStudioInvalidResponse() {
        XCTAssertThrowsError(try GDStudioProvider.parse(json("""
        {"msg": "song not found"}
        """))) { error in
            if case .invalidResponse = error as? SourceError { return }
            XCTFail("expected invalidResponse, got \(error)")
        }
    }

    // MARK: nianxin (Kuwo / NetEase)

    func testNianxinParse() throws {
        let stream = try NianxinProvider.parse(json("""
        {"code": 200, "data": {"url": "https://example.com/c.mp3"}}
        """), level: "exhigh")
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/c.mp3")
        XCTAssertEqual(stream.upstream, "nianxin")
        XCTAssertEqual(stream.claimedQuality, "exhigh")
    }

    func testNianxinInvalidResponse() {
        XCTAssertThrowsError(try NianxinProvider.parse(json("""
        {"code": 500, "data": null}
        """), level: "standard")) { error in
            if case .invalidResponse = error as? SourceError { return }
            XCTFail("expected invalidResponse, got \(error)")
        }
    }

    // MARK: xinghai (Kuwo / NetEase)

    func testXinghaiParse() throws {
        let stream = try XinghaiProvider.parse(json("""
        {"code": 200, "url": "https://example.com/d.mp3", "quality": "flac"}
        """))
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/d.mp3")
        XCTAssertEqual(stream.upstream, "xinghai")
        XCTAssertEqual(stream.claimedQuality, "flac")
    }

    func testXinghaiNoResource() {
        XCTAssertThrowsError(try XinghaiProvider.parse(json("""
        {"code": 404, "msg": "nope"}
        """))) { error in
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    // MARK: hyw (QQ, keyed)

    func testHYWParse() throws {
        let stream = try HYWProvider.parse(json("""
        {"code": 200, "data": {"url": "https://example.com/e.flac"}, "actualQuality": "flac", "source": "tx"}
        """))
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/e.flac")
        XCTAssertEqual(stream.upstream, "hyw:tx")
        XCTAssertEqual(stream.claimedQuality, "flac")
    }

    func testHYWAuthRequired() {
        XCTAssertThrowsError(try HYWProvider.parse(json("""
        {"code": 401}
        """))) { error in
            XCTAssertEqual(error as? SourceError, .authRequired)
        }
    }

    func testHYWRequiresKey() async {
        let provider = HYWProvider()
        do {
            _ = try await provider.resolve("001", platform: .qq, quality: .high, key: "")
            XCTFail("expected authRequired without a key")
        } catch {
            XCTAssertEqual(error as? SourceError, .authRequired)
        }
    }

    // MARK: migu

    /// Scramble a payload the way the unscramble expects (magic +
    /// offset byte + JSON bytes shifted by the offset and a key
    /// byte, keyed by the plain index), then verify the round-trip
    /// recovers the JSON and `address` extracts the URL. This
    /// proves the unscramble is the inverse of the scramble; the
    /// wire format itself was observed from the resolver script.
    func testMiguUnscrambleRoundTrip() throws {
        let payload = #"{"code":"000000","data":{"url":"https://example.com/song.mp3"}}"#
        let plain = [UInt8](payload.utf8)
        let keyBytes = [UInt8](MiguProvider.scrambleKey.utf8)
        let offset = 7
        var scrambled: [UInt8] = [0xAB, 0xCD, 0x01, UInt8(offset)]
        for (i, byte) in plain.enumerated() {
            scrambled.append(UInt8((Int(byte) - offset + Int(keyBytes[i % keyBytes.count]) + 512) % 256))
        }
        let base64 = Data(scrambled).base64EncodedString()
        let body = try MiguProvider.unscramble(base64)
        XCTAssertEqual(body["code"] as? String, "000000")
        let url = try MiguProvider.address(body)
        XCTAssertEqual(url.absoluteString, "https://example.com/song.mp3")
    }

    func testMiguUnscrambleRejectsBadMagic() {
        let bad = Data([0x00, 0x00, 0x00, 0x00, 0x01]).base64EncodedString()
        XCTAssertThrowsError(try MiguProvider.unscramble(bad)) { error in
            if case .invalidResponse = error as? SourceError { return }
            XCTFail("expected invalidResponse, got \(error)")
        }
    }

    func testMiguAddressRejectsErrorCode() throws {
        let body = try MiguProvider.unscramble(
            Self.scrambled(#"{"code":"600001","data":{}}"#)
        )
        XCTAssertThrowsError(try MiguProvider.address(body)) { error in
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    func testMiguSplitID() {
        let ids = MiguProvider.splitID("12345_67890")
        XCTAssertEqual(ids?.content, "12345")
        XCTAssertEqual(ids?.copyright, "67890")
        XCTAssertNil(MiguProvider.splitID("nope"))
        XCTAssertNil(MiguProvider.splitID("_67890"))
        XCTAssertNil(MiguProvider.splitID("12345_"))
    }

    func testMiguWantedTiers() {
        XCTAssertEqual(MiguProvider.wantedTiers(.lossless), ["SQ", "HQ"])
        XCTAssertEqual(MiguProvider.wantedTiers(.high), ["HQ"])
        XCTAssertEqual(MiguProvider.wantedTiers(.standard), [])
    }

    func testMiguRetone() {
        guard let pq = MiguProvider.tiers.last,
              let sq = MiguProvider.tiers.first else {
            XCTFail("migu tiers missing")
            return
        }
        let pqPath = pq.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pq.path
        let sqPath = sq.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sq.path
        let pqURL = "https://example.com/\(pqPath)/song.mp3"
        let retuned = MiguProvider.retone(pqURL, tierName: "SQ")
        XCTAssertNotNil(retuned)
        XCTAssertTrue(retuned?.contains(sqPath) == true)
        XCTAssertTrue(retuned?.hasSuffix(".flac") == true)
        XCTAssertTrue(retuned?.contains(pqPath) == false)
        // Already the wanted tier: the same URL back.
        XCTAssertEqual(MiguProvider.retone(pqURL, tierName: "PQ"), pqURL)
        // Not a tiered URL: nil.
        XCTAssertNil(MiguProvider.retone("https://example.com/song.mp3", tierName: "SQ"))
    }

    func testResolvedStreamExpiresAt() {
        // (1.0.103, G3) A resolved stream may carry the address's
        // expiry, for the stream cache's 30 s margin; unknown
        // when the channel said nothing.
        let plain = ResolvedSourceStream(url: URL(string: "https://example.com/a.mp3")!, upstream: "vkeys")
        XCTAssertNil(plain.expiresAt)
        let until = Date().addingTimeInterval(300)
        let expiring = ResolvedSourceStream(
            url: URL(string: "https://example.com/a.mp3")!, upstream: "vkeys", expiresAt: until)
        XCTAssertEqual(expiring.expiresAt, until)
    }

    // MARK: Helpers

    private static func scrambled(_ payload: String) -> String {
        let plain = [UInt8](payload.utf8)
        let keyBytes = [UInt8](MiguProvider.scrambleKey.utf8)
        let offset = 7
        var out: [UInt8] = [0xAB, 0xCD, 0x01, UInt8(offset)]
        for (i, byte) in plain.enumerated() {
            out.append(UInt8((Int(byte) - offset + Int(keyBytes[i % keyBytes.count]) + 512) % 256))
        }
        return Data(out).base64EncodedString()
    }
}
