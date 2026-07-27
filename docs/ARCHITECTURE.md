# Architecture

DualCam Studio is MVVM with Swift 6 strict concurrency. The interesting parts are
not the pattern — they are the four or five decisions that make simultaneous
dual-camera capture actually work on a phone without cooking it.

---

## The shape of it

```mermaid
flowchart TD
    subgraph Main["Main actor"]
        V["SwiftUI Views"]
        VM["CameraViewModel"]
        SS["SettingsStore · PermissionService<br/>StorageMonitor · DeviceConditionMonitor"]
    end

    subgraph SQ["sessionQueue — serial"]
        E["CaptureEngine"]
        S["AVCaptureMultiCamSession"]
        MFS["MultiCamFormatSelector<br/>CapturePlanLadder"]
    end

    subgraph DQ["dataQueue — serial"]
        RC["RecordingCoordinator"]
        FC["FrameCompositor"]
        AW["AssetWriterChannel ×1–3"]
    end

    V <--> VM
    VM <--> SS
    VM -->|"fire-and-forget commands"| E
    E -->|"AsyncStream&lt;CaptureStatus&gt;<br/>AsyncStream&lt;CaptureEvent&gt;"| VM

    E --> S
    E --> MFS
    S -->|"CMSampleBuffer"| RC
    S -->|"preview connections"| V
    RC --> FC --> AW
```

---

## 1. `AVCaptureMultiCamSession` has to be wired by hand

A normal capture session connects inputs to outputs for you. A MultiCam session
cannot — with two cameras it has no way to guess which input you meant. So:

- no `sessionPreset`; each device's `activeFormat` is set explicitly
- inputs added with `addInputWithNoConnections`, outputs with `addOutputWithNoConnections`
- every link is an explicit `AVCaptureConnection` built from a specific `AVCaptureInput.Port`
- preview layers are bound with `setSessionWithNoConnection(_:)`, never `.session`

Getting any of this wrong produces a session that starts cleanly and shows the
wrong camera in the wrong place.

## 2. Preview and recording are separate paths — deliberately

Previews go through two `AVCaptureVideoPreviewLayer`s. That path is handled by the
display pipeline and costs essentially no CPU, which is the single biggest reason
both cameras can run at 60 fps without the phone getting hot. Rendering every
frame ourselves would double work that is already being done for the encoder.

The cost of two paths is that they could drift apart geometrically. They do not,
because of the next decision.

## 3. `LayoutSolver` is the single source of truth for geometry

[`LayoutSolver`](../Sources/Layout/LayoutSolver.swift) takes a layout, a
picture-in-picture placement and a container aspect ratio, and returns normalized
rectangles with a top-left origin.

- The SwiftUI preview lays its camera views out from that solution.
- `FrameCompositor` draws the recorded frame from **the same solution**, flipping
  once into Core Image's bottom-left space.
- Both use the same [`AspectFill`](../Sources/Layout/AspectFill.swift) crop maths,
  which reproduces `.resizeAspectFill` exactly.

To make the two containers genuinely identical, the preview is **letterboxed to the
recording's aspect ratio** (16:9 or 9:16) rather than filling the phone's taller
screen. The band that frees up is where the controls live — the same thing the
system camera does in video mode.

One neat consequence: because the picture-in-picture window keeps the container's
aspect ratio, normalizing any container to the unit square makes the window
exactly `f × f`. All the clamping maths falls out of that.

## 4. Format negotiation is a search, not a calculation

`AVCaptureMultiCamSession.hardwareCost` is only knowable *after* formats are
applied inside a configuration block. There is no formula. So the engine walks an
explicit ladder, applying each rung and reading the cost back:

```
for primary in [4K, 1080p, 720p]:
  for fps in [60, 30, 24]:
    for secondary in [primary … 720p]:
      apply; if hardwareCost ≤ 1.0 and systemPressureCost ≤ 1.0 → done
```

The **order of sacrifice** is the policy, and it is deliberate:

1. **The secondary camera's resolution** — it is a small window or half a split, so
   detail there is worth the least.
2. **Frame rate** — noticeable, but a sharp 30 beats a soft 60.
3. **The primary camera's resolution** — last, because it is the image the recording
   is about.

That policy lives in [`CapturePlanLadder`](../Sources/Camera/CapturePlanLadder.swift)
as a pure function, so it is [unit tested](../Tests/DualCamStudioTests/FormatNegotiationTests.swift)
rather than buried in a loop inside session setup.

Which *pairs* of cameras are legal is a separate question, answered by
`supportedMultiCamDeviceSets`. It is genuinely per-model — on several iPhones the
ultra-wide cannot be paired with the front camera even though it works fine
alongside the wide. The lens picker is built from that set, not from "lenses the
phone has".

### Making it testable

`AVCaptureDevice.Format` cannot be constructed, so logic written directly against
it could only ever be exercised on real hardware — precisely the code most likely
to be wrong. [`FormatDescriptor`](../Sources/Camera/FormatDescriptor.swift) extracts
the handful of properties selection cares about into a plain value type, and the
whole selector is written against that.

## 5. Threading: two queues, strict ownership

| Queue | Owns | Why |
|---|---|---|
| `sessionQueue` | session, devices, inputs, outputs, connections | `startRunning()` and format changes block for hundreds of milliseconds |
| `dataQueue` | recording coordinator, compositor, writers | both video outputs and the audio output share it, so frames are serialised against each other with **no lock in the hot path** |

Only two things cross, and both are behind a `Mutex`: the status snapshot, and the
output→camera map the delegate needs. Everything else is private and touched only
from its owning queue. That is what the `@unchecked Sendable` conformances rest on
— an enforced invariant, not an assumption.

`CaptureEngine` is a class, not an actor, on purpose: a per-frame actor hop at
60 fps × 2 cameras would be ruinous.

State reaches the main actor as immutable `Sendable` snapshots through an
`AsyncStream`. The view model never holds an AVFoundation object.

## 6. Recording

No `AVCaptureMovieFileOutput` — it is not usable under a MultiCam session, and
frame-level compositing is needed anyway. Everything goes through `AVAssetWriter`.

**Frame pacing.** The two cameras deliver independently. Rather than pairing frames
by timestamp — which stalls whenever one camera hiccups — the *dominant* camera
drives composition and the other camera's most recent frame is reused. The output
has a steady cadence tied to one clock, so a stutter on the small window never
becomes a stutter in the file.

**A/V sync.** Each writer anchors its session at its own first *video* sample.
Audio arriving before that is discarded. Anchoring on audio instead would offset
every video frame by however long the first camera frame took to arrive — which is
exactly the lip-sync error this design exists to avoid.

**Individual streams are nearly free.** Their writers receive the raw
`CMSampleBuffer` directly, skipping Core Image entirely. Only the merged output is
composited. Their encoded size is read off the first sample rather than derived,
because deriving it would be a second implementation of AVFoundation's rotation
rules waiting to disagree with the first.

**Compositing** uses a Metal-backed `CIContext` created once, with colour
management disabled — both inputs and the output are the same 8-bit bi-planar
YCbCr flavour, so there is nothing to convert. The rounded-corner mask is cached
between frames.

**Back pressure.** When the encoder falls behind, frames are dropped rather than
queued: queueing would grow memory without bound and the frame would be stale by
the time it was written. Dropped frames are counted and surfaced in the HUD,
because the fix — a lower resolution or frame rate — is a decision only the user
can make.

## 7. Orientation

Rotation comes from the *interface* orientation, mapped to
`AVCaptureConnection.videoRotationAngle`. The interface rotates with the phone, so
what is on screen is the interface orientation, and driving both preview and
capture from it keeps the file matching the preview.

Rotation **locks at record start**, matching the system camera: changing it
mid-recording would change the encoded frame size. Layout changes are *not* locked
— switching layout mid-take is a feature, and it is safe precisely because the
output size never changes.

## 8. Audio

The app owns the `AVAudioSession` outright
(`automaticallyConfiguresApplicationAudioSession = false`). AVFoundation's automatic
configuration is tuned for single-camera capture and will reconfigure mid-recording,
which is audible as a click.

`.playAndRecord` / `.videoRecording`, 48 kHz, 5 ms buffer. Writer settings come from
`recommendedAudioSettingsForAssetWriter`, derived from the actually-negotiated
route, so nothing ever resamples. Bluetooth HFP is deliberately **not** enabled — it
would drop the capture to 8 kHz mono.

One microphone feeds every file. Per-camera beamforming is possible on this
hardware but would give the individual files different audio from the merged one,
which is worse than useless when the point of the individual files is to re-edit
against the merged take.

## 9. Testing a camera app

`AVCaptureMultiCamSession` does not exist in the Simulator, so
[`MockCaptureEngine`](../Sources/Camera/MockCaptureEngine.swift) implements the same
protocol and moves through the same state machine. It records nothing, but it is
what makes the entire interface layer testable and previewable.

UI tests select it with `-DCSUseMockCamera`, and use `-DCSGrantPermissions` to skip
the permission gate — driving real system alerts is the flakiest thing in iOS UI
testing. The gate itself is covered by a test that simply omits that flag.
