//! Exercise the real D-Bus calls on a private bus without touching host radios.
use super::*;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU32, Ordering::SeqCst},
};
use tokio::io::{AsyncBufReadExt, BufReader};

const NIC: &str = "/org/freedesktop/NetworkManager/Devices/1";
const SESSION: &str = "/org/freedesktop/NetworkManager/ActiveConnection/1";
fn path(value: &str) -> OwnedObjectPath {
    OwnedObjectPath::try_from(value.to_owned()).unwrap()
}
#[derive(Default)]
struct Radios {
    busy: AtomicBool,
    active: AtomicBool,
    activations: AtomicU32,
    profiles: AtomicU32,
    released: AtomicU32,
    pairable: AtomicBool,
    scans: AtomicU32,
    stops: AtomicU32,
}
struct Manager(Arc<Radios>);
#[zbus::interface(name = "org.freedesktop.NetworkManager")]
impl Manager {
    fn get_devices(&self) -> Vec<OwnedObjectPath> {
        vec![path(NIC)]
    }
    #[zbus(property)]
    fn active_connections(&self) -> Vec<OwnedObjectPath> {
        if self.0.active.load(SeqCst) {
            vec![path(SESSION)]
        } else {
            vec![]
        }
    }
    fn add_and_activate_connection2(
        &self,
        profile: HashMap<String, HashMap<String, OwnedVariant>>,
        device: OwnedObjectPath,
        specific: OwnedObjectPath,
        options: HashMap<String, OwnedVariant>,
    ) -> (
        OwnedObjectPath,
        OwnedObjectPath,
        HashMap<String, OwnedVariant>,
    ) {
        let text = |group: &str, key: &str| <&str>::try_from(&profile[group][key]).unwrap();
        assert_eq!((device.as_str(), specific.as_str()), (NIC, "/"));
        assert_eq!(text("connection", "interface-name"), "wlan7");
        assert!(!bool::try_from(&profile["connection"]["autoconnect"]).unwrap());
        assert_eq!(
            (
                text("802-11-wireless", "mode"),
                text("802-11-wireless", "band")
            ),
            ("ap", "a")
        );
        assert_eq!(
            (
                text("802-11-wireless-security", "key-mgmt"),
                text("802-11-wireless-security", "psk")
            ),
            ("wpa-psk", "fixture-only")
        );
        assert_eq!(
            (text("ipv4", "method"), text("ipv6", "method")),
            ("shared", "link-local")
        );
        assert_eq!(
            <&str>::try_from(&options["bind-activation"]).unwrap(),
            "dbus-client"
        );
        assert_eq!(<&str>::try_from(&options["persist"]).unwrap(), "volatile");
        self.0.activations.fetch_add(1, SeqCst);
        self.0.active.store(true, SeqCst);
        (path("/settings/1"), path(SESSION), HashMap::new())
    }
    fn deactivate_connection(&self, connection: OwnedObjectPath) {
        assert_eq!(connection.as_str(), SESSION);
        self.0.active.store(false, SeqCst);
    }
}
struct Device(Arc<Radios>);
#[zbus::interface(name = "org.freedesktop.NetworkManager.Device")]
impl Device {
    #[zbus(property)]
    fn device_type(&self) -> u32 {
        2
    }
    #[zbus(property)]
    fn interface(&self) -> &str {
        "wlan7"
    }
    #[zbus(property)]
    fn managed(&self) -> bool {
        true
    }
    #[zbus(property)]
    fn state(&self) -> u32 {
        if self.0.busy.load(SeqCst) { 100 } else { 30 }
    }
    #[zbus(property)]
    fn active_connection(&self) -> OwnedObjectPath {
        if self.0.busy.load(SeqCst) {
            path("/existing")
        } else {
            path("/")
        }
    }
}
struct Wifi;
#[zbus::interface(name = "org.freedesktop.NetworkManager.Device.Wireless")]
impl Wifi {
    #[zbus(property)]
    fn wireless_capabilities(&self) -> u32 {
        0x440
    }
}
struct Active(Arc<Radios>);
#[zbus::interface(name = "org.freedesktop.NetworkManager.Connection.Active")]
impl Active {
    #[zbus(property)]
    fn state(&self) -> u32 {
        if self.0.active.load(SeqCst) { 2 } else { 4 }
    }
}
struct ProfileManager(Arc<Radios>);
#[zbus::interface(name = "org.bluez.ProfileManager1")]
impl ProfileManager {
    fn register_profile(
        &self,
        _profile: OwnedObjectPath,
        _uuid: &str,
        options: HashMap<String, OwnedVariant>,
    ) {
        assert!(bool::try_from(&options["RequireAuthentication"]).unwrap());
        self.0.profiles.fetch_add(1, SeqCst);
    }
    fn unregister_profile(&self, _profile: OwnedObjectPath) {
        self.0.released.fetch_add(1, SeqCst);
    }
}
struct Adapter(Arc<Radios>);
#[zbus::interface(name = "org.bluez.Adapter1")]
impl Adapter {
    #[zbus(property)]
    fn address(&self) -> &str {
        "02:00:00:00:07:01"
    }
    #[zbus(property)]
    fn powered(&self) -> bool {
        true
    }
    #[zbus(property)]
    fn pairable(&self) -> bool {
        self.0.pairable.load(SeqCst)
    }
    #[zbus(property)]
    fn set_pairable(&self, value: bool) {
        self.0.pairable.store(value, SeqCst);
    }
    fn set_discovery_filter(&self, settings: HashMap<String, OwnedVariant>) {
        assert!(bool::try_from(&settings["Discoverable"]).unwrap());
        assert_eq!(<&str>::try_from(&settings["Transport"]).unwrap(), "bredr");
    }
    fn stop_discovery(&self) {
        self.0.stops.fetch_add(1, SeqCst);
    }
    fn start_discovery(&self) {
        self.0.scans.fetch_add(1, SeqCst);
    }
}

#[tokio::test]
async fn busy_wifi_pairing_reconnect_and_owned_hotspot_cleanup() {
    let mut daemon = tokio::process::Command::new("dbus-daemon")
        .args(["--session", "--nofork", "--print-address=1"])
        .stdout(std::process::Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut addr = String::new();
    BufReader::new(daemon.stdout.take().unwrap())
        .read_line(&mut addr)
        .await
        .unwrap();
    let state = Arc::new(Radios::default());
    let _server = zbus::connection::Builder::address(addr.trim())
        .name(NM)
        .name("org.bluez")
        .serve_at(ROOT, Manager(state.clone()))
        .serve_at(NIC, Device(state.clone()))
        .serve_at(NIC, Wifi)
        .serve_at(SESSION, Active(state.clone()))
        .serve_at("/org/bluez", ProfileManager(state.clone()))
        .serve_at("/org/bluez/hci7", Adapter(state.clone()))
        .build()
        .await
        .unwrap();
    let bus = || zbus::connection::Builder::address(addr.trim()).build();
    let nm = bus().await.unwrap();
    let network = WirelessNetwork {
        ssid: "Argo-test".into(),
        passphrase: "fixture-only".into(),
    };
    state.busy.store(true, SeqCst);
    assert!(
        activate(&nm, &network, "wlan7")
            .await
            .unwrap_err()
            .to_string()
            .contains("busy")
    );
    assert_eq!(state.activations.load(SeqCst), 0);
    state.busy.store(false, SeqCst);
    let (active, iface) = activate(&nm, &network, "wlan7").await.unwrap();
    assert_eq!(iface, "wlan7");
    let ap = AccessPoint {
        bus: nm,
        path: active,
        address: "[fe80::1%7]:0".parse().unwrap(),
        channel: 36,
    };
    let (_cancel, stop) = tokio::sync::watch::channel(false);
    for pairing in [true, false] {
        let mut bt = crate::wireless_bluetooth::Controller::acquire_host_adapter(
            bus().await.unwrap(),
            "hci7",
            pairing,
            stop.clone(),
        )
        .await
        .unwrap();
        assert_eq!(bt.address, [2, 0, 0, 0, 7, 1]);
        assert_eq!(state.pairable.load(SeqCst), pairing);
        bt.finish_pairing().await.unwrap();
        assert!(!state.pairable.load(SeqCst));
        bt.close().await.unwrap();
        assert!(!state.pairable.load(SeqCst));
    }
    assert_eq!((state.scans.load(SeqCst), state.stops.load(SeqCst)), (1, 1));
    assert_eq!(
        (state.profiles.load(SeqCst), state.released.load(SeqCst)),
        (6, 6)
    );
    state.active.store(false, SeqCst);
    assert!(
        timeout(Duration::from_secs(4), ap.wait_lost())
            .await
            .unwrap()
            .contains("disconnected")
    );
    state.active.store(true, SeqCst);
    ap.close().await.unwrap();
    assert!(!state.active.load(SeqCst));
    daemon.kill().await.unwrap();
}
