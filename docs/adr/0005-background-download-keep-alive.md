---
status: accepted
---

# Keep Vesper running while Downloads are active, and write direct Downloads into a partial file

Revised 2026-12-26. Before, only P2P Downloads kept Vesper running, and direct Downloads went through a background `URLSession` as one whole transfer.

**Keep-alive.** iPadOS suspends an app shortly after it leaves the screen. While any Download is active, P2P or direct, Vesper plays silent audio (`AVAudioSession` with `.mixWithOthers`) so it keeps running. It stops as soon as no Download is active, while a video plays, and when a call or Siri takes the audio. Because the app is sideloaded for personal use, App Store Review rules on silent background audio do not apply. It is a switch in Settings, on by default.

**Direct Downloads.** `ResumableDirectDownloadTransport` writes into `.partial-video` in the Download's own folder and keeps a list of the bytes it has in `.partial-video.json`. Whatever stops the Download, the next start asks the server only for what is missing. It first fetches up to 64 KB again and compares them, so a new link that leads to a different file starts over and never produces a mixed file.

- While Vesper runs, an ordinary connection downloads at full speed.
- When Vesper may be suspended (the switch is off, or the audio was taken), the missing bytes go to a background `URLSession` (`app.vesper.ipad.direct-downloads-parts`) as at most about a hundred parts, spread over time. Back in the app, parts under way finish and the rest is downloaded live.
- A server that ignores `Range` requests, and Downloads begun by an earlier version, use the whole-file session (`app.vesper.ipad.direct-downloads`).

## Why it changed

- A Download restarted from zero whenever a signed link expired, because URLSession's resume data contains the old link, and whenever the system gave no resume data.
- iPadOS gives background sessions a lower priority when the app is not on screen, so Downloads became slow as soon as Vesper was minimised.

## Considered Options

- **Background session for every direct Download** (before): survives without the app, but slow in the background and can't move to a new link.
- **Several connections per Download**: measured no faster on the usual servers, and more likely to be refused.
- **Asking for all parts at once**: relies on `httpMaximumConnectionsPerHost`, which iOS did not keep to in a test.

## Consequences

- Downloading in the background uses somewhat more battery than leaving it to the system.
- Pausing while the system downloads loses the parts under way, at most a few of about 32 MB.
- Deleting a Download deletes its folder, and with it the partial file.
- Careful `AVAudioSession` handoff with the player is still needed, so video sound is never ducked or interrupted.
- `VesperAppDelegate` routes `handleEventsForBackgroundURLSession` by identifier; the completion handler runs only after the Download manager has processed the events.
