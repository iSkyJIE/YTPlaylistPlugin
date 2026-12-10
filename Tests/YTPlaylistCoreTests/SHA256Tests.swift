import Foundation
import XCTest
@testable import AlohaCore

// SHA-256 (1.0.81): the downloads store names a saved cover by the
// SHA-256 of its address (Yingxia `MusicDownloadLibrary.artworkFile`,
// `Sources/TVCore/MusicDownloads.swift:333-336`), and Core builds on
// Linux where CryptoKit does not exist — so the digest is pure Swift
// here, verified against the FIPS 180-4 vectors. The empty-string and
// "abc" vectors are also cross-checked with the system sha256sum.

final class SHA256Tests: XCTestCase {

    func testEmptyStringVector() {
        XCTAssertEqual(
            SHA256.hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testAbcVector() {
        XCTAssertEqual(
            SHA256.hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testLongStringVector() {
        // The 56-byte FIPS 180-4 vector: one block after padding.
        XCTAssertEqual(
            SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testMillionAVector() {
        // One million "a"s: multi-block, checked against the vector.
        XCTAssertEqual(
            SHA256.hex(String(repeating: "a", count: 1_000_000)),
            "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testDigestLengthAndHexShape() {
        XCTAssertEqual(SHA256.digest(Data("hello".utf8)).count, 32)
        XCTAssertEqual(SHA256.hex("hello").count, 64)
        XCTAssertTrue(SHA256.hex("hello").allSatisfy { $0.isHexDigit })
    }
}
