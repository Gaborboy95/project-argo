# Compatibility and limitations

## Implemented functionality

| Area | Current behavior |
|---|---|
| Application | Retained module navigation, typed persistent settings, diagnostics and lifecycle cleanup. |
| Voice/calls | PipeWire HFP call control and owned duplex routes; shared selected microphone, mute and AA PCM capture. Explicit PBAP contacts/recent-call import. Physical ADC and PBAP phone acceptance pending. |
| Appearance | Material 3 light/dark/system modes, seed color and persisted host control size; shared native-page background. |
| Projection | Wired AOAP/USB and wireless Bluetooth bootstrap/TCP into the same Android Auto engine. H.264 default; opt-in HEVC and protocol 1.7 negotiation await phone acceptance. |
| CarPlay development | Real wired MFi/AirPlay, IHS video and touch confirmed; opt-in supervised daemon and persistent pairing implemented. Automatic USB lease and one visible replug cycle confirmed; Spotify audio and pause/resume confirmed with a configured Corsair input and Dzsibilee output; Siri, clear two-way calls and music restoration confirmed; echo processing and shared microphone mute/unmute confirmed; dedicated CarPlay settings, shared microphone selection and managed stop/start are implemented and deployed; wireless audio and long-running coexistence need hardware testing. [Scope and physical checks](carplay.md). |
| Navigation | Android Auto text guidance and wired/wireless CarPlay iAP2 guidance on the Media page. Synthetic protocol and UI coverage includes route changes, rerouting and disconnection. Physical acceptance of the new guidance and shortcut controls is pending. |
| Media | Native video/PCM, touch, AA and Bluetooth metadata, bounded AA artwork and optional BlueZ BIP covers, Bluetooth and AA playback controls, provider-owned source selection and read-only Lua state. |
| Dashboard | Negotiated View Area/Safe Area, projection behind floating media above the dock; measured 4:3 layout, stationary dock/media slot, centered app grid, shared Media/Climate/Apps panels and generic vehicle-backed climate with labelled simulation. |
| Camera | External API 1.0 client, sealed-frame native presentation, guided real calibration jobs, software surround/orbit, separate-track recording/replay controls, source-aware perception status, and normalized reverse/PDC/optional-indicator arbitration. Maintained basic rear capture is the standard default; surround is optional. Physical IHS picture, UI calibration accuracy and vehicle-trigger acceptance remain pending. |
| Presentation | AA Exit returns to Media without ending the session; Home requests video focus on that same session. |
| Connectivity | Shared BlueZ pairing, selected-phone admission, NM-owned AP, selectable 2.4/5 GHz band, bounded retries and explicit stop. |
| Vehicle | Generic/external profiles, synthetic scenarios, normalized signals and opt-in Linux SocketCAN. |
| Host audio/power | Default-sink volume/mute via wpctl; policy and capability reporting; opt-in systemd power backend. |

## Standard Edition stabilization

The Standard Edition milestone is **in progress, not a packaged release**.
The current implementation checkpoint covers these failure paths:

- Native CarPlay activation admits its command batch before committing state;
  disconnect and failed terminal touch release use queue-independent cancellation.
  Unsupported rotary and button input returns an error.
- Projection/video state publishes independently of audio. Audio reconciliation
  coalesces state, limits native gain work, reports retryable degradation, and
  releases obsolete owners independently. Failed focus acquisition rolls back its
  unreturned owner. Audio status changes retain the native view identity.
- `SurroundJob` owns each run's ID, rejects overlapping runs, ignores late replies
  after cancellation, and preserves timeout through bounded cleanup. This does
  not complete calibration/model workflow acceptance.
- Veloce's installer now verifies the manifest/signature/digest of a bounded
  private staged snapshot. It does not yet have complete descriptor-relative
  filesystem race defenses, cross-isolate installation serialization, or a
  process-death replacement journal. See Veloce's installer trust assumptions.

The continuation adds typed camera selection with basic as the default, generic
reverse composition, separate standard/surround entry points and native builds,
basic mode/orientation controls, projection-switch recovery, phone ducking,
microphone-owner reporting, shared UI primitives, resumable setup and a read-only
doctor. Model polling no longer drops foreground actions; guided mat forms are
template-specific. See [the exact implementation limits](standard-edition.md).

Physical setup/camera/model acceptance and public-release qualification remain
open. Some legacy optional diagnostic views retain their original layout. No new
physical acceptance follows from these changes. The Veloce concurrency/crash
assumptions above remain in force.

## Tested configurations

Wireless Android Auto startup and AP band selection have been tested on the
LattePanda Mu running Debian 13, KDE Wayland, BlueZ 5.82 and NetworkManager 1.52.1,
with the MediaTek MT7922/mt7921e radio. The phone completed authenticated RFCOMM,
WPP 6.0 negotiation and projection startup. Device/interface names are discovered;
they are not fixed application constants.

Wired Android Auto picture/audio and native renderer output have been exercised
on Linux, including Ubuntu 24.04 VMware with Wayland/EGL IHS and GStreamer 1.24.2.
Wired operation on the Mu uses the native GstSystemClock audio selection. Wired
metadata has reached the Lua host snapshot. These results do not establish every
phone/OS combination or all optional metadata fields.

The previous patched Wayland-EGL IHS build has bounded renderer stability
coverage. IHS 3.1.0 includes the sampler fix and upstream buffer-retirement handling. See the
[build reference](../tool/projection/README.md#building-ihs-for-development).
A short renderer run is not long-term phone/media endurance validation.

The dashboard has widget coverage at multiple 4:3 sizes (including 2000×1500),
fractional DPRs, and short landscape windows. Native IDs and physical rectangles
survive media toggles, modal sheets and control-size changes; modal gesture
cancellation, tap-versus-drag arbitration, temperature clamps, panel replacement
and AA Exit/resume have automated coverage. Auto-connect persistence and explicit
stop suppression have focused controller coverage. The real Mu renderer
previously produced a 2048×1152 projection region in a measured 2048×1536 IHS/Wayland
buffer at 125% scaling. Phone touch alignment, modal occlusion during live AA,
physical volume dragging and controlled 720p/1080p picture comparisons still need
hardware acceptance. AA media-key delivery and the continuous floating-panel drag
have automated coverage; phone-app playback responses and physical drag feel remain
hardware checks. No zero-artifact or phone-endurance claim follows from these
geometry tests.

The Mu USB capture path has delivered 1920×1080 at 30 fps through the native
shared-memory ring, with explicit Stop releasing V4L2 and owner disconnect exiting
the daemon. Camera tests cover IPC bounds, stable identities, stale/retry timing,
slot guards, manual navigation and native-view retention. Live IHS camera picture,
physical orientation, unplug/stall recovery, multiple identical devices and
endurance remain hardware acceptance items. See the [camera guide](../tool/camera/README.md).

## Experimental and untested behavior

Bluetooth music has automated provider/control/gate coverage and an isolated
PipeWire link-lifetime check. The inspected reference desktop uses BlueZ 5.82,
PipeWire 1.4.2 and WirePlumber 0.5.8. Actual phone reception, command support,
AA/Bluetooth audibility switching and focus require hardware acceptance. The
installation-time polkit grant also requires deployed verification after cached
authorizations expire; source validation tests do not establish installed policy.
AA artwork, Bluetooth BIP artwork and network-credential reuse need phone
verification. No new startup-latency result is established by automated tests.
BlueZ experimental artwork APIs are disabled in the inspected installation.
See [Media sources](media.md) for the opt-in and limitations.


Wireless availability is detected automatically; admission remains experimental. See the canonical
[security policy](wireless.md#security-and-admission) for its identity-binding
limitation and the [network policy](wireless.md#projection-network) for NAT and
firewall behavior. External AA identity is required; format and ownership are in
[configuration](configuration.md#projection).

Established wireless AA has survived Exit → Media beyond the setup deadline on the
Mu, and Home has resumed that same session. The wireless receive-liveness watchdog
has controlled-time regression coverage, including a real loopback TCP peer that
keeps draining requests without replying or closing, heartbeat-only suspended
operation, and cancellation/replacement. Hardware silent-loss detection and cleanup
latency remain unverified. The corrected Exit input path and multi-touch gestures have phone coverage. Reconnect endurance, phone app
internet access and fresh wired regression remain hardware acceptance work. A recent Mu/Samsung Galaxy S23 Ultra connection at 1280×720/30 reached video,
audio, metadata and healthy heartbeats while management Ethernet remained connected.
1920×1080/60 attempts on that setup closed before stream start. Resolution and
refresh-rate effects have not been isolated individually; 1080p30 and 720p60 need
separate acceptance. Local HEVC decoder coverage is described in [video codecs](media.md#android-auto-video-codecs).

Hardware-dependent gaps include DRM/KMS fallback retirement, zero-copy decode,
SHM hosts without real buffer grants, keyboard-leave gesture cancellation and
broad GPU/phone interoperability. Windows/macOS are not validated native AA hosts;
the stock Flutter GTK runner lacks the IHS platform-view contract.

## Unsupported features

- Persistent contacts/history storage, SIM selection and conference control.
- CarPlay and a general local-media player.
- Wallpaper/shaders and automatic vehicle day/night appearance policy.
- Argo-rendered Lua UI extension registries; host-state reads do not create UI.
- Portable PipeWire balance/fader/EQ/output-routing mutations in the wpctl backend.
- Vehicle-specific protocols, production power policy, unattended pre-login startup or an unlimited connection supervisor.

AA microphone capture is implemented; physical ADC mixing and HFP duplex audio are
not yet hardware-verified. See [voice input](media.md#shared-microphone-and-usb-adc). Declared vehicle
capabilities do not install hardware backends. CAN reception cannot continue while
host suspend quiesces its transport; physical wake is a platform responsibility.

## Graphical deployment

Systemd user units, readiness/Quit integration, versioned releases and atomic
selection are implemented for KDE Wayland. Startup phone connections are saved,
with a default-on application auto-connect switch for the last paired phone. Additional
profile-specific deployment requests remain opt-in. They use existing controllers and
bounded retries; they do not add a Bluetooth stack or change AA presentation.
Local KDE service readiness, idle shutdown, active release switching/rollback and
bounded idle crash recovery have been checked. Login/logout with active phone
audio, crash recovery with an active AP, and
phone-profile startup interoperability require hardware acceptance. A retained
firewall ownership record deliberately blocks replacement after uncertain cleanup.
See [setup](setup.md#graphical-session-deployment) for controls and recovery.

View Area/Safe Area has automated coverage for measured aspect fitting, IPC,
configuration freezing and native crop copies. The current extended viewport and
phone UI safe-inset behavior have not yet been verified on the Mu. Test map rendering
behind the collapsed media surface, important AA controls above it, touch alignment,
and AA Exit → Media → Home using the same session before accepting the layout.

Climate has automated manifest, provenance, command/feedback, timeout, debounce and
dashboard coverage. Real vehicle actuation requires an external integration with
climate metadata, normalized feedback and permitted writes; no hardware climate
integration has been validated by this pass.

The continuation also implements selected-camera model readiness, interruptible
model download/benchmark, native benchmark/capture admission, calibration job
generations, per-camera review/undo and protected collection cleanup. Setup now
includes stable output selection, a quiet tone, native microphone level test,
full-screen corner targets and reverse-aware camera preview. Synthetic/Flutter
checks cover these paths; no new physical acceptance is implied.
