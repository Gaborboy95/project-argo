//! NetworkManager owns the temporary CarPlay AP for this private D-Bus client.
//! The receiver advertises its on-link IPv6 address, as in LIVI's host mode.
use crate::{session_runtime::Result, wireless_network::WirelessNetwork};
use std::{
    collections::HashMap,
    io,
    net::{Ipv6Addr, SocketAddrV6},
    time::Duration,
};
use tokio::time::{sleep, timeout};
use zbus::{
    Connection, Proxy,
    wire::{ObjectPath, OwnedObjectPath, OwnedVariant, Variant},
};

const NM: &str = "org.freedesktop.NetworkManager";
const ROOT: &str = "/org/freedesktop/NetworkManager";
const DEVICE: &str = "org.freedesktop.NetworkManager.Device";
const WIFI: &str = "org.freedesktop.NetworkManager.Device.Wireless";
const ACTIVE: &str = "org.freedesktop.NetworkManager.Connection.Active";

#[derive(Clone, Default, Debug, PartialEq, Eq)]
pub struct HostAdapters {
    pub bluetooth: String,
    pub wifi: String,
}

impl HostAdapters {
    pub fn validate(&self) -> io::Result<()> {
        if !self.bluetooth.is_empty()
            && !self.bluetooth.strip_prefix("hci").is_some_and(|n| {
                !n.is_empty() && n.len() <= 5 && n.bytes().all(|b| b.is_ascii_digit())
            })
        {
            return Err(io::Error::other("Invalid host Bluetooth adapter"));
        }
        if self.wifi.len() >= libc::IFNAMSIZ
            || !self
                .wifi
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b))
        {
            return Err(io::Error::other("Invalid host Wi-Fi interface"));
        }
        Ok(())
    }
}

type Settings = HashMap<&'static str, HashMap<&'static str, OwnedVariant>>;
fn setting<'a>(v: impl Into<Variant<'a>>) -> OwnedVariant {
    v.into().try_into_owned().expect("plain D-Bus setting")
}
fn profile(network: &WirelessNetwork, iface: &str, band: &str) -> Settings {
    HashMap::from([
        (
            "connection",
            HashMap::from([
                ("id", setting("Argo CarPlay")),
                ("type", setting("802-11-wireless")),
                ("interface-name", setting(iface)),
                ("autoconnect", setting(false)),
            ]),
        ),
        (
            "802-11-wireless",
            HashMap::from([
                ("mode", setting("ap")),
                ("assigned-mac-address", setting("permanent")),
                ("ssid", setting(network.ssid.as_bytes().to_vec())),
                ("band", setting(band)),
            ]),
        ),
        (
            "802-11-wireless-security",
            HashMap::from([
                ("key-mgmt", setting("wpa-psk")),
                ("proto", setting(vec!["rsn"])),
                ("pairwise", setting(vec!["ccmp"])),
                ("psk", setting(network.passphrase.as_str())),
            ]),
        ),
        (
            "ipv4",
            HashMap::from([
                ("method", setting("shared")),
                ("never-default", setting(true)),
                ("may-fail", setting(false)),
            ]),
        ),
        (
            "ipv6",
            HashMap::from([
                ("method", setting("link-local")),
                ("never-default", setting(true)),
                ("may-fail", setting(false)),
            ]),
        ),
    ])
}

fn link_local(rows: &str, interface: &str) -> Option<SocketAddrV6> {
    rows.lines().find_map(|line| {
        let fields: [&str; 6] = line
            .split_whitespace()
            .collect::<Vec<_>>()
            .try_into()
            .ok()?;
        if fields[5] != interface {
            return None;
        }
        let address = Ipv6Addr::from(u128::from_str_radix(fields[0], 16).ok()?);
        let index = u32::from_str_radix(fields[1], 16).ok()?;
        let flags = u32::from_str_radix(fields[4], 16).ok()?;
        (address.is_unicast_link_local() && index > 0 && flags & (0x40 | 0x08) == 0)
            .then(|| SocketAddrV6::new(address, 0, 0, index))
    })
}

fn ap_channel(info: &str) -> Option<u8> {
    if !info.lines().any(|l| l.trim() == "type AP") {
        return None;
    }
    info.lines()
        .find_map(|l| {
            l.trim()
                .strip_prefix("channel ")?
                .split_whitespace()
                .next()?
                .parse::<u8>()
                .ok()
        })
        .filter(|c| (1..=196).contains(c))
}

pub struct AccessPoint {
    bus: Connection,
    path: OwnedObjectPath,
    pub address: SocketAddrV6,
    pub channel: u8,
}

async fn choose_device(
    bus: &Connection,
    manager: &Proxy<'_>,
    requested: &str,
) -> Result<(OwnedObjectPath, String, &'static str)> {
    let paths: Vec<OwnedObjectPath> = manager.call("GetDevices", &()).await?;
    let mut selected = None;
    for path in paths {
        let device = Proxy::new(bus, NM, path.as_str(), DEVICE).await?;
        if device.get_property::<u32>("DeviceType").await? != 2 {
            continue;
        }
        let name: String = device.get_property("Interface").await?;
        if !requested.is_empty() && name != requested {
            continue;
        }
        let active: OwnedObjectPath = device.get_property("ActiveConnection").await?;
        if !device.get_property::<bool>("Managed").await?
            || device.get_property::<u32>("State").await? != 30
            || active.as_str() != "/"
        {
            if requested == name {
                return Err(
                    "Selected CarPlay Wi-Fi is busy or unavailable; choose an idle Wi-Fi interface"
                        .into(),
                );
            }
            continue;
        }
        let wifi = Proxy::new(bus, NM, path.as_str(), WIFI).await?;
        let caps: u32 = wifi.get_property("WirelessCapabilities").await?;
        if caps & 0x40 == 0 {
            continue;
        }
        let band = if caps & 0x400 != 0 { "a" } else { "bg" };
        if selected.is_some() {
            return Err("Select one Wi-Fi interface in Argo Settings".into());
        }
        selected = Some((path, name, band));
    }
    selected.ok_or_else(|| "CarPlay needs an idle AP-capable host Wi-Fi interface".into())
}

async fn activate(
    bus: &Connection,
    network: &WirelessNetwork,
    requested: &str,
) -> Result<(OwnedObjectPath, String)> {
    let manager = Proxy::new(bus, NM, ROOT, NM).await?;
    let (path, name, band) = choose_device(bus, &manager, requested).await?;
    let options = HashMap::from([
        ("persist", setting("volatile")),
        ("bind-activation", setting("dbus-client")),
    ]);
    let activation: zbus::Result<(
        OwnedObjectPath,
        OwnedObjectPath,
        HashMap<String, OwnedVariant>,
    )> = manager
        .call(
            "AddAndActivateConnection2",
            &(
                profile(network, &name, band),
                &path,
                ObjectPath::try_from("/")?,
                options,
            ),
        )
        .await;
    // A method error may include a rejected setting; keep the PSK out of logs and UI.
    let (_, active, _) = activation.map_err(|_| io::Error::other("NetworkManager could not activate the CarPlay hotspot; check Wi-Fi and hotspot permission"))?;
    Ok((active, name))
}

async fn active_proxy<'a>(bus: &Connection, path: &'a str) -> zbus::Result<Proxy<'a>> {
    zbus::proxy::Builder::new(bus)
        .destination(NM)
        .path(path)
        .interface(ACTIVE)
        .cache_properties(zbus::proxy::CacheProperties::No)
        .build()
        .await
}

impl AccessPoint {
    pub async fn start(network: &WirelessNetwork, requested: &str) -> Result<Self> {
        let bus = Connection::system().await?;
        let (active, name) = activate(&bus, network, requested).await?;
        let connection = active_proxy(&bus, active.as_str()).await?;
        let address = loop {
            let state: u32 = connection.get_property("State").await?;
            if state > 2 {
                return Err("CarPlay hotspot activation ended".into());
            }
            if state == 2
                && let Some(addr) =
                    link_local(&std::fs::read_to_string("/proc/net/if_inet6")?, &name)
            {
                break addr;
            }
            sleep(Duration::from_millis(150)).await;
        };
        let output = tokio::process::Command::new("/usr/sbin/iw")
            .args(["dev", &name, "info"])
            .kill_on_drop(true)
            .output()
            .await?;
        let channel = output
            .status
            .success()
            .then(|| ap_channel(&String::from_utf8_lossy(&output.stdout)))
            .flatten()
            .ok_or("Cannot confirm the host CarPlay hotspot's active radio channel")?;
        Ok(Self {
            bus,
            path: active,
            address,
            channel,
        })
    }

    pub async fn wait_lost(&self) -> String {
        let monitor = async {
            let active = active_proxy(&self.bus, self.path.as_str()).await?;
            loop {
                sleep(Duration::from_secs(1)).await;
                if timeout(Duration::from_secs(3), active.get_property::<u32>("State"))
                    .await
                    .ok()
                    .and_then(|v| v.ok())
                    != Some(2)
                {
                    break;
                }
            }
            Ok::<(), zbus::Error>(())
        };
        tokio::select! { _ = self.bus.closed() => {}, _ = monitor => {} }
        "Host CarPlay hotspot disconnected".into()
    }

    pub async fn close(self) -> Result<()> {
        // Explicitly request teardown and wait until NM drops this particular activation.
        // Closing the private bus also reclaims it on cancellation and process exit.
        let shutdown = timeout(Duration::from_secs(6), async {
            let manager: Proxy<'_> = zbus::proxy::Builder::new(&self.bus)
                .destination(NM)
                .path(ROOT)
                .interface(NM)
                .cache_properties(zbus::proxy::CacheProperties::No)
                .build()
                .await?;
            let _: zbus::Result<()> = manager.call("DeactivateConnection", &(&self.path,)).await;
            loop {
                let active: Vec<OwnedObjectPath> =
                    manager.get_property("ActiveConnections").await?;
                if !active.contains(&self.path) {
                    return Ok::<_, zbus::Error>(());
                }
                sleep(Duration::from_millis(100)).await;
            }
        })
        .await;
        timeout(Duration::from_secs(3), self.bus.close()).await??;
        shutdown??;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn session_uses_only_the_ready_link_local_and_actual_ap_channel() {
        let rows = "fe800000000000000000000000000001 02 40 20 40 wlan0\nfe800000000000000000000000000002 03 40 20 80 wlan1";
        assert!(link_local(rows, "wlan0").is_none());
        assert_eq!(link_local(rows, "wlan1").unwrap().scope_id(), 3);
        assert_eq!(
            ap_channel("type AP\n channel 36 (5180 MHz), width: 20 MHz"),
            Some(36)
        );
        assert_eq!(ap_channel("type managed\n channel 36 (5180 MHz)"), None);
    }
}

#[cfg(test)]
mod dbus_tests;
