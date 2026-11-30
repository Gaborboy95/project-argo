//! Audio-only AirPlay receiver. Its parent selects the source and supplies focus
//! gain on stdin. PCM stays in an OS pipe from Shairport Sync to GStreamer.
use gstreamer::{self as gst, prelude::*};
use std::{error::Error, io::BufRead, os::fd::AsRawFd, process::Stdio, time::Duration};
use tokio::{net::TcpStream, process::Command, sync::mpsc, time};

type Result<T> = std::result::Result<T, Box<dyn Error>>;

const RECEIVER_NAME: &str = "Argo Music";

fn compatible(version: &str) -> bool {
    ["AirPlay2", "Avahi", "stdout"].iter().all(|required| {
        version
            .split(['-', ' ', '\n'])
            .any(|feature| feature == *required)
    })
}

/// A listening RTSP socket alone does not make the receiver visible on an iPhone.
async fn wait_for_advertisement(port: u16) -> Result<()> {
    let connection = zbus::Connection::system().await?;
    let avahi = zbus::Proxy::new(
        &connection,
        "org.freedesktop.Avahi",
        "/",
        "org.freedesktop.Avahi.Server",
    )
    .await?;
    while TcpStream::connect(("127.0.0.1", port)).await.is_err() {
        time::sleep(Duration::from_millis(150)).await;
    }
    // ResolveService returns interface, protocol, instance, type, domain,
    // hostname, address family, address, port, TXT records and flags.
    type Service = (
        i32,
        i32,
        String,
        String,
        String,
        String,
        i32,
        String,
        u16,
        Vec<Vec<u8>>,
        u32,
    );
    let service: Service = avahi
        .call(
            "ResolveService",
            &(
                -1i32,
                -1i32,
                RECEIVER_NAME,
                "_airplay._tcp",
                "local",
                -1i32,
                0u32,
            ),
        )
        .await?;
    if service.8 != port {
        return Err("AirPlay service name is already in use on the network".into());
    }
    Ok(())
}

fn pcm_pipeline(fd: i32, sink: &str) -> Result<(gst::Pipeline, gst::Element, gst::Element)> {
    // The Shairport stdout backend writes interleaved stereo S16LE at 44.1 kHz.
    let pipeline = gst::parse::launch(&format!(
        "fdsrc fd={fd} ! rawaudioparse pcm-format=s16le sample-rate=44100 num-channels=2 ! \
         identity name=pcm silent=true ! audioconvert ! audioresample ! volume name=focus volume=0 ! {sink}"
    ))?.downcast::<gst::Pipeline>().map_err(|_| "invalid audio pipeline")?;
    let gain = pipeline.by_name("focus").ok_or("missing gain element")?;
    let pcm = pipeline.by_name("pcm").ok_or("missing PCM counter")?;
    Ok((pipeline, gain, pcm))
}

fn control(input: &str) -> Result<f64> {
    let level: f64 = input.parse()?;
    if !level.is_finite() || !(0.0..=1.0).contains(&level) {
        return Err("invalid per-stream gain".into());
    }
    Ok(level)
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let program =
        std::env::var_os("ARGO_SHAIRPORT_SYNC").unwrap_or_else(|| "shairport-sync".into());
    let output = time::timeout(
        Duration::from_secs(4),
        Command::new(&program).arg("-V").kill_on_drop(true).output(),
    )
    .await??;
    if !output.status.success() || !compatible(&String::from_utf8_lossy(&output.stdout)) {
        return Err("Shairport Sync needs AirPlay 2, Avahi and stdout support".into());
    }
    gst::init()?;
    if std::env::args().nth(1).as_deref() == Some("--probe") {
        for element in [
            "fdsrc",
            "rawaudioparse",
            "identity",
            "audioconvert",
            "audioresample",
            "volume",
            "pipewiresink",
        ] {
            gst::ElementFactory::find(element)
                .ok_or_else(|| format!("missing GStreamer element {element}"))?;
        }
        return Ok(());
    }
    let port = std::net::TcpListener::bind(("127.0.0.1", 0))?
        .local_addr()?
        .port();
    // Like the daemon's PipeWire clients, the receiver should exit even if
    // its supervising process is killed before reaching normal teardown.
    let mut child = Command::new("/usr/bin/setpriv")
        .args(["--pdeathsig", "TERM", "--"])
        .arg(program)
        .args([
            "-c",
            "/dev/null",
            "-a",
            RECEIVER_NAME,
            "-p",
            &port.to_string(),
            "-o",
            "stdout",
        ])
        .kill_on_drop(true)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .spawn()?;
    let stream = child.stdout.take().ok_or("no receiver audio pipe")?;
    let (pipeline, gain, pcm) = pcm_pipeline(
        stream.as_raw_fd(),
        "pipewiresink stream-properties=\"props,media.role=(string)Music\"",
    )?;
    let result = async {
        let bus = pipeline.bus().ok_or("no audio bus")?;
        pipeline.set_state(gst::State::Playing)?;
        let (tx, mut commands) = mpsc::channel(8);
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                if tx.blocking_send(line).is_err() { break; }
            }
        });
        let mut interval = time::interval(Duration::from_millis(200));
        let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
        let advertised = time::timeout(Duration::from_secs(9), wait_for_advertisement(port));
        tokio::pin!(advertised);
        let mut ready = false;
        let mut last_bytes = 0;
        let mut last_pcm = None;
        let mut playing = false;
        loop {
            tokio::select! {
                _ = terminate.recv() => return Ok(()),
                status = child.wait() => return Err(format!("AirPlay receiver exited: {}", status?).into()),
                result = &mut advertised, if !ready => {
                    result.map_err(|_| "AirPlay service discovery timed out")??;
                    println!("ready");
                    ready = true;
                }
                change = commands.recv() => match change {
                    Some(line) => gain.set_property("volume", control(&line)?),
                    None => return Ok(()),
                },
                _ = interval.tick() => {
                    if let Some(error) = bus.pop_filtered(&[gst::MessageType::Error])
                        && let gst::MessageView::Error(e) = error.view() {
                        return Err(e.error().to_string().into());
                    }
                    let bytes = pcm.property::<gst::Structure>("stats").get::<u64>("num-bytes")?;
                    if bytes != last_bytes {
                        last_bytes = bytes;
                        last_pcm = Some(time::Instant::now());
                    }
                    let active = last_pcm.is_some_and(|t| t.elapsed() < Duration::from_secs(2));
                    if ready && active != playing {
                        playing = active;
                        println!("{}", if active { "playing" } else { "idle" });
                    }
                }
            }
        }
    }.await;
    // Close the writer before transitioning fdsrc to NULL so a blocked read wakes.
    let _ = child.kill().await;
    pipeline.set_state(gst::State::Null)?;
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn needs_receiver_backends_and_a_bounded_gain() {
        assert!(compatible("4.3.7-AirPlay2-OpenSSL-stdout-Avahi"));
        assert!(!compatible("4.3.7-stdout-Avahi"));
        assert!(!compatible("4.3.7-AirPlay2-Avahi-stdoutX"));
        assert!(!compatible("4.3.7-AirPlay2-stdout"));
        assert!(control("NaN").is_err() && control("-1").is_err() && control("1.1").is_err());
        assert_eq!(control("0.35").unwrap(), 0.35);
    }
    #[test]
    fn receiver_pcm_reaches_the_sink_with_focus_gain() {
        use std::io::Write;
        use std::os::unix::net::UnixStream;
        gst::init().unwrap();
        let (reader, mut writer) = UnixStream::pair().unwrap();
        let (pipeline, gain, _) =
            pcm_pipeline(reader.as_raw_fd(), "appsink name=test sync=false").unwrap();
        let sink = pipeline
            .by_name("test")
            .unwrap()
            .downcast::<gstreamer_app::AppSink>()
            .unwrap();
        assert_eq!(gain.property::<f64>("volume"), 0.0);
        gain.set_property("volume", 0.5f64);
        pipeline.set_state(gst::State::Playing).unwrap();
        writer
            .write_all(&1000i16.to_le_bytes().repeat(2048))
            .unwrap();
        drop(writer);
        let sample = sink
            .try_pull_sample(gst::ClockTime::from_seconds(5))
            .unwrap();
        let sample_caps = sample.caps().unwrap().structure(0).unwrap();
        assert_eq!(sample_caps.get::<i32>("rate").unwrap(), 44100);
        assert_eq!(sample_caps.get::<i32>("channels").unwrap(), 2);
        let map = sample.buffer().unwrap().map_readable().unwrap();
        let (samples, remainder) = map.as_slice().as_chunks::<2>();
        assert!(remainder.is_empty() && !samples.is_empty());
        assert!(samples.iter().all(|&s| i16::from_le_bytes(s) == 500));
        pipeline.set_state(gst::State::Null).unwrap();
    }
}
