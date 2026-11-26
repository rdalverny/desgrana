// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
import DesgranaBridgeC

final class SessionHandleTests: XCTestCase {

    private struct Track: Equatable {
        let left: Int32
        let right: Int32
        let label: String
    }

    private let bufLen: Int32 = 512
    private let reportNone: Int32 = 0
    private let dawReaper: Int32 = 0
    private let dawArdour: Int32 = 1
    private let splitCancelled: Int32 = -2

    private var outputDir: URL!

    override func setUpWithError() throws {
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: outputDir)
    }

    private func fixture(_ relativePath: String) -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // BridgeTests/
            .deletingLastPathComponent()  // Tests/
            .appendingPathComponent("fixtures").appendingPathComponent(relativePath).path
    }

    private func open(_ relativePath: String) throws -> UnsafeMutableRawPointer {
        var err = [CChar](repeating: 0, count: Int(bufLen))
        let handle = desgrana_session_open(fixture(relativePath), &err, bufLen)
        return try XCTUnwrap(handle, String(cString: err))
    }

    private func tracks(_ handle: UnsafeMutableRawPointer) -> [Track] {
        (0 ..< desgrana_session_track_count(handle)).map { i in
            var left: Int32 = 0, right: Int32 = 0
            var label = [CChar](repeating: 0, count: Int(bufLen))
            XCTAssertEqual(desgrana_session_track(handle, i, &left, &right, &label, bufLen), 0)
            return Track(left: left, right: right, label: String(cString: label))
        }
    }

    @discardableResult
    private func split(_ handle: UnsafeMutableRawPointer, prefix: String) -> Int32 {
        var err = [CChar](repeating: 0, count: Int(bufLen))
        let rc = desgrana_session_split(handle, outputDir.path, prefix, nil, nil, nil,
                                        nil, nil, nil, &err, bufLen, reportNone, nil, 0)
        XCTAssertEqual(rc, 0, String(cString: err))
        return rc
    }

    private func outputFiles() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: outputDir.path))
    }

    // MARK: - Open

    func testOpenMissingPathFails() {
        var err = [CChar](repeating: 0, count: Int(bufLen))
        XCTAssertNil(desgrana_session_open("/nonexistent/session", &err, bufLen))
        XCTAssertFalse(String(cString: err).isEmpty)
    }

    func testOpenReadsSessionFacts() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(desgrana_session_channels(handle), 8)
        XCTAssertEqual(desgrana_session_has_snap(handle), 1)
        XCTAssertGreaterThan(desgrana_session_duration(handle), 0)
    }

    func testTakesFoundAndLogged() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        var found: Int32 = -1, expected: Int32 = -1
        desgrana_session_takes(handle, &found, &expected)
        XCTAssertEqual(found, 1)
        XCTAssertEqual(expected, 1)
    }

    func testChannelColorComesFromTheSnap() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(desgrana_session_channel_color(handle, 1), -1, "case08 snap has no colors")
        XCTAssertEqual(desgrana_session_load_snap(handle, fixture("case07_usb_stereo/session/USB_Stereo.snap")), 0)
        XCTAssertGreaterThanOrEqual(desgrana_session_channel_color(handle, 1), 0)
    }

    // MARK: - Tracks

    func testHardwarePairsAreStereoTracks() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(tracks(handle).first, Track(left: 1, right: 2, label: "BD"))
        XCTAssertEqual(tracks(handle).count, 4)
    }

    func testUnlinkedHardwarePairGetsSideSuffixes() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        desgrana_session_toggle_link(handle, 1)

        XCTAssertEqual(Array(tracks(handle).prefix(2)), [
            Track(left: 1, right: 0, label: "BD_L"),
            Track(left: 2, right: 0, label: "BD_R")
        ])

        split(handle, prefix: "")
        XCTAssertTrue(try outputFiles().isSuperset(of: ["BD_L.wav", "BD_R.wav"]))
    }

    func testStereoLabelFoldsSideSuffixes() throws {
        let handle = try open("case05_snap/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(tracks(handle), [
            Track(left: 1, right: 0, label: "Kick"),
            Track(left: 2, right: 0, label: "Snare"),
            Track(left: 3, right: 4, label: "OH")
        ])
    }

    func testToggleLinksMonoWithNextChannel() throws {
        let handle = try open("case02_4mono/session")
        defer { desgrana_session_close(handle) }

        desgrana_session_toggle_link(handle, 1)

        XCTAssertEqual(tracks(handle).first?.left, 1)
        XCTAssertEqual(tracks(handle).first?.right, 2)
    }

    func testLinkPartnerPrefersNextThenPrevious() throws {
        let handle = try open("case02_4mono/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(desgrana_session_link_partner(handle, 1), 2)
        XCTAssertEqual(desgrana_session_link_partner(handle, 4), 3)

        desgrana_session_toggle_link(handle, 1)
        XCTAssertEqual(desgrana_session_link_partner(handle, 2), 0)
        XCTAssertEqual(desgrana_session_link_partner(handle, 3), 4)
    }

    // MARK: - Split

    func testSplitWritesMarkerSidecars() throws {
        let handle = try open("case01_stereo/session")
        defer { desgrana_session_close(handle) }

        split(handle, prefix: "test_")

        XCTAssertTrue(try outputFiles().isSuperset(of: ["test_markers.txt", "test_markers.mid"]))
    }

    func testCancelledSplitReturnsCancelledAndLeavesNoFile() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        var err = [CChar](repeating: 0, count: Int(bufLen))
        let rc = desgrana_session_split(handle, outputDir.path, "", nil, { _ in 1 }, nil,
                                        nil, nil, nil, &err, bufLen, reportNone, nil, 0)

        XCTAssertEqual(rc, splitCancelled)
        let wavs = ((try? outputFiles()) ?? []).filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(wavs, [])
    }

    // MARK: - DAW export

    func testExportBeforeSplitFails() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        var err = [CChar](repeating: 0, count: Int(bufLen))
        XCTAssertEqual(desgrana_session_export_daw(handle, dawReaper, nil, 0, &err, bufLen), -1)
    }

    // Ardour finds files by name only inside the session's media folder.
    func testArdourExportCopiesOutputsIntoTheSession() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        XCTAssertEqual(desgrana_session_ardour_copy_bytes(handle), 0, "nothing extracted yet")
        split(handle, prefix: "")
        XCTAssertGreaterThan(desgrana_session_ardour_copy_bytes(handle), 0)

        var err = [CChar](repeating: 0, count: Int(bufLen))
        XCTAssertEqual(desgrana_session_export_daw(handle, dawArdour, nil, 0, &err, bufLen), 0,
                       String(cString: err))

        let media = outputDir.appendingPathComponent("interchange")
            .appendingPathComponent(outputDir.lastPathComponent).appendingPathComponent("audiofiles")
        let copied = Set(try FileManager.default.contentsOfDirectory(atPath: media.path))
        let extracted = try outputFiles().filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(copied, extracted)
        XCTAssertEqual(desgrana_session_ardour_copy_bytes(handle), 0, "a second export copies nothing")
    }

    // Another session's folder in interchange blocks the export until the user replaces it.
    func testArdourConflictsBlockExportUntilRemoved() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        split(handle, prefix: "")
        try FileManager.default.createDirectory(
            at: outputDir.appendingPathComponent("interchange/OldName"), withIntermediateDirectories: true)
        XCTAssertEqual(desgrana_session_ardour_conflicts(handle), 1)

        var err = [CChar](repeating: 0, count: Int(bufLen))
        XCTAssertEqual(desgrana_session_export_daw(handle, dawArdour, nil, 0, &err, bufLen), -1)

        XCTAssertEqual(desgrana_session_remove_ardour_conflicts(handle, &err, bufLen), 0, String(cString: err))
        XCTAssertEqual(desgrana_session_ardour_conflicts(handle), 0)
        XCTAssertEqual(desgrana_session_export_daw(handle, dawArdour, nil, 0, &err, bufLen), 0,
                       String(cString: err))
    }

    func testExportReferencesSplitOutputs() throws {
        let handle = try open("case08_usb_stereo/session")
        defer { desgrana_session_close(handle) }

        split(handle, prefix: "")
        var path = [CChar](repeating: 0, count: Int(bufLen))
        var err = [CChar](repeating: 0, count: Int(bufLen))
        XCTAssertEqual(desgrana_session_export_daw(handle, dawReaper, &path, bufLen, &err, bufLen), 0,
                       String(cString: err))

        let rpp = try String(contentsOfFile: String(cString: path), encoding: .utf8)
        for file in try outputFiles() where file.hasSuffix(".wav") {
            XCTAssertTrue(rpp.contains(file), file)
        }
    }
}
