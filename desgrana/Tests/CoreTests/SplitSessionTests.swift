// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
@testable import DesgranaCore

final class SplitSessionTests: XCTestCase {

    private func tmpDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 2-channel 16-bit PCM WAV with non-silent samples.
    private func writeStereoWAV(to url: URL, frames: Int = 64, sampleRate: Int = 48_000) throws {
        let format = WAVFormat(channels: 2, sampleRate: sampleRate, bitsPerSample: 16, isFloat: false)
        let writer = try WAVWriter(url: url, format: format)
        let samples: [Int16] = Array(repeating: [1000, -1000], count: frames).flatMap { $0 }
        try writer.append(samples.withUnsafeBytes { Data($0) })
        try writer.finalize()
    }

    // Output dir == input dir, short names, channel 1 named like the input:
    // the output "Live.wav" would truncate the input "Live.wav".
    func testOutputCollidingWithInputLeavesInputIntact() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("Live.wav")
        try writeStereoWAV(to: input)
        let original = try Data(contentsOf: input)

        XCTAssertThrowsError(try splitSession(
            sessionDir: dir, outputDir: dir,
            channelNames: [1: "Live"], useShortFilenames: true, takes: [input]
        ))

        XCTAssertEqual(try Data(contentsOf: input), original)
    }

    // Take 2 is demuxed with take 1's layout: a different sample format must stop the split.
    func testTakeWithOtherSampleRateIsRejected() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("00000001.wav")
        let second = dir.appendingPathComponent("00000002.wav")
        try writeStereoWAV(to: first)
        try writeStereoWAV(to: second, sampleRate: 44_100)

        XCTAssertThrowsError(try splitSession(
            sessionDir: dir, outputDir: dir.appendingPathComponent("out"), takes: [first, second]
        )) { error in
            guard case SplitError.formatMismatch(let file) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(file, "00000002.wav")
        }
    }

    // A file size limit makes writes fail with EFBIG, as a full disk fails with ENOSPC:
    // the error must name the file and keep the system's reason.
    func testWriteFailureKeepsSystemReason() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("00000001.wav")
        try writeStereoWAV(to: input, frames: 48_000)
        let outputDir = dir.appendingPathComponent("out")

        let sizeLimit: rlim_t = 32 << 10
        var saved = rlimit()
        getrlimit(RLIMIT_FSIZE, &saved)
        let savedSignal = signal(SIGXFSZ, SIG_IGN)
        var limited = saved
        limited.rlim_cur = sizeLimit
        setrlimit(RLIMIT_FSIZE, &limited)
        defer {
            setrlimit(RLIMIT_FSIZE, &saved)
            signal(SIGXFSZ, savedSignal)
        }

        XCTAssertThrowsError(try splitSession(
            sessionDir: dir, outputDir: outputDir, channelNames: [1: "Kick"],
            useShortFilenames: true, takes: [input]
        )) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("Kick.wav"), message)
            XCTAssertTrue(message.contains(String(cString: strerror(EFBIG))), message)
        }
    }
}
