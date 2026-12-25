# Vesper patches to KSPlayer 2.3.4

Vendored from `kingslay/KSPlayer` at tag `2.3.4` (revision
`bdfa2da39bb18865b317c4ffd08cdef5f8efc043`). `Demo`, `Documents`, `Tests`,
the test target, and podspec/README files were dropped. `Package.swift`
pins `FFmpegKit` to the exact version already resolved by the app (6.1.5)
and no longer declares the removed test target.

Every behavior change below is marked with a `// Vesper:` comment in source.

## `Sources/KSPlayer/MEPlayer/MEPlayerItem.swift`

- **Newest seek wins and aborts blocked I/O.** `seek(time:completion:)`
  replaces any pending request, increments a seek generation, and sets an
  abort flag (or broadcasts the pause condition) when the read thread is
  reading or seeking. FFmpeg's `AVIOInterruptCB` returns 1 while that abort
  flag is set, so a read blocked in `av_read_frame` or an in-progress
  `avformat_seek_file` (network wait) returns promptly instead of waiting
  for `rw_timeout`.
- **Clean I/O context for the new seek.** The read thread snapshots the
  newest request and clears the abort flag under the state lock immediately
  before calling `avformat_seek_file` (so the seek cannot abort itself; if
  another seek arrives first, this one is superseded as intended). It also
  clears `pb->error` and `pb->eof_reached` left over from the aborted read.
  The retry-without-BACKWARD fallback and its `options.seekFlags` mutation
  are skipped when a seek was aborted by a newer request.
- **Aborted reads are not errors or EOF.** `reading()` ignores an
  `av_read_frame` result while an abort is requested (or `AVERROR_EXIT`),
  does not mark the source failed/finished, and does not push a stale
  packet into the tracks after they were flushed.
- **Completion semantics: newest only, superseded called with false.**
  Replacing a pending request invokes the superseded completion with
  `false` on the main queue. The read thread delivers the result only if
  its generation is still the latest; `shutdown()` also resolves any
  pending completion with `false`. A completion is never dropped.
- **Thread-safe shared state.** Playback `state`, `seekTime`, the seek
  generation, the abort flag, and the completion handler are guarded by
  `stateLock`. The paused wait on `NSCondition` now holds the condition
  lock and re-checks the state predicate, avoiding a lost wake-up when a
  seek arrives while the reader is transitioning into `.paused`.
- **State changes never overwrite a new seek.** Seek completion, end of
  file, and the buffer's pause/resume use `transition(from:to:)`, which
  compares and sets under `stateLock`. Upstream's separate check and set
  could discard a seek requested in between.

- **A broken connection is not the end of the file.** The Matroska demuxer
  returns `AVERROR_EOF` when a read fails. `reading()` checks `pb->error`
  first and reports the I/O error, so playback reconnects or shows why it
  stopped instead of freezing with the rest marked as buffered.

- **The buffer is checked every 0.05 s only while loading**, and every
  0.2 s once there is enough to play.

## `Sources/KSPlayer/AVPlayer/MediaPlayerProtocol.swift`

- **Loopback bypasses system proxies.** `setHttpProxy()` appends
  `127.0.0.1`, `localhost`, `::1`, and `[::1]` to FFmpeg's `no_proxy`
  environment list, so a system HTTP proxy can never capture traffic to the
  local torrent engine even when `http_proxy` is set.

## `Sources/KSPlayer/MEPlayer/KSMEPlayer.swift`

- **A paused seek stays paused and shows the new frame.** `seek` records
  whether playback was playing, restores `playbackState` instead of
  leaving it stuck at `.seeking`, and on a paused seek pulls one frame
  through `videoOutput?.readNextFrame()` as soon as the seek's first frame
  is decoded (`sourceDidChange`). Without this the stopped display link
  keeps the old frame on screen.
- **Superseded seek completions do not touch newer seeks.** A per-player
  seek generation ignores stale results when restoring playback state or
  scheduling the paused frame.

## `Sources/KSPlayer/AVPlayer/KSPlayerLayer.swift`

- **Fewer position updates.** `tickInterval` sets how often the delegate
  hears about the position; Vesper needs 0.1 s only while subtitles show.
  The Now Playing time goes to another process with every write, so it is
  written every 5 s, after a jump and on pause instead of ten times a
  second. The system counts on by itself in between.
- **The screen may turn off when nothing plays.** `finish` sets
  `isIdleTimerDisabled` back to false. Upstream only did so on pause and
  stop, so a video that had ended kept the screen on.
