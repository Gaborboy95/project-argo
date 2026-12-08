# Configuration reference

## Vehicle identity

In the `values` object of `~/.config/project-argo/settings.json`, set
`"vehicle.model": "My car"` to change the model shown on Vehicle and Service
Mode. An optional `vehicle.profile` selects an installed integration at startup.
An explicit `ARGO_VEHICLE_PROFILE` takes precedence. An empty model uses the
profile’s display name. Argo also honours `XDG_CONFIG_HOME` and `ARGO_SETTINGS_FILE`.

## Environment variables

These are runtime process environment
options, including release/AOT builds, not `--dart-define` settings. All are
optional unless a prerequisite below makes them required. App selections are
read at bootstrap and require restart; native options are read at library/view
creation; daemon options are read at startup. No environment hot reload exists.
Path examples use shell expansion; putting `$HOME` literally into JSON or an IDE
configuration does not necessarily expand it.

Exports affect only that shell and subsequently launched children. Exporting a
certificate or socket in terminal 1 does not configure terminal 2 or an already
running process. Use the same socket paths in both launch terminals. Identity paths belong only
to the daemon; explicitly unset both identity variables when starting Argo.

## Application and test helper

| Variable | Default / accepted values | Reader, timing, prerequisites and safe example |
|---|---|---|
| `ARGO_MODE` | `production`; `production`, `simulation` (trimmed, case-insensitive) | App bootstrap; simulation replaces CAN input with read-only in-memory input, not all host backends. Example `simulation` with power/audio explicitly disabled. |
| `ARGO_VEHICLE_PROFILE` | `generic`; registered profile ID | App bootstrap; external ID requires valid discovered bundle. Example `generic`. Unknown selection fails. |
| `ARGO_VEHICLE_INTEGRATIONS_DIR` | Unset: no external discovery | App bootstrap; absolute existing parent directory of bundles. Example `$HOME/.local/share/project-argo/vehicles`. |
| `ARGO_SIMULATION_SCENARIO` | Unset/blank: no scenario | App bootstrap, only in simulation; readable scenario JSON. Example `$HOME/dev/argo/tool/simulation/veloce_can_decoder.json`. |
| `ARGO_SETTINGS_FILE` | Per-user `project-argo/settings.json` | App bootstrap; optional file path, writable parent needed for saves. Example `$HOME/.config/project-argo/development.json`. |
| `ARGO_AUDIO_BACKEND` | `disabled`; `disabled`, `pipewire` | App bootstrap; Linux, running PipeWire/WirePlumber and `wpctl` for real control. Safe example `disabled`. |
| `ARGO_HOST_POWER_BACKEND` | `disabled`; `disabled`, `linux-systemd` | App bootstrap; Linux/systemctl and host authorization for suspend/poweroff. Safe example `disabled`. Real operations require deliberate opt-in. |
| `ARGO_FAKE_SYSTEMCTL_LOG` | `/tmp/argo-systemctl.log`; file path | Only `tool/host_power/fake-systemctl`, each invocation. Not a production setting. Example `/tmp/argo-power-check.log`; fake must be installed ahead of systemctl in PATH. |

Settings default base: Linux `XDG_CONFIG_HOME` or `$HOME/.config`; Windows
`APPDATA` then `LOCALAPPDATA`; macOS `$HOME/Library/Application Support`.
The runtime native integrations are not all supported merely because a settings
path exists on an OS.

## CarPlay development diagnostics

`ARGO_CARPLAY_DIAGNOSTICS=1` enables a read-only LIVI Link card on Linux;
unset/`0` leaves it absent. Managed bundles containing `carplay_control=1` enable
it by default unless explicitly disabled. The separate daemon uses the desktop
user's `$XDG_RUNTIME_DIR/project-argo/carplay.sock`. Wired-capable releases also
accept enabled receiver, display and audio settings in `carplay.json`. Releases
with `carplay_file_mfi: 1` also accept `mfi_identity_dir`, an absolute path to
the receiver's external MFi identity directory. Omitting it selects LIVI Link.
The receiver reads the pair at process startup. See [file-backed CarPlay authentication](carplay.md#file-backed-carplay-authentication)
and [supervised receiver configuration](carplay.md#supervised-wired-development-mode). Receiver
configuration remains separate from the shared Devices phone catalog. Devices
owns adding, selecting, connecting, disconnecting and forgetting phones.
`ARGO_LIVI_LINK_ADDRESS` is a trusted foreground CLI/daemon IPv4 diagnostic
override only; the default re-discovers `livi-link.local` for every transaction.
It is not a Flutter setting or managed environment option. See
[configuration bounds, timing and limitations](carplay.md).

## Projection

| Variable | Default / accepted values | Reader, timing, prerequisites and safe example |
|---|---|---|
| `ARGO_PROJECTION_BACKEND` | `disabled`; `disabled`, `android-auto` | App bootstrap; native view also checks test conflicts. AA requires Linux, a configured daemon and IHS for display; only the daemon loads identity. Example `disabled`. No wireless/test backend value. |
| `ARGO_PROJECTION_RENDER_TEST` | Unset or `0`: off; exactly `1`: on | App bootstrap and native view/factory; other values rejected by Dart. Requires disabled projection backend, native library/IHS/videotestsrc. Example `1` via launcher. No phone/daemon/credentials needed. |
| `ARGO_PROJECTION_GEOMETRY_DIAGNOSTICS` | Off; exactly `1` enables | App bootstrap; logs geometry changes, not frames. Example `1` for measured comparison. Other values leave it off. |
| `ARGO_PROJECTION_VIEW_LIBRARY` | `libargo_projection_view.so` | Dart registry loader at bootstrap when AA/test selected; dynamic library path. Example `$HOME/dev/infotainment/bundle/argo-render-test/lib/libargo_projection_view.so`. Matching IHS ABI required. |
| `ARGO_ANDROID_AUTO_HEVC` | `0` | Daemon startup: `1` offers H.265 alongside H.264 after parser/decoder preflight. Requires the matching HEVC-capable native view. Phone selects the codec; restart the daemon to change the offer. |
| `ARGO_ANDROID_AUTO_PROTOCOL_VERSION` | `1.1` | Daemon startup: explicitly supports `1.1` or experimental `1.7` wire negotiation. This is not the phone app or AndroidX Car App version. Negotiated response is logged; no implicit downgrade/retry with another version. |
| `ARGO_PROJECTION_DRM_RENDER_NODE` | Native EGL/Vulkan device discovery | Native view allocator setup; optional DRM render-node path. Use a locally verified node; leave unset for safe default discovery, never assume renderD128 on every host. Renderer launcher preserves explicit override. |
| `ARGO_PROJECTION_SOCKET` | Explicit path, otherwise `$XDG_RUNTIME_DIR/argo/projection.sock`, otherwise `/run/argo/projection.sock` | Same resolution in app and daemon at startup. Example `$XDG_RUNTIME_DIR/argo/projection.sock`. Explicit empty, relative, surrounding-whitespace, NUL or ≥108-byte Unix paths are rejected. New daemon-owned parent directories are private; live sockets are never automatically deleted. |
| `ARGO_PROJECTION_MEDIA_SOCKET` | Explicit path, otherwise `$XDG_RUNTIME_DIR/argo/projection-video.sock`, otherwise `/run/argo/projection-video.sock` | Same resolution in daemon and native view; same explicit-path validation as control. Ignored by renderer-test source. Example `$XDG_RUNTIME_DIR/argo/projection-video.sock`. |
| `ARGO_ANDROID_AUTO_CERT_FILE` | No default | **Daemon only**, startup validation and session TLS loading; external readable PEM certificate, e.g. `$HOME/.config/project-argo/android-auto/argo.crt`. Missing/invalid identity is reported through control readiness without disabling the rest of Argo. Restart daemon after correcting files. |
| `ARGO_ANDROID_AUTO_KEY_FILE` | No default | **Daemon only**; unencrypted PKCS#8 PEM with `BEGIN PRIVATE KEY` / `END PRIVATE KEY` markers (not a PKCS#1 `RSA PRIVATE KEY` file), e.g. `$HOME/.config/project-argo/android-auto/argo.key`. Keep permissions restricted and files outside repository/plugin/settings directories. Dart ignores inherited identity variables and never opens/parses/transmits keys or identity paths. |
| `ARGO_HOST_STATE_DIAGNOSTICS` | Off; exactly `1` enables | Argo/Veloce startup; forwards DEBUG logs from explicitly loaded host-read-capable resources, newest line at most every 3 seconds, truncated/quoted. May contain track/device text; development-only opt-in. Example `1` during the synthetic observer check. No CAN dependency. |
| `ARGO_PROJECTION_LOG_LEVEL` | `info`; `error`, `warn`, `info`, `debug`, `trace` | Daemon startup, release supported; invalid value fails startup. Example `debug`. INFO transitions/socket locations; WARN/ERROR failures; DEBUG setup/focus/consumer detail and bounded wireless liveness/cleanup timing; TRACE RX/TX/ping metadata and AA input pointer/phase/action/index/count/epoch timestamp, without touch coordinates or media/credential dumps. Independent of renderer logging. |
| `ARGO_PROJECTION_INPUT_DIAGNOSTICS` | Unset/`0`: off; `1`: on | Runtime-only touch diagnostics in the app journal: raw and delivered contact transitions, first motion and motion counts. No coordinates or phone identifiers. Pair with daemon `trace` logging to follow input through the AA writer. |

Identity must already be available externally. The loader parses certificates and
PKCS#8 key material; its structural readiness check is not certification or a
complete identity-provisioning workflow. Use the working daemon identity rather
than generating replacement keys to troubleshoot transport failures. The current
compatibility loader does not establish a trusted phone certificate chain. Wireless
handshake signatures are checked separately; see [wireless security](wireless.md#security-and-admission).

| Connectivity/launcher variable | Default and application timing |
|---|---|
| `ARGO_WIRELESS_BUNDLE` | Optional absolute staged release directory selected by `tool/connectivity/run-release.sh`; its local fallback is defined in the script. Set explicitly in both terminals for deployment. |
| `IHS_PREFIX` | Matched IHS executable, library and headers. The development build uses `$HOME/dev/ivi-build-3.1.0/usr/local`; older releases can record their own prefix. |

The release launcher fixes control/media socket paths beneath
`$XDG_RUNTIME_DIR/argo-wireless-ipc6/`, defaults host audio to PipeWire (explicit
`ARGO_AUDIO_BACKEND=disabled` is respected), selects production/android-auto, and clears
the renderer-test flag. Direct daemon/app launches instead use the socket resolution
rules in the table. It sets native-view/Lua library and loader paths from the bundle.
It does not read identity into the application or perform pairing/provisioning.

The renderer launcher consumes `FLUTTER_WORKSPACE` (default
`$HOME/dev/infotainment-3.50.1`) and `IHS_PREFIX`. For an existing bundle,
its recorded IHS prefix supplies the default. Local builds default to
`$HOME/dev/ivi-build-3.1.0/usr/local`. It preserves only explicit DRM-node and geometry
options among inherited Argo/Veloce variables, then sets its isolated configuration.
`LD_LIBRARY_PATH`, `PATH`, `XDG_RUNTIME_DIR`, `PKG_CONFIG_PATH`, and the workspace
engine environment also affect loading/builds; they are not Argo feature flags.
The launcher sets `VELOCE_LUA_LIBRARY` and IHS/bundle library search paths.

## Veloce integration

These `VELOCE_*` options are read by **Argo's Dart integration at bootstrap**,
not by a separate Veloce daemon. All are optional.

| Variable | Default / accepted values | Prerequisites and safe development example |
|---|---|---|
| `VELOCE_PLUGIN_DIR` | Explicit path overrides selected bundle's `plugins/`, then per-user `plugins/` fallback | Directory of immediate plugin directories; example `$HOME/.local/share/project-argo/empty-plugins` (create empty directory). Override does not grant privileged bundle provenance. |
| `VELOCE_PLUGIN_STORAGE` | Per-user `storage/` | Directory, not database filename; app appends `plugins.sqlite3`. Writable. Example `$HOME/.local/share/project-argo/dev-plugin-storage`. |
| `VELOCE_LUA_LIBRARY` | Platform loader name: Linux `libveloce_lua_native.so`, Windows `veloce_lua_native.dll` | Matching built native library. Example `$HOME/dev/infotainment/bundle/argo-render-test/lib/libveloce_lua_native.so`. |
| `VELOCE_TRACE_VEHICLE_KEY` | Unset/blank: off; one normalized signal key | Terminal/developer log subscription. Example `engine.rpm` with synthetic input; do not trace private vehicle data in shared logs. |
| `VELOCE_CAN_INPUT` | Unset by default | `socketcan` selects one interface. `socketcan-listen` selects the named read-only interfaces below. |
| `VELOCE_SOCKETCAN_BUSES` | Required for `socketcan-listen` | JSON mapping each logical bus to its physical interface name and current ifindex. See [vehicle integrations](vehicle-integrations.md). |
| `VELOCE_SOCKETCAN_INTERFACE` | `can0`; nonempty interface name under 16 characters, no slash/NUL | Only SocketCAN selection; existing Linux interface. Example `vcan0`. |
| `VELOCE_CAN_BUS` | `comfort`; 1–64 letters/digits/underscore/hyphen | Logical name used by plugin filters, not interface name. Example `comfort`. |
| `VELOCE_CAN_WRITE_ENABLED` | `false`; true: `1/true/yes/on`; false: `0/false/no/off` (case-insensitive) | Only SocketCAN selection; invalid boolean fails. Example `false`. Writes additionally need plugin `can.write` permission/filter/rate grants. Simulation always disables writes. |

Per-user Veloce base is `project-argo/veloce` under Linux `XDG_DATA_HOME` or
`$HOME/.local/share`, Windows `LOCALAPPDATA`, or macOS Application Support.
Missing required user-directory resolution fails startup. Optional path overrides
are trimmed and made absolute relative to the working directory; use absolute
paths to avoid ambiguity. Vehicle integration discovery specifically requires
an absolute path.

## Typed saved settings

The JSON document has `schemaVersion: 1` and a `values` object keyed below.
`SettingsService` validates typed values, falls back on malformed values, preserves
unknown fields and serializes writes. Corrupt documents are preserved when
possible. Edit with the application stopped; external edits are not watched.
The service's `set`/`reset` is the supported in-app change path.

| Key | Type, default and accepted values | Effect |
|---|---|---|
| `app.navigation.lastModule` | String `home`, nonempty | Last selection; shell resolves registered modules and falls back for unavailable IDs. |
| `connectivity.autoConnectPhone` | Boolean `true` | Settings → Devices: one startup reconnect request for the selected, identified Android Auto or CarPlay phone; disabling cancels the pending request for this run. |
| `connectivity.selectedDevice` | String `""`, bounded device identity | Selected physical phone in Devices; shared by Android Auto and CarPlay. Empty means no selected device. |
| `connectivity.deviceInventory` | String `"[]"`, bounded JSON catalog | Remembered phone names, Bluetooth addresses, connection types and confirmed projection identity bindings. It contains no pairing credentials, media or Wi-Fi secrets. |
| `audio.master.volume` | Number `0.5`, 0..1 | Requested master volume; real backend applies supported operation. |
| `audio.startup.maxVolume` | Number `0.30`, 0..1 | Maximum output volume at startup. Lower levels and mute are preserved. Adjust in Car → Sound. |
| `spotify.resumeOnStartup` | Boolean `false` | Resume the last playing Spotify track or episode with a fade-in when Argo starts. |
| `audio.master.muted` | Boolean `false` | Requested mute. |
| `audio.output.balance` | Number `0`, -1..1 | Saved preference; current wpctl backend cannot apply. |
| `audio.output.fader` | Number `0`, -1..1 | Saved preference; current wpctl backend cannot apply. |
| `audio.equalizer.bassDb`, `audio.equalizer.midDb`, `audio.equalizer.trebleDb` | Each number `0`, -12..12 | Saved EQ preferences; current wpctl backend cannot apply. |
| `audio.output.preferred` | String `""` | Requested stable output `node.name`; empty follows the desktop default. Missing or ambiguous saved outputs leave host controls unavailable while the UI remains usable. Retry the same saved output after reconnecting it or explicitly select another in Sound settings. |
| `projection.display.width` | Integer `1280`, 640..3840 | Validated next-session request; daemon supports only paired sizes below. |
| `projection.display.height` | Integer `720`, 360..2160 | Same; changing preference does not resize a negotiated live stream. |
| `projection.display.dpi` | Integer `160`, 80..640 | Validated next-session request, not desktop DPR. |
| `projection.display.framesPerSecond` | Integer `30`, 30 or 60 | Next-session negotiation request. |
| `projection.androidAuto.mapAppearance` | `vehicle`, `phone`, `day` or `night` | Map lighting source, adjustable during projection. |
| `projection.display.driverSide` | String `left`, `left` or `right` | Next-session negotiation request. |
| `projection.display.viewInset.left`, `.top`, `.right`, `.bottom` | Each integer `0`, 0..1000 | Additional encoded-pixel margins, combined with measured aspect fitting; next connection. |
| `projection.display.safeInset.left`, `.top`, `.right`, `.bottom` | Each integer `0`, 0..1000 | Minimum content-pixel safe insets; bottom also reserves the collapsed floating media slot; next connection. |

The daemon advertises supported resolution **pairs** 800×480, 1280×720 and
1920×1080, 30/60 FPS, DPI 80..640, left/right driver, and fixed audio formats.
Settings scalar bounds remain compatible for width/height, but ProjectionPreferences
and daemon request validation require a catalog pair. Unsupported older stored
pairs recover to 1280×720/30/160/left with a diagnostic and persisted defaults;
invalid scalar values follow SettingsService's existing default recovery.

Settings → **Android Auto** edits these preferences using the
connected daemon's catalog, not a widget-owned mode list. CarPlay has a separate
receiver settings card and native settings store; see [CarPlay](carplay.md).
DPI saves on Enter; menus save on selection. The page separately
shows saved request, daemon-validated next connection, and current session-selected
parameters. Rejections retain the daemon's previous valid configuration. While
the daemon is unavailable, saved values remain visible but editing is disabled;
reset can save defaults locally with an explicit unvalidated notice. Acknowledgement
is not phone acceptance. All negotiation-sensitive changes apply on the **next
phone connection**, without automatic disconnection.

### Central map lighting

In **Android Auto → Map appearance** or **Apple CarPlay → CarPlay map appearance**,
choose **Vehicle lighting** to follow `vehicle.lighting.night_mode`. A vehicle
plugin publishes a boolean and refreshes it at least every three seconds.
With no recent signal Argo sends no day/night update. The phone can retain its
last map mode until another valid update or the next connection.

Choose **Phone default** (iPhone default on CarPlay) to leave map appearance
to the phone, or select **Day** or **Night** to request a fixed mode.
Android Auto applies new day/night values during the session. CarPlay applies
the selected source on the next connection and follows vehicle changes live
from then on. The central map uses the existing projection connection.

### View Area and Safe Area

The encoded video tier stays unchanged, including on a 3:4 portrait display.
Argo measures the actual region inside the host safe area and above the
dock and adds balanced View Area margins so the remaining content fits that aspect
ratio, rounded to even content dimensions where the saved safe minimums permit.
Settings expose additional margins in
encoded pixels. The native view removes only these negotiated margin pixels during
its existing row copy; there is no extra resampling stage. Touch uses the same
remaining content rectangle. Do not use margins to crop arbitrary controls from an
already negotiated picture.

Safe Area is separate: `UiConfig.content_insets` and `stable_content_insets` request
that AA keep important UI clear of the host overlay. Its minimum bottom inset covers
the closed media panel plus its gap above the dock, even when the strip is hidden.
Settings → Projection → Calculate automatically clears manual margin overrides
and uses this measured fit, preserving resolution, FPS and the saved DPI request. The page displays
the available viewport and media clearance in logical pixels; negotiated insets
are converted to source pixels. Maps may render beneath
it; individual phone applications must honor the layout hint for this to work.
Expanded panels remain modal overlays, not new safe-area negotiations.

For Android Auto only, a final View Area taller than it is wide also limits the
effective announced DPI to
`min(saved DPI, clamp(floor(content width × 160 / 730), 80, 640))`. The calculation
uses the final content rectangle after margins and safe-area minimums, not the
encoded tier or host-window width. A 600×720 content area requested at 160 DPI is
therefore announced at 131 DPI. Landscape, square and already-lower DPI requests
stay unchanged; CarPlay is unaffected. This is a runtime next-connection request:
the saved DPI remains available for other layouts and an active session is not
renegotiated.

The 730-dp width is a measured compatibility heuristic from
[Open Headunit's portrait density research](https://github.com/andreknieriem/open-headunit/commit/ec6cb51655fe9b210dfaa707d7ff3c8b1fb9ed39),
independently implemented in Argo, rather than a Google guarantee. The protocol's
80-DPI minimum cannot maintain 730 dp on very narrow content below 365 encoded
pixels; touch behavior there still requires phone/application verification.

Manual values are persisted; measured margins are runtime requests. The first
measured layout and subsequent viewport changes are debounced. The daemon freezes
both areas when a session begins. A phone connected before the first application
layout keeps its prior geometry; reconnect to apply the measured fit. Resizing an
active session aspect-fits its frozen content until the next connection. Media
visibility, panel expansion and Control size do not change the reserved geometry.
Invalid combinations that leave no content are rejected. If resizing would make
saved minimum safe margins impossible within the fitted aspect ratio, Argo retains
those margins and letterboxes the content. Transient non-finite or empty window
measurements are ignored. Renderer-test source stays
1280×720 with no phone-negotiated crop. See [wireless setup](wireless.md).

Native playback reports fixed PCM formats: media 48 kHz/16-bit/stereo;
speech/navigation and system 16 kHz/16-bit/mono. They share the daemon's discovery,
playback and session-metadata descriptor; there are no arbitrary audio-format
controls. Per-stream gain is separate from system master volume. Microphone
selection, mute and native capture ownership are described in [media and audio](media.md).
Selected caps and source descriptors are not observations of decoded video,
physical refresh rate, Flutter DPR, or the host audio device's output format.

Credentials, network secrets and vehicle private data do not belong in this
settings document or plugin storage. There is no completed provisioning UI.

## IPC compatibility and ownership

IPC v10 is incompatible with v1–v9: rebuild/restart both client and daemon together.
Session/video messages include session-scoped presentation revisions; AV stops
are distinct from explicit host-return intent. Hello has no configuration or identity payload. One client owns control for the
lifetime of its connection; a second receives an explicit ownership error and
must reconnect after the first closes. There is no observer takeover or automatic
supervisor. Capabilities/readiness work even with identity missing or invalid.
Validated requests are revisioned, held in daemon memory and frozen when a phone
session starts. An already-started standalone session keeps its selected defaults
when Argo attaches; different saved preferences become pending for its next
connection. The daemon has no user-settings database; restart restores daemon
defaults until Argo sends its saved request. See the [wire contract](architecture.md).


Host media/phone state is live, not a setting. Track, playback and phone state are not persisted in Argo settings. Artwork is an ephemeral private runtime cache; NetworkManager alone retains the
owned AP credential template. Backend DEBUG emits bounded revision-only
metadata diagnostics; packet metadata remains TRACE. The optional host diagnostic
switch only exposes observer DEBUG lines; it does not grant Lua read permission.
Read access requires `argo.host.read.v1`; see [the host API](vehicle-integrations.md#read-only-argo-host-state-v1).
The generic profile does not automatically install the synthetic observer.

## Appearance preferences

Settings → Appearance applies immediately after the existing settings store
successfully saves a change; preferences survive restart. No environment flag or
additional settings file is used.

| Typed key | Default | Accepted persisted value |
|---|---|---|
| `appearance.themeMode` | `dark` | String: `light`, `dark`, `system` |
| `appearance.controlSize` | `1.0` | Number: `1.0` (Standard), `1.15` (Large), `1.3` (Extra large); live host sizing only |
| `appearance.seedColor` | `#005AC1` | Opaque six-digit RGB string `#RRGGBB`; case-insensitive input, normalized uppercase in memory |

Day and night modes use neutral dashboard surfaces. The accent highlights controls
and selections. The UI offers Blue (default), Purple (`#6750A4`), Teal
(`#006A6A`) and Amber (`#895100`). Existing saved accents stay selected.
Malformed stored values produce the existing settings diagnostic and fall back
to the corresponding default. Reset appearance removes only these three overrides;
audio, projection preferences and the selected module remain intact.

“System” follows the brightness preference reported to Flutter, using
MaterialApp's ThemeMode.system. Live desktop brightness-preference propagation through the reference IHS build
is not verified; system mode depends on host forwarding. Manual light/dark selection works
independently. This setting does not control physical display brightness,
headlights, vehicle night mode or Android Auto's day/night mode.
The projection region remains opaque black, including letterboxing. Wallpaper,
shaders and vehicle-driven **host UI** theme selection remain future work.

## Connectivity requests

Settings → Devices saves the selected physical phone in
`connectivity.selectedDevice` and its catalog in `connectivity.deviceInventory`.
Bluetooth controller selection remains in `connectivity.bluetoothAdapter`;
`connectivity.projectionPhone` retains the AA controller-scoped reference and is
migrated to the shared selection when its phone type is known. Settings → Android
Auto saves `connectivity.projectionInterface`. References default to empty.
BlueZ owns bonds and NM owns AP profiles; no
secrets are saved in these preferences. `connectivity.projectionBand` stores
`2.4ghz` or `5ghz` (default `5ghz`); the daemon validates it and uses only permitted
channels in that band, without automatic cross-band fallback. Selection changes during a session apply
on the next connection. Wireless capability is enabled automatically when a selected
managed Wi-Fi interface supports AP mode and a permitted channel in that band.
A card used by another connection is unavailable. If exactly one candidate is viable
and no interface was chosen, it is selected; ambiguity requires selection. Disable
persists for the application connection until explicitly enabled again. Capability detection itself does not connect or start discovery. The separate
saved startup preference can request a connection only to the selected identified
phone. Devices Connect and Disconnect act on the phone, including its projection
and Bluetooth endpoints, rather than offering independent AA/CarPlay actions.
Unknown phones require an Android Auto, CarPlay or Bluetooth type choice. Matching
Bluetooth addresses join controller-scoped entries; aliases never join phones.
Wireless projection uses proven native identities, while a USB projection can be
linked to its saved Bluetooth phone explicitly in Devices.
The former `ARGO_WIRELESS_DEVELOPMENT` flag is no longer read.
See [security, permissions, launch and rollback](wireless.md).

## Bluetooth music and media ownership

Bluetooth music uses the existing connectivity envelope in IPC v10 with an optional `music`
capability/state object, generation-scoped requests and operation acknowledgements.
Use a matched release: an older daemon without this object has no music controller.
There is no new media payload channel or Lua write permission.

`ARGO_PROJECTION_BACKEND=disabled` selects a connectivity-only client on Linux and
disables native projection admission; shared pairing/music remain available. The
normal launcher respects this setting. With `android-auto`, absent/invalid daemon
identity prevents AA startup but does not disable Bluetooth. Music connection
requires an explicit device or Media request. Selected entertainment source and
bounded connection intent remain session-local; startup projection reconnect does
not select music or begin playback.

Administrator-approved firewall interfaces/accounts are stored only in root-owned
`/etc/argo/projection-firewall.json`; the runtime cannot edit the helper or polkit
grant. The per-account A2DP routing opt-in requires logout/login and does not change
Bluetooth roles or codecs. See [Media setup](media.md#setup-and-use) and the
[permission installer](wireless.md#permissions-and-helper-installation).

The shared Bluetooth adapter choice is saved by its hardware address (older `hciN`
choices migrate when that adapter is available). Android pairing, wireless bootstrap
and music admission use that same adapter. Devices groups a phone's endpoints
across controllers; Media retains its profile-specific adapter scope. Other devices
and bonds remain available to the desktop. A missing preferred
adapter does not authorize a fallback. Change adapters while discovery, pairing,
wireless projection and music are idle.


## Microphone selection

`connectivity.microphoneInput` stores a PipeWire source `node.name` (empty by
default, maximum 256 characters). The shared input is selected in Settings → Sound
or Calls. Its absence prevents capture rather than selecting a different input.
Selection changes take effect only without a capture owner. Microphone mute and
Connect calls are runtime actions; opening Devices or the phone's projection
settings does not initiate a call or capture.
The daemon requires `pw-dump`, `pw-cat`, `pw-loopback` and `setpriv` on PATH
(`setpriv` is invoked at `/usr/bin/setpriv`). No microphone environment variable,
AA identity in Flutter, root execution or additional Bluetooth profile is needed.
See [voice routing and limitations](media.md#shared-microphone-and-usb-adc).

## Deployment configuration

Managed deployment uses `$HOME/.config/project-argo/`:

- `current-release`: the atomic shared release symlink; change it with `argoctl select`.
- `previous-release.json`: the previous managed selection used by `argoctl rollback`.
- `deployment.json`: default absolute `ihs_prefix` (older managed releases;
  new manifests may pin their own validated absolute prefix), common `environment` map and default-off
  `connect` booleans (`wireless`, `music`, `calls`) and optional `display` options.
- `daemon.json`: daemon-only identity paths and optional AA wire/codec opt-ins.
- `settings.json`: existing application preferences; release switches never replace it.

`deployment.json` accepts these common environment keys: `ARGO_AUDIO_BACKEND`,
`ARGO_PROJECTION_BACKEND`, `ARGO_PROJECTION_LOG_LEVEL`, `ARGO_HOST_POWER_BACKEND`,
`ARGO_MODE`, `ARGO_VEHICLE_PROFILE`, `ARGO_PROJECTION_GEOMETRY_DIAGNOSTICS` and
`ARGO_PROJECTION_RENDER_TEST`. The renderer test requires the disabled projection
backend and must not be used for normal phone operation. Defaults are production mode, Android Auto,
PipeWire and disabled host power. Use the option values documented above.
Unknown keys are rejected. The launcher strips ambient ARGO, Veloce and dynamic
loader overrides, then supplies matched view/Lua libraries and private runtime
sockets below `$XDG_RUNTIME_DIR/project-argo`. It preserves the graphical-session
Wayland/bus environment and ordinary XDG preference locations.

`daemon.json` accepts `ARGO_ANDROID_AUTO_CERT_FILE`, `ARGO_ANDROID_AUTO_KEY_FILE`,
`ARGO_ANDROID_AUTO_HEVC` and `ARGO_ANDROID_AUTO_PROTOCOL_VERSION`. It starts empty;
AA requires configured external identity, while Bluetooth does not. The `identity`
command writes only external paths into this private file. Never add identity to
common environment settings, the user manager environment, bundles or application
preferences. `daemon.json` is loaded exclusively when executing the daemon.

All deployment option changes take effect on the next corresponding process start;
they do not mutate a live session. The CLI retains the legacy `autoconnect
wireless|music|calls on|off` options for older clients. The current composed
application gives connection ownership to DeviceConnectionService, so these
options do not independently launch another phone or protocol.

Settings → Devices → **Reconnect selected phone at startup** defaults to **on**.
One bounded 90-second startup window waits for the selected, identified phone and
its required receiver/controller readiness. An AA phone requires its paired
Bluetooth endpoint and enabled, available wireless controller. An iPhone requires
the enabled CarPlay receiver. Unknown, unselected or unavailable phones do not
authorize a fallback to another phone, protocol or Bluetooth music. The request is
consumed before sending, and already established sessions are retained.

Manual device actions cancel pending startup intent. Disconnect stops that phone's
projection and every Bluetooth endpoint belonging to its row; it does not
disconnect unrelated devices. Forget also removes its bonds and remembered
identity. Switching phones waits for confirmed cleanup before connecting the
replacement, and a cleanup failure prevents that replacement. Turning startup
reconnect on again does not rearm the current run. Manual Connect remains available
when it is off. AA Exit changes presentation only; Media source selection and Calls
retain their existing audio/microphone ownership.

CarPlay service startup and Enable CarPlay are passive. Its separate retry option
applies after an interrupted connection requested for the selected phone; it does
not initiate a second startup connection. Changing its connection method stops
the receiver; connect the phone again from Devices when ready.

### Managed display configuration

The default is `"display": {"fullscreen": true}`. IHS requests fullscreen from
Wayland; the compositor supplies the surface size and output scale. Argo does not
force a resolution, display index or pixel ratio. For a development window, merge
`"display": {"fullscreen": false, "width": 960, "height": 720}` into
`deployment.json`; dimensions are required positive integers. Optional
`"output_index": 0` selects an IHS output index when explicitly configured.
Changing these options requires an app restart. Application control size remains
independent of window size and desktop scaling.

`ARGO_PROJECTION_GEOMETRY_DIAGNOSTICS=1` logs source size, fitted logical/physical
rectangles, view DPR and Flutter physical size only when they change. During startup, IHS may
publish view metrics before Flutter's display list; an empty list is reported
without guessing display identity. Native target verification
uses the IHS/Wayland diagnostics in the [renderer guide](../tool/projection/README.md#fullscreen-presentation-geometry).

## Legacy manual camera

This section applies only to `camera_contract=1` paired releases.

`camera.rear` stores only the selected stable capture identity (`by-id:`,
`by-path:` or physical `sysfs:` reference); default empty means unassigned.
Assignment is explicit in Apps → Camera. Device nodes and all live frame/stream
state are runtime-only. No camera pipeline strings, shell commands, reverse
activation flags or implicit first-device selection are supported.

CameraService uses `ARGO_WIRELESS_BUNDLE` as the existing shared release selector,
requiring both camera assets and `camera_contract=1` in the manifest. Missing
camera assets leave the rest of the app usable. No new environment opt-in or
systemd camera unit is needed. Runtime sockets are private under XDG_RUNTIME_DIR;
see [camera configuration and ownership](../tool/camera/README.md).

## Automatic camera presentation and normalized overlays

External mode enables reverse and low-speed PDC presentation when fresh authorized
normalized signals exist. `ARGO_CAMERA_AUTOMATIC=0` disables automatic navigation;
manual views and fresh calibrated overlays remain available.
`ARGO_CAMERA_INDICATOR_VIEWS=1` enables optional side views. The parking speed
threshold is `ARGO_CAMERA_PARKING_MAX_SPEED_MPS` (default 3 m/s), with 1 m/s exit
hysteresis. Inputs expire after 750 ms; ending requests hold at most another
800 ms. Reverse takes precedence, then PDC, then a single indicator. Hazards
cannot alternate side views. Manual navigation cancels the current owner's
request until that request ends; only an owning request may restore the previous
destination. These are configurable bring-up policies, not certified latency limits.

Authorized vehicle bundles may publish these read-only normalized keys:

| Key | Value and interpretation |
|---|---|
| `vehicle.gear.reverse` | Boolean; unknown/stale is not assumed false. |
| `vehicle.speed.mps` | Finite nonnegative speed in metres/second. Unknown speed inhibits PDC/indicator activation. |
| `parking.pdc.active` | Boolean normalized PDC activity. |
| `vehicle.indicators.left.active`, `vehicle.indicators.right.active` | Boolean turn requests; both active are hazards. |
| `vehicle.steering.road_wheel_angle_rad` | Road-wheel angle in radians, within ±1.4. Steering-wheel angle requires a validated mapping upstream and is never substituted. |
| `parking.pdc.observations` | At most 32 observations, each containing `measured_vehicle_m:[x,y,z]`, a named measured `region`, and optional `provenance`; metres in the rear-axle reference frame. A distance without a calibrated sensor region is insufficient. |

Steering/PDC overlays expire at 250 ms and are mapped to host monotonic source
age for rendering. Clock-mapping uncertainty remains unknown. No CAN IDs,
vehicle decoding, steering or braking outputs are included. Signal lock remains
separate from frame arrival: a capture adapter's arriving no-signal picture is
not proof of optical camera health. Current capture cards report optical signal
as unverified in Argo.

Wired CarPlay may opt into `"usb_lease": true` in `carplay.json` after installing
the [fixed polkit helper](carplay.md#automatic-usb-configuration-lease). This keeps
the receiver unprivileged and restores normal USB mode on daemon shutdown.


## Display haptics on Linux

The [Arduino Nano sketch](../tool/haptics/ArgoHaptics/ArgoHaptics.ino) uses the built-in Wire library. Upload it unchanged to test the onboard LED. Set `ARGO_HAPTIC_DEVICE` to the dedicated Nano's USB serial path before launching Argo. Prefer a unique `/dev/serial/by-id/` or `/dev/serial/by-path/` entry. Leave it unset to disable haptics. Argo never scans serial ports. Opening the port may reset the Nano.

For an LRA use an I²C-compatible DRV2605L breakout with suitable logic levels and power. Configure the rated-voltage and overdrive register codes for the actual actuator per the [TI datasheet](https://www.ti.com/lit/ds/symlink/drv2605l.pdf). The sketch defaults to LED only until both codes are set. Calibration runs on boot. A calibration error leaves motor output disabled. The initial drive time is the chip default. Check the measured resonance after mounting.

With Argo closed, open Serial Monitor at 115200 baud with LF line endings. Try `@S` for a detent, `@L` for an end stop, `@T` for a tap, `@Y` and `@N` for switches, `@P` for a panel or `@M` for media. After successful calibration, `@?` plays a brief test waveform and reads the active period from register `0x22`. Repeat the measurement to check consistency. The frequency readout does not establish a safe drive voltage.
