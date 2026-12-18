# Changelog

## [1.14.1] - 2026-12-18

Privacy:

- Update check is now off by default on all platforms; the Windows
  installer option writes the choice explicitly.
- Update check identifies itself as Desgrana with the OS, its version and
  the system language, instead of a generic curl User-Agent on Windows
  and Linux.

Fixes & internal:

- Windows/Linux: track color dots no longer clipped.
- Release: show notarytool output when notarization fails.

## [1.14.0] - 2026-12-07

Features:

- Color tracks after the Wing snapshot channel colors
  (REAPER and Ardour only).
- Clearer choice of the destination folder;
  an extraction never overwrites its input files.
- Ardour export rewritten (format 7002): WAVs are copied into the session,
  so it survives moving the folder.
- Cancel an extraction (button in the app, Ctrl-C in the CLI exits with
  code 130); a failed or cancelled extraction removes its files.
- Quit the app once the folder is revealed or a DAW opens the session.
- Optional, experimental analysis of the recording (off by default),
  in the app and the CLI; released early for feedback.
- Lighter session and completion screens: duration and files under the
  session name, one or two color dots per track for mono or stereo,
  larger text.


Fixes & internal:

- Sanitize control characters and reserved names in output filenames.
- Suffix duplicate short filenames with their channel numbers.
- Don't write output file for a silent track.
- Reject takes whose sample format differs from the first one.
- Keep the source `bext` Description.
- Name the file and the system reason on write errors.
- `--dry-run` file list follows `--short-names`.
- C bridge: opaque Session handle driving the Qt UI (fixes `_L`/`_R` after
  unlinking, stereo labels, markers, 64-channel limit, hardware pairs of
  hand-loaded snaps).
- CI: pinned actions, Dependabot, job timeouts, concurrency checks;
  DMG built without Finder;
  releases publish only the current version's changelog.


## [1.13.0] — 2026-10-12

Windows:

- Windows build tested on real machines, more feedback welcome
- Preferences dialog, shared with Linux

Features:

- Suggest a console snapshot if found near the session folder
- JSON report includes extraction performance
- Update check is now optional on all platforms

Fixes & internal:

- Move update check policy to the shared core
- Move the update feed & web page
- Run Swift unit tests in Windows CI
- Add a coverage target; test stereo name folding and `--snap` override


## [1.12.0] - 2026-08-21

Wing Live card recorder:

- Fix #18 reported by @xt99: map recorded tracks from the card recorder
  routing, so exports match what the recorder actually captured
- Pair stereo buses routed to the card recorder as stereo tracks
- Label unnamed card sources by group and index instead of leaving them blank
- Collapse doubled stereo names in the displayed track list

Windows (experimental):

- Windows build now works in CI and produces an unsigned installer,
  needs testing

Features:

- Optional JSON extraction report (`--json` on the CLI, opt-in in the GUI)
- Reject WAV files that declare an absurd channel count, with a clear error

Fixes & internal:

- Fix Linux arm64 packages (.deb/.rpm) that targeted the wrong CI runner
- Extract a shared `Session` struct used by the app, bridge and CLI
- Split the app UI into per-view files (`Views/`, `DAW/`)
- Reorganise the test suite; run split tests in CI on macOS, Linux and Windows

## [1.11.1] — 2026-06-24

- Fix release process for macOS app

## [1.11.0] — 2026-06-23

- Replace the WAV read/write internals with one cross-platform implementation
- Read and write RF64 files (>4 GB), for both source takes and large outputs
- Embed metadata in every output WAV, written before the audio data
  so DAWs and broadcast tools pick it up:
  - iXML track names,
  - Broadcast Wave (bext) provenance
    (source timecode / origination / CodingHistory preserved)
  - cue markers
- Stereo pairs whose two channels have different names keep both names
  instead of dropping one
- Build info (version, git commit, date) shown in the About panel
- Avoid a crash when displaying markers from a corrupt SE_LOG that
  reports a zero sample rate
- Reject unsupported bit depths with a clear error instead of failing late
- Fix Reaper `.rpp` export escapes special characters in track names and paths
- Fix silence detection for integer PCM and 64-bit float (no longer
  keeps a silent channel of full-scale-negative or -0.0 samples)
- Fix a progress view that could stay stuck after a split finished
- Fix output channel-count detection for large (RF64) stereo files in
  DAW session export
- Refactoring & Bug fixes

## [1.10.0] — 2026-06-18

- Support plain multichannel WAV files,
  fetch track names from iXML chunks if any
- DAW session export for Linux (Reaper, Ardour, Audacity)
- Warn before extraction when the destination disk is low on space
- Session/file drop zone also opens a folder picker if clicked

## [1.9.0] — 2026-05-28

- (breaking change) removed autoStereo/--auto-stereo flag
- new stereo pairing logic:
  - USB pairs always taken from the snap;
  - LCL channels paired by name (L/R suffixes);
  - unnamed channels kept mono.
  - `clink` is no longer used for pairing decisions.
- manually unlinking a USB stereo pair renames both resulting mono
  tracks with `_L` / `_R` suffixes

## [1.8.1] - 2026-05-26

- fix: properly detect Wing USB stereo source pairs — channels routed from a
  USB stereo source (`io.in.USB.N.mode` "ST" or "M/S") now produce a stereo
  pair; previously only LCL channel-strip links (`clink`) were detected (#2)
- refactor: move DAW session generators (Ardour, Reaper) to Core; AVFoundation
  dependency removed from Core

## [1.8.0] - 2026-05-13

Linux:

- builds and works on Linux arm64 and x86_64 (GUI using Qt), still a bit rough
  compared to macOS version
- Debian & RPM packaging

Global:

- (experimental) add X32 `.scn` support
- update check now pushes desgrana version, operating system, language; see
  `PRIVACY.md`
- now displays a (non blocking) warning if destination folder already exists
- `--auto-stereo`: explicit error if SE_LOG.BIN is absent
- consolidated CLI behaviour
- added tests and refactoring
- added CI

## [1.7.0] — 2026-05-07

GUI:

- simplified interface.
- uses short filenames by default (`KICK.wav` instead of
  `Session_ch01_KICK.wav`).
- auto-stereo detection on by default.
- new references window (⌘,): output folder, short filenames, auto-stereo,
  update check interval.
- update check interval configurable (weekly / monthly / 6 months), default
  monthly.

CLI:

- extracts now all tracks as mono.
- auto-stereo detection can be used with new `--auto-stereo` flag.
- short names also have their `--short-names` flag.

## 1.6 — 2026-04-24

### Features

- Quietly checks for updates (every 2 days at most)
- Open extracted session directly in Logic Pro or Reaper if installed
- DMG installer for macOS
- Move website to romaindalverny.com for now
- Project release on GitHub

### Fixes

- **Byte-exact extraction** — audio data is copied verbatim, no float32
  intermediate buffer, no format conversion or precision loss at any bit depth
  (16/24/32-bit int or float). Output files share the exact format of the
  source.

### Internal

- **Cross-platform architecture** — shared SPM target `DesgranaCore` holds all
  public types and utilities; `DesgranaCoreMac` (AudioToolbox) and
  `DesgranaCoreLinux` (dr_wav) contain only the platform-specific audio I/O
  backend. Zero `#if os()` in business logic.

## 1.5 — 2026-04-21

### Features

- **Desktop output folder** — extraction goes to `~/Desktop/<session-name>/`
  by default, so you can work directly from an SD card without cluttering it.
  A "Choose…" button lets you pick another folder; the choice persists via
  `UserDefaults`.
- **Readable session name** — the name used for the output folder and
  filenames follows this priority: Wing snap `active_scene` → SE_LOG name if
  it is not a raw hex timestamp → folder name. Editable in the header before
  extraction.
- **Short filenames** — a "Short filenames" checkbox produces `KICK.wav`,
  `OH.wav` (channel name only) instead of `Session_ch01_KICK.wav`; falls back
  to `ch01.wav` if the channel has no name. Preference is remembered.
- **Stereo pair editing** — a link button per row in the Output section lets
  you unlink a pair or link two adjacent mono channels; Reset button if the
  configuration was changed manually.

### Fixes

- incorrect stereo pairs detection (`clink=true`)
- out-of-range stereo pairs are ignored when extracting
- channel names were read from `ae_data.ch.N.name` instead of following
  `ae_data.ch.N.in.conn → ae_data.io.in.[board][N].name`; explicit names
  configured on physical inputs are now used
- fix extraction summary track counts

## 1.4 — 2026-04-20

- reworked UI
- split result details
- output section detailed

## 1.3 - 2026-04-19

- **export markers to a MIDI file** (SMF type 0, SMPTE 25fps — imports
  natively in Logic Pro)

## 1.2 — 2026-04-18

- **split whole session takes into separate mono or stereo tracks** with
  embedded markers (cue chunk RIFF)
- export markers into a CSV file (Reaper & WaveLab)
- supports SE_LOG.bin session info
- supports Wing snapshot file:
  - auto-detected in session folder or manually added;
  - **extracts stereo pairs (`clink`) and channel names**
- drop a session folder on the app icon, or app window to pre-load it
- MIT License

---
