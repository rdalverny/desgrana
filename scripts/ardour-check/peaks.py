"""Prints per-channel peak of a 16-bit PCM WAV: proves a DAW export is not silent."""
import struct
import sys
import wave

with wave.open(sys.argv[1]) as w:
    channels, frames = w.getnchannels(), w.getnframes()
    data = w.readframes(frames)

samples = struct.unpack("<%dh" % (len(data) // 2), data)
for c in range(channels):
    print("channel %d peak %d" % (c, max(abs(s) for s in samples[c::channels])))
