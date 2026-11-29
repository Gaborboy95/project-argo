//! A new self-signed accessory identity for each test. Nothing persists after the fixture drops.
use openssl::{
    asn1::Asn1Time,
    bn::BigNum,
    ec::{EcGroup, EcKey},
    hash::MessageDigest,
    nid::Nid,
    pkcs7::{Pkcs7, Pkcs7Flags},
    pkey::{PKey, Private},
    stack::Stack,
    x509::{X509, X509NameBuilder},
};
use std::{
    fs::{self, OpenOptions},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::PathBuf,
};

pub struct Fixture(pub PathBuf);
impl Fixture {
    pub fn new() -> Self {
        let mut random = [0; 16];
        openssl::rand::rand_bytes(&mut random).unwrap();
        let dir = std::env::temp_dir().join(format!(
            "argo-identity-{:032x}",
            u128::from_ne_bytes(random)
        ));
        fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
        Self(dir)
    }
    pub fn put(&self, name: &str, bytes: &[u8]) {
        use std::io::Write;
        OpenOptions::new()
            .create(true)
            .truncate(true)
            .write(true)
            .mode(0o600)
            .open(self.0.join(name))
            .unwrap()
            .write_all(bytes)
            .unwrap();
    }
    pub fn configure(&self, key: &PKey<Private>, pem: bool) -> Vec<u8> {
        let chain = chain(key);
        let der = chain.to_der().unwrap();
        if pem {
            self.put("certificate.p7b", &chain.to_pem().unwrap());
            self.put("identity.pk8", &key.private_key_to_pem_pkcs8().unwrap());
        } else {
            self.put("certificate.p7b", &der);
            self.put("identity.pk8", &key.private_key_to_pkcs8().unwrap());
        }
        der
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

pub fn ec(curve: Nid) -> PKey<Private> {
    PKey::from_ec_key(EcKey::generate(&EcGroup::from_curve_name(curve).unwrap()).unwrap()).unwrap()
}
fn chain(key: &PKey<Private>) -> Pkcs7 {
    let mut name = X509NameBuilder::new().unwrap();
    name.append_entry_by_text("CN", "Argo generated test identity")
        .unwrap();
    let name = name.build();
    let mut x = X509::builder().unwrap();
    x.set_version(2).unwrap();
    x.set_serial_number(&BigNum::from_u32(1).unwrap().to_asn1_integer().unwrap())
        .unwrap();
    x.set_subject_name(&name).unwrap();
    x.set_issuer_name(&name).unwrap();
    x.set_not_before(&Asn1Time::days_from_now(0).unwrap())
        .unwrap();
    x.set_not_after(&Asn1Time::days_from_now(1).unwrap())
        .unwrap();
    x.set_pubkey(key).unwrap();
    x.sign(key, MessageDigest::sha256()).unwrap();
    Pkcs7::sign(
        &x.build(),
        key,
        &Stack::new().unwrap(),
        b"",
        Pkcs7Flags::DETACHED,
    )
    .unwrap()
}
