//! Independently implemented bounded wire reader. Public field references and
//! replacement semantics are recorded in tool/projection/README.md.
use crate::ipc::{DecodeError, Message, PayloadWriter};

pub mod navigation;

pub const CHANNEL: u8 = 10;
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Metadata {
    pub media_received: bool,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub artwork: Option<std::sync::Arc<crate::artwork::Image>>,
    pub playback: u8,
    pub application: Option<String>,
    pub position_ms: Option<u64>,
    pub duration_ms: Option<u64>,
    pub playlist: Option<String>,
    pub shuffle: Option<bool>,
    pub repeat: Option<bool>,
    pub repeat_one: Option<bool>,
    /// Raw signed AA rating. The protocol does not specify a star scale.
    pub rating: Option<i32>,
    /// Negotiated AA input keys in IPC capability-mask order.
    pub media_commands: u16,
    pub device_name: Option<String>,
    pub manufacturer: Option<String>,
    pub model: Option<String>,
    pub battery: Option<u8>,
    pub critical: Option<bool>,
    pub navigation: navigation::Navigation,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Snapshot {
    pub data: Metadata,
    pub revision: u32,
    pub updated_at_ms: u64,
    last_diagnostic_ms: u64,
}
pub enum Update {
    Track {
        title: Option<String>,
        artist: Option<String>,
        album: Option<String>,
        artwork: Option<Vec<u8>>,
        duration_ms: Option<u64>,
        playlist: Option<String>,
        rating: Option<i32>,
    },
    Playback {
        state: Option<u8>,
        application: Option<String>,
        position_ms: Option<u64>,
        shuffle: Option<bool>,
        repeat: Option<bool>,
        repeat_one: Option<bool>,
    },
    Phone {
        name: Option<String>,
        manufacturer: Option<String>,
    },
    Battery {
        level: Option<u8>,
        critical: Option<bool>,
    },
    MediaCommands(u16),
    Navigation(navigation::Event),
}
impl Snapshot {
    pub fn apply(&mut self, update: Update) -> bool {
        let before = self.data.clone();
        let d = &mut self.data;
        match update {
            Update::Track {
                title,
                artist,
                album,
                artwork,
                duration_ms,
                playlist,
                rating,
            } => {
                // A track message replaces all descriptive fields. Artwork-only
                // refreshes with identical text do not reset the position.
                if (d.title.as_ref(), d.artist.as_ref(), d.album.as_ref())
                    != (title.as_ref(), artist.as_ref(), album.as_ref())
                {
                    d.position_ms = None;
                    d.duration_ms = None;
                }
                d.title = title;
                d.artist = artist;
                d.album = album;
                d.duration_ms = duration_ms;
                d.playlist = playlist;
                d.rating = rating;
                d.artwork = artwork.and_then(|bytes| {
                    if let Some(old) = &d.artwork
                        && old.matches(&bytes)
                    {
                        return Some(old.clone());
                    }
                    match crate::artwork::store(bytes) {
                        Ok(image) => Some(image),
                        Err(e) => {
                            crate::daemon_log!(Debug, "artwork", "AA artwork unavailable: {e}");
                            None
                        }
                    }
                });
                d.media_received = true;
            }
            Update::Playback {
                state,
                application,
                position_ms,
                shuffle,
                repeat,
                repeat_one,
            } => {
                // Independent status patch. A changed application cannot retain
                // the old application's track while awaiting new metadata.
                if let Some(app) = application {
                    if d.application.as_ref().is_some_and(|old| old != &app) {
                        d.title = None;
                        d.artist = None;
                        d.album = None;
                        d.artwork = None;
                        d.position_ms = None;
                        d.duration_ms = None;
                        d.playlist = None;
                        d.rating = None;
                        d.shuffle = None;
                        d.repeat = None;
                        d.repeat_one = None;
                    }
                    d.application = Some(app);
                }
                if let Some(state) = state {
                    d.playback = state;
                }
                if let Some(position) = position_ms {
                    d.position_ms = Some(position);
                }
                if let Some(shuffle) = shuffle {
                    d.shuffle = Some(shuffle);
                }
                if let Some(repeat) = repeat {
                    d.repeat = Some(repeat);
                }
                if let Some(repeat_one) = repeat_one {
                    d.repeat_one = Some(repeat_one);
                }
                d.media_received = true;
            }
            Update::Phone { name, manufacturer } => {
                d.device_name = name;
                d.manufacturer = manufacturer;
            }
            Update::Battery { level, critical } => {
                // Notification fields are independent; omission is not zero/false.
                if let Some(level) = level {
                    d.battery = Some(level);
                }
                if let Some(critical) = critical {
                    d.critical = Some(critical);
                }
            }
            Update::MediaCommands(commands) => d.media_commands = commands,
            Update::Navigation(event) => d.navigation.apply(event),
        }
        if self.data == before {
            return false;
        }
        self.revision = self.revision.saturating_add(1);
        self.updated_at_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        if self.updated_at_ms.saturating_sub(self.last_diagnostic_ms) >= 3000 {
            self.last_diagnostic_ms = self.updated_at_ms;
            crate::daemon_log!(
                Debug,
                "metadata",
                "session metadata changed revision={}",
                self.revision
            );
        }
        true
    }
    pub fn message(&self, session: &str, device: &str) -> Result<Message, DecodeError> {
        let mut w = PayloadWriter::default();
        w.string(session)?;
        w.string(device)?;
        w.u32(self.revision);
        w.u64(self.updated_at_ms);
        let d = &self.data;
        w.u8(u8::from(d.media_received));
        for s in [&d.title, &d.artist, &d.album] {
            optional_string(&mut w, s)?;
        }
        w.u8(d.playback);
        optional_string(&mut w, &d.application)?;
        for value in [d.position_ms, d.duration_ms] {
            w.u8(u8::from(value.is_some()));
            if let Some(value) = value {
                w.u64(value);
            }
        }
        for s in [&d.device_name, &d.manufacturer, &d.model] {
            optional_string(&mut w, s)?;
        }
        w.u8(d.battery.unwrap_or(255));
        w.u8(match d.critical {
            None => 0,
            Some(false) => 1,
            Some(true) => 2,
        });
        optional_string(&mut w, &d.artwork.as_ref().map(|a| a.path()))?;
        // IPC v8 extension: playlist, independent reported modes, raw rating,
        // and capabilities of the negotiated AA input channel.
        optional_string(&mut w, &d.playlist)?;
        for value in [d.shuffle, d.repeat, d.repeat_one] {
            w.u8(match value {
                None => 0,
                Some(false) => 1,
                Some(true) => 2,
            });
        }
        w.u8(u8::from(d.rating.is_some()));
        if let Some(rating) = d.rating {
            w.u32(rating as u32);
        }
        w.u16(d.media_commands);
        d.navigation.write(&mut w)?;
        Ok(Message {
            kind: 11,
            payload: w.finish(),
        })
    }
}
fn optional_string(w: &mut PayloadWriter, value: &Option<String>) -> Result<(), DecodeError> {
    w.u8(u8::from(value.is_some()));
    if let Some(value) = value {
        w.string(value)?;
    }
    Ok(())
}
#[derive(Clone, Copy)]
enum Value<'a> {
    Number(u64),
    Bytes(&'a [u8]),
    Other,
}
fn varint(input: &mut &[u8]) -> Result<u64, String> {
    let mut value = 0;
    for shift in (0..70).step_by(7) {
        let (&b, rest) = input.split_first().ok_or("truncated field")?;
        *input = rest;
        if shift == 63 && b > 1 {
            return Err("integer overflow".into());
        }
        value |= u64::from(b & 127) << shift;
        if b < 128 {
            return Ok(value);
        }
    }
    Err("integer overflow".into())
}
type Fields<'a> = std::collections::BTreeMap<u32, Value<'a>>;

fn fields<'a>(input: &'a [u8], first_repeated: &[u32]) -> Result<Fields<'a>, String> {
    if input.len() > 4 * 1024 * 1024 {
        return Err("metadata size limit".into());
    }
    let mut result = Fields::new();
    visit_fields(input, |key, value| {
        if first_repeated.contains(&key) {
            result.entry(key).or_insert(value);
        } else {
            result.insert(key, value);
        }
        Ok(())
    })?;
    Ok(result)
}

fn visit_fields<'a>(
    mut input: &'a [u8],
    mut visit: impl FnMut(u32, Value<'a>) -> Result<(), String>,
) -> Result<(), String> {
    let mut count = 0;
    while !input.is_empty() {
        count += 1;
        if count > 1024 {
            return Err("field limit".into());
        }
        let tag = varint(&mut input)?;
        if tag >> 3 == 0 || tag >> 3 > 0x1fff_ffff {
            return Err("invalid tag".into());
        }
        let value = match tag & 7 {
            0 => Value::Number(varint(&mut input)?),
            wire @ (1 | 2 | 5) => {
                let size = match wire {
                    1 => 8,
                    5 => 4,
                    _ => usize::try_from(varint(&mut input)?).map_err(|_| "length overflow")?,
                };
                let data = input.get(..size).ok_or("truncated bytes")?;
                input = &input[size..];
                if wire == 2 {
                    Value::Bytes(data)
                } else {
                    Value::Other
                }
            }
            _ => return Err("unsupported wire type".into()),
        };
        visit((tag >> 3) as u32, value)?;
    }
    Ok(())
}
fn text_field(f: &Fields<'_>, key: u32) -> Result<Option<String>, String> {
    match f.get(&key) {
        None => Ok(None),
        Some(Value::Bytes(b)) if b.len() <= 1024 => {
            let s = std::str::from_utf8(b).map_err(|_| "invalid UTF-8")?;
            if s.contains('\0') {
                return Err("NUL in text".into());
            }
            Ok((!s.trim().is_empty()).then(|| s.trim().to_owned()))
        }
        _ => Err("invalid or oversized text".into()),
    }
}

fn number_field(f: &Fields<'_>, key: u32) -> Result<Option<u64>, String> {
    match f.get(&key) {
        None => Ok(None),
        Some(Value::Number(n)) => Ok(Some(*n)),
        _ => Err("invalid number".into()),
    }
}

pub fn parse(channel: u8, id: u16, body: &[u8]) -> Result<Update, String> {
    if channel == navigation::CHANNEL {
        return navigation::parse(id, body).map(Update::Navigation);
    }
    let f = fields(body, &[])?;
    let text = |key| text_field(&f, key);
    let number = |key| number_field(&f, key);
    let boolean = |key| -> Result<Option<bool>, String> {
        match number(key)? {
            None => Ok(None),
            Some(0) => Ok(Some(false)),
            Some(1) => Ok(Some(true)),
            _ => Err("invalid boolean".into()),
        }
    };
    match (channel, id) {
        (CHANNEL, 0x8003) => Ok(Update::Track {
            title: text(1)?,
            artist: text(2)?,
            album: text(3)?,
            artwork: match f.get(&4) {
                Some(Value::Bytes(b)) if b.len() <= crate::artwork::MAX_BYTES => Some(b.to_vec()),
                _ => None,
            },
            duration_ms: number(6)?
                .filter(|v| *v <= u64::from(u32::MAX))
                .map(|v| v * 1000),
            playlist: text(5)?,
            rating: match number(7)? {
                None => None,
                Some(value) if value <= u64::from(u32::MAX) || value >= 0xffff_ffff_8000_0000 => {
                    Some(value as u32 as i32)
                }
                _ => return Err("invalid rating".into()),
            },
        }),
        (CHANNEL, 0x8001) => {
            let state = number(1)?;
            let position = number(3)?;
            if position.is_some_and(|p| p > u64::from(u32::MAX)) {
                return Err("invalid playback value".into());
            }
            Ok(Update::Playback {
                state: state.map(|s| if matches!(s, 1..=3) { s as u8 } else { 0 }),
                application: text(2)?,
                position_ms: position.map(|p| p * 1000),
                shuffle: boolean(4)?,
                repeat: boolean(5)?,
                repeat_one: boolean(6)?,
            })
        }
        (0, 5) => Ok(Update::Phone {
            name: text(4)?,
            manufacturer: text(5)?,
        }),
        (0, 23) => {
            let level = number(1)?;
            let critical = number(3)?;
            if level.is_some_and(|v| v > 100) || critical.is_some_and(|v| v > 1) {
                return Err("invalid battery value".into());
            }
            Ok(Update::Battery {
                level: level.map(|v| v as u8),
                critical: critical.map(|v| v == 1),
            })
        }
        _ => Err("unsupported metadata message".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::aa_channels::{Channels, DisplayConfig, Effect, Proto};
    #[test]
    fn reported_modes_playlist_and_rating_survive_patches_but_not_an_app_replacement() {
        let mut snapshot = Snapshot::default();
        snapshot.apply(Update::MediaCommands(31));
        assert!(!snapshot.data.media_received);
        snapshot.apply(
            parse(
                CHANNEL,
                0x8003,
                &Proto::default()
                    .bytes(1, b"Track")
                    .bytes(5, b"Playlist")
                    .number(6, 123)
                    .number(7, u64::MAX)
                    .finish(),
            )
            .unwrap(),
        );
        snapshot.apply(
            parse(
                CHANNEL,
                0x8001,
                &Proto::default()
                    .number(1, 2)
                    .bytes(2, b"Player")
                    .number(3, 42)
                    .number(4, 1)
                    .number(5, 0)
                    .number(6, 1)
                    .finish(),
            )
            .unwrap(),
        );
        assert_eq!(snapshot.data.playlist.as_deref(), Some("Playlist"));
        assert_eq!(snapshot.data.rating, Some(-1));
        assert_eq!(
            (
                snapshot.data.shuffle,
                snapshot.data.repeat,
                snapshot.data.repeat_one
            ),
            (Some(true), Some(false), Some(true))
        );
        let mut tail = PayloadWriter::default();
        optional_string(&mut tail, &Some("Playlist".into())).unwrap();
        for flag in [2, 1, 2, 1] {
            tail.u8(flag);
        }
        tail.u32(u32::MAX);
        tail.u16(31);
        tail.u8(0); // no navigation route
        assert!(
            snapshot
                .message("s", "d")
                .unwrap()
                .payload
                .ends_with(&tail.finish())
        );
        snapshot.apply(parse(CHANNEL, 0x8001, &Proto::default().number(3, 43).finish()).unwrap());
        assert_eq!(snapshot.data.position_ms, Some(43000));
        assert_eq!(snapshot.data.shuffle, Some(true));
        snapshot.apply(
            parse(
                CHANNEL,
                0x8001,
                &Proto::default().bytes(2, b"Other player").finish(),
            )
            .unwrap(),
        );
        assert_eq!((snapshot.data.playlist, snapshot.data.rating), (None, None));
        assert_eq!(
            (
                snapshot.data.shuffle,
                snapshot.data.repeat,
                snapshot.data.repeat_one
            ),
            (None, None, None)
        );
        assert!(snapshot.data.title.is_none());
        assert_eq!(snapshot.data.media_commands, 31);
    }

    #[test]
    fn invalid_mode_values_and_oversized_fields_do_not_replace_valid_metadata() {
        assert!(parse(CHANNEL, 0x8001, &Proto::default().number(4, 2).finish()).is_err());
        assert!(
            parse(
                CHANNEL,
                0x8003,
                &Proto::default().bytes(5, &[b'p'; 1025]).finish()
            )
            .is_err()
        );
        assert!(
            parse(
                CHANNEL,
                0x8003,
                &Proto::default().number(7, u64::from(u32::MAX) + 1).finish()
            )
            .is_err()
        );
        let Update::Playback { state, .. } =
            parse(CHANNEL, 0x8001, &Proto::default().number(1, 99).finish()).unwrap()
        else {
            panic!("not playback")
        };
        assert_eq!(state, Some(0));
        let Update::Track { rating, .. } = parse(
            CHANNEL,
            0x8003,
            &Proto::default().number(7, u64::from(u32::MAX)).finish(),
        )
        .unwrap() else {
            panic!("not track")
        };
        assert_eq!(rating, Some(-1));
    }
    #[test]
    fn aa_artwork_and_duration_follow_track_replacement_and_session_removal() {
        let mut png = vec![0; 33];
        png[..8].copy_from_slice(b"\x89PNG\r\n\x1a\n");
        png[12..16].copy_from_slice(b"IHDR");
        png[16..20].copy_from_slice(&1u32.to_be_bytes());
        png[20..24].copy_from_slice(&1u32.to_be_bytes());
        let track = Proto::default()
            .bytes(1, b"Song")
            .bytes(4, &png)
            .number(6, 123)
            .finish();
        let mut state = crate::daemon_state::ProjectionRuntimeSnapshot::connecting(
            "device".into(),
            "Phone".into(),
        );
        let id = state.session.as_ref().unwrap().id.clone();
        state.update_metadata(&id, parse(CHANNEL, 0x8003, &track).unwrap());
        assert_eq!(state.metadata.data.duration_ms, Some(123000));
        let path = state.metadata.data.artwork.as_ref().unwrap().path();
        assert!(std::path::Path::new(&path).exists());
        let revision = state.metadata.revision;
        state.update_metadata(&id, parse(CHANNEL, 0x8003, &track).unwrap());
        assert_eq!(state.metadata.revision, revision);
        state.update_metadata("stale-session", parse(CHANNEL, 0x8003, &[]).unwrap());
        assert!(state.metadata.data.artwork.is_some());
        state.update_metadata(
            &id,
            parse(
                CHANNEL,
                0x8003,
                &Proto::default().bytes(1, b"Next song").finish(),
            )
            .unwrap(),
        );
        assert!(state.metadata.data.artwork.is_none());
        assert!(!std::path::Path::new(&path).exists());
        state.update_metadata(&id, parse(CHANNEL, 0x8003, &track).unwrap());
        let path = state.metadata.data.artwork.as_ref().unwrap().path();
        drop(state);
        assert!(!std::path::Path::new(&path).exists());
    }
    #[test]
    fn bounded_optional_fields_and_track_status_semantics() {
        let mut snapshot = Snapshot::default();
        let track = Proto::default()
            .bytes(1, b"Track A")
            .bytes(2, b"Artist")
            .bytes(3, b"Album")
            .bytes(4, &[0xff; 4096])
            .finish();
        assert!(snapshot.apply(parse(CHANNEL, 0x8003, &track).unwrap()));
        let status = Proto::default()
            .number(1, 2)
            .bytes(2, b"Player")
            .number(3, 42)
            .finish();
        snapshot.apply(parse(CHANNEL, 0x8001, &status).unwrap());
        assert_eq!(snapshot.data.position_ms, Some(42000));
        assert!(!snapshot.apply(parse(CHANNEL, 0x8001, &status).unwrap()));
        snapshot.apply(
            parse(
                CHANNEL,
                0x8003,
                &Proto::default().bytes(1, b"Track B").finish(),
            )
            .unwrap(),
        );
        assert!(snapshot.data.artist.is_none());
        assert!(snapshot.data.album.is_none());
        assert!(snapshot.data.position_ms.is_none());
        assert!(snapshot.data.duration_ms.is_none());
        snapshot.apply(parse(0, 23, &Proto::default().number(1, 70).finish()).unwrap());
        assert_eq!(snapshot.data.critical, None);
        snapshot.apply(parse(0, 23, &Proto::default().number(3, 1).finish()).unwrap());
        assert_eq!(snapshot.data.battery, Some(70));
        assert_eq!(snapshot.data.critical, Some(true));
        assert!(parse(0, 23, &Proto::default().number(1, 101).finish()).is_err());
        assert!(
            parse(
                CHANNEL,
                0x8003,
                &Proto::default().bytes(1, &[b'a'; 1025]).finish()
            )
            .is_err()
        );
        assert!(parse(CHANNEL, 0x8003, &[10, 255]).is_err());
        let mut channels = Channels::new(DisplayConfig::default());
        channels.handle(0, 5, &[]).unwrap();
        channels
            .handle(
                CHANNEL,
                7,
                &Proto::default().number(2, u64::from(CHANNEL)).finish(),
            )
            .unwrap();
        assert!(matches!(
            channels.handle(CHANNEL, 0x8003, &track).unwrap().first(),
            Some(Effect::Metadata(_))
        ));
        assert!(
            channels
                .handle(CHANNEL, 0x8003, &[10, 255])
                .unwrap()
                .is_empty()
        );
        assert!(
            !channels
                .handle(0, 11, &Proto::default().number(1, 1).finish())
                .unwrap()
                .is_empty()
        );
    }
    #[test]
    fn snapshot_fixture_replacement_and_late_update_guard() {
        use crate::daemon_state::ProjectionRuntimeSnapshot;
        let mut current =
            ProjectionRuntimeSnapshot::connecting("device".into(), "Android phone".into());
        let id = current.session.as_ref().unwrap().id.clone();
        current.update_metadata(
            &id,
            parse(
                0,
                5,
                &Proto::default()
                    .bytes(4, b"Test phone")
                    .bytes(5, b"Example")
                    .finish(),
            )
            .unwrap(),
        );
        current.update_metadata(
            &id,
            parse(
                CHANNEL,
                0x8003,
                &Proto::default()
                    .bytes(1, b"Song")
                    .bytes(2, b"Artist")
                    .finish(),
            )
            .unwrap(),
        );
        current.update_metadata(
            &id,
            parse(
                CHANNEL,
                0x8001,
                &Proto::default().number(1, 2).number(3, 12).finish(),
            )
            .unwrap(),
        );
        current.metadata.updated_at_ms = 1700000000000;
        let message = current.metadata.message(&id, "device").unwrap();
        let actual = crate::ipc::encode(&message)
            .unwrap()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        assert_eq!(
            actual,
            include_str!("../../../../test/fixtures/projection/ipc_v10_metadata.hex").trim()
        );
        let initial =
            crate::daemon_state::snapshot_messages(&Default::default(), &current).unwrap();
        assert!(initial.contains(&message));
        assert!(
            crate::daemon_state::snapshot_messages(&current, &current)
                .unwrap()
                .is_empty()
        );
        let old = current.clone();
        current = ProjectionRuntimeSnapshot::connecting("other".into(), "Android phone".into());
        assert!(!current.update_metadata(&id, parse(0, 23, &[8, 50]).unwrap()));
        assert_eq!(current.metadata, Snapshot::default());
        assert!(
            crate::daemon_state::snapshot_messages(&old, &current)
                .unwrap()
                .iter()
                .any(|m| m.kind == 8)
        );
        assert_eq!(old.failed("disconnected").metadata, Snapshot::default());
    }
}
