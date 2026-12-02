//! Session-local iAP2 route and indexed maneuver updates for the main display.
//! Field provenance and the private status contract are documented in docs/carplay.md.
use super::{
    Error,
    csm::{Message, Parameter},
};
use std::collections::VecDeque;

pub const START: u16 = 0x5200;
pub const UPDATE: u16 = 0x5201;
pub const MANEUVER: u16 = 0x5202;
pub const STOP: u16 = 0x5203;
pub const LANES: u16 = 0x5204;

const DISPLAY_ID: u16 = 0;
const TEXT_LIMIT: u16 = 128;
const TURN_LIMIT: u16 = 8;

pub fn display_component() -> Result<Parameter, Error> {
    let mut fields = vec![
        Parameter::new(0, DISPLAY_ID.to_be_bytes()),
        Parameter::string(1, "Argo guidance")?,
    ];
    for id in 2..=5 {
        fields.push(Parameter::new(id, TEXT_LIMIT.to_be_bytes()));
    }
    fields.push(Parameter::new(6, TURN_LIMIT.to_be_bytes()));
    fields.push(Parameter::new(7, TEXT_LIMIT.to_be_bytes()));
    fields.push(Parameter::new(8, TURN_LIMIT.to_be_bytes()));
    Parameter::group(30, &fields)
}

pub fn advertise(identity: &mut Message) -> Result<(), Error> {
    for (id, messages) in [(6, &[START, STOP][..]), (7, &[UPDATE, MANEUVER, LANES][..])] {
        let list = identity
            .parameters
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or(Error::Malformed)?;
        list.value
            .extend(messages.iter().copied().flat_map(u16::to_be_bytes));
    }
    identity.parameters.push(display_component()?);
    Ok(())
}

pub fn start() -> Message {
    Message {
        id: START,
        parameters: vec![
            Parameter::new(0, DISPLAY_ID.to_be_bytes()),
            Parameter::new(4, []), // Arrival time zone at the destination.
        ],
    }
}

pub fn stop() -> Message {
    Message {
        id: STOP,
        parameters: vec![Parameter::new(0, DISPLAY_ID.to_be_bytes())],
    }
}

/// Angles in degrees from straight ahead, each with the phone's highlight flag.
pub type Lane = Vec<(i16, bool)>;

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize)]
pub struct Guidance {
    pub maneuver_type: Option<&'static str>,
    pub roundabout_exit: Option<u8>,
    pub remaining_time_seconds: Option<u32>,
    pub remaining_distance_meters: Option<u32>,
    pub rerouting: bool,
    pub lanes: Vec<Lane>,
    pub instruction: Option<String>,
    pub road: Option<String>,
    pub destination: Option<String>,
    pub distance_meters: Option<u32>,
    pub eta_unix_seconds: Option<u64>,
    pub destination_offset_minutes: Option<i16>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Route {
    pub visible: Option<Guidance>,
    current: Option<u16>,
    current_road: Option<String>,
    lane_index: Option<u16>,
    lanes_shown: bool,
    lane_groups: VecDeque<(u16, Vec<Lane>)>,
    // The phone can send turn descriptions before selecting the current index.
    turns: VecDeque<(u16, Maneuver)>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct Maneuver {
    kind: Option<u8>,
    instruction: Option<String>,
    road: Option<String>,
}

fn maneuver_type(kind: u8) -> Option<&'static str> {
    Some(match kind {
        1 | 20 => "left",
        2 | 21 => "right",
        3 => "straight",
        5 => "followRoad",
        4 | 18 | 26 => "uTurn",
        6 | 7 | 19 | 28..=46 => "roundabout",
        8 => "exit",
        9 => "ramp",
        11 => "depart",
        12 | 24 | 25 => "arrive",
        13 => "keepLeft",
        14 => "keepRight",
        15..=17 => "ferry",
        22 => "exitLeft",
        23 => "exitRight",
        47 => "sharpLeft",
        48 => "sharpRight",
        49 => "slightLeft",
        50 => "slightRight",
        _ => return None,
    })
}

fn field<T>(
    message: &Message,
    id: u16,
    parse: impl FnOnce(&[u8]) -> Result<T, Error>,
) -> Result<Option<T>, Error> {
    let mut matching = message.parameters.iter().filter(|p| p.id == id);
    let Some(value) = matching.next() else {
        return Ok(None);
    };
    if matching.next().is_some() {
        return Err(Error::Malformed);
    }
    parse(&value.value).map(Some)
}

fn bytes<const N: usize>(data: &[u8]) -> Result<[u8; N], Error> {
    data.try_into().map_err(|_| Error::Malformed)
}

fn text(data: &[u8]) -> Result<Option<String>, Error> {
    let value = data.strip_suffix(&[0]).ok_or(Error::Malformed)?;
    let value = std::str::from_utf8(value).map_err(|_| Error::Malformed)?;
    if value.chars().count() > usize::from(TEXT_LIMIT) || value.chars().any(char::is_control) {
        return Err(Error::Bounds);
    }
    Ok((!value.is_empty()).then(|| value.to_owned()))
}

impl Route {
    pub fn update(&mut self, message: &Message) -> Result<bool, Error> {
        if field(message, 0, bytes)?
            .map(u16::from_be_bytes)
            .is_some_and(|id| id != DISPLAY_ID)
        {
            return Ok(false);
        }
        let before = self.visible.clone();
        match message.id {
            UPDATE => self.summary(message)?,
            MANEUVER => self.maneuver(message)?,
            LANES => self.lanes(message)?,
            _ => return Err(Error::Unsupported),
        }
        if let Some(view) = &mut self.visible {
            view.lanes = if self.lanes_shown && !view.rerouting {
                self.lane_groups
                    .iter()
                    .find(|(i, _)| Some(*i) == self.lane_index)
                    .map(|(_, group)| group.clone())
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            let turn = self
                .current
                .and_then(|id| self.turns.iter().find(|(i, _)| *i == id))
                .map(|(_, turn)| turn);
            let kind = turn.and_then(|turn| turn.kind);
            view.maneuver_type = kind.and_then(maneuver_type);
            view.roundabout_exit = kind.filter(|n| (28..=46).contains(n)).map(|n| n - 27);
            view.instruction = turn.and_then(|turn| turn.instruction.clone());
            view.road = turn
                .and_then(|turn| turn.road.clone())
                .or_else(|| self.current_road.clone());
        }
        Ok(before != self.visible)
    }

    fn summary(&mut self, m: &Message) -> Result<(), Error> {
        let status = field(m, 1, bytes)?.map(u8::from_be_bytes);
        match status {
            // Ended, arrived, or no longer supplying turn-by-turn guidance.
            Some(0 | 2 | 3 | 4) => {
                *self = Self::default();
                return Ok(());
            }
            Some(5) => {
                *self = Self {
                    visible: Some(Guidance {
                        rerouting: true,
                        ..Guidance::default()
                    }),
                    ..Self::default()
                };
                return Ok(());
            }
            Some(1 | 6) | None => {}
            Some(_) => return Ok(()),
        }

        let road = field(m, 3, text)?;
        let destination = field(m, 4, text)?;
        let eta = field(m, 5, bytes)?.map(u64::from_be_bytes);
        let remaining_time = field(m, 6, bytes)?.map(u64::from_be_bytes);
        let remaining_distance = field(m, 7, bytes)?.map(u32::from_be_bytes);
        let offset = field(m, 21, bytes)?.map(i16::from_be_bytes);
        if offset.is_some_and(|minutes| !(-840..=840).contains(&minutes)) {
            return Err(Error::Bounds);
        }
        let distance = field(m, 10, bytes)?.map(u32::from_be_bytes);
        let count = field(m, 14, bytes)?.map(u16::from_be_bytes);
        let lane_index = field(m, 16, bytes)?.map(u16::from_be_bytes);
        let lane_count = field(m, 17, bytes)?.map(u16::from_be_bytes);
        let lanes_shown = field(m, 18, |v| match v {
            [0] => Ok(false),
            [1] => Ok(true),
            _ => Err(Error::Malformed),
        })?;
        let current = field(m, 13, |list| {
            let (indices, remainder) = list.as_chunks::<2>();
            if !remainder.is_empty() {
                return Err(Error::Bounds);
            }
            Ok(indices.first().copied().map(u16::from_be_bytes))
        })?;

        if status.is_none() && self.visible.as_ref().is_none_or(|view| view.rerouting) {
            return Ok(());
        }
        if let (Some(next), Some(previous)) = (
            &destination,
            self.visible
                .as_ref()
                .and_then(|view| view.destination.as_ref()),
        ) && next.as_ref() != Some(previous)
        {
            // Some apps replace the route without first publishing an idle state.
            *self = Self::default();
        }
        if let Some(count) = lane_count {
            self.lane_groups.retain(|(index, _)| *index < count);
        }
        self.lane_index = lane_index
            .or(self.lane_index)
            .filter(|index| lane_count.is_none_or(|count| *index < count));
        if let Some(shown) = lanes_shown {
            self.lanes_shown = shown;
        }
        let view = self.visible.get_or_insert_with(Guidance::default);
        view.rerouting = false;
        if let Some(value) = road {
            self.current_road = value;
        }
        if let Some(value) = destination {
            view.destination = value;
        }
        if let Some(value) = eta.filter(|value| (1..=253_402_300_799).contains(value)) {
            view.eta_unix_seconds = Some(value);
        }
        if let Some(seconds) = remaining_time {
            view.remaining_time_seconds = u32::try_from(seconds).ok();
        }
        if let Some(meters) = remaining_distance {
            view.remaining_distance_meters = Some(meters);
        }
        if let Some(value) = offset {
            view.destination_offset_minutes = Some(value);
        }
        if let Some(count) = count {
            self.turns.retain(|(index, _)| *index < count);
        }
        let next_index = current
            .unwrap_or(self.current)
            .filter(|id| count.is_none_or(|limit| *id < limit));
        if next_index != self.current {
            self.current = next_index;
            view.distance_meters = None;
        }
        if let Some(value) = distance {
            view.distance_meters = Some(value);
        }
        Ok(())
    }

    fn lanes(&mut self, m: &Message) -> Result<(), Error> {
        let index = field(m, 1, bytes)?
            .map(u16::from_be_bytes)
            .ok_or(Error::Malformed)?;
        let mut lanes = Vec::new();
        for group in m.parameters.iter().filter(|p| p.id == 2) {
            if lanes.len() == 12 {
                return Err(Error::Bounds);
            }
            let lane = Message {
                id: LANES,
                parameters: super::csm::decode_parameters(&group.value)?,
            };
            let position = field(&lane, 0, bytes)?
                .map(u16::from_be_bytes)
                .unwrap_or(lanes.len() as u16);
            let highlighted = field(&lane, 3, bytes)?.map(i16::from_be_bytes);
            let mut arrows = Vec::new();
            for parameter in lane.parameters.iter().filter(|p| p.id == 2) {
                let angle = i16::from_be_bytes(bytes(&parameter.value)?);
                if arrows.len() == 8 || !(-360..=360).contains(&angle) {
                    return Err(Error::Bounds);
                }
                arrows.push((angle, highlighted == Some(angle)));
            }
            lanes.push((position, arrows));
        }
        lanes.sort_by_key(|(position, _)| *position);
        if lanes.windows(2).any(|pair| pair[0].0 == pair[1].0) {
            return Err(Error::Malformed);
        }
        self.lane_groups.retain(|(i, _)| *i != index);
        if self.lane_groups.len() >= usize::from(TURN_LIMIT)
            && let Some(slot) = self
                .lane_groups
                .iter()
                .position(|(i, _)| Some(*i) != self.lane_index)
        {
            self.lane_groups.remove(slot);
        }
        if lanes.iter().all(|(_, arrows)| arrows.is_empty()) {
            lanes.clear();
        }
        self.lane_groups
            .push_back((index, lanes.into_iter().map(|(_, arrows)| arrows).collect()));
        Ok(())
    }

    fn maneuver(&mut self, m: &Message) -> Result<(), Error> {
        let index = field(m, 1, bytes)?
            .map(u16::from_be_bytes)
            .ok_or(Error::Malformed)?;
        let instruction = field(m, 2, text)?;
        let kind = field(m, 3, bytes)?.map(u8::from_be_bytes);
        let road = field(m, 4, text)?;
        if instruction.is_none() && road.is_none() && kind.is_none() {
            return Ok(());
        }
        let mut turn = self
            .turns
            .iter()
            .position(|(id, _)| *id == index)
            .and_then(|slot| self.turns.remove(slot))
            .map(|(_, turn)| turn)
            .unwrap_or_default();
        if let Some(value) = kind {
            turn.kind = Some(value);
        }
        if let Some(value) = instruction {
            turn.instruction = value;
        }
        if let Some(value) = road {
            turn.road = value;
        }
        if self.turns.len() == usize::from(TURN_LIMIT)
            && let Some(oldest) = self
                .turns
                .iter()
                .position(|(id, _)| Some(*id) != self.current)
        {
            self.turns.remove(oldest);
        }
        self.turns.push_back((index, turn));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(id: u16, parameters: Vec<Parameter>) -> Message {
        Message { id, parameters }
    }

    #[test]
    fn snapshots_keep_route_totals_and_display_only_the_selected_turn() {
        let mut route = Route::default();
        let turn = |index, kind| {
            msg(
                MANEUVER,
                vec![
                    Parameter::new(1, u16::to_be_bytes(index)),
                    Parameter::new(3, [kind]),
                ],
            )
        };
        route.update(&turn(4, 30)).unwrap();
        route.update(&turn(5, 49)).unwrap();
        let active = msg(
            UPDATE,
            vec![
                Parameter::new(1, [1]),
                Parameter::string(4, "Office").unwrap(),
                Parameter::new(6, 0_u64.to_be_bytes()),
                Parameter::new(7, 12000_u32.to_be_bytes()),
                Parameter::new(10, 55_u32.to_be_bytes()),
                Parameter::new(13, [0, 4]),
            ],
        );
        route.update(&active).unwrap();
        let data = route.visible.as_ref().unwrap();
        assert_eq!(
            (data.maneuver_type, data.roundabout_exit),
            (Some("roundabout"), Some(3))
        );
        assert_eq!(data.distance_meters, Some(55));
        assert_eq!(data.remaining_distance_meters, Some(12000));
        assert_eq!(data.remaining_time_seconds, Some(0));
        route
            .update(&msg(UPDATE, vec![Parameter::new(13, [0, 5])]))
            .unwrap();
        let data = route.visible.as_ref().unwrap();
        assert_eq!(
            (data.maneuver_type, data.roundabout_exit),
            (Some("slightLeft"), None)
        );
        assert_eq!(data.remaining_distance_meters, Some(12000));
        route.update(&turn(5, 255)).unwrap();
        assert_eq!(route.visible.as_ref().unwrap().maneuver_type, None);
        route
            .update(&msg(UPDATE, vec![Parameter::new(4, [0])]))
            .unwrap();
        assert_eq!(route.visible, Some(Guidance::default()));
        route.update(&active).unwrap();
        route
            .update(&msg(UPDATE, vec![Parameter::new(1, [5])]))
            .unwrap();
        let data = route.visible.as_ref().unwrap();
        assert!(data.rerouting);
        assert_eq!(data.remaining_time_seconds, None);
        assert_eq!(data.remaining_distance_meters, None);
    }

    #[test]
    fn indexed_maneuvers_may_arrive_before_a_route_or_after_a_summary() {
        let mut route = Route::default();
        let turn = |index: u16, name| {
            msg(
                MANEUVER,
                vec![
                    Parameter::new(1, index.to_be_bytes()),
                    Parameter::string(2, name).unwrap(),
                ],
            )
        };
        assert!(!route.update(&turn(2, "Keep left")).unwrap());
        let active = msg(
            UPDATE,
            vec![
                Parameter::new(1, [1]),
                Parameter::string(3, "Current road").unwrap(),
                Parameter::string(4, "Museum").unwrap(),
                Parameter::new(5, 1800000000_u64.to_be_bytes()),
                Parameter::new(21, (-90_i16).to_be_bytes()),
                Parameter::new(10, 200_u32.to_be_bytes()),
                Parameter::new(13, [0, 2, 0, 3]),
            ],
        );
        assert!(route.update(&active).unwrap());
        let initial = route.visible.clone().unwrap();
        assert_eq!(initial.instruction.as_deref(), Some("Keep left"));
        assert_eq!(initial.road.as_deref(), Some("Current road"));
        assert_eq!(initial.destination.as_deref(), Some("Museum"));
        assert_eq!(initial.distance_meters, Some(200));
        assert_eq!(initial.eta_unix_seconds, Some(1800000000));
        assert_eq!(initial.destination_offset_minutes, Some(-90));
        assert!(!route.update(&active).unwrap());
        assert!(!route.update(&turn(3, "Turn right")).unwrap());
        assert!(
            route
                .update(&msg(UPDATE, vec![Parameter::new(13, [0, 3])]))
                .unwrap()
        );
        assert_eq!(
            route.visible.as_ref().unwrap().instruction.as_deref(),
            Some("Turn right")
        );
        assert_eq!(route.visible.as_ref().unwrap().distance_meters, None);
        let patch = msg(
            MANEUVER,
            vec![
                Parameter::new(1, [0, 3]),
                Parameter::string(4, "Next road").unwrap(),
            ],
        );
        assert!(route.update(&patch).unwrap());
        assert_eq!(
            route.visible.as_ref().unwrap().road.as_deref(),
            Some("Next road")
        );
        assert_eq!(
            route.visible.as_ref().unwrap().instruction.as_deref(),
            Some("Turn right")
        );
        assert!(
            route
                .update(&msg(UPDATE, vec![Parameter::new(1, [5])]))
                .unwrap()
        );
        assert_eq!(
            route.visible,
            Some(Guidance {
                rerouting: true,
                ..Default::default()
            })
        );
        assert!(
            route
                .update(&msg(
                    UPDATE,
                    vec![Parameter::new(1, [1]), Parameter::new(13, [0, 3])]
                ))
                .unwrap()
        );
        assert_eq!(route.visible, Some(Guidance::default()));
        route.update(&active).unwrap();
        route
            .update(&msg(UPDATE, vec![Parameter::new(5, 0_u64.to_be_bytes())]))
            .unwrap();
        assert_eq!(
            route.visible.as_ref().unwrap().eta_unix_seconds,
            Some(1800000000)
        );
        route
            .update(&msg(
                UPDATE,
                vec![Parameter::string(4, "New destination").unwrap()],
            ))
            .unwrap();
        assert_eq!(
            route.visible,
            Some(Guidance {
                destination: Some("New destination".into()),
                ..Default::default()
            })
        );
        for state in [2, 0] {
            route.update(&active).unwrap();
            assert!(
                route
                    .update(&msg(UPDATE, vec![Parameter::new(1, [state])]))
                    .unwrap()
            );
            assert_eq!(route, Route::default());
        }
    }

    #[test]
    fn only_selected_visible_lanes_survive_until_rerouting_or_stop() {
        let mut route = Route::default();
        let lane = |order: u16, angles: &[i16], recommended: i16| {
            let mut params = vec![
                Parameter::new(0, order.to_be_bytes()),
                Parameter::new(3, recommended.to_be_bytes()),
            ];
            params.extend(angles.iter().map(|a| Parameter::new(2, a.to_be_bytes())));
            Parameter::group(2, &params).unwrap()
        };
        let group = msg(
            LANES,
            vec![
                Parameter::new(1, 2_u16.to_be_bytes()),
                lane(1, &[0, 90], 90),
                lane(0, &[-90], 0),
            ],
        );
        assert!(!route.update(&group).unwrap());
        let selecting = msg(
            UPDATE,
            vec![
                Parameter::new(1, [1]),
                Parameter::new(16, 2_u16.to_be_bytes()),
                Parameter::new(17, 3_u16.to_be_bytes()),
                Parameter::new(18, [1]),
            ],
        );
        route.update(&selecting).unwrap();
        assert_eq!(
            route.visible.as_ref().unwrap().lanes,
            vec![vec![(-90, false)], vec![(0, false), (90, true)]]
        );
        let mut duplicate_position = group.clone();
        duplicate_position.parameters.push(lane(1, &[180], 180));
        let before = route.clone();
        assert!(route.update(&duplicate_position).is_err());
        assert_eq!(route, before);
        for field in [
            Parameter::new(18, [0]),
            Parameter::new(16, 1_u16.to_be_bytes()),
        ] {
            route.update(&msg(UPDATE, vec![field])).unwrap();
            assert!(route.visible.as_ref().unwrap().lanes.is_empty());
            route.update(&selecting).unwrap();
        }
        route
            .update(&msg(UPDATE, vec![Parameter::new(1, [5])]))
            .unwrap();
        route.update(&selecting).unwrap();
        assert!(route.visible.as_ref().unwrap().lanes.is_empty());
    }

    #[test]
    fn unsupported_components_and_malformed_updates_preserve_valid_route() {
        let mut route = Route::default();
        route
            .update(&msg(
                UPDATE,
                vec![
                    Parameter::new(1, [1]),
                    Parameter::string(3, "Original").unwrap(),
                ],
            ))
            .unwrap();
        let before = route.clone();
        assert!(
            !route
                .update(&msg(
                    UPDATE,
                    vec![Parameter::new(0, [0, 2]), Parameter::new(1, [0])]
                ))
                .unwrap()
        );
        for bad in [
            Parameter::new(13, [0]),
            Parameter::new(4, [1, 0]),
            Parameter::new(10, [7]),
        ] {
            assert!(
                route
                    .update(&msg(
                        UPDATE,
                        vec![Parameter::string(3, "Partial").unwrap(), bad]
                    ))
                    .is_err()
            );
            assert_eq!(route, before);
        }
        for id in 0..TURN_LIMIT + 2 {
            route
                .update(&msg(
                    MANEUVER,
                    vec![
                        Parameter::new(1, id.to_be_bytes()),
                        Parameter::string(2, "Future").unwrap(),
                    ],
                ))
                .unwrap();
        }
        assert_eq!(route.turns.len(), usize::from(TURN_LIMIT));
        assert_eq!(route.visible, before.visible);
        let component = display_component().unwrap();
        let fields = super::super::csm::decode_parameters(&component.value).unwrap();
        assert_eq!(component.id, 30);
        assert!(fields.contains(&Parameter::new(7, TEXT_LIMIT.to_be_bytes())));
        assert!(fields.contains(&Parameter::new(8, TURN_LIMIT.to_be_bytes())));
    }
}
