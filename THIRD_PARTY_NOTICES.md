# Third-party notices

Vesper's own source code is under the [MIT License](LICENSE). The app also contains work by other people, under their own licenses.

**The built app is covered by the GPL.** Vesper links KSPlayer and a GPL build of FFmpeg, so `Vesper.ipa`, and any build you make and pass on, is distributed under the [GNU General Public License, version 3](Vendor/KSPlayer/LICENSE). The complete source for each release is this repository at the commit the release was built from, plus the pinned packages listed below. MIT code may be used in a GPL program, so Vesper's own files stay MIT when you use them on their own.

## In the app

| Component | Version | License | Used for |
| --- | --- | --- | --- |
| [KSPlayer](https://github.com/kingslay/KSPlayer) | 2.3.4, [patched](Vendor/KSPlayer/VESPER_PATCHES.md) | [GPL-3.0](Vendor/KSPlayer/LICENSE) | Playback |
| [FFmpegKit](https://github.com/kingslay/FFmpegKit) | 6.1.5 | GPL-3.0 | FFmpeg packaged for Apple devices |
| [FFmpeg](https://ffmpeg.org/legal.html), built with `--enable-gpl --enable-version3` | as packaged in FFmpegKit | GPL-3.0-or-later | Opening and decoding files |
| [librqbit](https://github.com/ikatson/rqbit), © Igor Katson | 9.1.0, [patched](rust/vesper-torrent/vendor/librqbit/VESPER_PATCHES.md) | [Apache-2.0](rust/vesper-torrent/vendor/librqbit/LICENSE) | Torrents |
| [librqbit-dualstack-sockets](rust/vesper-torrent/vendor/librqbit-dualstack-sockets) | 0.7.0, patched | [Apache-2.0](rust/vesper-torrent/vendor/librqbit-dualstack-sockets/LICENSE) | Network sockets for librqbit |
| Other Rust crates | [`Cargo.lock`](rust/vesper-torrent/Cargo.lock) | MIT, Apache-2.0, BSD, ISC, Zlib, Unicode-3.0, and MPL-2.0 (`option-ext`) | Dependencies of librqbit |

FFmpegKit also packages dav1d, libass, FreeType, FriBidi, HarfBuzz, Fontconfig, GnuTLS, Nettle, GMP, libplacebo, shaderc, MoltenVK, Little CMS, libsrt, libzvbi, and libsmbclient. Each keeps its own license, and all of them can be combined under GPL-3.0.

To list the license of every Rust crate:

```bash
cd rust/vesper-torrent && cargo metadata --format-version 1 | jq -r '.packages[] | "\(.name) \(.version): \(.license)"'
```

## Films and artwork

The built-in films, the welcome artwork, the profile faces, and most of the screenshots in this repository come from [Blender Studio](https://studio.blender.org)'s open films.

© Blender Foundation | [studio.blender.org](https://studio.blender.org), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), except:

| Film | License |
| --- | --- |
| *Caminandes 1: Llama Drama* | CC BY 3.0 |
| *Singularity* | CC BY-SA |
| *Agent 327: Operation Barbershop* | CC BY-ND |

The films are *Charge*, *Sprite Fright*, *Coffee Run*, *Spring*, *The Daily Dweebs*, *Caminandes* (*Llama Drama*, *Gran Dillama*, *Llamigos*), *Cosmos Laundromat*, *Glass Half*, *Tears of Steel*, *Sintel*, *Big Buck Bunny*, *Elephants Dream*, *Agent 327: Operation Barbershop*, *HERO*, *Wing It!*, and *Singularity*. Artwork is cropped and resized.

The Picks screenshot shows videos by NASA and the U.S. Geological Survey. Neither endorses Vesper.

## Services

| Service | Note |
| --- | --- |
| [TMDB](https://www.themoviedb.org) | This product uses the TMDB API but is not endorsed or certified by TMDB. |
| [YouTube](https://www.youtube.com) | Picks read public channel feeds and play in YouTube's own embedded player. |
| [IntroDB](https://introdb.app), [AniSkip](https://api.aniskip.com) | Community timings for intros, recaps, and credits |
| [Trakt](https://trakt.tv), [Simkl](https://simkl.com) | Optional sync, with a key you create |
| [Cinemeta](https://v3-cinemeta.strem.io/manifest.json) | Film information when TMDB cannot be reached |

Names and logos belong to their owners. Vesper is an independent project and is not connected to Stremio, Nuvio, Blender, NASA, or any service above.
