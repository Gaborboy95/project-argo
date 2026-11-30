# Project Argo

Argo is a vehicle-agnostic Flutter infotainment application with Android Auto
and CarPlay projection, Bluetooth music and calling, native Now Playing, persistent settings and Lua vehicle integrations.
External vehicle bundles supply identity, capability metadata, decoding and policy;
the built-in `generic` profile runs without a vehicle bundle.

Flutter owns the UI and application services. The Rust `argo-projectiond` daemon
owns Android Auto USB/Wi-Fi transport, shared Bluetooth control, TLS and native audio.
An IHS platform view decodes video with GStreamer and presents it through the
ivi-homescreen compositor. Media bytes stay outside Dart control IPC. Veloce hosts
Lua plugins, normalized vehicle signals, events, storage and optional SocketCAN.

The Home dashboard extends projection to the stationary dock, with a floating media strip
above the dock. Drag the player up or down to change its size. Swipe left or
right on the artwork or title to skip tracks when the source supports it.
During projection, drag a host app's handle up for full height, or down to
restore the split view and return to the phone. Host control size is adjustable
independently of projection resolution and DPI. Climate uses optional vehicle-integration capabilities and confirmed feedback,
with a separately labelled simulation mode. Basic Rear Camera uses an isolated V4L2 daemon
and native IHS surface, with stable device assignment and stale-frame blanking.

## Capabilities

- Wired and wireless Android Auto using one video/audio/input/metadata engine.
- Wired CarPlay can use a local accessory certificate and matching private key over USB, or the LIVI Link authentication chip. [File-backed setup](docs/carplay.md#file-backed-carplay-authentication)
- Shared Bluetooth pairing and device selection; controlled projection AP with
  saved 2.4/5 GHz band selection, automatic capability detection and current regulatory checks.
- Bluetooth A2DP reception through PipeWire, BlueZ metadata/playback controls and
  entertainment-source selection.
- Native route guidance on the Media page for Android Auto and CarPlay. The phone supplies the next maneuver, road, distance, destination and ETA as available.
- Home → Apps offers navigation and media shortcuts for Android Auto and a CarPlay guidance button. Both protocols offer map zoom from Home → Apps. Open the map on the projected screen first. Full Now Playing adds rewind and fast-forward for sources that report them.
- Home projection and Media/Now Playing with session-preserving AA Exit and resume.
- Album artwork from AA and optional BlueZ BIP thumbnails, with a shared Media cache.
- Opt-in H.265 video negotiation and native decoding, with H.264 retained as default.
- HFP call control through PipeWire telephony, shared USB ADC/mixed microphone input
  for Android Auto and Bluetooth calls, explicit contacts/recent-call import, and
  acknowledged Quit cleanup.
- Focused Settings sections, host volume/mute, Material 3 appearance and persistent preferences.
- Vehicle telemetry, simulation, optional SocketCAN, audio focus policy and
  explicitly enabled host power integration.
- Basic rear-camera capture, generic reverse activation, native aspect-fit display and bounded loss recovery;
  automatic reverse/PDC activation remains unsupported.
- External vehicle bundles and permission-controlled Lua host-state reads through
  `argo_host.snapshot()`.

Wireless startup has been tested on LattePanda Mu with Debian 13 and KDE Wayland.
Wired projection and native rendering have also been exercised on Linux. Wireless
admission is development-only and does not cryptographically bind TCP identity to
Bluetooth identity. Full compatibility, endurance and lifecycle hardware validation
remain limited. Bluetooth music hardware interoperability remains unverified;
HFP duplex audio and AA microphone capture require ADC/phone acceptance.
PBAP phone interoperability remains unverified. Wallpaper/shaders are not implemented.

## Documentation

- [Setup and launch](docs/setup.md): dependencies, desktop development, projection
  launch, shutdown and rollback.
- [Architecture](docs/architecture.md): ownership, lifecycle and extension boundaries.
- [Configuration](docs/configuration.md): environment, settings, defaults and timing.
- [Media sources and Bluetooth music](docs/media.md): routing, controls, setup and limits.
- [Wireless Android Auto](docs/wireless.md): pairing, AP, admission, retry and diagnosis.
- [Native CarPlay development](docs/carplay.md): prepared LIVI Link diagnostics,
  wired IHS video/touch and Spotify audio, supervised receiver, and remaining Siri/call/wireless work.
- [Compatibility and limitations](docs/status.md): tested scope and unsupported work.
- [Projection build reference](tool/projection/README.md): matching SDK/IHS requirements,
  safe daemon staging, native-view build and renderer diagnostics.
- [Manual camera build and validation](tool/camera/README.md): V4L2 devices, native
  shared-memory transport, rear assignment and camera bundle assets.
- [Vehicle and Lua integrations](docs/vehicle-integrations.md): APIs, permissions and
  examples. [Contributing](CONTRIBUTING.md) covers repository conventions.

Synthetic workflows: [vehicle bundles](tool/vehicle_integrations/README.md),
[audio control](tool/audio/README.md), [host power](tool/host_power/README.md).

## Acknowledgements

Argo's CarPlay/LIVI Link work was heavily informed by **f-io / Lasse Heitgres —
LIVI**. Thank you to the LIVI contributors for their native CarPlay, iAP2 and MFi
reference work. See [CREDITS.md](CREDITS.md) and the
[pinned architecture/provenance review](docs/carplay-livi-review.md).
Wired CarPlay development includes locally exercised video, touch, audio and voice; wireless and broader acceptance remain unfinished. This acknowledgement implies no endorsement.

[Standard Edition stabilization](docs/standard-edition.md) documents the separate frontend compositions, basic camera default, current automated behavior and remaining acceptance work.
