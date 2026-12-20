# GCamJB

Computational GCam-style pro photo & cinema video camera for older jailbroken iPhones (**iPhone 7 / 8 / X**, **iOS 14–16**).

## Highlights
- **Jailbreak Jetsam Limit Raise** (`Sources/JetsamHelper.c` + `entitlements.plist`): Raises `memorystatus_control` hard task limit & high-water mark on launch so multi-frame bursts don't get killed.
- **Device-Tiered Stacking** (`Sources/DeviceCapabilities.swift`):
  - **iPhone 7 (A10, 2GB):** 3 standard / 6 Night Sight / 12 Astro frames + **HDRNet GPU FP16** (no Neural Engine needed).
  - **iPhone 7 Plus (A10, 3GB):** 4 standard / 8 Night Sight / 16 Astro frames.
  - **iPhone 8 (A11, 2GB):** 4 standard / 8 Night Sight / 16 Astro frames.
  - **iPhone 8+ / X (A11, 3GB):** 6 standard / 12 Night Sight / 24 Astro frames.
- **HDR+ & HDRNet Pipeline** (`Sources/HDRPlusProcessor.swift`, `Sources/HDRNetProcessor.swift`, `Sources/MetalShadersSource.swift`):
  - Runtime-compiled Metal shaders (no macOS `metal` CLI needed to build on Linux!).
  - Motion-robust temporal merge (`hdrPlusRobustMerge`), custom `bilateralSliceApply`, sharpen/denoise pass, dual DNG + JPEG/HEIC saving, optional ZSL ring buffer, Super-Res 2× zoom on Tele.
- **Semi-Auto + Pro Overrides** (`Sources/ControlDialsView.swift`, `Sources/CaptureEngine.swift`):
  - Pinned to physical `builtInWideAngleCamera` / `builtInTelephotoCamera`.
  - Lock/adjust **WB (Kelvin)**, **Shutter Speed**, **ISO**, **Manual Focus**, **EV**, **Shadows**, and **Highlights** individually while other parameters stay Auto, plus a 1-tap `PRO` toggle.
- **Cinema Video** (`Sources/VideoRecorder.swift`, `Sources/AudioMonitor.swift`):
  - `1080p` & `4K` at **24 / 25 / 30 / 60fps** via `AVCaptureVideoDataOutput`.
  - **Shutter-angle lock** (`90° / 180° / 270° / 360°`, e.g. `1/48s` at `24fps`), custom bitrate **H.264 / HEVC**, flat curve / color profiles, live **Audio VU meter**, and manual mic picker.
- **Monitoring Overlays** (`Sources/OverlayViews.swift`, `Sources/MetalPreviewRenderer.swift`):
  - Live 256-bin luminance histogram, zebra overexposure stripes, Sobel focus peaking, CoreMotion horizon level, framing guides (`3×3`, `Golden`, `2.39:1`, `16:9`, `4:3`).

## Building with Theos (Linux)
```bash
cd /home/fatima/GCamJB
THEOS=/home/fatima/theos make package
```
For TrollStore, unzip/zip the built `.app` inside a `Payload/` folder and rename to `GCamJB.ipa`.

> **Note:** On newer Linux distros that ship `libxml2.so.16` instead of `libxml2.so.2`, Theos's prebuilt `swift-build` helper requires `libxml2.so.2` (install the compat package or symlink if appropriate for your environment).

## Plugging in Trained HDRNet Weights
`HDRNetProcessor.swift` currently generates an adaptive bilateral gain/bias grid directly on GPU (FP16) so it runs out-of-the-box on A10/A11. To swap in learned coefficients from `creotiv/hdrnet-pytorch`, export only the low-res grid branch to CoreML and pass its output textures into the existing `bilateralSliceApply` Metal kernel.
