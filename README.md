<div align="center">

<img src="Sources/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="120" alt="DualCam Studio icon">

# DualCam Studio

**Record your iPhone's front and rear cameras at the same time — into one video.**

Native iOS · Swift 6 · SwiftUI · AVFoundation MultiCam

[![iOS 18+](https://img.shields.io/badge/iOS-18%2B-000000?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

</div>

---

## What it does

Two cameras, running at once, composited live into a single recording — plus, if you
want them, each camera's untouched stream saved alongside it.

| Picture in picture | Vertical split | Horizontal split | Recording |
|---|---|---|---|
| <img src="docs/images/01-picture-in-picture.png" width="180"> | <img src="docs/images/02-vertical-split.png" width="180"> | <img src="docs/images/03-horizontal-split.png" width="180"> | <img src="docs/images/04-recording.png" width="180"> |

> Screenshots are from the Simulator, where `AVCaptureMultiCamSession` does not exist —
> the camera feeds are stand-in gradients. Everything else is the real interface.

## Features

**Capture**
- Simultaneous front + rear preview and recording via `AVCaptureMultiCamSession`
- Four layouts, switchable mid-recording: front-fullscreen, rear-fullscreen, vertical split, horizontal split
- Draggable picture-in-picture window — three sizes, rounded corners, shadow, position remembered
- 720p / 1080p / 4K, 24 / 30 / 60 fps, HEVC or H.264
- Automatic capability detection with a graceful downgrade ladder
- Portrait and landscape

**Controls**
- Tap to focus and meter, with an animated reticle
- Exposure compensation
- Torch, front-camera mirroring, camera swap
- Rear lens switching — ultra wide / wide / telephoto, filtered to what the device can actually pair with the front camera

**Output**
- Saves to Photos, with add-only library access
- Optional per-camera original streams (three files per take)
- Recording timer driven by written timestamps, not a wall clock
- Live storage readout with a remaining-time estimate

**Resilience**
- Permission gate that distinguishes "not asked" from "denied"
- Storage pre-flight, plus a watchdog that stops cleanly before the disk fills
- Thermal monitoring with automatic stop at critical
- Phone calls, backgrounding and camera-in-use interruptions finish the take rather than losing it
- Low-battery warning

## Why the recording matches the preview

Most dual-camera apps have two independent ideas of where each camera goes: one for
what you see, another for what gets written. They drift.

Here, [`LayoutSolver`](Sources/Layout/LayoutSolver.swift) is the single source of
truth. It emits normalized rectangles, and *both* the SwiftUI preview and the
offscreen Core Image compositor lay themselves out from the same solution — including
the same aspect-fill crop maths. The preview is letterboxed to the recording's aspect
ratio so the two containers are genuinely identical.

That is also why the geometry is [heavily unit tested](Tests/DualCamStudioTests/LayoutSolverTests.swift):
a mistake there does not crash, it silently records something other than what you framed.

## Architecture

```mermaid
flowchart TD
    V["SwiftUI Views"] --> VM["CameraViewModel<br/>@MainActor @Observable"]
    VM -->|"commands"| E["CaptureEngine<br/>queue-confined"]
    E -->|"Sendable snapshots"| VM

    E --> S["AVCaptureMultiCamSession"]
    S --> P1["AVCaptureVideoPreviewLayer ×2<br/><i>hardware path, ~0 CPU</i>"]
    S --> DO["AVCaptureVideoDataOutput ×2<br/>+ AVCaptureAudioDataOutput"]

    P1 --> V
    DO --> RC["RecordingCoordinator"]
    RC --> FC["FrameCompositor<br/>Core Image / Metal"]
    FC --> W1["AVAssetWriter — merged"]
    RC --> W2["AVAssetWriter — front raw"]
    RC --> W3["AVAssetWriter — rear raw"]

    LS["LayoutSolver"] -.->|"same solution"| V
    LS -.->|"same solution"| FC
```

Full write-up, including the threading contract and the format-negotiation ladder:
**[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**

## Getting started

```bash
git clone https://github.com/mrsathyasankar/dualcam-studio.git
cd dualcam-studio
open DualCamStudio.xcodeproj
```

Set your own team under **Signing & Capabilities**, pick your iPhone, and run.
Full instructions — including the command-line route — are in
**[docs/INSTALL.md](docs/INSTALL.md)**.

> **A real device is required.** `AVCaptureMultiCamSession` does not exist in the
> Simulator; the app detects this and shows an explanation rather than pretending.
> Needs an iPhone XS or later.

**Verified on device:** iPhone 16 Pro Max (A18 Pro, iOS 26.5) records **4K at
30 fps on both cameras simultaneously** — the top rung of the ladder, granted
outright — and saves to Photos. What your own phone negotiates is shown live under
**Settings › Capture Status**, together with the `hardwareCost` the whole
negotiation exists to keep at or below 1.00.

### Commands

| | |
|---|---|
| `make build` | Build for a physical iPhone (no signing needed) |
| `make build-sim` | Build for the Simulator |
| `make test` | Run the unit and UI suites |
| `make typecheck` | Type-check every source file in seconds |
| `make strict` | Release build with warnings promoted to errors |
| `make icon` | Re-render the app icon from source |

The Xcode project is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen)
from [`project.yml`](project.yml), but the `.xcodeproj` is committed — clone and open,
no tooling required. Run `make generate` after adding files.

## Project layout

```
Sources/
├── App/          Entry point, environment, Info.plist
├── Camera/       MultiCam session, device pairing, format negotiation, mock engine
├── Recording/    Compositor, asset writers, recording plan
├── Layout/       Layout solver, aspect-fill maths, PiP placement   ← the geometry core
├── Models/       Settings, status, errors, quality and lens types
├── Services/     Permissions, Photos, storage, audio session, thermal, haptics
├── ViewModels/   CameraViewModel
├── Views/        Camera screen, settings, permission gate, failure screens
├── Components/   Preview host, PiP window, record button, HUD, pickers, toasts
├── Utilities/    Formatting, logging
└── Resources/    Asset catalog

Tests/
├── DualCamStudioTests/     66 unit tests — geometry, format ladder, plans, settings
└── DualCamStudioUITests/   10 UI tests, driven against the mock engine
```

## Testing

```bash
make test
```

66 unit tests and 10 UI tests, all passing. The unit tests cover the parts that
would otherwise only be exercisable by pointing a phone at something: layout
geometry, aspect-fill cropping, the format downgrade ladder, recording plans,
settings migration and formatting.

The UI tests run against [`MockCaptureEngine`](Sources/Camera/MockCaptureEngine.swift),
which is the only reason an interface built on MultiCam can be tested in the
Simulator at all.

## Known limitations

MultiCam is device-only; 4K on both cameras depends on what the hardware grants;
one shared audio track; rotation locks at record start. The full list, with the
reasoning behind each, is in **[docs/LIMITATIONS.md](docs/LIMITATIONS.md)**.

## Roadmap

Ideas worth building next are in **[docs/ROADMAP.md](docs/ROADMAP.md)** — HDR capture,
per-camera audio, background blur, an in-app library, Apple Watch remote.

## License

MIT — see [LICENSE](LICENSE). Built by [Sathya Sankar](https://github.com/mrsathyasankar).
