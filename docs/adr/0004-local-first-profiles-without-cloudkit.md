---
status: accepted
---

# Keep persistence local-first with per-Profile Trakt/Simkl sync instead of CloudKit

All watch state, libraries, and configuration are stored locally on-device as the source of truth, with optional background two-way sync to Trakt and Simkl per Profile. Addons, Plugins, and Downloaded media files are shared device-wide across Profiles, while each Profile tracks its own Watch Progress, Library, tracker login, and playback preferences.

## Considered Options

- **iCloud / CloudKit sync**: Unavailable under SideStore free Apple ID signing, which does not permit CloudKit entitlements.
- **Custom sync server (e.g., Nuvio's Mellon backend)**: Adds server hosting and account infrastructure for a personal iPad client.

## Consequences

- Zero Apple paid-entitlement dependencies; works identically on SideStore free signing.
- Watch Progress and Library survive app reinstalls via Trakt/Simkl (plus local settings export/import for Addons and Plugins).
- Shared Downloads on disk never duplicate large video files across Profiles.
