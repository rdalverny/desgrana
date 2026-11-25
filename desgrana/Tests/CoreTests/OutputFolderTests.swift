// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
@testable import DesgranaCore

final class OutputFolderTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OutputFolderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMissingFolderIsFree() {
        XCTAssertFalse(isOccupied(root.appendingPathComponent("absent")))
    }

    func testEmptyFolderIsFree() {
        XCTAssertFalse(isOccupied(root))
    }

    func testHiddenFilesOnlyIsFree() throws {
        try Data().write(to: root.appendingPathComponent(".DS_Store"))
        XCTAssertFalse(isOccupied(root))
    }

    func testVisibleFileIsOccupied() throws {
        try Data().write(to: root.appendingPathComponent("ch01.wav"))
        XCTAssertTrue(isOccupied(root))
    }

    func testPickedFolderIsTheSaveLocation() {
        let shows = URL(fileURLWithPath: "/Users/me/Shows")
        XCTAssertEqual(saveLocation(picked: shows, folderName: "LIVE"), shows)
    }

    func testPickedSessionFolderIsNotNested() {
        let live = URL(fileURLWithPath: "/Users/me/Shows/LIVE")
        XCTAssertEqual(saveLocation(picked: live, folderName: "LIVE").path, "/Users/me/Shows")
    }

    func testFolderNameIsFilenameSafe() {
        XCTAssertEqual(sessionFolderName("Live  at: Paris"), "Live_at_Paris")
    }

    func testSubfolderIsOccupied() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sub"), withIntermediateDirectories: false)
        XCTAssertTrue(isOccupied(root))
    }
}
