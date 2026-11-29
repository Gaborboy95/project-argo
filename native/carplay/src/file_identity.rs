//! External accessory identity used by the native iAP2 and AirPlay handshakes.
//! File formats and signature encodings follow LIVI v10.5.0's FileCoprocessor.
use crate::link::{Error, MAX_SIGNATURE};
use openssl::{
    ec::EcKey,
    ecdsa::EcdsaSig,
    error::ErrorStack,
    md::Md,
    nid::Nid,
    pkcs7::Pkcs7,
    pkey::{Id, PKey, Private},
    pkey_ctx::PkeyCtx,
    rsa::Padding,
};
use std::{
    ffi::CStr,
    fs::{File, OpenOptions},
    io::{self, Read},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt},
    },
    path::Path,
};

// The iAP2 certificate message accepts at most 8192 binary bytes. Its PEM
// representation is larger. Bound the on-disk input before decoding either file.
const MAX_CERT_DER: usize = 8192;
const MAX_FILE: u64 = 16 * 1024;

enum SigningKey {
    P256(EcKey<Private>),
    Rsa(PKey<Private>),
}

pub struct FileIdentity {
    certificate: Vec<u8>,
    key: SigningKey,
}

fn invalid(reason: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, reason)
}

fn read_file(directory: &File, name: &CStr, private: bool) -> io::Result<Vec<u8>> {
    // Opening relative to the checked directory pins both reads to that
    // directory even if it is renamed. O_NONBLOCK prevents a FIFO from hanging
    // the receiver before the regular-file check.
    let fd = unsafe {
        libc::openat(
            directory.as_raw_fd(),
            name.as_ptr(),
            libc::O_RDONLY | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK,
        )
    };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: openat returned a fresh descriptor and File takes sole ownership.
    let file = unsafe { File::from_raw_fd(fd) };
    let meta = file.metadata()?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_FILE {
        return Err(invalid("invalid CarPlay identity file type or size"));
    }
    if private && (meta.uid() != unsafe { libc::geteuid() } || meta.mode() & 0o077 != 0)
        || !private && meta.mode() & 0o022 != 0
    {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "unsafe CarPlay identity file permissions",
        ));
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(MAX_FILE + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_FILE {
        return Err(invalid("CarPlay identity file exceeds size limit"));
    }
    Ok(bytes)
}

fn decode(bytes: Vec<u8>, label: &str) -> io::Result<Vec<u8>> {
    let reason = "expected a single DER or PEM CarPlay identity object";
    let der = if bytes.first() == Some(&0x30) {
        bytes
    } else {
        let mut lines = std::str::from_utf8(&bytes)
            .map_err(|_| invalid(reason))?
            .trim()
            .lines();
        if lines.next() != Some(&format!("-----BEGIN {label}-----"))
            || lines.next_back() != Some(&format!("-----END {label}-----"))
        {
            return Err(invalid(reason));
        }
        let body: String = lines.collect();
        openssl::base64::decode_block(&body).map_err(|_| invalid(reason))?
    };
    // OpenSSL d2i accepts trailing data. Require one complete, definite-length
    // DER sequence so an appended object or second identity is never ignored.
    let [0x30, first, payload @ ..] = &der[..] else {
        return Err(invalid(reason));
    };
    let (length, content) = match first {
        0..=0x7f => (usize::from(*first), payload),
        0x81 if !payload.is_empty() && payload[0] >= 128 => {
            (usize::from(payload[0]), &payload[1..])
        }
        0x82 if payload.len() >= 2 && payload[0] != 0 => (
            usize::from(u16::from_be_bytes([payload[0], payload[1]])),
            &payload[2..],
        ),
        _ => return Err(invalid(reason)),
    };
    if length != content.len() {
        return Err(invalid(reason));
    }
    Ok(der)
}

impl FileIdentity {
    pub fn open(dir: &Path) -> io::Result<Self> {
        let directory = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_CLOEXEC | libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(dir)?;
        let meta = directory.metadata()?;
        if meta.mode() & 0o022 != 0 || (meta.uid() != 0 && meta.uid() != unsafe { libc::geteuid() })
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "unsafe CarPlay identity directory permissions",
            ));
        }
        let certificate = decode(read_file(&directory, c"certificate.p7b", false)?, "PKCS7")?;
        if certificate.len() > MAX_CERT_DER {
            return Err(invalid("CarPlay certificate exceeds iAP2 size limit"));
        }
        let chain = Pkcs7::from_der(&certificate)
            .map_err(|_| invalid("invalid CarPlay PKCS#7 certificate set"))?;
        let certs = chain
            .signed()
            .and_then(|signed| signed.certificates())
            .ok_or_else(|| invalid("CarPlay PKCS#7 object contains no certificate set"))?;
        let private = decode(read_file(&directory, c"identity.pk8", true)?, "PRIVATE KEY")?;
        // The unencrypted PKCS#8 DER decoder never calls a password callback.
        let key = PKey::private_key_from_pkcs8(&private)
            .map_err(|_| invalid("expected an unencrypted CarPlay PKCS#8 private key"))?;
        if !certs.iter().any(|cert| {
            cert.public_key()
                .is_ok_and(|cert_key| key.public_eq(&cert_key))
        }) {
            return Err(invalid("CarPlay key does not match the certificate set"));
        }
        let reason = "unsupported CarPlay key type or parameters";
        let key = match key.id() {
            Id::EC => {
                let ec = key.ec_key().map_err(|_| invalid(reason))?;
                if ec.group().curve_name() != Some(Nid::X9_62_PRIME256V1) {
                    return Err(invalid(reason));
                }
                ec.check_key().map_err(|_| invalid(reason))?;
                SigningKey::P256(ec)
            }
            Id::RSA if key.bits() >= 1024 && key.size() <= MAX_SIGNATURE => {
                if !key.rsa().and_then(|rsa| rsa.check_key()).unwrap_or(false) {
                    return Err(invalid(reason));
                }
                SigningKey::Rsa(key)
            }
            _ => return Err(invalid(reason)),
        };
        Ok(Self { certificate, key })
    }

    pub fn certificate(&self) -> &[u8] {
        &self.certificate
    }

    pub fn protocol_major(&self) -> u8 {
        match self.key {
            SigningKey::P256(_) => 3,
            SigningKey::Rsa(_) => 2,
        }
    }

    pub fn sign(&self, challenge: &[u8]) -> Result<Vec<u8>, Error> {
        // Callers supply a digest from the accessory authentication exchange.
        // iAP2 and MFiSAP expect raw r || s for EC, and PKCS#1 v1.5 for RSA.
        let failure = |_: ErrorStack| Error::Invalid("CarPlay identity signing failed");
        match &self.key {
            SigningKey::P256(key) if matches!(challenge.len(), 20 | 32) => {
                let signature = EcdsaSig::sign(challenge, key).map_err(failure)?;
                let mut raw = signature.r().to_vec_padded(32).map_err(failure)?;
                raw.extend(signature.s().to_vec_padded(32).map_err(failure)?);
                Ok(raw)
            }
            SigningKey::Rsa(key) if challenge.len() == 20 => {
                let mut ctx = PkeyCtx::new(key).map_err(failure)?;
                ctx.sign_init().map_err(failure)?;
                ctx.set_rsa_padding(Padding::PKCS1).map_err(failure)?;
                ctx.set_signature_md(Md::sha1()).map_err(failure)?;
                let mut signature = Vec::new();
                ctx.sign_to_vec(challenge, &mut signature)
                    .map_err(failure)?;
                Ok(signature)
            }
            _ => Err(Error::Invalid("CarPlay identity challenge length")),
        }
    }
}

#[cfg(test)]
#[path = "../tests/support/file_identity.rs"]
mod file_fixture;

#[cfg(test)]
mod tests {
    use super::{
        file_fixture::{Fixture, ec},
        *,
    };
    use openssl::{
        bn::BigNum,
        hash::{MessageDigest, hash},
        rsa::Rsa,
        sign::Verifier,
        symm::Cipher,
    };
    use std::{
        fs,
        os::unix::fs::{PermissionsExt, symlink},
    };

    #[test]
    fn pem_p256_signs_the_digest_as_fixed_width_r_s() {
        let fixture = Fixture::new();
        let key = ec(Nid::X9_62_PRIME256V1);
        let cert = fixture.configure(&key, true);
        let identity = FileIdentity::open(&fixture.0).unwrap();
        assert_eq!(identity.certificate(), cert);
        assert_eq!(identity.protocol_major(), 3);
        let digest = hash(MessageDigest::sha256(), b"synthetic phone exchange").unwrap();
        let raw = identity.sign(&digest).unwrap();
        assert_eq!(raw.len(), 64);
        let sig = EcdsaSig::from_private_components(
            BigNum::from_slice(&raw[..32]).unwrap(),
            BigNum::from_slice(&raw[32..]).unwrap(),
        )
        .unwrap();
        let mut verifier = Verifier::new(MessageDigest::sha256(), &key).unwrap();
        assert!(
            verifier
                .verify_oneshot(&sig.to_der().unwrap(), b"synthetic phone exchange")
                .unwrap()
        );
        assert!(identity.sign(&[]).is_err());
        assert!(identity.sign(&[0; 64]).is_err());
    }

    #[cfg(feature = "airplay")]
    #[tokio::test]
    async fn airplay_auth_setup_returns_the_file_certificate_and_signs_the_ephemeral_exchange() {
        use crate::{link::LinkClient, protocol::pairing::auth_setup};
        use openssl::{derive::Deriver, symm::decrypt};

        let fixture = Fixture::new();
        let identity_key = ec(Nid::X9_62_PRIME256V1);
        let certificate = fixture.configure(&identity_key, true);
        let client = LinkClient::new(Default::default())
            .unwrap()
            .with_file_identity(FileIdentity::open(&fixture.0).unwrap());

        let phone = PKey::generate_x25519().unwrap();
        let phone_public = phone.raw_public_key().unwrap();
        let request = [&[1][..], &phone_public].concat();
        let response = auth_setup(&request, &client).await.unwrap();
        let (server_public, response) = response.split_at(32);
        let (cert_len, response) = response.split_at(4);
        assert_eq!(
            u32::from_be_bytes(cert_len.try_into().unwrap()) as usize,
            certificate.len()
        );
        let (received_cert, response) = response.split_at(certificate.len());
        assert_eq!(received_cert, certificate);
        let (sig_len, sealed_signature) = response.split_at(4);
        assert_eq!(u32::from_be_bytes(sig_len.try_into().unwrap()), 64);
        assert_eq!(sealed_signature.len(), 64);

        let server = PKey::public_key_from_raw_bytes(server_public, Id::X25519).unwrap();
        let mut deriver = Deriver::new(&phone).unwrap();
        deriver.set_peer(&server).unwrap();
        let shared = deriver.derive_to_vec().unwrap();
        let digest =
            |label: &[u8]| hash(MessageDigest::sha1(), &[label, &shared].concat()).unwrap();
        let raw = decrypt(
            Cipher::aes_128_ctr(),
            &digest(b"AES-KEY")[..16],
            Some(&digest(b"AES-IV")[..16]),
            sealed_signature,
        )
        .unwrap();
        let signature = EcdsaSig::from_private_components(
            BigNum::from_slice(&raw[..32]).unwrap(),
            BigNum::from_slice(&raw[32..]).unwrap(),
        )
        .unwrap();
        let received_cert = Pkcs7::from_der(received_cert).unwrap();
        let public = received_cert.signed().unwrap().certificates().unwrap()[0]
            .public_key()
            .unwrap();
        let mut verifier = Verifier::new(MessageDigest::sha256(), &public).unwrap();
        verifier.update(server_public).unwrap();
        verifier.update(&phone_public).unwrap();
        assert!(verifier.verify(&signature.to_der().unwrap()).unwrap());
    }

    #[test]
    fn der_rsa_signs_sha1_digest_once_with_pkcs1() {
        let fixture = Fixture::new();
        let key = PKey::from_rsa(Rsa::generate(1024).unwrap()).unwrap();
        let cert = fixture.configure(&key, false);
        let identity = FileIdentity::open(&fixture.0).unwrap();
        assert_eq!(identity.certificate(), cert);
        assert_eq!(identity.protocol_major(), 2);
        let digest = hash(MessageDigest::sha1(), b"synthetic challenge").unwrap();
        let signature = identity.sign(&digest).unwrap();
        let mut verifier = Verifier::new(MessageDigest::sha1(), &key).unwrap();
        assert!(
            verifier
                .verify_oneshot(&signature, b"synthetic challenge")
                .unwrap()
        );
        assert!(identity.sign(&[0; 32]).is_err());
    }

    #[test]
    fn refuses_mismatched_unsupported_encrypted_or_trailing_identities() {
        let fixture = Fixture::new();
        let key = ec(Nid::X9_62_PRIME256V1);
        fixture.configure(&key, false);
        fixture.put(
            "identity.pk8",
            &ec(Nid::X9_62_PRIME256V1).private_key_to_pkcs8().unwrap(),
        );
        assert!(FileIdentity::open(&fixture.0).is_err());
        for bytes in [
            key.private_key_to_pem_pkcs8_passphrase(Cipher::aes_256_cbc(), b"test")
                .unwrap(),
            key.private_key_to_pkcs8_passphrase(Cipher::aes_256_cbc(), b"test")
                .unwrap(),
            [
                key.private_key_to_pkcs8().unwrap().as_slice(),
                b"trailing bytes",
            ]
            .concat(),
        ] {
            fixture.put("identity.pk8", &bytes);
            assert!(FileIdentity::open(&fixture.0).is_err());
        }
        fixture.configure(&ec(Nid::SECP384R1), false);
        assert!(FileIdentity::open(&fixture.0).is_err());
        fixture.put("certificate.p7b", &[0x30, 0]);
        assert!(FileIdentity::open(&fixture.0).is_err());
    }

    #[test]
    fn refuses_partial_pairs_publicly_readable_keys_symlinks_and_oversized_files() {
        let fixture = Fixture::new();
        assert!(FileIdentity::open(&fixture.0).is_err());
        let key = ec(Nid::X9_62_PRIME256V1);
        fixture.configure(&key, false);
        let private = fixture.0.join("identity.pk8");
        fs::set_permissions(&private, fs::Permissions::from_mode(0o644)).unwrap();
        assert_eq!(
            FileIdentity::open(&fixture.0).err().unwrap().kind(),
            io::ErrorKind::PermissionDenied
        );
        fs::set_permissions(&private, fs::Permissions::from_mode(0o600)).unwrap();
        let other = fixture.0.join("other");
        fs::rename(&private, &other).unwrap();
        symlink(&other, &private).unwrap();
        assert!(FileIdentity::open(&fixture.0).is_err());
        fs::remove_file(&private).unwrap();
        fixture.put("identity.pk8", &vec![0; MAX_FILE as usize + 1]);
        assert_eq!(
            FileIdentity::open(&fixture.0).err().unwrap().kind(),
            io::ErrorKind::InvalidData
        );
        fs::remove_file(private).unwrap();
        assert!(FileIdentity::open(&fixture.0).is_err());
    }
}
