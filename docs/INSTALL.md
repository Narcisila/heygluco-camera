# Installing DualCam Studio

## Requirements

| | |
|---|---|
| **Device** | iPhone XS or later — `AVCaptureMultiCamSession` needs an A12 or newer. Will not run in the Simulator. |
| **iOS** | 18.0 or later |
| **Xcode** | 16.0 or later (developed against 26.5) |
| **macOS** | Whatever your Xcode requires |
| **Apple ID** | Any Apple ID works. A paid Developer Program membership is not required. |

---

## The short version

```bash
git clone https://github.com/mrsathyasankar/dualcam-studio.git
cd dualcam-studio
open DualCamStudio.xcodeproj
```

1. Select the **DualCamStudio** target → **Signing & Capabilities**.
2. Set **Team** to your own Apple ID. Xcode manages the profile automatically.
3. Change the **Bundle Identifier** to something unique to you, e.g.
   `com.yourname.DualCamStudio`. (Required — the one in the repo belongs to
   someone else's team.)
4. Plug in your iPhone, select it in the toolbar, press **⌘R**.

The first launch asks for camera and microphone access, then for permission to add
to your photo library the first time you record.

---

## Trusting the build on your iPhone

The first time you install a build signed with your own Apple ID, iOS will refuse
to open it until you trust the certificate:

**Settings → General → VPN & Device Management → Developer App → Trust**

### If you are on a free Apple ID

The provisioning profile expires after **7 days**. When the app stops launching,
rebuild and reinstall — nothing is lost, and your recordings stay in Photos.

A paid Developer Program membership extends this to a year.

### Installing on a second iPhone

Nothing special is required. Connect the other phone, enable Developer Mode on it,
and run the install again — Xcode adds the new device to the same provisioning
profile automatically:

```bash
make install                    # auto-selects the only connected device
scripts/install-device.sh <udid>  # or name one explicitly
```

Each phone needs its own **Trust** step under Settings › General › VPN & Device
Management the first time.

Do not expect identical capture settings on both. Format negotiation is per-device
and per-launch, so an older phone will quietly land on a lower rung — check
**Settings › Capture Status** to see where it ended up.

---

## Command line

Build for a device without signing (useful for CI, or just to check it compiles):

```bash
make build
```

Build and install onto a connected iPhone:

```bash
# Find your device's identifier
xcrun devicectl list devices

# Build a signed app — substitute your own team ID
xcodebuild -project DualCamStudio.xcodeproj \
           -scheme DualCamStudio \
           -destination 'id=YOUR_DEVICE_UDID' \
           -configuration Release \
           -derivedDataPath build \
           DEVELOPMENT_TEAM=YOUR_TEAM_ID \
           PRODUCT_BUNDLE_IDENTIFIER=com.yourname.DualCamStudio \
           build

# Install it
xcrun devicectl device install app \
      --device YOUR_DEVICE_UDID \
      build/Build/Products/Release-iphoneos/DualCamStudio.app

# Launch it
xcrun devicectl device process launch \
      --device YOUR_DEVICE_UDID \
      com.yourname.DualCamStudio
```

Your team ID is on [developer.apple.com/account](https://developer.apple.com/account)
under Membership, or:

```bash
security find-identity -v -p codesigning
```

---

## Watching the logs

Most of what is interesting about a MultiCam session — which formats were
negotiated, what the hardware cost came out at, why a downgrade happened — is
logged. With the phone connected:

```bash
xcrun devicectl device console --device YOUR_DEVICE_UDID \
  | grep DualCamStudio
```

Or in Console.app, filter by subsystem `com.sathyasankar.DualCamStudio`. The
categories are `capture`, `recording`, `services` and `ui`.

A healthy start-up looks roughly like:

```
capture  Negotiated 1080p @30 — front 1920×1080, rear 1920×1080,
         hardwareCost 0.612, pressure 0.284
```

---

## Running the tests

```bash
make test
```

Runs both suites in the Simulator. The UI tests use the mock capture engine, so
they do not need a camera.

Needs an iOS simulator runtime installed. If you have none:

```bash
xcodebuild -downloadPlatform iOS
```

---

## Regenerating the project

The `.xcodeproj` is committed, so cloning and opening just works. If you add or
remove source files, regenerate it:

```bash
brew install xcodegen   # once
make generate
```

---

## Troubleshooting

**"Dual camera not available" on launch**
You are on the Simulator, or on an iPhone older than the XS. There is no
workaround — the hardware cannot run two cameras at once.

**Build fails with a signing error**
The bundle identifier still points at the original team. Change it to your own
(step 3 above).

**The app installs but immediately quits**
The developer certificate has not been trusted yet. See *Trusting the build*.

**Recording stops on its own**
Check the HUD. Either the device hit a critical thermal state, or free space fell
below the safety threshold. Both stop the recording deliberately, and both keep
the footage recorded up to that point.

**"Using 1080p" appears after asking for 4K**
Expected. The device could not fit 4K on both cameras within its hardware budget,
so the app stepped down and told you. See
[ARCHITECTURE.md](ARCHITECTURE.md#4-format-negotiation-is-a-search-not-a-calculation).
