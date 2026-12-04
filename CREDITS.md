# Credits

## LIVI / f-io

Argo's CarPlay and LIVI Link integration was heavily informed by
**LIVI – Linux In-Vehicle Infotainment**, developed by **f-io / Lasse Heitgres**.

LIVI provided invaluable reference work for native CarPlay, iAP2, MFi integration
and LIVI Link interoperability. Thank you to f-io and the LIVI contributors for
making this work available to the community.

Upstream project: [f-io/LIVI](https://github.com/f-io/LIVI).
Vendored iAP2 link engine: `60e2d6572e775d81e6529cbef2a08e85c17b4ce3`
(LIVI 10.6.0, reviewed 2026-11-29). Original protocol research:
`a23dc0c5fcdb6d069c679eddfd73298e58f44783` (`9.0.0`).
LIVI is GPL-3.0-or-later, copyright 2025–2026 Lasse Heitgres, with the attribution
term recorded in its `NOTICE`.

**Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI)**

The wireless CarPlay integration includes the upstream `iap2-link` engine and
its tests from that revision, with local session selection and sequence-window checks, under
[`native/carplay/vendor/livi-iap2-link`](native/carplay/vendor/livi-iap2-link).
Its copyright, full GPL license, additional notice and file provenance are
retained. The native `argo-carplay` component is GPL-3.0-or-later; distributions
include its notices and corresponding native source. The other adapters use
source-informed protocol research and synthetic interoperability fixtures.

The physical Link firmware compatibility service in
[`native/link-mfid`](native/link-mfid) also includes adapted upstream `iap2-mfi`
and `livi-net` sources from that revision. It preserves the real authentication
coprocessor and USB-client admission. Its GPL license, notice and complete
corresponding source accompany the patched firmware.
See the
[architecture and provenance review](docs/carplay-livi-review.md).

Media metadata, consumer-HID playback controls, artwork and native Opus audio were additionally
reviewed against the current Rust LIVI implementation at
[`34ae05e14df68f12d06cde0589f27d6d5b449ddb`](https://github.com/f-io/LIVI/tree/34ae05e14df68f12d06cde0589f27d6d5b449ddb)
(2026-11-08). This does not change the pinned vendored Link engine revision above.
The Android Auto adapter encodes these protocol references independently; the
CarPlay implementation remains within its existing GPL component.

The Android Auto navigation message layout, input keys and CarPlay route guidance
and display settings were reviewed against [LIVI v10.5.0](https://github.com/f-io/LIVI/tree/748ec9420b719e5949b0d36a78d3f812738612e5).
The file-backed accessory identity format follows the same release’s
[`iap2-mfi` provider](https://github.com/f-io/LIVI/blob/748ec9420b719e5949b0d36a78d3f812738612e5/native/crates/iap2-mfi/src/file.rs).
The expanded turn, roundabout exit and destination estimates use the
[Android Auto navigation schema in LIVI v10.6.0](https://github.com/f-io/LIVI/blob/v10.6.0/native/crates/livi-aa-proto/proto/navigation.proto).
Component-specific protocol references are in [the integration review](docs/carplay-livi-review.md).

This acknowledgement does not imply endorsement of Argo by f-io or LIVI.

## Open Headunit

Android Auto portrait density fitting was informed by
[Open Headunit's measured navigation-touch compatibility research](https://github.com/andreknieriem/open-headunit/commit/ec6cb51655fe9b210dfaa707d7ff3c8b1fb9ed39),
including `AnnouncedDensityPolicy.kt` and its 730-dp width heuristic. Argo implements
the geometry-dependent limit independently; no Open Headunit source or assets are
bundled. This heuristic does not establish a Google requirement or guarantee.

## Chinese text

Argo bundles the Droid Sans Fallback font from the Android Open Source Project for
Chinese song titles, artist names and other display text. The original Apache
2.0 notice ships with the font. [Upstream font](https://android.googlesource.com/platform/frameworks/base/+/android-8.1.0_r7/data/fonts/DroidSansFallbackFull.ttf) · [License and notices](assets/fonts/Droid-NOTICE.txt)
