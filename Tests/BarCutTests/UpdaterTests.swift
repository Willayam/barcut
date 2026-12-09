import XCTest
@testable import BarCut

final class UpdaterTests: XCTestCase {
    func testNewerReleaseComparesByNumberNotByText() throws {
        let current = try XCTUnwrap(ReleaseVersion("1.9.0"))

        XCTAssertGreaterThan(try XCTUnwrap(ReleaseVersion("v1.10.0")), current)
        XCTAssertLessThan(try XCTUnwrap(ReleaseVersion("1.2.12")), current)
    }

    func testSameReleaseIsNotNewerWhenWrittenWithFewerFields() throws {
        let current = try XCTUnwrap(ReleaseVersion("1.3.0"))
        let offered = try XCTUnwrap(ReleaseVersion("v1.3"))

        XCTAssertEqual(offered, current)
        XCTAssertFalse(offered > current)
    }

    func testVersionThatIsNotPlainNumbersIsRejected() {
        for text in ["", "v", "1..2", "1.2-beta", "1.-2", "latest", "１.２"] {
            XCTAssertNil(ReleaseVersion(text), text)
        }
    }

    func testReadsVersionAndZipFromGitHubReleaseDescription() throws {
        let description = Data("""
        {
          "tag_name": "v1.3.0",
          "name": "v1.3.0",
          "assets": [
            {"name": "BarCut.dmg", "browser_download_url": "https://example.com/v1.3.0/BarCut.dmg"},
            {"name": "BarCut.zip", "browser_download_url": "https://example.com/v1.3.0/BarCut.zip"}
          ]
        }
        """.utf8)

        let release = try JSONDecoder().decode(LatestRelease.self, from: description)

        XCTAssertEqual(release.version, ReleaseVersion("1.3.0"))
        XCTAssertEqual(release.archive, URL(string: "https://example.com/v1.3.0/BarCut.zip"))
    }

    func testReleaseWithoutZipOffersNothingToInstall() throws {
        let description = Data(#"{"tag_name": "v1.3.0", "assets": []}"#.utf8)

        XCTAssertNil(try JSONDecoder().decode(LatestRelease.self, from: description).archive)
    }
}
