// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
@testable import DesgranaCore

final class X32SceneTests: XCTestCase {

    // MARK: - Helpers

    private func parse(_ content: String, filename: String = "MyScene.scn") throws -> SnapInfo {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(filename)
        try content.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try parseX32Scene(at: tmp)
    }

    // MARK: - Channel names

    func testChannelNameBasic() throws {
        let info = try parse("""
        /ch/01/config/name "Kick"
        /ch/02/config/name "Snare Top"
        """)
        XCTAssertEqual(info.channelNames[1], "Kick")
        XCTAssertEqual(info.channelNames[2], "Snare_Top")
    }

    func testChannelNameAllThirtyTwo() throws {
        var lines = (1...32).map { String(format: "/ch/%02d/config/name \"Ch%02d\"", $0, $0) }
        lines.append("")  // trailing newline
        let info = try parse(lines.joined(separator: "\n"))
        XCTAssertEqual(info.channelNames.count, 32)
        XCTAssertEqual(info.channelNames[32], "Ch32")
    }

    func testEmptyNameIsOmitted() throws {
        let info = try parse("""
        /ch/01/config/name ""
        /ch/02/config/name "Snare"
        """)
        XCTAssertNil(info.channelNames[1])
        XCTAssertEqual(info.channelNames[2], "Snare")
    }

    func testChannelNameWithSpaces() throws {
        let info = try parse(#"/ch/01/config/name "Kick Drum Low""#)
        XCTAssertEqual(info.channelNames[1], "Kick_Drum_Low")
    }

    func testChannelNameUnsafeChars() throws {
        let info = try parse(#"/ch/01/config/name "Bass/Guitar""#)
        XCTAssertEqual(info.channelNames[1], "BassGuitar")
    }

    // MARK: - Scene name

    func testSceneNamePresent() throws {
        let info = try parse(#"/show/name "My Live Show""#)
        XCTAssertEqual(info.sceneName, "My Live Show")
    }

    func testSceneNameAbsentFallsBackToFilename() throws {
        let info = try parse("/ch/01/config/name \"Kick\"", filename: "ROCK_SHOW.scn")
        XCTAssertEqual(info.sceneName, "ROCK_SHOW")
    }

    // MARK: - Malformed / edge-case lines

    func testCommentLinesIgnored() throws {
        let info = try parse("""
        # This is a comment
        /ch/01/config/name "Kick"
        """)
        XCTAssertEqual(info.channelNames[1], "Kick")
    }

    func testBarePathNoValue() throws {
        XCTAssertNoThrow(try parse("/ch/01/config/name"))
        let info = try parse("/ch/01/config/name")
        XCTAssertTrue(info.channelNames.isEmpty)
    }

    func testUnknownPathIgnored() throws {
        XCTAssertNoThrow(try parse("/some/unknown/path 42"))
        let info = try parse("/some/unknown/path 42\n/ch/01/config/name \"Kick\"")
        XCTAssertEqual(info.channelNames[1], "Kick")
    }

    func testEmptyFile() throws {
        let info = try parse("")
        XCTAssertTrue(info.channelNames.isEmpty)
    }

    func testBlankLinesIgnored() throws {
        let info = try parse("\n\n/ch/01/config/name \"Kick\"\n\n")
        XCTAssertEqual(info.channelNames[1], "Kick")
    }
}

// MARK: - sanitizeChannelName tests

final class SanitizeChannelNameTests: XCTestCase {
    func testUnsafeCharsRemoved() {
        XCTAssertEqual(sanitizeChannelName("Bass/Guitar"), "BassGuitar")
        XCTAssertEqual(sanitizeChannelName("Kick:Drum"), "KickDrum")
    }

    func testLeadingTrailingSpacesTrimmed() {
        XCTAssertEqual(sanitizeChannelName("  Kick  "), "Kick")
    }

    func testInternalSpacesCollapsedToUnderscore() {
        XCTAssertEqual(sanitizeChannelName("Kick Drum"), "Kick_Drum")
        XCTAssertEqual(sanitizeChannelName("Kick  Drum"), "Kick_Drum")
    }

    func testControlCharsRemoved() {
        XCTAssertEqual(sanitizeChannelName("Ki\u{0}ck\u{7}\u{1B}"), "Kick")
    }
}

// MARK: - Short filenames

final class ShortFilenameTests: XCTestCase {
    private func shortNames(_ names: [Int: String]) -> [String] {
        buildOutputSpecs(
            activePairs: [], pairedChannels: [], numChannels: names.count,
            channelNames: names, outputDir: URL(fileURLWithPath: "/out"),
            prefix: "", useShortFilenames: true
        ).map { $0.url.lastPathComponent }
    }

    func testWindowsReservedNamesSuffixed() {
        XCTAssertEqual(
            shortNames([1: "CON", 2: "aux", 3: "Com1", 4: "LPT9"]),
            ["CON_.wav", "aux_.wav", "Com1_.wav", "LPT9_.wav"]
        )
    }

    func testRegularNamesUnchanged() {
        XCTAssertEqual(shortNames([1: "Console", 2: "COM10"]), ["Console.wav", "COM10.wav"])
    }

    func testDuplicateNamesGetChannelSuffix() {
        XCTAssertEqual(
            shortNames([1: "Spare", 2: "Kick", 3: "Spare"]),
            ["Spare_ch01.wav", "Kick.wav", "Spare_ch03.wav"]
        )
    }

    func testCaseOnlyDuplicatesGetChannelSuffix() {
        XCTAssertEqual(shortNames([1: "Kick", 2: "KICK"]), ["Kick_ch01.wav", "KICK_ch02.wav"])
    }

    func testStereoAndMonoDuplicateGetChannelSuffix() {
        let names = buildOutputSpecs(
            activePairs: [StereoPair(left: 1, right: 2)], pairedChannels: [1, 2], numChannels: 3,
            channelNames: [1: "OH_L", 2: "OH_R", 3: "OH"], outputDir: URL(fileURLWithPath: "/out"),
            prefix: "", useShortFilenames: true
        ).map { $0.url.lastPathComponent }

        XCTAssertEqual(names, ["OH_ch01-02.wav", "OH_ch03.wav"])
    }
}
