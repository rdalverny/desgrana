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

    /// 2-channel float32 WAV, one sample array per channel (same length).
    private func writeFloatWAV(to url: URL, left: [Float], right: [Float]) throws {
        let format = WAVFormat(channels: 2, sampleRate: 48_000, bitsPerSample: 32, isFloat: true)
        let writer = try WAVWriter(url: url, format: format)
        let interleaved = zip(left, right).flatMap { [$0, $1] }
        try writer.append(interleaved.withUnsafeBytes { Data($0) })
        try writer.finalize()
    }

    private func samples(_ url: URL) throws -> Data {
        let reader = try WAVReader(url: url)
        defer { reader.close() }
        return try reader.read(maxFrames: Int(reader.frameCount))
    }

    /// More than three read blocks of float32 stereo (see Constants.Block).
    private let longFrames = 3 * Constants.Block.targetBytes / 8 + 100

    // A track only created once it has data leaves no file behind while silent.
    func testSilentTrackIsNeverCreated() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("00000001.wav")
        try writeFloatWAV(to: input, left: Array(repeating: 0.5, count: longFrames),
                          right: Array(repeating: 0, count: longFrames))
        let outputDir = dir.appendingPathComponent("out")
        let silent = outputDir.appendingPathComponent("ch02.wav")

        var silentFileSeen = false
        try splitSession(sessionDir: dir, outputDir: outputDir, useShortFilenames: true,
                         takes: [input]) { _, _, _ in
            silentFileSeen = silentFileSeen || FileManager.default.fileExists(atPath: silent.path)
        }

        XCTAssertFalse(silentFileSeen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: silent.path))
    }

    // Leading silence written as zeros must still give the source bytes, -0.0 included.
    func testLateSignalKeepsSourceBytes() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let start = 2 * Constants.Block.targetBytes / 8 + 10
        var late = [Float](repeating: 0, count: longFrames)
        late[start / 2] = -0.0
        for i in start ..< longFrames { late[i] = 0.25 }
        let input = dir.appendingPathComponent("00000001.wav")
        try writeFloatWAV(to: input, left: Array(repeating: 0.5, count: longFrames), right: late)
        let outputDir = dir.appendingPathComponent("out")

        try splitSession(sessionDir: dir, outputDir: outputDir, useShortFilenames: true, takes: [input])

        let expected = late.withUnsafeBytes { Data($0) }
        XCTAssertEqual(try samples(outputDir.appendingPathComponent("ch02.wav")), expected)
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

    // A split that fails after take 1 leaves no half-written WAV behind.
    func testFailedSplitRemovesItsFiles() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("00000001.wav")
        let second = dir.appendingPathComponent("00000002.wav")
        try writeStereoWAV(to: first)
        try writeStereoWAV(to: second, sampleRate: 44_100)
        let outputDir = dir.appendingPathComponent("out")

        XCTAssertThrowsError(try splitSession(sessionDir: dir, outputDir: outputDir, takes: [first, second]))

        let left = try FileManager.default.contentsOfDirectory(atPath: outputDir.path)
        XCTAssertEqual(left.filter { $0.hasSuffix(".wav") }, [])
    }

    // Cancelling between blocks stops the split and leaves no file behind.
    func testCancelledSplitRemovesItsFiles() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("00000001.wav")
        let signal = [Float](repeating: 0.5, count: longFrames)
        try writeFloatWAV(to: input, left: signal, right: signal)
        let outputDir = dir.appendingPathComponent("out")

        var blocks = 0
        XCTAssertThrowsError(try splitSession(
            sessionDir: dir, outputDir: outputDir, takes: [input],
            isCancelled: {
                blocks += 1
                return blocks > 1
            }
        )) { error in
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        let left = try FileManager.default.contentsOfDirectory(atPath: outputDir.path)
        XCTAssertEqual(left.filter { $0.hasSuffix(".wav") }, [])
    }

    // POSIX permissions and rlimit have no Windows equivalent.
    #if !os(Windows)
    // An output that cannot be created names the file and keeps the system's reason.
    func testUncreatableOutputKeepsSystemReason() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("00000001.wav")
        try writeStereoWAV(to: input)
        let outputDir = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outputDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outputDir.path) }

        XCTAssertThrowsError(try splitSession(
            sessionDir: dir, outputDir: outputDir, channelNames: [1: "Kick"],
            useShortFilenames: true, takes: [input]
        )) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("Kick.wav"), message)
            XCTAssertTrue(message.contains(String(cString: strerror(EACCES))), message)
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
    #endif
}
