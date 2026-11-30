# Projection build reference

CarPlay's separate diagnostic/protocol crate builds with
`cargo build --locked --offline --release --manifest-path native/carplay/Cargo.toml`.
The [CarPlay runbook](../../docs/carplay.md) defines tests, optional usbmuxd library,
Link checks and managed release integration. Wired and wireless phone sessions are implemented; new media behavior still needs physical acceptance. Native ARPM/1 is separate from AA IPC10 and ARVW; see the
[encoded media contract](../../native/projection/argo-projection-view/README.md)
for H.264/H.265 framing, color/range, limits and native tests. Rebuild the view in
a fresh directory against matched IHS. No Engine/IHS dependency update is required.

This is the authoritative build/dependency reference for the Linux AA daemon,
IHS platform view and release bundles. [Setup](../../docs/setup.md) defines the
reference layout and one current launch workflow. [Wireless](../../docs/wireless.md)
defines pairing, AP/security and lifecycle behavior.

## Toolchains and dependencies

The reference workspace uses Flutter 3.50.1 / Dart 3.14.0, Flutter revision
`ae9b586f34a8443573f82ef57c3bf914a908cbf7` and Engine
`4d35714800b9266b6693a58e1225ecd7e9e45ed7`. Use its setup_env.sh and installed emb 0.8.0
executable; do not substitute a random SDK for an AOT build. Argo's sibling Veloce
integration requires the core/native packages from pubspec.yaml; the host namespace
contract has been exercised with Veloce `06dd1016b6a54d5b948d67a97f5c0ea0e07149c2`.
Keep dependency revisions and local patches with deployment build records.

Cargo uses the checked-in lockfile. The crate declares Rust 1.89+ and edition 2024;
the installed reference toolchain is Rust 1.100.1. D-Bus uses zbus 6.5.0 with Tokio. The Android Auto identity reader uses rustls-pki-types. Both receiver lockfiles
select kstring 2.0.2 for compatibility with Rust 1.89. Native development needs CMake 3.20+,
Ninja, C++20, pkg-config, IHS headers/library, GBM/EGL/Vulkan and GStreamer development
libraries. Hardware daemon builds select `linux-usb,linux-media`. Required runtime
media plugins include H.264 decoding and PipeWire audio output.

On Debian/Ubuntu, provisioning is an explicit administrator action. Typical packages
include build-essential, pkg-config, cmake, ninja-build, openssl, libssl-dev, usbutils,
libudev-dev, libdbus-1-dev, libgbm-dev, libegl-dev, libvulkan-dev,
libgstreamer1.0-dev, libgstreamer-plugins-base1.0-dev, gstreamer1.0-tools,
gstreamer1.0-plugins-base/good/bad, gstreamer1.0-libav, gstreamer1.0-pipewire,
pipewire and wireplumber. Wireless also needs BlueZ, NetworkManager, iw, nftables
and polkit. Inspect installed packages before provisioning; ordinary builds do not
install software or restart services. [Rust toolchain installation](https://sh.rustup.rs)
is separate from an Argo build.

<a id="ihs-base-and-local-patch"></a>

## Building IHS for development

The public development build uses IHS v3.1.0 with the Flutter 3.50.1 x86_64
release Engine SDK. For the older bench runtime, set `IHS_TAG=v3.0.0` before
running the same recipe. Both use the full-frame EGL blit patch. Only v3.0.0
needs the sampler backport. The Standard 3 release build keeps its own pins
under `tool/release/`. [Upstream IHS v3.1.0](https://github.com/toyota-connected/ivi-homescreen/releases/tag/v3.1.0)

Use an empty source directory and a dedicated build directory and prefix for
each version. Point `ENGINE_SDK` at the extracted release SDK containing
`include/flutter_embedder.h` and `lib/libflutter_engine.so`.

```bash
set -euo pipefail
: "${ARGO:?Set the absolute Argo checkout path}"
: "${ENGINE_SDK:?Set the Flutter 3.50.1 x86_64 release engine SDK path}"
IHS_TAG="${IHS_TAG:-v3.1.0}"
case "$IHS_TAG" in
  v3.1.0) ihs_commit=090a1344e0f2e3234ed047687b8f53f6dd17c74c ;;
  v3.0.0) ihs_commit=05fb91a0d0e09cd0fb099299dcf2202e1a4d21e4 ;;
  *) echo "Unsupported IHS tag: $IHS_TAG" >&2; exit 1 ;;
esac
IHS_SOURCE="${IHS_SOURCE:-$HOME/dev/ivi-homescreen-${IHS_TAG#v}}"
IHS_BUILD="${IHS_BUILD:-$HOME/dev/ivi-build-${IHS_TAG#v}}"
export IHS_PREFIX="${IHS_PREFIX:-$IHS_BUILD/usr/local}"

git clone --branch "$IHS_TAG" --recurse-submodules \
  https://github.com/toyota-connected/ivi-homescreen.git "$IHS_SOURCE"
test "$(git -C "$IHS_SOURCE" rev-parse HEAD)" = "$ihs_commit"
if [[ $IHS_TAG == v3.0.0 ]]; then
  git -C "$IHS_SOURCE" apply "$ARGO/tool/projection/patches/ihs-3.0.0-gl-sampler.patch"
fi
git -C "$IHS_SOURCE" apply "$ARGO/tool/projection/patches/ihs-full-frame-blit.patch"
echo "e0a9fa7b06957842c18e874ff9da293d6a6f181bf8c8b9c8a7608b12ca4e4596  $ENGINE_SDK/include/flutter_embedder.h" | sha256sum --check
echo "e6f08bfd68e731f7da2494aa825a961fc1cab006c635f79069299d77c9f86807  $ENGINE_SDK/lib/libflutter_engine.so" | sha256sum --check
cp "$ENGINE_SDK/include/flutter_embedder.h" \
  "$IHS_SOURCE/third_party/flutter/shell/platform/embedder/embedder.h"
cmake -S "$IHS_SOURCE" -B "$IHS_BUILD/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$IHS_PREFIX" \
  -DBUILD_COMPOSITOR=ON -DBUILD_HUD=OFF \
  -DBUILD_BACKEND_WAYLAND_EGL=ON -DBUILD_BACKEND_WAYLAND_VULKAN=OFF \
  -DENABLE_XDG_CLIENT=ON -DENABLE_AGL_SHELL_CLIENT=OFF \
  -DENABLE_IVI_SHELL_CLIENT=OFF -DENABLE_SIMPLE_SHELL_CLIENT=OFF
cmake --build "$IHS_BUILD/build" --parallel 4
cmake --install "$IHS_BUILD/build"
for component in projection camera; do
  cmake -S "$ARGO/native/$component/argo-$component-view" -B "$IHS_BUILD/$component" \
    -G Ninja -DCMAKE_BUILD_TYPE=Release
  cmake --build "$IHS_BUILD/$component" --parallel 4
  ctest --test-dir "$IHS_BUILD/$component" --output-on-failure
done
```

IHS v3.1.0 includes the Wayland EGL fix that clears a stale sampler on texture unit 0 before drawing a view. Its GLES3 tests verify the output pixels on single and batched draws. [Upstream IHS fix](https://github.com/toyota-connected/ivi-homescreen/commit/52ac349bc318efb2fa23b4ffa57ec4d763e7f404)

The v3.1.0 `platform_view.h` has SHA-256
`774d34ef4604aabab08d4b4d7d008fef9930a8134d00297f519b15ebec7de6a8`
and the shared-library ABI is 1.23. Keep the new shell, shared library and
rebuilt adapters together. The upstream Wayland EGL backend retires sampled
buffers through presentation feedback and `OnScanoutRelease`
([upstream change](https://github.com/toyota-connected/ivi-homescreen/commit/c1236bf4)).
Startup, runtime display updates and window metrics share `kPrimaryDisplayId`
([upstream change](https://github.com/toyota-connected/ivi-homescreen/commit/c666fcf2)).
The old eventfd and display-ID patches only apply to the older IHS checkout.

The projection adapter prefers linear DMA-BUF imports. Its SOFTWARE_SHM fallback
uses the host's view-sized slots, copies with DMA-BUF CPU write synchronization
and waits for slot release before reuse. The `projection_shm_buffers` test uses
memory-backed stand-ins for both buffers and release fences. Actual GPU and
compositor presentation still require a graphical-session test.

## Daemon build and safe staging

Define the reference paths from [setup](../../docs/setup.md#reference-layout-and-dependencies).
Build only the daemon for Rust-only changes:

```bash
cd "$ARGO"
cargo fmt --manifest-path native/projection/Cargo.toml --check
cargo test --locked --offline --manifest-path native/projection/Cargo.toml --features linux-usb,linux-media
cargo clippy --locked --offline --manifest-path native/projection/Cargo.toml --all-targets --features linux-usb,linux-media -- -D warnings
cargo build --locked --offline --release --manifest-path native/projection/Cargo.toml --features linux-usb,linux-media
```

Offline builds require cached locked dependencies. Resolve missing dependencies
explicitly without updating the lockfile; do not silently upgrade the toolchain.
Tests use OpenSSL for isolated memory-TLS fixtures, not production identity provisioning.

Choose an existing compatible IPC v10 bundle and a **new, nonexistent** destination.
ARGO_BASE_BUNDLE and ARGO_RELEASE below are shell recipe variables, not application
configuration options.
The working source bundle may remain running because its files are only read:

```bash
set -euo pipefail
: "${ARGO_BASE_BUNDLE:?Set an existing compatible IPC v10 release directory}"
: "${ARGO_RELEASE:?Set a new absolute release directory}"
test -d "$ARGO_BASE_BUNDLE"
test ! -e "$ARGO_RELEASE"
cp -a "$ARGO_BASE_BUNDLE" "$ARGO_RELEASE"
install -m 755 "$ARGO/native/projection/target/release/argo-projectiond" "$ARGO_RELEASE/bin/argo-projectiond"
install -m 755 "$ARGO/native/projection/target/release/argo-airplay-audio" "$ARGO_RELEASE/bin/argo-airplay-audio"
install -m 755 "$ARGO/tool/connectivity/run-release.sh" "$ARGO_RELEASE/run-release.sh"
install -m 644 "$ARGO/tool/deployment/ihs-prefix.sh" "$ARGO_RELEASE/ihs-prefix.sh"
export ARGO_WIRELESS_BUNDLE="$ARGO_RELEASE"
```

Run the recipe in Bash with `set -euo pipefail` so any failed check stops staging.
Verify unchanged application/native asset hashes against the source bundle. Replace
the **new directory's** copied build manifest with the source revision, IPC version,
toolchain/features, dependency/asset hashes and validation scope for this build.
Keep the previous bundle as rollback. Stop the previous processes before selecting
the new bundle through the [shared launch workflow](../../docs/setup.md#graphical-session-deployment).
No Engine, IHS, Flutter application or native-view rebuild is needed for this path.

For application changes within IPC10, build a new application with `emb` and copy only
unchanged compatible IPC10 native assets from the preserved bundle. For migration from IPC6 use the native-view build recipe below. Do not copy the old
`libapp.so` or Flutter assets over the new build:

```bash
set -euo pipefail
: "${ARGO_BASE_BUNDLE:?Set the preserved native-compatible release}"
: "${ARGO_RELEASE:?Set a new nonexistent release directory}"
test ! -e "$ARGO_RELEASE"
emb bundle --app-path "$ARGO" --workspace "$FLUTTER_WORKSPACE" \
  --arch x86_64 --mode release --build --output "$ARGO_RELEASE"
for argo_library in libargo_projection_view.so libveloce_lua_native.so libsqlite3.so; do
  cp -a "$ARGO_BASE_BUNDLE/lib/$argo_library" "$ARGO_RELEASE/lib/$argo_library"
done
install -d "$ARGO_RELEASE/bin"
install -m 755 "$ARGO/native/projection/target/release/argo-projectiond" "$ARGO_RELEASE/bin/argo-projectiond"
install -m 755 "$ARGO/native/projection/target/release/argo-airplay-audio" "$ARGO_RELEASE/bin/argo-airplay-audio"
install -m 755 "$ARGO/tool/connectivity/run-release.sh" "$ARGO_RELEASE/run-release.sh"
install -m 644 "$ARGO/tool/deployment/ihs-prefix.sh" "$ARGO_RELEASE/ihs-prefix.sh"
```

Use the installed `emb` path from the next section. Verify the unchanged Engine,
IHS/native-view and Lua/SQLite asset hashes against the source manifest. IPC7 through IPC10 require a native view with the ARVW creation contract: do not reuse
an IPC6 native-view library. Engine, IHS and Lua/SQLite may be reused when their
recorded requirements match. The native video socket framing itself is unchanged.

## Build the native view and Argo bundle

This builds the normal x86_64 Linux application with basic camera, wired and
wireless projection. Start with the matched IHS and adapters from the
[IHS 3 build](#building-ihs-for-development) and a new bundle directory.
Use the workspace's emb 0.8.0 executable and the SDK selected by its setup script.

```bash
set -euo pipefail
: "${ARGO:?Set the Argo checkout path}"
: "${FLUTTER_WORKSPACE:?Set the matched Flutter workspace}"
: "${IHS_PREFIX:?Set the installed IHS 3 prefix}"
: "${IHS_BUILD:?Set the IHS build directory containing projection/ and camera/}"
: "${ARGO_RELEASE:?Set a new absolute bundle directory}"
test ! -e "$ARGO_RELEASE"
source "$FLUTTER_WORKSPACE/setup_env.sh"
export PATH="$FLUTTER_WORKSPACE/.local/state/Dart/install/bin:$HOME/.cargo/bin:$PATH"
unset PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR
cd "$ARGO"
flutter pub get --enforce-lockfile
flutter build linux --release --no-pub
emb bundle --app-path "$ARGO" --workspace "$FLUTTER_WORKSPACE" \
  --arch x86_64 --mode release --build --output "$ARGO_RELEASE"
for library in libsqlite3.so libveloce_lua_native.so; do
  install -m 755 "build/linux/x64/release/bundle/lib/$library" "$ARGO_RELEASE/lib/$library"
done
export CARGO_TARGET_DIR="$ARGO/build/native-rust-1.100.1"
for component in camera carplay projection; do
  cargo build --release --locked --all-features --manifest-path "native/$component/Cargo.toml"
done
install -d "$ARGO_RELEASE/bin"
for executable in argo-camerad argo-projectiond argo-carplayd argo-carplayctl; do
  install -m 755 "$CARGO_TARGET_DIR/release/$executable" "$ARGO_RELEASE/bin/"
done
for component in projection camera; do
  install -m 755 "$IHS_BUILD/$component/libargo_${component}_view.so" "$ARGO_RELEASE/lib/"
done
install -m 755 "$ARGO/tool/connectivity/run-release.sh" "$ARGO_RELEASE/run-release.sh"
install -m 644 "$ARGO/tool/deployment/ihs-prefix.sh" "$ARGO_RELEASE/ihs-prefix.sh"
python3 tool/deployment/record-build.py bundle "$ARGO_RELEASE" \
  --ihs-prefix "$IHS_PREFIX" --projection-media-contract 1 --carplay-wired
```

Use the [deployment selector](../../docs/setup.md#graphical-session-deployment)
to validate and stage the recorded bundle. Keep each release's Flutter AOT
image and engine together.

## Identity and USB permissions

Use existing external daemon identity files. The [configuration contract](../../docs/configuration.md#projection)
requires PEM certificates and a PKCS#8 `BEGIN PRIVATE KEY` PEM. For a provisioned
X.509 v1 head-unit certificate, the daemon uses OpenSSL to read the leaf public
key and checks it against the TLS signer before offering the original certificate
to the phone. No credentials or
phone-accepted self-signed generation workflow are supplied here. Wireless TLS
signature verification is distinct from the legacy USB certificate policy.

USB access must cover the phone's normal VID/PID and Google AOAP accessory IDs.
Discover the normal IDs with `lsusb`; do not grant blanket USB access. An administrator
can install narrowly scoped udev rules using mode 0660 and seat uaccess or an appropriate
local group. Reloading rules and group changes are explicit provisioning actions;
replug/logout may be required. A VM must forward both normal and accessory identities.
Do not run Argo or the daemon as root.

## Phone-independent native renderer diagnostic

From the Argo root with the reference workspace available:

```bash
cd "$ARGO"
tool/projection/run_renderer_test.sh
```

With no bundle argument the script builds a dedicated app/view bundle. To inspect
an already staged release without rebuilding, pass its absolute path:

```bash
RENDER_BUNDLE=$(readlink -f "$HOME/.config/project-argo/current-release")
tool/projection/run_renderer_test.sh "$RENDER_BUNDLE"
```

Both forms select videotestsrc, disable real
backends and isolate inherited credentials, integrations and sockets. It writes
`/tmp/argo-renderer-test.log`. Run it only when renderer validation is needed; it is
not the LIVE AA launch command and does not validate wireless/TLS/audio.

### Flutter/IHS composition contract

Projection uses PlatformViewLayer with a stable native view ID, never Flutter
TextureLayer/AndroidView composition. GStreamer decodes/converts H.264 and exports
fresh linear RGB DMA-BUF allocations after checking the host's format/modifier and
EGL/Vulkan device capabilities. This is not zero-copy decoding. SHM requires a real
host-provided buffer; merely advertising SHM is insufficient. Source and destination
sizes are independent, and output renegotiation is supported.

### Gesture ownership and daemon logging

Input uses the single ProjectionView mapped Listener. Native controller dispatch is
a no-op. Ownership loss, resize and session replacement cancel retained gestures.
ARGO_PROJECTION_LOG_LEVEL controls bounded diagnostic detail without dumping media
or credentials. Renderer and daemon logs are separate.

### Fullscreen presentation geometry

```bash
cd "$ARGO"
RENDER_BUNDLE=$(readlink -f "$HOME/.config/project-argo/current-release")
IHS_LOG_LEVEL=debug ARGO_PROJECTION_GEOMETRY_DIAGNOSTICS=1 \
  ARGO_PROJECTION_RENDER_PATTERN=circular \
  tool/projection/run_renderer_test.sh "$RENDER_BUNDLE"
```

The supported diagnostic patterns are `smpte` (default), `checkers-1` (single-source-
pixel detail), `circular` (curves/diagonals) and `ball` (motion). Text is overlaid when
the GStreamer `textoverlay` plugin is installed; its absence is logged. Input remains
1280×720/30 with square pixels, independently of fullscreen output dimensions. These
are local test pixels, not a phone connection or evidence of codec fidelity.

Both managed and renderer launchers request supported Wayland fullscreen. Flutter
view metrics and LayoutBuilder allocate the dashboard; they never set a fake DPR.
On the reference Mu at 125% desktop scaling, IHS reports 1638×1229 logical surface
configuration and an actual 2048×1536 framebuffer. Flutter's physical view is divided
by its real DPR for layout; the earlier 16:9 native region measured 2048×1152 physical pixels.
That measurement used the earlier 16:9 viewport. The current View Area extends
to the dock; compare fresh native crop/buffer logs with the measured destination
for its actual scale. The half-logical-pixel
rounding in Wayland configuration is not a separate touch-coordinate conversion.

Opt-in Dart logs report geometry changes, not every frame. Native logs report decoded
BGRx size/stride, submitted GBM frame size, ID and bounded submit counters. Submission
is not proof of presentation. For an independent actual-buffer measurement, capture
a short `WAYLAND_DEBUG=client` renderer run and inspect `create_immed` buffer dimensions,
`xdg_toplevel.configure`, `preferred_scale` and `wp_viewport.set_destination`. Keep raw
traces local and bounded; normal deployment does not enable Wayland packet logging.

The installed IHS importer (`egl_dmabuf_import.cc`) sets GL_LINEAR minification and
magnification. Its Wayland EGL compositor uses linear blitting/texturing. Argo keeps
source-sized native buffers and has no `videoscale` or Dart pixel copy in this path.
Flutter `Image.filterQuality` cannot change PlatformViewLayer filtering. No filtering
or IHS patch is required by the measured fullscreen target; the exact dependency
requirement above remains unchanged.

Compare fine patterns and text at fit size with actual AA, using the existing next-
session 720p/1080p settings. Smooth interpolated source-pixel boundaries indicate
resampling; block/ringing artifacts confined to phone video suggest compression;
misplaced regions, wrong clipping or input offsets indicate composition/mapping.
A screenshot/geometry test alone cannot establish motion quality or zero artifacts.
Use 1080p30 for a controlled comparison with 720p30; 1080p60 is not established on
the reference phone. Changing host control size must not renegotiate any stream.

Open climate over moving diagnostic video and check opacity, dimming and clipping;
close it and confirm the same native ID continues. Toggle the media strip, change
control size, then repeat with AA input and AA Exit → Media → Home. These operations
must not move the primary/dock rectangles or create another native consumer.


## Host metadata and Lua

The optional synthetic host_media resource demonstrates permission-controlled
`argo_host.snapshot()` reads and invalidation events. Its API contract and loading
workflow are in [plugin authoring](../../docs/vehicle-integrations.md#read-only-argo-host-state-v1)
and [the example integration](../vehicle_integrations/README.md#optional-host-media-observer).
Metadata, track changes and navigation must not replace the native view. No raw
media or AA identity is exposed to Lua.

## Technical references

- [IHS platform-view API](https://github.com/toyota-connected/ivi-homescreen/blob/main/shared/include/ihs/platform_view.h).
- [Vulkan DRM device properties](https://docs.vulkan.org/refpages/latest/refpages/source/VkPhysicalDeviceDrmPropertiesEXT.html).
- [rustls 0.23.46](https://docs.rs/rustls/0.23.46/rustls/).
- [LIVI](https://github.com/f-io/LIVI); pinned wireless references are in the [wireless guide](../../docs/wireless.md#protocol-references).
- [AA media channels](https://github.com/mrmees/open-android-auto/blob/main/docs/channels/media.md),
  [battery](https://github.com/mrmees/open-android-auto/blob/main/oaa/control/BatteryStatusMessage.proto),
  [discovery](https://github.com/mrmees/open-android-auto/blob/main/oaa/control/ServiceDiscoveryRequestMessage.proto),
  [media metadata](https://github.com/mrmees/open-android-auto/blob/main/oaa/media/MediaPlaybackMetadataMessage.proto),
  [playback status](https://github.com/mrmees/open-android-auto/blob/main/oaa/media/MediaPlaybackStatusMessage.proto).
- [Video focus request](https://github.com/f1xpl/aasdk/blob/master/aasdk_proto/VideoFocusRequestMessage.proto) and
  [focus mode](https://github.com/f1xpl/aasdk/blob/master/aasdk_proto/VideoFocusModeEnum.proto).

## Negotiated View Area native contract

IPC7 introduced eight u16 configuration values, retained through IPC10: View Area then Safe Area, each in
left/top/right/bottom order. The native platform view receives a 20-byte big-endian
creation payload: `ARVW`, u32 version 1, then six u16 values for encoded width,
height, left, top, right and bottom crop. The matched bundle manifest records
`native_view_contract: 1`. Creation parameters are immutable for a session; a new
session creates its own view. Decoded dimensions must agree with the frozen encoded
tier. A mismatch rejects the frame with a bounded diagnostic.

The native row copy retains the original decoded stride and copies only negotiated
content into the existing GBM/SHM buffer. IHS composition and linear filtering are
unchanged. Native logs expose encoded/crop values and submitted buffer dimensions;
Dart geometry logs expose cropped source size, destination and real DPR. CTest's
`view_area_copy` covers padded source rows and rejected geometry; physical phone
layout, map-under-overlay behavior and touch alignment still require a live check.

Protocol reference: [LIVI ServiceDiscoveryBuilder](https://github.com/f-io/LIVI/blob/5937a057584449f22a0f1ac3ef28b546c3989cbf/src/main/services/projection/driver/aa/stack/session/ServiceDiscoveryBuilder.ts)
and its media UiConfig/Insets schemas at revision
`5937a057584449f22a0f1ac3ef28b546c3989cbf`. VideoConfiguration field 11 contains
UiConfig: margins 1, content insets 2, stable content insets 3. Insets use
**top, bottom, left, right** fields 1–4. Argo implements the wire contract
independently; no LIVI code or credentials are included.

## IPC10 media metadata and navigation

Application and daemon both use IPC10. IPC9 clients reject the new command-mask bits. ARVW v1 and the native media socket retain
their existing framing. Metadata kind 11 carries the session snapshot. After the
optional artwork cache reference come the optional playlist string, shuffle,
repeat and repeat-one bytes (0 unknown, 1 false, 2 true), then a presence byte
for the optional rating (signed i32 bit pattern in a u32).

The next field is a big-endian **u16** command mask. The input channel can
publish this mask before the first track update.

| Bit | Action | Button index in kind 24 |
|---:|---|---:|
| 0 | Previous | 9 |
| 1 | Play | 13 |
| 2 | Pause | 14 |
| 3 | Next | 8 |
| 4 | Play/pause | 7 |
| 5 | Open navigation | 15 |
| 6 | Open phone media | 16 |
| 7 | Rewind | 18 |
| 8 | Fast forward | 19 |
| 9 | Zoom in (Android key 168) | 20 |
| 10 | Zoom out (Android key 169) | 21 |

The remaining byte identifies navigation state. Values 0 (inactive) and 2
(rerouting) end the payload. Value 1 (active) carries four optional strings
in order, instruction, road, destination and ETA, followed by optional distance
to the next maneuver in meters (u32). Each optional field starts with a 0/1
presence byte. Android Auto channel 11 advertises text navigation. After its
open acknowledgement, Argo sends an empty cluster-start signal (0x8001).
Phone status (0x8003) selects the active, inactive or rerouting state.
Graceful shutdown sends cluster-stop (0x8002). Closing the channel or ending the
session clears route text. The
[cluster lifecycle trace](https://github.com/mrmees/open-android-auto/blob/61eab61c5f9968154ff1a80faa8c0a427b208479/docs/channels/nav.md#instrument-cluster-1)
records signal directions. Legacy turns and modern state/position fields follow
[the LIVI 10.5.0 navigation schema](https://github.com/f-io/LIVI/blob/748ec9420b719e5949b0d36a78d3f812738612e5/native/crates/livi-aa-proto/proto/navigation.proto).

Button kind 24 carries the session string, button index and pressed byte.
Media keys use the selected provider. Phone app shortcuts require the active,
visible projection input owner on Home. CarPlay uses its own control channel
and HID guidance command, documented in [CarPlay](../../docs/carplay.md#display-appearance-and-guidance-button).
