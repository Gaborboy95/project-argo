//! Request-gated iAP2 vehicle status. The projected phone keeps its own GPS.
use super::{
    Error,
    csm::{Message, Parameter},
};
use tokio::sync::watch;

const START: u16 = 0xa100;
const UPDATE: u16 = 0xa101;
const STOP: u16 = 0xa102;

#[derive(Default)]
pub struct VehicleStatus {
    temperature: Option<watch::Receiver<Option<i16>>>,
    subscribed: bool,
}
impl VehicleStatus {
    pub fn new(temperature: Option<watch::Receiver<Option<i16>>>) -> Self {
        Self {
            temperature,
            subscribed: false,
        }
    }

    pub fn advertise(&self, identity: &mut Message) -> Result<(), Error> {
        if self.temperature.is_some() {
            for (field, messages) in [(6, &[UPDATE][..]), (7, &[START, STOP][..])] {
                let list = identity
                    .parameters
                    .iter_mut()
                    .find(|p| p.id == field)
                    .ok_or(Error::Malformed)?;
                list.value
                    .extend(messages.iter().copied().flat_map(u16::to_be_bytes));
            }
            identity.parameters.push(Parameter::group(
                21,
                &[
                    Parameter::new(0, 0u16.to_be_bytes()),
                    Parameter::string(1, "Argo vehicle")?,
                    Parameter::new(4, []),
                ],
            )?);
        }
        Ok(())
    }

    /// A phone can reject just the optional vehicle component and ask for
    /// identification again. All other rejection reasons retain their meaning.
    pub fn withdraw_if_rejected(&mut self, reply: &Message, identity: &mut Message) -> bool {
        if self.temperature.is_none()
            || reply.id != super::csm::IDENTIFICATION_REJECTED
            || reply.parameters != [Parameter::new(21, [])]
        {
            return false;
        }
        self.temperature = None;
        self.subscribed = false;
        identity.parameters.retain(|p| p.id != 21);
        for list in identity
            .parameters
            .iter_mut()
            .filter(|p| matches!(p.id, 6 | 7))
        {
            let (messages, _) = list.value.as_chunks::<2>();
            list.value = messages
                .iter()
                .copied()
                .filter(|id| !matches!(u16::from_be_bytes(*id), START | UPDATE | STOP))
                .flatten()
                .collect();
        }
        true
    }

    pub fn observe(&mut self, message: &Message) -> bool {
        let Some(rx) = &mut self.temperature else {
            return false;
        };
        if !message.parameters.is_empty() {
            return false;
        }
        match message.id {
            START => {
                self.subscribed = true;
                rx.mark_changed();
            }
            STOP => self.subscribed = false,
            _ => return false,
        }
        true
    }

    /// Cancelling the wait leaves the most recent value available to the link.
    pub async fn changed(&mut self) -> Option<Message> {
        let Some(rx) = self.temperature.as_mut().filter(|_| self.subscribed) else {
            return std::future::pending().await;
        };
        if rx.changed().await.is_err() {
            self.temperature = None;
            return None;
        }
        let value = *rx.borrow_and_update();
        value.map(|temperature| Message {
            id: UPDATE,
            parameters: vec![Parameter::new(4, temperature.to_be_bytes())],
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::{Duration, timeout};
    #[test]
    fn component_rejection_removes_only_our_optional_fields_once() {
        let (_tx, rx) = watch::channel(None);
        let mut status = VehicleStatus::new(Some(rx));
        let original = Message {
            id: super::super::csm::IDENTIFICATION,
            parameters: vec![
                Parameter::new(6, 0x5200u16.to_be_bytes()),
                Parameter::new(7, 0x5201u16.to_be_bytes()),
            ],
        };
        let mut identity = original.clone();
        status.advertise(&mut identity).unwrap();
        assert_eq!(identity.one(6).unwrap(), [0x52, 0, 0xa1, 1]);
        assert_eq!(identity.one(7).unwrap(), [0x52, 1, 0xa1, 0, 0xa1, 2]);
        let mut rejection = Message {
            id: super::super::csm::IDENTIFICATION_REJECTED,
            parameters: vec![Parameter::new(21, []), Parameter::new(1, [])],
        };
        assert!(!status.withdraw_if_rejected(&rejection, &mut identity));
        rejection.parameters.pop();
        assert!(status.withdraw_if_rejected(&rejection, &mut identity));
        assert_eq!(identity, original);
        assert!(!status.withdraw_if_rejected(&rejection, &mut identity));
        assert!(!status.observe(&Message::empty(START)));
    }

    #[tokio::test(start_paused = true)]
    async fn status_waits_for_subscription_and_for_fresh_data() {
        let (tx, rx) = watch::channel(Some(-5));
        let mut status = VehicleStatus::new(Some(rx));
        assert!(
            timeout(Duration::from_secs(1), status.changed())
                .await
                .is_err()
        );
        assert!(status.observe(&Message::empty(START)));
        let bytes = status.changed().await.unwrap().encode().unwrap();
        assert_eq!(bytes, [0x40, 0x40, 0, 12, 0xa1, 1, 0, 6, 0, 4, 0xff, 0xfb]);
        tx.send_replace(Some(17));
        assert_eq!(status.changed().await.unwrap().one(4).unwrap(), [0, 17]);
        assert!(status.observe(&Message::empty(STOP)));
        tx.send_replace(None);
        assert!(
            timeout(Duration::from_secs(1), status.changed())
                .await
                .is_err()
        );
        status.observe(&Message::empty(START));
        assert_eq!(status.changed().await, None);
        assert!(
            timeout(Duration::from_secs(1), status.changed())
                .await
                .is_err()
        );
    }
}
