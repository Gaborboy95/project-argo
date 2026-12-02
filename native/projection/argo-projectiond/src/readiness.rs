//! Attempt-local, sticky readiness, independent of presentation focus.
use std::time::Duration;
use tokio::sync::watch;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum StopReason {
    UserSelection = 1,
    PowerDown = 7,
}

pub(crate) const GOODBYE_TIMEOUT: Duration = Duration::from_secs(2);
#[derive(Clone)]
pub struct Readiness {
    established: watch::Sender<bool>,
    stop: watch::Sender<Option<StopReason>>,
}
impl Default for Readiness {
    fn default() -> Self {
        Self {
            established: watch::channel(false).0,
            stop: watch::channel(None).0,
        }
    }
}
impl Readiness {
    pub(crate) fn authenticated(&self) -> watch::Receiver<Option<StopReason>> {
        self.stop.subscribe()
    }

    /// Abort a pending setup immediately. An authenticated peer gets time for
    /// its encrypted goodbye before the owner tears down the transport.
    pub(crate) async fn until_cancelled<T>(
        &self,
        cancel: &mut watch::Receiver<Option<StopReason>>,
        operation: impl std::future::Future<Output = T>,
    ) -> Option<T> {
        tokio::pin!(operation);
        let reason = tokio::select! { biased;
            result = cancel.wait_for(Option::is_some) =>
                result.ok().and_then(|reason| *reason).unwrap_or(StopReason::PowerDown),
            result = &mut operation => return Some(result),
        };
        if self.stop.receiver_count() != 0 {
            self.stop.send_replace(Some(reason));
            // An in-flight media write can stall before the engine observes stop.
            let _ =
                tokio::time::timeout(GOODBYE_TIMEOUT + Duration::from_millis(250), operation).await;
        }
        None
    }
    /// Only the engine's validated video AV START calls this, never focus/TLS.
    pub fn establish(&self) {
        self.established.send_replace(true);
    }
    pub async fn setup_deadline(&self) {
        let mut ready = self.established.subscribe();
        let established = tokio::select! {
            biased;
            _ = async { let _ = ready.wait_for(|value| *value).await; } => true,
            _ = tokio::time::sleep(std::time::Duration::from_secs(180)) => false,
        };
        if established {
            std::future::pending::<()>().await;
        }
    }
}
