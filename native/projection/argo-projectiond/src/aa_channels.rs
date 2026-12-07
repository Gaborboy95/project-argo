//! Minimal AA channel messages. Wire field numbers are interoperability facts;
//! no generated/vendor protocol implementation or credentials are included.
use crate::metadata::navigation;
use std::collections::{BTreeMap, BTreeSet};

// (Argo IPC button index, Android Auto keycode), in capability-mask bit order.
pub(crate) const INPUT_KEYS: [(u8, u64); 11] = [
    (9, 88),
    (13, 126),
    (14, 127),
    (8, 87),
    (7, 85),
    (15, 65538), // Open navigation
    (16, 65537), // Open media
    (18, 89),    // Rewind
    (19, 90),    // Fast forward
    (20, 168),   // Zoom in
    (21, 169),   // Zoom out
];
// Navigation keys have no media capability-mask bit.
pub(crate) const SCREEN_KEYS: [(u8, u64); 7] = [
    (1, 4),
    (2, 23),
    (3, 19),
    (4, 20),
    (5, 21),
    (6, 22),
    (12, 84), // Android Auto uses KEYCODE_SEARCH for the steering-wheel assistant.
];
const ROTARY_KEY: u64 = 65536;
const INPUT_CAPABILITIES: u16 = (1 << INPUT_KEYS.len()) - 1;

#[derive(Default, Clone)]
pub struct Proto(Vec<u8>);
impl Proto {
    fn var(&mut self, mut value: u64) {
        while value >= 128 {
            self.0.push(value as u8 | 128);
            value >>= 7;
        }
        self.0.push(value as u8);
    }
    pub fn number(mut self, field: u32, value: u64) -> Self {
        self.var((field as u64) << 3);
        self.var(value);
        self
    }
    pub fn bytes(mut self, field: u32, value: &[u8]) -> Self {
        self.var(((field as u64) << 3) | 2);
        self.var(value.len() as u64);
        self.0.extend(value);
        self
    }
    pub fn nested(self, field: u32, value: Self) -> Self {
        self.bytes(field, &value.0)
    }
    pub fn finish(self) -> Vec<u8> {
        self.0
    }
}
pub fn numbers(bytes: &[u8]) -> Result<BTreeMap<u32, u64>, String> {
    fn var(bytes: &mut &[u8]) -> Result<u64, String> {
        let mut value = 0;
        for shift in (0..70).step_by(7) {
            let (&byte, rest) = bytes.split_first().ok_or("truncated protobuf varint")?;
            *bytes = rest;
            if shift == 63 && byte > 1 {
                return Err("protobuf integer overflow".into());
            }
            value |= ((byte & 127) as u64) << shift;
            if byte < 128 {
                return Ok(value);
            }
        }
        Err("protobuf integer overflow".into())
    }
    let mut input = bytes;
    let mut fields = BTreeMap::new();
    let mut count = 0;
    while !input.is_empty() {
        count += 1;
        if count > 1024 {
            return Err("protobuf field limit".into());
        }
        let tag = var(&mut input)?;
        let field = tag >> 3;
        if field == 0 || field > 0x1fff_ffff {
            return Err("invalid protobuf tag".into());
        }
        let size = match tag & 7 {
            0 => {
                fields.insert(field as u32, var(&mut input)?);
                continue;
            }
            1 => 8,
            5 => 4,
            2 => usize::try_from(var(&mut input)?).map_err(|_| "protobuf length overflow")?,
            _ => return Err("unsupported protobuf wire type".into()),
        };
        input = input.get(size..).ok_or("truncated protobuf field")?;
    }
    Ok(fields)
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DisplayConfig {
    pub width: u16,
    pub height: u16,
    pub dpi: u16,
    pub fps: u8,
    pub right_driver: bool,
    pub view_insets: [u16; 4], // left, top, right, bottom; encoded pixels
    pub safe_insets: [u16; 4], // relative to the remaining view area
}
impl Default for DisplayConfig {
    fn default() -> Self {
        Self {
            width: 1280,
            height: 720,
            dpi: 160,
            fps: 30,
            right_driver: false,
            view_insets: [0; 4],
            safe_insets: [0; 4],
        }
    }
}
impl DisplayConfig {
    pub fn content_width(&self) -> u16 {
        self.width - self.view_insets[0] - self.view_insets[2]
    }
    pub fn content_height(&self) -> u16 {
        self.height - self.view_insets[1] - self.view_insets[3]
    }
    fn ui_config(&self) -> Proto {
        fn insets(v: [u16; 4]) -> Proto {
            Proto::default()
                .number(1, v[1].into())
                .number(2, v[3].into())
                .number(3, v[0].into())
                .number(4, v[2].into())
        }
        Proto::default()
            .nested(1, insets(self.view_insets))
            .nested(2, insets(self.safe_insets))
            .nested(3, insets(self.safe_insets))
    }
    pub fn validate(&self) -> Result<(), String> {
        if !crate::configuration::MODES.contains(&(self.width, self.height))
            || !crate::configuration::FPS.contains(&self.fps)
            || !(80..=640).contains(&self.dpi)
        {
            return Err(
                "AA display requires 800x480, 1280x720 or 1920x1080, 30/60 FPS and 80..640 DPI"
                    .into(),
            );
        }
        {
            let v = self.view_insets;
            let dimensions = [self.width, self.height];
            if u32::from(v[0]) + u32::from(v[2]) >= u32::from(dimensions[0])
                || u32::from(v[1]) + u32::from(v[3]) >= u32::from(dimensions[1])
            {
                return Err("View Area must leave nonempty encoded content".into());
            }
        }
        let v = self.safe_insets;
        if u32::from(v[0]) + u32::from(v[2]) >= u32::from(self.content_width())
            || u32::from(v[1]) + u32::from(v[3]) >= u32::from(self.content_height())
        {
            return Err("Safe Area must leave nonempty visible content".into());
        }
        Ok(())
    }
}
/// Live sensor values, using the scalar wire units defined by AA sensor.proto.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VehicleTelemetry {
    pub speed_mm_s: Option<i32>,
    pub rpm_e3: Option<i32>,
    pub outside_c_e3: Option<i32>,
    pub night_mode: Option<bool>,
}

impl VehicleTelemetry {
    pub fn from_ipc(bytes: &[u8]) -> Result<Self, String> {
        let mut reader = crate::ipc::PayloadReader::new(bytes);
        let mask = reader
            .u8()
            .filter(|v| v & !15 == 0)
            .ok_or("invalid vehicle telemetry mask")?;
        let mut field =
            |bit, range: std::ops::RangeInclusive<i32>| -> Result<Option<i32>, String> {
                if mask & bit == 0 {
                    return Ok(None);
                }
                let value = reader.u32().ok_or("missing vehicle telemetry value")? as i32;
                if !range.contains(&value) {
                    return Err("out-of-range vehicle telemetry".into());
                }
                Ok(Some(value))
            };
        let result = Self {
            speed_mm_s: field(1, 0..=200000)?,
            rpm_e3: field(2, 0..=30000000)?,
            outside_c_e3: field(4, -100000..=150000)?,
            night_mode: field(8, 0..=1)?.map(|value| value != 0),
        };
        if !reader.done() {
            return Err("trailing vehicle telemetry data".into());
        }
        Ok(result)
    }

    fn samples(self) -> [(u32, Option<i32>); 4] {
        [
            (3, self.speed_mm_s),
            (4, self.rpm_e3),
            (11, self.outside_c_e3),
            (10, self.night_mode.map(i32::from)),
        ]
    }
}

fn sensor_record(kind: u32, value: i32) -> Proto {
    // Negative protobuf int32 values are sign-extended to ten-byte varints.
    Proto::default().nested(kind, Proto::default().number(1, value as i64 as u64))
}

pub const CLUSTER_VIDEO: u8 = 19;
pub const CLUSTER_INPUT: u8 = 20;

pub fn discovery(display: &DisplayConfig) -> Vec<u8> {
    discovery_codecs(display, false, &BTreeSet::new(), false)
}
fn discovery_codecs(
    display: &DisplayConfig,
    hevc: bool,
    offered: &BTreeSet<u32>,
    cluster: bool,
) -> Vec<u8> {
    let ping = Proto::default()
        .number(1, 5000) // timeout_ms
        .number(2, 1500) // interval_ms
        .number(3, 500) // high_latency_threshold_ms
        .number(4, 5); // tracked_ping_count

    let connection = Proto::default().nested(1, ping);

    let headunit_info = Proto::default()
        .bytes(1, b"Project Argo") // make
        .bytes(2, b"Universal") // model
        .bytes(3, b"2026") // year
        .bytes(4, b"argo-001") // vehicle_id
        .bytes(5, b"Project Argo") // head_unit_make
        .bytes(6, b"Argo Head Unit") // head_unit_model
        .bytes(7, b"1") // software build
        .bytes(8, b"1.0"); // software version

    let mut response = Proto::default()
        // Deprecated identity fields — retained for compatibility.
        .bytes(2, b"Project Argo")
        .bytes(3, b"Universal")
        .bytes(4, b"2026")
        .bytes(5, b"argo-001")
        // DriverPosition is zero-based:
        // LEFT=0, RIGHT=1.
        .number(6, if display.right_driver { 1 } else { 0 })
        .bytes(7, b"Project Argo")
        .bytes(8, b"Argo Head Unit")
        .bytes(9, b"1")
        .bytes(10, b"1.0")
        // can_play_native_media_during_vr
        .number(11, 1)
        // display_name
        .bytes(14, b"Project Argo")
        // probe_for_support = false
        .number(15, 0)
        // Modern AA configuration.
        .nested(16, connection)
        .nested(17, headunit_info);
    let mut sensors = Proto::default();
    for sensor in [10, 13].into_iter().chain(offered.iter().copied()) {
        sensors = sensors.nested(1, Proto::default().number(1, sensor.into()));
    }
    response = response.nested(1, Proto::default().number(1, 1).nested(2, sensors));
    let video = Proto::default()
        .number(
            1,
            match display.width {
                800 => 1,
                1920 => 3,
                _ => 2,
            },
        )
        .number(2, if display.fps == 60 { 1 } else { 2 })
        .number(
            3,
            u64::from(display.view_insets[0] + display.view_insets[2]),
        )
        .number(
            4,
            u64::from(display.view_insets[1] + display.view_insets[3]),
        )
        .nested(11, display.ui_config())
        .number(5, display.dpi as u64)
        .number(8, 10000)
        .number(10, 3);
    let mut sink = Proto::default().number(1, 3).nested(4, video);
    if hevc {
        // Keep H.264 at index 0; HEVC is index 1, selected by the phone.
        // MediaCodecType VIDEO_H265 = 7 (LIVI b8651d7).
        let hevc_config = Proto::default()
            .number(
                1,
                match display.width {
                    800 => 1,
                    1920 => 3,
                    _ => 2,
                },
            )
            .number(2, if display.fps == 60 { 1 } else { 2 })
            .number(
                3,
                u64::from(display.view_insets[0] + display.view_insets[2]),
            )
            .number(
                4,
                u64::from(display.view_insets[1] + display.view_insets[3]),
            )
            .nested(11, display.ui_config())
            .number(5, display.dpi as u64)
            .number(8, 10000)
            .number(10, 7);
        sink = sink.nested(4, hevc_config);
    }
    response = response.nested(
        1,
        Proto::default().number(1, 3).nested(
            3,
            sink.number(5, 1) // available_while_in_call = true
                .number(7, 0), // MAIN display
        ),
    );
    if cluster {
        // A separate H.264 instrument display (800 x 480 at 30 Hz).
        let tier = Proto::default()
            .number(1, 1)
            .number(2, 2)
            .number(5, 160)
            .number(8, 10000)
            .number(10, 3);
        let sink = Proto::default()
            .number(1, 3)
            .nested(4, tier)
            .number(6, 1)
            .number(7, 1);
        response = response
            .nested(
                1,
                Proto::default()
                    .number(1, CLUSTER_VIDEO.into())
                    .nested(3, sink),
            )
            .nested(
                1,
                Proto::default()
                    .number(1, CLUSTER_INPUT.into())
                    .nested(4, Proto::default().number(5, 1)),
            );
    }
    for format in crate::configuration::AUDIO {
        let (channel, role, rate, channels) = (
            u64::from(format.channel),
            u64::from(format.role),
            u64::from(format.rate),
            u64::from(format.channels),
        );
        let config = Proto::default()
            .number(1, rate)
            .number(2, u64::from(format.bits))
            .number(3, channels);
        response = response.nested(
            1,
            Proto::default().number(1, channel).nested(
                3,
                Proto::default()
                    .number(1, 1)
                    .number(2, role)
                    .nested(3, config)
                    .number(5, 1),
            ),
        );
    }
    let mic_config = Proto::default()
        .number(1, 16000) // sampling_rate
        .number(2, 16) // bits
        .number(3, 1); // mono

    response = response.nested(
        1,
        Proto::default().number(1, 9).nested(
            5, // MediaSourceService
            Proto::default()
                .number(1, 1) // PCM
                .nested(2, mic_config)
                // Retain the working AA discovery contract (also LIVI b8651d7).
                // This flag is not the local capture lease: Voice still rejects
                // capture when HFP owns the microphone, or no input is selected.
                .number(3, 1), // available_while_in_call
        ),
    );
    let touch = Proto::default()
        .number(1, display.content_width() as u64)
        .number(2, display.content_height() as u64);

    response = response.nested(
        1,
        Proto::default()
            .number(1, u64::from(crate::metadata::CHANNEL))
            .nested(9, Proto::default()),
    );
    // Maneuver text is independent of the secondary video display.
    response = response.nested(
        1,
        Proto::default()
            .number(1, navigation::CHANNEL.into())
            .nested(8, Proto::default().number(1, 500).number(2, 2)),
    );
    response
        .nested(
            1,
            Proto::default().number(1, 8).nested(
                4,
                INPUT_KEYS
                    .iter()
                    .chain(&SCREEN_KEYS)
                    .fold(Proto::default(), |input, &(_, key)| input.number(1, key))
                    .number(1, ROTARY_KEY)
                    .nested(2, touch),
            ),
        )
        .finish()
}
pub struct Reply {
    pub channel: u8,
    pub id: u16,
    pub control: bool,
    pub body: Vec<u8>,
}
impl Reply {
    pub fn microphone_pcm(timestamp_us: u64, pcm: &[u8]) -> Self {
        let mut body = Vec::with_capacity(8 + pcm.len());
        body.extend_from_slice(&timestamp_us.to_be_bytes());
        body.extend_from_slice(pcm);
        Self::new(9, 0, body)
    }

    pub fn new(channel: u8, id: u16, body: Vec<u8>) -> Self {
        Self {
            channel,
            id,
            control: matches!(id,7..=9|0x18..=0x1a),
            body,
        }
    }
}
pub enum Effect {
    VideoCodec(crate::media::VideoCodec),
    Reply(Reply),
    Video(bool),
    Established,
    ClusterStopped,
    HostReturn,
    Audio(u8, bool),
    Microphone(bool, u64),
    MicrophoneAck(u64, u64),
    MicrophoneStop,
    Media(u8, bytes::Bytes),
    End,
    Metadata(crate::metadata::Update),
}
pub struct Channels {
    pub cluster: bool,
    cluster_focus_sent: bool,
    main_frame_seen: bool,
    offer_hevc: bool,
    telemetry: VehicleTelemetry,
    offered_sensors: BTreeSet<u32>,
    subscribed_sensors: BTreeSet<u32>,
    video_config: u64,
    display: DisplayConfig,
    open: BTreeSet<u8>,
    setup: BTreeSet<u8>,
    sessions: BTreeMap<u8, u64>,
    // IPC/Flutter contact identity is not an Android MotionEvent pointer ID.
    pointers: BTreeMap<u16, (u8, u32, u32)>,
    reported_large_pointer: bool,
    discovered: bool,
    // Explicit host/phone return remains in effect until a host activation.
    video_requested: bool,
    metadata_warnings: BTreeSet<(u8, u16)>,
}
impl Channels {
    pub fn new(display: DisplayConfig) -> Self {
        Self {
            display,
            cluster: false,
            cluster_focus_sent: false,
            main_frame_seen: false,
            offer_hevc: false,
            telemetry: VehicleTelemetry::default(),
            offered_sensors: BTreeSet::new(),
            subscribed_sensors: BTreeSet::new(),
            video_config: 0,
            open: BTreeSet::new(),
            setup: BTreeSet::new(),
            sessions: BTreeMap::new(),
            pointers: BTreeMap::new(),
            reported_large_pointer: false,
            discovered: false,
            video_requested: true,
            metadata_warnings: BTreeSet::new(),
        }
    }
    pub fn with_hevc(display: DisplayConfig, offer_hevc: bool) -> Self {
        Self {
            offer_hevc,
            ..Self::new(display)
        }
    }
    pub fn update_telemetry(&mut self, next: VehicleTelemetry) -> Vec<Reply> {
        let previous = std::mem::replace(&mut self.telemetry, next);
        let mut replies = Vec::new();
        for ((kind, value), (_, old)) in next.samples().into_iter().zip(previous.samples()) {
            if let Some(v) = value
                && value != old
                && self.subscribed_sensors.contains(&kind)
            {
                replies.push(Reply::new(1, 0x8003, sensor_record(kind, v).finish()));
            }
        }
        replies
    }

    pub fn set_video_requested(&mut self, requested: bool) {
        self.video_requested = requested;
    }

    pub fn cluster_focus(&self) -> Option<Reply> {
        (self.cluster && self.main_frame_seen && self.setup.contains(&CLUSTER_VIDEO)).then(|| {
            Reply::new(
                CLUSTER_VIDEO,
                0x8008,
                Proto::default().number(1, 1).finish(),
            )
        })
    }
    fn request_cluster_focus(&mut self, effects: &mut Vec<Effect>) {
        if !self.cluster_focus_sent
            && let Some(focus) = self.cluster_focus()
        {
            self.cluster_focus_sent = true;
            effects.push(Effect::Reply(focus));
        }
    }
    pub fn handle(&mut self, channel: u8, id: u16, body: &[u8]) -> Result<Vec<Effect>, String> {
        self.handle_message(channel, id, bytes::Bytes::copy_from_slice(body))
    }

    pub fn handle_message(
        &mut self,
        channel: u8,
        id: u16,
        mut body: bytes::Bytes,
    ) -> Result<Vec<Effect>, String> {
        use bytes::Buf;
        let reply = |ch, id, body| Effect::Reply(Reply::new(ch, id, body));
        // Deny an open request normally, but ignore stale frames for a display
        // the head unit did not offer. They cannot affect the main session.
        if !self.cluster && matches!(channel, CLUSTER_VIDEO | CLUSTER_INPUT) && id != 7 {
            return Ok(vec![]);
        }
        let cluster_video = self.cluster && channel == CLUSTER_VIDEO;
        if id <= 1 && ((3..=6).contains(&channel) || cluster_video) {
            let session = *self
                .sessions
                .get(&channel)
                .ok_or("AA media before stream start")?;
            if id == 0 {
                if body.len() < 8 {
                    return Err("short timestamped AA media".into());
                }
                body.advance(8);
            }
            if body.len() > 4 * 1024 * 1024 {
                return Err("AA media size limit".into());
            }
            let first_main_frame = channel == 3
                && self.cluster
                && !self.main_frame_seen
                && body.windows(4).any(|w| {
                    w[..3] == [0, 0, 1]
                        && if self.video_config == 0 {
                            matches!(w[3] & 31, 1..=5)
                        } else {
                            (w[3] >> 1) & 63 <= 31
                        }
                });
            let mut effects = vec![
                Effect::Media(channel, body),
                reply(
                    channel,
                    0x8004,
                    Proto::default().number(1, session).number(2, 1).finish(),
                ),
            ];
            if first_main_frame {
                self.main_frame_seen = true;
                self.request_cluster_focus(&mut effects);
            }
            return Ok(effects);
        }
        let body = body.as_ref();
        if id == 9 && self.cluster && matches!(channel, CLUSTER_INPUT | CLUSTER_VIDEO) {
            self.open.remove(&channel);
            self.setup.remove(&channel);
            self.sessions.remove(&channel);
            if cluster_video {
                self.cluster_focus_sent = false;
                return Ok(vec![Effect::ClusterStopped]);
            }
            return Ok(vec![]);
        }
        if id == 9 && channel == 1 {
            self.open.remove(&1);
            self.subscribed_sensors.clear();
            return Ok(vec![]);
        }
        if id == 9 && matches!(channel, navigation::CHANNEL | 8) {
            if !self.open.remove(&channel) {
                return Ok(vec![]);
            }
            return Ok(vec![Effect::Metadata(if channel == navigation::CHANNEL {
                crate::metadata::Update::Navigation(navigation::Event::Stop)
            } else {
                crate::metadata::Update::MediaCommands(0)
            })]);
        }
        if (channel == 0 && matches!(id, 5 | 23))
            || (channel == crate::metadata::CHANNEL && matches!(id, 0x8001 | 0x8003))
            || (channel == navigation::CHANNEL && matches!(id, 0x8003..=0x8007))
        {
            let permitted = channel == 0 || self.open.contains(&channel);
            let update = if permitted {
                crate::metadata::parse(channel, id, body)
            } else {
                Err("metadata channel not open".into())
            };
            let mut effects = match update {
                Ok(value) => vec![Effect::Metadata(value)],
                Err(error) => {
                    if self.metadata_warnings.insert((channel, id)) {
                        crate::daemon_log!(
                            Warn,
                            "metadata",
                            "discarded optional message ch={channel} id={id:#x}: {error} (further failures suppressed for this session/type)"
                        );
                    }
                    vec![]
                }
            };
            if channel == 0 && id == 5 {
                if !self.discovered {
                    self.offered_sensors.extend(
                        self.telemetry
                            .samples()
                            .into_iter()
                            .filter_map(|(kind, v)| (kind != 10 && v.is_some()).then_some(kind)),
                    );
                    crate::daemon_log!(
                        Info,
                        "aa-channels",
                        "AA service discovery: existing media/input services plus read-only media and navigation status"
                    );
                }
                self.discovered = true;
                effects.insert(
                    0,
                    reply(
                        0,
                        6,
                        discovery_codecs(
                            &self.display,
                            self.offer_hevc,
                            &self.offered_sensors,
                            self.cluster,
                        ),
                    ),
                );
            }
            return Ok(effects);
        }
        if matches!(channel, crate::metadata::CHANNEL | navigation::CHANNEL) && id != 7 {
            return Ok(vec![]);
        }
        let fields = match numbers(body) {
            Ok(fields) => fields,
            Err(_) if channel == navigation::CHANNEL => return Ok(vec![]),
            Err(error) => return Err(error),
        };
        let number = |field| fields.get(&field).copied();
        if id == 7 {
            // A multiplexed service may be opened on its own channel with an
            // empty body. On the control channel the service ID is mandatory.
            let target = number(2)
                .or_else(|| (channel != 0).then_some(u64::from(channel)))
                .ok_or("channel open missing service")?;
            crate::daemon_log!(
                Debug,
                "aa-channels",
                "AA channel open request: service={} via_ch={}",
                target,
                channel
            );
            let supported = self.discovered
                && (matches!(target, 1 | 3..=6 | 8..=11)
                    || (self.cluster
                        && (target == u64::from(CLUSTER_VIDEO)
                            || target == u64::from(CLUSTER_INPUT))))
                && (channel == 0 || target == u64::from(channel));
            crate::daemon_log!(
                Debug,
                "aa-channels",
                "AA channel open response: service={} supported={}",
                target,
                supported
            );
            let newly_opened = supported && self.open.insert(target as u8);
            let mut effects = vec![reply(
                channel,
                8,
                Proto::default()
                    .number(1, if supported { 0 } else { 1 })
                    .finish(),
            )];
            if newly_opened && target == u64::from(navigation::CHANNEL) {
                // InstrumentClusterStart subscribes the head unit to the
                // phone's notifications. It carries no route status or payload.
                effects.push(reply(navigation::CHANNEL, 0x8001, vec![]));
            }
            if supported && target == 8 {
                effects.push(Effect::Metadata(crate::metadata::Update::MediaCommands(
                    INPUT_CAPABILITIES,
                )));
            }
            return Ok(effects);
        }
        if channel == 0 {
            return Ok(match id {
                5 => {
                    if !self.discovered {
                        crate::daemon_log!(
                            Info,
                            "aa-channels",
                            "AA service discovery response: input, H.264, media/speech/system audio, microphone, night/driving sensors"
                        );
                    }
                    self.discovered = true;
                    vec![reply(
                        0,
                        6,
                        discovery_codecs(
                            &self.display,
                            self.offer_hevc,
                            &self.offered_sensors,
                            self.cluster,
                        ),
                    )]
                }
                11 => vec![reply(0, 12, body.to_vec())],
                13 => {
                    // Phone navigation owns guidance unless it explicitly gives focus
                    // back to the head unit. The request's focus_type is optional.
                    let focus = if number(1) == Some(1) { 1 } else { 2 };
                    crate::daemon_log!(
                        Info,
                        "aa-channels",
                        "AA navigation focus: {}",
                        if focus == 2 { "projected" } else { "native" }
                    );
                    vec![reply(0, 14, Proto::default().number(1, focus).finish())]
                }
                15 => {
                    let mut effects = Vec::new();
                    if let Some(stop) = self.stop_navigation() {
                        effects.push(Effect::Reply(stop));
                    }
                    effects.extend([reply(0, 16, Vec::new()), Effect::End]);
                    effects
                }
                18 => {
                    let focus_type = number(1).unwrap_or(0);

                    let focus_state = match focus_type {
                        1 => 1, // GAIN -> GAIN
                        2 => 2, // GAIN_TRANSIENT -> GAIN_TRANSIENT
                        3 => 2, // MAY_DUCK -> GAIN_TRANSIENT
                        4 => 3, // RELEASE -> LOSS
                        _ => 3, // unknown -> LOSS
                    };

                    crate::daemon_log!(
                        Debug,
                        "aa-channels",
                        "AA AudioFocusResponse: request={} response={}",
                        focus_type,
                        focus_state
                    );

                    vec![reply(
                        0,
                        19,
                        Proto::default().number(1, focus_state).finish(),
                    )]
                }
                4 | 12 | 17 | 23 => vec![],
                _ => vec![],
            });
        }
        if !self.open.contains(&channel) {
            return Err(format!("AA message for unopened channel {channel}"));
        }
        if channel == 1 && id == 0x8001 {
            let kind = number(1).ok_or("sensor request missing type")?;
            if let Ok(sensor) = u32::try_from(kind)
                && (sensor == 10 || self.offered_sensors.contains(&sensor))
            {
                self.subscribed_sensors.insert(sensor);
                let mut effects = vec![reply(1, 0x8002, Proto::default().number(1, 0).finish())];
                if let Some(value) = self
                    .telemetry
                    .samples()
                    .into_iter()
                    .find_map(|(k, v)| (k == sensor).then_some(v).flatten())
                {
                    effects.push(reply(1, 0x8003, sensor_record(sensor, value).finish()));
                }
                return Ok(effects);
            }
            if kind != 13 {
                return Ok(vec![reply(
                    1,
                    0x8002,
                    Proto::default().number(1, 1).finish(),
                )]);
            }
            // Without normalized inputs, retain conservative restrictions. No
            // fake speed/RPM/parking-brake data is advertised.
            return Ok(vec![
                reply(1, 0x8002, Proto::default().number(1, 0).finish()),
                reply(
                    1,
                    0x8003,
                    Proto::default()
                        .nested(kind as u32, Proto::default().number(1, 31))
                        .finish(),
                ),
            ]);
        }
        if self.cluster && channel == CLUSTER_INPUT && matches!(id, 0x8002 | 0x19) {
            return Ok(vec![reply(
                channel,
                if id == 0x19 { 0x1a } else { 0x8003 },
                Proto::default().number(1, 0).finish(),
            )]);
        }
        if channel == 8 && matches!(id, 0x8002 | 0x19) {
            return Ok(vec![
                reply(
                    8,
                    if id == 0x19 { 0x1a } else { 0x8003 },
                    Proto::default().number(1, 0).finish(),
                ),
                Effect::Metadata(crate::metadata::Update::MediaCommands(INPUT_CAPABILITIES)),
            ]);
        }
        if channel == 9 {
            return Ok(match id {
                // AVChannelSetupRequest
                0x8000 => {
                    if number(1) != Some(1) {
                        return Err("AA requested unsupported microphone codec".into());
                    }

                    self.setup.insert(9);

                    crate::daemon_log!(Debug, "aa-channels", "AA microphone setup");

                    vec![reply(
                        9,
                        0x8003,
                        Proto::default()
                            .number(1, 2) // OK
                            .number(2, 1) // max_unacked
                            .number(3, 0) // config index 0
                            .finish(),
                    )]
                }

                // AV_INPUT_OPEN_REQUEST / MicrophoneRequest
                0x8005 => {
                    // The phone may request the sole advertised PCM source
                    // immediately after ChannelOpen, without an AV setup exchange.
                    // Discovery/channel admission above still applies; capture
                    // availability is answered by the session's OPEN response.
                    vec![Effect::Microphone(
                        number(1).ok_or("Microphone request missing required open flag")? != 0,
                        number(4).unwrap_or(1),
                    )]
                }
                0x8002 => vec![Effect::MicrophoneStop],
                0x8004 => vec![Effect::MicrophoneAck(
                    number(1).unwrap_or(0),
                    number(2).unwrap_or(1), // A single-frame ACK may omit its count.
                )],

                _ => vec![],
            });
        }
        if (3..=6).contains(&channel) || cluster_video {
            return Ok(match id {
                0x8000 => {
                    let codec = number(1);
                    let supported = if cluster_video {
                        codec == Some(3)
                    } else if channel == 3 {
                        codec == Some(3) || (self.offer_hevc && codec == Some(7))
                    } else {
                        codec == Some(1)
                    };
                    if !supported {
                        return Err("AA requested an unadvertised media codec".into());
                    }
                    let index = u64::from(channel == 3 && codec == Some(7));
                    if channel == 3 && self.setup.contains(&3) && self.video_config != index {
                        return Err("AA video codec is fixed for this session".into());
                    }
                    if channel == 3 {
                        self.video_config = index;
                    }
                    self.setup.insert(channel);
                    crate::daemon_log!(
                        Debug,
                        "aa-channels",
                        "AA AV setup: channel={channel} codec={codec:?} config={index}"
                    );
                    let mut effects = vec![reply(
                        channel,
                        0x8003,
                        Proto::default()
                            .number(1, 2)
                            .number(2, 4)
                            .number(3, index)
                            .finish(),
                    )];
                    if channel == 3 {
                        effects.push(Effect::VideoCodec(if index == 1 {
                            crate::media::VideoCodec::Hevc
                        } else {
                            crate::media::VideoCodec::H264
                        }));
                    }
                    if cluster_video {
                        self.request_cluster_focus(&mut effects);
                    }
                    effects
                }
                0x8001 => {
                    let expected_index = if channel == 3 { self.video_config } else { 0 };
                    if !self.setup.contains(&channel) || number(2).unwrap_or(0) != expected_index {
                        return Err("AA invalid stream configuration".into());
                    }
                    let stream_session = number(1).ok_or("AA stream session missing")?;
                    if self.sessions.insert(channel, stream_session) != Some(stream_session) {
                        crate::daemon_log!(Info, "aa-channels", "AA AV start: channel={channel}");
                    }
                    if channel == 3 {
                        vec![
                            Effect::Established,
                            Effect::Video(self.video_requested),
                            reply(
                                3,
                                0x8008,
                                Proto::default()
                                    .number(1, if self.video_requested { 1 } else { 2 })
                                    .number(2, 0)
                                    .finish(),
                            ),
                        ]
                    } else if cluster_video {
                        vec![]
                    } else {
                        vec![Effect::Audio(channel, true)]
                    }
                }
                0x8002 => {
                    if self.sessions.remove(&channel).is_some() {
                        crate::daemon_log!(Info, "aa-channels", "AA AV stop: channel={channel}");
                    }
                    if channel == 3 {
                        vec![Effect::Video(false)]
                    } else if cluster_video {
                        vec![Effect::ClusterStopped]
                    } else {
                        vec![Effect::Audio(channel, false)]
                    }
                }
                0x8007 if cluster_video => {
                    let focused = number(2) == Some(1);
                    let mut effects = vec![reply(
                        channel,
                        0x8008,
                        Proto::default()
                            .number(1, if focused { 1 } else { 2 })
                            .number(2, 0)
                            .finish(),
                    )];
                    if !focused {
                        effects.push(Effect::ClusterStopped);
                    }
                    effects
                }
                0x8007 if channel == 3 => {
                    let mode = number(2);
                    if mode == Some(2) {
                        self.video_requested = false;
                    }
                    let focused = mode == Some(1) && self.video_requested;
                    crate::daemon_log!(
                        Debug,
                        "aa-focus",
                        "phone request mode={mode:?} reason={:?} host_allows_video={} reply_focused={focused}",
                        number(3),
                        self.video_requested
                    );
                    let mut effects = vec![
                        reply(
                            3,
                            0x8008,
                            Proto::default()
                                .number(1, if focused { 1 } else { 2 })
                                .number(2, 0)
                                .finish(),
                        ),
                        Effect::Video(focused),
                    ];
                    // Explicit UNFOCUSED request; missing/unknown modes and AV
                    // STOP are not evidence of a request to return to the host.
                    if number(2) == Some(2) {
                        effects.push(Effect::HostReturn);
                    }
                    effects
                }
                _ => vec![],
            });
        }
        Ok(vec![])
    }
    /// AA InputEventIndication.button_event; separate press/release reports.
    /// The input service advertises exactly these Android media key codes.
    pub fn media_key(&self, code: u64, timestamp: u64) -> Result<[Reply; 2], String> {
        Ok([
            self.button(code, true, timestamp)?,
            self.button(code, false, timestamp.saturating_add(1))?,
        ])
    }

    pub fn stop_navigation(&mut self) -> Option<Reply> {
        self.open
            .remove(&navigation::CHANNEL)
            .then(|| Reply::new(navigation::CHANNEL, 0x8002, vec![]))
    }

    pub fn button(&self, code: u64, pressed: bool, timestamp: u64) -> Result<Reply, String> {
        if !self.open.contains(&8) {
            return Err("Android Auto input channel is not ready".into());
        }
        if pressed && matches!(code, 168 | 169) && !self.video_requested {
            return Err("Map zoom requires the Android Auto screen".into());
        }
        if pressed && SCREEN_KEYS.iter().any(|&(_, key)| key == code) && !self.video_requested {
            return Err("Navigation button requires the Android Auto screen".into());
        }
        if !INPUT_KEYS
            .iter()
            .chain(&SCREEN_KEYS)
            .any(|&(_, key)| key == code)
        {
            return Err("Unsupported Android Auto input key".into());
        }
        Ok(Reply::new(
            8,
            0x8001,
            Proto::default()
                .number(1, timestamp)
                .nested(
                    4,
                    Proto::default().nested(
                        1,
                        Proto::default()
                            .number(1, code)
                            .number(2, u64::from(pressed))
                            .number(3, 0)
                            .number(4, 0),
                    ),
                )
                .finish(),
        ))
    }

    pub fn rotary(&self, detents: i16, timestamp: u64) -> Result<Reply, String> {
        if !self.video_requested || !self.open.contains(&8) {
            return Err("Rotary input requires the active Android Auto screen".into());
        }
        if detents == 0 || !(-100..=100).contains(&detents) {
            return Err("Invalid rotary delta".into());
        }
        // Android Auto's RelativeEvent uses int32, which sign-extends to a varint.
        let turn = Proto::default()
            .number(1, ROTARY_KEY)
            .number(2, i64::from(detents) as u64);
        let batch = Proto::default().nested(1, turn);
        Ok(Reply::new(
            8,
            0x8001,
            Proto::default()
                .number(1, timestamp)
                .nested(6, batch)
                .finish(),
        ))
    }

    pub fn touch(
        &mut self,
        pointer: u16,
        phase: u8,
        x: f32,
        y: f32,
        timestamp: u64,
    ) -> Result<Option<Reply>, String> {
        if !self.open.contains(&8) {
            crate::daemon_log!(
                Trace,
                "aa-input",
                "Touch ignored: input channel closed; pointer={pointer} phase={phase}"
            );
            return Ok(None);
        }
        if !x.is_finite()
            || !y.is_finite()
            || !(0.0..=1.0).contains(&x)
            || !(0.0..=1.0).contains(&y)
            || phase > 3
        {
            return Err("invalid projection touch".into());
        }
        let point = (
            (x * (self.display.content_width() - 1) as f32).round() as u32,
            (y * (self.display.content_height() - 1) as f32).round() as u32,
        );
        let position_changed = self
            .pointers
            .get(&pointer)
            .is_some_and(|p| (p.1, p.2) != point);
        if phase == 0 {
            if self.pointers.len() >= 10 || self.pointers.contains_key(&pointer) {
                crate::daemon_log!(
                    Trace,
                    "aa-input",
                    "Touch ignored: duplicate or excess contact; pointer={pointer} phase={phase}"
                );
                return Ok(None);
            }
        } else if !self.pointers.contains_key(&pointer) {
            crate::daemon_log!(
                Trace,
                "aa-input",
                "Touch ignored: unknown contact; pointer={pointer} phase={phase}"
            );
            return Ok(None);
        }
        // Android permits IDs 0..31. Keep the existing ten-contact bound and
        // allocate IDs 0..9 for the lifetime of each contact, not modulo host ID
        // (which would collide). UP/CANCEL release the mapping after encoding.
        let wire_id = self.pointers.get(&pointer).map(|p| p.0).unwrap_or_else(|| {
            (0..10)
                .find(|id| !self.pointers.values().any(|p| p.0 == *id))
                .expect("contact capacity checked above")
        });
        if pointer > 31 && !self.reported_large_pointer {
            self.reported_large_pointer = true;
            crate::daemon_log!(
                Debug,
                "aa-input",
                "Host pointer {pointer} exceeds Android ID range; mapped to contact {wire_id}"
            );
        }
        self.pointers.insert(pointer, (wire_id, point.0, point.1));
        let mut touch = Proto::default();
        let mut index = 0;
        for (i, (&id, &(wire_id, x, y))) in self.pointers.iter().enumerate() {
            if id == pointer {
                index = i;
            }
            touch = touch.nested(
                1,
                Proto::default()
                    .number(1, x as u64)
                    .number(2, y as u64)
                    .number(3, wire_id as u64),
            );
        }
        let action = match phase {
            0 if self.pointers.len() > 1 => 5,
            0 => 0,
            1 => 2,
            2 if self.pointers.len() > 1 => 6,
            2 => 1,
            _ => 3,
        };
        touch = touch.number(2, index as u64).number(3, action);
        crate::daemon_log!(
            Trace,
            "aa-input",
            "INPUT_REPORT built: timestamp_us={} pointer={} android_id={} action={} action_index={} contacts={} position_changed={}",
            timestamp,
            pointer,
            wire_id,
            action,
            index,
            self.pointers.len(),
            position_changed
        );
        if phase == 3 {
            self.pointers.clear(); // ACTION_CANCEL ends the entire gesture.
        } else if phase == 2 {
            self.pointers.remove(&pointer);
        }
        Ok(Some(Reply::new(
            8,
            0x8001,
            Proto::default()
                .number(1, timestamp)
                .nested(3, touch)
                .finish(),
        )))
    }
}

#[cfg(test)]
mod media_key_tests {
    #[test]
    fn media_keeps_the_received_allocation_with_and_without_timestamp() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.sessions.insert(3, 1);
        for id in [0, 1] {
            let prefix = if id == 0 { 8 } else { 0 };
            let mut bytes = vec![0; prefix];
            bytes.extend_from_slice(&[0, 0, 1, 0x65]);
            let address = bytes[prefix..].as_ptr();
            let effects = channels.handle_message(3, id, bytes.into()).unwrap();
            assert!(
                matches!(&effects[0], Effect::Media(3, frame) if frame.as_ptr() == address && frame.len() == 4)
            );
        }
    }

    #[test]
    fn cluster_negotiates_separately_and_waits_for_main_picture() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.handle(0, 5, &[]).unwrap();
        for ch in [CLUSTER_VIDEO, CLUSTER_INPUT] {
            let denied = channels.handle(ch, 7, &[]).unwrap();
            assert!(
                matches!(denied.as_slice(), [Effect::Reply(r)] if r.id == 8 && r.body == [8, 1])
            );
            assert!(!channels.open.contains(&ch));
            assert!(channels.handle(ch, 1, &[0xff]).unwrap().is_empty());
        }
        channels.cluster = true;
        for ch in [3, CLUSTER_VIDEO, CLUSTER_INPUT] {
            channels.handle(ch, 7, &[]).unwrap();
            assert!(channels.open.contains(&ch));
        }
        let setup = channels.handle(CLUSTER_VIDEO, 0x8000, &[8, 3]).unwrap();
        assert!(matches!(setup.as_slice(), [Effect::Reply(r)] if r.id == 0x8003));
        channels.handle(3, 0x8000, &[8, 3]).unwrap();
        channels.handle(3, 0x8001, &[8, 17]).unwrap();
        let config = channels.handle(3, 1, &[0, 0, 1, 0x67, 1]).unwrap();
        assert!(
            !config
                .iter()
                .any(|e| matches!(e,Effect::Reply(r) if r.channel == CLUSTER_VIDEO))
        );
        let first = channels.handle(3, 1, &[0, 0, 1, 0x65, 42]).unwrap();
        assert!(
            first.iter().any(
                |e| matches!(e,Effect::Reply(r) if r.channel == CLUSTER_VIDEO && r.id == 0x8008)
            )
        );
        channels.handle(CLUSTER_VIDEO, 0x8001, &[8, 23]).unwrap();
        let bytes = [0, 0, 1, 0x65, 91];
        let frames = channels.handle(CLUSTER_VIDEO, 1, &bytes).unwrap();
        assert!(
            matches!(frames.as_slice(), [Effect::Media(CLUSTER_VIDEO, b), Effect::Reply(r)] if b.as_ref()==bytes && r.channel==CLUSTER_VIDEO && r.id==0x8004)
        );
        let stop = channels.handle(CLUSTER_VIDEO, 0x8002, &[]).unwrap();
        assert!(matches!(stop.as_slice(), [Effect::ClusterStopped]));
        assert!(channels.sessions.contains_key(&3));
    }

    #[test]
    fn microphone_requests_use_the_advertised_source_without_requiring_av_setup() {
        let mut channels = Channels::new(DisplayConfig::default());
        assert!(channels.handle(9, 0x8005, &[8, 1]).is_err());
        channels.handle(0, 5, &[]).unwrap();
        channels.handle(9, 7, &[8, 0, 16, 9]).unwrap();
        for (request, expected_open, expected_limit) in [
            (vec![8, 0], false, 1),
            (vec![8, 1, 32, 4], true, 4),
            (vec![8, 0], false, 1),
        ] {
            assert!(matches!(
                channels.handle(9, 0x8005, &request).unwrap().as_slice(),
                [Effect::Microphone(open, limit)] if *open == expected_open && *limit == expected_limit
            ));
        }
        assert!(channels.handle(9, 0x8005, &[]).is_err());
        assert!(channels.handle(9, 0x8000, &[8, 3]).is_err());
        let setup = channels.handle(9, 0x8000, &[8, 1]).unwrap();
        assert!(
            matches!(setup.as_slice(), [Effect::Reply(reply)] if reply.channel == 9 && reply.id == 0x8003)
        );
        assert!(matches!(
            channels.handle(9, 0x8005, &[8, 1]).unwrap().as_slice(),
            [Effect::Microphone(true, 1)]
        ));
        for (payload, count) in [(vec![8, 7], 1), (vec![8, 7, 16, 3], 3)] {
            assert!(matches!(
                channels.handle(9, 0x8004, &payload).unwrap().as_slice(),
                [Effect::MicrophoneAck(7, n)] if *n == count
            ));
        }
    }

    #[test]
    fn view_and_safe_area_use_protocol_inset_order_and_bounded_content() {
        let display = DisplayConfig {
            view_insets: [80, 2, 80, 4],
            safe_insets: [5, 6, 7, 100],
            ..Default::default()
        };
        display.validate().unwrap();
        assert_eq!(
            (display.content_width(), display.content_height()),
            (1120, 714)
        );
        // UiConfig fields 1/2/3 contain top,bottom,left,right (not IPC L/T/R/B).
        assert_eq!(
            display.ui_config().finish(),
            vec![
                10, 8, 8, 2, 16, 4, 24, 80, 32, 80, 18, 8, 8, 6, 16, 100, 24, 5, 32, 7, 26, 8, 8,
                6, 16, 100, 24, 5, 32, 7
            ]
        );
        let mut invalid = display.clone();
        invalid.view_insets[0] = 1280;
        assert!(invalid.validate().is_err());
        invalid = display;
        invalid.safe_insets[3] = 714;
        assert!(invalid.validate().is_err());
    }

    use super::*;
    #[test]
    fn media_keys_use_input_reports_and_release_without_changing_video_focus() {
        let mut channels = Channels::new(DisplayConfig::default());
        assert!(channels.media_key(126, 100).is_err());
        channels.open.insert(8);
        channels.set_video_requested(false);
        assert!(channels.media_key(999, 100).is_err());
        for code in [85, 87, 88, 89, 90, 126, 127] {
            let replies = channels.media_key(code, 100).unwrap();
            for (index, reply) in replies.iter().enumerate() {
                assert_eq!((reply.channel, reply.id), (8, 0x8001));
                // timestamp, ButtonEvents container, repeated ButtonEvent,
                // code, pressed, meta=0, long_press=false.
                assert_eq!(
                    reply.body,
                    vec![
                        8,
                        100 + index as u8,
                        34,
                        10,
                        10,
                        8,
                        8,
                        code as u8,
                        16,
                        u8::from(index == 0),
                        24,
                        0,
                        32,
                        0
                    ]
                );
            }
            assert!(!channels.video_requested);
            assert!(channels.pointers.is_empty());
        }
    }

    #[test]
    fn steering_input_requires_an_active_screen_and_sends_signed_rotary_events() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.set_video_requested(true);
        assert!(channels.rotary(-2, 42).is_err());
        channels.open.insert(8);
        let positive = channels.rotary(2, 42).unwrap();
        assert_eq!((positive.channel, positive.id), (8, 0x8001));
        assert_eq!(positive.body, [8, 42, 50, 8, 10, 6, 8, 128, 128, 4, 16, 2]);
        assert_eq!(
            channels.rotary(-2, 42).unwrap().body,
            [
                8, 42, 50, 17, 10, 15, 8, 128, 128, 4, 16, 254, 255, 255, 255, 255, 255, 255, 255,
                255, 1
            ]
        );
        for (_, code) in SCREEN_KEYS {
            assert!(channels.button(code, true, 42).is_ok());
        }
        channels.set_video_requested(false);
        assert!(channels.button(23, true, 42).is_err());
        assert!(channels.button(23, false, 42).is_ok());
        assert!(channels.rotary(1, 42).is_err());
    }

    #[test]
    fn microphone_data_has_a_big_endian_microsecond_timestamp_before_pcm() {
        let frame = Reply::microphone_pcm(0x0102030405060708, &[0x34, 0x12]);
        assert_eq!((frame.channel, frame.id), (9, 0));
        assert_eq!(frame.body, [1, 2, 3, 4, 5, 6, 7, 8, 0x34, 0x12]);
    }

    #[test]
    fn steering_voice_sends_search_press_and_release() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.open.insert(8);
        channels.set_video_requested(true);
        let code = SCREEN_KEYS.iter().find(|k| k.0 == 12).unwrap().1;
        for pressed in [true, false] {
            let reply = channels.button(code, pressed, 42).unwrap();
            assert_eq!(
                reply.body,
                [
                    8,
                    42,
                    34,
                    10,
                    10,
                    8,
                    8,
                    84,
                    16,
                    u8::from(pressed),
                    24,
                    0,
                    32,
                    0
                ]
            );
        }
    }

    #[test]
    fn map_zoom_uses_both_edges_and_allows_release_after_focus_loss() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.open.insert(8);
        for code in [168u64, 169] {
            channels.set_video_requested(true);
            for pressed in [true, false] {
                if !pressed {
                    channels.set_video_requested(false);
                }
                let reply = channels.button(code, pressed, 1).unwrap();
                assert_eq!(
                    reply.body,
                    [
                        8,
                        1,
                        34,
                        11,
                        10,
                        9,
                        8,
                        (code as u8) | 0x80,
                        1,
                        16,
                        u8::from(pressed),
                        24,
                        0,
                        32,
                        0
                    ]
                );
            }
            assert!(channels.button(code, true, 1).is_err());
        }
    }

    #[test]
    fn navigation_and_media_shortcuts_emit_android_vendor_keycodes_on_both_edges() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.open.insert(8);
        for (code, first_varint_byte) in [(65538, 0x82), (65537, 0x81)] {
            for pressed in [true, false] {
                let reply = channels.button(code, pressed, 1).unwrap();
                assert_eq!(
                    reply.body,
                    [
                        8,
                        1,
                        34,
                        12,
                        10,
                        10,
                        8,
                        first_varint_byte,
                        0x80,
                        4,
                        16,
                        u8::from(pressed),
                        24,
                        0,
                        32,
                        0
                    ]
                );
            }
        }
    }

    #[test]
    fn media_capabilities_follow_successful_input_negotiation_even_without_a_track() {
        let mut channels = Channels::new(DisplayConfig::default());
        let open = Proto::default().number(2, 8).finish();
        assert!(
            !channels
                .handle(8, 7, &open)
                .unwrap()
                .iter()
                .any(|effect| matches!(effect, Effect::Metadata(_)))
        );
        channels.handle(0, 5, &[]).unwrap();
        let effects = channels.handle(8, 7, &open).unwrap();
        assert!(matches!(effects.first(), Some(Effect::Reply(_))));
        let mut metadata = crate::metadata::Snapshot::default();
        for effect in effects {
            if let Effect::Metadata(update) = effect {
                metadata.apply(update);
            }
        }
        assert_eq!(metadata.data.media_commands, 2047);
        assert!(!metadata.data.media_received);
        let revision = metadata.revision;
        for effect in channels.handle(8, 0x8002, &[]).unwrap() {
            if let Effect::Metadata(update) = effect {
                metadata.apply(update);
            }
        }
        assert_eq!(metadata.revision, revision);
        channels.set_video_requested(false);
        assert!(channels.button(85, true, 100).is_ok());
        assert_eq!(metadata.data.media_commands, 2047);
    }
}

#[cfg(test)]
mod navigation_focus_tests {
    use super::*;

    #[test]
    fn grants_projected_navigation_and_honors_release_to_native() {
        let mut channels = Channels::new(DisplayConfig::default());
        for (request, focus) in [(&[8, 2][..], 2), (&[8, 1], 1), (&[], 2)] {
            let effects = channels.handle(0, 13, request).unwrap();
            assert!(matches!(effects.as_slice(), [Effect::Reply(reply)]
                if reply.channel == 0 && reply.id == 14 && reply.body == [8, focus]));
        }
    }
}

#[cfg(test)]
mod vehicle_sensor_tests {
    use super::*;

    #[test]
    fn offers_only_measured_sensors_and_sends_only_subscribed_updates() {
        let mut c = Channels::new(Default::default());
        let sample = VehicleTelemetry {
            speed_mm_s: Some(10000),
            outside_c_e3: Some(-2000),
            night_mode: None,
            rpm_e3: None,
        };
        assert!(c.update_telemetry(sample).is_empty());
        c.handle(0, 5, &[]).unwrap();
        assert_eq!(c.offered_sensors, [3, 11].into_iter().collect());
        c.handle(1, 7, &[]).unwrap();
        assert!(
            matches!(&c.handle(1, 0x8001, &[8,4]).unwrap()[..], [Effect::Reply(ack)] if ack.body == [8,1])
        );
        assert!(matches!(&c.handle(1, 0x8001, &[8,3]).unwrap()[..],
            [Effect::Reply(ack),Effect::Reply(batch)] if ack.id == 0x8002 && ack.body == [8,0] && batch.id == 0x8003 && batch.body == [0x1a, 3, 8, 0x90, 0x4e]));
        assert!(c.update_telemetry(sample).is_empty());
        let temp = c.handle(1, 0x8001, &[8, 11]).unwrap();
        assert!(
            matches!(&temp[..], [_,Effect::Reply(batch)] if batch.body[0..3] == [0x5a,11,8] && numbers(&batch.body[2..]).unwrap()[&1] as i64 == -2000)
        );
        assert!(c.update_telemetry(Default::default()).is_empty());
        assert_eq!(c.update_telemetry(sample).len(), 2);
        c.handle(1, 9, &[]).unwrap();
        assert!(
            c.update_telemetry(VehicleTelemetry {
                speed_mm_s: Some(0),
                ..sample
            })
            .is_empty()
        );
    }

    #[test]
    fn night_subscription_waits_for_a_real_value_and_reports_transitions() {
        let mut channels = Channels::new(Default::default());
        channels.handle(0, 5, &[]).unwrap();
        channels.handle(1, 7, &[]).unwrap();
        assert!(matches!(&channels.handle(1, 0x8001, &[8,10]).unwrap()[..],
            [Effect::Reply(ack)] if ack.id == 0x8002 && ack.body == [8,0]));
        for value in [true, false] {
            let sample = VehicleTelemetry::from_ipc(&[8, 0, 0, 0, u8::from(value)]).unwrap();
            let updates = channels.update_telemetry(sample);
            assert!(matches!(&updates[..], [record] if
                record.id == 0x8003 && record.body == [0x52, 2, 8, u8::from(value)]));
            assert!(channels.update_telemetry(sample).is_empty());
            assert!(channels.update_telemetry(Default::default()).is_empty());
        }
        assert!(VehicleTelemetry::from_ipc(&[8, 0, 0, 0, 2]).is_err());
    }

    #[test]
    fn telemetry_ipc_validates_the_whole_snapshot_including_signed_temperature() {
        let mut bytes = vec![7];
        for value in [2500_i32, 800000, -3250] {
            bytes.extend(value.to_be_bytes());
        }
        assert_eq!(
            VehicleTelemetry::from_ipc(&bytes).unwrap(),
            VehicleTelemetry {
                speed_mm_s: Some(2500),
                rpm_e3: Some(800000),
                outside_c_e3: Some(-3250),
                night_mode: None
            }
        );
        assert_eq!(
            VehicleTelemetry::from_ipc(&[0]).unwrap(),
            VehicleTelemetry::default()
        );
        for invalid in [&[][..], &[8], &[1, 0], &[0, 1], &[1, 255, 255, 255, 255]] {
            assert!(VehicleTelemetry::from_ipc(invalid).is_err());
        }
    }
}
