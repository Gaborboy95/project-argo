//! Argo-authored synthetic carkit and remote-coprocessor fixtures. These verify
//! wiring and teardown; they cannot establish real-phone/MFi acceptance.
use argo_carplay::{
    discovery::Discovery,
    link::{LinkClient, LinkConfig},
    protocol::{csm, iap2, now_playing, wired},
};
use std::{net::Ipv4Addr, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt, DuplexStream, duplex},
    net::TcpListener,
    sync::watch,
    time::timeout,
};

fn config() -> wired::Configuration {
    wired::Configuration {
        identity: csm::AccessoryIdentity {
            name: "Argo synthetic".into(),
            model: "Fixture".into(),
            manufacturer: "Argo".into(),
            serial: "test-001".into(),
            firmware: "1".into(),
            hardware: "1".into(),
            language: "en".into(),
            usb_interface: 3,
        },
        start_session: csm::StartSession {
            transport: csm::SessionTransport::Wired {
                address: "fe80::1".parse().unwrap(),
            },
            port: 7000,
            device_identifier: "02:00:00:00:00:01".into(),
            public_key: [8; 32],
            source_version: "1.0".into(),
        },
    }
}

async fn read_frame(socket: &mut DuplexStream) -> iap2::Frame {
    let mut header = [0; 9];
    socket.read_exact(&mut header).await.unwrap();
    let length = u16::from_be_bytes([header[2], header[3]]) as usize;
    let mut bytes = header.to_vec();
    bytes.resize(length, 0);
    socket.read_exact(&mut bytes[9..]).await.unwrap();
    iap2::Frame::decode(&bytes).unwrap()
}

async fn synchronize(phone: &mut DuplexStream, separate_ack: bool) {
    let mut marker = [0; 6];
    phone.read_exact(&mut marker).await.unwrap();
    assert_eq!(marker, iap2::DETECT);
    let hello = read_frame(phone).await;
    let sync = iap2::Synchronization::decode(&hello.payload).unwrap();
    assert_eq!((sync.sessions[0].version, sync.retransmit_ms), (2, 0));
    if separate_ack {
        phone.write_all(&iap2::DETECT).await.unwrap();
    }
    phone
        .write_all(
            &iap2::Frame {
                flags: if separate_ack {
                    iap2::SYN
                } else {
                    iap2::SYN | iap2::ACK
                },
                sequence: 254,
                acknowledgement: hello.sequence,
                session: 0,
                payload: hello.payload,
            }
            .encode()
            .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(read_frame(phone).await.acknowledgement, 254);
    if separate_ack {
        phone
            .write_all(
                &iap2::Frame {
                    flags: iap2::ACK,
                    sequence: 254,
                    acknowledgement: hello.sequence,
                    session: 0,
                    payload: vec![],
                }
                .encode()
                .unwrap(),
            )
            .await
            .unwrap();
    }
}

async fn send(phone: &mut DuplexStream, sequence: u8, message: csm::Message) {
    let bytes = iap2::Frame {
        flags: iap2::ACK,
        sequence,
        acknowledgement: 31,
        session: iap2::CONTROL_SESSION,
        payload: message.encode().unwrap(),
    }
    .encode()
    .unwrap();
    phone.write_all(&bytes).await.unwrap();
}

async fn request_certificate(phone: &mut DuplexStream, metadata: bool) -> Vec<u8> {
    synchronize(phone, false).await;
    send(phone, 255, csm::Message::empty(csm::START_IDENTIFICATION)).await;
    let identity = csm::Message::decode(&read_frame(phone).await.payload).unwrap();
    assert_eq!(identity.id, csm::IDENTIFICATION);
    assert_eq!(identity.one(30).is_ok(), metadata);
    for (parameter, first, last) in [(6, 0x5200_u16, 0x5203_u16), (7, 0x5201, 0x5202)] {
        let (pairs, trailing) = identity.one(parameter).unwrap().as_chunks::<2>();
        assert!(trailing.is_empty());
        let ids: Vec<_> = pairs.iter().copied().map(u16::from_be_bytes).collect();
        assert_eq!(ids.contains(&first), metadata);
        assert_eq!(ids.contains(&last), metadata);
        // LaneGuidanceInformation is sent by the phone and only consumed
        // when the host registered a route display.
        assert_eq!(ids.contains(&0x5204), metadata && parameter == 7);
    }
    send(phone, 0, csm::Message::empty(csm::IDENTIFICATION_ACCEPTED)).await;
    send(phone, 1, csm::Message::empty(csm::REQUEST_CERTIFICATE)).await;
    let cert = csm::Message::decode(&read_frame(phone).await.payload).unwrap();
    assert_eq!(cert.id, csm::CERTIFICATE);
    cert.one(0).unwrap().to_vec()
}

async fn request_signature(phone: &mut DuplexStream, challenge: &[u8]) -> Vec<u8> {
    send(
        phone,
        2,
        csm::Message {
            id: csm::REQUEST_SIGNATURE,
            parameters: vec![csm::Parameter::new(0, challenge)],
        },
    )
    .await;
    let signature = csm::Message::decode(&read_frame(phone).await.payload).unwrap();
    assert_eq!(signature.id, csm::SIGNATURE);
    signature.one(0).unwrap().to_vec()
}

async fn expect_start_session(phone: &mut DuplexStream, sequence: u8) {
    send(
        phone,
        sequence,
        csm::Message {
            id: csm::AVAILABILITY,
            parameters: vec![csm::Parameter::group(0, &[csm::Parameter::new(0, vec![1])]).unwrap()],
        },
    )
    .await;
    assert_eq!(
        csm::Message::decode(&read_frame(phone).await.payload)
            .unwrap()
            .id,
        csm::START_SESSION
    );
}

#[tokio::test]
async fn real_link_client_drives_authentication_before_start_and_cancels_cleanly() {
    wired_handshake(false).await;
}
#[tokio::test]
async fn negotiated_metadata_and_file_transfer_publish_without_interrupting_wired_control() {
    wired_handshake(true).await;
}
async fn wired_handshake(metadata: bool) {
    timeout(Duration::from_secs(3), async {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let link = LinkClient::new(LinkConfig {
            discovery: Discovery::Address(Ipv4Addr::LOCALHOST),
            mfi_port: listener.local_addr().unwrap().port(),
            ..LinkConfig::default()
        })
        .unwrap();
        let mfi = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            assert_eq!(stream.read_u8().await.unwrap(), 1);
            stream.write_all(&[0, 0, 3, 0x30, 1, 0]).await.unwrap();
            assert_eq!(stream.read_u8().await.unwrap(), 2);
            assert_eq!(stream.read_u16().await.unwrap(), 32);
            let mut challenge = [0; 32];
            stream.read_exact(&mut challenge).await.unwrap();
            assert_eq!(challenge, [6; 32]);
            stream.write_all(&[0, 0, 2, 9, 9]).await.unwrap();
        });
        let (host, mut phone) = duplex(65536);
        let (cancel, cancel_rx) = watch::channel(false);
        let (state, mut state_rx) = watch::channel(wired::State::Synchronizing);
        let (updates, mut received_metadata) = watch::channel(now_playing::Metadata::default());
        let (temperature, samples) = watch::channel(Some(-3i16));
        let driver = tokio::spawn(async move {
            wired::run_with_updates(
                host,
                &link,
                config(),
                cancel_rx,
                state,
                now_playing::SessionChannels {
                    metadata: metadata.then_some(updates),
                    outside_temperature: metadata.then_some(samples),
                },
            )
            .await
        });
        assert_eq!(
            request_certificate(&mut phone, metadata).await,
            [0x30, 1, 0]
        );
        assert_eq!(request_signature(&mut phone, &[6; 32]).await, [9, 9]);
        send(&mut phone, 3, csm::Message::empty(csm::AUTH_SUCCEEDED)).await;
        let mut next_sequence = 4;
        if metadata {
            let subscriptions = [
                read_frame(&mut phone).await,
                read_frame(&mut phone).await,
                read_frame(&mut phone).await,
            ];
            assert_eq!(
                csm::Message::decode(&subscriptions[0].payload).unwrap().id,
                now_playing::START
            );
            assert_eq!(
                csm::Message::decode(&subscriptions[1].payload).unwrap().id,
                now_playing::POWER_START
            );
            assert_eq!(
                csm::Message::decode(&subscriptions[2].payload).unwrap().id,
                argo_carplay::protocol::route_guidance::START
            );
            let update = csm::Message {
                id: now_playing::UPDATE,
                parameters: vec![
                    csm::Parameter::group(
                        0,
                        &[
                            csm::Parameter::string(1, "Wired song").unwrap(),
                            csm::Parameter::new(26, [7]),
                        ],
                    )
                    .unwrap(),
                ],
            };
            send(&mut phone, 4, update).await;
            send(
                &mut phone,
                5,
                csm::Message {
                    id: now_playing::POWER_UPDATE,
                    parameters: vec![csm::Parameter::new(6, 73u16.to_be_bytes())],
                },
            )
            .await;
            for (seq, payload, expected) in [
                (6, vec![7, 4], vec![7, 1]),
                (
                    7,
                    {
                        let mut data = vec![7, 0xc0];
                        let mut png = vec![0; 33];
                        png[..8].copy_from_slice(b"\x89PNG\r\n\x1a\n");
                        png[12..16].copy_from_slice(b"IHDR");
                        png[16..20].copy_from_slice(&1u32.to_be_bytes());
                        png[20..24].copy_from_slice(&1u32.to_be_bytes());
                        data.extend(png);
                        data
                    },
                    vec![7, 5],
                ),
            ] {
                phone
                    .write_all(
                        &iap2::Frame {
                            flags: iap2::ACK,
                            sequence: seq,
                            acknowledgement: 31,
                            session: now_playing::FILE_TRANSFER_SESSION,
                            payload,
                        }
                        .encode()
                        .unwrap(),
                    )
                    .await
                    .unwrap();
                let reply = read_frame(&mut phone).await;
                assert_eq!(reply.session, now_playing::FILE_TRANSFER_SESSION);
                assert_eq!(reply.payload, expected);
            }
            received_metadata
                .wait_for(|m| m.media.as_ref().is_some_and(|m| m.artwork_path.is_some()))
                .await
                .unwrap();
            assert_eq!(
                received_metadata
                    .borrow()
                    .media
                    .as_ref()
                    .unwrap()
                    .title
                    .as_deref(),
                Some("Wired song")
            );
            assert_eq!(received_metadata.borrow().battery_percent, Some(73));
            send(
                &mut phone,
                8,
                csm::Message {
                    id: now_playing::UPDATE,
                    parameters: vec![
                        csm::Parameter::group(
                            0,
                            &[csm::Parameter::new(1, b"unterminated".as_slice())],
                        )
                        .unwrap(),
                    ],
                },
            )
            .await;
            send(
                &mut phone,
                9,
                csm::Message {
                    id: argo_carplay::protocol::route_guidance::UPDATE,
                    parameters: vec![
                        csm::Parameter::new(1, [1]),
                        csm::Parameter::string(4, "Wired destination").unwrap(),
                        csm::Parameter::new(16, 2_u16.to_be_bytes()),
                        csm::Parameter::new(18, [1]),
                    ],
                },
            )
            .await;
            received_metadata
                .wait_for(|state| {
                    state
                        .route
                        .visible
                        .as_ref()
                        .and_then(|route| route.destination.as_deref())
                        == Some("Wired destination")
                })
                .await
                .unwrap();
            send(
                &mut phone,
                10,
                csm::Message {
                    id: 0x5204,
                    parameters: vec![
                        csm::Parameter::new(1, 2_u16.to_be_bytes()),
                        csm::Parameter::group(
                            2,
                            &[
                                csm::Parameter::new(0, 0_u16.to_be_bytes()),
                                csm::Parameter::new(2, 0_i16.to_be_bytes()),
                                csm::Parameter::new(2, (-45_i16).to_be_bytes()),
                                csm::Parameter::new(3, (-45_i16).to_be_bytes()),
                            ],
                        )
                        .unwrap(),
                    ],
                },
            )
            .await;
            received_metadata
                .wait_for(|state| {
                    state
                        .route
                        .visible
                        .as_ref()
                        .is_some_and(|route| route.lanes == [vec![(0, false), (-45, true)]])
                })
                .await
                .unwrap();
            next_sequence = 11;
        }
        expect_start_session(&mut phone, next_sequence).await;
        state_rx
            .wait_for(|v| *v == wired::State::StartSessionSent)
            .await
            .unwrap();
        if metadata {
            send(&mut phone, next_sequence + 1, csm::Message::empty(0xa100)).await;
            let update = csm::Message::decode(&read_frame(&mut phone).await.payload).unwrap();
            assert_eq!(update.id, 0xa101);
            assert_eq!(update.one(4).unwrap(), (-3i16).to_be_bytes());
            temperature.send_replace(Some(21));
            let update = csm::Message::decode(&read_frame(&mut phone).await.payload).unwrap();
            assert_eq!(update.one(4).unwrap(), 21i16.to_be_bytes());
            send(&mut phone, next_sequence + 2, csm::Message::empty(0xa102)).await;
        }
        cancel.send(true).unwrap();
        assert!(matches!(
            driver.await.unwrap(),
            Err(wired::Error::Cancelled)
        ));
        assert_eq!(*state_rx.borrow(), wired::State::Closed);
        if metadata {
            for expected in [
                now_playing::STOP,
                now_playing::POWER_STOP,
                argo_carplay::protocol::route_guidance::STOP,
            ] {
                assert_eq!(
                    csm::Message::decode(&read_frame(&mut phone).await.payload)
                        .unwrap()
                        .id,
                    expected
                );
            }
        }
        assert_eq!(phone.read(&mut [0]).await.unwrap(), 0);
        mfi.await.unwrap();
    })
    .await
    .unwrap();
}

#[cfg(feature = "linux-usbmuxd")]
#[path = "support/file_identity.rs"]
mod file_fixture;

#[cfg(feature = "linux-usbmuxd")]
#[tokio::test]
async fn file_identity_wired_session_requires_the_phones_authentication_success() {
    use argo_carplay::file_identity::FileIdentity;
    use openssl::{bn::BigNum, ecdsa::EcdsaSig, nid::Nid, pkcs7::Pkcs7};

    let fixture = file_fixture::Fixture::new();
    let key = file_fixture::ec(Nid::X9_62_PRIME256V1);
    let certificate = fixture.configure(&key, true);
    let identity = FileIdentity::open(&fixture.0).unwrap();
    let link = LinkClient::new(LinkConfig::default())
        .unwrap()
        .with_file_identity(identity);

    for accepted_by_phone in [false, true] {
        timeout(Duration::from_secs(3), async {
            let (host, mut phone) = duplex(65536);
            let (cancel, cancel_rx) = watch::channel(false);
            let (state, state_rx) = watch::channel(wired::State::Synchronizing);
            let link = link.clone();
            let driver =
                tokio::spawn(
                    async move { wired::run(host, &link, config(), cancel_rx, state).await },
                );

            let presented = request_certificate(&mut phone, false).await;
            assert_eq!(presented, certificate);
            let chain = Pkcs7::from_der(&presented).unwrap();
            let certificates = chain.signed().unwrap().certificates().unwrap();
            let public = certificates[0].public_key().unwrap();
            assert!(key.public_eq(&public));

            let mut challenge = [0; 32];
            openssl::rand::rand_bytes(&mut challenge).unwrap();
            let signature = request_signature(&mut phone, &challenge).await;
            assert_eq!(signature.len(), 64);
            let signature = EcdsaSig::from_private_components(
                BigNum::from_slice(&signature[..32]).unwrap(),
                BigNum::from_slice(&signature[32..]).unwrap(),
            )
            .unwrap();
            assert!(
                signature
                    .verify(&challenge, &public.ec_key().unwrap())
                    .unwrap()
            );
            assert_eq!(
                *state_rx.borrow(),
                wired::State::WaitingForAuthenticationResult
            );

            if accepted_by_phone {
                send(&mut phone, 3, csm::Message::empty(csm::AUTH_SUCCEEDED)).await;
                expect_start_session(&mut phone, 4).await;
                cancel.send(true).unwrap();
                assert!(matches!(
                    driver.await.unwrap(),
                    Err(wired::Error::Cancelled)
                ));
            } else {
                send(&mut phone, 3, csm::Message::empty(csm::AUTH_FAILED)).await;
                assert!(matches!(
                    driver.await.unwrap(),
                    Err(wired::Error::Protocol(
                        argo_carplay::protocol::Error::Rejected
                    ))
                ));
            }
            assert_eq!(*state_rx.borrow(), wired::State::Closed);
            assert_eq!(phone.read(&mut [0]).await.unwrap(), 0);
        })
        .await
        .unwrap();
    }
}

#[tokio::test(start_paused = true)]
async fn synchronization_deadline_releases_owned_stream() {
    let link = LinkClient::new(LinkConfig {
        discovery: Discovery::Address(Ipv4Addr::LOCALHOST),
        ..LinkConfig::default()
    })
    .unwrap();
    let (host, mut phone) = duplex(1024);
    let (_cancel, cancel_rx) = watch::channel(false);
    let (state, state_rx) = watch::channel(wired::State::Synchronizing);
    let driver =
        tokio::spawn(async move { wired::run(host, &link, config(), cancel_rx, state).await });
    tokio::task::yield_now().await;
    tokio::time::advance(Duration::from_secs(31)).await;
    assert!(matches!(
        driver.await.unwrap(),
        Err(wired::Error::Protocol(
            argo_carplay::protocol::Error::Timeout
        ))
    ));
    assert_eq!(*state_rx.borrow(), wired::State::Closed);
    let mut rest = Vec::new();
    phone.read_to_end(&mut rest).await.unwrap();
    assert!(rest.starts_with(&iap2::DETECT));
}

#[tokio::test]
async fn unplug_mid_header_closes_without_reconnect_or_mfi_request() {
    let link = LinkClient::new(LinkConfig {
        discovery: Discovery::Address(Ipv4Addr::LOCALHOST),
        ..LinkConfig::default()
    })
    .unwrap();
    let (host, mut phone) = duplex(1024);
    let (_cancel, cancel_rx) = watch::channel(false);
    let (state, state_rx) = watch::channel(wired::State::Synchronizing);
    let driver =
        tokio::spawn(async move { wired::run(host, &link, config(), cancel_rx, state).await });
    phone.write_all(&[0xff, 0x5a, 0]).await.unwrap();
    drop(phone);
    assert!(matches!(driver.await.unwrap(), Err(wired::Error::Io(_))));
    assert_eq!(*state_rx.borrow(), wired::State::Closed);
}

#[tokio::test]
async fn detector_echo_and_separate_syn_then_ack_establish_control() {
    timeout(Duration::from_secs(2), async {
        let link = LinkClient::new(LinkConfig {
            discovery: Discovery::Address(Ipv4Addr::LOCALHOST),
            ..LinkConfig::default()
        })
        .unwrap();
        let (host, mut phone) = duplex(65536);
        let (cancel, cancel_rx) = watch::channel(false);
        let (state, _) = watch::channel(wired::State::Synchronizing);
        let driver =
            tokio::spawn(async move { wired::run(host, &link, config(), cancel_rx, state).await });
        synchronize(&mut phone, true).await;
        send(
            &mut phone,
            255,
            csm::Message::empty(csm::START_IDENTIFICATION),
        )
        .await;
        assert_eq!(
            csm::Message::decode(&read_frame(&mut phone).await.payload)
                .unwrap()
                .id,
            csm::IDENTIFICATION
        );
        cancel.send(true).unwrap();
        assert!(matches!(
            driver.await.unwrap(),
            Err(wired::Error::Cancelled)
        ));
    })
    .await
    .unwrap();
}
