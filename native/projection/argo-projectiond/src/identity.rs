use openssl::x509::X509;
use rustls::{crypto::CryptoProvider, sign::CertifiedKey};
use rustls_pki_types::{CertificateDer, PrivatePkcs8KeyDer, pem::PemObject};
use std::fs;
use std::path::PathBuf;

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
    pub fn validate_files(&self) -> Result<(), IdentityError> {
        self.certified_key(&rustls::crypto::ring::default_provider())
            .map(|_| ())
    }

    pub(crate) fn certified_key(
        &self,
        provider: &CryptoProvider,
    ) -> Result<CertifiedKey, IdentityError> {
        let cert = fs::read(&self.certificate).map_err(|_| IdentityError::MissingCertificate)?;
        let key = fs::read(&self.private_key).map_err(|_| IdentityError::MissingPrivateKey)?;
        let certificates = CertificateDer::pem_slice_iter(&cert)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| IdentityError::InvalidCertificatePem)?;
        if certificates.is_empty() {
            return Err(IdentityError::InvalidCertificatePem);
        }
        let der = PrivatePkcs8KeyDer::from_pem_slice(&key)
            .map_err(|_| IdentityError::InvalidPrivateKeyPem)?;
        let signing_key = provider
            .key_provider
            .load_private_key(der.into())
            .map_err(|_| IdentityError::InvalidPrivateKeyPem)?;
        let certified = CertifiedKey::new(certificates, signing_key);
        match certified.keys_match() {
            Ok(()) => {}
            Err(rustls::Error::InvalidCertificate(_)) => {
                // Older provisioned Android Auto head units use local X.509 v1
                // certificates. WebPKI only parses v3. Check the v1 leaf's SPKI
                // against the actual signer and send the original DER unchanged.
                let invalid = || IdentityError::InvalidCertificatePem;
                let der = certified.cert[0].as_ref();
                let leaf = X509::from_der(der).map_err(|_| invalid())?;
                if leaf.version() != 0 || leaf.to_der().map_err(|_| invalid())? != der {
                    return Err(invalid());
                }
                let spki = leaf
                    .public_key()
                    .and_then(|key| key.public_key_to_der())
                    .map_err(|_| invalid())?;
                if !certified
                    .key
                    .public_key()
                    .is_some_and(|public| public.as_ref() == spki.as_slice())
                {
                    return Err(IdentityError::CertificateKeyMismatch);
                }
            }
            Err(_) => return Err(IdentityError::CertificateKeyMismatch),
        }
        Ok(certified)
    }
}
