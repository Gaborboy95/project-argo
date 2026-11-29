//! A bad credential selection must be recoverable on the next managed launch.
#![cfg(all(feature = "airplay", feature = "linux-usb", target_os = "linux"))]

use std::{fs, os::unix::fs::DirBuilderExt, time::Duration};
use tokio::{process::Command, time::timeout};

#[tokio::test]
async fn invalid_explicit_identity_leaves_managed_receiver_clean_and_retryable() {
    // The receiver deliberately rejects uid 0 before accessing any credential.
    if unsafe { libc::geteuid() } == 0 {
        return;
    }
    let scratch = std::env::temp_dir().join(format!(
        "argo-carplay-invalid-identity-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::DirBuilder::new().mode(0o700).create(&scratch).unwrap();
    let marker = scratch.join("managed.json");
    fs::write(&marker, r#"{"result":"running","invocation":"fixture"}"#).unwrap();
    let output = timeout(
        Duration::from_secs(5),
        Command::new(env!("CARGO_BIN_EXE_argo-carplayd"))
            .env_clear()
            .env("HOME", &scratch)
            .env("XDG_RUNTIME_DIR", &scratch)
            .env("ARGO_MANAGED_RESULT", &marker)
            .env("INVOCATION_ID", "fixture")
            .args(["--receiver", "1280", "720", "200", "112", "--mfi-dir"])
            .arg(scratch.join("missing"))
            .kill_on_drop(true)
            .output(),
    )
    .await
    .expect("invalid identity must fail before hardware discovery")
    .unwrap();
    let result: serde_json::Value = serde_json::from_slice(&fs::read(marker).unwrap()).unwrap();
    let bound_receiver = scratch.join("project-argo/carplay.sock").exists();
    fs::remove_dir_all(scratch).unwrap();
    assert_eq!(output.status.code(), Some(78));
    assert_eq!(
        result,
        serde_json::json!({"result":"clean","invocation":"fixture"})
    );
    assert!(!bound_receiver);
}
