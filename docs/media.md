# Media, Bluetooth calls and voice input

Media displays projection and Bluetooth providers in one Now Playing page. Select
an entertainment source independently of Home/video visibility. AA Exit returns to
Media without selecting Bluetooth; Home resumes the existing AA native view and
session even while Bluetooth is the selected entertainment source.

## Phone navigation and media controls

Home shows the next turn in the space above the dock, alongside the compact
player. Hiding the player keeps the turn visible. With a phone projection behind
an app sheet, directions appear at the top of the sheet. The Media page shows
the full directions alongside Now Playing. Android Auto and CarPlay can supply
lane arrows in road order, with the phone's recommended direction highlighted.
Fields appear as the phone supplies them, including the next maneuver, road,
distance to the maneuver, destination and arrival time. Recalculation replaces the current cue. Ending the route or
disconnecting the phone removes the directions. Selecting Bluetooth for music
keeps guidance from the active projection session visible.

On Home, open **Apps** to send a supported phone shortcut. Android Auto offers
navigation and media. CarPlay offers its guidance button. The shortcut acts
on the visible phone projection and is suspended when the camera takes the
screen. In full Now Playing, rewind and fast-forward appear when the selected
source advertises them. The phone determines how far each press seeks.

## Setup and use

Linux Bluetooth reception uses the existing BlueZ bonds and the desktop
PipeWire/WirePlumber A2DP implementation. Argo does not register audio profiles or
implement codecs. BlueZ `MediaPlayer1` supplies track/status/position and
Play/Pause/Previous/Next. No AA certificate or enabled projection backend is needed
for pairing and Bluetooth music. NetworkManager is used only for projection APs;
its availability does not govern Bluetooth controls.

Before first use, explicitly opt in to Argo-owned reception routing. On the Mu,
provision the firewall grant and this per-account routing preference together:

```bash
: "${PROJECTION_INTERFACE:?Set the discovered projection Wi-Fi interface}"
sudo /usr/bin/python3 -I "$HOME/dev/argo/tool/connectivity/install-permissions.py" \
  --account "$USER" --interface "$PROJECTION_INTERFACE" --bluetooth-audio
```

Stop Argo and complete wireless cleanup before provisioning. Log out/in afterward
to refresh group membership and load the WirePlumber preference. The installer does
not restart services. The [wireless permission policy](wireless.md#permissions-and-helper-installation)
describes the exact root-owned helper/action/rule and rollback. Bluetooth-only
installations can opt in without any root firewall provisioning:

```bash
/usr/bin/python3 -I "$HOME/dev/argo/tool/audio/install-bluetooth-routing.py"
```

The per-account file is
`$HOME/.config/wireplumber/wireplumber.conf.d/80-argo-a2dp.conf`. It disables automatic
linking **only** for `api.bluez5.a2dp.source` receiver nodes. HFP/SCO, Bluetooth
headphone output profiles and non-Bluetooth audio are unaffected. Argo verifies the
receiver's effective `node.autoconnect=false` before routing. Existing external
routes are rejected, not duplicated or deleted. Complete logout/login before
connecting music; merely writing the file does not change an already-running
WirePlumber configuration.

1. Launch the matched daemon and application using [the normal workflow](setup.md#graphical-session-deployment).
2. Choose the Bluetooth controller in Settings → Android Auto,
   then pair/confirm the actual phone. Pairing, wireless AA and music share this
   adapter. The saved hardware address survives `hciN` renumbering; an absent radio
   does not select a different card. Stop discovery and disconnect wireless/music
   before changing adapters. Bonds on the other radio remain in BlueZ.
3. In Devices, choose **Bluetooth only** for the paired music phone and press **Connect device**. A remote A2DP Source capability starts the media receiver; a headset/sink is not treated as a music phone.
4. In Media, select its Bluetooth entertainment source. Start playback with **Play** or on
   the phone. Some phones instantiate their A2DP receiver only after first Play;
   selection can request that initial Play with AA entertainment already gated.
5. Use the offered playback controls. Unsupported remote commands report an error
   and are removed from that player's controls until a new player session appears.

For Bluetooth-only operation set `ARGO_PROJECTION_BACKEND=disabled` in both launch
terminals before starting the daemon/application. Identity exports can be unset;
the launcher no longer requires them for shared connectivity. Identity remains
mandatory on the daemon for actual AA projection. Automatic startup is owned by the single selected device in Devices (see [configuration](configuration.md)); opening Media never starts a radio or connects a phone.

## Artwork and output volume

AA's media-playback metadata (`0x8003`) supplies embedded album art in field 4 and
optional duration in seconds in field 6. Argo uses both. Title/artist/album/art
follow track replacement; a missing image clears the prior track's cover. Idle
Media and hidden projection retain the current session's metadata.

Bluetooth covers use BlueZ's optional experimental BIP API: MediaPlayer1.ObexPort,
a user-session `org.bluez.obex` client with target `bip-avrcp`, the current Track
ImgHandle and Image1.GetThumbnail. One cancellable transfer is permitted per track,
with a 12-second bound. Track/player changes invalidate the transfer and cached
image. Missing support produces a concise artwork status; music and AVRCP controls
continue normally. No alternate Bluetooth audio profile is registered.

The reference BlueZ 5.82 installation has OBEX running but does not enable
experimental bluetoothd APIs. Bluetooth covers therefore require administrator
provisioning of experimental BlueZ/OBEX BIP support and a phone offering AVRCP cover
art before hardware verification. Argo does not edit bluetoothd configuration or
restart services to enable it. Merely having AVRCP track text does not establish
cover-art support. [LIVI's Bluetooth bridge](https://github.com/f-io/LIVI/blob/b8651d795e5f84871d7454ce25e6ff6fb79e03d5/native/livi-helperd/crates/livi-runtime/src/bt.rs)
exposes empty MPRIS metadata; its
CarPlay file-transfer artwork is not an A2DP artwork mechanism.

Artwork accepts bounded PNG/JPEG headers (at most 1 MiB encoded and 2048 pixels per
side); the UI handles decode failures with a music placeholder. The daemon owns
private runtime cache files, retiring them with their last metadata owner. A crash
may leave files until the runtime directory is cleared at logout. IPC v10 carries
only an opaque local cache reference, never embedded image bytes or phone URLs.
The UI rejects references outside the private cache pattern. Lua receives only
`hasArtwork`, not filesystem paths, images or retrieval permissions.

The release launcher defaults to `ARGO_AUDIO_BACKEND=pipewire`; explicit `disabled`
is still respected. Settings → Sound controls the actual default output's volume
and mute. Volume follows the drag and commits once on release. Host failures are
visible. Balance/fader/EQ appear only when the backend implements them.
The saved output is resolved before restoring any levels. An absent or ambiguous
saved output, or an unavailable desktop audio service, leaves Argo running with an
actionable Sound error. The saved output remains selected; volume, mute and test
tone are disabled so they cannot affect a different desktop default. Reconnect
the output and use Retry, or explicitly select another discovered output. Output
selection reads its current level without copying an old device's volume/mute.

References: [LIVI AA metadata at b8651d7](https://github.com/f-io/LIVI/blob/b8651d795e5f84871d7454ce25e6ff6fb79e03d5/src/main/services/projection/driver/aa/stack/channels/MediaInfoChannel.ts),
[BlueZ 5.82 MediaPlayer](https://github.com/bluez/bluez/blob/5.82/doc/org.bluez.MediaPlayer.rst),
[OBEX Image](https://github.com/bluez/bluez/blob/5.82/doc/org.bluez.obex.Image.rst) and
[OBEX Client](https://github.com/bluez/bluez/blob/5.82/doc/org.bluez.obex.Client.rst).

## Audibility, focus and lifecycle

Only one entertainment source is selected. Source selection waits for native
application of the audio change before confirming it in shared state. It first
pauses the previous Bluetooth player where supported and retires Argo's Bluetooth
links. A failed pause cannot leave music audible through those links. Before
Bluetooth routing is created, the AA engine acknowledges that its media channel
(channel 4) is gated. This gate multiplies the existing source gain and applies to
newly opened media streams too; navigation/speech/system channels keep their normal
focus and gain behavior. AA playback controls use the projection provider's
own transport, not the Bluetooth player's executor. Multiplex resolves its public
session identity back to the current native session. Input-channel binding
publishes playback controls, seek buttons and phone app shortcuts independently of
track metadata. The media-only buttons work with hidden or suspended video;
touch, navigation and rotary input still require their visible input owner.
The main player prefers Android's actual Play-pause toggle (85), as in current
LIVI, while explicit Play (126) and Pause (127) remain available to callers.
Success is delivery of the request, not proof a phone application obeyed; the UI
changes playback state only when the phone reports it.

IPC v10 retains playlist, shuffle, repeat, repeat-one and raw signed provider rating.
It expands the command mask to 16 bits and appends the navigation snapshot.
Install the matching client and daemon together. Rating
is retained without guessing a star or thumbs scale. Track/application changes
clear unrelated cached facts. Position is the last value reported by the phone;
metadata receive time also changes for artwork and battery, so it is not used as
a speculative playback clock.

CarPlay publishes optional iAP2 Now Playing title, artist, album, album artist,
genre, application/name identifiers, track identity, playback state and reported
position/duration. Negotiated iAP2 file transfer supplies bounded PNG/JPEG artwork
through the same private cache-reference boundary as AA. The receiver advertises
a consumer-control HID device; controls appear only after RECORD and a live
encrypted event channel. Play/Pause, explicit Play/Pause and Previous/Next send a
complete HID press/release pulse without activating or showing video. Optional
metadata or artwork failures do not tear down the media session. Power updates
can report phone battery and external power; external power is not inferred to
mean charging.

Each media provider owns its selection and command handlers. Queued operations
capture the provider lease, device and session; a replacement cannot inherit an
old button press. Switching to Bluetooth first confirms that projection media
gain is zero, while navigation, calls and system audio keep their normal policy.
Switching back retires Bluetooth routing before restoring the selected projection
media stream. Neither operation changes video focus or the native view.

The independently encoded wire fields follow aasdk revision
[`046b3b3`](https://github.com/f1xpl/aasdk/tree/046b3b381595509d0939fa84b14a90978f46ff63/aasdk_proto):
[InputEventIndication](https://github.com/f1xpl/aasdk/blob/046b3b381595509d0939fa84b14a90978f46ff63/aasdk_proto/InputEventIndicationMessage.proto),
[ButtonEvent](https://github.com/f1xpl/aasdk/blob/046b3b381595509d0939fa84b14a90978f46ff63/aasdk_proto/ButtonEventData.proto)
and [media key codes](https://github.com/f1xpl/aasdk/blob/046b3b381595509d0939fa84b14a90978f46ff63/aasdk_proto/ButtonCodeEnum.proto).
No external implementation is vendored.

Bluetooth audio follows the host's selected default output, including subsequent
default-output changes. Select that output in the desktop sound controls; Argo's
existing volume/mute controls continue to operate on it. Receiver ports are matched
to output channel positions. Unsupported channel layouts fail visibly rather than
creating guessed links. At most two non-lingering `pw-link` clients own the mono/stereo
links. They run without privilege, carry an Argo ownership tag, and use a parent-death
signal. Cleanup waits for clients to exit and confirms link retirement. Uncertain
cleanup prevents replacement routing. No second loopback or media stream is added.
The existing AudioService supplies Bluetooth's entertainment gain and navigation/
system ducking; PCM remains inside PipeWire.

An explicit connection request allows at most three profile-connection attempts,
with bounded calls and backoff. Disconnect, Forget and application closure revoke
queued work immediately at the IPC boundary. A new explicit Connect establishes a
fresh request generation. Player removal invalidates its source/session; late
commands are rejected by source ID, connected-player checks and request generation.
Music player/link disappearance does not destroy a healthy Wi-Fi AA session. Reconnecting
Bluetooth does not replace projection, acquire its video view or force Home onscreen.

## Shared state and extensions

`CachedMediaSessionService.register()` returns a provider lease. A provider publishes
only its own source set with a monotonically increasing update revision. Replacing
or closing one provider does not erase another's sources. Stale leases/batches and
stale source revisions are rejected; source IDs cannot collide between providers.
Device identity, source ID and session epoch are distinct. Missing track fields and
unknown playback/position/duration remain unknown rather than being synthesized.

The existing `argo_host.snapshot()` includes Bluetooth in `media.sources` and uses
the same `argo.host.read.v1` permission. Entries include optional display name,
metadata and supported command names; Lua remains read-only. Root `available` can
be true for live Bluetooth media with projection unavailable. Projection and phone
subsections retain their own projection-specific availability. Neither pairing
credentials nor PCM enter control IPC or Lua.

A new media provider must own a lease, invalidate disconnected sessions, implement
its advertised commands, and provide a real audibility transition through the
selection coordinator. Adding a source label alone is insufficient. Reserved local
and CarPlay kinds do not imply an implemented provider.

## Verification and limits

Focused Dart/Rust tests cover provider isolation, stale targets, native gate
acknowledgement, routing plans, cancellation generations, Lua read permissions and
existing AA lifecycle/view ownership. `tool/audio/test-music-routing.py` checks link
activation and client-exit cleanup on an isolated PipeWire server with virtual
nodes; it does not exercise a phone or mutate host audio routing.

Phone acceptance remains required: Bluetooth-only music, same-phone simultaneous A2DP/AA availability, track metadata in Media
and Lua, all supported playback controls, switching between Bluetooth and AA without
overlap, navigation ducking, disconnect/reconnect, and routine wireless cleanup
after authorization caches expire. Phone AVRCP/A2DP interoperability and long-run
routing behavior are not established by the virtual-node tests. AA covers/duration and
Bluetooth BIP transfers still require phone verification. Local-file playback remains unsupported. HFP and microphone acceptance limits are described below.

## Rollback

Stop the application and daemon before selecting the preserved AA bundle. The
narrow firewall grant remains usable by the older wireless launcher/helper calls.
To restore the desktop's automatic incoming Bluetooth routing, remove only Argo's
unchanged opt-in file and log out/in:

```bash
/usr/bin/python3 -I "$HOME/dev/argo/tool/audio/install-bluetooth-routing.py" --uninstall
```

The script refuses to overwrite or remove a customized file. Firewall grant removal
is the separate administrator uninstall documented in the wireless guide; no bonds,
NM profiles, audio drivers or system services are removed.

References: [BlueZ MediaPlayer1](https://bluez.readthedocs.io/en/latest/media-api/#mediaplayer1-hierarchy)
and [WirePlumber Bluetooth configuration](https://pipewire.pages.freedesktop.org/wireplumber/daemon/configuration/bluetooth.html).


## Bluetooth calls

Open **Phone** and select a paired device under **Phone & microphone**.
Press **Connect** to use hands-free calling. **Answer**, **Decline** and **End call**
appear in the media strip or on the open Phone page. Call controls wait for the native operation result;
unsupported phone commands remain errors. Dial/answer/hangup are never retried
automatically. Dial accepts the returned D-Bus call object path. PipeWire 1.4.2's
implementation returns this path even though its introspection XML omits the output
argument; interpreting it as an empty reply incorrectly reports failure after dialing.
If a command times out, check the phone before repeating it. Argo logs operation
IDs, actions and acceptance status, without dialed numbers or contact names.

The installed `Dial(number)` API exposes no SIM inventory or selection argument.
Single-SIM and dual-SIM phones use their own calling-subscription policy. Configure
the default calling SIM on the phone, or respond to any phone-side selection prompt.
Argo neither guesses a SIM from call objects nor retries dialing on another SIM.
There is no conference management or emergency-calling assurance.

The native controller uses the session-bus service `org.pipewire.Telephony`,
provided by WirePlumber's PipeWire Bluetooth backend. `AudioGateway1`, `Call1` and
`AudioGatewayTransport1` supply dialing, call state, answer/hangup and SCO
activation. This API is available in the inspected PipeWire 1.4.2/WirePlumber 0.5.8
installation. Argo does not run oFono, register a competing HFP profile, or change
system Bluetooth roles. Pairing and calling do not need AA identity or a live
projection session. NetworkManager is outside the call path.

HFP connection setup/recovery permits at most three profile requests per explicit
Connect, with increasing five-second backoff. Disconnect, Forget and app closure
revoke that request. A new Connect resets the budget. An unavailable phone does
not retain live caller state. Calls are scoped to the selected adapter/device,
PipeWire service owner and an object lifetime revision; ambiguous links through
another adapter are rejected. ObjectManager removals invalidate old call targets.

Argo activates the existing SCO transport and creates two owned `pw-loopback`
processes: phone receive → default host output, selected microphone → phone
transmit. PipeWire's audio-gateway profile can expose A2DP and SCO together; Argo
does not force profile changes. Existing SCO links owned by another audio client
are a visible conflict, not permission to add duplicate playback. Route readiness
requires observed PipeWire links. Route setup has three attempts; **Retry call
audio** is available after correcting a missing input or route conflict.

Calls acquire communication focus in the existing AudioService. This applies the
normal ducking policy without selecting Bluetooth entertainment, disconnecting AA
or rebuilding its view. The wpctl backend currently uses the desktop default
output; change that output through desktop audio settings. Stream processes are
terminated and reaped before releasing microphone ownership. Uncertain microphone
cleanup fails closed until daemon restart.

## Contacts and recent calls

In **Phone**, open **Contacts** or **Recents** and select the import button. Approve Bluetooth contact/call-history sharing on the phone if prompted.
Argo uses the installed BlueZ OBEX session-bus service (`org.bluez.obex`), its
`PhonebookAccess1` PBAP interface, and the same selected adapter and paired phone
as call control. It requests the phone's internal address book (`int/pb`) or
combined history (`int/cch`). SIM phonebooks and SIM attribution are not exposed.
Phone support and sharing permissions determine availability; HFP call control
does not require PBAP to succeed.

Imports are explicit, with no background synchronization or automatic retry.
Pages contain at most 40 records, browsable through offset 1000. Search filters the
current page. Only vCard 3.0 names and up to three unambiguous telephone numbers
per record are retained; photos, extensions, encoded fields and non-UTF-8 cards
are unsupported. Selecting a number fills the dial field; **Call** is separate.
Recent calls retain the phone-provided order. Argo does not infer timestamps,
direction or SIM identity, and does not maintain its own historical call log.

Each import has a 35-second bound. **Cancel import**, **Clear**, Disconnect,
Forget, loss of the call connection and Quit clear the memory cache and stop owned
OBEX work. A private runtime directory holds the downloaded page only while it is
processed; normal completion and cancellation remove it. Downloads are limited
to 256 KiB per page and serialized entries to 16 KiB inside the existing bounded
IPC10 control snapshot. The separate instrument-display permission `argo.calls.recent.read.v1` provides display labels from the current recent-calls page. The shared host snapshot and diagnostic logs omit call history.
Daemon crashes can leave a private temporary directory under `$XDG_RUNTIME_DIR`;
it contains personal data and can be removed after the daemon has stopped.
Unconfirmed OBEX cleanup blocks further imports until daemon restart.

PBAP interoperability and phone-side permission behavior still require hardware
acceptance. A previous phone call may appear after importing recent calls if the
phone shares its history; terminal diagnostics do not reconstruct that history.

## Shared microphone and USB ADC

Attach the USB ADC and select its source, or its prepared mix source, under
**Settings → Sound → Voice input** or under **Phone → Phone & microphone**. The preferred PipeWire
`node.name` is saved as `connectivity.microphoneInput`. A missing preferred input
never silently falls back to another microphone. With no saved selection, a sole
available non-Bluetooth input can be selected automatically. Microphone mute is
session-local and applies to both providers. Input changes require capture to stop.

The AA microphone descriptor retains `available_while_in_call=true`, matching the
established discovery contract and the pinned LIVI reference. This protocol
advertisement does not grant concurrent access to the host input: capture requests
still require the selected input and the shared native lease.
A single native lease prevents simultaneous AA/HFP capture. For multichannel ADCs,
PipeWire performs mono conversion for the selected source. Choose a dedicated mix
node when channel weights, AUX channel mapping or pre-processing are needed;
Argo does not configure the ADC or infer its wiring. Verify the intended channels
on the real ADC before use. Argo does not add acoustic echo cancellation, noise
suppression or beamforming. A prepared PipeWire input may provide that processing.

AA uses channel 9, 16 kHz mono signed 16-bit PCM and 20 ms frames. An open request
may arrive immediately after ChannelOpen without a separate AV setup exchange;
the sole advertised PCM format remains authoritative. An explicit setup still
validates the requested codec. Missing/occupied host capture returns a microphone
OPEN failure while projection continues, and an early close is acknowledged.
An open request
succeeds only after capture produces a complete frame. The native session sends
OPEN response/START and encrypted audio through the existing serialized AA
transport. A bounded credit window follows the phone's acknowledgements, drops
live capture frames when no credit exists, and closes stalled capture after five
seconds without acknowledgements. Partial reads survive cancellation; missing PCM
has a separate two-second bound. STOP closes capture, without ending projection.
Mute sends silence. USB and wireless use the same path; media is never carried in
control IPC or exposed to Lua. The microphone is advertised as unavailable while
an HFP call owns it.

For HFP, mute removes the owned microphone transmit route; receive audio remains
available after routing updates. Disconnect/Forget, phone/player disappearance
and Quit stop owned capture. Neither AA Exit nor hiding video is a microphone
or call disconnect command.

Physical ADC capture, channel mix, echo behavior, HFP codec interoperability and
full-duplex audio need hardware acceptance. The inspected Mu had no input source
attached. Automated PCM and private D-Bus tests do not establish microphone levels,
phone speech recognition or actual call audio.

Protocol references: BlueZ 5.82 [PBAP API](https://github.com/bluez/bluez/blob/5.82/doc/org.bluez.obex.PhonebookAccess.rst)
and [OBEX session ownership](https://github.com/bluez/bluez/blob/5.82/obexd/client/session.c); PipeWire [telephony implementation](https://github.com/PipeWire/pipewire/blob/1.4.2/spa/plugins/bluez5/telephony.c)
and [audio-gateway nodes](https://github.com/PipeWire/pipewire/blob/1.4.2/spa/plugins/bluez5/bluez5-device.c),
revision `1.4.2`; LIVI microphone channel/protobuf definitions at revision
`b8651d795e5f84871d7454ce25e6ff6fb79e03d5`. Implementations and credentials are not vendored.

## Android Auto video codecs

H.264 is the default offer. Set `ARGO_ANDROID_AUTO_HEVC=1` in the daemon terminal
before launch to additionally offer HEVC/H.265. H.264 remains configuration index 0
and HEVC index 1; Argo validates the phone's codec and configuration selection and
reports it in the existing IPC10 video descriptor. The selected codec is fixed for the AA session, including stream stops and
presentation suspension. A different codec requires a new connection. This does not implement automatic reconnection in a different
codec after rejection; disable the offer and start a new explicit connection to
return to the H.264-only path.

Use the matching native-view library from the release: its GStreamer `parsebin`
identifies H.264/H.265 before `decodebin`, followed by the existing bounded BGRx
presentation path. The daemon checks for an H.265 parser and known decoder factory
before advertising HEVC. Factory availability is not proof that every profile,
resolution or driver works. On the reference Mu, synthetic 1280×720/30 H.265 Main
and H.264 streams decoded through this path; H.265 selected Intel `vah265dec`.
Phone-selected HEVC and on-screen HEVC projection still require acceptance.

The video feed caches bounded parameter sets: SPS/PPS for H.264 and VPS/SPS/PPS
for HEVC, replayed in order to a recreated native consumer. Cache and codec state
are owned by one session and discarded before a replacement. Presentation, native
view identity, audio clocks and audio formats are unchanged. HEVC is not a promise
of 1080p60 interoperability or zero-copy presentation.

Codec fields/configuration-index behavior follow the pinned LIVI
[discovery builder](https://github.com/f-io/LIVI/blob/b8651d795e5f84871d7454ce25e6ff6fb79e03d5/src/main/services/projection/driver/aa/stack/session/ServiceDiscoveryBuilder.ts)
and [session handler](https://github.com/f-io/LIVI/blob/b8651d795e5f84871d7454ce25e6ff6fb79e03d5/src/main/services/projection/driver/aa/stack/session/Session.ts).

AA wire negotiation defaults to 1.1 for compatibility. The optional
`ARGO_ANDROID_AUTO_PROTOCOL_VERSION=1.7` requests the publicly referenced newer
wire version; the daemon logs the phone's returned major/minor. A higher protocol
number does not itself add channels or UI features. Phone-app and AndroidX Car App
SDK release numbers use separate version schemes. Wire versions beyond 1.7 are
not implemented from unverified assumptions.

## Dashboard strip and volume

The dock's Media shortcut shows/hides a rounded floating surface directly below
projection. It occupies the available space between projection and dock with small
vertical margins and a 2.5% inset on each side; its height is not capped at 56 logical
pixels. Projection and dock allocations remain unchanged. It presents the selected MediaSessionService source's artwork beside
a two-line title/artist area, with centered supported playback commands. Pull up
anywhere on the compact surface to expand that same surface continuously; its artwork, metadata,
position/duration and source choices use the same service. Unknown fields remain
unknown and unsupported commands are omitted. Pull down anywhere in the panel,
including over a control, to collapse; small movement still permits a tap.
Height follows the finger before release, compact/expanded content crossfades,
and distance plus velocity chooses the final position.
Apps → Media opens the same Now Playing content. Both surfaces use large supported transport controls, a source picker, artwork, reported progress and optional playlist/mode/phone facts. Devices links open the shared physical-device hub; Media has no separate radio/profile connect or disconnect controls.

The strip toggle and expanded panels are independent of AA Exit, which navigates
to Media while retaining the session. Home resumes that session. Opening a panel
does not change entertainment-source selection or projection focus; selecting a
source explicitly uses the existing audio ownership policy.

The slim meter beside the inset speaker shows current output volume (empty while
muted/unavailable). Tap the dock volume control to mute, or drag vertically from its current level for
live relative adjustment. Its floating indicator disappears on release/cancel;
changes already heard are retained. Accessibility increase/decrease adjusts five
percentage points. AudioService and the selected host output own volume capability;
the control is disabled when that backend is unavailable.

The collapsed floating surface overlays the extended projection View Area. Its slot
remains reserved in AA's Safe Area even when hidden, so toggling media never changes
phone geometry or the native view. See [View Area and Safe Area](configuration.md#view-area-and-safe-area)
for negotiation, manual insets and next-connection behavior.

## Current media protocol references

The media integration was reviewed against LIVI Rust revision
[`34ae05e`](https://github.com/f-io/LIVI/tree/34ae05e14df68f12d06cde0589f27d6d5b449ddb).
CarPlay references include its
[consumer HID reports](https://github.com/f-io/LIVI/blob/34ae05e14df68f12d06cde0589f27d6d5b449ddb/native/crates/livi-cp/src/hid.rs)
and [iAP2 Now Playing messages](https://github.com/f-io/LIVI/blob/34ae05e14df68f12d06cde0589f27d6d5b449ddb/native/crates/iap2-csm/src/messages/now_playing.rs).
The AA implementation independently encodes protocol fields and key numbers;
the GPL CarPlay component retains the LIVI notices and corresponding source.

## AirPlay 2 music

Put the iPhone and the head unit on the same multicast-capable network.
Select **AirPlay** in Argo's Media page, then choose **Argo Music** in the
iPhone audio output picker. Control playback on the iPhone. Argo applies
music volume and audio focus, and stops the receiver when you switch sources
or quit. This audio receiver uses the existing network.

The Standard bundle provides `bin/argo-airplay-audio`. The host needs Shairport
Sync 4.3.7 with AirPlay 2, Avahi and stdout support, the NQPTP 1.2.4 clock
service, Avahi, PipeWire and the GStreamer base, good and PipeWire plugins.
Both version outputs must report the same clock interface (`smi10` for this
pair). NQPTP owns UDP 319/320. See the [Shairport build dependencies](https://github.com/mikebrady/shairport-sync/blob/4.3.7/BUILD.md)
and [NQPTP installation](https://github.com/mikebrady/nqptp/tree/1.2.4).

For a source installation, run these commands in the Shairport tree after
installing its dependencies. Then verify the clock service and bundled helper.

```sh
autoreconf -fi
./configure --with-airplay-2 --with-avahi --with-ssl=openssl --with-stdout
make -j2
install -Dm755 shairport-sync "$HOME/.local/bin/shairport-sync"
export ARGO_SHAIRPORT_SYNC="$HOME/.local/bin/shairport-sync"
"$ARGO_SHAIRPORT_SYNC" -V
nqptp -V
systemctl is-active nqptp avahi-daemon
"$ARGO_WIRELESS_BUNDLE/bin/argo-airplay-audio" --probe
```

For a managed release, put `ARGO_SHAIRPORT_SYNC` in the `environment` object of
`~/.config/project-argo/deployment.json` if the service needs an explicit executable
path. Source builds can also set `ARGO_AIRPLAY_AUDIO_HELPER` to the helper executable.
Set `ARGO_AIRPLAY_AUDIO=0` to disable this source.

## Spotify Connect

On Linux, Media can use Spotify Soloist to play directly over Wi-Fi or Ethernet.
Choose **Spotify Connect · Argo** in Media, then select **Argo** in the Spotify
app's device picker on the same network. Argo displays the current track and
offers the playback controls reported by Spotify. Calls and guidance adjust
only this audio stream. Selecting another source stops the receiver.

1. Install the current official Soloist binary in `~/.local/bin` or
   `/usr/local/bin`. Generate your personal Soloist API key with a Premium
   account. Each Soloist build expires 90 days after its build date.
   [Spotify setup and downloads](https://developer.spotify.com/documentation/soloist/tutorials/getting-started)
2. Save the key on its own line in
   `~/.config/project-argo/spotify/soloist.key`. Set the file mode to `600`.
   Use your XDG config directory if customized.
3. With PipeWire, pipewire-pulse, WirePlumber, `pw-loopback`, `pactl` and
   `socat` installed, run `tool/audio/spotify/install` once as the desktop
   user and restart Argo. The per-user socket starts the receiver on demand,
   including when the IVI simulator has an isolated CAN network.
   To disable it, run `systemctl --user disable --now argo-spotify.socket`
   after switching media sources.

In **Car → Sound**, set **Maximum startup volume** for all audio sources.
The default is 30%. A quieter output or mute stays in effect, and you can turn
the volume up after startup. Enable **Resume Spotify on startup** to fade in
the last playing track or episode from its saved position. A paused session
stays paused. Argo keeps the checkpoint in your local state directory.

For lossless playback, use a Premium account and select **Lossless** in the
connected device's media quality settings in Spotify. Soloist supports up to
24-bit/44.1 kHz. The local amplifier, output device and PipeWire sample-rate
configuration determine the final output. [Spotify Soloist](https://github.com/spotify/soloist)

### Search and library on the head unit

1. Create a Web API app in your [Spotify Developer Dashboard](https://developer.spotify.com/dashboard).
   Register the exact redirect URI `http://127.0.0.1:43821/callback`. In Development Mode
   the app owner needs Premium. Add any additional listeners to the app's user list.
2. Save the **Client ID** on one line in `~/.config/project-argo/spotify/client-id`
   (or under your XDG config directory). The PKCE flow uses this public identifier;
   the client secret stays in the Spotify dashboard.
3. Run `tool/audio/spotify/install` as your desktop user. Open Spotify in Argo Media,
   choose the sign-in action, and approve access in the browser **on the same host**.
   Use the same Spotify account you paired to the Soloist receiver.
4. Choose a playlist or liked song, or search for a track, album or playlist on
   the head unit. In the expanded player, tap the circled plus to add the current
   track to Liked Songs. A checkmark means it is saved. Tap it to remove the track.
   Existing accounts may need to approve library editing once. Catalog requests
   use the host's network even in the IVI simulator.

Soloist supplies the current album cover even when the Spotify library is signed out.
Library lists, saved tracks and search show the artwork supplied by the Web API.
The host caches up to 128 JPEG or PNG images in the per-user runtime directory.

Argo stores the library grant in the owner-only file `spotify/library-session.json`
beside the client ID. Signing out of the library removes this grant. Spotify also
lets you revoke the app from your [account's app settings](https://www.spotify.com/account/apps/).
To disable the library host, run
`systemctl --user disable --now argo-spotify-catalog.socket` and
`systemctl --user stop argo-spotify-catalog.service`.
