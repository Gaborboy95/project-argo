//! Shared, protocol-neutral connectivity state. BlueZ and NM retain secrets.
pub mod bluetooth;
pub mod calls;
mod cover;
pub mod music;
pub mod network;
pub mod phonebook;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};
use tokio::sync::{mpsc, watch};

#[derive(Clone, Default, Serialize)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub paired: bool,
    pub connected: bool,
    pub protocols: Vec<&'static str>,
    /// A2DP source capability belongs to sending phones, not output headsets.
    pub audio_source: bool,
}
#[derive(Clone, Default, Serialize)]
pub struct Radio {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usable: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub address: Option<String>,
    pub id: String,
    pub name: String,
}
#[derive(Clone, Serialize)]
pub struct Prompt {
    pub id: u64,
    pub device: String,
    pub name: String,
    pub text: String,
}
/// Acknowledges the explicitly tagged select/connect command from Devices.
#[derive(Clone, Default, Serialize)]
pub struct ConnectResult {
    pub operation: u64,
    pub error: Option<String>,
}

#[derive(Clone, Default, Serialize)]
pub struct Snapshot {
    pub connect_result: ConnectResult,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wireless_available: Option<bool>,
    pub wireless_disabled: bool,
    pub projection_enabled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub music: Option<music::Snapshot>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub calls: Option<calls::Snapshot>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub voice: Option<crate::voice::Snapshot>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stopped: Option<u64>,
    pub adapters: Vec<Radio>,
    pub networks: Vec<Radio>,
    pub devices: Vec<Device>,
    pub adapter: String,
    #[serde(skip)]
    pub adapter_address: String,
    pub interface: String,
    pub selected: String,
    pub enabled: bool,
    pub discovering: bool,
    pub prompt: Option<Prompt>,
    pub phase: String,
    pub detail: String,
    pub wifi_connected: bool,
    pub cleanup_error: String,
    pub band: network::ApBand,
    pub ap_frequency_mhz: Option<u32>,
}
impl Snapshot {
    pub(crate) fn connection_command_finished(
        &mut self,
        connect: bool,
        operation: Option<u64>,
        active_attempt: bool,
        error: Option<String>,
    ) {
        if let Some(detail) = &error {
            self.detail.clone_from(detail);
            if connect && !active_attempt {
                self.phase = "failed".into();
            }
        }
        if let Some(operation) = operation {
            self.connect_result = ConnectResult { operation, error };
        }
    }

    pub fn set_projection_enabled(&mut self, enabled: bool) {
        self.projection_enabled = enabled;
        if enabled && !self.wireless_disabled && self.phase == "disabled" {
            self.phase = "idle".into();
            self.detail = "Wireless enabled. Connect from Devices when a projection Wi-Fi interface is available.".into();
        }
        self.enabled = enabled && !self.wireless_disabled && self.wireless_available == Some(true);
    }

    pub fn set_wireless_enabled(&mut self, enabled: bool) {
        self.wireless_disabled = !enabled;
        self.enabled = self.projection_enabled && enabled && self.wireless_available == Some(true);
    }

    /// Availability never creates a connection request or resets an explicit Disable.
    pub fn update_networks(&mut self, radios: Vec<Radio>, projection_enabled: bool) {
        self.projection_enabled = projection_enabled;
        let usable: Vec<_> = radios.iter().filter(|r| r.usable == Some(true)).collect();
        if self.interface.is_empty() && usable.len() == 1 {
            self.interface = usable[0].id.clone();
        }
        let available = usable.iter().any(|r| r.id == self.interface);
        self.wireless_available = Some(available);
        if !self.wifi_connected
            && !matches!(
                self.phase.as_str(),
                "preparing"
                    | "bootstrap"
                    | "connecting"
                    | "streaming"
                    | "retrying"
                    | "backoff"
                    | "cleanup"
            )
        {
            self.enabled = available && !self.wireless_disabled && projection_enabled;
            if self.phase == "disabled" && self.enabled {
                self.phase = "idle".into();
                self.detail = "Wireless available. Select a phone and press Connect.".into();
            }
        }
        self.networks = radios;
    }

    pub fn require_selected_adapter(&self, device: &str) -> Result<(), String> {
        if self.adapter.is_empty() || !self.adapters.iter().any(|a| a.id == self.adapter) {
            return Err("Select an available Bluetooth adapter in Settings".into());
        }
        if device.split_once('/').map(|(a, _)| a) != Some(self.adapter.as_str()) {
            return Err("Device belongs to a different Bluetooth adapter; use the shared Settings selection".into());
        }
        Ok(())
    }
}
#[derive(Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    #[serde(skip)]
    pub generation: u64,
    #[serde(skip)]
    pub device: String,
    #[serde(skip)]
    pub device_generation: u64,
    pub action: String,
    #[serde(default)]
    pub target: String,
    #[serde(default)]
    pub accept: bool,
    #[serde(default)]
    pub prompt: u64,
}
#[derive(Clone)]
pub struct Control {
    pub music_cancel: watch::Sender<u64>,
    pub calls_cancel: watch::Sender<u64>,
    pub stopping: std::sync::Arc<std::sync::atomic::AtomicBool>,
    pub client_closed: watch::Sender<u64>,
    pub state: watch::Sender<Snapshot>,
    pub requests: mpsc::Sender<Request>,
    device_generations: Arc<Mutex<BTreeMap<String, u64>>>,
    pub device_changes: watch::Sender<u64>,
}
impl Control {
    pub fn new() -> (Self, mpsc::Receiver<Request>) {
        let (state, _) = watch::channel(Snapshot {
            phase: "disabled".into(),
            detail: "Wireless is disabled".into(),
            ..Default::default()
        });
        let (requests, rx) = mpsc::channel(16);
        (
            Self {
                music_cancel: watch::channel(0).0,
                calls_cancel: watch::channel(0).0,
                stopping: Default::default(),
                state,
                requests,
                client_closed: watch::channel(0).0,
                device_generations: Default::default(),
                device_changes: watch::channel(0).0,
            },
            rx,
        )
    }
    pub fn message(&self) -> crate::ipc::Message {
        crate::ipc::Message {
            kind: 30,
            payload: serde_json::to_vec(&*self.state.borrow()).expect("connectivity snapshot"),
        }
    }
    pub fn request(&self, bytes: &[u8]) -> Result<(), String> {
        if bytes.len() > 2048 {
            return Err("Connectivity request too large".into());
        }
        let mut r: Request =
            serde_json::from_slice(bytes).map_err(|_| "Malformed connectivity request")?;
        if self.stopping.load(std::sync::atomic::Ordering::SeqCst) && r.action != "stopAll" {
            return Err("Application shutdown is stopping connections".into());
        }
        if r.action == "stopAll" {
            self.stopping
                .store(true, std::sync::atomic::Ordering::SeqCst);
        }
        if r.action == "clientClosed" {
            return Err("Reserved connectivity action".into());
        }
        if r.target.len() > 256 {
            return Err("Connectivity reference too long".into());
        }
        if matches!(
            r.action.as_str(),
            "deviceConnect"
                | "deviceDisconnect"
                | "musicConnect"
                | "callsConnect"
                | "select"
                | "pair"
                | "forget"
        ) || (!r.target.is_empty()
            && matches!(
                r.action.as_str(),
                "connect" | "musicDisconnect" | "callsDisconnect"
            ))
        {
            r.target = bluetooth::device_reference(&r.target)?;
        }
        r.device = match r.action.as_str() {
            "connect" => {
                if r.target.is_empty() {
                    self.state.borrow().selected.clone()
                } else {
                    r.target.clone()
                }
            }
            "musicConnect" | "callsConnect" | "deviceConnect" => r.target.clone(),
            action if action.starts_with("music") => self
                .state
                .borrow()
                .music
                .as_ref()
                .map(|m| m.device.clone())
                .unwrap_or_default(),
            action if action.starts_with("calls") => self
                .state
                .borrow()
                .calls
                .as_ref()
                .map(|c| c.device.clone())
                .unwrap_or_default(),
            _ => String::new(),
        };
        r.device_generation = self.device_generation(&r.device);
        if r.action == "deviceDisconnect" {
            let mut generations = self.device_generations.lock().unwrap();
            let generation = generations.entry(r.target.clone()).or_default();
            *generation = generation.wrapping_add(1);
            drop(generations);
            self.device_changes.send_modify(|g| *g = g.wrapping_add(1));
        }
        if r.action == "musicDisconnect"
            || (r.action == "forget"
                && self
                    .state
                    .borrow()
                    .music
                    .as_ref()
                    .is_some_and(|m| m.device == r.target))
        {
            self.music_cancel.send_modify(|generation| *generation += 1);
        }
        if r.action == "callsDisconnect"
            || r.action == "stopAll"
            || (r.action == "forget"
                && self
                    .state
                    .borrow()
                    .calls
                    .as_ref()
                    .is_some_and(|calls| calls.device == r.target))
        {
            self.calls_cancel.send_modify(|g| *g += 1);
        }
        if r.action == "stopAll" {
            self.music_cancel.send_modify(|g| *g += 1);
        }
        r.generation = if r.action.starts_with("calls") {
            *self.calls_cancel.borrow()
        } else {
            *self.music_cancel.borrow()
        };
        self.requests
            .try_send(r)
            .map_err(|_| "Connectivity is busy or unavailable".into())
    }
    pub fn device_generation(&self, device: &str) -> u64 {
        *self
            .device_generations
            .lock()
            .unwrap()
            .get(device)
            .unwrap_or(&0)
    }
    pub fn request_current(&self, request: &Request) -> bool {
        request.device.is_empty()
            || self.device_generation(&request.device) == request.device_generation
    }
    pub async fn device_revoked(&self, device: &str, generation: u64) {
        let mut changes = self.device_changes.subscribe();
        loop {
            if !device.is_empty() && self.device_generation(device) != generation {
                return;
            }
            if changes.changed().await.is_err() {
                return;
            }
        }
    }
    pub fn progress(&self, phase: &str, detail: impl Into<String>) {
        self.state.send_modify(|s| {
            if phase == "unavailable" {
                s.adapters.clear();
                s.networks.clear();
                s.devices.clear();
                s.enabled = false;
                s.prompt = None;
                s.discovering = false;
            }
            s.phase = phase.into();
            s.detail = detail.into();
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn device_disconnect_revokes_only_that_phones_queued_and_active_work() {
        let (control, mut requests) = Control::new();
        for phone in ["01", "02"] {
            control
                .request(
                    format!(
                        r#"{{"action":"musicConnect","target":"hci0/02:00:00:00:00:{phone}"}}"#
                    )
                    .as_bytes(),
                )
                .unwrap();
        }
        let first = requests.try_recv().unwrap();
        let second = requests.try_recv().unwrap();
        let global_music = *control.music_cancel.borrow();
        let global_calls = *control.calls_cancel.borrow();
        control
            .request(br#"{"action":"deviceDisconnect","target":"hci0/02:00:00:00:00:01"}"#)
            .unwrap();
        assert!(!control.request_current(&first));
        assert!(control.request_current(&second));
        assert_eq!(*control.music_cancel.borrow(), global_music);
        assert_eq!(*control.calls_cancel.borrow(), global_calls);
        tokio::time::timeout(
            std::time::Duration::from_millis(50),
            control.device_revoked(&first.device, first.device_generation),
        )
        .await
        .unwrap();
        assert!(
            tokio::time::timeout(
                std::time::Duration::from_millis(1),
                control.device_revoked(&second.device, second.device_generation)
            )
            .await
            .is_err()
        );
        requests.try_recv().unwrap();
        control
            .request(br#"{"action":"musicConnect","target":"hci0/02:00:00:00:00:01"}"#)
            .unwrap();
        assert!(control.request_current(&requests.try_recv().unwrap()));
    }

    #[test]
    fn a_rejected_connect_is_correlated_even_when_an_existing_session_owns_wireless() {
        let mut snapshot = Snapshot::default();
        snapshot.connection_command_finished(
            true,
            Some(7),
            false,
            Some("identity not ready".into()),
        );
        assert_eq!(snapshot.phase, "failed");
        assert_eq!(snapshot.connect_result.operation, 7);
        assert_eq!(
            snapshot.connect_result.error.as_deref(),
            Some("identity not ready")
        );
        snapshot.phase = "streaming".into();
        snapshot.connection_command_finished(true, Some(8), true, Some("busy".into()));
        assert_eq!(snapshot.phase, "streaming");
        assert_eq!(snapshot.connect_result.operation, 8);
        snapshot.connection_command_finished(false, None, false, Some("unrelated command".into()));
        assert_eq!(snapshot.connect_result.error.as_deref(), Some("busy"));
        snapshot.connection_command_finished(false, Some(9), true, None);
        assert_eq!(snapshot.connect_result.operation, 9);
        assert!(snapshot.connect_result.error.is_none());
    }

    #[test]
    fn malformed_device_disconnect_cannot_revoke_another_owner() {
        let (control, mut requests) = Control::new();
        control
            .request(br#"{"action":"callsConnect","target":"hci0/02:00:00:00:00:01"}"#)
            .unwrap();
        let queued = requests.try_recv().unwrap();
        for target in ["", "hci0/*", "hci0/phone", "hci0/02:00:00:00:00:01/other"] {
            assert!(
                control
                    .request(
                        serde_json::to_vec(
                            &serde_json::json!({"action":"deviceDisconnect","target":target})
                        )
                        .unwrap()
                        .as_slice()
                    )
                    .is_err()
            );
            assert!(control.request_current(&queued));
        }
        assert!(requests.try_recv().is_err());
    }

    #[test]
    fn device_revocation_uses_the_same_identity_as_legacy_phone_actions() {
        for action in ["connect", "musicConnect", "callsConnect", "deviceConnect"] {
            let (control, mut requests) = Control::new();
            control
                .request(
                    serde_json::to_vec(
                        &serde_json::json!({"action":action,"target":"hci0/aa:bb:cc:dd:ee:ff"}),
                    )
                    .unwrap()
                    .as_slice(),
                )
                .unwrap();
            let queued = requests.try_recv().unwrap();
            assert_eq!(queued.target, "hci0/AA:BB:CC:DD:EE:FF");
            control
                .request(br#"{"action":"deviceDisconnect","target":"hci0/AA:BB:CC:DD:EE:FF"}"#)
                .unwrap();
            assert!(!control.request_current(&queued), "{action}");
        }
    }
    #[test]
    fn forgetting_another_phone_preserves_the_active_call() {
        let (control, mut requests) = Control::new();
        control.state.send_modify(|s| {
            s.calls = Some(calls::Snapshot {
                device: "hci0/02:00:00:00:00:01".into(),
                ..Default::default()
            })
        });
        let generation = *control.calls_cancel.borrow();
        control
            .request(br#"{"action":"forget","target":"hci1/02:00:00:00:00:02"}"#)
            .unwrap();
        requests.try_recv().unwrap();
        assert_eq!(*control.calls_cancel.borrow(), generation);
        control
            .request(br#"{"action":"forget","target":"hci0/02:00:00:00:00:01"}"#)
            .unwrap();
        assert_ne!(*control.calls_cancel.borrow(), generation);
    }
    #[test]
    fn music_stop_revokes_queued_work_before_radio_worker_runs() {
        let (control, mut requests) = Control::new();
        control
            .request(br#"{"action":"musicConnect","target":"hci0/00:11:22:33:44:55"}"#)
            .unwrap();
        let queued = requests.try_recv().unwrap();
        control.request(br#"{"action":"musicDisconnect"}"#).unwrap();
        assert_ne!(queued.generation, *control.music_cancel.borrow());
        requests.try_recv().unwrap();
        control
            .request(br#"{"action":"musicConnect","target":"hci0/00:11:22:33:44:55"}"#)
            .unwrap();
        assert_eq!(
            requests.try_recv().unwrap().generation,
            *control.music_cancel.borrow()
        );
        control.state.send_modify(|s| {
            s.music = Some(music::Snapshot {
                device: "hci0/00:11:22:33:44:55".into(),
                ..Default::default()
            })
        });
        let generation = *control.music_cancel.borrow();
        control
            .request(br#"{"action":"forget","target":"hci0/00:11:22:33:44:55"}"#)
            .unwrap();
        assert!(*control.music_cancel.borrow() > generation);
    }
    #[test]
    fn bounded_secret_free_ipc_and_device_scoped_confirmation() {
        let (control, mut requests) = Control::new();
        control.state.send_modify(|s| {
            s.prompt = Some(Prompt {
                id: 42,
                device: "hci0/02:00:00:00:00:01".into(),
                name: "Test phone".into(),
                text: "Confirm matching passkey 123456".into(),
            })
        });
        let encoded = crate::ipc::encode(&control.message())
            .unwrap()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        assert_eq!(
            encoded,
            include_str!("../../../../../test/fixtures/projection/ipc_v10_connectivity.hex").trim()
        );
        assert!(
            control
                .request(br#"{"action":"confirm","prompt":42,"accept":false}"#)
                .is_ok()
        );
        assert!(!requests.try_recv().unwrap().accept);
        assert!(
            control
                .request(br#"{"action":"connect","password":"forbidden"}"#)
                .is_err()
        );
        assert!(control.request(&vec![b' '; 2049]).is_err());
    }
}

#[cfg(test)]
mod adapter_tests {
    use super::*;
    #[test]
    fn detected_wifi_enables_capability_without_connection_or_rearming_disable() {
        let radio = |id: &str, usable| Radio {
            id: id.into(),
            usable: Some(usable),
            ..Default::default()
        };
        let mut state = Snapshot {
            phase: "disabled".into(),
            ..Default::default()
        };
        state.update_networks(
            vec![radio("management", false), radio("projection", true)],
            true,
        );
        assert_eq!(state.interface, "projection");
        assert!(state.enabled);
        assert_eq!(state.phase, "idle");
        assert!(!state.wifi_connected);
        state.wireless_disabled = true;
        state.update_networks(vec![radio("projection", true)], true);
        assert!(!state.enabled);
        state.wireless_disabled = false;
        state.update_networks(vec![], true);
        assert!(!state.enabled);
        assert_eq!(state.wireless_available, Some(false));
        state.update_networks(vec![radio("projection", true)], false);
        assert!(!state.enabled); // Bluetooth-only launch
        state.update_networks(vec![radio("projection", true)], true);
        state.phase = "streaming".into();
        state.wifi_connected = true;
        state.update_networks(vec![radio("projection", false)], true);
        assert!(state.enabled); // Session health owns active loss/cleanup.
        let mut ambiguous = Snapshot::default();
        ambiguous.update_networks(vec![radio("first", true), radio("second", true)], true);
        assert!(!ambiguous.enabled);
        assert!(ambiguous.interface.is_empty());
    }
    #[test]
    fn wifi_polls_do_not_change_wireless_intent() {
        let mut state = Snapshot::default();
        state.set_wireless_enabled(true);
        assert!(!state.enabled);
        state.set_projection_enabled(true);
        state.set_wireless_enabled(true);
        for usable in [false, true, false] {
            state.update_networks(
                vec![Radio {
                    id: "wifi0".into(),
                    usable: Some(usable),
                    ..Default::default()
                }],
                true,
            );
            assert!(!state.wireless_disabled);
            assert_eq!(state.enabled, usable);
        }
        state.set_wireless_enabled(false);
        state.set_projection_enabled(true);
        assert!(state.wireless_disabled);
        assert!(!state.enabled);
    }

    #[test]
    fn shared_adapter_admission_rejects_other_and_missing_radios() {
        let mut state = Snapshot {
            adapter: "hci1".into(),
            adapters: vec![
                Radio {
                    id: "hci0".into(),
                    ..Default::default()
                },
                Radio {
                    id: "hci1".into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        };
        assert!(
            state
                .require_selected_adapter("hci1/00:11:22:33:44:55")
                .is_ok()
        );
        assert!(
            state
                .require_selected_adapter("hci0/00:11:22:33:44:55")
                .is_err()
        );
        state.adapters.pop();
        assert!(
            state
                .require_selected_adapter("hci1/00:11:22:33:44:55")
                .is_err()
        );
    }
}
