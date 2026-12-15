---
status: accepted
---

# Use TMDB as the canonical metadata spine alongside Stremio Catalog addons

Every Title in the app is anchored to a TMDB ID (with external IMDb and MAL IDs attached) rather than relying purely on Stremio metadata addons like Cinemeta. Stremio Catalog addons remain supported as additional shelves whose entries map into TMDB identities.

## Considered Options

- **Pure Stremio addon-driven metadata (Cinemeta / AIOMetadata)**: Zero built-in metadata API dependency, but forces on-the-fly IMDb-to-TMDB translation before running Nuvio JS plugins and produces inconsistent artwork and episode metadata across addons.

## Consequences

- Nuvio JS plugins (which require TMDB IDs), Stremio stream/subtitle addons (which typically use IMDb IDs), and skip-segment services (IntroDB/AniSkip) all resolve cleanly from one canonical Title model.
- Requires a free TMDB API key configured in Settings (or injected into private builds).
