---
status: accepted
---

# Use KSPlayer instead of MPVKit for video playback and PiP

We are using `KSPlayer` (FFmpeg + Apple VideoToolbox + `AVSampleBufferDisplayLayer`) as the sole video playback engine instead of `MPVKit` (`vo=gpu-next` Metal) so native iPadOS floating Picture-in-Picture, Dolby Vision/HDR10 on the mini-LED display, and Spatial Audio work reliably in a single pipeline.

## Considered Options

- **Pure `MPVKit` (`vo=gpu-next` Metal)**: Superior complex `.ass` anime typesetting and `libmpv` shaders, but `AVPictureInPictureController` cannot capture a `CAMetalLayer`, which would forfeit floating PiP.
- **Dual renderer (`MPVKit` fullscreen + `AVSampleBufferDisplayLayer` for PiP)**: Doubles player maintenance complexity and introduces visible handoff pauses when entering or exiting PiP.

## Consequences

- Seamless floating PiP, Dolby Vision/HDR10 hardware decoding, Spatial Audio, and broad MKV/codec support work out of the box.
- Very complex `.ass` fansub animations/typesetting have lower fidelity than `libmpv`'s GPU renderer; standard movie/TV subtitles and common `.ass` tracks remain supported.
- The original blueprint's `MPVPlayerView` is replaced by a `KSPlayer`-backed view.
