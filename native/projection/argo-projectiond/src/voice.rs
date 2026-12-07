//! Shared selected microphone and exclusive capture. PCM never enters control IPC.
use serde::Serialize;
use serde_json::{Value, json};
use std::{process::Stdio, sync::Arc, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncReadExt, BufReader},
    process::{Child, ChildStdout},
    sync::{OwnedSemaphorePermit, Semaphore, watch},
};

#[derive(Clone, Default, Serialize)]
pub struct Input {
    pub id: String,
    pub name: String,
}
#[derive(Clone, Default, Serialize)]
pub struct Snapshot {
    pub inputs: Vec<Input>,
    pub inventory_available: bool,
    pub selected: String,
    pub muted: bool,
    pub owner: String,
    pub ownership: String,
    pub detail: String,
    pub testing: bool,
    pub test_peak: f64,
    pub test_error: Option<String>,
}
#[derive(Clone)]
pub struct Voice {
    pub state: watch::Sender<Snapshot>,
    lease: Arc<Semaphore>,
    test_cancel: watch::Sender<u64>,
}
impl Default for Voice {
    fn default() -> Self {
        Self {
            state: watch::channel(Snapshot::default()).0,
            lease: Arc::new(Semaphore::new(1)),
            test_cancel: watch::channel(0).0,
        }
    }
}
pub async fn graph() -> Result<Vec<Value>, String> {
    crate::connectivity::music::graph().await
}
pub fn props(node: &Value) -> &Value {
    &node["info"]["props"]
}
fn pulse_inputs(bytes: &[u8]) -> Result<Vec<Input>, String> {
    let sources: Vec<Value> = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    Ok(sources
        .iter()
        .filter(|s| {
            s["properties"]["device.class"] != "monitor"
                && s["properties"]["device.api"] != "bluez5"
                && s["monitor_source"].as_str().unwrap_or("").is_empty()
        })
        .filter_map(|s| {
            let id = s["name"].as_str()?;
            if id.is_empty() || id.len() > 256 || id.ends_with(".monitor") {
                return None;
            }
            Some(Input {
                id: id.into(),
                name: s["description"]
                    .as_str()
                    .unwrap_or("Microphone input")
                    .chars()
                    .take(256)
                    .collect(),
            })
        })
        .take(32)
        .collect())
}
fn pcm_peak(bytes: &[u8]) -> f64 {
    bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|sample| {
            (i16::from_le_bytes([sample[0], sample[1]]) as i32).unsigned_abs() as f64 / 32768.0
        })
        .fold(0.0, f64::max)
        .clamp(0.0, 1.0)
}

#[cfg(test)]
#[test]
fn pulse_fallback_excludes_speaker_monitors_and_bluetooth_inputs() {
    let inputs=pulse_inputs(br#"[{"name":"adc","description":"USB input","monitor_source":"","properties":{"device.class":"sound","device.api":"alsa"}},{"name":"output.monitor","monitor_source":"output","properties":{"device.class":"monitor"}},{"name":"bt","properties":{"device.api":"bluez5"}}]"#).unwrap();
    assert_eq!(inputs.len(), 1);
    assert_eq!(inputs[0].id, "adc");
    assert!(pulse_inputs(b"invalid").is_err());
}
impl Voice {
    #[cfg(test)]
    pub(crate) fn reserve_capture_for_test(&self) -> OwnedSemaphorePermit {
        self.lease.clone().try_acquire_owned().unwrap()
    }
    pub async fn refresh(&self) -> Result<(), String> {
        self.refresh_with_probe(Self::probe_inputs()).await
    }
    async fn refresh_with_probe(
        &self,
        probe: impl std::future::Future<Output = Result<Vec<Input>, String>>,
    ) -> Result<(), String> {
        self.state
            .send_modify(|s| s.ownership = argo_audio_ownership::state().into());
        let inputs = match probe.await {
            Ok(inputs) => inputs,
            Err(error) => {
                self.state.send_modify(|s| {
                    // Keep the saved selection and last known inputs, but do
                    // not let consumers treat them as a current inventory.
                    s.inventory_available = false;
                    if s.owner != "cleanup uncertain" {
                        s.detail = "Microphone inventory unavailable".into();
                    }
                });
                return Err(error);
            }
        };
        self.state.send_modify(|s| {
            if s.selected.is_empty() && inputs.len() == 1 {
                s.selected = inputs[0].id.clone();
            }
            if s.owner != "cleanup uncertain" {
                s.detail = if inputs.iter().any(|n| n.id == s.selected) {
                    "Selected input available"
                } else {
                    "Connect/select the USB ADC or its mixed PipeWire input"
                }
                .into();
            }
            s.inputs = inputs;
            s.inventory_available = true;
        });
        Ok(())
    }
    async fn probe_inputs() -> Result<Vec<Input>, String> {
        let inputs = match graph().await {
            Ok(nodes) => nodes
                .iter()
                .filter(|n| {
                    props(n)["media.class"] == "Audio/Source"
                        && props(n)["device.api"] != "bluez5"
                        && !props(n)["factory.name"]
                            .as_str()
                            .unwrap_or("")
                            .contains("bluez5")
                })
                .filter_map(|n| {
                    Some(Input {
                        id: props(n)["node.name"].as_str()?.into(),
                        name: props(n)["node.description"]
                            .as_str()
                            .unwrap_or("Microphone input")
                            .into(),
                    })
                })
                .take(32)
                .collect::<Vec<_>>(),
            Err(_) => {
                // A malformed property on an unrelated output must not hide inputs.
                let output = tokio::time::timeout(
                    Duration::from_secs(3),
                    tokio::process::Command::new("/usr/bin/pactl")
                        .args(["--format=json", "list", "sources"])
                        .kill_on_drop(true)
                        .output(),
                )
                .await
                .map_err(|_| "Microphone inventory timed out")?
                .map_err(|e| e.to_string())?;
                if !output.status.success() || output.stdout.len() > 4 * 1024 * 1024 {
                    return Err("Microphone inventory unavailable".into());
                }
                pulse_inputs(&output.stdout)?
            }
        };
        Ok(inputs)
    }
    pub fn select(&self, name: &str) -> Result<(), String> {
        let s = self.state.borrow();
        if !s.owner.is_empty() {
            return Err("Stop microphone capture before changing input".into());
        }
        if name.is_empty() || name.len() > 256 || name.contains('\0') {
            return Err("Invalid microphone input reference".into());
        }
        drop(s);
        self.state.send_modify(|s| s.selected = name.into());
        Ok(())
    }
    pub fn stop_test(&self) {
        self.test_cancel
            .send_modify(|generation| *generation = generation.wrapping_add(1));
    }
    pub async fn stop_test_and_wait(&self) -> Result<(), String> {
        self.stop_test();
        let mut state = self.state.subscribe();
        tokio::time::timeout(Duration::from_secs(4), async {
            while state.borrow_and_update().testing {
                state
                    .changed()
                    .await
                    .map_err(|_| "Microphone test state closed")?;
            }
            if state.borrow().owner == "cleanup uncertain" {
                return Err("Microphone capture cleanup is unconfirmed");
            }
            Ok(())
        })
        .await
        .map_err(|_| "Microphone test cleanup timed out".to_string())?
        .map_err(str::to_string)
    }
    pub async fn start_test(&self) -> Result<(), String> {
        let mut cancel = self.test_cancel.subscribe();
        let mut capture = Capture::open_for(self, "setupTest").await?;
        let voice = self.clone();
        voice.state.send_modify(|s| {
            s.test_error = None;
            s.testing = true;
            s.test_peak = 0.0;
            s.detail = "Three-second input level test; audio is not stored".into();
        });
        tokio::spawn(async move {
            let deadline = tokio::time::sleep(Duration::from_secs(3));
            tokio::pin!(deadline);
            let mut last_update = tokio::time::Instant::now();
            loop {
                tokio::select! {
                    _ = &mut deadline => break,
                    _ = cancel.changed() => break,
                    frame = capture.frame() => match frame {
                        Ok(bytes) => {
                            if last_update.elapsed() >= Duration::from_millis(100) {
                                let peak=pcm_peak(&bytes);
                                voice.state.send_modify(|s| s.test_peak=peak);
                                last_update=tokio::time::Instant::now();
                            }
                        }
                        Err(error) => { voice.state.send_modify(|s| s.test_error=Some(error)); break; }
                    }
                }
            }
            if let Err(error) = capture.close().await {
                voice.state.send_modify(|s| {
                    s.test_error = Some(format!("Microphone test cleanup failed: {error}"))
                });
            }
            voice.state.send_modify(|s| {
                s.testing = false;
                s.test_peak = 0.0;
            });
        });
        Ok(())
    }

    pub async fn claim(&self, owner: &str) -> Result<Lease, String> {
        let permit = self
            .lease
            .clone()
            .try_acquire_owned()
            .map_err(|_| "Microphone is already owned by another voice session")?;
        let process_lease = argo_audio_ownership::MicrophoneLease::acquire_for(match owner {
            "androidAuto" => argo_audio_ownership::Owner::AndroidAuto,
            "bluetoothCall" => argo_audio_ownership::Owner::BluetoothCall,
            "setupTest" => argo_audio_ownership::Owner::SetupTest,
            _ => argo_audio_ownership::Owner::LocalAssistant,
        })
        .map_err(|e| e.to_string())?;
        self.refresh().await?;
        let selected = self.state.borrow().selected.clone();
        if !self.state.borrow().inputs.iter().any(|n| n.id == selected) {
            return Err("Selected microphone is unavailable".into());
        }
        self.state.send_modify(|s| s.owner = owner.into());
        Ok(Lease {
            _permit: Some(permit),
            process_lease: Some(process_lease),
            voice: self.clone(),
            source: selected,
        })
    }
}
pub struct Lease {
    process_lease: Option<argo_audio_ownership::MicrophoneLease>,
    _permit: Option<OwnedSemaphorePermit>,
    voice: Voice,
    pub source: String,
}
impl Lease {
    pub(crate) fn poison(&mut self) {
        if let Some(lease) = self.process_lease.take() {
            lease.poison();
        }
        if let Some(permit) = self._permit.take() {
            permit.forget();
        }
        self.voice.state.send_modify(|s|{s.owner="cleanup uncertain".into();s.detail="Microphone cleanup could not be confirmed; restart the daemon before capturing again".into();});
    }
}
impl Drop for Lease {
    fn drop(&mut self) {
        if self._permit.is_some() {
            self.voice.state.send_modify(|s| s.owner.clear());
        }
    }
}

pub fn process(program: &str) -> tokio::process::Command {
    let mut c = tokio::process::Command::new("/usr/bin/setpriv");
    c.args(["--pdeathsig", "TERM", program])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    c
}
pub struct Capture {
    child: Child,
    output: PcmReader<BufReader<ChildStdout>>,
    pub lease: Lease,
}
impl Drop for Capture {
    fn drop(&mut self) {
        if !matches!(self.child.try_wait(), Ok(Some(_))) {
            self.lease.poison();
        }
    }
}
impl Capture {
    pub async fn open(voice: &Voice) -> Result<Self, String> {
        Self::open_for(voice, "androidAuto").await
    }
    async fn open_for(voice: &Voice, owner: &str) -> Result<Self, String> {
        let lease = voice.claim(owner).await?;
        let mut child=process("pw-cat").args(["--record","--raw","--rate","16000","--channels","1","--channel-map","MONO","--format","s16","--latency","20ms","--target",&lease.source,"--properties",
            &json!({"node.name":"argo.aa.microphone","media.role":"Communication","node.dont-reconnect":true,"stream.capture.sink":false}).to_string(),"-"])
            .stdout(Stdio::piped()).spawn().map_err(|e|format!("Cannot open PipeWire microphone: {e}"))?;
        let output = BufReader::with_capacity(
            640,
            child.stdout.take().ok_or("Microphone pipe unavailable")?,
        );
        Ok(Self {
            child,
            output: PcmReader::new(output),
            lease,
        })
    }
    pub async fn frame(&mut self) -> Result<Vec<u8>, String> {
        let mut bytes = self.output.frame().await?;
        if self.lease.voice.state.borrow().muted {
            bytes.fill(0);
        }
        Ok(bytes)
    }
    pub async fn close(&mut self) -> Result<(), String> {
        if self.child.try_wait().map_err(|e| e.to_string())?.is_none() {
            self.child.start_kill().map_err(|e| e.to_string())?;
        }
        self.child.wait().await.map_err(|e| e.to_string())?;
        Ok(())
    }
}

/// The phone grants a bounded credit window; stale acknowledgements cannot
/// open a replacement microphone stream's window.
#[derive(Default)]
pub struct Credits {
    pub session: u32,
    outstanding: u32,
    pending: Vec<u8>,
    pending_since: u64,
    captured: u64,
    delivered: u64,
    limit: u32,
    last_ack: Option<tokio::time::Instant>,
}
impl Credits {
    pub fn start(&mut self, limit: u64) {
        self.pending.clear();
        self.captured = 0;
        self.delivered = 0;
        self.session = self.session.wrapping_add(1).max(1);
        self.outstanding = 0;
        self.limit = limit.clamp(1, 8) as u32;
        self.last_ack = None;
    }
    // PipeWire supplies 20 ms at a time. The phone can acknowledge much more
    // slowly, so retain contiguous PCM and spend one credit on the whole batch.
    pub fn push_pcm(&mut self, timestamp: u64, frame: &[u8]) -> Option<(u64, Vec<u8>)> {
        const FRAME_BYTES: usize = 640;
        const MAX_BYTES: usize = 10 * FRAME_BYTES; // 200 ms, 16 kHz mono s16
        if self.limit == 0 || frame.len() != FRAME_BYTES {
            return None;
        }
        self.captured += 1;
        if self.pending.is_empty() {
            self.pending_since = timestamp;
        }
        if self.pending.len() == MAX_BYTES {
            self.pending.drain(..FRAME_BYTES);
            self.pending_since = self.pending_since.saturating_add(20_000);
        }
        self.pending.extend_from_slice(frame);
        if !self.ready() {
            return None;
        }
        self.delivered += (self.pending.len() / FRAME_BYTES) as u64;
        Some((self.pending_since, std::mem::take(&mut self.pending)))
    }

    pub fn ready(&self) -> bool {
        self.limit > 0 && self.outstanding < self.limit
    }
    pub fn sent(&mut self) {
        if self.outstanding == 0 {
            self.last_ack = Some(tokio::time::Instant::now());
        }
        self.outstanding += 1;
    }
    pub fn ack(&mut self, session: u64, count: u64) -> bool {
        if session == self.session as u64 && count > 0 && count <= self.outstanding as u64 {
            self.last_ack = Some(tokio::time::Instant::now());
            self.outstanding -= count as u32;
            return true;
        }
        false
    }
    pub fn expired(&self) -> bool {
        self.outstanding > 0
            && self
                .last_ack
                .is_some_and(|t| t.elapsed() >= Duration::from_secs(5))
    }
    pub fn stop(&mut self) {
        if self.limit != 0 {
            crate::daemon_log!(
                Info,
                "microphone",
                "AA 20ms blocks: captured={} forwarded={}",
                self.captured,
                self.delivered
            );
        }
        self.pending.clear();
        self.limit = 0;
        self.outstanding = 0;
    }
}

struct PcmReader<R> {
    input: R,
    frame: [u8; 640],
    used: usize,
    deadline: tokio::time::Instant,
}
impl<R: AsyncRead + Unpin> PcmReader<R> {
    fn new(input: R) -> Self {
        Self {
            input,
            frame: [0; 640],
            used: 0,
            deadline: tokio::time::Instant::now() + Duration::from_secs(2),
        }
    }
    async fn frame(&mut self) -> Result<Vec<u8>, String> {
        // A cancelled select never discards a partially read PCM sample/frame.
        while self.used < self.frame.len() {
            let n = tokio::time::timeout_at(
                self.deadline,
                self.input.read(&mut self.frame[self.used..]),
            )
            .await
            .map_err(|_| "Microphone input stalled")?
            .map_err(|_| "Microphone disconnected")?;
            if n == 0 {
                return Err("Microphone disconnected".into());
            }
            self.used += n;
        }
        self.used = 0;
        self.deadline = tokio::time::Instant::now() + Duration::from_secs(2);
        Ok(self.frame.to_vec())
    }
}
#[cfg(test)]
mod tests {
    #[test]
    fn setup_meter_exports_only_bounded_levels() {
        assert_eq!(super::pcm_peak(&[]), 0.0);
        assert_eq!(super::pcm_peak(&[0, 0, 0]), 0.0);
        assert_eq!(super::pcm_peak(&i16::MIN.to_le_bytes()), 1.0);
        assert_eq!(super::pcm_peak(&16384i16.to_le_bytes()), 0.5);
    }

    use super::*;
    use futures_util::FutureExt;
    use tokio::io::AsyncWriteExt;

    #[tokio::test]
    async fn inventory_probe_distinguishes_empty_success_from_stale_failed_inputs() {
        let voice = Voice::default();
        assert_eq!(
            serde_json::to_value(voice.state.borrow().clone()).unwrap()["inventory_available"],
            false
        );
        voice.select("remembered.adc").unwrap();
        voice
            .refresh_with_probe(async {
                Ok(vec![Input {
                    id: "remembered.adc".into(),
                    name: "USB ADC".into(),
                }])
            })
            .await
            .unwrap();
        assert!(voice.state.borrow().inventory_available);
        assert_eq!(voice.state.borrow().inputs.len(), 1);
        assert_eq!(
            voice
                .refresh_with_probe(async { Err("probe failed".into()) })
                .await,
            Err("probe failed".into())
        );
        let failed = voice.state.borrow().clone();
        assert!(!failed.inventory_available);
        assert_eq!(failed.selected, "remembered.adc");
        assert_eq!(failed.inputs[0].id, "remembered.adc");
        assert_eq!(failed.detail, "Microphone inventory unavailable");

        voice
            .refresh_with_probe(async { Ok(Vec::new()) })
            .await
            .unwrap();
        let empty = voice.state.borrow().clone();
        assert!(empty.inventory_available);
        assert!(empty.inputs.is_empty());
        assert_eq!(empty.selected, "remembered.adc");
    }

    #[tokio::test]
    async fn inventory_availability_does_not_flap_during_probe_or_capture_updates() {
        let voice = Voice::default();
        voice
            .refresh_with_probe(async {
                Ok(vec![Input {
                    id: "adc".into(),
                    name: "USB ADC".into(),
                }])
            })
            .await
            .unwrap();
        assert_eq!(voice.state.borrow().selected, "adc");
        let (complete, result) = tokio::sync::oneshot::channel();
        let mut refresh = Box::pin(voice.refresh_with_probe(async { result.await.unwrap() }));
        assert!(refresh.as_mut().now_or_never().is_none());
        assert!(voice.state.borrow().inventory_available);

        let lease = Lease {
            process_lease: None,
            _permit: Some(voice.reserve_capture_for_test()),
            voice: voice.clone(),
            source: "adc".into(),
        };
        voice.state.send_modify(|s| {
            s.owner = "setupTest".into();
            s.testing = true;
            s.test_peak = 0.5;
        });
        assert!(voice.state.borrow().inventory_available);
        drop(lease);
        assert!(voice.state.borrow().owner.is_empty());
        assert!(voice.state.borrow().inventory_available);
        assert!(complete.send(Err("inventory lost".into())).is_ok());
        assert!(refresh.await.is_err());
        assert!(!voice.state.borrow().inventory_available);
        voice.state.send_modify(|s| s.owner = "androidAuto".into());
        assert!(!voice.state.borrow().inventory_available);
    }

    #[tokio::test(start_paused = true)]
    async fn pcm_select_cancellation_retains_partial_samples_and_stall_is_bounded() {
        let (mut writer, reader) = tokio::io::duplex(1280);
        let mut reader = PcmReader::new(reader);
        writer.write_all(&[7; 213]).await.unwrap();
        assert!(reader.frame().now_or_never().is_none());
        writer.write_all(&[8; 427]).await.unwrap();
        let frame = reader.frame().await.unwrap();
        assert_eq!(&frame[..213], &[7; 213]);
        assert_eq!(&frame[213..], &[8; 427]);
        tokio::time::advance(Duration::from_secs(3)).await;
        assert!(reader.frame().await.is_err());
    }
    #[test]
    fn delayed_ack_preserves_pcm_order_and_first_timestamp() {
        let mut mic = Credits::default();
        mic.start(1);
        mic.sent();
        for n in 1..=5 {
            assert!(mic.push_pcm(n * 20_000, &[n as u8; 640]).is_none());
        }
        assert!(mic.ack(1, 1));
        let (ts, pcm) = mic.push_pcm(120_000, &[6; 640]).unwrap();
        assert_eq!(ts, 20_000);
        assert_eq!(pcm.len(), 6 * 640);
        for (i, block) in pcm.chunks_exact(640).enumerate() {
            assert_eq!(block, &[(i + 1) as u8; 640]);
        }
        mic.sent();
        for n in 0..20 {
            assert!(mic.push_pcm(n * 20_000, &[1; 640]).is_none());
        }
        assert_eq!(mic.pending.len(), 6400);
        mic.stop();
        mic.start(1);
        assert_eq!(mic.push_pcm(42, &[2; 640]).unwrap(), (42, vec![2; 640]));
    }

    #[test]
    fn microphone_protocol_controls_bounded_credit_and_replacement() {
        use crate::aa_channels::{Channels, DisplayConfig, Effect, Proto};
        let mut channels = Channels::new(DisplayConfig::default());
        channels.handle(0, 5, &[]).unwrap();
        channels
            .handle(9, 7, &Proto::default().number(1, 0).number(2, 9).finish())
            .unwrap();
        let request = Proto::default().number(1, 1).number(4, 200).finish();
        assert!(matches!(
            channels.handle(9, 0x8005, &request).unwrap().as_slice(),
            [Effect::Microphone(true, 200)]
        ));
        channels
            .handle(9, 0x8000, &Proto::default().number(1, 1).finish())
            .unwrap();
        let effects = channels.handle(9, 0x8005, &request).unwrap();
        let mut credit = Credits::default();
        for e in effects {
            if let Effect::Microphone(true, limit) = e {
                credit.start(limit);
            }
        }
        for _ in 0..8 {
            assert!(credit.ready());
            credit.sent();
        }
        assert!(!credit.ready());
        let old = credit.session;
        credit.ack(old as u64, 9);
        assert!(!credit.ready());
        credit.ack(old as u64, 1);
        assert!(credit.ready());
        credit.stop();
        assert!(!credit.ready());
        credit.start(1);
        credit.sent();
        credit.ack(old as u64, 1);
        assert!(!credit.ready());
        credit.ack(credit.session as u64, 1);
        assert!(credit.ready());
    }
    #[test]
    fn exclusive_input_lease_stays_closed_after_uncertain_cleanup() {
        let voice = Voice::default();
        let permit = voice.lease.clone().try_acquire_owned().unwrap();
        let mut lease = Lease {
            process_lease: None,
            _permit: Some(permit),
            voice: voice.clone(),
            source: "adc.mix".into(),
        };
        assert!(voice.lease.clone().try_acquire_owned().is_err());
        lease.poison();
        drop(lease);
        assert!(voice.lease.clone().try_acquire_owned().is_err());
        assert_eq!(voice.state.borrow().owner, "cleanup uncertain");
    }
}
