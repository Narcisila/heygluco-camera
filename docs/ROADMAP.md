# Future improvements

Ordered roughly by value for the effort involved. Nothing here is committed —
this is a list of what would genuinely make the app better, not a plan.

---

## Worth doing next

**In-app library.** A grid of recent takes with playback, share and delete, so a
recording can be reviewed without leaving for Photos. Also gives the files that
failed to save a visible home instead of only existing in the Files app.

**Pinch to zoom.** Digital zoom on the dominant camera, with the lens picker
snapping to the nearest optical lens as you cross it — the way the system camera
behaves. The main work is folding the extra hardware cost into the negotiation
ladder.

**Grid and level overlays.** Rule-of-thirds grid and a horizon level. Cheap to
build, and genuinely useful for the kind of two-camera shot this app is for.

**Countdown timer.** Three or ten seconds before recording starts, for setting the
phone down and getting into frame.

**Audio meters.** A live level indicator, and a warning when the input is clipping.
The data is already flowing through the audio output — it just is not displayed.

---

## Bigger

**10-bit HDR capture.** Currently filtered out at format selection. Doing it
properly means a colour-managed compositing path that tone-maps both streams into
one consistent output — a real piece of work, and the reason it is excluded rather
than half-supported.

**Per-camera audio.** Use the front and back microphone arrays independently so
each individual stream carries audio beamformed toward what it is pointing at,
while the merged file keeps a single mix. Needs multi-route audio and careful
handling so the three files stay in sync.

**Background replacement or blur** on the picture-in-picture window, using
`VNGeneratePersonSegmentationRequest`. Visually striking; costs a per-frame Vision
pass on top of everything else, so it would need its own place in the hardware
budget.

**Custom PiP shapes.** Circle, squircle, or an arbitrary corner radius, with a
border colour. Mostly a question of extending the compositor's mask, which is
already cached.

**Freeform PiP resize.** A drag handle for a continuous size rather than three
fixed steps.

**Apple Watch remote.** Start and stop from the wrist, with the elapsed time
mirrored. Ideal when the phone is on a tripod.

**External display output.** Mirror the composed frame to a connected display for
monitoring.

---

## Engineering

**Golden-frame tests for the compositor.** Render known input buffers through
`FrameCompositor` and compare against reference images. The layout maths is well
covered, but the Core Image pipeline itself is only verified by eye today.

**Performance regression tests.** Measure per-frame composite time with the
existing signposts and fail if it regresses. The signposts are already emitted.

**A device test lane.** Run the unit suite on a real iPhone in CI, and add
integration tests that exercise a real `AVCaptureMultiCamSession` — the one layer
that cannot be tested any other way.

**Localisation.** Strings are already extracted into a catalog; adding languages is
mostly translation work.

**Configurable bit rates.** The current rates are tuned constants. Exposing them,
or offering a quality slider, would suit users who care about file size.
