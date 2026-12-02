//! AA navigation status service, implemented from the public navigation.proto
//! field descriptions. Route geometry, images and location data stay on the phone.
use super::{Fields, Value, fields, number_field, optional_string, text_field, visit_fields};
use crate::ipc::{DecodeError, PayloadWriter};

pub const CHANNEL: u8 = 11;

/// Angles in degrees from straight ahead, each with the phone's highlight flag.
pub type Lane = Vec<(i16, bool)>;

#[derive(Clone, Default, Debug, PartialEq, Eq)]
pub struct TurnKind {
    pub name: Option<&'static str>,
    pub roundabout_exit: Option<u8>,
}

#[derive(Clone, Default, Debug, PartialEq, Eq)]
pub struct Guidance {
    pub turn: TurnKind,
    pub remaining_distance_meters: Option<u32>,
    pub remaining_time_seconds: Option<u32>,
    pub lanes: Vec<Lane>,
    pub instruction: Option<String>,
    pub road: Option<String>,
    pub destination: Option<String>,
    pub eta: Option<String>,
    pub distance_meters: Option<u32>,
}

#[derive(Clone, Default, Debug, PartialEq, Eq)]
pub enum Navigation {
    #[default]
    Inactive,
    Active(Guidance),
    Rerouting,
}

pub enum Event {
    Stop,
    Active,
    Rerouting,
    State {
        turn: TurnKind,
        lanes: Vec<Lane>,
        instruction: Option<String>,
        road: Option<String>,
        destination: Option<String>,
    },
    Position {
        remaining_distance_meters: Option<u32>,
        remaining_time_seconds: Option<u32>,
        distance: Option<u32>,
        eta: Option<String>,
    },
    Turn {
        turn: TurnKind,
        instruction: Option<String>,
        road: Option<String>,
    },
    Distance(u32),
}

impl Navigation {
    pub(super) fn apply(&mut self, event: Event) {
        match (self, event) {
            (state, Event::Stop) => *state = Self::Inactive,
            (state, Event::Rerouting) => *state = Self::Rerouting,
            (Self::Active(_), Event::Active) => {}
            (state, Event::Active) => *state = Self::Active(Guidance::default()),
            (
                Self::Active(data),
                Event::State {
                    turn,
                    lanes,
                    instruction,
                    road,
                    destination,
                },
            ) => {
                if data.destination != destination {
                    data.eta = None;
                    data.remaining_distance_meters = None;
                    data.remaining_time_seconds = None;
                    data.distance_meters = None;
                }
                data.destination = destination;
                data.replace_turn(instruction, road, turn);
                data.lanes = lanes;
            }
            (
                Self::Active(data),
                Event::Turn {
                    instruction,
                    road,
                    turn,
                },
            ) => {
                data.lanes.clear();
                data.replace_turn(instruction, road, turn);
            }
            (Self::Active(data), Event::Distance(m)) => data.distance_meters = Some(m),
            (
                Self::Active(data),
                Event::Position {
                    distance,
                    eta,
                    remaining_distance_meters,
                    remaining_time_seconds,
                },
            ) => {
                data.distance_meters = distance;
                data.eta = eta;
                data.remaining_distance_meters = remaining_distance_meters;
                data.remaining_time_seconds = remaining_time_seconds;
            }
            // Ignore late guidance after a stop or while recalculating. An
            // active status opens a fresh route for the current session.
            (Self::Inactive | Self::Rerouting, _) => {}
        }
    }

    pub(super) fn write(&self, w: &mut PayloadWriter) -> Result<(), DecodeError> {
        match self {
            Self::Inactive => w.u8(0),
            Self::Rerouting => w.u8(2),
            Self::Active(data) => {
                w.u8(1);
                for value in [&data.instruction, &data.road, &data.destination, &data.eta] {
                    optional_string(w, value)?;
                }
                w.u8(u8::from(data.distance_meters.is_some()));
                if let Some(distance) = data.distance_meters {
                    w.u32(distance);
                }
            }
        }
        Ok(())
    }
}

impl Guidance {
    fn replace_turn(&mut self, instruction: Option<String>, road: Option<String>, turn: TurnKind) {
        if self.instruction != instruction || self.road != road || self.turn != turn {
            self.distance_meters = None;
        }
        self.instruction = instruction;
        self.road = road;
        self.turn = turn;
    }
}

fn nested<'a>(f: &Fields<'a>, key: u32, first_repeated: &[u32]) -> Result<Fields<'a>, String> {
    match f.get(&key) {
        None => Ok(Fields::new()),
        Some(Value::Bytes(data)) => fields(data, first_repeated),
        _ => Err("invalid navigation message field".into()),
    }
}

fn meters(f: &Fields<'_>) -> Result<Option<u32>, String> {
    number_field(f, 1)?
        .map(|n| {
            i32::try_from(n)
                .map(|n| n as u32)
                .map_err(|_| "invalid navigation distance".into())
        })
        .transpose()
}

fn maneuver(kind: u64) -> Option<(&'static str, &'static str)> {
    Some(match kind {
        1 => ("depart", "Depart"),
        2 => ("followRoad", "Continue"),
        3 => ("keepLeft", "Keep left"),
        4 => ("keepRight", "Keep right"),
        5 => ("slightLeft", "Turn slightly left"),
        6 => ("slightRight", "Turn slightly right"),
        7 => ("left", "Turn left"),
        8 => ("right", "Turn right"),
        9 => ("sharpLeft", "Turn sharply left"),
        10 => ("sharpRight", "Turn sharply right"),
        11 | 12 => ("uTurn", "Make a U-turn"),
        13 | 15 | 17 | 19 => ("rampLeft", "Take the ramp on the left"),
        14 | 16 | 18 | 20 => ("rampRight", "Take the ramp on the right"),
        21 | 23 => ("exitLeft", "Take the exit on the left"),
        22 | 24 => ("exitRight", "Take the exit on the right"),
        25 => ("keepLeft", "Keep left at the fork"),
        26 => ("keepRight", "Keep right at the fork"),
        27 => ("merge", "Merge left"),
        28 => ("merge", "Merge right"),
        29 => ("merge", "Merge"),
        32..=35 => ("roundabout", "Take the roundabout"),
        36 => ("straight", "Continue straight"),
        37 | 47 | 48 => ("ferry", "Take the ferry"),
        38 | 49 | 50 => ("train", "Take the train"),
        39 | 40 => ("arrive", "Arrive at destination"),
        41 => ("arrive", "Destination on the left"),
        42 => ("arrive", "Destination on the right"),
        43 | 45 => ("roundabout", "Enter the roundabout"),
        44 | 46 => ("roundabout", "Exit the roundabout"),
        _ => return None,
    })
}

impl TurnKind {
    fn new(name: Option<&'static str>, exit: Option<u64>) -> Self {
        let roundabout_exit = exit
            .and_then(|n| u8::try_from(n).ok())
            .filter(|&n| n > 0 && name == Some("roundabout"));
        Self {
            name,
            roundabout_exit,
        }
    }
}

fn legacy_type(kind: u64, side: Option<u64>) -> Option<&'static str> {
    let directional = |left, right| match side {
        Some(1) => Some(left),
        Some(2) => Some(right),
        _ => None,
    };
    match kind {
        1 => Some("depart"),
        2 => Some("followRoad"),
        14 => Some("straight"),
        3 => directional("slightLeft", "slightRight"),
        4 => directional("left", "right"),
        5 => directional("sharpLeft", "sharpRight"),
        6 => Some("uTurn"),
        7 => directional("rampLeft", "rampRight").or(Some("ramp")),
        8 => directional("exitLeft", "exitRight").or(Some("exit")),
        9 => directional("keepLeft", "keepRight"),
        10 => Some("merge"),
        11..=13 => Some("roundabout"),
        16 => Some("ferry"),
        17 => Some("train"),
        19 => Some("arrive"),
        _ => None,
    }
}

fn legacy_instruction(kind: u64, side: Option<u64>) -> Option<String> {
    let action = match kind {
        1 => "Depart",
        2 => "Continue",
        3 => "Turn slightly",
        4 => "Turn",
        5 => "Turn sharply",
        6 => "Make a U-turn",
        7 => "Take the ramp",
        8 => "Take the exit",
        9 => "Keep",
        10 => "Merge",
        11 => "Enter the roundabout",
        12 => "Exit the roundabout",
        13 => "Take the roundabout",
        14 => "Continue straight",
        16 => "Take the ferry",
        17 => "Take the train",
        19 => "Arrive at destination",
        _ => return None,
    };
    let direction = match (kind, side) {
        (3..=5 | 9 | 10, Some(1)) => " left",
        (3..=5 | 9 | 10, Some(2)) => " right",
        (7 | 8, Some(1)) => " on the left",
        (7 | 8, Some(2)) => " on the right",
        _ => "",
    };
    Some(format!("{action}{direction}"))
}

// The next step lists lanes in road order. LaneDirection.Shape follows AOSP's
// car-lib navigation_state.proto: straight, then slight/normal/sharp/U-turn
// left/right pairs. Unknown shapes keep their lane position without a guessed arrow.
fn lanes(step: &[u8]) -> Result<Vec<Lane>, String> {
    let mut lanes = Vec::new();
    visit_fields(step, |key, value| {
        if key != 3 {
            return Ok(());
        }
        if lanes.len() == 12 {
            return Err("navigation lane limit".into());
        }
        let Value::Bytes(lane) = value else {
            return Err("invalid navigation lane".into());
        };
        let mut arrows = Vec::new();
        visit_fields(lane, |key, value| {
            if key != 1 {
                return Ok(());
            }
            let Value::Bytes(direction) = value else {
                return Err("invalid lane direction".into());
            };
            let direction = fields(direction, &[])?;
            let angle = match number_field(&direction, 1)? {
                Some(1) => 0,
                Some(2) => -30,
                Some(3) => 30,
                Some(4) => -90,
                Some(5) => 90,
                Some(6) => -150,
                Some(7) => 150,
                Some(8) => -180,
                Some(9) => 180,
                _ => return Ok(()),
            };
            if arrows.len() == 8 {
                return Err("navigation direction limit".into());
            }
            arrows.push((angle, number_field(&direction, 2)? == Some(1)));
            Ok(())
        })?;
        lanes.push(arrows);
        Ok(())
    })?;
    if lanes.iter().all(Vec::is_empty) {
        lanes.clear();
    }
    Ok(lanes)
}

pub(super) fn parse(id: u16, body: &[u8]) -> Result<Event, String> {
    // Fixed nesting paths; skip opaque images and forecast data.
    if body.len() > 128 * 1024 {
        return Err("navigation size limit".into());
    }
    let f = fields(
        body,
        match id {
            0x8006 => &[1, 2],
            0x8007 => &[2],
            _ => &[],
        },
    )?;
    Ok(match id {
        0x8003 => match number_field(&f, 1)? {
            Some(1) => Event::Active,
            Some(3) => Event::Rerouting,
            Some(_) => Event::Stop, // Unknown status means unavailable.
            None => return Err("missing navigation status".into()),
        },
        0x8004 => {
            let kind = number_field(&f, 3)?;
            let side = number_field(&f, 2)?;
            Event::Turn {
                turn: TurnKind::new(
                    kind.and_then(|k| legacy_type(k, side)),
                    number_field(&f, 5)?,
                ),
                instruction: kind.and_then(|k| legacy_instruction(k, side)),
                road: text_field(&f, 1)?,
            }
        }
        0x8005 => Event::Distance(meters(&f)?.ok_or("missing turn distance")?),
        0x8006 => {
            let step = nested(&f, 1, &[])?;
            let cue = text_field(&nested(&step, 4, &[1])?, 1)?;
            let action = nested(&step, 1, &[])?;
            let maneuver = number_field(&action, 1)?.and_then(maneuver);
            let lanes = match f.get(&1) {
                Some(Value::Bytes(step)) => lanes(step).unwrap_or_default(),
                _ => Vec::new(),
            };
            Event::State {
                turn: TurnKind::new(maneuver.map(|(name, _)| name), number_field(&action, 2)?),
                lanes,
                instruction: cue.or_else(|| maneuver.map(|(_, text)| text.to_owned())),
                road: text_field(&nested(&step, 2, &[])?, 1)?,
                destination: text_field(&nested(&f, 2, &[])?, 1)?,
            }
        }
        0x8007 => {
            let step = nested(&f, 1, &[])?;
            let destination = nested(&f, 2, &[])?;
            Event::Position {
                // Some phones use a negative signed distance when the estimate is unknown.
                remaining_distance_meters: meters(&nested(&destination, 1, &[])?).unwrap_or(None),
                remaining_time_seconds: number_field(&destination, 3)?
                    .and_then(|n| u32::try_from(n).ok()),
                distance: meters(&nested(&step, 1, &[])?)?,
                eta: text_field(&destination, 2)?,
            }
        }
        _ => return Err("unsupported navigation message".into()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::aa_channels::{Channels, DisplayConfig, Effect, Proto, discovery};
    use crate::daemon_state::ProjectionRuntimeSnapshot;

    fn process(ch: &mut Channels, s: &mut ProjectionRuntimeSnapshot, id: u16, msg: Proto) {
        let session = s.session.as_ref().unwrap().id.clone();
        for effect in ch.handle(CHANNEL, id, &msg.finish()).unwrap() {
            if let Effect::Metadata(update) = effect {
                s.update_metadata(&session, update);
            }
        }
    }

    fn route(cue: &[u8], road: &[u8], destination: &[u8]) -> Proto {
        Proto::default()
            .nested(
                1,
                Proto::default()
                    .nested(4, Proto::default().bytes(1, cue).bytes(1, b"Other cue"))
                    .nested(2, Proto::default().bytes(1, road)),
            )
            .nested(
                1,
                Proto::default().nested(2, Proto::default().bytes(1, b"Later road")),
            )
            .nested(2, Proto::default().bytes(1, destination))
            .nested(2, Proto::default().bytes(1, b"Later destination"))
    }

    fn position(meters: u64) -> Proto {
        Proto::default()
            .nested(
                1,
                Proto::default().nested(1, Proto::default().number(1, meters)),
            )
            .nested(2, Proto::default().bytes(2, b"12:30"))
            .nested(2, Proto::default().bytes(2, b"15:00"))
    }

    #[test]
    fn repeated_lanes_use_the_first_step_and_clear_on_legacy_turn() {
        let direction = |shape, on| Proto::default().number(1, shape).number(2, on);
        let step = Proto::default()
            .nested(4, Proto::default().bytes(1, b"Main street"))
            .nested(
                3,
                Proto::default()
                    .nested(1, direction(4, 1))
                    .nested(1, direction(1, 0)),
            )
            .nested(3, Proto::default().nested(1, direction(5, 0)));
        let mut nav = Navigation::default();
        nav.apply(Event::Active);
        nav.apply(
            parse(
                0x8006,
                &Proto::default()
                    .nested(1, step)
                    .nested(1, Proto::default())
                    .finish(),
            )
            .unwrap(),
        );
        let Navigation::Active(g) = &nav else {
            panic!()
        };
        assert_eq!(
            g.lanes,
            vec![vec![(-90, true), (0, false)], vec![(90, false)]]
        );
        nav.apply(Event::Turn {
            turn: TurnKind::default(),
            instruction: g.instruction.clone(),
            road: g.road.clone(),
        });
        let Navigation::Active(g) = &nav else {
            panic!()
        };
        assert!(g.lanes.is_empty());
        for lane in [
            Proto::default().nested(1, direction(77, 1)),
            Proto::default().number(1, 0),
        ] {
            let step = Proto::default()
                .nested(4, Proto::default().bytes(1, b"Other cue"))
                .nested(3, lane);
            nav.apply(parse(0x8006, &Proto::default().nested(1, step).finish()).unwrap());
            let Navigation::Active(g) = &nav else {
                panic!()
            };
            assert!(g.lanes.is_empty());
            assert_eq!(g.instruction.as_deref(), Some("Other cue"));
        }
    }

    #[test]
    fn advertises_text_service_and_reports_next_step_and_first_destination() {
        let descriptor = Proto::default()
            .number(1, CHANNEL.into())
            .nested(8, Proto::default().number(1, 500).number(2, 2))
            .finish();
        assert!(
            discovery(&Default::default())
                .windows(descriptor.len())
                .any(|s| s == descriptor)
        );
        let mut channels = Channels::new(DisplayConfig::default());
        let mut s = ProjectionRuntimeSnapshot::connecting("device".into(), "Phone".into());
        process(&mut channels, &mut s, 0x8001, Proto::default());
        assert_eq!(s.metadata.data.navigation, Navigation::Inactive);
        channels.handle(0, 5, &[]).unwrap();
        process(
            &mut channels,
            &mut s,
            7,
            Proto::default().number(2, CHANNEL.into()),
        );
        process(&mut channels, &mut s, 0x8003, Proto::default().number(1, 1));
        process(
            &mut channels,
            &mut s,
            0x8006,
            route(b"Bear left", b"Lane", b"Home"),
        );
        process(&mut channels, &mut s, 0x8007, position(0));
        let expected = Guidance {
            lanes: vec![],
            instruction: Some("Bear left".into()),
            road: Some("Lane".into()),
            destination: Some("Home".into()),
            eta: Some("12:30".into()),
            distance_meters: Some(0),
            ..Guidance::default()
        };
        assert_eq!(
            s.metadata.data.navigation,
            Navigation::Active(expected.clone())
        );
        let mut tail = PayloadWriter::default();
        tail.u8(1);
        for text in ["Bear left", "Lane", "Home", "12:30"] {
            tail.u8(1);
            tail.string(text).unwrap();
        }
        tail.u8(1);
        tail.u32(0);
        assert!(
            s.metadata
                .message("s", "d")
                .unwrap()
                .payload
                .ends_with(&tail.finish())
        );
        let rev = s.metadata.revision;
        process(
            &mut channels,
            &mut s,
            0x8006,
            route(b"Bear left", b"Lane", b"Home"),
        );
        process(
            &mut channels,
            &mut s,
            0x8006,
            route(&[0xff], b"Lane", b"Home"),
        );
        process(&mut channels, &mut s, 0x8007, position(u64::MAX));
        assert!(
            channels
                .handle(CHANNEL, 0x8006, &[0x0a, 0xfe])
                .unwrap()
                .is_empty()
        );
        assert!(
            channels
                .handle(CHANNEL, 0x8009, &[0xff])
                .unwrap()
                .is_empty()
        );
        assert_eq!(s.metadata.revision, rev);
        assert_eq!(
            s.metadata.data.navigation,
            Navigation::Active(expected.clone())
        );

        process(
            &mut channels,
            &mut s,
            0x8006,
            route(b"Continue", b"New road", b"Home"),
        );
        let Navigation::Active(g) = &s.metadata.data.navigation else {
            panic!()
        };
        assert_eq!(g.distance_meters, None);
        assert_eq!(g.eta.as_deref(), Some("12:30"));
        process(
            &mut channels,
            &mut s,
            0x8006,
            route(b"Continue", b"New road", b"Work"),
        );
        let Navigation::Active(g) = &s.metadata.data.navigation else {
            panic!()
        };
        assert_eq!(g.eta, None);
        process(&mut channels, &mut s, 0x8003, Proto::default().number(1, 3));
        process(&mut channels, &mut s, 0x8007, position(100));
        assert_eq!(s.metadata.data.navigation, Navigation::Rerouting);
        process(&mut channels, &mut s, 0x8003, Proto::default().number(1, 1));
        assert_eq!(
            s.metadata.data.navigation,
            Navigation::Active(Guidance::default())
        );
        process(
            &mut channels,
            &mut s,
            0x8004,
            Proto::default().bytes(1, b"New").number(2, 2).number(3, 4),
        );
        process(
            &mut channels,
            &mut s,
            0x8005,
            Proto::default().number(1, 10).number(2, 2),
        );
        let Navigation::Active(g) = &s.metadata.data.navigation else {
            panic!()
        };
        assert_eq!(
            (
                g.instruction.as_deref(),
                g.road.as_deref(),
                g.distance_meters
            ),
            (Some("Turn right"), Some("New"), Some(10))
        );
        assert!(!s.metadata.data.media_received);
        assert_eq!(
            s.clone().failed("session ended").metadata.data.navigation,
            Navigation::Inactive
        );
        process(&mut channels, &mut s, 0x8003, Proto::default().number(1, 2));
        process(
            &mut channels,
            &mut s,
            0x8005,
            Proto::default().number(1, 20).number(2, 3),
        );
        assert_eq!(s.metadata.data.navigation, Navigation::Inactive);
    }

    #[test]
    fn subscribes_after_open_and_only_phone_status_activates_guidance() {
        let mut channels = Channels::new(DisplayConfig::default());
        channels.handle(0, 5, &[]).unwrap();
        let input = channels.handle(8, 7, &[]).unwrap();
        assert!(
            matches!(&input[..], [Effect::Reply(r), Effect::Metadata(_)] if r.channel == 8 && r.id == 8 && r.control)
        );
        let open = channels.handle(CHANNEL, 7, &[]).unwrap();
        assert!(
            matches!(&open[..], [Effect::Reply(ack), Effect::Reply(start)]
            if ack.channel == CHANNEL && ack.id == 8 && ack.control && ack.body == [8,0]
            && start.channel == CHANNEL && start.id == 0x8001 && !start.control && start.body.is_empty())
        );
        assert_eq!(channels.handle(CHANNEL, 7, &[]).unwrap().len(), 1);
        assert!(channels.handle(CHANNEL, 0x8001, &[]).unwrap().is_empty());
        let mut s = ProjectionRuntimeSnapshot::connecting("device".into(), "Phone".into());
        process(&mut channels, &mut s, 0x8003, Proto::default().number(1, 1));
        // Older phones can send a turn type and side without a road name.
        process(
            &mut channels,
            &mut s,
            0x8004,
            Proto::default().number(2, 1).number(3, 11),
        );
        let Navigation::Active(data) = &s.metadata.data.navigation else {
            panic!()
        };
        assert_eq!(data.instruction.as_deref(), Some("Enter the roundabout"));
        assert!(data.road.is_none());
        process(&mut channels, &mut s, 9, Proto::default());
        assert_eq!(s.metadata.data.navigation, Navigation::Inactive);
        let control_open = channels
            .handle(0, 7, &Proto::default().number(2, CHANNEL.into()).finish())
            .unwrap();
        assert!(
            matches!(&control_open[..], [Effect::Reply(ack), Effect::Reply(start)]
            if ack.channel == 0 && start.channel == CHANNEL && start.id == 0x8001)
        );
        let stop = channels.stop_navigation().unwrap();
        assert_eq!(
            (stop.channel, stop.id, stop.control, stop.body.len()),
            (CHANNEL, 0x8002, false, 0)
        );
        assert!(channels.stop_navigation().is_none());
    }

    #[test]
    fn step_identity_and_first_destination_estimates_clear_independently() {
        let step = |kind, exit| {
            Proto::default()
                .nested(
                    1,
                    Proto::default().nested(1, Proto::default().number(1, kind).number(2, exit)),
                )
                .nested(2, Proto::default().bytes(1, b"Home"))
                .finish()
        };
        let estimates = Proto::default()
            .nested(
                1,
                Proto::default().nested(1, Proto::default().number(1, 150)),
            )
            .nested(
                2,
                Proto::default()
                    .nested(1, Proto::default().number(1, 12000))
                    .number(3, 0),
            )
            .nested(2, Proto::default().number(3, 999))
            .finish();
        let mut nav = Navigation::Inactive;
        nav.apply(Event::Active);
        nav.apply(parse(0x8006, &step(32, 3)).unwrap());
        nav.apply(parse(0x8007, &estimates).unwrap());
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.turn.name, Some("roundabout"));
        assert_eq!(data.turn.roundabout_exit, Some(3));
        assert_eq!(data.distance_meters, Some(150));
        assert_eq!(data.remaining_distance_meters, Some(12000));
        assert_eq!(data.remaining_time_seconds, Some(0));

        nav.apply(parse(0x8006, &step(32, 2)).unwrap());
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.distance_meters, None);
        assert_eq!(data.remaining_distance_meters, Some(12000));
        nav.apply(parse(0x8006, &step(200, 1)).unwrap());
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.turn, TurnKind::default());
        nav.apply(
            parse(
                0x8004,
                &Proto::default().number(3, 13).number(5, 6).finish(),
            )
            .unwrap(),
        );
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.turn.roundabout_exit, Some(6));
        nav.apply(
            parse(
                0x8007,
                &Proto::default()
                    .nested(
                        1,
                        Proto::default().nested(1, Proto::default().number(1, 23)),
                    )
                    .nested(
                        2,
                        Proto::default()
                            .nested(1, Proto::default().number(1, u64::MAX))
                            .number(3, u64::MAX),
                    )
                    .finish(),
            )
            .unwrap(),
        );
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.remaining_time_seconds, None);
        assert_eq!(data.remaining_distance_meters, None);
        assert_eq!(data.distance_meters, Some(23));
        nav.apply(parse(0x8007, &estimates).unwrap());
        nav.apply(parse(0x8006, &route(b"Proceed", b"Road", b"Work").finish()).unwrap());
        let Navigation::Active(data) = &nav else {
            panic!()
        };
        assert_eq!(data.remaining_time_seconds, None);
        assert_eq!(data.remaining_distance_meters, None);
    }

    #[test]
    fn bounds_text_messages_and_uses_maneuver_when_cue_absent() {
        assert!(parse(0x8006, &[0; 128 * 1024 + 1]).is_err());
        assert!(parse(0x8006, &route(&[b'a'; 1025], b"", b"").finish()).is_err());
        let step = Proto::default().nested(1, Proto::default().number(1, 7));
        let Event::State { instruction, .. } =
            parse(0x8006, &Proto::default().nested(1, step).finish()).unwrap()
        else {
            panic!()
        };
        assert_eq!(instruction.as_deref(), Some("Turn left"));
        assert!(matches!(
            parse(0x8003, &Proto::default().number(1, 250).finish()),
            Ok(Event::Stop)
        ));
        assert!(parse(0x8003, &[]).is_err());
    }
}
