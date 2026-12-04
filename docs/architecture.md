# Architecture and extending Argo

The [root overview](../README.md) describes current scope; the source map below identifies component responsibilities and extension boundaries.

## Composition and ownership

[main.dart](../lib/main.dart) passes `Platform.environment` to the application
runner. [bootstrap.dart](../lib/app/bootstrap.dart) selects runtime mode, discovers
external bundles, registers generic/external profiles, loads settings, starts
Veloce/CAN, then composes power, audio, projection, simulation and modules.
[ServiceRegistry](../lib/core/services/service_registry.dart) is a typed reference
map: duplicate registrations and missing dependencies fail. It does not dispose
services. Feature constructors receive application-facing contracts rather than
opening native libraries or reading environment variables.

Framework build failures are captured in diagnostics and display an opaque,
theme-independent recovery surface instead of Flutter's blank release placeholder.
Its **Return to Home** action replaces the presentation navigator and shell while
retaining the composed services and saved preferences. Recovery starts on Home
and suppresses automatic Setup reopening for that process, so a failed optional
route cannot immediately trap the user again.

[AppLifecycleCoordinator](../lib/core/lifecycle/app_lifecycle_coordinator.dart)
owns startup rollback and idempotent shutdown: stop activity, persist state,
release resources, with reverse registration order within a phase. Cleanup
continues after individual failures. Veloce shuts down CAN delivery before plugin
unload, storage and signal-bus release. The process owns services; widgets own
subscriptions/controllers local to their presentation.

[AppModuleRegistry](../lib/app/navigation/app_module_registry.dart) and
[app_modules.dart](../lib/app/navigation/app_modules.dart) define Home, Vehicle,
Parking, Media, Calls, Camera and Settings. Climate is a dock sheet, not a destination. The shell retains pages in an IndexedStack.
Tap the car icon or pull it up to open Settings. Drag down on its title, side margins or unused list space to close it. Settings controls and scrollable lists handle their own gestures.

Navigation away is not disposal. ProjectionInputScope explicitly communicates
input ownership; hiding projection, replacing a session/stream and changing
presentation geometry cancel accepted gestures. Stable `home` composes
[ProjectionPage](../lib/features/projection/projection_page.dart); `media` composes
native Now Playing. AppShell retains the bottom dock on every destination and supplies small
presentation callbacks, with no page/navigation concepts in ProjectionService,
Rust or Veloce. Explicit Home actions request activation (including repeated Home);
builds and metadata never do. Activation writes are coalesced while in flight.

ProjectionPage alone owns the native view. Offstage removes its layer and input
while retaining the controller across host navigation; session/stream identity
keys replace it on a true replacement. Media has no native consumer. ProjectionView
cancels gestures on ownership loss but does not send focus commands from
creation/update/disposal. Navigation owns hides, guarded against later Home actions
and old session IDs. Active video uses an aspect-fitted viewport with black letterboxing. Modal sheets
overlay the existing PlatformViewLayer. They cancel accepted projection gestures and
block new input without hiding, recreating or resizing that layer. AA Exit returns to Media. Unavailable/waiting video has
no visible PlatformViewLayer: Home shows centered connection status above the dock.
The renderer diagnostic uses the same dashboard and native composition path; stop
it from its launcher terminal.

Projection connection/video snapshots publish independently of audio focus and
native gain synchronization. Audio failure is a separate typed, retryable status
shown over the retained projection surface and recorded in diagnostics. Focus
reconciliation coalesces replacements; gain synchronization keeps one call in
flight and one replaceable latest target. A two-second gain deadline reports
unresponsive audio without spawning overlapping calls. Completed failures retry
after one second; obsolete generations cannot send further gains or populate the
current gain cache. Shutdown releases focus owners independently and closes the
backend without waiting for a stalled gain call. The native backend remains
responsible for cancelling its outstanding transport requests and rejecting stale
session IDs; a Dart timeout cannot retract a command already sent to a phone.

## Dashboard geometry and controls

[DashboardStatusFrame](../lib/app/shell/dashboard_status_bar.dart) reserves a
48-logical-pixel status bar above the application Navigator, including Setup and
pushed settings pages. It consumes the top and horizontal system safe areas;
the shell receives the remaining height and bottom inset. Android Auto and
CarPlay therefore measure the area below the bar without a second height
deduction. The local 24-hour clock refreshes at minute boundaries and on resume
inside its own state, without rebuilding the retained dashboard or renegotiating
video. The date and protocol labels collapse on narrow or large-text layouts.
Bluetooth, selected phone transport and mute indicators reflect existing service
snapshots; wireless projection does not imply internet connectivity. Global
pairing requests still cover the entire frame.

[DashboardGeometry](../lib/app/shell/dashboard_geometry.dart) allocates logical
rectangles from LayoutBuilder constraints inside the real safe area. Projection
extends behind the compact player to the dock. The player has a 96-logical-pixel
closed height plus small outer gaps, capped at 35% of the area above the dock in
short development windows. Its reserve stays in place even when hidden; opening
the expanded player does not change negotiated stream geometry. The dock retains
its viewport-derived allocation, capped at 160 logical pixels; portrait viewports
use a bounded 136–160-pixel dock. The remaining area goes to projection rather
than an oversized media overlay. View/Safe Area hints use the same
safe-area viewport for Android Auto and CarPlay; they apply on a new connection.
Narrow viewports with sufficient dock height arrange climate/volume and navigation
in two rows so Home, Apps and Settings remain visible. Compact temperature
buttons open the full Climate panel with its larger adjustment targets. Short landscape docks
retain horizontal scrolling. There is no reference canvas or application scale transform.
Short content areas let panels use all space above the dock. The compact Climate
panel prioritizes temperature controls before the simulation explanation, and
narrow Apps grids use smaller tiles while preserving visible labels.
Expanded Media places the timeline above the playback controls. Short windows bring this row ahead of the track details.
The compact player shows artwork and two metadata lines beside playback controls
on wider screens. Narrow portrait players put metadata above 48-pixel transport
targets; very short narrow windows omit artwork to preserve those controls. Drag
up to expand or down to minimize, with the same selected source and supported
commands throughout.

Appearance control size affects host fonts, icons and touch targets inside those
rectangles. It cannot change stream negotiation, AA DPI or Flutter's DPR. Rendering
and input continue to use the same ProjectionViewGeometry and ProjectionTouchMapper.
Window metric changes update layout and cancel any active projection gesture.

The fixed dock opens Settings from the car icon and returns to projection from Home.
Tap the app launcher or swipe up on it to open the tray. Hold a tray icon and
drop it on the dock to pin it. Favorites can be reordered or removed in Edit dock.
The shell saves up to three favorites and shows the most recently opened unpinned
apps to the right of the launcher when space permits. Automatic camera requests
and phone-initiated navigation do not populate that list. Camera's dock shortcut
requires an available rear assignment.

A local app opens in a sheet above the dock. While the phone is projecting, a
portion of its existing video surface remains visible above the app. Pull down
on the app header or tap its close button to return to the same session. While
the sheet is open, the phone receives no touch events. Reverse camera takes
the full presentation area. On Home the music icon toggles the compact player.
On an open app it opens the larger media panel. Devices can be reached from
either media view through the same Settings sheet.

Media retains one DashboardFloatingMedia surface between the primary region and
dock. Its collapsed height uses the full available slot; expansion changes only the
overlay height. Climate and Apps use DashboardPanel. All three share the
PanelDragRegion vertical recognizer and modal input ownership above the fixed dock.
Opening another replaces the current panel. The single vertical recognizer lets
small movements remain child taps; intentional vertical movement cancels the tap.
Downward movement anywhere pulls the panel, with distance and release velocity
choosing dismissal or snap-back. Upward movement scrolls longer panel content.
Horizontal temperature adjustment retains its own axis. The modal scope cancels
projection pointers and blocks background input without replacing the native view.

Supported dock temperatures toggle the single Climate panel. ClimateService owns
capabilities, requested/confirmed state, per-zone 100 ms trailing debounce and
three-second confirmation deadlines. Dashboard widgets only render state and
submit declared steps. Unknown production values display `--`; the first explicit
adjustment uses the range midpoint as a requested starting point, never feedback.
The blue/neutral/red bar follows the declared range. Fan and A/C appear only when
supported; there are no seat controls. A selected-bundle Veloce bridge authorizes
fresh normalized feedback and publishes the generic climate request topic. Plugin
replacement invalidates live state, and shutdown cancels subscriptions and timers.
Simulation is explicitly labelled and performs no vehicle writes. Volume remains
outside panel gesture ownership. See the [climate integration contract](vehicle-integrations.md#vehicle-backed-climate).

The volume gesture starts from AudioService's current level, applies relative
vertical motion and keeps one in-flight write plus one replaceable target, with a
40 ms coalescing cadence. Release commits the final level; cancellation/focus loss
retains the last live change and clears the indicator. Tap mutes when supported.
No audio controller, focus policy or projection-owned media pipeline is replaced.

## Three different kinds of state

- Typed application settings: persisted user requests/navigation in a versioned
  JSON file; see [configuration](configuration.md). Secrets are not settings.
- Live state: vehicle samples, projection sessions/streams, audio focus, host
  capabilities and diagnostics. A saved request does not override measured
  backend availability or establish that an operation was applied.
- Plugin storage: Veloce's owner-scoped SQLite values and optional structured
  reload state. It is not Argo's settings service or a credential store.

## Vehicle, audio and power boundaries

`VehicleDataService` exposes typed normalized signals to features.
[VeloceVehicleDataService](../lib/integrations/veloce/veloce_vehicle_data_service.dart)
adapts Veloce's bus, which records source identity, timestamps and sequence.
`VehicleSignals` defines the small catalog Argo currently consumes. Raw CAN is
separate: Linux SocketCAN is a worker-owned native socket, with logical-bus
filtering and bounded subscriber delivery. External Lua decoders turn synthetic
or vehicle-specific frames into normalized signals. Public feature code must
not know arbitration IDs, DBC layout or private vehicle protocols.

`vehicle.json` discovery selects profile/capabilities and the default plugin root.
Declaring a capability does not install a transport or implement a feature.
[Integration documentation](vehicle-integrations.md) defines the exact schema and
source authorization for the host event bridges.

AudioService owns requested preferences, source/focus policy and backend-neutral
capability state. The real PipeWire adapter invokes `wpctl` for default-sink
volume/mute only. Native AA audio is a separate daemon GStreamer/PipeWire data
path; Dart sends focus/gain metadata, never PCM. Disabling Argo's master-control
backend does not disable daemon PCM playback. Host power requests pass through a
narrow authorized bridge, flush settings and quiesce transport. Suspend return
recreates the transport delegate while logical subscriptions/runtime survive;
physical wake is a host responsibility. Simulation alone does not disable real
power/audio adapters: select disabled explicitly.

## Projection contract

CarPlay development is isolated in `native/carplay` and `argo-carplayd`. The
process defaults to Link diagnostics and can opt into supervised wired phone
sessions. Diagnostic and session sockets are separate; AA uses the matched IPC10 metadata/control protocol for playback, session-scoped route guidance and phone app shortcuts.
`ARGO_CARPLAY_ENABLED=1` composes the CarPlay adapter through the shared
`MultiplexProjectionBackend`. Pairing persists outside the runtime directory,
while per-session sockets, USB handles and network resources are released on exit.
The existing view accepts optional ARV2 metadata and bounded ARPM/1 encoded video;
legacy AA ARVW/raw-stream input remains the default. See [CarPlay scope](carplay.md),
[LIVI architecture/provenance](carplay-livi-review.md) and the
[native media contract](../native/projection/argo-projection-view/README.md).

```text
Flutter features → ProjectionService → backend → bounded Unix control IPC
                                               ↓
                                      Rust argo-projectiond
                                      USB or Wi-Fi / AA / TLS / channels
                                       ├─ PCM → native GStreamer → PipeWire
                                       └─ H.264 → native media socket
                                                    ↓
                                  C++ GStreamer → BGRx appsink → IHS submit
```

Control IPC v10 carries View/Safe Area in configuration and has a 12-byte header, 64 KiB maximum payload and a 256 KiB Dart
receive-buffer bound. Device/session descriptors, commands, readiness/capabilities, revisioned
preferences and gains use it; encoded video and decoded frame bytes do not.
Identity paths and material never travel in client IPC; the daemon exclusively
loads them from its environment. The native video feed is separately framed/bounded. Argo connects to an already
running daemon and does not provide automatic daemon respawn supervision.

IPC retains a u32 host-return revision in session messages (kind 3), and a
u32 presentation revision to video messages (kind 4). Both are session-scoped,
start at zero and use network byte order. Explicit phone UNFOCUSED requests advance
the first; AV stop does not. The application compares revisions only for the same
session and navigates from Home even while a resume is awaiting fresh video.
Frame visibility is not a prerequisite for honoring explicit Exit. An initial historical
revision is state, not a navigation command. Video revisions survive coalesced daemon
watch snapshots: Home waits for a newer visible revision after requesting activation.
Explicit Home activation keeps the existing focus-indication wire layout. After
a phone Exit or host hide, the daemon keeps video permission off until Home
requests it again: late phone focus requests/video starts are answered without
granting presentation. Touch events do not change that permission. Local activation alone does not
mark video streaming; incoming native video data ends the waiting state. This is
not a decoded-frame/display acknowledgement. No native media bytes enter this IPC.

The shared presentation path is:

```text
ProjectionView → IhsProjectionSurface → PlatformViewLink
               → PlatformViewSurface → PlatformViewLayer(native view ID)
```

The [registry loader](../lib/integrations/projection/ihs_projection_view_registry.dart)
registers `argo.projection.view` before widget creation. The
[IHS controller](../lib/features/projection/ihs_projection_surface.dart) sends
one stable ID, initial logical width/height and StandardMessageCodec parameters
over `flutter/platform_views`; successful channel completion precedes link
notification. Resize remains logical; source buffer dimensions are independent.
Dispose waits for pending creation and sends native disposal once. Unavailable
channels produce an error surface, including on unsupported GTK hosts.

IHS registers an `ICompositorSurface` and replies with the native platform-view
ID. It does not register a Flutter external texture for this path. That ID, a GL
texture name, DMA-BUF fd and Flutter external-texture ID are not interchangeable.
Projection composition requires PlatformViewLayer rather than TextureLayer.
The shell's display metadata and each view's window metrics share `kPrimaryDisplayId` (1 in IHS 3.1.0)
under its current one-display-per-engine model. Startup and Wayland scale updates
must preserve this association: Flutter's `FlutterView.display` resolves the
metrics ID through the advertised display map. See the matched
[IHS source and build procedure](../tool/projection/README.md#building-ihs-for-development).
Input is sent only by ProjectionView's mapped Listener; platform controller touch
dispatch is deliberately a no-op. Rendering and input share fitted geometry;
negotiated View Area margins are removed once in the native row copy, and the
cropped dimensions define both aspect fit and the phone touchscreen descriptor.
Safe Area insets are sent to AA as UI layout hints, not a second crop or an input
clip. Logical
pointer coordinates are not blindly multiplied by DPR.
Projection input drains independently of Flutter repaint scheduling, with one
transport write in flight. Pending motion keeps the latest point per contact
within a trailing move batch; contact Down/Up events delimit those batches. Up
flushes preceding motion for every contact before lifting its finger, while
gesture-wide Cancel discards obsolete motion for the originating session.
AA input reports carry Unix-epoch microseconds, independently of the
session-relative monotonic clocks used for setup deadlines and heartbeat
supervision. TRACE input diagnostics expose pointer/phase, Android action/index,
contact count and timestamp alongside the existing transmit completion records;
they omit touch coordinates.
The AA engine maps host contact IDs to reusable Android pointer IDs 0–9, preserving
identity until Up or gesture-wide Cancel. Flutter pointer IDs change on every Down
and must not be copied directly into Android MotionEvents, whose IDs are limited
to 0–31. Allocation is per session, retains the ten-contact bound, and does not use
modulo mapping (simultaneous contacts must never collide). See the
[Flutter pointer contract](https://api.flutter.dev/flutter/gestures/PointerEvent/pointer.html)
and [Android input limits](https://android.googlesource.com/platform/frameworks/base/+/00a10a1494954d124e1b11bc1ba3128e47b8ffbd/include/androidfw/Input.h).


The [native view](../native/projection/argo-projection-view/src/projection_view.cpp)
negotiates IHS kind/format support, decodes/converts with GStreamer and exports
fresh GBM RGB allocations. This is not a zero-copy decode claim. The renderer
diagnostic substitutes only the native source, using the same appsink/callback
and submission/lifecycle path. Existing modifier and release ownership behavior
is documented in the [runbook](../tool/projection/README.md).

## Adding a feature or service

1. Define an application-facing contract/model in `lib/core/` when shared across
   features; implement platform details in `lib/integrations/`.
2. Compose the implementation in `lib/app/`, register its dependencies explicitly
   before consumers, and immediately register lifecycle cleanup after acquisition.
   Handle rollback if later startup fails; ServiceRegistry alone is not ownership.
3. Add a module descriptor to `app_modules.dart` and inject dependencies through
   its builder. Give the module a stable ID, and account for IndexedStack retention
   when stopping input, timers or subscriptions.
4. Add focused behavior tests alongside the existing core/integration/feature
   tests. Preserve dependency-boundary tests and graceful unsupported behavior.

For a typed setting, add a validated `SettingKey<T>` with stable ID, default,
serializer/deserializer to `AppSettingKeys.createSchema()`. Use SettingsService
rather than direct JSON writes. Specify when consumers apply it, include backend
capability checks, test a meaningful invalid/persistence case, and update the
configuration table. Do not equate saving with applying an unsupported setting.

For a normalized signal, add a typed decoder/key to
[VehicleSignals](../lib/core/vehicle/vehicle_signals.dart), document unit/range and
unknown semantics, consume through VehicleDataService, and publish from an
external decoder or synthetic scenario. Keep bus IDs outside public features.
For a new backend, implement the existing core interface and capability reporting,
select it only at composition, and test its selection/error boundary with fakes.
No platform package should leak into feature widgets.

## Adding a host-facing Veloce bridge

For asynchronous commands, follow `VehicleAudioControlBridge` or
`HostPowerRequestBridge`: subscribe under an owned host ID, use fixed topics,
validate the runtime-provided source and active generation/bundle provenance,
invoke a narrow service operation and cancel subscriptions on shutdown. Never
accept arbitrary shell commands or a self-declared plugin ID from payload data.

For a genuinely new Lua API, the sibling Veloce core exposes
`PluginApiNamespace`, `PluginApiMethod`, `PluginApiRegistry` and a capability
catalog/manager. Add only the required capability and namespace in Argo's runtime
composition before plugins load; keep the catalog/manager consistent with the
registry and manifest loader/parser. Preserve the default manager's generation-aware
permission checks when adding namespaces; replacing the entire API registry needs
explicit equivalent checks. `PluginApiCall` carries plugin/generation identity and validated
structured arguments. Handlers are synchronous; asynchronous work must return
an ID and deliver completion through an owned event/callback. Resource cleanup
must respect generation replacement. Argo uses this extension point for `argo_host.snapshot()` as described below. Read the matching sibling
`packages/veloce_lua_core/lib/src/api/plugin_api_registry.dart` before extending it.

Veloce's UI extension registries and Flutter renderer package do not automatically
create Argo tabs/settings/widgets. Argo depends on core/native, not
`veloce_lua_flutter`, and does not render those extension registries. Adding that
UI would be separate work, not merely a Lua manifest permission.

Settings uses a category sidebar when space permits and horizontal category navigation
in smaller windows. Devices is the initial hub when connectivity is available.
[DeviceHubCard](../lib/features/settings/device_hub_card.dart) presents one row per
physical phone, its Android Auto, CarPlay or Bluetooth connection type, and device
Connect, Disconnect and Forget actions. Add Android phone and Add iPhone are
explicit pairing flows. Android Auto and CarPlay categories contain display and
wireless configuration, without separate protocol connection buttons. Each
category scrolls within one themed content surface.

Connectivity snapshots normalize duplicate radio-scoped endpoints and order them
by hardware identity. [DeviceConnectionService](../lib/core/connectivity/device_connection_service.dart)
owns the selected phone, serialized connection intent and bounded startup reconnect.
Its [inventory model](../lib/core/connectivity/device_hub_models.dart) groups matching
Bluetooth addresses across controllers, joins wireless CarPlay through the native
Bluetooth-address-derived identity and associates wireless AA with its admitted
selected phone. USB identities join a Bluetooth phone only through an explicit
Devices link confirmed by the user. Equal names never establish identity; unknown
phones require a connection-type choice. Names and connection-state changes cannot
reorder existing device identities.

One Devices startup switch permits a request for the selected, identified phone;
it does not launch AA and CarPlay independently. ConnectivityPreferences restores
radio preferences with `externalConnectionOwner` and supplies no competing startup
request. The native CarPlay manager starts and enables passively; its auto-connect
option controls retry after an interrupted selected connection. Changing CarPlay
transport stops the preceding receiver and waits for an explicit device connection.
An Android Auto and a CarPlay session can share the dashboard when at least one
phone uses USB or CarPlay uses the Link’s independent radios. Updated clients
and receivers negotiate the foreground extension. The hub keeps both sessions
alive and Devices selects the presentation owner. Android Auto IPC 29 carries
the granted session ID, or an empty ID to put Android Auto on standby. CarPlay’s
session-scoped `foreground` request mutes physical capture and suspends input
on demotion. Non-media sound and phone-requested ducking follow the foreground.
On conflicting transports or legacy receivers, switching phones awaits actual
owned-session cleanup before replacement. Device
Disconnect stops that phone's projection and all of its controller-scoped Bluetooth
endpoints, leaving other devices alone. Cleanup failure remains visible and blocks
a replacement instead of being treated as successful teardown.

The MaterialApp builder owns one pairing overlay above the Navigator, including
setup and pushed routes. It preserves render recovery and blocks background pointer,
projection, keyboard-focus and accessibility input while a prompt is visible.
Allow/Reject target the exact prompt ID; withdrawal, daemon loss and replacement
clear pending decisions. A five-second unconfirmed response becomes retryable,
and an old completion cannot affect a replacement request.

## Projection configuration ownership (IPC v10)

Argo's ProjectionSettingsService persists the existing typed preferences; its
optional ProjectionConfigurationBackend exposes daemon metadata independently
of video/audio availability. The Settings card remains usable as a status view
when identity is missing. Flutter does not parse or validate certificates, and inherited identity environment variables are ignored by Dart.

The daemon admits one control client at a time with a connection-owned permit.
Hello is empty; v1/v2 headers and nonempty legacy hello payloads are rejected rather
than reinterpreted. Requests must have strictly increasing per-connection u32
revisions. Invalid requests leave pending and active configurations intact.
Replies carry the revision; Dart ignores stale acknowledgements. Session-state
notifications use the same ordered bounded connection and report the current
frozen configuration, not a settings-file echo.

Wire header remains big-endian magic/version/kind/payload-length (12 bytes).
Strings are u16 byte length followed by UTF-8. A display value is width:u16,
height:u16, DPI:u16, FPS:u8, driver:u8 (0 left, 1 right), followed by eight u16 insets: View Area L/T/R/B, then Safe Area L/T/R/B (24 bytes total).

| Kind | Payload |
|---|---|
| 1 hello | Empty, client request/server acknowledgement. |
| 9 capabilities | Readiness:u8 (0 ready, 1 missing identity, 2 invalid identity, 3 backend failure), message:string; resolution count:u8 then u16 pairs; FPS count:u8 then u8 values; min/max DPI:u16; default display; audio count:u8 then role:u8, rate:u16, bits:u8, channels:u8. |
| 28 configure | Client revision:u32 and display. No secrets or paths. |
| 10 configuration | Revision:u32, accepted:u8, reason:string, validated next display, active session ID:string; active display follows only for a nonempty ID. Revision 0 is initial state. Session changes can notify at the last processed revision. |
| 11 session metadata | Session ID:string, device ID:string, revision:u32, receive time:u64 (Unix milliseconds, 0 before any metadata); media-present:u8; nullable title/artist/album; playback:u8; nullable application; nullable position/duration:u64 milliseconds; nullable device name/manufacturer/model; battery:u8 (255 unknown, otherwise 0..100), critical:u8 (0 unknown, 1 false, 2 true). Text presence is u8 (0/1) followed by string only when present; nullable numbers use the same presence marker. |
| 5 audio stream | Existing session/stream IDs, role/active/focus, then selected PCM rate:u16, bits:u8, channels:u8. |

Other message kinds preserve their existing bounded control responsibilities.
The shared hex fixture in `test/fixtures/projection/ipc_v5_capabilities.hex` is
checked by both Dart and Rust. Keep compatible application/daemon builds together; do not mix IPC versions.

HostControl serializes request selection and session freezing through its watch
state. The USB worker freezes before version negotiation; post-version TLS uses
that same display snapshot. The session guard clears active selection even when
its future is cancelled. Standalone sessions use validated defaults and never
adopt a later client request in place. AA discovery, native audio construction
and session metadata use the same fixed AudioFormat catalog. Native endpoint selection remains separate from display negotiation.


## Shared media and phone state

`ProjectionSession.metadata` adds immutable `ProjectionSessionMetadata`,
`MediaDetails` and `PhoneDetails` to the existing session model. The device/session
IDs remain the association boundary. `ProjectionMediaSource` and
`BluetoothMediaSource` hold independent provider leases in
`CachedMediaSessionService`. Updates/removals affect only the owning provider;
revision checks reject stale batches and session updates. Media commands target
only the currently selected source. Source selection waits for the native audibility
transition and is independent of `ProjectionSnapshot.activeSessionId` or visibility.

The existing daemon's Bluetooth worker consumes shared BlueZ device state and
MediaPlayer1, while PipeWire/WirePlumber retain profile and codec ownership. A
native acknowledged gate controls only AA entertainment; Bluetooth link ownership
and AudioService gain/ducking prevent failed pause requests from producing overlapping
entertainment. Network inventory is a separately polled future, so NetworkManager
failure does not remove Bluetooth availability. A connectivity-only client remains
available with projection disabled or identity unavailable. No additional daemon or
Bluetooth pairing database is introduced. See [Media sources](media.md) for routing,
installation, bounded connection intent and extension contracts.

The daemon's bounded metadata parser handles track replacement separately from
status/battery patches. A bounded artwork owner stores the encoded image in a private runtime file. IPC v10
carries a private cache reference, playlist, modes, rating, input capabilities and the current route guidance in kind 11. Semantic duplicates
produce no revision or notification. Each live session has its own revision and
receive timestamp; the existing unique session ID supplies its epoch. Replacement,
failure and disconnect discard metadata; session-ID checks reject late updates.
The current snapshot follows device/session creation on IPC, including when Argo
attaches late. The initial connectivity JSON advertises
`navigation_lanes_available`. Clients that want lane guidance send an empty kind
12 request and receive a replay of the current metadata. Only on that connection,
kind 11 active guidance ends with a lane count (u8), then for each lane a direction
count (u8), followed by angle (i16, big-endian) and recommended (u8, 0 or 1)
for each direction. The receiver bounds these lists at 12 lanes and 8 directions
per lane. Servers with `navigation_details_available` also accept a kind 12
request with the single byte `02`. For this subscription, active guidance appends
the maneuver type (u16 byte length and UTF-8 bytes), roundabout exit (u8,
one-based), remaining distance to destination (u32 metres), and remaining time
to destination (u32 seconds), in that order. Each field starts with
a presence byte (0 or 1). Multibyte numbers are big-endian. Idle and rerouting
messages have no tail. Old clients can use the lane-only or base v10 formats.
Android Auto's step and lane fields follow the [LIVI wire schema](https://github.com/f-io/LIVI/blob/748ec9420b719e5949b0d36a78d3f812738612e5/native/crates/livi-aa-proto/proto/navigation.proto).
The displayed directions follow the [AOSP lane shape enumeration](https://android.googlesource.com/platform/packages/services/Car/+/70e1f45d7dfc42258887aa9971c00a6d70ea15d3/car-lib/src/android/car/navigation/navigation_state.proto). Malformed optional messages are discarded with one warning per
session/message type, while unrelated AV handling continues. Bounds remain 64 KiB
IPC payload and 256 KiB buffered IPC; AA optional parsing respects the existing
4 MiB message limit, 1024 fields and 1024 UTF-8 bytes per accepted text.

Media reads shared state in a scrollable Now Playing layout with bounded cached album artwork (or a neutral
placeholder), track facts and optional phone battery. It owns no session state or
native video. Suspension/host return retain metadata and audio. The layer regression
checks the same native ID across metadata, host navigation and resume.

`ArgoHostStateBridge` is constructed before Veloce discovery with an unavailable
cache, adds its namespace to the manager's **existing** API registry, then attaches
the projection/media services after composition. The manager, capability catalog
and manifest loader all know `argo.host.read.v1`. Generation-aware authorization,
default APIs and Veloce's bounded event queues remain intact. Host reads are
synchronous cached copies; no IPC or native media call is made from Lua. Reads
update immediately, while a single 250 ms timer coalesces metadata-free invalidation
events. Bootstrap registers bridge cleanup before projection shutdown; Veloce also
closes the bridge idempotently before unloading resources. The required dependency revision is recorded in the
[build reference](../tool/projection/README.md#toolchains-and-dependencies).

The [versioned Lua contract](vehicle-integrations.md#read-only-argo-host-state-v1)
explains freshness, permission and subscription/read ordering. Its data is not
published on the vehicle signal bus or exposed as CAN telemetry.

## Shared appearance and native-page background

Appearance uses the existing SettingsService and lifecycle-owned persistence.
The typed preferences are theme mode, seed color and host control size; Flutter ThemeData creation
and mode resolution live in [ArgoTheme](../lib/app/theme/argo_theme.dart).
[ArgoApp](../lib/app/app.dart) listens for appearance changes and updates
MaterialApp's light theme, dark theme and ThemeMode. Its StreamBuilder owns its
subscription; it neither replaces the service registry nor restarts integrations.

New feature pages consume `Theme.of(context).colorScheme` and `textTheme`, with
Material component defaults for paired foregrounds and backgrounds. Existing
shell, Settings and Now Playing already use these semantics. No extra token
catalog or ThemeExtension is required. Use error roles for errors rather than
turning every status indicator into the accent colour.

Shared pages and Settings sections keep independent scroll storage namespaces.
Use `ArgoExpansionTile` for disclosures: its private `PageStorage` boundary keeps
the expansion boolean and nested selectable/input scroll state away from the
parent page's numeric offset. Disclosure state is local to the mounted widget.
Setup opens as a route above the retained shell, saves progress per step, and
returns through normal Back/Finish navigation. Display & touch reports the
current logical viewport from `MediaQuery`; it does not require host display
identity metadata to render.

[ArgoBackground](../lib/app/shell/argo_background.dart) is the shared solid
background around normal shell content. Feature pages should avoid adding an
opaque full-page background unless their content requires it. This is the future
placement boundary for backgrounds, not an implemented wallpaper/shader system.
The projection region bypasses this background and retains its own black paint.
The IndexedStack, shell and native surface are not keyed by appearance; theme
updates preserve PlatformViewLayer IDs, input ownership and focus/session state.
System-mode resolution uses Flutter's host brightness only; a future normalized
vehicle day/night source would require a separate explicit policy.

## Shared connectivity and wireless admission (IPC v10)

The existing daemon contains the protocol-neutral BlueZ device/pairing adapter
and NetworkManager AP adapter in `connectivity/`. Its shared default BlueZ agent
delivers device-scoped, expiring prompts through the existing control connection
for every radio, including the separately owned LIVI Link controller. A global
Flutter pairing overlay allows approval/rejection from any page and blocks
projection input while visible. Only supported services of existing bonded
phones reconnect without prompting; other service requests require approval.
A separate `wireless` owner consumes these adapters and the existing `aa_session`,
using `wireless_bootstrap` for RFCOMM and `TcpAaTransport` for admitted Wi-Fi.
A shared session semaphore is acquired before USB publishes session state/AOAP
or wireless opens any AP/listener. It is released after owned cleanup.
No alternate renderer/audio/channel engine exists. Public transport `wifi` flows
through existing media/Veloce mappings; private radio identity stays in connectivity.
Connectivity uses kind 30 status and kind 31 commands; all control remains bounded and
credential-free. Client closure cancels connectivity through a separate watch
revision, even when the command queue is full.

Read-only network inventory derives wireless capability from selected-interface
availability, AP/band support and legal channel flags. It never creates a connection
request or overrides an explicit Disable. The inactive NM credential template
retains the same phone's network between connections; the active AP remains a
volatile, D-Bus-lifetime-bound resource. Phone changes rotate credentials and Forget
removes the matching template. See [wireless ownership/security](wireless.md).

### Attempt readiness and termination

Each wireless attempt creates a fresh `Readiness` latch. `Channels::handle` emits
`Effect::Established` only for the validated video AV START (channel 3, 0x8001)
after setup/configuration checks; `aa_session::run` sets the latch synchronously.
Focus/visibility effects do not establish a session. This is independent of the
session snapshot's Streaming/Suspended value and cannot be lost through watch
coalescing. The original 180-second setup deadline disarms permanently after
establishment. Media navigation or a rapid stream-start/suspend does not rearm it.

Established wireless sessions also own a monotonic ten-second receive-liveness
watchdog, independent of presentation and the sticky startup latch. It observes
validated inbound channel effects and fresh correlated heartbeat responses, never
local writes or host network readiness. Its future is polled alongside all engine
reads/writes; buffered processing yields and D-Bus health checks run as a concurrent
future. Expiry returns typed transport loss through the existing cleanup/retry
policy. Request bookkeeping is bounded and discarded with the session. USB retains
its existing timeout policy. The [wireless guide](wireless.md#active-session-liveness)
defines message eligibility, diagnostics and secondary per-socket safeguards.

`Failure` carries a `Kind`, diagnostic context and an optional separate cleanup
failure. Transport IO and version errors retain their classification through the
session layer. Unexpected transport/network loss and selected setup timeouts may
retry; cancellation, revocation, protocol/TLS or configuration/permission rejection
do not. Uncertain cleanup blocks replacement regardless of the initiating kind.
The exclusive USB/Wi-Fi lease spans attempts, backoff and completed cleanup.

Before native media teardown, the failure is logged and shown with cleanup pending.
The original cause survives an AP/guard cleanup failure. Cleanup is awaited; an
async deadline does not preempt synchronous FFI or authorize abandoning a worker.
Requested display/connectivity settings remain pending while the active session
keeps its frozen configuration. AA Exit affects presentation only, whereas an
explicit Disconnect terminates connection intent, including during backoff.

[Wireless runbook](wireless.md) specifies framing, security assumptions, reference
revisions, AP ownership, retry policy and security limitations.


## Calls, capture and explicit application exit

`connectivity/calls.rs` adapts PipeWire's installed telephony D-Bus service;
`voice.rs` owns source discovery, the selected input, mute and one capture lease.
Call signaling and SCO codecs remain with PipeWire/WirePlumber. Object lifetime
revisions and current ObjectManager membership protect call-command targets.
The Flutter Calls page consumes the existing ConnectivityService, while
BluetoothCallAudio takes communication focus through AudioService. Call audio is
not an entertainment MediaSession provider and does not alter projection visibility.

AA channel effects request native microphone capture only after channel setup.
SessionMedia owns capture through cancellation and teardown. Complete PCM frames
are sent by the existing AA engine with bounded acknowledgement credit. The
capture reader retains partial bytes across select cancellation and is polled
alongside buffered packet draining, so video cannot starve input. No PCM, keys or
identity material enters JSON IPC. Optional `calls`, `voice` and `stopped` fields
and the new connectivity actions use the existing connectivity envelope in IPC v10.
Always stage and launch matching app/daemon builds.

Settings → Application → Quit Argo requests `stopAll` with an operation ID.
The daemon rejects new connection work, cancels discovery/setup/retry, stops call
and entertainment audio, and waits for the shared USB/Wi-Fi session lease after
media/AP cleanup. It disconnects only phones used by those Argo features.
A matching completion snapshot permits application service shutdown, settings
flush and process exit. A cleanup failure leaves the app open with an error;
cleanup progress does not mean resources have already stopped. The foreground
daemon remains available until separately stopped with SIGTERM/Ctrl+C.

## Managed graphical deployment

The user manager owns `argo.target`, the projection daemon and the IHS application.
The target is part of KDE's graphical session. Daemon IPC readiness precedes app
startup; app readiness requires the existing IPC handshake and its first rendered
frame. A private, bounded same-account administration socket supplies readiness
and invokes `ApplicationExitService`; it carries neither media nor identity and
does not compete for the projection IPC client lease. Projection IPC remains v8.

The app orders after and is part of the daemon service, so daemon stop/restart
stops the app first. Quit acknowledges native `stopAll`, runs the application
lifecycle and requests a nonblocking target stop. A systemd-initiated Quit does
not enqueue a second target stop that could cancel an update/restart job.
Invocation-specific clean markers are written after cleanup, not after merely
requesting it. Running markers also record the Linux boot ID; unconfirmed
same-boot cleanup blocks a managed replacement, and a failed pre-exec launch
preserves the preceding invocation's evidence. Failed owned worker cleanup prevents an automatic replacement;
service timeouts and cgroup killing remain visible as unconfirmed cleanup.
Receivers do not require a Wayland display. The managed app waits for late Plasma
environment import before exec, and reports readiness after rendering even if
projection connectivity is unavailable; backend readiness remains separate state.

`argoctl` stages immutable-by-convention copies, validates content and recorded
IHS/IPC contracts, and atomically selects one release for both services. An
operation lock serializes CLI transactions; a separate selection lock protects
service launch against selector changes. Update startup failure restores the
prior selector, with replacement startup conditional on completed cleanup.
Application settings, daemon identity and administrator grants remain outside
releases. See [deployment and recovery](setup.md#graphical-session-deployment).

## Camera ownership and presentation

[CameraService](../lib/core/camera/camera_service.dart) separates display requests
from engine ownership. New releases use the reconnecting API 1.0
[SurroundCameraService](../lib/core/camera/surround_camera_service.dart). The
standalone engine owns capture, stable assignments, calibration revisions,
recording and optional perception. Leaving Camera releases display subscriptions;
Argo shutdown closes client sockets without stopping the engine or recorder.

The `argo.surround.view` native factory receives independently leased immutable
sealed memfd frames, validates allocation/plane bounds, copies final BGRx into
GBM and presents through the existing PlatformViewLayer. Source age expires in
native code, including detected suspend clock discontinuities. Completed native
surround/replay images use atomic private file publication; pixels never enter
Dart. The current Argo surround branch uses bounded software-render worker jobs,
with output resolution fitted to the physical viewport and its 128 MiB reference
render memory budget. This fallback includes conversions, CPU copies and file I/O.

Argo owns the guided calibration wizard, session browsing/playback controls and
normalized automatic presentation policy. Reverse takes precedence over PDC and
optional side indicators. Source freshness, hold time, speed hysteresis and
manual ownership are explicit in
[CameraPresentationPolicy](../lib/core/camera/camera_presentation_policy.dart).
Navigation preserves the existing projection session/focus lifecycle and restores
only the presentation owned by an ending automatic request. Fresh road-wheel and
measured PDC points pass to calibrated renderer overlays; unknown or stale values
are omitted. Perception results retain source, units and uncertainty and expire
independently of video.

Older `camera_contract=1` releases retain `NativeCameraService`, their app-owned
legacy daemon and manual rear shared-memory ring as the explicit regression and
rollback path. Legacy/external capture share a per-device ownership lock. See the
[camera guide](../tool/camera/README.md) and
[configuration reference](configuration.md#surround-camera-client).
