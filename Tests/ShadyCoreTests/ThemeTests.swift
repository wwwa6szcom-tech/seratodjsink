import Foundation
import XCTest
@testable import ShadyCore

final class ThemeTests: XCTestCase {
    private func makeRepository() -> ThemeRepository {
        ThemeRepository(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    func testAllRegionsAndIndependentVinylRoundTrip() throws {
        var theme = Theme(name: "黑红", accentHex: "#DA2222")
        for (index, region) in Region.allCases.enumerated() {
            theme[region] = Artwork(image: Data([UInt8(index + 1)]), opacity: 0.65, zoom: 1.5, x: 0.25)
        }
        let loaded = try Theme.decode(theme.encoded())
        XCTAssertEqual(loaded, theme)
        XCTAssertNotEqual(loaded[.leftVinyl], loaded[.rightVinyl])
        XCTAssertEqual(loaded.artwork.count, 8)
    }

    func testInvalidThemeRejected() throws {
        var theme = Theme()
        theme.schemaVersion = 900
        XCTAssertThrowsError(try theme.encoded())
        theme = Theme(name: "")
        XCTAssertThrowsError(try theme.encoded())
        theme = Theme(accentHex: "red")
        XCTAssertThrowsError(try theme.encoded())
        theme = Theme()
        theme.artwork["../unsafe"] = Artwork(image: Data([1]))
        XCTAssertThrowsError(try theme.encoded())
        theme = Theme()
        theme[.leftVinyl] = Artwork(image: Data([1]), zoom: 99)
        XCTAssertThrowsError(try theme.encoded())
    }

    func testSaveThenRestoreDefaultCreatesPreviousBackup() throws {
        let repo = makeRepository()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        let custom = Theme(name: "custom")
        try repo.commit(custom)
        try repo.commit(Theme(), preserving: custom)
        XCTAssertEqual(try repo.loadCurrent(), Theme())
        let history = try repo.backups()
        XCTAssertEqual(history.count, 1)
        let first = try XCTUnwrap(history.first)
        let restored = try repo.loadBackup(id: first.id)
        XCTAssertEqual(restored, custom)
        try repo.commit(restored, preserving: Theme())
        XCTAssertEqual(try repo.loadCurrent(), custom)
        XCTAssertEqual(try repo.backups().count, 2)
    }

    func testUnsavedDraftPreservedOnReset() throws {
        let repo = makeRepository()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        var draft = Theme(name: "未保存")
        draft[.rightVinyl] = Artwork(image: Data([0xAB]))
        try repo.commit(Theme(), preserving: draft)
        let history = try repo.backups()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(try repo.loadBackup(id: history[0].id), draft)
    }

    func testFailedCommitLeavesCurrentUntouched() throws {
        let repo = makeRepository()
        defer { try? FileManager.default.removeItem(at: repo.root) }
        let valid = Theme(name: "valid")
        try repo.commit(valid)
        XCTAssertThrowsError(try repo.commit(Theme(name: "")))
        XCTAssertEqual(try repo.loadCurrent(), valid)
        XCTAssertEqual(try repo.backups().count, 0)
    }

    func testExportRoundtripAndUnsafePaths() throws {
        let repo = makeRepository()
        let external = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".shadyskin")
        defer {
            try? FileManager.default.removeItem(at: repo.root)
            try? FileManager.default.removeItem(at: external)
        }
        try repo.commit(Theme())
        let custom = Theme(name: "Share")
        try repo.export(custom, to: external)
        XCTAssertEqual(try repo.readFile(external), custom)
        XCTAssertThrowsError(try repo.loadBackup(id: "../../current"))
        XCTAssertThrowsError(try repo.export(custom, to: repo.root.appendingPathComponent("current.shadyskin")))
        XCTAssertThrowsError(try repo.export(custom, to: URL(fileURLWithPath: "/Applications/Example.app/Contents/test.shadyskin")))
    }

    func testOversizeImageRejected() throws {
        var theme = Theme()
        theme[.workspace] = Artwork(image: Data(count: Theme.maxImageBytes + 1))
        XCTAssertThrowsError(try theme.encoded())
    }
}
