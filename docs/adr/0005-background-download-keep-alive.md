---
status: accepted
---

# Use a background URLSession for direct Downloads and an opt-out silent audio keep-alive only for P2P Downloads

Direct HTTP Downloads transfer with a `URLSessionConfiguration.background` session (fixed identifier `app.vesper.ipad.direct-downloads`, not discretionary, `sessionSendsLaunchEvents`). The system keeps those transfers going while Vesper is in the background, suspended, or ended, and delivers completion events to the app delegate on the next launch. The delegate moves the finished file into place before returning from `didFinishDownloadingTo`. Pause uses resume data stored in its own protected file on disk, not in JSON state.

Because iPadOS suspends background network sockets roughly 30 seconds after an app leaves the foreground, active P2P Downloads still keep the process alive using a silent `AVAudioSession` (`.mixWithOthers`) while the P2P torrent queue is non-empty, releasing the session immediately once all torrent Downloads finish, pause, or wait on P2P safety rules. Direct Downloads never use the silent audio keep-alive: their background `URLSession` handles background time without it. Because the app is sideloaded via SideStore for personal use rather than distributed through the App Store, App Store Review restrictions on silent audio background modes do not apply.

## Considered Options

- **Foreground / Split View only with idle-timer dim**: Simpler and avoids background audio session management, but forces the user to leave the app visible on screen for the full duration of large Downloads.
- **Silent audio for every Download**: Wastes audio session and battery for direct HTTP links that the system's background `URLSession` already completes without the app running.
- **Foreground `URLSession` for direct links**: Loses progress when iPadOS suspends or ends the app and cannot resume after a restart.

## Consequences

- Direct Downloads keep going with the app suspended or closed and are resumed or re-attached on the next launch; their source URLs and headers live in a separate protected file excluded from backup exports and iCloud backup.
- Multi-episode offline P2P Downloads complete reliably with the iPad locked or while multitasking in other apps.
- Requires careful `AVAudioSession` handoff between the silent `.mixWithOthers` download session and `KSPlayer`'s active playback/PiP session so video audio is never ducked or interrupted.
- Exposed as a toggle in Settings (enabled by default) with automatic shutoff when the P2P queue drains to avoid idle battery drain.
- `VesperAppDelegate` handles `application(_:handleEventsForBackgroundURLSession:completionHandler:)` and calls the completion handler only after the Download manager has processed the delivered events.
