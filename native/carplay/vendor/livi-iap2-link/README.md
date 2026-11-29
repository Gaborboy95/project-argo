# LIVI iAP2 link engine

Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI).

Source files `src/lib.rs`, `src/frame.rs` and `tests/engine.rs` come from
[`native/crates/iap2-link` in LIVI 10.6.0](https://github.com/f-io/LIVI/tree/60e2d6572e775d81e6529cbef2a08e85c17b4ce3/native/crates/iap2-link).
Argo adapts `src/lib.rs` to restrict the sessions in the initial SYN to locally
implemented services and to reject invalid peer sequence windows. The standalone
Cargo manifest resolves workspace metadata and records package attribution.
The full GPL-3.0-or-later license, additional attribution term in `NOTICE`, and
source SPDX notices accompany the library.

Argo uses this engine for Bluetooth iAP2 and for the iAP2 handover to Wi-Fi.
The wired connection uses its own transport.
