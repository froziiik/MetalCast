<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="MetalCast App Icon" />

# MetalCast

**Zero-latency native macOS HDMI / UVC capture card monitor with MetalFX upscaling, adaptive motion-compensated frame generation, and XDR highlight boost.**

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/froziiik/MetalCast/releases/latest)
[![Universal](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-111111?style=flat-square)](https://github.com/froziiik/MetalCast/releases/latest)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Metal](https://img.shields.io/badge/GPU-Metal%20%26%20MetalFX-5E5CE6?style=flat-square)](https://developer.apple.com/metal/)
[![Release](https://img.shields.io/github/v/release/froziiik/MetalCast?style=flat-square&color=30D158)](https://github.com/froziiik/MetalCast/releases/latest)
[![License](https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0-orange?style=flat-square)](LICENSE)

[Download Latest](https://github.com/froziiik/MetalCast/releases/latest) · [Features](#features) · [Architecture](#pipeline) · [Shortcuts](#keyboard-shortcuts) · [Build from Source](#building-from-source)

</div>

---

MetalCast turns your MacBook or Apple Silicon Mac into a dedicated, distraction-free external monitor for game consoles (Xbox, PlayStation, Switch) and HDMI sources. It bypasses bloated capture software and video encoding queues, mapping raw UVC frames straight into unified GPU memory for near-monitor latency.

## Features

### Capture & Sources
- **Zero-Buffer UVC Capture:** Detects external USB/HDMI capture cards with hot-plug support and locks the highest supported resolution and frame-rate tier (e.g., `1080p60` / `4K60`) with `alwaysDiscardsLateVideoFrames = true`.
- **Restart Capture Card (`⌥⌘R`):** Rebuilds the capture session without relaunching MetalCast — also available from the Capture menu, the top-bar menu, Settings ▸ Sources, and the capture-error screen.
- **Automatic Recovery:** If a card stops sending video, MetalCast restarts it up to three times, then waits for the signal to return. Capture is also rebuilt after sleep and when a card is plugged back in.
- **Capture Modes:** Pick any resolution, frame rate, and pixel format your card offers in **Settings ▸ Sources**, remembered per card. A mode that shows no video switches back to Automatic.
- **Multiple Cards (`⌥⌘S`):** Switch sources from the menus or with a shortcut. Audio follows the picture, and MetalCast can switch to newly connected cards.
- **Test Patterns:** Check your display, frame generation, and HDR settings without a capture card.
- **Source Blacklisting:** Permanently hide unwanted cameras or mics (FaceTime HD, Continuity Camera, virtual cams) and restore them anytime in **Settings ▸ Sources**.

### Metal, MetalFX & XDR Image Pipeline
- **Zero-Copy GPU Rendering:** Wraps `CVPixelBuffer`s directly into Metal textures via `CVMetalTextureCache` (`BGRA` & bi-planar `YCbCr` BT.709/BT.601) onto a `CAMetalLayer`.
- **MetalFX Spatial Upscaling:** Edge-aware `MTLFXSpatialScaler` upscaling for razor-sharp console feeds on Retina displays.
- **Perceptual SDR → XDR Highlight Boost:** Uses `rgba16Float` / `extendedSRGB` EDR headroom to push neon signs, headlights, sunsets, and explosions into XDR brightness without washing out shadows.
- **CAS Sharpening, 8-Bit De-Banding & 3D LUTs (`.cube`):** Zero-ringing Contrast-Adaptive Sharpening for soft TAA/dynamic-resolution games, gradient de-banding for clean night skies, and custom GPU `.cube` 3D LUT color grading.
- **Live Before / After Split-Screen (`⌘\`):** Drag a vertical wipe directly across the live video feed to compare raw HDMI against your active shaders.
- **10-Bit HDR Input (experimental):** Decodes HDR10 (PQ) and HLG from cards that expose a 10-bit capture format, with BT.2390 tone mapping to SDR or to your display's XDR headroom. The conversion maths is covered by tests, but it has not been verified against specific capture cards yet.
- **HDMI RGB Range & Retro CRT:** Choose RGB Limited (`16–235`), Full (`0–255`), or Auto-Detect, adjust contrast, vibrance, or enable an optional **Retro CRT** shader (scanlines, aperture grille, subtle curvature).
- **Framing, Overscan & TATE Mode:** Switch between `16:9 Fit`, `Fill Below Notch`, and `Full Fill`, trim console overscan borders, zoom, or rotate `90° / 180° / 270°` for vertical arcade games.

### Motion-Compensated Frame Generation
- **2×, 3×, 4×, or Adaptive (`⌘G`):** Choose a target under **Settings → Motion → Frame Generation** with the **Metal Optical Flow** engine. For example, 30 FPS can target 90 or 120 FPS, and 60 FPS can target 180 or 240 FPS. Adaptive targets the display’s refresh rate. The optional macOS 26+ MetalFX frame interpolator runs at 2×.
- **HUD & Minimap Anti-Ghosting:** Automatic static-UI detection plus optional **Bottom-Left Minimap** and **Top-Right HUD** safe zones keep UI elements razor-sharp while the 3D world interpolates smoothly.
- **Cutscene & Static Scene Auto-Pause:** Automatically pauses interpolation during letterboxed cutscenes, pause menus, and loading screens.
- **Real Game Frame Rate:** Detects 30 fps games inside a 60 Hz signal and interpolates only real frames. Set **Game Runs At** to 30, 40, or 60 to override it. Scene cuts are shown as they are instead of being blended.
- **Refresh Lock:** Cap the target at 60, 90, 120, 144, 160, 165, 180, 240, or 360 Hz. Actual output depends on the active display mode, capture rate, and GPU workload.

### Headphone Audio & Lip-Sync
- **Dedicated Audio Output Routing:** Route console audio directly to wired/Bluetooth headphones, AirPods, or USB DACs independently of macOS system sound, with automatic `AVAudioEngine` hot-plug recovery.
- **Lip-Sync Ring-Buffer Delay:** Lock-free stereo Float32 ring buffer with a live **0 – 250 ms** delay offset slider.
- **Headphone EQ, Custom 10-Band EQ & Live Peak Meter:** Built-in `AVAudioUnitEQ` + Dynamics Processor with **Flat**, **Night Mode**, **Cinema Bass**, and **Dialogue Clarity** presets, plus a **Custom** mode with ten bands from 31 Hz to 16 kHz (±12 dB, saved per profile). Volume goes up to **200%** with a built-in soft limiter so boosted audio never clips, and the live stereo peak meter reflects the post-EQ, post-limiter output. Also includes **Mute When Unfocused**.

### Borderless Monitor & Sharing
- **Pure Borderless Viewer:** Unobstructed video canvas controlled from the top-bar menu (`MenuBarExtra`) and native macOS **Settings (`⌘,`)**.
- **Display & Comfort:** Instant **Borderless Fullscreen** (`⌘F` / double-click / `Esc`) with auto-hiding cursor, **Picture-in-Picture** (`⌘P`), and `IOPMAssertion` display-sleep prevention while streaming.
- **Customizable Info / FPS HUD (`⌘I`):** Toggle individual metrics (FPS, game frame rate, resolution, input color, latency, GPU time, pacing and stutters, frame-time sparkline) and choose any corner.
- **Recording, Replays, Screenshots & Updates:** Record full-length HEVC/MP4 sessions (`⇧⌘R`), save 30s MP4 replays (`⌘R`) or Discord-ready `< 10 MB` clips (`⌃⌘R` copies one to the clipboard), save lossless PNGs (`⌘S`) or copy to clipboard (`⇧⌘C`), and check for GitHub updates directly from the menu bar.
- **Guided Setup & Startup:** A first-run **Setup Guide** checks camera/microphone permissions, detects your capture card and active mode, explains blank-screen fixes (HDCP, USB bandwidth, Elgato tone-mapping), and confirms audio routing. Reopen it anytime from **Settings ▸ General**, the top-bar menu, or **Help ▸ MetalCast Setup Guide**. **Launch at login** and a **menu-bar-only** mode without a Dock icon live in Settings ▸ General.
- **Presets, Profiles & JSON Transfer:** Six built-in profiles — **Competitive FPS** (`⌘1`), **30 FPS Story Mode** (`⌘2`), **Retro CRT** (`⌘3`), **Lowest Latency** (`⌘4`), **30→60 Smooth**, and **HDR Cinema** — plus your own saved profiles (`⌘1`–`⌘9`). Export and import profiles as JSON from **Settings ▸ Profiles**; unknown fields from newer versions are preserved on round trip. Saved profiles include the capture mode and audio output, and `⌘0` undoes the last profile switch.
  - **Lowest Latency** turns off every optional GPU and audio pass: Frame Generation, MetalFX spatial upscaling, CAS sharpening, de-banding, Retro CRT, 3D LUT, EDR/XDR highlight boost, neutral color, audio delay 0 ms, and Flat EQ, with 16:9 fit and no overscan/zoom/rotation. Press `⌘0` to go back to your previous settings.

### Diagnostics
- **Latency Benchmark:** **Settings ▸ Diagnostics** measures the time from macOS timestamping a captured frame to that frame appearing on screen, with p50/p95/p99, per-stage timings, and dropped and late frames. It excludes the console, the inside of the capture card, and the display panel, so it is not total input lag. Export a JSON report or raw JSONL samples.
- **Command Line:**
  ```bash
  /Applications/MetalCast.app/Contents/MacOS/MetalCast --benchmark 30 --output report.json
  ```
  Add `--test-pattern sdr60`, `thirtyInSixty`, or `hdr10` to run without a card.
- **Crash Awareness:** Recordings are finalized when you quit. After an unexpected exit, MetalCast points you to the crash reports macOS saved. Nothing is uploaded.

### Streaming with OBS or Discord
MetalCast does not install a virtual camera. In OBS, add a **macOS Screen Capture** source, choose **Window Capture**, and select the MetalCast window. In Discord, share the MetalCast window. Hide the HUD (`⌘I`) first if you don't want it on stream.

## Pipeline

```mermaid
flowchart LR
    A["HDMI / UVC Capture"] --> B["CVMetalTextureCache"]
    B --> C["Color & RGB Range"]
    C --> D["Frame Gen\n(Optical Flow + HUD Mask)"]
    D --> E["MetalFX Upscaler"]
    E --> F["CAS · De-Band · XDR · CRT"]
    F --> G["CAMetalLayer"]
    A --> H["PCM Ring Buffer\n(0–250ms Delay)"]
    H --> I["EQ / Night Mode"]
    I --> J["Headphones / Speakers"]
```

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘,` | Open Settings |
| `⌘F` / Double-Click | Toggle Borderless Fullscreen (`Esc` to exit) |
| `⌘P` | Toggle Picture-in-Picture Mode |
| `⌘I` | Toggle Customizable FPS & Info HUD |
| `⌘G` | Toggle Frame Generation |
| `⌘\` | Toggle Live Before / After Split-Screen |
| `⇧⌘R` | Start / Stop Full-Length Gameplay Recording (MP4) |
| `⌘S` | Save Lossless PNG Screenshot (`~/Pictures/MetalCast/`) |
| `⇧⌘C` | Copy Screenshot to Clipboard |
| `⌘R` | Save 30s Replay Clip (`~/Movies/MetalCast/`) |
| `⇧⌘M` | Mute / Unmute Audio |
| `⌥⌘R` | Restart Capture Card |
| `⌥⌘S` | Next Source |
| `⌃⌘R` | Copy Discord Clip |
| `⌘0` | Restore Settings From Before the Last Profile |
| `⌘1` – `⌘9` | Switch Profiles (built-in: `⌘1` Competitive FPS, `⌘2` 30 FPS Story Mode, `⌘3` Retro CRT, `⌘4` Lowest Latency) |

## Installation

1. Download **MetalCast-1.1.5-macOS.dmg** (or `.zip`) from the [Releases](https://github.com/froziiik/MetalCast/releases/latest) page.
2. Drag `MetalCast.app` into `/Applications`.
3. Open MetalCast once. Builds are ad-hoc signed, not notarized, so macOS blocks the first launch.
4. Go to **System Settings ▸ Privacy & Security**, scroll down, and click **Open Anyway**. Or run this instead:
   ```bash
   xattr -cr /Applications/MetalCast.app
   ```

## Building from Source

**Requirements:** macOS 14.0+, Xcode 16+ (Xcode 26/27 for `.icon` assets), and optionally [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/froziiik/MetalCast.git
cd MetalCast
open MetalCast.xcodeproj
```

Run the test suite from the terminal:

```bash
xcodebuild -project MetalCast.xcodeproj -scheme MetalCast -configuration Debug -destination 'platform=macOS' test
```

### Packaging a Release

`scripts/release.sh` builds a universal app, DMG, zip, and Homebrew cask into `build/release-<version>/`. It is ad-hoc signed unless `DEVELOPER_ID` and `NOTARY_PROFILE` are set, in which case it is also notarized and stapled. The script's header explains how to store the credentials in your keychain.

## License

MetalCast is licensed under the **[PolyForm Noncommercial License 1.0.0](LICENSE)**.  
You may use, modify, and share this software for personal, educational, or other noncommercial purposes. **Commercial use is not permitted.**
