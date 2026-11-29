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
    Parameter::group(30, &fields)
}

pub fn advertise(identity: &mut Message) -> Result<(), Error> {
    for (id, messages) in [(6, [START, STOP]), (7, [UPDATE, MANEUVER])] {
        let list = identity
            .parameters
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or(Error::Malformed)?;
        list.value
            .extend(messages.into_iter().flat_map(u16::to_be_bytes));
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

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize)]
pub struct Guidance {
    pub rerouting: bool,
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
    // The phone can send turn descriptions before selecting the current index.
    turns: VecDeque<(u16, Maneuver)>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct Maneuver {
    instruction: Option<String>,
    road: Option<String>,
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
            _ => return Err(Error::Unsupported),
        }
        if let Some(view) = &mut self.visible {
            let turn = self
                .current
                .and_then(|id| self.turns.iter().find(|(i, _)| *i == id))
                .map(|(_, turn)| turn);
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
        let offset = field(m, 21, bytes)?.map(i16::from_be_bytes);
        if offset.is_some_and(|minutes| !(-840..=840).contains(&minutes)) {
            return Err(Error::Bounds);
        }
        let distance = field(m, 10, bytes)?.map(u32::from_be_bytes);
        let count = field(m, 14, bytes)?.map(u16::from_be_bytes);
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
        if let (Some(Some(next)), Some(previous)) = (
            &destination,
            self.visible
                .as_ref()
                .and_then(|view| view.destination.as_ref()),
        ) && next != previous
        {
            // Some apps replace the route without first publishing an idle state.
            *self = Self::default();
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

    fn maneuver(&mut self, m: &Message) -> Result<(), Error> {
        let index = field(m, 1, bytes)?
            .map(u16::from_be_bytes)
            .ok_or(Error::Malformed)?;
        let instruction = field(m, 2, text)?;
        let road = field(m, 4, text)?;
        if instruction.is_none() && road.is_none() {
            return Ok(());
        }
        let mut turn = self
            .turns
            .iter()
            .position(|(id, _)| *id == index)
            .and_then(|slot| self.turns.remove(slot))
            .map(|(_, turn)| turn)
            .unwrap_or_default();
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
        assert!(!fields.iter().any(|p| p.id == 7 || p.id == 8));
    }
}
