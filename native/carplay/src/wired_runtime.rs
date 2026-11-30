//! Foreground wired transport preparation for the shared CarPlay session runtime.
pub use crate::session_runtime::{Options, pairing_directory, stopped};
use crate::{
    link::LinkClient,
    protocol::{
        self, csm, ncm,
        receiver::{AudioOptions, CaptureSource, Display},
        usb_mux, usbmux, wired,
    },
    runtime_control::SessionTransport,
    session_runtime::Owner,
};
use std::{
    net::{IpAddr, SocketAddr},
    time::Duration,
};
use tokio::sync::watch;
type Result<T> = crate::session_runtime::Result<T>;

pub fn parse_options(args: &[String]) -> Result<Options> {
    if args.len() != 4
        && !(matches!(args.len(), 6 | 8)
            && args[4] == "--audio"
            && (args.len() == 6 || args[6] == "--microphone"))
    {
        return Err("Expected WIDTH HEIGHT WIDTH_MM HEIGHT_MM [--audio PULSE_SINK [--microphone PULSE_SOURCE]]".into());
    }
    let audio = if args.len() >= 6 {
        if !cfg!(feature = "linux-audio")
            || args[5].is_empty()
            || args[5].len() > 128
            || !args[5]
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
        {
            return Err(
                "Audio requires linux-audio and a valid selected PulseAudio sink name".into(),
            );
        }
        Some(AudioOptions {
            sink: Some(args[5].clone()),
            input: if args.len() == 8 {
                Some(args[7].clone())
            } else {
                std::env::var("ARGO_CARPLAY_MICROPHONE").ok()
            }
            .map(CaptureSource::Device),
        })
    } else {
        None
    };
    if let Some(source) = audio
        .as_ref()
        .and_then(|audio| audio.input.as_ref())
        .and_then(CaptureSource::device)
        && (source.is_empty()
            || source.len() > 256
            || !source
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)))
    {
        return Err("Invalid CarPlay microphone source".into());
    }
    let display = Display {
        width: args[0].parse()?,
        height: args[1].parse()?,
        width_mm: args[2].parse()?,
        height_mm: args[3].parse()?,
        fps: 30,
        right_hand_drive: false,
        appearance: Default::default(),
        view_insets: [0; 4],
        safe_insets: [0; 4],
    };
    display.validate()?;
    Ok(Options { display, audio })
}

/// One session, with cleanup completed before the supervisor retries.
pub async fn run(
    options: Options,
    pairing_directory: std::path::PathBuf,
    link: LinkClient,
    stop: watch::Receiver<bool>,
) -> Result<bool> {
    run_with_options(move || Ok(options.clone()), pairing_directory, link, stop).await
}

/// Read the latest dashboard/preferences only when a phone starts AirPlay.
/// A pending USB preparation must not freeze the preceding window geometry.
pub async fn run_with_options<F>(
    options: F,
    pairing_directory: std::path::PathBuf,
    link: LinkClient,
    stop: watch::Receiver<bool>,
) -> Result<bool>
where
    F: Fn() -> std::io::Result<Options> + Send + 'static,
{
    run_selected(options, pairing_directory, link, stop, None, false, None).await
}

/// A handover pins all device opens to the serial observed before releasing Wi-Fi.
pub async fn run_selected<F>(
    options: F,
    pairing_directory: std::path::PathBuf,
    link: LinkClient,
    mut stop: watch::Receiver<bool>,
    serial: Option<&str>,
    managed_lease: bool,
    progress: Option<watch::Sender<crate::session_runtime::Progress>>,
) -> Result<bool>
where
    F: Fn() -> std::io::Result<Options> + Send + 'static,
{
    let owner = Owner::claim().await?;
    if *stop.borrow() {
        return Ok(false);
    }
    ncm::expose_phone(serial).await?;
    let prepare = async {
        // A failed cable handover should return to the selected wireless phone.
        let attempts = if serial.is_some() { 15 } else { 600 };
        for attempt in 0..attempts {
            let _ = ncm::expose_phone(serial).await;
            if ncm::select_phone(serial, managed_lease).await.is_ok() {
                return Ok::<_, protocol::Error>(());
            }
            if attempt == 0 {
                eprintln!(
                    "USB configuration lease required. Owner PID: {}",
                    std::process::id()
                );
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        Err(protocol::Error::Timeout)
    };
    tokio::select! { result = prepare => result?, _=stopped(&mut stop)=>return Ok(false) }
    let mut bridge = tokio::select! {
        result = ncm::Bridge::start_for(serial) => result?,
        _ = stopped(&mut stop) => return Ok(false),
    };
    eprintln!("Phone USB network ready on {}", bridge.interface);
    let result = async {
        let session = owner
            .bind(SocketAddr::V6(bridge.address), pairing_directory)
            .await?;
        let mut session = if let Some(progress) = progress {
            session.with_progress(progress)
        } else {
            session
        };
        let configuration = wired::Configuration {
            identity: csm::AccessoryIdentity {
                name: "Argo".into(),
                model: "LattePanda Mu".into(),
                manufacturer: "Argo".into(),
                serial: "argo-development".into(),
                firmware: "0.1.0".into(),
                hardware: "1".into(),
                language: "en".into(),
                usb_interface: bridge.usb_interface,
            },
            start_session: csm::StartSession {
                transport: csm::SessionTransport::Wired {
                    address: IpAddr::V6(*bridge.address.ip()),
                },
                port: session.address()?.port(),
                device_identifier: session.identity_identifier().into(),
                public_key: session.public_key()?,
                source_version: crate::protocol::receiver::SOURCE_VERSION.into(),
            },
        };
        let mux = tokio::select! {
            value = usb_mux::UsbMux::start_for(serial) => value?,
            _ = stopped(&mut stop) => return Ok(false),
        };
        eprintln!("Local CarPlay USB multiplexer ready");
        let result = async {
            let carkit = tokio::select! {
                value = usbmux::open_local_carkit(&mux) => value?,
                _ = stopped(&mut stop) => return Ok(false),
            };
            let device_id = usb_device_id(&mux.udid);
            let wired_link = link.clone();
            let temperature = session.enable_vehicle_status();
            session
                .run_with_metadata(
                    options,
                    link,
                    device_id,
                    SessionTransport::Usb,
                    stop,
                    move |cancel, state, metadata| async move {
                        wired::run_with_updates(
                            carkit,
                            &wired_link,
                            configuration,
                            cancel,
                            state,
                            crate::protocol::now_playing::SessionChannels {
                                metadata: Some(metadata),
                                outside_temperature: Some(temperature),
                            },
                        )
                        .await
                        .map_err(|e| e.to_string())
                    },
                    async { format!("USB network ended: {:?}", bridge.ended().await) },
                )
                .await
        }
        .await;
        mux.close().await;
        result
    }
    .await;
    bridge.close().await;
    result
}

fn usb_device_id(udid: &str) -> String {
    openssl::sha::sha256(udid.as_bytes())[..16]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub struct CablePhone {
    pub serial: String,
    pub id: String,
}

fn linked_cable(serial: &str, linked: &[String]) -> Option<CablePhone> {
    let id = usb_device_id(&usb_mux::phone_udid(serial).ok()?);
    linked.contains(&id).then(|| CablePhone {
        serial: serial.to_owned(),
        id,
    })
}

/// Read USB inventory only; never open a device or change its configuration here.
pub async fn attached_linked_phone(linked: &[String]) -> Option<CablePhone> {
    let phone = ncm::one_phone().await.ok()?;
    linked_cable(phone.serial_number()?, linked)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session_runtime::{accept_options, claim_runtime};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::net::{TcpListener, TcpStream, UnixListener};

    #[test]
    fn handover_matches_only_the_explicit_normalized_usb_identity() {
        let serial = "000000010000000000000001";
        let known = vec!["7ef8b163237cef808fbe82ae167a3956".to_owned()];
        assert_eq!(linked_cable(serial, &known).unwrap().serial, serial);
        assert!(linked_cable("000000010000000000000002", &known).is_none());
        assert!(linked_cable(serial, &[]).is_none());
        assert!(linked_cable("invalid", &known).is_none());
    }

    #[tokio::test]
    async fn airplay_accept_snapshots_latest_options_and_freezes_the_connected_session() {
        let initial = parse_options(&["1280", "720", "200", "112"].map(String::from)).unwrap();
        let (settings, selection) = watch::channel(initial.clone());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let requested = calls.clone();
        let accepting = tokio::spawn(accept_options(listener, move || {
            requested.fetch_add(1, Ordering::SeqCst);
            Ok(selection.borrow().clone())
        }));
        tokio::task::yield_now().await;
        assert_eq!(calls.load(Ordering::SeqCst), 0);

        let mut portrait = initial.clone();
        portrait.display = portrait.display.for_viewport(600.0, 680.0, 64.0);
        settings.send_replace(portrait.clone());
        let _phone = TcpStream::connect(address).await.unwrap();
        let (_socket, frozen) = accepting.await.unwrap().unwrap();
        assert_eq!(frozen.display.view_insets, portrait.display.view_insets);
        assert_eq!(frozen.display.safe_insets, portrait.display.safe_insets);
        assert_ne!(frozen.display.view_insets, initial.display.view_insets);
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        settings.send_replace(initial);
        assert_eq!(frozen.display.view_insets, portrait.display.view_insets);
        assert_eq!(frozen.display.safe_insets, portrait.display.safe_insets);
        assert_eq!(calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test(start_paused = true)]
    async fn absent_phone_times_out_without_reading_or_freezing_options() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let requested = calls.clone();
        let accepting = tokio::spawn(accept_options(listener, move || {
            requested.fetch_add(1, Ordering::SeqCst);
            parse_options(&["1280", "720", "200", "112"].map(String::from))
                .map_err(std::io::Error::other)
        }));
        tokio::task::yield_now().await;
        tokio::time::advance(Duration::from_secs(41)).await;
        assert_eq!(
            accepting.await.unwrap().err().unwrap().kind(),
            std::io::ErrorKind::TimedOut
        );
        assert_eq!(calls.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn ownership_refuses_competitors_and_recovers_only_dead_sockets() {
        let root = std::env::temp_dir().join(format!(
            "argo-carplay-owner-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let owner = claim_runtime(&root).await.unwrap();
        assert!(claim_runtime(&root).await.is_err());
        drop(owner);
        let path = root.join("carplay-control.sock");
        let listener = UnixListener::bind(&path).unwrap();
        assert!(claim_runtime(&root).await.is_err());
        assert!(path.exists());
        drop(listener);
        let owner = claim_runtime(&root).await.unwrap();
        assert!(!path.exists());
        drop(owner);
        std::fs::write(&path, b"retain").unwrap();
        assert!(claim_runtime(&root).await.is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"retain");
        std::fs::remove_dir_all(root).unwrap();
    }
    #[tokio::test]
    async fn stop_is_observed_even_if_sent_before_waiting() {
        let (send, mut receive) = watch::channel(false);
        send.send_replace(true);
        tokio::time::timeout(Duration::from_millis(50), stopped(&mut receive))
            .await
            .unwrap();
    }
    #[cfg(feature = "linux-audio")]
    #[test]
    fn explicit_microphone_requires_audio_and_valid_source() {
        let args = [
            "1280",
            "720",
            "200",
            "112",
            "--audio",
            "sink",
            "--microphone",
            "source",
        ]
        .map(String::from);
        assert_eq!(
            parse_options(&args)
                .unwrap()
                .audio
                .unwrap()
                .input
                .as_ref()
                .and_then(CaptureSource::device),
            Some("source")
        );
        let mut invalid = args.clone();
        invalid[7] = "source;command".into();
        assert!(parse_options(&invalid).is_err());
        assert!(parse_options(&args[..7]).is_err());
        let no_output = ["1280", "720", "200", "112", "--microphone", "source"].map(String::from);
        assert!(parse_options(&no_output).is_err());
    }

    #[test]
    fn rejects_incomplete_and_invalid_display_options() {
        assert!(parse_options(&[]).is_err());
        let args = ["0", "720", "200", "112"].map(String::from);
        assert!(parse_options(&args).is_err());
        let args = ["1280", "720", "200", "112"].map(String::from);
        assert!(parse_options(&args).is_ok());
    }
}
