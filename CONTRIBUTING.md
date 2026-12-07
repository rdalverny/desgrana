# Contributing

First off, thank you for considering contributing to Desgrana!

All types of contributions are welcome: bug reports, documentation improvements,
feature requests, and code contributions.


## License

By contributing, you agree your changes are released under the project's
[MIT license](LICENSE).


## Before you start

Open an issue first to discuss the change. This avoids wasted effort if the
direction doesn't fit the project.


## Workflow

1. Open an issue, discuss the change.
1. Fork, branch from `main`, implement.
1. `make test` — must pass.
1. `make lint` — must pass.
1. Open a pull request referencing the issue.
1. Make CI jobs pass.
1. After a positive review, the PR gets merged.


### AI disclosure and contributions

This project is built with AI assistance.

As a author/initiator/maintainer/user here, I... am not so convinced about
whether it is a good or a bad thing. This started to both answers a need,
and also check how to use a generative AI to do so, and what limits,
shortcomings, consequences there are (and oh boy...).

It is still a learning experiment, on several fronts.

So, your contributions are welcome here, whether you write every line by hand,
or use coding assistants. That's part of the experiment.

We ask is that you review, test, and understand any code or issue reports
before submitting them, ensuring they respect the project's license and
keep reviewer effort manageable.

If you are planning a large-scale refactor or automated cleanup,
please open an issue first so we can align on the approach together.

If you use AI, please mention it in the PR description, the cover letter,
or below the `---` tear-off line in emailed patches, rather than
in the commit message
(previously, this contribution policy requested `Co-Authored-By` and
`AI-Assisted` trailers in commit messages; those are no longer required).

Automated bug reports without a verified reproducer or enough relevant
actionable information may be closed without review.


## Roadmap

The roadmap is indicative, not a commitment. Priorities may shift.

Contributions welcome:

- Windows: more testing, installer signing; I don't run Windows regularly,
  I'm not in a position to test it further here.
- Linux: more testing
- Graceful handling of truncated takes, with a readable extraction report
- X-Live / W-Live validation with real session samples
- X32/M32 support testing (parser implemented, needs real-world `.scn` files)

Under consideration (no timeline, contributions welcome):

- Localization
- AAF export for Pro Tools, Nuendo, Cubase (requires libaaf integration)

Full backlog: [docs/TODO.md](docs/TODO.md).



## Build prerequisites

CI (`.github/workflows/build.yml`) produces the release artifacts for all three
platforms; the per-OS steps below are for local development.

### macOS

- Xcode 15 or later (Swift 5.9+)
- SwiftLint: `brew install swiftlint`
- swift-format: `brew install swift-format`

```bash
make cli     # CLI binary
make bundle  # Desgrana.app
make test    # build + integration tests
```


### Linux

```bash
# 1. System dependencies
# Debian/Ubuntu:
sudo apt install binutils libcurl4 libxml2 libz3-dev
# Fedora:
sudo dnf install binutils libcurl libxml2 z3-devel

# 2. Install Swift for your distro: https://www.swift.org/install/linux/

# 3. Build dependencies (Qt + tools)
# Debian/Ubuntu:
sudo apt install cmake ninja-build qt6-base-dev libgl1-mesa-dev libxkbcommon-dev git
# Fedora:
sudo dnf install cmake ninja-build qt6-qtbase-devel mesa-libGL-devel libxkbcommon-devel git

make build-linux          # CLI + Qt GUI binary
make package-debian-all   # .deb amd64 + arm64 → dist/
make test-image           # build the Docker tester image (once)
make test-debian          # install the .deb and run the CLI test suite
```

You may need to adjust `SWIFT_*` variables in the Makefile to match your Swift
installation path.


### Windows

Windows builds are produced in CI (`.github/workflows/build.yml`, job
`windows-gui`): a portable zip plus an Inno Setup installer. The GUI is Qt (same
as Linux); the Swift core is consumed as a DLL (`DesgranaBridge`).

Building locally needs the Swift toolchain for Windows (via
[compnerd/gha-setup-swift](https://github.com/compnerd/gha-setup-swift) or a
manual install) and Qt 6 for MSVC — the `windows-gui` job is the canonical
recipe. Only tested a few times; more feedback welcome.

The installer and binary is not signed yet.


## Session format

Each recording session is a folder (hex timestamp) containing:

- `SE_LOG.BIN` — 2048-byte binary metadata (little-endian); optional, but
  required for marker export
- `<SceneName>.snap` — Wing snapshot (optional, JSON)
- `00000001.WAV`, `00000002.WAV`, … — interleaved multichannel WAV files

The Wing creates a new WAV file each time the previous one hits 4 GB (FAT32
limit). Desgrana processes all take files in order and writes them as a single
continuous output per channel.


### SE_LOG.BIN

Code based on the data structure reverse engineered by Patrick-Gilles Maillot
in [X32-Behringer project](https://github.com/pmaillot/X32-Behringer), GPL.

Key offsets (little-endian):

| Offset | Size     | Description                           |
| ------ | -------- | ------------------------------------- |
| 0      | uint32   | Session timestamp (hex yymmhhmm)      |
| 4      | uint32   | Number of channels                    |
| 8      | uint32   | Sample rate                           |
| 16     | uint32   | Number of takes                       |
| 20     | uint32   | Number of markers                     |
| 24     | uint32   | Total length in samples               |
| 28     | 256×u32  | Take sizes                            |
| 1052   | 100×u32  | Marker positions (in samples)         |
| 1553   | 16 bytes | Session name (ASCII, null-terminated) |


### Wing snapshot (`.snap`)

Wing snapshots are JSON files exported from the console.

Channel names are stored in the physical input entries, not in the channel
strip:

| Path                              | Type   | Description                                      |
| --------------------------------- | ------ | ------------------------------------------------ |
| `ae_data.io.in.<card><N>.name`    | string | Physical input name (KICK, VOX, …)               |
| `ae_data.ch.<N>.in.conn.{grp,in}` | —      | Routing: which physical input feeds this channel |
| `ae_data.io.in.USB.<N>.mode`      | string | USB input mode: `M` (mono), `ST` (stereo), `M/S` |

Stereo pairing uses two signals:

- **USB stereo source**: one Wing channel occupies two consecutive USB inputs.
  The WAV pair is `(USB-in, USB-in+1)`, not `(channel, channel+1)`.
  The right-side USB track has no corresponding Wing channel strip.
  These pairs are taken directly from the snap.
- **LCL channels**: paired by channel name — adjacent channels sharing a base
  name with L/R suffix (e.g. `OH L` + `OH R`) are paired.
  Channels without an L/R name are kept mono.

Note: `ae_data.ch.<N>.name` exists in the JSON but is empty by default on the
Wing. Channel names must be retrieved via the physical input routing path
above.


### X32/M32 snapshot (`.scn`)

X32 and M32 scene files are plain-text OSC key/value, one parameter per line.
Parsed by `Sources/Core/X32Scene.swift`. Full format spec and implementation
notes are in [`X32.md`](X32.md).

Key fields extracted:

| Path                        | Description                                   |
| --------------------------- | --------------------------------------------- |
| `/ch/XX/config/name "Name"` | Channel name (XX = 01–32, zero-padded)        |
| `/show/name "Scene"`        | Scene name (optional; falls back to filename) |

Booleans are `ON`/`OFF` or `1`/`0`. The parser returns a `SnapInfo`, the same
type as the Wing snap parser — no special handling needed downstream. X32 has
no USB stereo mechanism; stereo pairs are detected from channel names (L/R
suffixes) the same way as Wing LCL channels.


## Adding a DAW (macOS)

Support for a DAW is a single file under `Sources/App/`.

Each file exposes one function that checks whether the application is
installed and returns a `DAWInfo` if so.

**Choose an `OpenMode`:**

| Mode        | When to use                                              | What happens                                                         |
| ----------- | -------------------------------------------------------- | -------------------------------------------------------------------- |
| `.openURLs` | DAW accepts files opened directly (Logic Pro, most DAWs) | `NSWorkspace` opens the WAV+MIDI files in the app                    |
| `.reaper`   | Reaper                                                   | Generates a `.rpp` session via `generateRPP` and opens it            |
| `.ardour`   | Ardour                                                   | Generates an Ardour session via `generateArdourSession` and opens it |
| `.audacity` | Audacity                                                 | Generates a `.lof` (+ labels file for markers) via `generateAudacityLOF` and opens it |

If the DAW can import WAVs via a simple file-open, `.openURLs` is almost
always the right choice.

Reaper and Ardour need a session (markers, track names, routing)
generated by helpers in `DesgranaCore`.

**Register in `installedDAWs()` in `DAW.swift`:**

```swift
func installedDAWs() -> [DAWInfo] {
    [installedLogicPro(), installedReaper(), installedArdour(), installedName()]
        .compactMap { $0 }
}
```

**Linux / Qt:** Implemented. The Core session generators (`generateRPP`,
`generateArdour`) are platform-independent; the Qt side detects DAWs
installed on `PATH` and launches them via `desgrana_export_daw_session`.
See `detectDaws` / `launchDaw` in `qt/DesgranaWindow.cpp`.

---