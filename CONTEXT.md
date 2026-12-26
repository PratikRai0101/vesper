# Vesper

A native iPadOS media center combining Nuvio's discovery, plugin, and multi-profile experience with Stremio addons and on-device P2P torrent playback.

## Language

### Catalog & Sources

**Title**:
A movie or series represented in the app, anchored to a canonical TMDB identity with linked external IDs (IMDb, MAL) for cross-source lookup.
_Avoid_: Media item, content, entry

**Episode**:
A single numbered installment belonging to a season of a series Title.
_Avoid_: Video, part, chapter

**Addon**:
A remote Stremio-protocol service installed by manifest URL that supplies catalogs, metadata, streams, or subtitles.
_Avoid_: Plugin, extension

**Plugin**:
A local JavaScript scraper fetched from a Plugin Repository and executed on-device to discover streams for a Title or Episode.
_Avoid_: Addon, scraper, extension

**Plugin Repository**:
A remote manifest URL listing installable Nuvio Plugins, their metadata, and update versions.
_Avoid_: Repo, plugin store, feed

**Stream**:
A single playable candidate returned by an Addon or Plugin — either a direct network URL or a P2P torrent reference.
_Avoid_: Link, source, file

### Playback & Viewing

**Skip Segment**:
A timestamped range inside a Title or Episode (intro, recap, or outro) offered for one-tap or automatic skipping.
_Avoid_: Chapter, marker

**Profile**:
An isolated viewer space within the app that owns its own Watch Progress, Library, tracker sync (Trakt/Simkl), and playback preferences, while sharing device-wide Addons, Plugins, and Downloads.
_Avoid_: Account, user

**Watch Progress**:
A Profile's playback position and completion state for a specific Title or Episode, stored locally and optionally synced with Trakt or Simkl.
_Avoid_: Watch history, scrobble, resume point

**Library**:
A Profile's personal saved collection of Titles to watch or track.
_Avoid_: Watchlist, bookmarks, favorites

### Storage & P2P

**Stream Cache**:
A size-capped, automatically evicted pool of temporary stream data retained to speed up playback, jumps and resumption. Torrent data stays between viewings; an online video is only kept while it is open.
_Avoid_: Temp files, download (when not explicitly saved)

**Download**:
A Title or Episode explicitly saved by the viewer for persistent offline playback that is never auto-evicted.
_Avoid_: Cache, offline copy
