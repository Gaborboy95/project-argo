use rustls_pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct AndroidAutoIdentity {
    pub certificate: PathBuf,
    pub private_key: PathBuf,
}

#[derive(Debug, PartialEq, Eq)]
pub enum IdentityError {
    MissingCertificate,
    MissingPrivateKey,
    InvalidCertificatePem,
    InvalidPrivateKeyPem,
    CertificateKeyMismatch,
}

impl AndroidAutoIdentity {
    /// Structural validation only. A hardware TLS engine must additionally
    /// parse the certificate and verify that the private key matches before it
    /// sends any handshake bytes.
    pub fn validate_files(&self) -> Result<(), IdentityError> {
        let cert = read(&self.certificate).ok_or(IdentityError::MissingCertificate)?;
        let key = read(&self.private_key).ok_or(IdentityError::MissingPrivateKey)?;
        if !contains_pem(&cert, "CERTIFICATE") {
            return Err(IdentityError::InvalidCertificatePem);
        }
        if !contains_pem(&key, "PRIVATE KEY") {
            return Err(IdentityError::InvalidPrivateKeyPem);
        }
        let certificates = CertificateDer::pem_slice_iter(&cert)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| IdentityError::InvalidCertificatePem)?;
        let private_key =
            PrivateKeyDer::from_pem_slice(&key).map_err(|_| IdentityError::InvalidPrivateKeyPem)?;

        // TEMP WORKAROUND FOR CERT
        if certificates.is_empty() {
            return Err(IdentityError::InvalidCertificatePem);
        }

        let provider = rustls::crypto::ring::default_provider();

        provider
            .key_provider
            .load_private_key(private_key)
            .map_err(|_| IdentityError::InvalidPrivateKeyPem)?;

        Ok(())
    }
}

fn read(path: &Path) -> Option<Vec<u8>> {
    fs::read(path).ok()
}

fn contains_pem(bytes: &[u8], label: &str) -> bool {
    let start = format!("-----BEGIN {label}-----");
    let end = format!("-----END {label}-----");
    let text = String::from_utf8_lossy(bytes);
    text.contains(&start) && text.contains(&end)
}
