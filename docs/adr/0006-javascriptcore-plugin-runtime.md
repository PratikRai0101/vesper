---
status: accepted
---

# Execute Nuvio JS Plugins in Apple's JavaScriptCore with native URLSession shims

Local Nuvio JS Plugins run in isolated `JavaScriptCore` (`JSContext`) sandboxes backed by a native Swift bridge for `fetch` (via `URLSession`, preserving custom request headers/Referer for `KSPlayer`), timers, base64/URL/crypto helpers, and a lightweight HTML parser shim. This keeps memory overhead minimal alongside 4K HDR decoding and the Rust torrent engine under sideloaded iPadOS Jetsam limits.

## Considered Options

- **Hidden `WKWebView` runtime**: Provides a full browser DOM and Web APIs out of the box, but spawns a separate WebContent process with high RAM overhead and CORS constraints that still require routing fetches through native `URLSession`.
- **Bundled Hermes or QuickJS runtime**: Closer to React Native Nuvio's original runtime, but adds native binary size and maintenance burden when Apple already ships `JavaScriptCore` on every iPad.

## Consequences

- Zero extra JS-engine binary dependencies and fast cold start for parallel Plugin queries.
- Standard Nuvio Plugin Repositories (`fetch` + JSON/HTML scraping) work natively; Plugins requiring a full interactive browser DOM will not run and degrade gracefully in favor of Stremio Addons and P2P Streams.
- Each Plugin executes in its own isolated context with strict per-request timeouts so a broken Plugin cannot stall the Stream Picker.
