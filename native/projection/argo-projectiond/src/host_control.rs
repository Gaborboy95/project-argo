use crate::{
    aa_channels::{DisplayConfig, VehicleTelemetry},
    identity::AndroidAutoIdentity,
    ipc::{Message, PayloadReader},
};
use std::sync::Arc;
use tokio::sync::{Semaphore, broadcast, watch};

#[derive(Clone, Debug, Default)]
pub struct SessionConfig {
    pub display: DisplayConfig,
    pub offer_hevc: bool,
    pub active: Option<(String, DisplayConfig)>,
    pub identity: Option<AndroidAutoIdentity>,
    pub media_socket: Option<std::path::PathBuf>,
}
#[derive(Clone, Debug)]
pub enum Command {
    Connect(String),
    Disconnect(String),
    Activate(String),
    Touch(String, u16, u8, f32, f32),
    Button(String, u64, bool),
    Rotary(String, i16),
    Visibility(String, bool),
    Gain(String, String, f32),
    MediaKey {
        session: String,
        code: u64,
        deadline: tokio::time::Instant,
        result: watch::Sender<Option<Result<(), String>>>,
    },
}
#[derive(Clone)]
pub struct HostControl {
    pub voice: crate::voice::Voice,
    pub configuration: watch::Sender<SessionConfig>,
    pub commands: broadcast::Sender<Command>,
    pub telemetry: watch::Sender<(std::time::Instant, VehicleTelemetry)>,
    pub client_lease: Arc<Semaphore>,
    pub session_lease: Arc<Semaphore>,
    pub connectivity: crate::connectivity::Control,
    pub entertainment: watch::Sender<(u64, bool)>,
    pub entertainment_ack: watch::Sender<u64>,
    pub projection_enabled: watch::Sender<bool>,
    /// None retains single-receiver behavior for existing IPC clients.
    pub foreground: watch::Sender<Option<String>>,
    pub readiness: u8,
    pub readiness_detail: String,
}
impl Default for HostControl {
    fn default() -> Self {
        let (configuration, _) = watch::channel(SessionConfig::default());
        let (commands, _) = broadcast::channel(64);
        Self {
            voice: Default::default(),
            configuration,
            commands,
            telemetry: watch::channel((std::time::Instant::now(), VehicleTelemetry::default())).0,
            client_lease: Arc::new(Semaphore::new(1)),
            session_lease: Arc::new(Semaphore::new(1)),
            connectivity: crate::connectivity::Control::new().0,
            entertainment: watch::channel((0,true)).0,
            entertainment_ack: watch::channel(0).0,
            projection_enabled: watch::channel(std::env::var("ARGO_PROJECTION_BACKEND").as_deref()!=Ok("disabled")).0,
            foreground: watch::channel(None).0,
            readiness: 1,
            readiness_detail: "Configure ARGO_ANDROID_AUTO_CERT_FILE and ARGO_ANDROID_AUTO_KEY_FILE on argo-projectiond, then restart it.".into(),
        }
    }
}
impl HostControl {
    pub fn from_environment() -> Self {
        let mut control = Self::default();
        if let Err(error) = crate::configuration::protocol_minor(
            std::env::var("ARGO_ANDROID_AUTO_PROTOCOL_VERSION")
                .ok()
                .as_deref(),
        ) {
            control.readiness = 3;
            control.readiness_detail = error;
            return control;
        }
        match std::env::var("ARGO_ANDROID_AUTO_HEVC").as_deref() {
            Err(_) | Ok("0") => {}
            Ok("1") => {
                if let Err(error) = crate::native_playback::check_hevc() {
                    control.readiness = 3;
                    control.readiness_detail = error;
                    return control;
                }
                control
                    .configuration
                    .send_modify(|config| config.offer_hevc = true);
            }
            _ => {
                control.readiness = 3;
                control.readiness_detail = "ARGO_ANDROID_AUTO_HEVC must be 0 or 1".into();
                return control;
            }
        }
        match crate::configuration::endpoint(
            "ARGO_PROJECTION_MEDIA_SOCKET",
            "projection-video.sock",
        ) {
            Ok(path) => control
                .configuration
                .send_modify(|config| config.media_socket = Some(path)),
            Err(error) => {
                control.readiness = 3;
                control.readiness_detail = error;
                return control;
            }
        }
        if let (Ok(certificate), Ok(private_key)) = (
            std::env::var("ARGO_ANDROID_AUTO_CERT_FILE"),
            std::env::var("ARGO_ANDROID_AUTO_KEY_FILE"),
        ) {
            let identity = AndroidAutoIdentity {
                certificate: certificate.into(),
                private_key: private_key.into(),
            };
            match crate::aa_tls::AaTls::new(&identity) {
                Ok(_) => {
                    control.readiness = 0;
                    control.readiness_detail = "Ready".into();
                    control
                        .configuration
                        .send_modify(|config| config.identity = Some(identity));
                }
                Err(error) => {
                    control.readiness = 2;
                    control.readiness_detail = format!(
                        "Daemon identity invalid: {error}. Check daemon identity files and restart."
                    );
                }
            }
        }
        if control.readiness == 0
            && !cfg!(all(
                target_os = "linux",
                feature = "linux-usb",
                feature = "linux-media"
            ))
        {
            control.readiness = 3;
            control.readiness_detail =
                "Rebuild argo-projectiond with linux-usb,linux-media.".into();
        }
        control
    }
    pub fn begin_session(&self, id: &str) -> SessionSelection {
        let mut frozen = None;
        self.configuration.send_modify(|config| {
            let selected = config
                .active
                .as_ref()
                .filter(|(session, _)| session == id)
                .map(|(_, d)| d.clone())
                .unwrap_or_else(|| config.display.clone());
            config.active = Some((id.into(), selected.clone()));
            let mut snapshot = config.clone();
            snapshot.display = selected;
            frozen = Some(snapshot);
        });
        SessionSelection {
            config: frozen.unwrap(),
            control: self.clone(),
            id: id.into(),
        }
    }
    pub fn configuration_message(&self, revision: u32, accepted: bool, reason: &str) -> Message {
        let config = self.configuration.borrow();
        let mut w = crate::ipc::PayloadWriter::default();
        w.u32(revision);
        w.u8(u8::from(accepted));
        w.string(reason).unwrap();
        crate::configuration::write_display(&mut w, &config.display);
        if let Some((id, display)) = &config.active {
            w.string(id).unwrap();
            crate::configuration::write_display(&mut w, display);
        } else {
            w.string("").unwrap();
        }
        Message {
            kind: 10,
            payload: w.finish(),
        }
    }
    pub fn command(&self, message: &Message) -> Result<(), String> {
        if message.kind == 32 {
            let sample = VehicleTelemetry::from_ipc(&message.payload)?;
            self.telemetry
                .send_replace((std::time::Instant::now(), sample));
            return Ok(());
        }
        let mut reader = PayloadReader::new(&message.payload);
        let target = reader.string().ok_or("missing command target")?;
        if message.kind == 29 {
            if !reader.done() {
                return Err("Malformed foreground selection".into());
            }
            if !target.is_empty()
                && !self
                    .configuration
                    .borrow()
                    .active
                    .as_ref()
                    .is_some_and(|(id, _)| id == &target)
            {
                return Err("Android Auto session changed before selection".into());
            }
            self.foreground.send_replace(Some(target));
            return Ok(());
        }
        let command = match message.kind {
            20 if target.starts_with("android-usb:") => Command::Connect(target),
            21 => Command::Disconnect(target),
            22 => Command::Activate(target),
            23 => Command::Touch(
                target,
                reader.u16().ok_or("missing pointer")?,
                reader.u8().ok_or("missing phase")?,
                reader.f32().ok_or("missing x")?,
                reader.f32().ok_or("missing y")?,
            ),
            24 => {
                let button = reader.u8().ok_or("missing Android Auto button")?;
                let (_, code) = crate::aa_channels::INPUT_KEYS
                    .iter()
                    .chain(&crate::aa_channels::SCREEN_KEYS)
                    .copied()
                    .find(|&(index, _)| index == button)
                    .ok_or("unsupported Android Auto button")?;
                let pressed = match reader.u8() {
                    Some(0) => false,
                    Some(1) => true,
                    _ => return Err("invalid playback button state".into()),
                };
                Command::Button(target, code, pressed)
            }
            25 => {
                let detents = reader.u16().ok_or("missing rotary delta")? as i16;
                if detents == 0 || !(-100..=100).contains(&detents) {
                    return Err("invalid rotary delta".into());
                }
                Command::Rotary(target, detents)
            }
            26 => Command::Visibility(
                target,
                match reader.u8() {
                    Some(0) => false,
                    Some(1) => true,
                    _ => return Err("invalid visibility".into()),
                },
            ),
            27 => {
                let stream = reader.string().ok_or("missing stream")?;
                let gain = reader.f32().ok_or("missing gain")?;
                if !gain.is_finite() || !(0.0..=1.0).contains(&gain) {
                    return Err("invalid gain".into());
                }
                Command::Gain(target, stream, gain)
            }
            _ => return Err("unsupported projection command".into()),
        };
        if !reader.done() {
            return Err("trailing projection command bytes".into());
        }
        if let Command::Touch(_, pointer, phase, _, _) = &command {
            crate::daemon_log!(
                Trace,
                "aa-input",
                "IPC touch received: pointer={pointer} phase={phase}"
            );
        }
        // A view's disposal may race unplug. With no live session, discard
        // commands immediately; never retain them for the next phone.
        let _ = self.commands.send(command);
        Ok(())
    }
}

/// Drop also runs when the session future is cancelled on unplug/shutdown.
pub struct SessionSelection {
    pub config: SessionConfig,
    control: HostControl,
    id: String,
}
impl Drop for SessionSelection {
    fn drop(&mut self) {
        self.control.foreground.send_if_modified(|owner| {
            if owner.as_deref() == Some(&self.id) {
                *owner = Some(String::new());
                true
            } else {
                false
            }
        });
        self.control.configuration.send_modify(|config| {
            if config.active.as_ref().is_some_and(|(id, _)| id == &self.id) {
                config.active = None;
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ipc::PayloadWriter;

    #[test]
    fn foreground_grants_are_revoked_when_the_session_ends() {
        let host = HostControl::default();
        let choose = |id| {
            let mut payload = PayloadWriter::default();
            payload.string(id).unwrap();
            host.command(&Message {
                kind: 29,
                payload: payload.finish(),
            })
        };
        assert!(host.foreground.borrow().is_none());
        choose("").unwrap();
        assert!(choose("unknown").is_err());
        let session = host.begin_session("phone");
        choose("phone").unwrap();
        assert_eq!(host.foreground.borrow().as_deref(), Some("phone"));
        drop(session);
        assert_eq!(host.foreground.borrow().as_deref(), Some(""));
    }

    #[test]
    fn playback_button_ipc_is_validated_and_keeps_its_session_and_edge() {
        let host = HostControl::default();
        let mut received = host.commands.subscribe();
        for (button, expected) in [
            (7, 85),
            (8, 87),
            (9, 88),
            (13, 126),
            (14, 127),
            (15, 65538),
            (16, 65537),
            (18, 89),
            (19, 90),
            (20, 168),
            (21, 169),
        ] {
            for pressed in [0, 1] {
                let mut payload = PayloadWriter::default();
                payload.string("aa-session:current").unwrap();
                payload.u8(button);
                payload.u8(pressed);
                host.command(&Message {
                    kind: 24,
                    payload: payload.finish(),
                })
                .unwrap();
                let Command::Button(session, code, down) = received.try_recv().unwrap() else {
                    panic!("not a button")
                };
                assert_eq!(session, "aa-session:current");
                assert_eq!(code, expected);
                assert_eq!(down, pressed == 1);
            }
        }
        for (button, pressed, trailing) in [(255, 0, false), (7, 2, false), (7, 1, true)] {
            let mut payload = PayloadWriter::default();
            payload.string("aa-session:current").unwrap();
            payload.u8(button);
            payload.u8(pressed);
            if trailing {
                payload.u8(0);
            }
            assert!(
                host.command(&Message {
                    kind: 24,
                    payload: payload.finish()
                })
                .is_err()
            );
            assert!(received.try_recv().is_err());
        }
        // Requests are not retained for a later session subscriber.
        drop(received);
        let mut payload = PayloadWriter::default();
        payload.string("obsolete").unwrap();
        payload.u8(7);
        payload.u8(1);
        host.command(&Message {
            kind: 24,
            payload: payload.finish(),
        })
        .unwrap();
        assert!(host.commands.subscribe().try_recv().is_err());
    }
}
