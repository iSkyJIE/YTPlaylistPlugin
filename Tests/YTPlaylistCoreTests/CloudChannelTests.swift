import Foundation
import XCTest
@testable import YTPlaylistCore

// Listing parsing (the subscription file) + the bundled snapshot.
// The fixture is a small tvbox.json fragment in the same shape as
// the real file; no live fetch here (that is LiveVerificationTests).

final class CloudChannelTests: XCTestCase {

    private static let fixtureJSON = """
    {
      "yingxiaMusic": {
        "api": "https://example.com/music.abcdef1234567890.js",
        "channels": [
          {
            "id": "migu",
            "platforms": ["migu"],
            "names": { "zh-Hans": "咪咕音乐", "en": "Migu Music" },
            "details": { "zh-Hans": "官方 API", "en": "Official API" }
          },
          {
            "id": "gdstudio",
            "platforms": ["netease"],
            "budget": 50,
            "names": { "zh-Hans": "GD Studio", "en": "GD Studio" }
          },
          {
            "id": "xinghai",
            "platforms": ["kuwo", "netease"],
            "budget": 30,
            "names": { "zh-Hans": "星海", "en": "Xinghai" }
          }
        ],
        "order": [
          ["migu", "migu"],
          ["netease", "gdstudio"],
          ["kuwo", "xinghai"],
          ["netease", "xinghai"]
        ],
        "primaries": 4,
        "notes": [{ "zh-Hans": "测试备注", "en": "Test note" }]
      }
    }
    """.data(using: .utf8)!

    func testParseFixture() throws {
        let listing = try CloudMusicListing.parse(Self.fixtureJSON)
        XCTAssertEqual(listing.channels.count, 3)
        XCTAssertEqual(listing.channels.map(\.id), ["migu", "gdstudio", "xinghai"])
        XCTAssertEqual(listing.routes.order.count, 4)
        XCTAssertEqual(listing.routes.order[0].provider, "migu")
        XCTAssertEqual(listing.routes.order[0].platform, .migu)
        XCTAssertEqual(listing.routes.primaries, 4)
        XCTAssertEqual(listing.notes(languageCode: "zh-Hans"), ["测试备注"])
        XCTAssertEqual(listing.notes(languageCode: "en"), ["Test note"])

        let gd = listing.channels[1]
        XCTAssertEqual(gd.budget, 50)
        XCTAssertEqual(gd.platforms, [.netease])
        XCTAssertEqual(gd.displayName(languageCode: "zh-Hans"), "GD Studio")
        XCTAssertEqual(gd.displayName(languageCode: "en"), "GD Studio")

        let xinghai = listing.channels[2]
        XCTAssertEqual(xinghai.budget, 30)
        XCTAssertEqual(xinghai.platforms, [.kuwo, .netease])
        XCTAssertEqual(xinghai.displayName(languageCode: "zh-Hans"), "星海")
        XCTAssertEqual(xinghai.displayName(languageCode: "en"), "Xinghai")

        // A channel with no budget parses as unlimited.
        XCTAssertNil(listing.channels[0].budget)
    }

    func testParseMissingSectionThrows() {
        let empty = "{}".data(using: .utf8)!
        XCTAssertThrowsError(try CloudMusicListing.parse(empty))
    }

    func testBundledSnapshotSanity() {
        // The snapshot bundled with the plugin (fetched 2026-12-07)
        // must be usable offline: six channels, the subscription
        // order, and the four primaries.
        let listing = CloudMusicListing.bundled
        XCTAssertEqual(listing.channels.count, 6)
        XCTAssertEqual(
            listing.channels.map(\.id).sorted(),
            ["gdstudio", "hyw", "migu", "nianxin", "vkeys", "xinghai"]
        )
        XCTAssertEqual(listing.routes.order.first?.provider, "migu")
        XCTAssertEqual(listing.routes.primaries, 4)
        XCTAssertFalse(listing.notes(languageCode: "en").isEmpty)
        XCTAssertEqual(CloudMusicListing.subscriptionURL.absoluteString, "https://bright-harbor.pages.dev/v1/tvbox.json")
        // Every route's provider exists in the channel list.
        let ids = Set(listing.channels.map(\.id))
        for route in listing.routes.order {
            XCTAssertTrue(ids.contains(route.provider), "route provider \(route.provider) has no channel")
        }
        // GD and Xinghai carry their budgets; the others don't.
        let budgets = Dictionary(uniqueKeysWithValues: listing.channels.compactMap { channel in
            channel.budget.map { (channel.id, $0) }
        })
        XCTAssertEqual(budgets["gdstudio"], 50)
        XCTAssertEqual(budgets["xinghai"], 30)
    }
}
