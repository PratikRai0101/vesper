# Security policy

Vesper stores personal API keys and tracker tokens locally on your iPad (your TMDB API key, Trakt/Simkl OAuth tokens), runs user-installed JavaScript Plugins inside `JavaScriptCore`, and binds an in-process localhost HTTP Range server for P2P torrent streaming. Bugs in any of those boundaries matter, so please report them privately.

## Reporting a vulnerability

Use **[Report a vulnerability](https://github.com/PratikRai0101/vesper/security/advisories/new)** on GitHub. Please don't open a public issue for security problems.

Include what you found, how to reproduce it, and the Vesper build or commit you tested. You'll get a reply within a few days, and a fix or a plan soon after. With your permission, you'll be credited in the release notes.

## What's in scope

- Vesper leaking a TMDB API key or Trakt/Simkl token to any host other than its own service, or writing credentials into logs
- Escaping the `JavaScriptCore` Plugin sandbox to access arbitrary local files, Keychain entries, or private app storage
- The localhost torrent HTTP Range server binding outside `127.0.0.1` or exposing files outside Stream Cache and Downloads
- Bypassing the **VPN-only P2P** or **Wi-Fi-only P2P** guardrails when enabled

## Supported versions

Only the latest release on `main` gets fixes. Update through SideStore or rebuild from `main`.
