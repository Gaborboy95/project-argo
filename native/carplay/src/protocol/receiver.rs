//! Bounded native receiver for a single authenticated wired CarPlay session.
//! All listeners/tasks belong to the session and are dropped on control disconnect.
use super::{
    Error,
    airplay::{ControlDecoder, Request, ScreenHeader, ScreenKind},
    pairing::{self, ControlCipher, Identity, PairSetup, PairVerify, Peers, Verified},
};
use crate::{link::LinkClient, media};
use plist::{Dictionary, Value};
use std::{
    net::SocketAddr,
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, BufReader},
    net::{
        TcpListener, TcpStream, UdpSocket,
        tcp::{OwnedReadHalf, OwnedWriteHalf},
    },
    sync::{Mutex, mpsc, watch},
    task::JoinSet,
    time::{Instant, timeout},
};

impl From<std::io::Error> for Error {
    fn from(_: std::io::Error) -> Self {
        Self::Rejected
    }
}
type Result<T> = std::result::Result<T, Error>;
const CLUSTER_DISPLAY: &str = "20417267-6f00-4000-8000-000000000002";
const CLUSTER_MAP: &str = "maps:/car/instrumentcluster/map";
const MAIN_DISPLAY: &str = "20417267-6f00-4000-8000-000000000001";
const TOUCH: &str = "6172676f";
const MEDIA: &str = "61726770";
const KNOB: &str = "61726771";

// Multi-axis controller descriptor from LIVI's livi-cp/src/hid.rs (see NOTICE).
const KNOB_DESCRIPTOR: &[u8] = &[
    0x05, 0x01, 0x09, 0x08, 0xa1, 0x01, 0x05, 0x09, 0x09, 0x01, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01,
    0x95, 0x01, 0x81, 0x02, 0x05, 0x0c, 0x0a, 0x23, 0x02, 0x0a, 0x24, 0x02, 0x95, 0x02, 0x81, 0x02,
    0x95, 0x05, 0x81, 0x01, 0x05, 0x01, 0x09, 0x01, 0xa1, 0x00, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81,
    0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0, 0x09, 0x38, 0x15, 0x81, 0x25, 0x7f, 0x75,
    0x08, 0x95, 0x01, 0x81, 0x06, 0xc0,
];

#[derive(Clone, Copy, Debug, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum KnobButton {
    Select,
    Back,
    Up,
    Down,
    Left,
    Right,
}

#[derive(Default)]
struct KnobState(u8);

impl KnobState {
    fn set(&mut self, button: KnobButton, pressed: bool) {
        let bit = 1 << button as u8;
        if pressed {
            self.0 |= bit;
        } else {
            self.0 &= !bit;
        }
    }

    fn report(&self, detents: i8) -> Value {
        let held = |button: KnobButton| i8::from(self.0 & (1 << button as u8) != 0);
        let flags = held(KnobButton::Select) | (held(KnobButton::Back) << 2);
        let x = (held(KnobButton::Right) - held(KnobButton::Left)) * 127;
        let y = (held(KnobButton::Down) - held(KnobButton::Up)) * 127;
        dict([
            ("type", string("hidSendReport")),
            ("uuid", string(KNOB)),
            (
                "hidReport",
                Value::Data(vec![flags as u8, x as u8, y as u8, detents as u8]),
            ),
        ])
    }
}

#[derive(Clone, Copy, Debug, serde::Deserialize)]
pub enum MediaButton {
    #[serde(rename = "play")]
    Play,
    #[serde(rename = "pause")]
    Pause,
    #[serde(rename = "playPause")]
    PlayPause,
    #[serde(rename = "next")]
    Next,
    #[serde(rename = "previous")]
    Previous,
    #[serde(rename = "navigationGuidance")]
    NavigationGuidance,
}
impl MediaButton {
    fn report(self) -> u8 {
        match self {
            Self::Play => 1,
            Self::Pause => 2,
            Self::PlayPause => 3,
            Self::Next => 4,
            Self::Previous => 5,
            Self::NavigationGuidance => 6,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Appearance {
    #[default]
    Phone,
    Vehicle,
    Day,
    Night,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
pub struct DisplayAppearance {
    #[serde(deserialize_with = "deserialize_ui_appearance")]
    pub ui: Appearance,
    pub map: Appearance,
}

fn deserialize_ui_appearance<'de, D>(deserializer: D) -> std::result::Result<Appearance, D::Error>
where
    D: serde::Deserializer<'de>,
{
    match serde::Deserialize::deserialize(deserializer)? {
        Appearance::Vehicle => Err(serde::de::Error::custom(
            "Vehicle lighting controls the map only",
        )),
        ui => Ok(ui),
    }
}

impl Default for DisplayAppearance {
    fn default() -> Self {
        Self {
            ui: Appearance::Phone,
            map: Appearance::Vehicle,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Display {
    pub width: u16,
    pub height: u16,
    pub width_mm: u16,
    pub height_mm: u16,
    pub fps: u16,
    pub right_hand_drive: bool,
    pub appearance: DisplayAppearance,
    /// Encoded-pixel margins. Safe insets are relative to the remaining view.
    pub view_insets: [u16; 4],
    pub safe_insets: [u16; 4],
}
impl Display {
    pub fn validate(&self) -> Result<()> {
        if !(320..=1920).contains(&self.width)
            || !(240..=1080).contains(&self.height)
            || !(50..=1000).contains(&self.width_mm)
            || !(30..=1000).contains(&self.height_mm)
            || ![30, 60].contains(&self.fps)
        {
            return Err(Error::Bounds);
        }
        let [left, top, right, bottom] = self.view_insets.map(u32::from);
        let width = u32::from(self.width);
        let height = u32::from(self.height);
        if left + right + 1 >= width || top + bottom + 1 >= height {
            return Err(Error::Bounds);
        }
        let [sl, st, sr, sb] = self.safe_insets.map(u32::from);
        if sl + sr >= width - left - right || st + sb >= height - top - bottom {
            return Err(Error::Bounds);
        }
        Ok(())
    }

    /// Keep landscape encoded tiers while negotiating a taller phone UI inside
    /// them. Never crop arbitrary UI or let a small host window invalidate saved
    /// minimum safe margins. Prefer even dimensions for native composition.
    pub fn for_viewport(&self, width: f64, height: f64, overlay: f64) -> Self {
        if !width.is_finite()
            || !height.is_finite()
            || !overlay.is_finite()
            || width <= 0.0
            || height <= 0.0
            || overlay < 0.0
            || self.validate().is_err()
        {
            return self.clone();
        }
        let mut result = self.clone();
        let [left, top, right, bottom] = self.view_insets;
        let available_w = self.width - left - right;
        let available_h = self.height - top - bottom;
        let aspect = width / height;
        let min_w = u32::from(self.safe_insets[0]) + u32::from(self.safe_insets[2]) + 1;
        let min_h = u32::from(self.safe_insets[1]) + u32::from(self.safe_insets[3]) + 1;
        let even = |value: f64, minimum: u32, maximum: u16| {
            let target = ((value.floor().clamp(2.0, f64::from(maximum)) as u16) & !1)
                .max(minimum.min(u32::from(maximum)) as u16);
            target.min(maximum)
        };
        if f64::from(available_w) / f64::from(available_h) > aspect {
            let content = even(f64::from(available_h) * aspect, min_w, available_w);
            let margin = available_w - content;
            result.view_insets[0] += margin / 2;
            result.view_insets[2] += margin - margin / 2;
        } else {
            let content = even(f64::from(available_w) / aspect, min_h, available_h);
            let margin = available_h - content;
            result.view_insets[1] += margin / 2;
            result.view_insets[3] += margin - margin / 2;
        }
        let crop = result.crop();
        let content_w = self.width - crop.left - crop.right;
        let content_h = self.height - crop.top - crop.bottom;
        let scale = (width / f64::from(content_w)).min(height / f64::from(content_h));
        let reserve = (overlay / scale)
            .ceil()
            .clamp(0.0, f64::from(content_h - self.safe_insets[1] - 1))
            as u16;
        result.safe_insets[3] = self.safe_insets[3].max(reserve);
        result
    }

    pub fn crop(&self) -> media::Crop {
        let [left, top, right, bottom] = self.view_insets;
        media::Crop {
            left,
            top,
            right,
            bottom,
        }
    }
}
#[derive(Clone)]
pub struct Video {
    pub first_frame: watch::Receiver<bool>,
    pub stream: media::VideoStream,
    pub description: media::Description,
    pub crop: media::Crop,
}
#[derive(Clone, Debug)]
pub enum Command {
    Iap(Vec<u8>),
    AudioGain {
        connection: u64,
        gain: f64,
    },
    Touch {
        slot: u8,
        down: bool,
        x: u16,
        y: u16,
    },
    MapZoom {
        zoom_in: bool,
        center_x: u16,
        center_y: u16,
        radius: u16,
    },
    Standby(bool),
    MicrophoneMute(bool),
    MicrophoneSource(String),
    ReleaseTouches,
    ReleaseInputs,
    Knob(KnobButton, bool),
    Rotary(i8),
    ReleaseAudio,
    Keyframe,
    ShowCluster,
    ClusterKeyframe,
    Night(bool),
    Siri,
    SiriButton(bool),
    Media(MediaButton),
}

/// Consumer-control array usages, as advertised by LIVI 34ae05e14d. The
/// report is an index into this table, not an Android keycode or touch event.
fn media_descriptor() -> Vec<u8> {
    let mut result = vec![0x05, 0x0c, 0x09, 0x01, 0xa1, 0x01, 0x15, 0, 0x25, 6];
    for usage in [0u16, 0xb0, 0xb1, 0xcd, 0xb5, 0xb6, 0x029e] {
        result.push(0x0a);
        result.extend_from_slice(&usage.to_le_bytes());
    }
    result.extend_from_slice(&[0x75, 8, 0x95, 1, 0x81, 0, 0xc0]);
    result
}
fn media_report(index: u8) -> Value {
    dict([
        ("type", string("hidSendReport")),
        ("uuid", string(MEDIA)),
        ("hidReport", Value::Data(vec![index])),
    ])
}

fn dict(fields: impl IntoIterator<Item = (&'static str, Value)>) -> Value {
    Value::Dictionary(fields.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
}
fn number(value: u64) -> Value {
    Value::Integer(value.into())
}
fn string(value: &str) -> Value {
    Value::String(value.into())
}
fn binary(value: &Value) -> Result<Vec<u8>> {
    let mut output = Vec::new();
    value
        .to_writer_binary(&mut output)
        .map_err(|_| Error::Malformed)?;
    if output.len() > 256 * 1024 {
        return Err(Error::Bounds);
    }
    Ok(output)
}
fn uint(fields: &Dictionary, key: &str) -> Result<u64> {
    fields
        .get(key)
        .and_then(Value::as_unsigned_integer)
        .ok_or(Error::Malformed)
}
fn connection_id(fields: &Dictionary) -> Result<u64> {
    let value = fields.get("streamConnectionID").ok_or(Error::Malformed)?;
    value
        .as_unsigned_integer()
        .or_else(|| value.as_signed_integer().map(|v| v as u64))
        .ok_or(Error::Malformed)
}
/// A stale type-111 teardown belongs to the cluster but must not close a newer stream.
fn cluster_teardown(fields: &Dictionary, active: Option<u64>) -> Result<Option<bool>> {
    let named = fields.get("type").and_then(Value::as_unsigned_integer);
    let connection = fields
        .contains_key("streamConnectionID")
        .then(|| connection_id(fields))
        .transpose()?;
    if named == Some(111) {
        return Ok(Some(
            active.is_some() && (connection.is_none() || active == connection),
        ));
    }
    if !fields.contains_key("type") && active.is_some() && active == connection {
        return Ok(Some(true));
    }
    Ok(None)
}

/// Stream teardown may identify a type without repeating its connection ID.
/// Validate the selector before applying it; malformed selectors never match all.
#[cfg(feature = "linux-audio")]
fn teardown_selector(fields: &Dictionary) -> Result<(Option<u64>, Option<u64>)> {
    let kind = fields
        .contains_key("type")
        .then(|| uint(fields, "type"))
        .transpose()?;
    let connection = fields
        .contains_key("streamConnectionID")
        .then(|| connection_id(fields))
        .transpose()?;
    if kind.is_none() && connection.is_none() {
        return Err(Error::Malformed);
    }
    if kind.is_some_and(|kind| ![100, 101, 102].contains(&kind)) {
        return Err(Error::Unsupported);
    }
    Ok((kind, connection))
}

fn parse(body: &[u8]) -> Result<Dictionary> {
    super::usbmux::decode(body).map_err(|_| Error::Malformed)
}

/// HID descriptor built with typed short items. Two stable finger slots; absolute content coordinates.
fn touch_descriptor(display: &Display) -> Vec<u8> {
    let mut bytes = Vec::new();
    let mut item = |tag: u8, value: u16, wide: bool| {
        bytes.push(tag | if wide { 2 } else { 1 });
        bytes.push(value as u8);
        if wide {
            bytes.push((value >> 8) as u8);
        }
    };
    item(0x04, 0x0d, false);
    item(0x08, 4, false);
    item(0xa0, 1, false);
    for _ in 0..2 {
        item(0x04, 0x0d, false);
        item(0x08, 0x22, false);
        item(0xa0, 2, false);
        item(0x14, 0, false);
        item(0x24, 1, false);
        item(0x08, 0x38, false);
        item(0x74, 8, false);
        item(0x94, 1, false);
        item(0x80, 2, false);
        item(0x08, 0x33, false);
        item(0x74, 1, false);
        item(0x80, 2, false);
        item(0x94, 7, false);
        item(0x80, 3, false);
        item(0x04, 1, false);
        item(0x74, 16, false);
        item(0x94, 1, false);
        item(0x24, display.width, true);
        item(0x08, 0x30, false);
        item(0x80, 2, false);
        item(0x24, display.height, true);
        item(0x08, 0x31, false);
        item(0x80, 2, false);
        // EndCollection has no payload. Undo short-item encoding below.
        item(0xc0, 0, false);
    }
    let mut result = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0xc1 {
            result.push(0xc0);
            i += 2;
        } else {
            let size = (bytes[i] & 3) as usize;
            result.extend_from_slice(&bytes[i..i + 1 + size]);
            i += 1 + size;
        }
    }
    result.push(0xc0);
    result
}
/// AirPlay compatibility version used by the pinned LIVI 9.0.0 default config.
/// This is a protocol advertisement, not Argo's application version.
pub const SOURCE_VERSION: &str = "950.7.1";

/// AirPlay rectangle origins are absolute encoded-display coordinates. Argo's
/// safe margins are relative to the view, so add its origin exactly once.
/// Wire research: LIVI f6bcc810, native/crates/livi-cp/src/info.rs (e053cfd7).
fn view_area(display: &Display) -> Value {
    let [left, top, right, bottom] = display.view_insets.map(u64::from);
    let [sl, st, sr, sb] = display.safe_insets.map(u64::from);
    let width = u64::from(display.width) - left - right;
    let height = u64::from(display.height) - top - bottom;
    dict([
        ("originXPixels", number(left)),
        ("originYPixels", number(top)),
        ("widthPixels", number(width)),
        ("heightPixels", number(height)),
        ("viewAreaTransitionControl", Value::Boolean(false)),
        ("viewAreaSupportsFocusTransfer", Value::Boolean(false)),
        (
            "safeArea",
            dict([
                ("originXPixels", number(left + sl)),
                ("originYPixels", number(top + st)),
                ("widthPixels", number(width - sl - sr)),
                ("heightPixels", number(height - st - sb)),
                ("drawUIOutsideSafeArea", Value::Boolean(true)),
            ]),
        ),
    ])
}

fn display_info(display: &Display) -> Value {
    let mut description = dict([
        ("uuid", string(MAIN_DISPLAY)),
        ("type", number(110)),
        ("widthPixels", number(display.width as u64)),
        ("heightPixels", number(display.height as u64)),
        ("widthPhysical", number(display.width_mm as u64)),
        ("heightPhysical", number(display.height_mm as u64)),
        ("maxFPS", number(display.fps as u64)),
        ("features", number(8 | 2)),
        ("primaryInputDevice", number(1)),
        ("initialViewArea", number(0)),
        ("viewAreas", Value::Array(vec![view_area(display)])),
    ]);
    let fields = description.as_dictionary_mut().unwrap();
    for (preference, mode, setting) in [
        (
            display.appearance.ui,
            "uiAppearanceMode",
            "uiAppearanceSetting",
        ),
        (
            display.appearance.map,
            "mapAppearanceMode",
            "mapAppearanceSetting",
        ),
    ] {
        let value = match preference {
            Appearance::Phone | Appearance::Vehicle => continue,
            Appearance::Day => 0,
            Appearance::Night => 1,
        };
        fields.insert(mode.into(), number(value));
        fields.insert(setting.into(), number(2)); // CarPlay "Always"
    }
    description
}

fn cluster_display_info() -> Value {
    dict([
        ("uuid", string(CLUSTER_DISPLAY)),
        ("type", number(111)),
        ("widthPixels", number(800)),
        ("heightPixels", number(480)),
        ("widthPhysical", number(127)),
        ("heightPhysical", number(76)),
        ("maxFPS", number(30)),
        ("features", number(0)),
        ("primaryInputDevice", number(3)),
        ("initialURL", string(CLUSTER_MAP)),
    ])
}

fn info(
    display: &Display,
    device_identifier: &str,
    device_identity: DeviceIdentity,
    audio: bool,
    microphone: bool,
) -> Value {
    // Establish initial resources using LIVI's Take/Anytime declaration.
    // Runtime handover is a separate Untake request without take constraints.
    let resources = [1, 2].map(|id| {
        dict([
            ("resourceID", number(id)),
            ("transferType", number(1)),
            ("transferPriority", number(100)),
            ("takeConstraint", number(100)),
            ("borrowConstraint", number(100)),
            ("unborrowConstraint", number(100)),
        ])
    });
    let mut result = dict([
        ("sourceVersion", string(SOURCE_VERSION)),
        (
            "features",
            number(if audio {
                0x615653aee2
            } else {
                0x615653aee2 & !0x10004540a00
            }),
        ),
        ("statusFlags", number(4)),
        ("model", string("Argo")),
        ("manufacturer", string("Argo")),
        ("deviceID", string(device_identifier)),
        ("name", string("Argo")),
        ("rightHandDrive", Value::Boolean(display.right_hand_drive)),
        ("keepAliveLowPower", Value::Boolean(false)),
        (
            "modes",
            dict([
                ("resources", Value::Array(resources.into())),
                (
                    "appStates",
                    Value::Array(vec![
                        dict([
                            ("appStateID", number(1)),
                            ("speechMode", Value::Integer((-1).into())),
                        ]),
                        dict([("appStateID", number(2)), ("state", Value::Boolean(false))]),
                        dict([("appStateID", number(3)), ("state", Value::Boolean(false))]),
                    ]),
                ),
            ]),
        ),
        ("displays", Value::Array(vec![display_info(display)])),
        (
            "hidDevices",
            Value::Array(vec![
                dict([
                    ("uuid", string(TOUCH)),
                    ("name", string("Argo Touchscreen")),
                    ("displayUUID", string(MAIN_DISPLAY)),
                    ("hidVendorID", number(2)),
                    ("hidProductID", number(1)),
                    ("hidCountryCode", number(0)),
                    ("hidDescriptor", Value::Data(touch_descriptor(display))),
                ]),
                dict([
                    ("uuid", string(KNOB)),
                    ("name", string("Argo Rotary Controller")),
                    ("displayUUID", string(MAIN_DISPLAY)),
                    ("hidVendorID", number(2)),
                    ("hidProductID", number(1)),
                    ("hidCountryCode", number(0)),
                    ("hidDescriptor", Value::Data(KNOB_DESCRIPTOR.to_vec())),
                ]),
                dict([
                    ("uuid", string(MEDIA)),
                    ("name", string("Argo Media")),
                    ("displayUUID", string(MAIN_DISPLAY)),
                    ("hidVendorID", number(2)),
                    ("hidProductID", number(1)),
                    ("hidCountryCode", number(0)),
                    ("hidDescriptor", Value::Data(media_descriptor())),
                ]),
            ]),
        ),
    ]);
    // Associate wireless CarPlay with the actual local Bluetooth controller.
    // A wired pairing identity is not evidence that a Bluetooth radio exists.
    if matches!(device_identity, DeviceIdentity::Bluetooth(_)) {
        result.as_dictionary_mut().unwrap().insert(
            "bluetoothIDs".into(),
            Value::Array(vec![string(device_identifier)]),
        );
    }
    if audio {
        let fields = result.as_dictionary_mut().unwrap();
        let mut formats = Vec::new();
        let mut latencies = Vec::new();
        for (kind, category, mask) in [
            (100, "compatibility", 0xc3fc),
            (101, "compatibility", 0xc3fc),
            (100, "media", 0xcc00),
            (100, "default", 0x7000_c3fc),
            (100, "telephony", 0x7000_4154),
            (100, "speechRecognition", 0x7000_4154),
            (100, "alert", 0x7000_c3fc),
            (101, "default", 0x7000_c3fc),
            (102, "media", 0xc00000),
        ] {
            let mut format = dict([
                ("type", number(kind)),
                ("audioType", string(category)),
                ("audioOutputFormats", number(mask)),
            ]);
            if microphone
                && kind == 100
                && ["compatibility", "default", "telephony", "speechRecognition"]
                    .contains(&category)
            {
                format.as_dictionary_mut().unwrap().insert(
                    "audioInputFormats".into(),
                    number(if category == "compatibility" {
                        0x10
                    } else {
                        0x7000_0010
                    }),
                );
            }
            formats.push(format);
            latencies.push(dict([
                ("type", number(kind)),
                ("audioType", string(category)),
                ("inputLatencyMicros", number(0)),
                ("outputLatencyMicros", number(0)),
            ]));
        }
        // Stream-wide latency entries are separate from format categories.
        for kind in [100, 101] {
            latencies.push(dict([
                ("type", number(kind)),
                ("inputLatencyMicros", number(0)),
                ("outputLatencyMicros", number(0)),
            ]));
        }
        latencies.push(dict([
            ("type", number(102)),
            ("audioType", string("default")),
            ("inputLatencyMicros", number(0)),
            ("outputLatencyMicros", number(0)),
        ]));
        fields.insert("audioFormats".into(), Value::Array(formats));
        fields.insert("audioLatencies".into(), Value::Array(latencies));
    }
    result
}

struct Wire {
    input: Incoming,
    output: Outgoing,
}
struct Incoming {
    io: BufReader<OwnedReadHalf>,
    decoder: ControlDecoder,
    cipher: Option<ControlCipher>,
}
struct Outgoing {
    io: OwnedWriteHalf,
    cipher: Option<ControlCipher>,
}
impl Wire {
    fn new(stream: TcpStream) -> Self {
        let (read, write) = stream.into_split();
        Self {
            input: Incoming {
                io: BufReader::new(read),
                decoder: ControlDecoder::default(),
                cipher: None,
            },
            output: Outgoing {
                io: write,
                cipher: None,
            },
        }
    }
    async fn respond(&mut self, request: &Request, body: &[u8], content_type: &str) -> Result<()> {
        self.output.respond(request, body, content_type).await
    }
}
impl Incoming {
    async fn receive(&mut self) -> Result<Request> {
        loop {
            if let Some(request) = self.decoder.next_request()? {
                return Ok(request);
            }
            if let Some(cipher) = &mut self.cipher {
                let mut header = [0; 2];
                self.io.read_exact(&mut header).await?;
                let size = u16::from_le_bytes(header) as usize;
                if size > 16384 {
                    return Err(Error::Bounds);
                }
                let mut frame = vec![0; size + 18];
                frame[..2].copy_from_slice(&header);
                self.io.read_exact(&mut frame[2..]).await?;
                self.decoder.push(&cipher.decrypt(&frame)?)?;
            } else {
                // BufReader avoids syscalls per byte and keeps post-verify ciphertext out of the RTSP parser.
                let byte = self.io.read_u8().await?;
                self.decoder.push(&[byte])?;
            }
        }
    }
}
impl Outgoing {
    async fn send(&mut self, bytes: &[u8]) -> Result<()> {
        timeout(Duration::from_secs(3), async {
            if let Some(cipher) = &mut self.cipher {
                for part in bytes.chunks(16384) {
                    self.io.write_all(&cipher.encrypt(part)?).await?;
                }
            } else {
                self.io.write_all(bytes).await?;
            }
            Ok(())
        })
        .await
        .map_err(|_| Error::Timeout)?
    }
    async fn respond(&mut self, request: &Request, body: &[u8], content_type: &str) -> Result<()> {
        let sequence = request.headers.get("cseq").ok_or(Error::Malformed)?;
        if sequence.len() > 10 || !sequence.bytes().all(|b| b.is_ascii_digit()) {
            return Err(Error::Malformed);
        }
        let header = format!(
            "{} 200 OK\r\nCSeq: {}\r\nContent-Type: {}\r\nContent-Length: {}\r\n\r\n",
            request.protocol,
            sequence,
            content_type,
            body.len()
        );
        self.send(&[header.as_bytes(), body].concat()).await
    }
}

/// Run after successful iAP2/MFi authentication, bound to the owned phone network.
/// State is shared between connections so a paired phone can reconnect to this owner.
#[derive(Clone, Default)]
pub struct AudioOptions {
    pub sink: Option<String>,
    pub input: Option<CaptureSource>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CaptureSource {
    Device(String),
    Silence,
}
impl CaptureSource {
    pub fn device(&self) -> Option<&str> {
        match self {
            Self::Device(device) => Some(device),
            Self::Silence => None,
        }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum MicrophoneMode {
    #[default]
    Disabled,
    Device,
    Silence,
}

#[derive(Clone, Default, serde::Serialize)]
pub struct SessionInfo {
    pub name: String,
    pub recorded: bool,
    pub follow_vehicle_map: bool,
    pub audio_available: bool,
    pub microphone_mode: MicrophoneMode,
    pub microphone_available: bool,
    pub microphone_muted: bool,
    pub host_return_revision: u64,
    pub audio: Vec<AudioInfo>,
    pub phone_duck: Option<PhoneDuck>,
    pub media_commands: bool,
    pub media: Option<super::now_playing::MediaInfo>,
    pub navigation: Option<super::route_guidance::Guidance>,
    pub battery_percent: Option<u8>,
    pub external_power: Option<bool>,
}
impl SessionInfo {
    pub fn vehicle_map_available(&self) -> bool {
        self.follow_vehicle_map && self.recorded && self.media_commands
    }
}
#[derive(Clone, Debug, serde::Serialize)]
pub struct PhoneDuck {
    pub gain: f64,
    pub ramp_ms: u32,
}
fn phone_duck(command: &plist::Dictionary, unduck: bool) -> PhoneDuck {
    let params = command.get("params").and_then(Value::as_dictionary);
    let number = |key| {
        params
            .and_then(|p| p.get(key))
            .and_then(|v| {
                v.as_real()
                    .or_else(|| v.as_signed_integer().map(|n| n as f64))
            })
            .filter(|v| v.is_finite())
    };
    let db = number("volume").unwrap_or(0.0).clamp(-80.0, 0.0);
    PhoneDuck {
        gain: if unduck { 1.0 } else { 10.0f64.powf(db / 20.0) },
        ramp_ms: number("durationMs").unwrap_or(0.0).clamp(0.0, 2000.0) as u32,
    }
}
#[derive(Clone, serde::Serialize)]
pub struct AudioInfo {
    pub connection: String,
    pub category: String,
    pub rate: u32,
    pub channels: u8,
    pub active: bool,
    #[cfg(feature = "linux-audio")]
    pub metrics: super::audio::Metrics,
}

#[derive(Clone, Copy, Default)]
pub enum DeviceIdentity {
    #[default]
    Pairing,
    Bluetooth([u8; 6]),
}
impl DeviceIdentity {
    pub(crate) fn identifier(self, pairing: &Identity) -> Result<String> {
        match self {
            Self::Pairing => Ok(pairing.identifier.clone()),
            Self::Bluetooth(address) => {
                if address == [0; 6] || address == [255; 6] {
                    return Err(Error::Bounds);
                }
                Ok(address
                    .iter()
                    .map(|b| format!("{b:02X}"))
                    .collect::<Vec<_>>()
                    .join(":"))
            }
        }
    }
}

pub struct Receiver {
    pub information: watch::Sender<SessionInfo>,
    pub pairing_directory: Option<std::path::PathBuf>,
    pub audio: Option<AudioOptions>,
    pub display: Display,
    pub identity: Arc<Identity>,
    pub device_identity: DeviceIdentity,
    pub peers: Arc<Mutex<Peers>>,
    pub link: LinkClient,
}
// Log only fixed protocol labels, once per type/session. Never print parameters.
fn command_label(kind: Option<&str>) -> (u16, &'static str) {
    let (index, label) = match kind {
        Some("disableBluetooth") => (0, "disableBluetooth"),
        Some("iAPSendMessage") => (1, "iAPSendMessage"),
        Some("setUpStreams") => (2, "setUpStreams"),
        Some("tearDownStreams") => (3, "tearDownStreams"),
        Some("modesChanged") => (4, "modesChanged"),
        Some("duckAudio") => (5, "duckAudio"),
        Some("unduckAudio") => (6, "unduckAudio"),
        Some("requestUI") => (7, "requestUI"),
        _ => (8, "other"),
    };
    (1 << index, label)
}

fn iap_request(fields: &Dictionary) -> Option<String> {
    if !fields
        .get("clientTypeUUID")
        .and_then(Value::as_string)
        .is_some_and(|uuid| uuid.eq_ignore_ascii_case(super::handover::IAP_UUID))
    {
        return None;
    }
    let seed = match fields.get("seed")? {
        Value::String(value) => value.clone(),
        Value::Integer(value) => value
            .as_signed()
            .map(|n| n.to_string())
            .or_else(|| value.as_unsigned().map(|n| n.to_string()))?,
        Value::Real(value) if value.is_finite() && value.abs() < 1e21 => value.to_string(),
        _ => return None,
    };
    (!seed.is_empty() && seed.len() <= 128 && seed.bytes().all(|b| b.is_ascii_graphic()))
        .then_some(seed)
}

fn iap_shape(fields: &Dictionary) -> Vec<(&'static str, &'static str)> {
    [
        "type",
        "clientTypeUUID",
        "clientUUID",
        "seed",
        "streamConnectionID",
        "uuid",
        "dataStreamUUID",
    ]
    .into_iter()
    .filter_map(|key| {
        fields.get(key).map(|value| {
            (
                key,
                match value {
                    Value::String(_) => "string",
                    Value::Integer(_) => "integer",
                    Value::Real(_) => "real",
                    Value::Boolean(_) => "boolean",
                    Value::Data(_) => "data",
                    Value::Array(_) => "array",
                    Value::Dictionary(_) => "dictionary",
                    _ => "other",
                },
            )
        })
    })
    .collect()
}
impl Receiver {
    pub async fn run(
        &self,
        socket: TcpStream,
        session: u64,
        video: watch::Sender<Option<Video>>,
        commands: mpsc::Receiver<Command>,
    ) -> Result<()> {
        self.run_with_handover(socket, session, video, commands, None)
            .await
    }
    pub async fn run_with_handover(
        &self,
        socket: TcpStream,
        session: u64,
        video: watch::Sender<Option<Video>>,
        mut commands: mpsc::Receiver<Command>,
        mut handover: Option<super::handover::ReceiverSide>,
    ) -> Result<()> {
        self.display.validate()?;
        let device_identifier = self.device_identity.identifier(&self.identity)?;
        if self.audio.is_some() && !cfg!(feature = "linux-audio") {
            return Err(Error::Unsupported);
        }
        #[cfg(feature = "linux-audio")]
        if self.audio.is_some() {
            super::audio::available()?;
            if let Some(source) = self.audio.as_ref().and_then(|a| a.input.as_ref()) {
                super::audio::capture_available(source)?;
            }
        }
        #[cfg(feature = "linux-audio")]
        let mut audio: Vec<super::audio::Stream> = Vec::new();
        let microphone_source = self.audio.as_ref().and_then(|a| a.input.clone());
        let microphone_mode = match &microphone_source {
            Some(CaptureSource::Device(_)) => MicrophoneMode::Device,
            Some(CaptureSource::Silence) => MicrophoneMode::Silence,
            None => MicrophoneMode::Disabled,
        };
        self.information.send_modify(|s| {
            s.audio_available = self.audio.is_some();
            s.microphone_mode = microphone_mode;
            s.microphone_available = microphone_mode == MicrophoneMode::Device;
            s.microphone_muted = microphone_mode != MicrophoneMode::Device;
        });
        let clock = Arc::new(std::sync::Mutex::new(SessionClock::new()));
        #[cfg_attr(
            not(feature = "linux-audio"),
            allow(unused_variables, unused_assignments)
        )]
        let mut microphone_muted = false;
        #[cfg_attr(
            not(feature = "linux-audio"),
            allow(unused_variables, unused_assignments)
        )]
        let mut microphone_source = microphone_source;
        #[cfg_attr(
            not(feature = "linux-audio"),
            allow(unused_variables, unused_assignments)
        )]
        let mut standby = false;
        let cluster = crate::cluster_video::Feed::from_environment("ARGO_CARPLAY_CLUSTER_SOCKET")
            .unwrap_or_else(|e| {
                eprintln!("CarPlay cluster display unavailable: {e}");
                None
            });
        let mut cluster_tasks = JoinSet::new();
        let mut cluster_connection = None;
        let mut screen_started = false;
        let mut iap_stream_started = false;
        let mut logged_iap_shape = false;
        let local = socket.local_addr()?;
        let peer = socket.peer_addr()?;
        let mut wire = Wire::new(socket);
        let mut setup = PairSetup::default();
        let mut verify = PairVerify::default();
        let mut verified: Option<Verified> = None;
        let mut verify_started = false;
        let mut authenticated = false;
        let mut session_setup = false;
        let mut tasks = JoinSet::new();
        let (events_tx, events_rx) = mpsc::channel(32);
        let mut events_rx = Some(events_rx);
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut active = false;
        let mut logged_command_types = 0u16;
        let result = async {
            loop {
                let request = {
                    let input = timeout(if active {Duration::from_secs(15)} else {deadline.saturating_duration_since(Instant::now())}, wire.input.receive());
                    tokio::pin!(input);
                    loop {
                        tokio::select! {
                            request = &mut input => break request.map_err(|_| Error::Timeout)??,
                            command = commands.recv() => {
                                match command.ok_or(Error::State)? {
                                    Command::AudioGain {connection, gain} => {
                                        #[cfg(feature = "linux-audio")]
                                        if let Some(stream) = audio.iter().find(|s| s.connection == connection) { stream.set_gain(gain)?; }
                                        #[cfg(not(feature = "linux-audio"))]
                                        let _ = (connection, gain);
                                    }
                                    Command::Standby(value) => {
                                        standby = value;
                                        #[cfg(feature = "linux-audio")]
                                        for stream in &audio {
                                            stream.set_microphone_muted(value || microphone_muted);
                                            if value && stream.category != "media" { stream.set_gain(0.0)?; }
                                        }
                                        if value && active { events_tx.try_send(Command::ReleaseInputs).map_err(|_| Error::Bounds)?; }
                                    }
                                    Command::MicrophoneSource(source) => {
                                        // A silent diagnostic can only become a physical
                                        // capture source after a new phone negotiation.
                                        if microphone_mode == MicrophoneMode::Silence { continue; }
                                        microphone_source=Some(CaptureSource::Device(source.clone()));
                                        #[cfg(feature = "linux-audio")]
                                        for stream in &audio {stream.set_microphone_source(source.clone());}
                                    }
                                    Command::MicrophoneMute(muted) => {
                                        microphone_muted = muted;
                                        self.information.send_modify(|s| s.microphone_muted = muted || microphone_mode != MicrophoneMode::Device);
                                        #[cfg(feature = "linux-audio")]
                                        for stream in &audio { stream.set_microphone_muted(standby || muted); }
                                    }
                                    command if active => { events_tx.try_send(command).map_err(|_| Error::Bounds)?; }
                                    _ => {}
                                }
                            }
                            Some(bytes)=async {match &mut handover {Some(relay)=>relay.outgoing.recv().await,None=>std::future::pending().await}} => {
                                if let Some(relay)=&handover && !relay.is_failed() {
                                    let result=if bytes.len()>super::handover::MAX_CHUNK{Err(super::handover::RelayFailure::InvalidPayload)}else if !active{Err(super::handover::RelayFailure::NotRecorded)}else if bytes.is_empty(){Ok(())}else{
                                        events_tx.try_send(Command::Iap(bytes)).map_err(|error|match error{mpsc::error::TrySendError::Full(_)=>super::handover::RelayFailure::QueueFull,mpsc::error::TrySendError::Closed(_)=>super::handover::RelayFailure::QueueClosed})
                                    };
                                    if let Err(reason)=result && relay.fail(){eprintln!("CarPlay optional Wi-Fi iAP bridge disabled: origin=EventOutput reason={reason:?}");}
                                }
                            }
                            _ = crate::cluster_video::Feed::keyframe_needed(cluster.as_ref()) => {
                                if cluster_connection.is_some() { let _ = events_tx.try_send(Command::ClusterKeyframe); }
                            }
                            Some(_) = cluster_tasks.join_next(), if !cluster_tasks.is_empty() => {
                                cluster_connection = None;
                                if let Some(feed) = &cluster { feed.writer.reset(); }
                            }
                            Some(result) = tasks.join_next(), if !tasks.is_empty() => { result.map_err(|_| Error::Rejected)??; return Err(Error::Rejected); },
                        }
                    }
                };
                let path = request.target.as_str();
                if path != "/feedback" { eprintln!("CarPlay control: {} {}", request.method, match path { "/pair-setup"|"/pair-verify"|"/auth-setup"|"/info"|"/feedback"|"/command" => path, _ => "session" }); }
                let mut body = Vec::new(); let mut kind = "application/x-apple-binary-plist";
                let mut activate_cipher = false;
                match (request.method.as_str(), path) {
                    ("POST", "/pair-setup") if verified.is_none() => {
                        let mut peers = self.peers.lock().await;
                        body = setup.handle(&request.body, &self.identity, &mut peers)?;
                        if pairing::decode_tlv(&body)?.get(&6).map(Vec::as_slice) == Some(&[6]) && let Some(directory) = &self.pairing_directory { peers.save(directory)?; }
                        kind = "application/pairing+tlv8";
                    }
                    ("POST", "/pair-verify") if verified.is_none() => {
                        body = if !verify_started { verify_started = true; verify.start(&request.body, &self.identity)? }
                            else { let (response, keys) = verify.finish(&request.body, &*self.peers.lock().await)?; verified = Some(keys); activate_cipher = true; response };
                        kind = "application/pairing+tlv8";
                    }
                    ("POST", "/auth-setup") if verified.is_some() && !authenticated => {
                        body = pairing::auth_setup(&request.body, &self.link).await?;
                        authenticated = true; kind = "application/octet-stream";
                    }
                    ("GET"|"POST", "/info") => {
                        let mut capabilities = info(&self.display, &device_identifier, self.device_identity, self.audio.is_some(), self.audio.as_ref().is_some_and(|a|a.input.is_some()));
                        if cluster.is_some() {
                            capabilities.as_dictionary_mut().unwrap().get_mut("displays").unwrap()
                                .as_array_mut().unwrap().push(cluster_display_info());
                        }
                        let formats = capabilities.as_dictionary().and_then(|d|d.get("audioFormats")).and_then(Value::as_array);
                        let inputs = formats.map_or(0, |formats| formats.iter().filter(|format| format.as_dictionary().is_some_and(|f| f.contains_key("audioInputFormats"))).count());
                        eprintln!("CarPlay capabilities: version={}, audio={}, output_entries={}, input_entries={}", SOURCE_VERSION, self.audio.is_some(), formats.map_or(0,Vec::len), inputs);
                        body = binary(&capabilities)?;
                    }
                    ("OPTIONS", _) => {}
                    ("SETUP", _) if authenticated => {
                        let fields = parse(&request.body)?;
                        if let Some(streams) = fields.get("streams").and_then(Value::as_array) {
                            if !session_setup || streams.is_empty() || streams.len() > 4 { return Err(Error::State); }
                            let mut replies = Vec::new();
                            for stream in streams {
                                let fields = stream.as_dictionary().ok_or(Error::Malformed)?;
                                let kind = uint(fields, "type")?;
                                eprintln!("CarPlay stream SETUP: type={kind}, format={:?}", fields.get("audioFormat").and_then(Value::as_unsigned_integer));
                                if kind==130 {
                                    if !logged_iap_shape {
                                        logged_iap_shape=true;
                                        eprintln!("CarPlay iAP DataStream shape: fields={:?}, client_type_iap={}, legacy_uuid_iap={}, seed_valid={}, already_started={}",iap_shape(fields),fields.get("clientTypeUUID").and_then(Value::as_string).is_some_and(|uuid|uuid.eq_ignore_ascii_case(super::handover::IAP_UUID)),fields.get("uuid").and_then(Value::as_string).is_some_and(|uuid|uuid.eq_ignore_ascii_case(super::handover::IAP_UUID)),iap_request(fields).is_some(),iap_stream_started);
                                    }
                                    let Some(relay)=handover.as_ref().filter(|relay|!relay.is_failed()) else{continue;};
                                    if iap_stream_started || !fields.get("clientTypeUUID").and_then(Value::as_string).is_some_and(|uuid|uuid.eq_ignore_ascii_case(super::handover::IAP_UUID)) {continue;}
                                    let Some(seed)=iap_request(fields) else{relay.fail();continue;};
                                    let Ok(key)=pairing::derive_key(&verified.as_ref().ok_or(Error::State)?.secret,&format!("DataStream-Salt{seed}"),"DataStream-Output-Encryption-Key") else{relay.fail();continue;};
                                    let Ok(listener)=TcpListener::bind(with_port(local,0)).await else{relay.fail();continue;};
                                    let port=listener.local_addr()?.port();
                                    let incoming=relay.incoming.clone();
                                    let failure=relay.failure.clone();
                                    tasks.spawn(async move {let result=super::iap_tunnel::run_with_diagnostics(listener,peer,key,incoming).await;if let Err(error)=result{eprintln!("CarPlay optional Wi-Fi iAP DataStream ended: origin={:?} reason={:?}",error.origin,error.reason);failure.send_replace(true);}std::future::pending::<Result<()>>().await});
                                    iap_stream_started=true;
                                    replies.push(dict([("type",number(130)),("streamID",number(1)),("dataPort",number(port as u64))]));
                                    continue;
                                }
                                let cluster_target = cluster.as_ref().filter(|_| kind == 111 && cluster_connection.is_none());
                                if kind == 111 && cluster_target.is_none() { continue; }
                                let connection = connection_id(fields)?;
                                let key = pairing::derive_key(&verified.as_ref().ok_or(Error::State)?.secret, &format!("DataStream-Salt{connection}"), "DataStream-Output-Encryption-Key")?;
                                if kind == 110 {
                                    if screen_started { return Err(Error::State); }
                                    let listener = TcpListener::bind(with_port(local, 0)).await?;
                                    let port = listener.local_addr()?.port();
                                    let target = ScreenTarget::Main { display: self.display.clone(), session, video: video.clone(), show_cluster: cluster.is_some() };
                                    let events = events_tx.clone();
                                    tasks.spawn(async move { let result = screen(listener, peer, key, target, events).await; if let Err(e) = &result { eprintln!("CarPlay screen ended: {e}"); } result });
                                    screen_started = true;
                                    replies.push(dict([("type", number(110)), ("dataPort", number(port as u64))]));
                                } else if let Some(feed) = cluster_target {
                                    let listener = TcpListener::bind(with_port(local, 0)).await?;
                                    let port = listener.local_addr()?.port();
                                    let target = ScreenTarget::Cluster(feed.writer.clone());
                                    let events = events_tx.clone();
                                    cluster_tasks.spawn(async move {
                                        if let Err(error) = screen(listener, peer, key, target, events).await {
                                            eprintln!("CarPlay cluster screen ended: {error}");
                                        }
                                    });
                                    cluster_connection = Some(connection);
                                    replies.push(dict([("type",number(111)), ("dataPort",number(port as u64))]));
                                } else {
                                    #[cfg(feature = "linux-audio")]
                                    {
                                        let options = self.audio.as_ref().ok_or(Error::Unsupported)?;
                                        if audio.len() >= 4 || audio.iter().any(|s|s.connection == connection) { return Err(Error::Bounds); }
                                        let format = super::airplay::AudioFormat::selected(uint(fields,"audioFormat")?)?;
                                        let category = fields.get("audioType").and_then(Value::as_string).unwrap_or("default");
                                        if !["media","default","compatibility","alert","telephony","speechRecognition"].contains(&category) { return Err(Error::Unsupported); }
                                        let microphone_port=fields.get("dataPort").and_then(Value::as_unsigned_integer).unwrap_or(0);
                                        let capture=if microphone_port != 0 {
                                            let supported_input = match format.codec {
                                                super::airplay::AudioCodec::SignedPcm16 => format.sample_rate==16000,
                                                super::airplay::AudioCodec::Opus => [16000,24000,48000].contains(&format.sample_rate),
                                                _ => false,
                                            };
                                            if kind!=100 || !supported_input || format.channels!=1 {return Err(Error::Unsupported);}
                                            Some(super::audio::CaptureOptions {
                                                source:microphone_source.clone().ok_or(Error::Unsupported)?,
                                                key:pairing::derive_key(&verified.as_ref().ok_or(Error::State)?.secret,&format!("DataStream-Salt{connection}"),"DataStream-Input-Encryption-Key")?,
                                                peer:with_port(peer,u16::try_from(microphone_port).map_err(|_|Error::Bounds)?),
                                                frames_per_packet:u32::try_from(fields.get("framesPerPacket").and_then(Value::as_unsigned_integer).unwrap_or(0)).map_err(|_|Error::Bounds)?,
                                            })
                                        } else {None};
                                        let latency = fields.get("audioLatencyMs").and_then(Value::as_unsigned_integer).unwrap_or(if kind == 102 {1000} else {20});
                                        let stream = super::audio::Stream::start(with_port(local,0), peer, key, connection, u16::try_from(kind).map_err(|_|Error::Bounds)?, format, category.into(), u32::try_from(latency).map_err(|_|Error::Bounds)?, options.sink.as_deref(),capture).await?;
                                        replies.push(dict([("type",number(kind)),("dataPort",number(stream.data_port as u64)),("controlPort",number(stream.control_port as u64)),("streamConnectionID",Value::Integer((connection as i64).into()))]));
                                        stream.set_microphone_muted(standby || microphone_muted);
                                        audio.push(stream);
                                    }
                                    #[cfg(not(feature = "linux-audio"))]
                                    return Err(Error::Unsupported);
                                }
                            }
                            body = binary(&dict([("streams", Value::Array(replies))]))?;
                        } else {
                            if session_setup { return Err(Error::State); }
                            if let Some(name) = fields.get("name").and_then(Value::as_string) && !name.is_empty() && name.len() <= 128 && !name.chars().any(char::is_control) { self.information.send_modify(|s|s.name=name.to_owned()); }
                            let timing_port = u16::try_from(uint(&fields, "timingPort")?).map_err(|_| Error::Bounds)?;
                            if timing_port == 0 { return Err(Error::Bounds); }
                            let udp = UdpSocket::bind(with_port(local, 0)).await?;
                            let timing_bound = udp.local_addr()?.port();
                            tasks.spawn(timing(udp, with_port(peer, timing_port), clock.clone()));
                            let listener = TcpListener::bind(with_port(local, 0)).await?;
                            let event_port = listener.local_addr()?.port();
                            let secret = verified.as_ref().ok_or(Error::State)?.secret.clone();
                            let events = events_rx.take().ok_or(Error::State)?;
                            let information=self.information.clone();
                            tasks.spawn(async move { let result=event_channel(listener, peer, secret, events,Some(information)).await; if let Err(e)=&result {eprintln!("CarPlay events ended: {e}");} result });
                            let mut reply=dict([("timingPort", number(timing_bound as u64)), ("eventPort", number(event_port as u64))]);
                            let mut features = Vec::new();
                            if handover.is_some() { features.push(string("iAPChannel")); }
                            if cluster.is_some() { features.push(string("altScreen")); }
                            if !features.is_empty() { reply.as_dictionary_mut().unwrap().insert("enabledFeatures".into(), Value::Array(features)); }
                            body = binary(&reply)?;
                            session_setup = true;
                        }
                    }
                    ("RECORD", _) if authenticated && session_setup => { active = true; self.information.send_modify(|s|s.recorded=true);if let Some(relay)=&handover {relay.recorded.send_replace(true);} }
                    ("POST", "/feedback") if authenticated => {
                        #[cfg(feature = "linux-audio")]
                        {
                            let mut streams = Vec::new();
                            for stream in &audio {
                                if !stream.healthy() { return Err(Error::Rejected); }
                                let mut fields = dict([("type", number(stream.kind as u64)),("sampleRate", number(stream.format.clock_rate() as u64)),("streamConnectionID",number(stream.connection))]);
                                if let Some(anchor) = *stream.anchor.lock().unwrap() {
                                    let elapsed = anchor.started.elapsed().saturating_sub(Duration::from_millis(stream.latency_ms as u64));
                                    let sample = anchor.sample.wrapping_add((elapsed.as_secs_f64()*stream.format.clock_rate() as f64) as u32);
                                    let fields = fields.as_dictionary_mut().unwrap(); fields.insert("sampleTime".into(),number(sample as u64)); fields.insert("timestamp".into(),number(clock.lock().unwrap().now()));
                                }
                                streams.push(fields);
                            }
                            body = audio_feedback(streams)?;
                        }
                    }
                    ("POST", "/command") if authenticated => {
                        let command = parse(&request.body)?;
                        let (flag,label) = command_label(command.get("type").and_then(Value::as_string));
                        if logged_command_types & flag == 0 {
                            logged_command_types |= flag;
                            eprintln!("CarPlay command type: {label}");
                        }
                        match command.get("type").and_then(Value::as_string) {
                            Some("disableBluetooth")=>{
                                if let Some(relay)=&handover {
                                    let target=command.get("params").and_then(Value::as_dictionary).and_then(|p|p.get("deviceID")).and_then(Value::as_string).unwrap_or("");
                                    eprintln!("CarPlay Bluetooth handover target accepted={}",relay.request_disable(target));
                                }
                            }
                            Some("iAPSendMessage")=>{
                                if let Some(relay)=&handover {
                                    let data=command.get("params").and_then(Value::as_dictionary).and_then(|p|p.get("data")).and_then(Value::as_data);
                                    let result=data.ok_or(super::handover::RelayFailure::InvalidPayload).and_then(|data|relay.deliver(data));
                                    if let Err(reason)=result && relay.fail(){eprintln!("CarPlay optional Wi-Fi iAP bridge disabled: origin=PostCommand reason={reason:?}");}
                                }
                            }
                            Some("modesChanged") => {
                                if let Some(resources) = command.get("params").and_then(Value::as_dictionary).and_then(|p|p.get("resources")).and_then(Value::as_array) {
                                    for resource in resources.iter().take(4) {
                                        if let Some(resource)=resource.as_dictionary() {
                                            eprintln!("CarPlay resource: id={:?} entity={:?}", resource.get("resourceID").and_then(Value::as_signed_integer),resource.get("entity").and_then(Value::as_signed_integer));
                                        }
                                    }
                                }
                            }
                            Some(kind @ ("duckAudio"|"unduckAudio")) => {
                                let duck = phone_duck(&command, kind == "unduckAudio");
                                self.information.send_modify(|s| s.phone_duck = Some(duck));
                            },
                            _ => {}
                        }
                        if command.get("type").and_then(Value::as_string) == Some("requestUI") { self.information.send_modify(|s|s.host_return_revision=s.host_return_revision.saturating_add(1)); }
                    }
                    ("TEARDOWN", _) if authenticated => {
                        if !request.body.is_empty() && let Some(streams) = parse(&request.body)?.get("streams").and_then(Value::as_array) {
                            for stream in streams {
                                let fields = stream.as_dictionary().ok_or(Error::Malformed)?;
                                if let Some(stop) = cluster_teardown(fields, cluster_connection)? {
                                    if stop {
                                        cluster_tasks.shutdown().await;
                                        cluster_connection = None;
                                        if let Some(feed) = &cluster { feed.writer.reset(); }
                                    }
                                    continue;
                                }
                                #[cfg(feature = "linux-audio")] {
                                    let (kind, connection) = teardown_selector(fields)?;
                                    eprintln!("CarPlay audio TEARDOWN: type={kind:?}, connection_present={}", connection.is_some());
                                    while let Some(index) = audio.iter().position(|s| kind.is_none_or(|kind| u64::from(s.kind) == kind) && connection.is_none_or(|connection| s.connection == connection)) { audio.remove(index).close().await; }
                                }
                            }
                        } else { wire.respond(&request,&[],kind).await?; return Ok(()); }
                    }
                    _ => return Err(Error::Unsupported),
                }
                #[cfg(feature = "linux-audio")]
                self.information.send_modify(|state| state.audio = audio.iter().map(|stream| AudioInfo {connection:stream.connection.to_string(),category:stream.category.clone(),rate:stream.format.clock_rate(),channels:stream.format.channels,active:stream.anchor.lock().unwrap().is_some(),metrics:*stream.metrics.lock().unwrap()}).collect());
                wire.respond(&request, &body, kind).await?;
                if activate_cipher { let keys = verified.as_ref().unwrap(); wire.input.cipher = Some(ControlCipher::new(keys.read)); wire.output.cipher = Some(ControlCipher::new(keys.write)); }
            }
        }.await;
        #[cfg(feature = "linux-audio")]
        for stream in audio.drain(..) {
            stream.close().await;
        }
        cluster_tasks.shutdown().await;
        tasks.abort_all();
        while tasks.join_next().await.is_some() {}
        if let Some(video) = video.send_replace(None) {
            video.stream.stop();
        }
        self.information.send_modify(|s| {
            s.recorded = false;
            s.media_commands = false;
            s.audio.clear();
            s.phone_duck = None;
        });
        result
    }
}

#[cfg(feature = "linux-audio")]
fn audio_feedback(streams: Vec<Value>) -> Result<Vec<u8>> {
    // With no negotiated stream, acknowledge the keepalive without a media-clock
    // report. An empty stream-list report is not a playback position.
    if streams.is_empty() {
        return Ok(Vec::new());
    }
    binary(&dict([("streams", Value::Array(streams))]))
}

fn with_port(mut address: SocketAddr, port: u16) -> SocketAddr {
    address.set_port(port);
    address
}

async fn accept(listener: TcpListener, peer: SocketAddr) -> Result<TcpStream> {
    let (socket, remote) = timeout(Duration::from_secs(15), listener.accept())
        .await
        .map_err(|_| Error::Timeout)??;
    if remote.ip() != peer.ip() {
        return Err(Error::Rejected);
    }
    Ok(socket)
}
enum ScreenTarget {
    Main {
        display: Display,
        session: u64,
        video: watch::Sender<Option<Video>>,
        show_cluster: bool,
    },
    Cluster(crate::cluster_video::Writer),
}

async fn screen(
    listener: TcpListener,
    peer: SocketAddr,
    key: [u8; 32],
    target: ScreenTarget,
    events: mpsc::Sender<Command>,
) -> Result<()> {
    let socket = accept(listener, peer).await?;
    receive_screen_target(socket, key, target, events).await
}

#[cfg(test)]
async fn receive_screen(
    socket: impl tokio::io::AsyncRead + Unpin,
    key: [u8; 32],
    display: Display,
    session: u64,
    video: watch::Sender<Option<Video>>,
    events: mpsc::Sender<Command>,
) -> Result<()> {
    receive_screen_target(
        socket,
        key,
        ScreenTarget::Main {
            display,
            session,
            video,
            show_cluster: false,
        },
        events,
    )
    .await
}

async fn receive_screen_target(
    mut socket: impl tokio::io::AsyncRead + Unpin,
    key: [u8; 32],
    target: ScreenTarget,
    events: mpsc::Sender<Command>,
) -> Result<()> {
    let mut counter = 0u64;
    let (first_frame, _) = watch::channel(false);
    let mut output: Option<media::VideoStream> = None;
    let mut configuration: Option<Vec<u8>> = None;
    let mut nalu_length = 0usize;
    let started = Instant::now();
    let first_video_deadline = started + Duration::from_secs(30);
    let mut ready = false;
    let mut last_keyframe_request = started - Duration::from_secs(1);
    loop {
        // Control traffic, repeated configuration and undecodable deltas must
        // not indefinitely hold a session that has never produced a picture.
        let alt = matches!(target, ScreenTarget::Cluster(_));
        if !alt && !ready && Instant::now() >= first_video_deadline {
            return Err(Error::Timeout);
        }
        let read_budget = |idle: Duration| {
            if ready || alt {
                idle
            } else {
                idle.min(first_video_deadline.saturating_duration_since(Instant::now()))
            }
        };
        let mut header = [0; 128];
        if alt {
            socket.read_exact(&mut header).await?;
        } else {
            timeout(
                read_budget(Duration::from_secs(15)),
                socket.read_exact(&mut header),
            )
            .await
            .map_err(|_| Error::Timeout)??;
        }
        let parsed = ScreenHeader::parse(&header).inspect_err(|_| {
            eprintln!(
                "Screen header rejected: opcode={}, length={}",
                header[4],
                u32::from_le_bytes(header[..4].try_into().unwrap())
            );
        })?;
        let mut body = vec![0; parsed.body_length];
        timeout(
            read_budget(Duration::from_secs(3)),
            socket.read_exact(&mut body),
        )
        .await
        .map_err(|_| Error::Timeout)??;
        match parsed.kind {
            ScreenKind::Ignore => continue,
            ScreenKind::CodecConfiguration => {
                let config = canonical_avcc(avcc(&body)?)?;
                if let Some(previous) = &configuration {
                    if previous == &config {
                        continue;
                    }
                    return Err(Error::Unsupported);
                }
                configuration = Some(config.clone());
                nalu_length = usize::from((config[4] & 3) + 1);
                let (display, session, video) = match &target {
                    ScreenTarget::Main {
                        display,
                        session,
                        video,
                        ..
                    } => (display, session, video),
                    ScreenTarget::Cluster(writer) => {
                        writer.publish(cluster_parameters(&config)?);
                        continue;
                    }
                };
                let description = media::Description {
                    protocol: media::Protocol::CarPlay,
                    plane: media::Plane::Main,
                    codec: media::Codec::H264,
                    colorimetry: media::Colorimetry::Bt709,
                    range: media::ColorRange::Full,
                    framing: media::Framing::LengthPrefixed,
                    width: display.width,
                    height: display.height,
                    fps_num: display.fps,
                    fps_den: 1,
                    session: *session,
                };
                let stream =
                    media::VideoStream::new(description, &config).map_err(|_| Error::Malformed)?;
                video.send_replace(Some(Video {
                    first_frame: first_frame.subscribe(),
                    stream: stream.clone(),
                    description,
                    crop: display.crop(),
                }));
                output = Some(stream);
            }
            ScreenKind::EncryptedAccessUnit => {
                if configuration.is_none() {
                    return Err(Error::State);
                }
                if counter == u64::MAX {
                    return Err(Error::Bounds);
                }
                let mut nonce = [0; 12];
                nonce[4..].copy_from_slice(&counter.to_le_bytes());
                let plain = pairing::open(&key, &nonce, &header, &body)?;
                counter += 1;
                let keyframe = is_keyframe(&plain, nalu_length)?;
                if let ScreenTarget::Cluster(writer) = &target {
                    if ready || keyframe {
                        writer.publish(cluster_annex_b(&plain, nalu_length)?);
                        ready = true;
                    } else if last_keyframe_request.elapsed() >= Duration::from_secs(1) {
                        let _ = events.try_send(Command::ClusterKeyframe);
                        last_keyframe_request = Instant::now();
                    }
                    continue;
                }
                let stream = output.as_ref().ok_or(Error::State)?;
                let outcome = stream
                    .publish_frame(plain.into(), started.elapsed().as_nanos() as u64, keyframe)
                    .map_err(|_| Error::Malformed)?;
                if !matches!(outcome, media::PublishOutcome::NeedKeyframe) {
                    if !ready
                        && matches!(
                            target,
                            ScreenTarget::Main {
                                show_cluster: true,
                                ..
                            }
                        )
                    {
                        let _ = events.try_send(Command::ShowCluster);
                    }
                    ready = true;
                    first_frame.send_replace(true);
                }
                if matches!(outcome, media::PublishOutcome::NeedKeyframe)
                    && last_keyframe_request.elapsed() >= Duration::from_millis(250)
                {
                    events
                        .try_send(Command::Keyframe)
                        .map_err(|_| Error::Bounds)?;
                    last_keyframe_request = Instant::now();
                }
            }
        }
    }
}
/// Convert the already authenticated alternative screen to H.264 Annex B.
fn cluster_annex_b(mut bytes: &[u8], length: usize) -> Result<Vec<u8>> {
    let mut output = Vec::new();
    while !bytes.is_empty() {
        let size = bytes
            .get(..length)
            .ok_or(Error::Bounds)?
            .iter()
            .fold(0usize, |value, b| (value << 8) | *b as usize);
        let unit = bytes.get(length..length + size).ok_or(Error::Bounds)?;
        if size == 0 || output.len() + 4 + size > media::ACCESS_UNIT_LIMIT {
            return Err(Error::Bounds);
        }
        output.extend_from_slice(&[0, 0, 0, 1]);
        output.extend_from_slice(unit);
        bytes = &bytes[length + size..];
    }
    Ok(output)
}

fn cluster_parameters(config: &[u8]) -> Result<Vec<u8>> {
    let mut data = config.get(6..).ok_or(Error::Bounds)?;
    let mut count = config[5] & 31;
    let mut output = Vec::new();
    for kind in [7, 8] {
        if kind == 8 {
            count = *data.first().ok_or(Error::Bounds)?;
            data = &data[1..];
        }
        if count == 0 {
            return Err(Error::Malformed);
        }
        for _ in 0..count {
            let size = u16::from_be_bytes(data.get(..2).ok_or(Error::Bounds)?.try_into().unwrap())
                as usize;
            let nal = data.get(2..2 + size).ok_or(Error::Bounds)?;
            if nal.first().map(|b| b & 31) != Some(kind) {
                return Err(Error::Malformed);
            }
            output.extend_from_slice(&[0, 0, 0, 1]);
            output.extend_from_slice(nal);
            data = &data[2 + size..];
        }
    }
    Ok(output)
}

fn avcc(body: &[u8]) -> Result<&[u8]> {
    if body.first() == Some(&1) && body.len() >= 9 && body[4] & 0xfc == 0xfc {
        return Ok(body);
    }
    for offset in 4..body.len().saturating_sub(4) {
        if &body[offset..offset + 4] == b"avcC" {
            let size = u32::from_be_bytes(body[offset - 4..offset].try_into().unwrap()) as usize;
            if size < 17 || size > body.len() - (offset - 4) {
                return Err(Error::Bounds);
            }
            return Ok(&body[offset + 4..offset - 4 + size]);
        }
    }
    Err(Error::Unsupported)
}
fn canonical_avcc(bytes: &[u8]) -> Result<Vec<u8>> {
    if bytes.len() < 7 || bytes[0] != 1 {
        return Err(Error::Malformed);
    }
    let mut config = bytes.to_vec();
    let mut position = 6;
    let mut skip = |count: usize| -> Result<()> {
        for _ in 0..count {
            let length = config.get(position..position + 2).ok_or(Error::Bounds)?;
            let length = u16::from_be_bytes(length.try_into().unwrap()) as usize;
            position = position.checked_add(2 + length).ok_or(Error::Bounds)?;
            if length == 0 || position > config.len() {
                return Err(Error::Bounds);
            }
        }
        Ok(())
    };
    skip((config[5] & 31) as usize)?;
    let count = *config.get(position).ok_or(Error::Bounds)? as usize;
    position += 1;
    for _ in 0..count {
        let length = config.get(position..position + 2).ok_or(Error::Bounds)?;
        let length = u16::from_be_bytes(length.try_into().unwrap()) as usize;
        position = position.checked_add(2 + length).ok_or(Error::Bounds)?;
        if length == 0 || position > config.len() {
            return Err(Error::Bounds);
        }
    }
    if position < config.len() {
        if ![100, 110, 122, 144].contains(&config[1]) || config.len() - position < 4 {
            return Err(Error::Malformed);
        }
        // Real iOS sends these reserved fields as zero. Canonicalize only the
        // reserved bits; preserve every negotiated chroma/depth/NAL byte.
        for (offset, mask) in [(0, 0xfc), (1, 0xf8), (2, 0xf8)] {
            let value = &mut config[position + offset];
            if *value & mask != 0 && *value & mask != mask {
                return Err(Error::Malformed);
            }
            *value |= mask;
        }
    }
    Ok(config)
}

fn is_keyframe(mut bytes: &[u8], length: usize) -> Result<bool> {
    if ![1, 2, 4].contains(&length) {
        return Err(Error::Malformed);
    }
    let mut key = false;
    let mut count = 0;
    while !bytes.is_empty() {
        count += 1;
        if count > 1024 {
            return Err(Error::Bounds);
        }
        let size = bytes
            .get(..length)
            .ok_or(Error::Bounds)?
            .iter()
            .fold(0usize, |v, b| (v << 8) | *b as usize);
        bytes = &bytes[length..];
        if size == 0 || size > bytes.len() {
            return Err(Error::Bounds);
        }
        key |= bytes[0] & 31 == 5;
        bytes = &bytes[size..];
    }
    Ok(key)
}

fn siri_button(pressed: bool) -> Value {
    dict([
        ("type", string("requestSiri")),
        (
            "params",
            dict([("siriAction", number(if pressed { 2 } else { 3 }))]),
        ),
    ])
}

fn touch_report(contacts: &[u8]) -> Value {
    dict([
        ("type", string("hidSendReport")),
        ("uuid", string(TOUCH)),
        ("hidReport", Value::Data(contacts.to_vec())),
    ])
}

async fn send_event(output: &mut Outgoing, sequence: &mut u32, payload: Value) -> Result<()> {
    let body = binary(&payload)?;
    *sequence = sequence.checked_add(1).ok_or(Error::Bounds)?;
    let header = format!(
        "POST /command RTSP/1.0\r\nCSeq: {sequence}\r\nContent-Type: application/x-apple-binary-plist\r\nContent-Length: {}\r\n\r\n",
        body.len()
    );
    output.send(&[header.as_bytes(), &body].concat()).await
}

// Send both fingers in each HID report. The event writer serializes the whole
// gesture with physical touch and releases both contacts before the next command.
async fn pinch(
    output: &mut Outgoing,
    sequence: &mut u32,
    zoom_in: bool,
    x: u16,
    y: u16,
    radius: u16,
) -> Result<()> {
    if radius == 0 || radius > x || x.checked_add(radius).is_none() {
        return Err(Error::Bounds);
    }
    let mut contacts = [[0u8; 6]; 2];
    contacts[1][0] = 1;
    for frame in 0..=4 {
        let progress = if zoom_in { frame } else { 4 - frame };
        let distance = (u32::from(radius) * (4 + progress) / 8) as u16;
        for (contact, position) in contacts.iter_mut().zip([x - distance, x + distance]) {
            contact[1] = 1;
            contact[2..4].copy_from_slice(&position.to_le_bytes());
            contact[4..6].copy_from_slice(&y.to_le_bytes());
        }
        send_event(output, sequence, touch_report(contacts.as_flattened())).await?;
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    contacts[0][1] = 0;
    contacts[1][1] = 0;
    send_event(output, sequence, touch_report(contacts.as_flattened())).await
}

async fn event_channel(
    listener: TcpListener,
    peer: SocketAddr,
    secret: Vec<u8>,
    mut commands: mpsc::Receiver<Command>,
    information: Option<watch::Sender<SessionInfo>>,
) -> Result<()> {
    let socket = accept(listener, peer).await?;
    struct InputLease(Option<watch::Sender<SessionInfo>>);
    impl Drop for InputLease {
        fn drop(&mut self) {
            if let Some(info) = &self.0 {
                info.send_modify(|s| s.media_commands = false);
            }
        }
    }
    if let Some(info) = &information {
        info.send_modify(|s| s.media_commands = true);
    }
    let _input = InputLease(information);
    let mut wire = Wire::new(socket);
    wire.input.cipher = Some(ControlCipher::new(pairing::derive_key(
        &secret,
        "Events-Salt",
        "Events-Read-Encryption-Key",
    )?));
    wire.output.cipher = Some(ControlCipher::new(pairing::derive_key(
        &secret,
        "Events-Salt",
        "Events-Write-Encryption-Key",
    )?));
    let mut contacts = [0u8; 12];
    contacts[6] = 1;
    let mut knob = KnobState::default();
    let mut sequence = 0u32;
    let mut optional = std::collections::VecDeque::new();
    loop {
        let next = wire.input.receive();
        tokio::pin!(next);
        loop {
            tokio::select! {
                command = commands.recv() => {
                    let command = command.ok_or(Error::State)?;
                    let cluster_event = matches!(command, Command::ShowCluster | Command::ClusterKeyframe);
                    let click = matches!(command, Command::Siri);
                    let media_release = matches!(command, Command::Media(_));
                    let payload = match command {
                        Command::Iap(data) => dict([("type",string("iAPSendMessage")),("params",dict([("data",Value::Data(data))]))]),
                        Command::AudioGain { .. } | Command::Standby(_) | Command::MicrophoneMute(_) | Command::MicrophoneSource(_) => return Err(Error::State),
                        Command::Touch {slot, down, x, y} => {
                            if slot > 1 { return Err(Error::Bounds); }
                            let i = slot as usize * 6; contacts[i+1] = u8::from(down);
                            contacts[i+2..i+4].copy_from_slice(&x.to_le_bytes()); contacts[i+4..i+6].copy_from_slice(&y.to_le_bytes());
                            touch_report(&contacts)
                        }
                        Command::MapZoom { zoom_in, center_x, center_y, radius } => {
                            if contacts[1] == 0 && contacts[7] == 0 {
                                pinch(&mut wire.output, &mut sequence, zoom_in, center_x, center_y, radius).await?;
                            }
                            continue;
                        }
                        Command::Knob(button, pressed) => { knob.set(button, pressed); knob.report(0) }
                        Command::Rotary(detents) => knob.report(detents),
                        Command::ReleaseInputs | Command::ReleaseTouches => {
                            if matches!(command, Command::ReleaseInputs) && knob.0 != 0 {
                                knob = KnobState::default();
                                send_event(&mut wire.output, &mut sequence, knob.report(0)).await?;
                            } contacts[1] = 0; contacts[7] = 0; touch_report(&contacts) }
                        Command::ReleaseAudio => dict([("type",string("changeModes")),("params",dict([("resources",Value::Array(vec![dict([("resourceID",number(2)),("transferType",number(2))])]))]))]),
                        Command::ShowCluster => dict([("type", string("showUI")), ("params", dict([("uuid", string(CLUSTER_DISPLAY)), ("url",string(CLUSTER_MAP))]))]),
                        Command::ClusterKeyframe => dict([("type",string("forceKeyFrame")), ("params", dict([("uuid", string(CLUSTER_DISPLAY))]))]),
                        Command::Keyframe => dict([("type", string("forceKeyFrame")), ("params", dict([("uuid", string(MAIN_DISPLAY))]))]),
                        Command::Night(value) => dict([("type", string("setNightMode")), ("params", dict([("nightMode", Value::Boolean(value))]))]),
                        Command::Siri => siri_button(true),
                        Command::SiriButton(pressed) => siri_button(pressed),
                        Command::Media(button) => media_report(button.report()),
                    };
                    let payloads = if click { vec![payload, siri_button(false)] } else if media_release {vec![payload,media_report(0)]} else { vec![payload] };
                    for payload in payloads {
                        send_event(&mut wire.output, &mut sequence, payload).await?;
                        if cluster_event {
                            if optional.len() == 16 {optional.pop_front();}
                            optional.push_back(sequence);
                        }
                    }
                }
                request = &mut next => { let request = request?; if !request.method.starts_with("RTSP/") && !request.method.starts_with("HTTP/") { wire.output.respond(&request, &[], "application/x-apple-binary-plist").await?; } else {
                        let cseq = request.headers.get("cseq").and_then(|s| s.parse::<u32>().ok());
                        let cluster_event = cseq.and_then(|n| optional.iter().position(|v| *v == n)).and_then(|i| optional.remove(i)).is_some();
                        if request.target != "200" && !cluster_event { eprintln!("CarPlay event response status: {:?}",request.target.parse::<u16>().ok()); return Err(Error::Rejected); }
                    } break; }
            }
        }
    }
}
fn ntp() -> u64 {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    ((now.as_secs() + 2_208_988_800) << 32) | (((now.subsec_nanos() as u64) << 32) / 1_000_000_000)
}
/// A monotonic host clock steered into the phone's NTP domain. Timing packets
/// and audio feedback must use the same clock, including after host wall changes.
struct SessionClock {
    origin: Instant,
    base: u64,
    adjustment: i128,
    synchronized: bool,
}
impl SessionClock {
    fn new() -> Self {
        Self {
            origin: Instant::now(),
            base: ntp(),
            adjustment: 0,
            synchronized: false,
        }
    }
    fn now(&self) -> u64 {
        let elapsed = self.origin.elapsed();
        let ticks = ((elapsed.as_secs() as i128) << 32)
            + ((elapsed.subsec_nanos() as i128) << 32) / 1_000_000_000;
        (self.base as i128 + ticks + self.adjustment) as u64
    }
    fn observe(&mut self, sent: u64, received: u64, remote_receive: u64, remote_send: u64) -> bool {
        let (t1, t2, t3, t4) = (
            sent as i128,
            remote_receive as i128,
            remote_send as i128,
            received as i128,
        );
        let delay = (t4 - t1) - (t3 - t2);
        if t3 < t2 || !(0..(1i128 << 32)).contains(&delay) {
            return false;
        }
        let correction = ((t2 - t1) + (t3 - t4)) / 2;
        let first = !self.synchronized;
        self.adjustment += if first || correction.abs() > (1i128 << 29) {
            correction
        } else {
            correction / 8
        };
        self.synchronized = true;
        if first {
            eprintln!("CarPlay timing synchronized");
        }
        true
    }
}
async fn timing(
    socket: UdpSocket,
    peer: SocketAddr,
    clock: Arc<std::sync::Mutex<SessionClock>>,
) -> Result<()> {
    socket.connect(peer).await?;
    let mut interval = tokio::time::interval(Duration::from_secs(1));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut pending = None;
    let mut buffer = [0; 64];
    loop {
        tokio::select! {
            _ = interval.tick() => {
                let mut packet = [0;32]; packet[..4].copy_from_slice(&[0x80,210,0,7]);
                let sent = clock.lock().unwrap().now();
                pending = Some(sent); packet[24..32].copy_from_slice(&sent.to_be_bytes()); socket.send(&packet).await?;
            }
            received = socket.recv(&mut buffer) => {
                if received? != 32 || buffer[0] != 0x80 || buffer[2..4] != [0,7] { continue; }
                let now = clock.lock().unwrap().now();
                match buffer[1] {
                    210 => { let mut response = [0;32]; response[..4].copy_from_slice(&[0x80,211,0,7]); response[8..16].copy_from_slice(&buffer[24..32]); response[16..24].copy_from_slice(&now.to_be_bytes()); response[24..32].copy_from_slice(&clock.lock().unwrap().now().to_be_bytes()); socket.send(&response).await?; }
                    211 => {
                        let echoed = u64::from_be_bytes(buffer[8..16].try_into().unwrap());
                        if pending != Some(echoed) { continue; }
                        pending = None;
                        let t2 = u64::from_be_bytes(buffer[16..24].try_into().unwrap());
                        let t3 = u64::from_be_bytes(buffer[24..32].try_into().unwrap());
                        clock.lock().unwrap().observe(echoed, now, t2, t3);
                    }
                    _ => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn iap_datastream_uses_livi_client_type_uuid_and_typed_seed_on_the_wire() {
        for (seed, expected) in [
            (Value::Integer(42u64.into()), "42"),
            (Value::Integer((-42i64).into()), "-42"),
            (Value::Real(42.0), "42"),
            (Value::Real(42.5), "42.5"),
            (Value::String("opaque-seed".into()), "opaque-seed"),
        ] {
            let request = dict([
                ("type", number(130)),
                (
                    "clientTypeUUID",
                    string(&super::super::handover::IAP_UUID.to_lowercase()),
                ),
                ("clientUUID", string("private-phone-identifier")),
                ("seed", seed),
            ]);
            let decoded = parse(&binary(&request).unwrap()).unwrap();
            assert_eq!(iap_request(&decoded).as_deref(), Some(expected));
            let shape = format!("{:?}", iap_shape(&decoded));
            assert!(shape.contains("clientTypeUUID"));
            assert!(!shape.contains("private-phone-identifier"));
            assert!(!shape.contains("opaque-seed"));
        }
        let wrong = dict([
            ("type", number(130)),
            ("uuid", string(super::super::handover::IAP_UUID)),
            ("seed", number(42)),
        ]);
        assert!(
            iap_request(wrong.as_dictionary().unwrap()).is_none(),
            "a display/device uuid is not a DataStream client type"
        );
    }

    #[test]
    fn iap_datastream_seed_bounds_and_shape_diagnostics_do_not_expose_values() {
        for seed in [
            Value::Real(f64::NAN),
            Value::Real(f64::INFINITY),
            Value::Real(1e21),
            string(""),
            string(&"s".repeat(129)),
            string("seed\nvalue"),
            Value::Data(vec![1, 2, 3]),
        ] {
            let request = dict([
                ("clientTypeUUID", string(super::super::handover::IAP_UUID)),
                ("seed", seed),
                ("private-key-identifier", string("secret-value")),
            ]);
            let fields = request.as_dictionary().unwrap();
            assert!(iap_request(fields).is_none());
            let shape = format!("{:?}", iap_shape(fields));
            assert!(!shape.contains("private-key-identifier"));
            assert!(!shape.contains("secret-value"));
        }
    }

    #[test]
    fn phone_duck_is_bounded_and_unduck_restores_unity() {
        let mut params = plist::Dictionary::new();
        params.insert("volume".into(), Value::Real(-20.0));
        params.insert("durationMs".into(), Value::Integer(9000.into()));
        let mut command = plist::Dictionary::new();
        command.insert("params".into(), Value::Dictionary(params));
        let duck = phone_duck(&command, false);
        assert!((duck.gain - 0.1).abs() < 0.000001);
        assert_eq!(duck.ramp_ms, 2000);
        assert_eq!(phone_duck(&command, true).gain, 1.0);
        assert_eq!(phone_duck(&plist::Dictionary::new(), false).gain, 1.0);
    }

    use super::*;
    #[test]
    fn main_screen_advertises_only_the_explicit_appearance_choices() {
        let mut config = display();
        for (ui, map, ui_value, map_value) in [
            (Appearance::Phone, Appearance::Phone, None, None),
            (Appearance::Phone, Appearance::Vehicle, None, None),
            (Appearance::Night, Appearance::Day, Some(1), Some(0)),
            (Appearance::Phone, Appearance::Night, None, Some(1)),
            (Appearance::Day, Appearance::Phone, Some(0), None),
        ] {
            config.appearance = DisplayAppearance { ui, map };
            let advertised = info(&config, "fixture", DeviceIdentity::Pairing, false, false);
            let screen = advertised.as_dictionary().unwrap()["displays"]
                .as_array()
                .unwrap()[0]
                .as_dictionary()
                .unwrap();
            for (mode, setting, expected) in [
                ("uiAppearanceMode", "uiAppearanceSetting", ui_value),
                ("mapAppearanceMode", "mapAppearanceSetting", map_value),
            ] {
                assert_eq!(
                    screen.get(mode).and_then(Value::as_unsigned_integer),
                    expected
                );
                assert_eq!(
                    screen.get(setting).and_then(Value::as_unsigned_integer),
                    expected.map(|_| 2)
                );
            }
        }
    }

    fn display() -> Display {
        Display {
            width: 1280,
            height: 720,
            width_mm: 200,
            height_mm: 112,
            fps: 30,
            right_hand_drive: false,
            appearance: DisplayAppearance::default(),
            view_insets: [0; 4],
            safe_insets: [0; 4],
        }
    }

    #[test]
    fn portrait_view_and_safe_area_use_encoded_origins_once() {
        let fitted = display().for_viewport(600.0, 680.0, 64.0);
        fitted.validate().unwrap();
        assert_eq!(fitted.view_insets, [323, 0, 323, 0]);
        assert_eq!(fitted.safe_insets, [0, 0, 0, 68]);
        let area = view_area(&fitted);
        let area = area.as_dictionary().unwrap();
        assert_eq!(area["widthPixels"].as_unsigned_integer(), Some(634));
        assert_eq!(area["heightPixels"].as_unsigned_integer(), Some(720));
        assert_eq!(area["originXPixels"].as_unsigned_integer(), Some(323));
        let safe = area["safeArea"].as_dictionary().unwrap();
        assert_eq!(safe["originXPixels"].as_unsigned_integer(), Some(323));
        assert_eq!(safe["heightPixels"].as_unsigned_integer(), Some(652));

        let mut manual = display();
        manual.view_insets = [10, 20, 12, 22];
        manual.safe_insets = [5, 6, 7, 8];
        let area = view_area(&manual);
        let safe = area.as_dictionary().unwrap()["safeArea"]
            .as_dictionary()
            .unwrap();
        assert_eq!(safe["originXPixels"].as_unsigned_integer(), Some(15));
        assert_eq!(safe["originYPixels"].as_unsigned_integer(), Some(26));
        assert_eq!(safe["widthPixels"].as_unsigned_integer(), Some(1246));
        assert_eq!(safe["heightPixels"].as_unsigned_integer(), Some(664));
    }

    #[test]
    fn resized_view_preserves_valid_manual_margins_without_panicking() {
        let mut manual = display();
        manual.safe_insets = [300, 50, 300, 80];
        for (width, height, overlay) in [
            (800.0, 498.0, 48.0),
            (600.0, 680.0, 64.0),
            (1.0, 1000.0, 999.0),
            (1000.0, 1.0, 1.0),
        ] {
            let fitted = manual.for_viewport(width, height, overlay);
            fitted.validate().unwrap();
            assert!(fitted.safe_insets[3] >= 80);
            assert_eq!(fitted.safe_insets[0], 300);
            assert_eq!(fitted.safe_insets[2], 300);
        }
        for view in [[1280, 0, 0, 0], [0, 0, 0, 720]] {
            manual.view_insets = view;
            assert!(manual.validate().is_err());
        }
    }
    #[cfg(feature = "linux-audio")]
    #[test]
    fn feedback_before_audio_setup_is_an_empty_acknowledgement() {
        assert!(audio_feedback(Vec::new()).unwrap().is_empty());
        let body = audio_feedback(vec![dict([
            ("type", number(100)),
            ("sampleRate", number(48000)),
        ])])
        .unwrap();
        let fields = parse(&body).unwrap();
        assert_eq!(fields["streams"].as_array().unwrap().len(), 1);
    }

    #[cfg(feature = "linux-audio")]
    #[test]
    fn audio_teardown_accepts_type_without_connection_and_rejects_empty_selector() {
        let by_type = dict([("type", number(102))]);
        assert_eq!(
            teardown_selector(by_type.as_dictionary().unwrap()).unwrap(),
            (Some(102), None)
        );
        let both = dict([
            ("type", number(100)),
            ("streamConnectionID", Value::Integer((-1i64).into())),
        ]);
        assert_eq!(
            teardown_selector(both.as_dictionary().unwrap()).unwrap(),
            (Some(100), Some(u64::MAX))
        );
        assert_eq!(teardown_selector(&Dictionary::new()), Err(Error::Malformed));
        let bad = dict([("type", string("102"))]);
        assert_eq!(
            teardown_selector(bad.as_dictionary().unwrap()),
            Err(Error::Malformed)
        );
    }

    #[tokio::test(start_paused = true)]
    async fn audio_clock_uses_phone_domain_and_advances_monotonically() {
        let mut clock = SessionClock::new();
        clock.base = 1000u64 << 32;
        let sent = clock.now();
        tokio::time::advance(Duration::from_millis(20)).await;
        let received = clock.now();
        let remote = (50u64 << 32) + (1u64 << 32) / 100;
        assert!(clock.observe(sent, received, remote, remote));
        assert!(clock.synchronized);
        let corrected = clock.now();
        assert!(corrected.abs_diff((50u64 << 32) + (1u64 << 32) / 50) <= 2);
        let adjustment = clock.adjustment;
        assert!(!clock.observe(sent, received, remote + 1, remote));
        assert_eq!(clock.adjustment, adjustment);
        tokio::time::advance(Duration::from_secs(2)).await;
        assert_eq!(clock.now().wrapping_sub(corrected), 2u64 << 32);
    }

    #[test]
    fn siri_button_edges_use_dedicated_button_actions() {
        for (pressed, expected) in [(true, 2), (false, 3)] {
            let fields = parse(&binary(&siri_button(pressed)).unwrap()).unwrap();
            assert_eq!(fields["type"].as_string(), Some("requestSiri"));
            assert_eq!(
                uint(fields["params"].as_dictionary().unwrap(), "siriAction").unwrap(),
                expected
            );
        }
    }

    #[test]
    fn initial_resources_use_take_with_permissive_constraints() {
        let capabilities = info(&display(), "fixture", DeviceIdentity::Pairing, true, false);
        let modes = capabilities.as_dictionary().unwrap()["modes"]
            .as_dictionary()
            .unwrap();
        let resources = modes["resources"].as_array().unwrap();
        assert_eq!(resources.len(), 2);
        for (resource, id) in resources.iter().zip([1, 2]) {
            let resource = resource.as_dictionary().unwrap();
            assert_eq!(resource.len(), 6);
            assert_eq!(uint(resource, "resourceID").unwrap(), id);
            assert_eq!(uint(resource, "transferType").unwrap(), 1);
            for key in [
                "transferPriority",
                "takeConstraint",
                "borrowConstraint",
                "unborrowConstraint",
            ] {
                assert_eq!(uint(resource, key).unwrap(), 100, "{key}");
            }
        }
    }

    #[test]
    fn output_capabilities_advertise_only_implemented_formats() {
        let identity = Identity::generate("fixture".into()).unwrap();
        let disabled = info(
            &display(),
            &identity.identifier,
            DeviceIdentity::Pairing,
            false,
            false,
        );
        assert!(
            !disabled
                .as_dictionary()
                .unwrap()
                .contains_key("audioFormats")
        );
        let enabled = info(
            &display(),
            &identity.identifier,
            DeviceIdentity::Pairing,
            true,
            false,
        );
        let fields = enabled.as_dictionary().unwrap();
        let formats = fields["audioFormats"].as_array().unwrap();
        assert_eq!(formats.len(), 9);
        for format in formats {
            let format = format.as_dictionary().unwrap();
            assert!(!format.contains_key("audioInputFormats"));
            let mask = uint(format, "audioOutputFormats").unwrap();
            for bit in 0..64 {
                let value = 1u64 << bit;
                if mask & value != 0 {
                    let selected = super::super::airplay::AudioFormat::selected(value).unwrap();
                    if selected.codec == super::super::airplay::AudioCodec::Opus {
                        assert_eq!(selected.channels, 1);
                        assert_eq!(selected.clock_rate(), 48000);
                        assert_ne!(
                            format.get("audioType").and_then(Value::as_string),
                            Some("media")
                        );
                        assert_ne!(
                            format.get("audioType").and_then(Value::as_string),
                            Some("compatibility")
                        );
                    }
                }
            }
        }
        let latencies = fields["audioLatencies"].as_array().unwrap();
        assert!(latencies.iter().any(|value| {
            let value = value.as_dictionary().unwrap();
            uint(value, "type").unwrap() == 102
                && value.get("audioType").and_then(Value::as_string) == Some("default")
        }));
    }

    #[test]
    fn capture_capability_advertises_only_supported_mono_pcm_and_opus() {
        let identity = Identity::generate("fixture".into()).unwrap();
        let enabled = info(
            &display(),
            &identity.identifier,
            DeviceIdentity::Pairing,
            true,
            true,
        );
        let formats = enabled.as_dictionary().unwrap()["audioFormats"]
            .as_array()
            .unwrap();
        let mut inputs = 0;
        for value in formats {
            let format = value.as_dictionary().unwrap();
            if format.contains_key("audioInputFormats") {
                inputs += 1;
                assert_eq!(uint(format, "type").unwrap(), 100);
                let mask = uint(format, "audioInputFormats").unwrap();
                assert_eq!(
                    mask,
                    if format.get("audioType").and_then(Value::as_string) == Some("compatibility") {
                        0x10
                    } else {
                        0x7000_0010
                    }
                );
                for bit in 0..64 {
                    if mask & (1u64 << bit) != 0 {
                        let selected =
                            super::super::airplay::AudioFormat::selected(1u64 << bit).unwrap();
                        assert_eq!(selected.channels, 1);
                        assert!(
                            selected.codec == super::super::airplay::AudioCodec::Opus
                                || selected.sample_rate == 16000
                        );
                    }
                }
            }
        }
        assert_eq!(inputs, 4);
    }

    #[test]
    fn command_diagnostics_expose_only_fixed_bounded_labels() {
        let mut flags = 0u16;
        for value in [
            "disableBluetooth",
            "iAPSendMessage",
            "setUpStreams",
            "tearDownStreams",
            "modesChanged",
            "duckAudio",
            "unduckAudio",
            "requestUI",
            "private-identifier-or-unknown-command",
        ] {
            let (flag, label) = command_label(Some(value));
            assert_eq!(flags & flag, 0);
            flags |= flag;
            assert!(label.len() <= 16);
            if value.starts_with("private-") {
                assert_eq!(label, "other");
            }
        }
        assert_eq!(flags.count_ones(), 9);
        assert_eq!(command_label(None), command_label(Some("anything else")));
    }

    #[tokio::test]
    async fn setup_before_pairing_is_rejected_without_mfi_or_media() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let mut phone = TcpStream::connect(listener.local_addr().unwrap())
            .await
            .unwrap();
        let (socket, _) = listener.accept().await.unwrap();
        let (video, view) = watch::channel(None);
        let (_commands, commands_rx) = mpsc::channel(2);
        let receiver = Receiver {
            information: watch::channel(SessionInfo::default()).0,
            pairing_directory: None,
            audio: None,
            display: display(),
            identity: Arc::new(Identity::generate("fixture".into()).unwrap()),
            device_identity: DeviceIdentity::Pairing,
            peers: Arc::new(Mutex::new(Peers::default())),
            link: LinkClient::new(crate::link::LinkConfig::default()).unwrap(),
        };
        let task = tokio::spawn(async move { receiver.run(socket, 1, video, commands_rx).await });
        phone
            .write_all(b"SETUP /session RTSP/1.0\r\nCSeq: 1\r\nContent-Length: 0\r\n\r\n")
            .await
            .unwrap();
        assert_eq!(task.await.unwrap(), Err(Error::Unsupported));
        assert!(view.borrow().is_none());
        assert_eq!(phone.read(&mut [0; 1]).await.unwrap(), 0);
    }

    #[test]
    fn wireless_info_uses_controller_identity_without_replacing_pairing_keys() {
        let identity = Identity::generate("persistent-pairing-identity".into()).unwrap();
        let key = identity.public_key().unwrap();
        let wired = DeviceIdentity::Pairing.identifier(&identity).unwrap();
        let controller = DeviceIdentity::Bluetooth([2, 0, 0, 0, 0, 7]);
        let wireless = controller.identifier(&identity).unwrap();
        assert_eq!(wired, "persistent-pairing-identity");
        assert_eq!(wireless, "02:00:00:00:00:07");
        let capabilities = info(&display(), &wireless, controller, false, false);
        assert_eq!(
            capabilities.as_dictionary().unwrap()["deviceID"].as_string(),
            Some(wireless.as_str())
        );
        let bluetooth = capabilities.as_dictionary().unwrap()["bluetoothIDs"]
            .as_array()
            .unwrap();
        assert_eq!(bluetooth.len(), 1);
        assert_eq!(bluetooth[0].as_string(), Some(wireless.as_str()));
        // Even MAC-shaped pairing identifiers must not invent a wired radio.
        for pairing in [wired.as_str(), wireless.as_str()] {
            let capabilities = info(&display(), pairing, DeviceIdentity::Pairing, true, false);
            assert!(
                !capabilities
                    .as_dictionary()
                    .unwrap()
                    .contains_key("bluetoothIDs")
            );
        }
        assert_eq!(identity.identifier, wired);
        assert_eq!(identity.public_key().unwrap(), key);
        assert!(
            DeviceIdentity::Bluetooth([0; 6])
                .identifier(&identity)
                .is_err()
        );
    }
    #[tokio::test]
    async fn interleaved_touch_does_not_cancel_partial_event_ciphertext() {
        timeout(Duration::from_secs(2), async {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let secret = vec![7; 32];
            let peer = "127.0.0.1:9".parse().unwrap();
            let (commands, commands_rx) = mpsc::channel(4);
            let task = tokio::spawn(event_channel(
                listener,
                peer,
                secret.clone(),
                commands_rx,
                None,
            ));
            let mut phone = TcpStream::connect(address).await.unwrap();
            let mut sender = ControlCipher::new(
                pairing::derive_key(&secret, "Events-Salt", "Events-Read-Encryption-Key").unwrap(),
            );
            let mut receiver = ControlCipher::new(
                pairing::derive_key(&secret, "Events-Salt", "Events-Write-Encryption-Key").unwrap(),
            );
            let request = sender
                .encrypt(b"POST /command RTSP/1.0\r\nCSeq: 3\r\n\r\n")
                .unwrap();
            phone.write_all(&request[..4]).await.unwrap();
            commands
                .send(Command::Touch {
                    slot: 1,
                    down: true,
                    x: 300,
                    y: 400,
                })
                .await
                .unwrap();
            let mut header = [0; 2];
            phone.read_exact(&mut header).await.unwrap();
            let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
            frame[..2].copy_from_slice(&header);
            phone.read_exact(&mut frame[2..]).await.unwrap();
            let plain = receiver.decrypt(&frame).unwrap();
            assert!(plain.starts_with(b"POST /command"));
            phone.write_all(&request[4..]).await.unwrap();
            phone.read_exact(&mut header).await.unwrap();
            let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
            frame[..2].copy_from_slice(&header);
            phone.read_exact(&mut frame[2..]).await.unwrap();
            assert!(
                receiver
                    .decrypt(&frame)
                    .unwrap()
                    .starts_with(b"RTSP/1.0 200 OK")
            );
            let response = sender
                .encrypt(b"RTSP/1.0 200 OK\r\nCSeq: 1\r\n\r\n")
                .unwrap();
            phone.write_all(&response).await.unwrap();
            commands.send(Command::ReleaseTouches).await.unwrap();
            phone.read_exact(&mut header).await.unwrap();
            let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
            frame[..2].copy_from_slice(&header);
            phone.read_exact(&mut frame[2..]).await.unwrap();
            assert!(
                receiver
                    .decrypt(&frame)
                    .unwrap()
                    .starts_with(b"POST /command")
            );
            task.abort();
            let _ = task.await;
        })
        .await
        .unwrap();
    }
    #[tokio::test]
    async fn screen_requires_authenticated_payload_before_native_publication() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let (video, mut video_rx) = watch::channel(None);
        let (events, _) = mpsc::channel(2);
        let task = tokio::spawn(screen(
            listener,
            "127.0.0.1:1".parse().unwrap(),
            [8; 32],
            ScreenTarget::Main {
                display: display(),
                session: 5,
                video,
                show_cluster: false,
            },
            events,
        ));
        let mut phone = TcpStream::connect(address).await.unwrap();
        let config = [1, 66, 0, 30, 255, 225, 0, 2, 0x67, 1, 1, 0, 2, 0x68, 1];
        let mut header = [0u8; 128];
        header[..4].copy_from_slice(&(config.len() as u32).to_le_bytes());
        header[4] = 1;
        phone.write_all(&header).await.unwrap();
        phone.write_all(&config).await.unwrap();
        let stream = video_rx
            .wait_for(|v| v.is_some())
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .stream
            .clone();
        let (host, mut viewer) = tokio::net::UnixStream::pair().unwrap();
        let media = tokio::spawn(async move { stream.send_to(host).await });
        let mut prefix = vec![0; 24 + 24 + 24 + config.len()];
        viewer.read_exact(&mut prefix).await.unwrap();
        header[4] = 0;
        header[..4].copy_from_slice(&22u32.to_le_bytes());
        let mut bad = pairing::seal(&[8; 32], &[0; 12], &header, &[0, 0, 0, 2, 0x65, 1]).unwrap();
        *bad.last_mut().unwrap() ^= 1;
        phone.write_all(&header).await.unwrap();
        phone.write_all(&bad).await.unwrap();
        assert_eq!(task.await.unwrap(), Err(Error::Rejected));
        assert!(
            timeout(Duration::from_millis(20), viewer.read(&mut [0; 1]))
                .await
                .is_err()
        );
        media.abort();
        let _ = media.await;
    }

    async fn screen_packet(phone: &mut tokio::io::DuplexStream, kind: u8, body: &[u8]) {
        let mut header = [0u8; 128];
        header[..4].copy_from_slice(&(body.len() as u32).to_le_bytes());
        header[4] = kind;
        phone.write_all(&header).await.unwrap();
        phone.write_all(body).await.unwrap();
        tokio::task::yield_now().await;
    }

    #[test]
    fn alt_screen_teardown_targets_current_cluster_only() {
        for (kind, id, expected) in [
            (Some(111), None, Some(true)),
            (Some(111), Some(18), Some(true)),
            (None, Some(18), Some(true)),
            (Some(111), Some(17), Some(false)),
            (Some(110), Some(17), None),
            (Some(101), Some(18), None),
            (None, Some(17), None),
        ] {
            let mut fields = Dictionary::new();
            if let Some(kind) = kind {
                fields.insert("type".into(), number(kind));
            }
            if let Some(id) = id {
                fields.insert("streamConnectionID".into(), number(id));
            }
            assert_eq!(cluster_teardown(&fields, Some(18)).unwrap(), expected);
        }
    }

    #[tokio::test]
    async fn cluster_delivers_only_its_authenticated_screen_with_replay_and_eof() {
        use tokio::net::UnixStream;
        let path =
            std::env::temp_dir().join(format!("argo-alt-fixture-{}.sock", std::process::id()));
        let feed = crate::cluster_video::Feed::bind(&path).unwrap();
        let (host, mut phone) = tokio::io::duplex(4096);
        let (events, _rx) = mpsc::channel(8);
        let task = tokio::spawn(receive_screen_target(
            host,
            [9; 32],
            ScreenTarget::Cluster(feed.writer.clone()),
            events,
        ));
        let config = [1, 66, 0, 30, 255, 225, 0, 2, 0x67, 2, 1, 0, 2, 0x68, 3];
        screen_packet(&mut phone, 1, &config).await;
        let au = [0, 0, 0, 2, 0x65, 89];
        let mut header = [0; 128];
        header[..4].copy_from_slice(&22u32.to_le_bytes());
        let sealed = pairing::seal(&[9; 32], &[0; 12], &header, &au).unwrap();
        screen_packet(&mut phone, 0, &sealed).await;
        let expected = [
            0, 0, 0, 1, 0x67, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 89,
        ];
        for _ in 0..2 {
            let mut viewer = UnixStream::connect(&path).await.unwrap();
            let mut bytes = [0; 18];
            timeout(Duration::from_secs(2), viewer.read_exact(&mut bytes))
                .await
                .unwrap()
                .unwrap();
            assert_eq!(bytes, expected);
        }
        let mut viewer = UnixStream::connect(&path).await.unwrap();
        let mut preload = [0; 18];
        viewer.read_exact(&mut preload).await.unwrap();
        feed.writer.reset();
        assert_eq!(viewer.read(&mut [0; 1]).await.unwrap(), 0);
        drop(phone);
        assert!(task.await.unwrap().is_err());
    }

    #[tokio::test(start_paused = true)]
    async fn screen_startup_traffic_cannot_extend_the_first_picture_deadline() {
        let config = [1, 66, 0, 30, 255, 225, 0, 2, 0x67, 1, 1, 0, 2, 0x68, 1];
        for traffic in 0..3 {
            let (host, mut phone) = tokio::io::duplex(4096);
            let (video, view) = watch::channel(None);
            let (events, _events_rx) = mpsc::channel(16);
            let task = tokio::spawn(receive_screen(host, [8; 32], display(), 5, video, events));
            if traffic != 0 {
                screen_packet(&mut phone, 1, &config).await;
            } else {
                screen_packet(&mut phone, 1, &[]).await;
            }
            for counter in 0u64..5 {
                tokio::time::advance(Duration::from_secs(5)).await;
                match traffic {
                    0 => screen_packet(&mut phone, 2, &[]).await,
                    1 => screen_packet(&mut phone, 1, &config).await,
                    _ => {
                        let mut header = [0; 128];
                        header[..4].copy_from_slice(&22u32.to_le_bytes());
                        let mut nonce = [0; 12];
                        nonce[4..].copy_from_slice(&counter.to_le_bytes());
                        let delta =
                            pairing::seal(&[8; 32], &nonce, &header, &[0, 0, 0, 2, 0x41, 1])
                                .unwrap();
                        screen_packet(&mut phone, 0, &delta).await;
                    }
                }
                assert!(!task.is_finished());
                assert!(
                    view.borrow()
                        .as_ref()
                        .is_none_or(|v| !*v.first_frame.borrow())
                );
            }
            tokio::time::advance(Duration::from_secs(4)).await;
            // A partial body just before expiry must also keep the absolute
            // deadline, rather than acquiring a fresh three-second read budget.
            let mut header = [0; 128];
            header[..4].copy_from_slice(&(config.len() as u32).to_le_bytes());
            header[4] = 1;
            phone.write_all(&header).await.unwrap();
            phone.write_all(&config[..1]).await.unwrap();
            tokio::task::yield_now().await;
            tokio::time::advance(Duration::from_secs(2)).await;
            assert_eq!(task.await.unwrap(), Err(Error::Timeout));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_usable_keyframe_finishes_the_startup_deadline() {
        let (host, mut phone) = tokio::io::duplex(4096);
        let (video, mut view) = watch::channel(None);
        let (events, _events_rx) = mpsc::channel(16);
        let task = tokio::spawn(receive_screen(host, [8; 32], display(), 5, video, events));
        let config = [1, 66, 0, 30, 255, 225, 0, 2, 0x67, 1, 1, 0, 2, 0x68, 1];
        screen_packet(&mut phone, 1, &config).await;
        let mut first = view
            .wait_for(|v| v.is_some())
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .first_frame
            .clone();
        for _ in 0..5 {
            tokio::time::advance(Duration::from_secs(5)).await;
            screen_packet(&mut phone, 2, &[]).await;
        }
        let mut header = [0; 128];
        header[..4].copy_from_slice(&22u32.to_le_bytes());
        let frame = pairing::seal(&[8; 32], &[0; 12], &header, &[0, 0, 0, 2, 0x65, 1]).unwrap();
        screen_packet(&mut phone, 0, &frame).await;
        first.wait_for(|ready| *ready).await.unwrap();
        for _ in 0..4 {
            tokio::time::advance(Duration::from_secs(5)).await;
            screen_packet(&mut phone, 2, &[]).await;
            assert!(!task.is_finished());
        }
        task.abort();
        let _ = task.await;
    }

    #[tokio::test]
    async fn encrypted_events_release_media_buttons_and_audio_without_take_constraints() {
        timeout(Duration::from_secs(3), async {
            let advertised = info(&display(), "fixture", DeviceIdentity::Pairing, false, false);
            let devices = advertised.as_dictionary().unwrap()["hidDevices"]
                .as_array()
                .unwrap();
            let media = devices
                .iter()
                .find(|d| d.as_dictionary().unwrap()["uuid"].as_string() == Some(MEDIA))
                .unwrap()
                .as_dictionary()
                .unwrap();
            assert_eq!(
                media["hidDescriptor"].as_data().unwrap(),
                media_descriptor()
            );
            let descriptor = media["hidDescriptor"].as_data().unwrap();
            assert!(descriptor.windows(2).any(|w| w == [0x25, 6]));
            assert!(descriptor.windows(3).any(|w| w == [0x0a, 0x9e, 0x02]));
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let secret = vec![7; 32];
            let (commands, commands_rx) = mpsc::channel(8);
            let (information, mut state) = watch::channel(SessionInfo::default());
            let task = tokio::spawn(event_channel(
                listener,
                "127.0.0.1:9".parse().unwrap(),
                secret.clone(),
                commands_rx,
                Some(information),
            ));
            let mut phone = TcpStream::connect(address).await.unwrap();
            state.wait_for(|s| s.media_commands).await.unwrap();
            let mut receiver = ControlCipher::new(
                pairing::derive_key(&secret, "Events-Salt", "Events-Write-Encryption-Key").unwrap(),
            );
            for (button, report) in [
                (MediaButton::Play, 1),
                (MediaButton::Pause, 2),
                (MediaButton::PlayPause, 3),
                (MediaButton::Next, 4),
                (MediaButton::Previous, 5),
                (MediaButton::NavigationGuidance, 6),
            ] {
                commands.send(Command::Media(button)).await.unwrap();
                for expected in [report, 0] {
                    let mut header = [0; 2];
                    phone.read_exact(&mut header).await.unwrap();
                    let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
                    frame[..2].copy_from_slice(&header);
                    phone.read_exact(&mut frame[2..]).await.unwrap();
                    let plain = receiver.decrypt(&frame).unwrap();
                    let boundary = plain.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                    let payload = parse(&plain[boundary..]).unwrap();
                    assert_eq!(payload["uuid"].as_string(), Some(MEDIA));
                    assert_eq!(payload["hidReport"].as_data(), Some([expected].as_slice()));
                }
            }
            for (command, expected) in [
                (Command::Knob(KnobButton::Select, true), [1, 0, 0, 0]),
                (Command::Knob(KnobButton::Left, true), [1, 129, 0, 0]),
                (Command::Rotary(-2), [1, 129, 0, 254]),
                (Command::Knob(KnobButton::Select, false), [0, 129, 0, 0]),
                (Command::Knob(KnobButton::Left, false), [0, 0, 0, 0]),
            ] {
                commands.send(command).await.unwrap();
                let mut header = [0; 2];
                phone.read_exact(&mut header).await.unwrap();
                let mut packet = vec![0; u16::from_le_bytes(header) as usize + 18];
                packet[..2].copy_from_slice(&header);
                phone.read_exact(&mut packet[2..]).await.unwrap();
                let plain = receiver.decrypt(&packet).unwrap();
                let boundary = plain.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                let payload = parse(&plain[boundary..]).unwrap();
                assert_eq!(payload["uuid"].as_string(), Some(KNOB));
                assert_eq!(payload["hidReport"].as_data(), Some(expected.as_slice()));
            }
            for zoom_in in [true, false] {
                commands
                    .send(Command::MapZoom {
                        zoom_in,
                        center_x: 400,
                        center_y: 240,
                        radius: 120,
                    })
                    .await
                    .unwrap();
                let mut distances = Vec::new();
                for frame in 0..6 {
                    let mut size = [0; 2];
                    phone.read_exact(&mut size).await.unwrap();
                    let mut packet = vec![0; u16::from_le_bytes(size) as usize + 18];
                    packet[..2].copy_from_slice(&size);
                    phone.read_exact(&mut packet[2..]).await.unwrap();
                    let plain = receiver.decrypt(&packet).unwrap();
                    let boundary = plain.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                    let event = parse(&plain[boundary..]).unwrap();
                    assert_eq!(event["uuid"].as_string(), Some(TOUCH));
                    let report = event["hidReport"].as_data().unwrap();
                    assert_eq!(report.len(), 12);
                    assert_eq!((report[0], report[6]), (0, 1));
                    assert_eq!(
                        (report[1], report[7]),
                        (u8::from(frame < 5), u8::from(frame < 5))
                    );
                    let coordinate = |i| u16::from_le_bytes([report[i], report[i + 1]]);
                    assert_eq!((coordinate(4), coordinate(10)), (240, 240));
                    assert_eq!(coordinate(2) + coordinate(8), 800);
                    distances.push(coordinate(8) - coordinate(2));
                }
                assert_eq!(distances[4], distances[5]);
                assert!(distances[..5].windows(2).all(|w| if zoom_in {
                    w[0] < w[1]
                } else {
                    w[0] > w[1]
                }));
            }
            for night in [true, false] {
                commands.send(Command::Night(night)).await.unwrap();
                let mut header = [0; 2];
                phone.read_exact(&mut header).await.unwrap();
                let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
                frame[..2].copy_from_slice(&header);
                phone.read_exact(&mut frame[2..]).await.unwrap();
                let plain = receiver.decrypt(&frame).unwrap();
                let boundary = plain.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                let event = parse(&plain[boundary..]).unwrap();
                assert_eq!(event["type"].as_string(), Some("setNightMode"));
                assert_eq!(
                    event["params"].as_dictionary().unwrap()["nightMode"].as_boolean(),
                    Some(night)
                );
            }
            commands.send(Command::ReleaseAudio).await.unwrap();
            let mut header = [0; 2];
            phone.read_exact(&mut header).await.unwrap();
            let mut frame = vec![0; u16::from_le_bytes(header) as usize + 18];
            frame[..2].copy_from_slice(&header);
            phone.read_exact(&mut frame[2..]).await.unwrap();
            let plain = receiver.decrypt(&frame).unwrap();
            let boundary = plain.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
            let payload = parse(&plain[boundary..]).unwrap();
            assert_eq!(payload["type"].as_string(), Some("changeModes"));
            let params = payload["params"].as_dictionary().unwrap();
            assert_eq!(params.len(), 1);
            let resources = params["resources"].as_array().unwrap();
            assert_eq!(resources.len(), 1);
            let resource = resources[0].as_dictionary().unwrap();
            assert_eq!(resource.len(), 2);
            assert_eq!(uint(resource, "resourceID").unwrap(), 2);
            assert_eq!(uint(resource, "transferType").unwrap(), 2);
            drop(phone);
            let _ = task.await;
            assert!(!state.borrow().media_commands);
        })
        .await
        .unwrap();
    }
}
