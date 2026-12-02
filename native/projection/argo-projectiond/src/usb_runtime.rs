#![cfg(feature = "linux-usb")]

use std::collections::HashSet;
use std::time::{Duration, Instant};

use futures_lite::StreamExt;
use nusb::hotplug::HotplugEvent;
use nusb::{DeviceId, DeviceInfo};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::{AbortHandle, JoinHandle, JoinSet};

use crate::daemon_state::ProjectionRuntimeSnapshot;
use crate::host_control::{Command, HostControl};
use crate::readiness::StopReason;
#[cfg(test)]
use crate::session::AndroidAutoSessionEngine;
use crate::session::{
    AndroidAutoTransport, VersionNegotiationError, VersionResponse, negotiate_version,
};
use crate::usb::nusb_backend::{
    UsbAaTransport, is_accessory, is_candidate, request_accessory_mode,
};
use crate::usb::{UsbConnectionState, UsbConnectionStateMachine, UsbDeviceKey};

const SETUP_TIMEOUT: Duration = Duration::from_secs(10);

enum WorkResult {
    BeforeStart {
        key: UsbDeviceKey,
        version: u16,
        acknowledged: oneshot::Sender<bool>,
    },
    Aoap {
        key: UsbDeviceKey,
        result: Result<u16, String>,
    },
    Version {
        key: UsbDeviceKey,
        result: Result<(u16, u16), String>,
    },
}

struct ActiveSession {
    id: DeviceId,
    cancel: watch::Sender<Option<crate::readiness::StopReason>>,
    task: JoinHandle<()>,
}

impl ActiveSession {
    async fn stop(self, reason: crate::readiness::StopReason) {
        self.cancel.send_replace(Some(reason));
        let _ = self.task.await;
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
enum Discovery {
    #[default]
    Idle,
    Attached,
    Selected(String),
}

impl Discovery {
    fn claim(
        &mut self,
        control: &HostControl,
    ) -> Option<(Self, tokio::sync::OwnedSemaphorePermit)> {
        if *self == Self::Idle {
            return None;
        }
        let permit = control.session_lease.clone().try_acquire_owned().ok()?;
        Some((std::mem::take(self), permit))
    }
}

/// Owns USB discovery, explicit connection requests, and the active session.
pub async fn run(
    state_tx: watch::Sender<ProjectionRuntimeSnapshot>,
    mut shutdown: watch::Receiver<bool>,
    control: HostControl,
) -> Result<(), String> {
    let mut watcher = nusb::watch_devices().map_err(|error| error.to_string())?;
    let (work_tx, mut work_rx) = mpsc::channel(8);
    let mut lifecycle = UsbConnectionStateMachine::default();
    let mut active_session: Option<ActiveSession> = None;
    let mut probes = JoinSet::new();
    let mut probe: Option<(DeviceId, AbortHandle)> = None;
    // Failed enumerations stay parked even if another phone is subsequently
    // tried. Removal clears the entry; no retry timer can issue AOAP requests.
    let mut attempted = HashSet::new();
    let mut owner = None;
    let mut commands = control.commands.subscribe();
    let mut enabled = control.projection_enabled.subscribe();
    let mut client_closed = control.connectivity.client_closed.subscribe();
    let mut was_enabled = *enabled.borrow_and_update();
    let mut discovery = if was_enabled {
        Discovery::Attached
    } else {
        Discovery::Idle
    };

    crate::daemon_log!(
        Info,
        "usb-runtime",
        "argo-projectiond: Linux USB hotplug watching started"
    );
    let mut cleanup_tick = tokio::time::interval(Duration::from_millis(250));
    let result = loop {
        let deadline = match lifecycle.state() {
            UsbConnectionState::WaitingForAccessory { deadline, .. } => Some(*deadline),
            _ => None,
        };
        tokio::select! {
            biased;
            _ = shutdown.changed() => break Ok(()),
            retired_client = gate_changed(&mut enabled, &mut client_closed) => {
                let current = *enabled.borrow_and_update();
                if current == was_enabled && !retired_client { continue; }
                was_enabled = current;
                discovery = if current { Discovery::Attached } else { Discovery::Idle };
                if current && !retired_client { continue; }
                if let Some(session) = active_session.take() {
                    if !session.task.is_finished() && session.cancel.borrow().is_none() {
                        attempted.remove(&session.id);
                    }
                    session.stop(StopReason::PowerDown).await;
                }
                if let Some((id, handle)) = probe.take() && !handle.is_finished() {
                    attempted.remove(&id);
                    handle.abort();
                }
                probes.abort_all();while probes.join_next().await.is_some(){}
                while let Ok(result)=work_rx.try_recv(){handle_work_result(result,&mut lifecycle,&state_tx);}
                lifecycle.reset();
                owner.take();
            },
            _ = cleanup_tick.tick() => {
                if active_session.as_ref().is_some_and(|s: &ActiveSession| s.task.is_finished()) {
                    if let Some(session) = active_session.take() { let _ = session.task.await; }
                    // A fast failure may finish cleanup before the loop reads
                    // its queued report. Publish it while USB still owns state.
                    while let Ok(result) = work_rx.try_recv() { handle_work_result(result, &mut lifecycle, &state_tx); }
                    owner.take();
                }
                if owner.is_some() && active_session.is_none() && probes.is_empty() && work_rx.is_empty()
                    && !matches!(lifecycle.state(), UsbConnectionState::WaitingForAccessory { .. }) { owner.take(); }
                // Retain a selected Connect across lease contention. Once another
                // session replaces its snapshot it is no longer the same intent.
                if let Discovery::Selected(id) = &discovery && !reconnectable(&state_tx.borrow(), id) {
                    discovery = Discovery::Idle;
                }
                if owner.is_none() && *enabled.borrow() && let Some((request, permit)) = discovery.claim(&control) {
                    let inventory = tokio::select! { biased;
                        _ = shutdown.changed() => break Ok(()),
                        result = nusb::list_devices() => result,
                    };
                    match inventory {
                        Ok(mut devices) if *enabled.borrow() => {
                            let selected = devices.find(|info| {
                                (is_candidate(info) || is_accessory(info)) && match &request {
                                    Discovery::Selected(id) => usb_id(info.id()) == *id,
                                    _ => !attempted.contains(&info.id()),
                                }
                            });
                            if let Some(info) = selected {
                                owner = Some(permit);
                                if matches!(request, Discovery::Selected(_)) {
                                    lifecycle.reset();
                                    attempted.remove(&info.id());
                                }
                                connected(info, &mut lifecycle, &state_tx, &work_tx, &mut active_session,
                                    &mut probes, &mut probe, &mut attempted, &control);
                            }
                        }
                        Ok(_) => {}
                        Err(e) => {
                            if matches!(request, Discovery::Selected(_)) {
                                let detail = format!("USB discovery failed: {e}; press Connect to retry");
                                control.connectivity.progress("failed", detail.clone());
                                publish_failure(&state_tx, detail);
                            }
                            crate::daemon_log!(Warn, "usb-runtime", "USB discovery failed: {e}");
                        }
                    }
                }
            },
            event = watcher.next() => match event {
                Some(HotplugEvent::Connected(info)) => {
                    if owner.is_none() && *control.projection_enabled.borrow() && (is_candidate(&info) || is_accessory(&info)) { owner = control.session_lease.clone().try_acquire_owned().ok(); }
                    if owner.is_some() { connected(
                    info, &mut lifecycle, &state_tx, &work_tx, &mut active_session,
                    &mut probes, &mut probe, &mut attempted, &control); }
                },
                Some(HotplugEvent::Disconnected(id)) => {
                    attempted.remove(&id);
                    if owner.is_none() {
                        lifecycle.removed(&format!("{id:?}"));
                        state_tx.send_if_modified(|s| {
                            if s.device.as_ref().is_some_and(|d| d.id == usb_id(id)) {
                                *s = ProjectionRuntimeSnapshot::default();
                                return true;
                            }
                            false
                        });
                        continue;
                    }
                    let waiting = matches!(lifecycle.state(), UsbConnectionState::WaitingForAccessory { .. });
                    if lifecycle.removed(&format!("{id:?}")) {
                        if waiting {
                            crate::daemon_log!(Debug, "usb-runtime", "original USB device removed; waiting for Android accessory");
                        } else {
                            if probe.as_ref().is_some_and(|(current, _)| *current == id)
                                && let Some((_, handle)) = probe.take() { handle.abort(); }
                            if active_session.as_ref().is_some_and(|session| session.id == id)
                                && let Some(session) = active_session.take() { session.stop(StopReason::PowerDown).await; }
                            state_tx.send_replace(ProjectionRuntimeSnapshot::default());
                            owner.take();
                            crate::daemon_log!(Info, "usb-runtime", "Android Auto USB device removed; session cleared");
                        }
                    }
                }
                None => break Err("USB hotplug stream ended".to_owned()),
            },
            Some(result) = work_rx.recv() => { if owner.is_some() { handle_work_result(result, &mut lifecycle, &state_tx); } },
            _ = probes.join_next(), if !probes.is_empty() => {},
            Ok(command) = commands.recv() => match command {
                Command::Connect(target) if *enabled.borrow() && reconnectable(&state_tx.borrow(), &target) => {
                    discovery = Discovery::Selected(target);
                }
                Command::Disconnect(target) if state_tx.borrow().session.as_ref().is_some_and(|s| s.id == target) => {
                    discovery = Discovery::Idle;
                    if let Some(session) = &active_session {
                        session.cancel.send_replace(Some(StopReason::UserSelection));
                    }
                }
                _ => {}
            },
            _ = wait_for_deadline(deadline) => {
                if lifecycle.expire_accessory_wait(Instant::now()) {
                    let reason = "timed out waiting for Android accessory re-enumeration";
                    crate::daemon_log!(Error, "usb-runtime", "argo-projectiond: {reason}");
                    if matches!(lifecycle.state(), UsbConnectionState::Disconnected) {
                        state_tx.send_replace(ProjectionRuntimeSnapshot::default());
                    } else { publish_failure(&state_tx, reason.to_owned()); }
                }
            },
        }
    };

    // Stop producers before awaiting them so a pending result cannot block
    // shutdown on a full channel. Every endpoint is dropped on all exits.
    work_rx.close();
    probes.shutdown().await;
    if let Some(session) = active_session {
        session.stop(StopReason::PowerDown).await;
    }
    if owner.is_some() {
        state_tx.send_replace(ProjectionRuntimeSnapshot::default());
    }
    result
}

// A new client may enable projection before USB polls the old client's disable.
async fn gate_changed(
    enabled: &mut watch::Receiver<bool>,
    client_closed: &mut watch::Receiver<u64>,
) -> bool {
    tokio::select! { biased;
        _ = client_closed.changed() => true,
        _ = enabled.changed() => false,
    }
}

async fn wait_for_deadline(deadline: Option<Instant>) {
    match deadline {
        Some(deadline) => tokio::time::sleep_until(deadline.into()).await,
        None => std::future::pending().await,
    }
}

#[allow(clippy::too_many_arguments)] // One loop owns these resources, not a global manager.
fn connected(
    info: DeviceInfo,
    lifecycle: &mut UsbConnectionStateMachine,
    state_tx: &watch::Sender<ProjectionRuntimeSnapshot>,
    work_tx: &mpsc::Sender<WorkResult>,
    active_session: &mut Option<ActiveSession>,
    probes: &mut JoinSet<()>,
    probe: &mut Option<(DeviceId, AbortHandle)>,
    attempted: &mut HashSet<DeviceId>,
    control: &HostControl,
) {
    if attempted.contains(&info.id()) {
        return;
    }
    let key = device_key(&info);
    if is_accessory(&info) {
        if !lifecycle.accessory_discovered(key.clone(), Instant::now()) {
            return;
        }
        attempted.insert(info.id());
        crate::daemon_log!(Info, "usb-runtime", "Android accessory detected");
        lifecycle.session_starting(&key.id);
        publish_connecting(state_tx, &info);
        *active_session = Some(start_session(
            info,
            key,
            work_tx.clone(),
            control.clone(),
            state_tx.clone(),
        ));
    } else if is_candidate(&info) && lifecycle.candidate_discovered(key.clone()) {
        attempted.insert(info.id());
        crate::daemon_log!(
            Info,
            "usb-runtime",
            "USB candidate detected: {:04x}:{:04x}",
            info.vendor_id(),
            info.product_id()
        );
        publish_connecting(state_tx, &info);
        let tx = work_tx.clone();
        let id = info.id();
        let handle = probes.spawn(async move {
            let request_key = key.clone();
            let before_tx = tx.clone();
            let operation = request_accessory_mode(&info, move |version| async move {
                let (acknowledged, response) = oneshot::channel();
                if before_tx
                    .send(WorkResult::BeforeStart {
                        key: request_key,
                        version,
                        acknowledged,
                    })
                    .await
                    .is_err()
                {
                    return false;
                }
                response.await.unwrap_or(false)
            });
            let result = tokio::time::timeout(Duration::from_secs(20), operation)
                .await
                .unwrap_or_else(|_| Err("AOAP setup timed out".to_owned()));
            let _ = tx.send(WorkResult::Aoap { key, result }).await;
        });
        *probe = Some((id, handle));
    }
}

fn handle_work_result(
    result: WorkResult,
    lifecycle: &mut UsbConnectionStateMachine,
    state_tx: &watch::Sender<ProjectionRuntimeSnapshot>,
) {
    match result {
        WorkResult::BeforeStart {
            key,
            version,
            acknowledged,
        } => {
            let allowed = lifecycle.accessory_switch_requested(&key.id, version, Instant::now());
            let _ = acknowledged.send(allowed);
        }
        WorkResult::Aoap {
            key,
            result: Err(error),
        } => {
            // Re-enumeration may already have completed by the time START's
            // transfer completes. Never downgrade the new accessory session.
            if matches!(lifecycle.state(), UsbConnectionState::WaitingForAccessory { original, .. } if original.id == key.id)
            {
                crate::daemon_log!(
                    Warn,
                    "usb-runtime",
                    "AOAP START completion: {error}; retaining bounded accessory wait"
                );
            } else if lifecycle.probe_failed(&key.id, error.clone()) {
                crate::daemon_log!(Error, "usb-runtime", "AOAP probe/switch failed: {error}");
                publish_failure(state_tx, format!("AOAP probe/switch failed: {error}"));
            }
        }
        WorkResult::Aoap { result: Ok(_), .. } => {}
        WorkResult::Version {
            key,
            result: Ok((major, minor)),
        } => {
            if lifecycle.version_negotiated(&key.id, major, minor) {
                crate::daemon_log!(
                    Info,
                    "usb-runtime",
                    "Android Auto version negotiation succeeded: phone protocol major={major} minor={minor}"
                );
                // TLS/session work continues inside the same transport owner.
            }
        }
        WorkResult::Version {
            key,
            result: Err(error),
        } => {
            if lifecycle.session_failed(&key.id, error.clone()) {
                crate::daemon_log!(
                    Error,
                    "usb-runtime",
                    "Android Auto connection failed: {error}"
                );
                publish_failure(state_tx, format!("Android Auto connection failed: {error}"));
            }
        }
    }
}

async fn usb_version(
    transport: &mut impl AndroidAutoTransport,
) -> Result<VersionResponse, VersionNegotiationError> {
    tokio::time::timeout(SETUP_TIMEOUT, negotiate_version(transport))
        .await
        .unwrap_or_else(|_| {
            Err(std::io::Error::new(std::io::ErrorKind::TimedOut, "VersionResponse timeout").into())
        })
}

fn stale_accessory(error: &VersionNegotiationError) -> bool {
    matches!(error, VersionNegotiationError::UnexpectedFrame)
        || matches!(error, VersionNegotiationError::Transport(e) if e.kind() == std::io::ErrorKind::TimedOut)
}

fn start_session(
    info: DeviceInfo,
    key: UsbDeviceKey,
    work_tx: mpsc::Sender<WorkResult>,
    control: HostControl,
    state: watch::Sender<ProjectionRuntimeSnapshot>,
) -> ActiveSession {
    let id = info.id();
    let (cancel, mut cancelled) = watch::channel(None);
    let task = tokio::spawn(async move {
        let opened = tokio::select! {
            biased;
            _ = cancelled.changed() => {
                park_usb(&state, id);
                return;
            },
            value = tokio::time::timeout(SETUP_TIMEOUT, UsbAaTransport::open(&info)) =>
                value.unwrap_or_else(|_| Err("accessory interface setup timed out".to_owned())),
        };
        let (mut transport, endpoints) = match opened {
            Ok(value) => value,
            Err(error) => {
                let _ = work_tx.try_send(WorkResult::Version {
                    key,
                    result: Err(error),
                });
                return;
            }
        };
        crate::daemon_log!(
            Debug,
            "usb-runtime",
            "bulk interface claimed: interface={} alternate={} in=0x{:02x} out=0x{:02x}",
            endpoints.interface,
            endpoints.alternate_setting,
            endpoints.input,
            endpoints.output
        );
        let session_id = state
            .borrow()
            .session
            .as_ref()
            .map(|s| s.id.clone())
            .unwrap_or_default();
        #[cfg(unix)]
        let mut media = crate::native_playback::SessionMedia::default();
        let mut version_complete = false;
        let readiness = crate::readiness::Readiness::default();
        let session = async {
            let _selection = control.begin_session(&session_id);
            let response = match usb_version(&mut transport).await {
                Err(error) if stale_accessory(&error) => {
                    // A previous receiver can leave the phone in accessory mode.
                    // Reclaim only its AA bulk interface and retry once.
                    crate::daemon_log!(
                        Info,
                        "usb-runtime",
                        "Reopening Android accessory interface after {error}"
                    );
                    transport.close().await.map_err(|e| e.to_string())?;
                    transport = tokio::time::timeout(
                        SETUP_TIMEOUT,
                        UsbAaTransport::open_interface(&info, true),
                    )
                    .await
                    .map_err(|_| "accessory interface reopen timed out")??
                    .0;
                    usb_version(&mut transport).await.map_err(|e| {
                        format!("{e} after accessory retry; reconnect the USB cable")
                    })?
                }
                result => result.map_err(|e| e.to_string())?,
            };
            version_complete = true;
            let _ = work_tx.try_send(WorkResult::Version {
                key: key.clone(),
                result: Ok((response.major, response.minor)),
            });
            #[cfg(unix)]
            {
                crate::aa_session::run(
                    &mut transport,
                    control,
                    state.clone(),
                    session_id.clone(),
                    &mut media,
                    Some(&readiness),
                )
                .await
                .map_err(|e| e.to_string())
            }
            #[cfg(not(unix))]
            {
                let _ = (control, session_id);
                Err::<(), String>("AA native session requires Linux".into())
            }
        };
        let result = readiness
            .until_cancelled(&mut cancelled, session)
            .await
            .unwrap_or(Ok(()));
        let ended_normally = result.is_ok();
        if let Err(error) = result {
            let stage = if version_complete {
                "post-version session"
            } else {
                "version negotiation"
            };
            let failure = format!("{stage}: {error}");
            crate::daemon_log!(
                Error,
                "usb-runtime",
                "AA session failed before media cleanup: {failure}"
            );
            if work_tx
                .try_send(WorkResult::Version {
                    key,
                    result: Err(failure.clone()),
                })
                .is_err()
            {
                // Normally the lifecycle owner reports it once. Retain the
                // failure even if its notification queue is already closed/full.
                crate::daemon_log!(
                    Error,
                    "usb-runtime",
                    "Android Auto connection failed: {failure}"
                );
            }
        } else {
            crate::daemon_log!(Info, "usb-runtime", "Android Auto session disconnected");
        }
        #[cfg(unix)]
        media.close().await;
        if let Err(error) = transport.close().await {
            crate::daemon_log!(Warn, "usb-runtime", "AA transport cleanup: {error}");
        }
        if ended_normally {
            park_usb(&state, id);
        } else {
            state.send_modify(|snapshot| {
                snapshot.metadata = Default::default();
                snapshot.video = None;
                snapshot.audio = [false; 3];
            });
        }
    });
    ActiveSession { id, cancel, task }
}

/// Also exercised with a fake transport: cancellation closes the same owned
/// transport both during a read and while parked after VersionResponse.
#[cfg(test)]
async fn run_checkpoint(
    mut transport: impl AndroidAutoTransport,
    mut cancelled: watch::Receiver<bool>,
    report: impl FnOnce(Result<(u16, u16), String>),
) {
    let mut engine = AndroidAutoSessionEngine::default();
    let result = if *cancelled.borrow() {
        None
    } else {
        tokio::select! {
            biased;
            _ = cancelled.changed() => None,
            response = tokio::time::timeout(SETUP_TIMEOUT, negotiate_version(&mut transport)) => Some(match response {
                Ok(Ok(response)) => Ok((response.major, response.minor)),
                Ok(Err(error)) => Err(error.to_string()),
                Err(_) => Err("timed out waiting for VersionResponse".to_owned()),
            }),
        }
    };
    if let Some(result) = result {
        let success = result.is_ok();
        if success {
            engine.version_accepted();
        }
        report(result);
        if success && !*cancelled.borrow() {
            let _ = cancelled.changed().await;
        }
    }
    engine.disconnect();
    if let Err(error) = transport.close().await {
        crate::daemon_log!(
            Error,
            "usb-runtime",
            "AA USB transport close failed: {error}"
        );
    }
}

fn device_key(info: &DeviceInfo) -> UsbDeviceKey {
    UsbDeviceKey {
        id: format!("{:?}", info.id()),
        serial: info
            .serial_number()
            .filter(|serial| !serial.is_empty())
            .map(str::to_owned),
    }
}

fn reconnectable(state: &ProjectionRuntimeSnapshot, id: &str) -> bool {
    id.starts_with("android-usb:")
        && state.device.as_ref().is_some_and(|d| d.id == id)
        && state
            .session
            .as_ref()
            .is_none_or(|s| s.state == crate::daemon_state::ProjectionSessionStatus::Failed)
}

fn park_usb(state: &watch::Sender<ProjectionRuntimeSnapshot>, id: DeviceId) {
    state.send_if_modified(|s| {
        if s.device.as_ref().is_none_or(|d| d.id != usb_id(id)) {
            return false;
        }
        let device = s.device.take();
        *s = ProjectionRuntimeSnapshot {
            device,
            ..Default::default()
        };
        true
    });
}

fn usb_id(id: DeviceId) -> String {
    format!("android-usb:{id:?}")
}

fn publish_connecting(state_tx: &watch::Sender<ProjectionRuntimeSnapshot>, info: &DeviceInfo) {
    let id = usb_id(info.id());
    let mut snapshot = ProjectionRuntimeSnapshot::connecting(id, "Android phone".to_owned());
    if let Some(session) = snapshot.session.as_mut() {
        let epoch = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        session.id.push_str(&format!(":{epoch}"));
    }
    state_tx.send_replace(snapshot);
}

fn publish_failure(state_tx: &watch::Sender<ProjectionRuntimeSnapshot>, failure: String) {
    let current = state_tx.borrow().clone().failed(failure);
    state_tx.send_replace(current);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::future::Future;
    use std::io;
    use std::pin::Pin;
    use std::sync::{Arc, Mutex};

    #[tokio::test]
    async fn rapid_client_restart_retires_the_old_owner_even_if_projection_is_enabled_again() {
        let (enable, mut enabled) = watch::channel(true);
        let (close, mut closed) = watch::channel(0);
        enable.send_replace(false);
        close.send_replace(1);
        enable.send_replace(true);
        assert!(gate_changed(&mut enabled, &mut closed).await);
        assert!(*enabled.borrow_and_update());
    }

    #[test]
    fn selected_usb_retry_survives_a_busy_lease_and_runs_once() {
        let control = HostControl::default();
        let lease = control.session_lease.clone().try_acquire_owned().unwrap();
        let mut discovery = Discovery::Selected("android-usb:1".into());
        assert!(discovery.claim(&control).is_none());
        drop(lease);
        assert_eq!(
            discovery.claim(&control).unwrap().0,
            Discovery::Selected("android-usb:1".into())
        );
        assert!(discovery.claim(&control).is_none());
    }

    #[test]
    fn usb_connect_only_retries_the_selected_parked_or_failed_device() {
        let id = "android-usb:first";
        let mut state = ProjectionRuntimeSnapshot::connecting(id.into(), "phone".into());
        assert!(!reconnectable(&state, id));
        state = state.failed("version");
        assert!(reconnectable(&state, id));
        state.session = None;
        assert!(reconnectable(&state, id));
        assert!(!reconnectable(&state, "android-usb:second"));
    }

    #[test]
    fn only_a_timeout_or_a_stale_frame_reopens_the_accessory_interface() {
        assert!(stale_accessory(&VersionNegotiationError::UnexpectedFrame));
        assert!(stale_accessory(
            &io::Error::from(io::ErrorKind::TimedOut).into()
        ));
        for error in [
            VersionNegotiationError::Disconnected,
            VersionNegotiationError::RejectedStatus(1),
            VersionNegotiationError::VersionMismatch { major: 2, minor: 0 },
            io::Error::from(io::ErrorKind::PermissionDenied).into(),
        ] {
            assert!(!stale_accessory(&error));
        }
    }

    #[derive(Default)]
    struct Trace {
        writes: Vec<Vec<u8>>,
        closes: usize,
    }

    struct FakeTransport {
        response: Option<Vec<u8>>,
        trace: Arc<Mutex<Trace>>,
        reading: Option<oneshot::Sender<()>>,
    }

    impl AndroidAutoTransport for FakeTransport {
        fn read<'a>(
            &'a mut self,
            bytes: &'a mut [u8],
        ) -> Pin<Box<dyn Future<Output = io::Result<usize>> + Send + 'a>> {
            Box::pin(async move {
                if let Some(reading) = self.reading.take() {
                    let _ = reading.send(());
                }
                if let Some(response) = self.response.take() {
                    let count = bytes.len().min(response.len());
                    bytes[..count].copy_from_slice(&response[..count]);
                    if count < response.len() {
                        self.response = Some(response[count..].to_vec());
                    }
                    Ok(count)
                } else {
                    std::future::pending().await
                }
            })
        }
        fn write_all<'a>(
            &'a mut self,
            bytes: &'a [u8],
        ) -> Pin<Box<dyn Future<Output = io::Result<()>> + Send + 'a>> {
            Box::pin(async move {
                self.trace.lock().unwrap().writes.push(bytes.to_vec());
                Ok(())
            })
        }
        fn close(&mut self) -> Pin<Box<dyn Future<Output = io::Result<()>> + Send + '_>> {
            Box::pin(async move {
                self.trace.lock().unwrap().closes += 1;
                Ok(())
            })
        }
    }

    #[tokio::test]
    async fn unplug_cancels_pending_read_and_replug_sends_only_a_fresh_version_request() {
        // The first enumeration disappears during its pending read; the next
        // returns a real response and stays parked without sending TLS bytes.
        for response in [None, Some(vec![0, 3, 0, 8, 0, 2, 0, 1, 0, 7, 0, 0])] {
            let succeeds = response.is_some();
            let trace = Arc::new(Mutex::new(Trace::default()));
            let (cancel, cancelled) = watch::channel(false);
            let (reading, read_started) = oneshot::channel();
            let (reported, report) = oneshot::channel();
            let task = tokio::spawn(run_checkpoint(
                FakeTransport {
                    response,
                    trace: trace.clone(),
                    reading: Some(reading),
                },
                cancelled,
                move |result| {
                    let _ = reported.send(result);
                },
            ));
            tokio::time::timeout(Duration::from_secs(1), read_started)
                .await
                .unwrap()
                .unwrap();
            if succeeds {
                assert_eq!(
                    tokio::time::timeout(Duration::from_secs(1), report)
                        .await
                        .unwrap()
                        .unwrap(),
                    Ok((1, 7))
                );
                assert!(!task.is_finished());
            }
            cancel.send_replace(true);
            tokio::time::timeout(Duration::from_secs(1), task)
                .await
                .unwrap()
                .unwrap();
            let trace = trace.lock().unwrap();
            assert_eq!(trace.closes, 1);
            assert_eq!(trace.writes, vec![vec![0, 3, 0, 6, 0, 1, 0, 1, 0, 1]]);
        }
    }

    #[tokio::test]
    async fn start_is_acknowledged_only_after_the_handover_state_is_installed() {
        let key = UsbDeviceKey {
            id: "original".into(),
            serial: Some("phone".into()),
        };
        let mut lifecycle = UsbConnectionStateMachine::default();
        assert!(lifecycle.candidate_discovered(key.clone()));
        let (state, _) = watch::channel(ProjectionRuntimeSnapshot::default());
        let (acknowledged, response) = oneshot::channel();
        handle_work_result(
            WorkResult::BeforeStart {
                key: key.clone(),
                version: 2,
                acknowledged,
            },
            &mut lifecycle,
            &state,
        );
        assert!(response.await.unwrap());
        assert!(lifecycle.removed(&key.id));
        assert!(matches!(
            lifecycle.state(),
            UsbConnectionState::WaitingForAccessory {
                original_removed: true,
                ..
            }
        ));
        handle_work_result(
            WorkResult::Aoap {
                key,
                result: Err("device disconnected completing START".into()),
            },
            &mut lifecycle,
            &state,
        );
        let accessory = UsbDeviceKey {
            id: "new-enumeration".into(),
            serial: Some("phone".into()),
        };
        assert!(lifecycle.accessory_discovered(accessory, Instant::now()));
    }
}
