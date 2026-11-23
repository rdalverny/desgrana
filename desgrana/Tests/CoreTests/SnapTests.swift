// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
@testable import DesgranaCore

final class SnapTests: XCTestCase {

    // Writes JSON to a temp file, parses it, removes the file.
    private func parse(_ json: String) throws -> SnapInfo {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".snap")
        try json.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try parseSnap(at: tmp)
    }

    // Builds a minimal valid snap JSON from structured args and parses it.
    // `extraAE` merges extra ae_data tables (e.g. "main" for bus sources).
    private func snap(
        channels: [String: Any] = [:],
        io: [String: Any]? = nil,
        extraAE: [String: Any] = [:],
        activeScene: String? = nil
    ) throws -> SnapInfo {
        var ae: [String: Any] = ["ch": channels]
        if let io { ae["io"] = io }
        for (k, v) in extraAE { ae[k] = v }
        var root: [String: Any] = ["ae_data": ae]
        if let activeScene { root["active_scene"] = activeScene }
        let data = try JSONSerialization.data(withJSONObject: root)
        return try parse(String(data: data, encoding: .utf8)!)
    }

    // MARK: - Errors

    func testMissingFile() {
        XCTAssertThrowsError(try parseSnap(at: URL(fileURLWithPath: "/nonexistent/path.snap"))) {
            guard case SnapError.cannotRead = $0 else {
                XCTFail("Expected cannotRead, got \($0)"); return
            }
        }
    }

    func testInvalidJSON() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".snap")
        try "not json".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertThrowsError(try parseSnap(at: tmp)) {
            guard case SnapError.invalidJSON = $0 else {
                XCTFail("Expected invalidJSON, got \($0)"); return
            }
        }
    }

    func testMissingChannelData() throws {
        XCTAssertThrowsError(try parse(#"{"ae_data": {}}"#)) {
            guard case SnapError.missingChannelData = $0 else {
                XCTFail("Expected missingChannelData, got \($0)"); return
            }
        }
    }

    // MARK: - Channel names

    func testChannelNameDirect() throws {
        let info = try snap(channels: ["1": ["name": "Kick"]])
        XCTAssertEqual(info.channelNames[1], "Kick")
    }

    func testChannelNameEmptyOmitted() throws {
        let info = try snap(channels: ["1": ["name": ""]])
        XCTAssertNil(info.channelNames[1])
    }

    func testChannelNameSanitized() throws {
        let info = try snap(channels: ["1": ["name": "Bass/Guitar"]])
        XCTAssertEqual(info.channelNames[1], "BassGuitar")
    }

    func testChannelNameFallbackToInputRouting() throws {
        let info = try snap(
            channels: ["1": ["name": "",
                             "in": ["conn": ["grp": "local", "in": 1]]]],
            io: ["in": ["local": ["1": ["name": "My Input"]]]]
        )
        XCTAssertEqual(info.channelNames[1], "My_Input")
    }

    func testChannelNameDirectTakesPriorityOverRouting() throws {
        let info = try snap(
            channels: ["1": ["name": "Direct",
                             "in": ["conn": ["grp": "local", "in": 1]]]],
            io: ["in": ["local": ["1": ["name": "Routing"]]]]
        )
        XCTAssertEqual(info.channelNames[1], "Direct")
    }

    func testChannelNameFallbackEmptyRoutingOmitted() throws {
        let info = try snap(
            channels: ["1": ["name": "",
                             "in": ["conn": ["grp": "local", "in": 1]]]],
            io: ["in": ["local": ["1": ["name": ""]]]]
        )
        XCTAssertNil(info.channelNames[1])
    }

    // MARK: - USB stereo pairs

    // Wing USB stereo: stereo is indicated by io.in.USB.N.mode="ST".
    // The pair is (usbIn, usbIn+1) and the name is keyed by usbIn, not by Wing channel number.
    func testUsbStereoChannelProducesPair() throws {
        let info = try snap(
            channels: ["1": ["name": "BD",
                             "in": ["conn": ["grp": "USB", "in": 1]]]],
            io: ["in": ["USB": ["1": ["mode": "ST"]]]]
        )
        XCTAssertEqual(info.hwStereoPairs.count, 1)
        XCTAssertEqual(info.hwStereoPairs[0].left,  1)
        XCTAssertEqual(info.hwStereoPairs[0].right, 2)
        // Name keyed by WAV track 1 (= USB in 1), not Wing ch 1 (same here, but explicit)
        XCTAssertEqual(info.channelNames[1], "BD")
        XCTAssertNil(info.channelNames[2])
    }

    func testUsbMonoChannelNoPair() throws {
        let info = try snap(
            channels: ["1": ["name": "BD",
                             "in": ["conn": ["grp": "USB", "in": 1]]]],
            io: ["in": ["USB": ["1": ["mode": "M"]]]]
        )
        XCTAssertTrue(info.hwStereoPairs.isEmpty)
    }

    func testUsbMidSideChannelProducesPair() throws {
        let info = try snap(
            channels: ["1": ["name": "OH",
                             "in": ["conn": ["grp": "USB", "in": 3]]]],
            io: ["in": ["USB": ["3": ["mode": "M/S"]]]]
        )
        XCTAssertEqual(info.hwStereoPairs.count, 1)
        XCTAssertEqual(info.hwStereoPairs[0].left,  3)
        XCTAssertEqual(info.hwStereoPairs[0].right, 4)
        XCTAssertEqual(info.channelNames[3], "OH")
    }

    // Reproduces the reported bug: 4 Wing channels in ST/USB mode, each taking 2 WAV tracks.
    // Wing ch1=BD(USB1+2), ch2=SD(USB3+4), ch3=Toms(USB5+6), ch4=OH(USB7+8).
    // Expected: 4 pairs keyed by USB input number; names keyed by left USB track.
    func testUsbStereoFourChannels() throws {
        let channels: [String: Any] = [
            "1": ["name": "BD",   "in": ["conn": ["grp": "USB", "in": 1]]],
            "2": ["name": "SD",   "in": ["conn": ["grp": "USB", "in": 3]]],
            "3": ["name": "Toms", "in": ["conn": ["grp": "USB", "in": 5]]],
            "4": ["name": "OH",   "in": ["conn": ["grp": "USB", "in": 7]]]
        ]
        let io: [String: Any] = ["in": ["USB": [
            "1": ["mode": "ST"], "3": ["mode": "ST"],
            "5": ["mode": "ST"], "7": ["mode": "ST"]
        ]]]
        let info = try snap(channels: channels, io: io)

        XCTAssertEqual(info.hwStereoPairs.count, 4)
        let lefts = info.hwStereoPairs.map(\.left)
        XCTAssertEqual(lefts, [1, 3, 5, 7])
        let rights = info.hwStereoPairs.map(\.right)
        XCTAssertEqual(rights, [2, 4, 6, 8])

        XCTAssertEqual(info.channelNames[1], "BD")
        XCTAssertEqual(info.channelNames[3], "SD")
        XCTAssertEqual(info.channelNames[5], "Toms")
        XCTAssertEqual(info.channelNames[7], "OH")
        // Right-side USB tracks have no name
        XCTAssertNil(info.channelNames[2])
        XCTAssertNil(info.channelNames[4])
        XCTAssertNil(info.channelNames[6])
        XCTAssertNil(info.channelNames[8])
    }

    // MARK: - Card recorder bus sources (MAIN, BUS, EXT)

    // A stereo main bus routed to two consecutive card outputs (grp=MAIN, in=1/2)
    // links as one pair; both legs take the bus name from ae_data.main.
    func testCardMainBusStereoPair() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "MAIN", "in": 1],
            "2": ["grp": "MAIN", "in": 2]
        ]]]
        let main: [String: Any] = ["1": ["name": "MainPA", "busmono": false]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["main": main])

        XCTAssertEqual(info.hwStereoPairs.count, 1)
        XCTAssertEqual(info.hwStereoPairs[0].left,  1)
        XCTAssertEqual(info.hwStereoPairs[0].right, 2)
        // Both legs share the bus name so the combined file collapses to one.
        XCTAssertEqual(info.channelNames[1], "MainPA")
        XCTAssertEqual(info.channelNames[2], "MainPA")
    }

    // A mono main bus (busmono=true) must not be linked into a stereo pair.
    func testCardMainBusMonoNoPair() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "MAIN", "in": 1],
            "2": ["grp": "MAIN", "in": 2]
        ]]]
        let main: [String: Any] = ["1": ["name": "MainPA", "busmono": true]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["main": main])

        XCTAssertTrue(info.hwStereoPairs.isEmpty)
    }

    // A second stereo main bus lands on legs 3/4 → bus number (in-1)/2+1 = 2.
    func testCardMainSecondBusLegMapping() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "5": ["grp": "MAIN", "in": 3],
            "6": ["grp": "MAIN", "in": 4]
        ]]]
        let main: [String: Any] = ["2": ["name": "MainSub", "busmono": false]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["main": main])

        XCTAssertEqual(info.hwStereoPairs.count, 1)
        XCTAssertEqual(info.hwStereoPairs[0].left, 5)
        XCTAssertEqual(info.channelNames[5], "MainSub")
        XCTAssertEqual(info.channelNames[6], "MainSub")
    }

    // An unnamed stereo main bus still pairs; both legs fall back to the group name
    // so the combined file collapses to "MAIN", not "MAIN_1"/"MAIN_2".
    func testCardMainBusUnnamedFallsBackToGroup() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "MAIN", "in": 1],
            "2": ["grp": "MAIN", "in": 2]
        ]]]
        let main: [String: Any] = ["1": ["name": "", "busmono": false]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["main": main])

        XCTAssertEqual(info.hwStereoPairs.count, 1)
        XCTAssertEqual(info.channelNames[1], "MAIN")
        XCTAssertEqual(info.channelNames[2], "MAIN")
    }

    // BUS and MTX share the MAIN layout (2 legs per bus). A stereo bus routed to the
    // card links as one pair named from ae_data.bus / ae_data.mtx.
    func testCardBusStereoPair() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "BUS", "in": 1],
            "2": ["grp": "BUS", "in": 2]
        ]]]
        let bus: [String: Any] = ["1": ["name": "DrumsBus", "busmono": false]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["bus": bus])

        XCTAssertEqual(info.hwStereoPairs, [StereoPair(left: 1, right: 2)])
        XCTAssertEqual(info.channelNames[1], "DrumsBus")
        XCTAssertEqual(info.channelNames[2], "DrumsBus")
    }

    func testCardMtxStereoPair() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "MTX", "in": 1],
            "2": ["grp": "MTX", "in": 2]
        ]]]
        let mtx: [String: Any] = ["1": ["name": "Stream", "busmono": false]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["mtx": mtx])

        XCTAssertEqual(info.hwStereoPairs, [StereoPair(left: 1, right: 2)])
        XCTAssertEqual(info.channelNames[1], "Stream")
    }

    // MARK: - Real snap fixture

    // Parses the real Wing Rack snap from the bug reporter (case07_usb_stereo).
    // 4 Wing channels with USB stereo sources (BD/SD/Toms/OH on USB 1,3,5,7),
    // plus LCL channels with overlapping track numbers.
    // Verifies that USB stereo pairs and names are correct with no duplicates.
    func testRealSnapUsbStereo() throws {
        let snapURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()          // CoreTests/
            .deletingLastPathComponent()          // Tests/
            .appendingPathComponent("fixtures/case07_usb_stereo/session/USB_Stereo.snap")
        let info = try parseSnap(at: snapURL)

        // The 4 USB stereo pairs must appear exactly once each, in order.
        let lefts = info.hwStereoPairs.map(\.left)
        XCTAssertTrue(lefts.contains(1), "missing BD pair")
        XCTAssertTrue(lefts.contains(3), "missing SD pair")
        XCTAssertTrue(lefts.contains(5), "missing Toms pair")
        XCTAssertTrue(lefts.contains(7), "missing OH pair")

        // No duplicates.
        XCTAssertEqual(lefts.count, Set(lefts).count, "duplicate pairs found: \(lefts)")

        // Names keyed by USB input number (= left WAV track), not Wing channel number.
        XCTAssertEqual(info.channelNames[1], "BD")
        XCTAssertEqual(info.channelNames[3], "SD")
        XCTAssertEqual(info.channelNames[5], "Toms")
        XCTAssertEqual(info.channelNames[7], "OH")

        // Card routing names both halves of a stereo pair from the same source input.
        XCTAssertEqual(info.channelNames[2], "BD")
        XCTAssertEqual(info.channelNames[4], "SD")
        XCTAssertEqual(info.channelNames[6], "Toms")
        XCTAssertEqual(info.channelNames[8], "OH")
    }

    // MARK: - Channel colors

    // Wing palette, WING remote protocols v3.1.0-3, appendix "WING Colors".
    private let green  = TrackColor(red: 0x01, green: 0xB2, blue: 0x3E) // 5
    private let yellow = TrackColor(red: 0xF2, green: 0xDE, blue: 0x01) // 7
    private let brown  = TrackColor(red: 0xC0, green: 0x6A, blue: 0x1F) // 8
    private let red    = TrackColor(red: 0xDE, green: 0x1F, blue: 0x40) // 9
    private let cyan   = TrackColor(red: 0x00, green: 0xCD, blue: 0xD2) // 4
    private let grey   = TrackColor(red: 0xE0, green: 0xE0, blue: 0xE0) // 18

    func testColorStripDirect() throws {
        let info = try snap(channels: ["1": ["col": 7]])
        XCTAssertEqual(info.channelColors[1], yellow)
    }

    func testColorDefaultOmitted() throws {
        let info = try snap(channels: ["1": ["col": 1]])
        XCTAssertNil(info.channelColors[1])
    }

    func testColorOutOfPaletteOmitted() throws {
        let info = try snap(channels: ["1": ["col": 0], "2": ["col": 19], "3": ["col": 18]])
        XCTAssertNil(info.channelColors[1])
        XCTAssertNil(info.channelColors[2])
        XCTAssertEqual(info.channelColors[3], grey)
    }

    func testColorStripFallbackToInput() throws {
        let info = try snap(
            channels: ["1": ["col": 1, "in": ["conn": ["grp": "LCL", "in": 1]]]],
            io: ["in": ["LCL": ["1": ["col": 4]]]]
        )
        XCTAssertEqual(info.channelColors[1], cyan)
    }

    func testColorStripTakesPriorityOverInput() throws {
        let info = try snap(
            channels: ["1": ["col": 5, "in": ["conn": ["grp": "LCL", "in": 1]]]],
            io: ["in": ["LCL": ["1": ["col": 4]]]]
        )
        XCTAssertEqual(info.channelColors[1], green)
    }

    // Both tracks of a USB stereo source carry the strip color, so an unlinked pair keeps it.
    func testColorUsbStereoBothTracks() throws {
        let info = try snap(
            channels: ["1": ["col": 9, "in": ["conn": ["grp": "USB", "in": 3]]]],
            io: ["in": ["USB": ["3": ["mode": "ST"]]]]
        )
        XCTAssertEqual(info.channelColors[3], red)
        XCTAssertEqual(info.channelColors[4], red)
    }

    func testColorCardInput() throws {
        let io: [String: Any] = [
            "out": ["CRD": ["1": ["grp": "LCL", "in": 2]]],
            "in": ["LCL": ["2": ["col": 5]]]
        ]
        let info = try snap(channels: ["1": ["col": 9]], io: io)
        XCTAssertEqual(info.channelColors[1], green)
    }

    func testColorCardBus() throws {
        let io: [String: Any] = ["out": ["CRD": [
            "1": ["grp": "MAIN", "in": 1],
            "2": ["grp": "MAIN", "in": 2]
        ]]]
        let main: [String: Any] = ["1": ["name": "MainPA", "col": 9]]
        let info = try snap(channels: ["1": [:]], io: io, extraAE: ["main": main])
        XCTAssertEqual(info.channelColors[1], red)
        XCTAssertEqual(info.channelColors[2], red)
    }

    // case07: card tracks 1..8 come from USB 1..8 (col 8); tracks 9+ are unrouted.
    func testRealSnapColors() throws {
        let snapURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("fixtures/case07_usb_stereo/session/USB_Stereo.snap")
        let info = try parseSnap(at: snapURL)

        for track in 1...8 {
            XCTAssertEqual(info.channelColors[track], brown, "track \(track)")
        }
        XCTAssertNil(info.channelColors[9])
    }

    // MARK: - Scene and show names

    func testActiveSceneWindowsPath() throws {
        let info = try snap(activeScene: "I:/ROCK THE END/LIVE TRIPLE B.snap")
        XCTAssertEqual(info.sceneName, "LIVE TRIPLE B")
        XCTAssertEqual(info.showName, "ROCK THE END")
    }

    func testActiveSceneBackslashes() throws {
        let info = try snap(activeScene: "I:\\ROCK THE END\\LIVE TRIPLE B.snap")
        XCTAssertEqual(info.sceneName, "LIVE TRIPLE B")
        XCTAssertEqual(info.showName, "ROCK THE END")
    }

    func testActiveSceneNoDriveLetter() throws {
        let info = try snap(activeScene: "MY SHOW/MY SCENE.snap")
        XCTAssertEqual(info.sceneName, "MY SCENE")
        XCTAssertEqual(info.showName, "MY SHOW")
    }

    func testActiveSceneSingleComponent() throws {
        let info = try snap(activeScene: "SCENE.snap")
        XCTAssertEqual(info.sceneName, "SCENE")
        XCTAssertNil(info.showName)
    }

    func testActiveSceneDriveLetterSkipsShowName() throws {
        // "I:" has count <= 2 so it is treated as a drive letter and not set as showName.
        let info = try snap(activeScene: "I:/SCENE.snap")
        XCTAssertEqual(info.sceneName, "SCENE")
        XCTAssertNil(info.showName)
    }

    func testActiveSceneAbsent() throws {
        let info = try snap()
        XCTAssertNil(info.sceneName)
        XCTAssertNil(info.showName)
    }

    func testActiveSceneEmpty() throws {
        let info = try snap(activeScene: "")
        XCTAssertNil(info.sceneName)
        XCTAssertNil(info.showName)
    }
}
