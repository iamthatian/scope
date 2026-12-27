//! Haru authenticated envelopes. Keychain and CloudKit handles never enter this crate.
use aes_gcm::{
    aead::{Aead, Payload},
    Aes256Gcm, KeyInit,
};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;
pub mod policy;

pub const MAGIC: &[u8] = b"HARU-SEALED-3";
const SUITE: u8 = 1; // AES-256-GCM, random 96-bit nonce and full tag
const HEADER: usize = MAGIC.len() + 3 + 8 + 32 + 32;
const WRAPPED: usize = 12 + 32 + 16;
fn domain_id(d: &str) -> Option<u8> {
    Some(match d {
        "Notes" => 1,
        "Tasks" => 2,
        "Journal" => 3,
        _ => return None,
    })
}
fn context(header: &[u8], name: &str) -> Option<Vec<u8>> {
    if name.is_empty() || name.len() > 4096 {
        return None;
    }
    let mut aad = header.to_vec();
    aad.extend(name.as_bytes());
    Some(aad)
}
fn encrypt(key: &[u8], data: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
    let mut nonce = [0u8; 12];
    getrandom::fill(&mut nonce).ok()?;
    let mut out = nonce.to_vec();
    out.extend(
        Aes256Gcm::new_from_slice(key)
            .ok()?
            .encrypt(&nonce.into(), Payload { msg: data, aad })
            .ok()?,
    );
    Some(out)
}
fn decrypt(key: &[u8], data: &[u8], aad: &[u8]) -> Option<Vec<u8>> {
    let nonce: [u8; 12] = data.get(..12)?.try_into().ok()?;
    Aes256Gcm::new_from_slice(key)
        .ok()?
        .decrypt(
            &nonce.into(),
            Payload {
                msg: &data[12..],
                aad,
            },
        )
        .ok()
}
/// An independent data key per payload. Bind domain, purpose, library,
/// epoch, wrapping key ID and immutable object ID to both AEAD operations.
pub struct Scope<'a> {
    pub domain: &'a str,
    pub purpose: &'a str,
    pub library: &'a [u8],
    pub epoch: u64,
    pub name: &'a str,
}
impl Scope<'_> {
    fn header(&self, key: &[u8]) -> Option<Vec<u8>> {
        if self.epoch == 0 || self.library.len() != 32 || key.len() != 32 {
            return None;
        }
        let purpose = match self.purpose {
            "cloud" => 1,
            "backup" => 2,
            "manifest" => 3,
            "checkpoint" => 4,
            "keyring" => 5,
            "snapshot" => 6,
            _ => return None,
        };
        let mut h = MAGIC.to_vec();
        h.extend([SUITE, domain_id(self.domain)?, purpose]);
        h.extend(self.epoch.to_be_bytes());
        h.extend(self.library);
        h.extend(Sha256::digest(key));
        Some(h)
    }
    pub fn seal(&self, key: &[u8], bytes: &[u8]) -> Option<Vec<u8>> {
        let mut out = self.header(key)?;
        let aad = context(&out, self.name)?;
        let mut dek = Zeroizing::new([0u8; 32]);
        getrandom::fill(dek.as_mut()).ok()?;
        out.extend(encrypt(key, dek.as_ref(), &aad)?);
        out.extend(encrypt(dek.as_ref(), bytes, &context(&out, self.name)?)?);
        Some(out)
    }
    pub fn open(&self, key: &[u8], bytes: &[u8]) -> Option<Vec<u8>> {
        let h = bytes.get(..HEADER)?;
        if h != self.header(key)? {
            return None;
        }
        let wrapped = bytes.get(HEADER..HEADER + WRAPPED)?;
        let dek = Zeroizing::new(decrypt(key, wrapped, &context(h, self.name)?)?);
        decrypt(
            &dek,
            &bytes[HEADER + WRAPPED..],
            &context(&bytes[..HEADER + WRAPPED], self.name)?,
        )
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn all_domains_and_purposes() {
        for domain in ["Notes", "Tasks", "Journal"] {
            for purpose in [
                "cloud",
                "backup",
                "manifest",
                "checkpoint",
                "keyring",
                "snapshot",
            ] {
                let s = Scope {
                    domain,
                    purpose,
                    library: &[4; 32],
                    epoch: 1,
                    name: "object",
                };
                let k = [1; 32];
                let mut v = s.seal(&k, b"private").unwrap();
                assert_eq!(s.open(&k, &v).unwrap(), b"private");
                assert_ne!(v, s.seal(&k, b"private").unwrap());
                assert!(s.open(&[2; 32], &v).is_none());
                assert!(Scope { epoch: 2, ..s }.open(&k, &v).is_none());
                assert!(Scope { name: "wrong", ..s }.open(&k, &v).is_none());
                for i in 0..v.len() {
                    assert!(s.open(&k, &v[..i]).is_none());
                    v[i] ^= 1;
                    assert!(s.open(&k, &v).is_none());
                    v[i] ^= 1;
                }
            }
        }
    }
}
