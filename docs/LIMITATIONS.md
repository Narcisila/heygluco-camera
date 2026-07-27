# Known limitations

Every item here is a deliberate trade or a hardware constraint, not an oversight.
Where there was a choice, the reasoning is included.

---

## Hardware and platform

**No Simulator support.** `AVCaptureMultiCamSession` does not exist in the
Simulator. The app detects this and shows an explanation rather than hanging on a
black preview. UI development is still possible through `MockCaptureEngine`.

**iPhone XS or later.** MultiCam needs an A12 or newer. Nothing to be done.

**4K on both cameras is not guaranteed.** Whether it fits depends on the device's
hardware budget, and on some models it simply will not. The app negotiates down
and tells you what it settled on — visible any time under **Settings › Capture
Status**, along with the actual `hardwareCost`. Asking for 4K and getting 1080p is
expected behaviour, not a bug.

Measured so far:

| Device | Result |
|---|---|
| iPhone 16 Pro Max (A18 Pro), iOS 26.5 | 4K @ 30 fps on **both** cameras, granted outright |

Additions to this table are welcome — the number under Settings › Capture Status
is all that is needed.

**Not every lens can pair with the front camera.** On several iPhones the
ultra-wide cannot run alongside the front camera even though it works fine with
the wide. The lens picker only offers pairs the device actually reports as
supported, so the available lenses may be fewer than the phone physically has.

**iPhone only.** iPad supports MultiCam on some models, but the layout has not
been designed or tested for it.

---

## Capture

**8-bit SDR only.** 10-bit HDR formats (`x420`) are filtered out during format
selection. Composing two independently tone-mapped HDR streams into one frame
needs a colour pipeline this app does not have — and getting it wrong produces a
washed-out recording rather than an error, which is worse than declining.

**Rotation locks at record start.** Turning the phone mid-recording rotates the
preview but not the file, because changing the capture rotation would change the
encoded frame size mid-stream. This matches the system camera.

**No optical zoom within a lens.** You can switch between ultra wide, wide and
telephoto, but there is no pinch-to-zoom. Digital zoom in a MultiCam session adds
hardware cost that is better spent on resolution.

**Focus and exposure apply to the dominant camera.** Tapping the small
picture-in-picture window focuses *that* camera; the exposure slider always
targets whichever camera is currently shown largest.

**No manual white balance, ISO or shutter.** Continuous auto only, apart from
exposure compensation.

---

## Audio

**One shared audio track.** All output files carry the same audio from the same
microphone. Per-camera beamforming is technically possible on this hardware, but
it would give the individual files different audio from the merged one — which
defeats the purpose of the individual files, since they exist to be re-edited
against the merged take.

**Bluetooth microphones are not used.** Routing capture over HFP drops audio to
8 kHz mono. Wired and USB-C microphones work normally.

**Audio starts with the first video frame.** Anything captured in the fraction of
a second before that is discarded, so that video and audio share one anchor. This
is what keeps lip sync exact.

---

## Recording and files

**Individual streams triple the storage.** Three files per take, and roughly three
times the bytes. The storage estimate in the HUD accounts for this.

**Individual streams are unrotated relative to the merged file.** They are written
exactly as the camera delivers them, which is the point — they are originals.

**Recordings are written to the app's Documents folder first**, then handed to
Photos. If the Photos save fails — denied access, or an error — the files stay on
disk and are reachable through the Files app. They are not cleaned up
automatically, apart from zero-length leftovers from a crash.

**No in-app playback or library.** Finished recordings go to Photos; the app has
no browser of its own.

**No editing, filters or effects.**

---

## Performance

**Sustained 4K60 on both cameras will get warm.** The app monitors thermal state,
warns at *serious*, and stops recording at *critical* rather than letting the
system throttle the capture into a stutter. Long takes at high settings are
better at 1080p.

**Dropped frames are surfaced, not hidden.** If the encoder cannot keep up, frames
are skipped and the count appears in the HUD. That is a signal to lower the
resolution or frame rate — a decision only you can make.

---

## Not built

- App Store distribution (personal-use project)
- Live streaming or any network feature
- Video stabilisation configuration
- Grid overlays, levels or framing guides
- Localisation beyond English (strings are extracted, so translations are possible)
- Apple Watch or external remote control
