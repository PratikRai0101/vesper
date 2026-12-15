---
status: accepted
---

# Use an opt-out silent audio keep-alive for background P2P Downloads

Because iPadOS suspends background network sockets roughly 30 seconds after an app leaves the foreground, active P2P Downloads keep the process alive using a silent `AVAudioSession` (`.mixWithOthers`) while the download queue is non-empty, releasing the session immediately once all Downloads finish or pause. Because the app is sideloaded via SideStore for personal use rather than distributed through the App Store, App Store Review restrictions on silent audio background modes do not apply.

## Considered Options

- **Foreground / Split View only with idle-timer dim**: Simpler and avoids background audio session management, but forces the user to leave the app visible on screen for the full duration of large P2P Downloads.
- **Standard iOS `BGProcessingTask` / `URLSession` background transfers**: Cannot drive raw BitTorrent peer-to-peer UDP/TCP swarms reliably or continuously.

## Consequences

- Multi-episode offline Downloads complete reliably with the iPad locked or while multitasking in other apps.
- Requires careful `AVAudioSession` handoff between the silent `.mixWithOthers` download session and `KSPlayer`'s active playback/PiP session so video audio is never ducked or interrupted.
- Exposed as a toggle in Settings (enabled by default) with automatic shutoff when the queue drains to avoid idle battery drain.
