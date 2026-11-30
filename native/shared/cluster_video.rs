//! Session-scoped, optional H.264 cluster output for a local instrument display.
use std::{
    io,
    os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{UnixListener, UnixStream},
    sync::{Notify, broadcast},
};

const MAX_GOP: usize = 4 * 1024 * 1024;
const MAX_PACKETS: usize = 120;

#[derive(Clone)]
pub struct Writer(Arc<Mutex<Frames>>);

struct Frames {
    parameters: [Option<Arc<[u8]>>; 2],
    gop: Vec<Arc<[u8]>>,
    bytes: usize,
    updates: broadcast::Sender<Option<(bool, Arc<[u8]>)>>,
}

pub struct Feed {
    pub writer: Writer,
    path: PathBuf,
    socket_id: (u64, u64),
    needs_keyframe: Arc<Notify>,
    task: tokio::task::JoinHandle<()>,
}

impl Feed {
    pub fn from_environment(socket_variable: &str) -> io::Result<Option<Self>> {
        // An old socket path can survive across launches. Only the feature
        // switch authorizes negotiating a second video stream with the phone.
        if std::env::var("ARGO_CLUSTER_DISPLAY").as_deref() != Ok("1") {
            return Ok(None);
        }
        std::env::var_os(socket_variable)
            .map(|path| Self::bind(Path::new(&path)))
            .transpose()
    }

    pub fn bind(path: &Path) -> io::Result<Self> {
        let listener = match UnixListener::bind(path) {
            Ok(listener) => listener,
            Err(e) if e.kind() == io::ErrorKind::AddrInUse => {
                // Only stale-path recovery needs coordination, a new bind is atomic.
                let directory =
                    std::fs::File::open(path.parent().ok_or(io::ErrorKind::InvalidInput)?)?;
                directory.try_lock().map_err(io::Error::from)?;
                if !std::fs::symlink_metadata(path)?.file_type().is_socket() {
                    return Err(e);
                }
                let probe =
                    socket2::Socket::new(socket2::Domain::UNIX, socket2::Type::STREAM, None)?;
                probe.set_nonblocking(true)?;
                if !matches!(probe.connect(&socket2::SockAddr::unix(path)?), Err(e) if e.kind()==io::ErrorKind::ConnectionRefused)
                {
                    return Err(e);
                }
                std::fs::remove_file(path)?;
                UnixListener::bind(path)?
            }
            Err(e) => return Err(e),
        };
        let metadata = std::fs::symlink_metadata(path)?;
        let socket_id = (metadata.dev(), metadata.ino());
        if let Err(error) = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)) {
            let _ = std::fs::remove_file(path);
            return Err(error);
        }
        let frames = Writer(Arc::new(Mutex::new(Frames {
            parameters: [None, None],
            gop: Vec::new(),
            bytes: 0,
            updates: broadcast::channel(8).0,
        })));
        let source = frames.clone();
        let needs_keyframe = Arc::new(Notify::new());
        let viewer = needs_keyframe.clone();
        let task = tokio::spawn(async move {
            while let Ok((socket, _)) = listener.accept().await {
                let _ = source.serve(socket, &viewer).await;
            }
        });
        Ok(Self {
            writer: frames,
            socket_id,
            needs_keyframe,
            path: path.to_owned(),
            task,
        })
    }

    pub async fn keyframe_needed(feed: Option<&Self>) {
        match feed {
            Some(feed) => feed.needs_keyframe.notified().await,
            None => std::future::pending().await,
        }
    }
}
impl Drop for Feed {
    fn drop(&mut self) {
        self.task.abort();
        if let Some(parent) = self.path.parent()
            && let Ok(directory) = std::fs::File::open(parent)
            && directory.try_lock().is_ok()
            && let Ok(metadata) = std::fs::symlink_metadata(&self.path)
            && (metadata.dev(), metadata.ino()) == self.socket_id
        {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

impl Writer {
    pub fn reset(&self) {
        let mut frames = self.0.lock().unwrap();
        frames.parameters = [None, None];
        frames.gop.clear();
        frames.bytes = 0;
        let _ = frames.updates.send(None);
    }
    /// Each packet is one Annex B access unit or codec configuration packet.
    pub fn publish(&self, data: Vec<u8>) {
        if data.len() > MAX_GOP {
            self.reset();
            return;
        }
        let mut frames = self.0.lock().unwrap();
        let mut idr = false;
        let mut picture = false;
        for unit in nal_units(&data) {
            let kind = unit[0] & 31;
            if matches!(kind, 7 | 8) && unit.len() <= 64 * 1024 {
                let value = [b"\x00\x00\x00\x01".as_slice(), unit].concat();
                let index = (kind - 7) as usize;
                if frames.parameters[index].as_deref() != Some(value.as_slice()) {
                    frames.parameters[index] = Some(value.into());
                    frames.gop.clear();
                    frames.bytes = 0;
                }
            }
            idr |= kind == 5;
            picture |= matches!(kind, 1..=5);
        }
        if !picture {
            return;
        }
        let data: Arc<[u8]> = if idr {
            frames.gop.clear();
            frames.bytes = 0;
            if frames.parameters.iter().any(Option::is_none) {
                return;
            }
            let mut start = Vec::new();
            for parameter in frames.parameters.iter().flatten() {
                start.extend_from_slice(parameter);
            }
            start.extend_from_slice(&data);
            start.into()
        } else {
            data.into()
        };
        if idr || !frames.gop.is_empty() {
            if frames.gop.len() < MAX_PACKETS && frames.bytes + data.len() <= MAX_GOP {
                frames.bytes += data.len();
                frames.gop.push(data.clone());
            } else {
                frames.gop.clear();
                frames.bytes = 0;
            }
        }
        let _ = frames.updates.send(Some((idr, data)));
    }

    async fn serve(&self, mut socket: UnixStream, needs_keyframe: &Notify) -> io::Result<()> {
        let (mut updates, replay) = {
            let frames = self.0.lock().unwrap();
            (frames.updates.subscribe(), frames.gop.clone())
        };
        let mut synchronized = !replay.is_empty();
        if !synchronized {
            needs_keyframe.notify_one();
        }
        for data in replay {
            write(&mut socket, &data).await?;
        }
        let mut probe = [0; 1];
        loop {
            tokio::select! {
                _ = socket.read(&mut probe) => return Ok(()),
                next = updates.recv() => match next {
                    Ok(Some((idr, data))) => {
                        synchronized |= idr;
                        if synchronized { write(&mut socket, &data).await?; }
                    }
                    _ => return Ok(()),
                }
            }
        }
    }
}

async fn write(socket: &mut UnixStream, packet: &[u8]) -> io::Result<()> {
    tokio::time::timeout(std::time::Duration::from_secs(1), socket.write_all(packet))
        .await
        .map_err(io::Error::other)?
}

fn nal_units(bytes: &[u8]) -> impl Iterator<Item = &[u8]> {
    fn start(bytes: &[u8]) -> Option<(usize, usize)> {
        let position = bytes.windows(3).position(|w| w == [0, 0, 1])?;
        let begin = if position > 0 && bytes[position - 1] == 0 {
            position - 1
        } else {
            position
        };
        Some((begin, position + 3))
    }
    let mut remaining = bytes;
    std::iter::from_fn(move || {
        loop {
            let (_, payload) = start(remaining)?;
            let end = start(&remaining[payload..]).map_or(remaining.len(), |(i, _)| payload + i);
            let unit = &remaining[payload..end];
            remaining = &remaining[end..];
            if !unit.is_empty() {
                return Some(unit);
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::{Duration, timeout};

    #[tokio::test]
    async fn socket_recovery_preserves_live_endpoints_and_files() {
        let dir = std::env::temp_dir().join(format!("argo-cluster-recover-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let path = dir.join("cluster.sock");
        drop(UnixListener::bind(&path).unwrap()); // Simulates an abruptly stopped previous owner.
        let source = Feed::bind(&path).unwrap();
        assert!(Feed::bind(&path).is_err());
        assert!(UnixStream::connect(&path).await.is_ok());
        drop(source);
        assert!(!path.exists());
        std::fs::write(&path, b"keep").unwrap();
        assert!(Feed::bind(&path).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"keep");
        std::fs::remove_file(&path).unwrap();
        std::fs::remove_dir(&dir).unwrap();
    }

    #[tokio::test]
    async fn viewer_after_long_gop_waits_for_fresh_idr_and_parameters() {
        let dir = std::env::temp_dir().join(format!("argo-cluster-idr-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let path = dir.join("cluster.sock");
        let source = Feed::bind(&path).unwrap();
        let parameters = vec![0, 0, 0, 1, 0x67, 33, 0, 0, 0, 1, 0x68, 34];
        let idr = vec![0, 0, 0, 1, 0x65, 35];
        let delta = vec![0, 0, 0, 1, 0x41, 36];
        source.writer.publish(parameters.clone());
        source.writer.publish(idr.clone());
        for _ in 0..MAX_PACKETS {
            source.writer.publish(delta.clone());
        }
        let mut viewer = UnixStream::connect(&path).await.unwrap();
        timeout(Duration::from_secs(2), Feed::keyframe_needed(Some(&source)))
            .await
            .unwrap();
        source.writer.publish(delta);
        source.writer.publish(idr.clone());
        let expected = [parameters, idr].concat();
        let mut received = vec![0; expected.len()];
        timeout(Duration::from_secs(2), viewer.read_exact(&mut received))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(received, expected);
        drop(source);
        assert_eq!(viewer.read(&mut [0; 1]).await.unwrap(), 0);
        std::fs::remove_dir(&dir).unwrap();
    }
}
