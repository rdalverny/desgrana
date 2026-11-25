// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - Splitter
//
// Single cross-platform implementation built on WAVReader (input) and WAVWriter (output).
// Audio bytes are copied verbatim, no format conversion.

private struct Track {
    let spec: OutputSpec
    let format: WAVFormat
    let metadata: [(id: String, payload: Data)]
    /// Opened at the first block holding a non-zero byte: a silent track writes nothing.
    var writer: WAVWriter?
    /// All-zero frames seen before the writer opened, written as zeros when it does.
    var leadingFrames: UInt64 = 0
    var hasSignal: Bool = false
}

/// Opens the track's file and writes the zero frames it skipped. Zeros stand for them
/// exactly: a block with any non-zero byte (-0.0 included) opens the file.
private func openTrack(_ track: Track, zeros: UnsafePointer<UInt8>, zerosCount: Int) throws -> WAVWriter {
    let writer: WAVWriter
    do {
        writer = try WAVWriter(url: track.spec.url, format: track.format, metadata: track.metadata)
    } catch {
        throw SplitError.cannotCreateOutput(file: track.spec.url.lastPathComponent, reason: systemReason(error))
    }

    var remaining = track.leadingFrames * UInt64(track.format.blockAlign)
    while remaining > 0 {
        let count = Int(min(remaining, UInt64(zerosCount)))
        do {
            try writer.append(UnsafeRawBufferPointer(start: zeros, count: count))
        } catch {
            throw SplitError.writeError(file: track.spec.url.lastPathComponent, reason: systemReason(error))
        }
        remaining -= UInt64(count)
    }

    return writer
}

private func openReader(_ url: URL) throws -> WAVReader {
    do {
        return try WAVReader(url: url)
    } catch let error as WAVReaderError {
        throw SplitError.cannotOpenInput("\(url.lastPathComponent): \(error)")
    }
}

/// First output whose path names an input. Case-insensitive: macOS and Windows
/// volumes default to it, so "live.wav" would overwrite "Live.wav".
private func firstClash(_ specs: [OutputSpec], _ inputs: [URL]) -> URL? {
    func key(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    let inputKeys = Set(inputs.map(key))
    return specs.first { inputKeys.contains(key($0.url)) }?.url
}

/// The POSIX reason behind a file error ("No space left on device"), else its description.
/// Foundation wraps write failures in a generic "The file couldn't be saved."
private func systemReason(_ error: Error) -> String {
    let nsError = error as NSError
    let posix = nsError.domain == NSPOSIXErrorDomain
        ? nsError
        : nsError.userInfo[NSUnderlyingErrorKey] as? NSError
    guard let posix, posix.domain == NSPOSIXErrorDomain else {
        return nsError.localizedDescription
    }

    return String(cString: strerror(Int32(posix.code)))
}

// swiftlint:disable function_body_length cyclomatic_complexity
/// Splits a multichannel WAV session into mono (and optionally stereo) WAV files.
/// `isCancelled` is asked before each block: true stops the split with
/// `CancellationError`. A failed or cancelled split removes the files it wrote.
@discardableResult
public func splitSession(
    sessionDir: URL,
    outputDir: URL,
    prefix: String? = nil,
    stereoPairs: [StereoPair] = [],
    channelNames: [Int: String] = [:],
    useShortFilenames: Bool = false,
    takes: [URL]? = nil,
    markers: [UInt32] = [],
    isCancelled: (() -> Bool)? = nil,
    progress: ProgressCallback? = nil
) throws -> SplitResult {
    let clock = ContinuousClock()
    let start = clock.now

    let wavFiles = takes ?? findWavTakes(in: sessionDir)
    guard !wavFiles.isEmpty else { throw SplitError.noWavFiles }

    // Source format and provenance bext from the first take, in one open.
    let firstReader = try openReader(wavFiles[0])
    let firstFormat  = firstReader.format
    let numChannels  = firstReader.format.channels
    let sampleRate   = Double(firstReader.format.sampleRate)
    let sourceBits   = firstReader.format.bitsPerSample
    let isFloat      = firstReader.format.isFloat
    let sourceBext   = parseSourceBext(firstReader.metadataChunk("bext"))
    firstReader.close()

    let bytesPerSample = sourceBits / 8
    let frameStride    = numChannels * bytesPerSample

    let (activePairs, pairedChannels) = validateStereoPairs(stereoPairs, channelCount: numChannels)
    let stereoCount = activePairs.count
    let monoCount   = numChannels - pairedChannels.count

    print("Source: \(numChannels) ch, \(Int(sampleRate)) Hz, \(sourceBits)-bit \(isFloat ? "float" : "int")")
    if stereoCount > 0 {
        print("Output: \(monoCount) mono + \(stereoCount) stereo (same format, byte-exact copy)")
    } else {
        print("Output: \(monoCount) mono (same format, byte-exact copy)")
    }
    print()

    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    let pfx = prefix ?? sessionDir.lastPathComponent + "_"

    let specs = buildOutputSpecs(
        activePairs: activePairs, pairedChannels: pairedChannels, numChannels: numChannels,
        channelNames: channelNames, outputDir: outputDir, prefix: pfx, useShortFilenames: useShortFilenames
    )

    if let clash = firstClash(specs, wavFiles) {
        throw SplitError.outputOverwritesInput(clash.path)
    }

    // Metadata (bext/iXML/cue) embedded before `data` at file creation.
    let meta = outputMetadata(for: specs, sourceBext: sourceBext,
                              sampleRate: Int(sampleRate), markers: markers)

    // Files are opened lazily, see Track.writer.
    var tracks = zip(specs, meta).map { spec, chunks in
        Track(spec: spec,
              format: WAVFormat(channels: spec.kind.channelCount, sampleRate: Int(sampleRate),
                                bitsPerSample: sourceBits, isFloat: isFloat),
              metadata: chunks)
    }

    // On failure, remove the files this split opened: closed first, Windows cannot
    // delete an open file.
    var finished = false
    defer {
        if !finished {
            for i in tracks.indices where tracks[i].writer != nil {
                tracks[i].writer = nil
                try? FileManager.default.removeItem(at: tracks[i].spec.url)
            }
        }
    }

    // Block sized by byte budget, not by a fixed frame count: see Constants.Block.
    let blockFrames = max(Constants.Block.minFrames, Constants.Block.targetBytes / frameStride)
    let readBytes   = blockFrames * frameStride
    let rawIn       = UnsafeMutablePointer<UInt8>.allocate(capacity: readBytes)
    let monoOut     = UnsafeMutablePointer<UInt8>.allocate(capacity: blockFrames * bytesPerSample)
    let stereoOut   = UnsafeMutablePointer<UInt8>.allocate(capacity: blockFrames * bytesPerSample * 2)
    let zerosCount  = blockFrames * bytesPerSample * 2
    let zeros       = UnsafeMutablePointer<UInt8>.allocate(capacity: zerosCount)
    zeros.initialize(repeating: 0, count: zerosCount)
    defer {
        rawIn.deallocate(); monoOut.deallocate(); stereoOut.deallocate(); zeros.deallocate()
    }

    var totalFramesWritten: UInt64 = 0
    var totalBytesRead: UInt64 = 0

    for (takeIdx, wavURL) in wavFiles.enumerated() {
        let reader = try openReader(wavURL)
        defer { reader.close() }
        try checkTakeFormat(reader.format, first: firstFormat, file: wavURL.lastPathComponent)

        print("  Take \(takeIdx + 1)/\(wavFiles.count): \(wavURL.lastPathComponent) ...", terminator: "")
        fflush(stdout)

        var framesInTake: UInt64 = 0
        while true {
            if isCancelled?() == true {
                throw CancellationError()
            }

            let bytesRead = try reader.read(into: UnsafeMutableRawBufferPointer(start: rawIn, count: readBytes))
            if bytesRead == 0 { break }
            totalBytesRead += UInt64(bytesRead)
            let frames = bytesRead / frameStride

            for ti in 0 ..< tracks.count {
                let byteCount: Int
                let out: UnsafeMutablePointer<UInt8>
                switch tracks[ti].spec.kind {
                case .mono(let ch):
                    demuxMono(from: rawIn, to: monoOut, frames: frames, numChannels: numChannels,
                              ch: ch, bytesPerSample: bytesPerSample, isFloat: isFloat,
                              hasSignal: &tracks[ti].hasSignal)
                    out = monoOut; byteCount = frames * bytesPerSample
                case .stereo(let left, let right):
                    demuxStereo(from: rawIn, to: stereoOut, frames: frames, numChannels: numChannels,
                                left: left, right: right, bytesPerSample: bytesPerSample, isFloat: isFloat,
                                hasSignal: &tracks[ti].hasSignal)
                    out = stereoOut; byteCount = frames * bytesPerSample * 2
                }
                if tracks[ti].writer == nil {
                    guard memcmp(out, zeros, byteCount) != 0 else {
                        tracks[ti].leadingFrames += UInt64(frames)
                        continue
                    }

                    tracks[ti].writer = try openTrack(tracks[ti], zeros: zeros, zerosCount: zerosCount)
                }

                do {
                    try tracks[ti].writer?.append(UnsafeRawBufferPointer(start: out, count: byteCount))
                } catch {
                    throw SplitError.writeError(file: tracks[ti].spec.url.lastPathComponent,
                                                reason: systemReason(error))
                }
            }

            framesInTake += UInt64(frames)
            progress?(takeIdx + 1, wavFiles.count, framesInTake)
        }

        totalFramesWritten += framesInTake
        print(" \(framesInTake) frames (\(formatTime(Double(framesInTake) / sampleRate)))")
    }

    for track in tracks {
        do {
            try track.writer?.finalize()
        } catch {
            throw SplitError.writeError(file: track.spec.url.lastPathComponent,
                                        reason: systemReason(error))
        }
    }

    finished = true

    let elapsed = (clock.now - start).components
    let elapsedSec = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18

    return collectSplitResult(
        specs: tracks.map(\.spec), hasSignal: tracks.map(\.hasSignal),
        totalFramesWritten: totalFramesWritten, sampleRate: sampleRate,
        sourceFormat: SourceFormat(channels: numChannels, sampleRate: Int(sampleRate),
                                   bitsPerSample: sourceBits, isFloat: isFloat),
        elapsedSec: elapsedSec, bytesRead: totalBytesRead
    )
}
// swiftlint:enable function_body_length cyclomatic_complexity
