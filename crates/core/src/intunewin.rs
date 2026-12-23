//! Reads and writes `.intunewin` files, the format Intune takes for Win32 apps.
//!
//! Microsoft doesn't publish the format. It is a zip file with two entries:
//!
//! - `IntuneWinPackage/Contents/IntunePackage.intunewin`: the source folder as a
//!   zip, encrypted. The bytes are an HMAC-SHA256 (32), the AES IV (16), then
//!   the zip in AES-256-CBC with PKCS#7 padding. The HMAC covers the IV and the
//!   encrypted zip.
//! - `IntuneWinPackage/Metadata/Detection.xml`: the keys, the size and the
//!   SHA-256 of the unencrypted zip.
//!
//! CI reads a file made by Microsoft's own tool with [`extract`], and decrypts
//! one made by [`write`] with .NET, so a mistake here can't hide behind itself.

use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::Path;

use aes::Aes256;
use aes::cipher::{Block, BlockModeDecrypt, BlockModeEncrypt, KeyIvInit};
use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use hmac::{Hmac, KeyInit, Mac};
use sha2::{Digest, Sha256};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

const CONTENTS: &str = "IntuneWinPackage/Contents/IntunePackage.intunewin";
const METADATA: &str = "IntuneWinPackage/Metadata/Detection.xml";
const BLOCK: usize = 16;
const MAC_LEN: usize = 32;
const CHUNK: usize = 64 * 1024;

/// Packs the files in `source` (not its subfolders) into `target`.
/// `setup_file` is the file Intune names as the setup file.
pub fn write(source: &Path, setup_file: &str, target: &Path) -> io::Result<()> {
    let mut plain = tempfile::tempfile()?;
    zip_folder(source, &mut plain)?;

    let mut key = [0u8; 32];
    let mut mac_key = [0u8; 32];
    let mut iv = [0u8; BLOCK];
    for secret in [&mut key[..], &mut mac_key[..], &mut iv[..]] {
        getrandom::fill(secret).map_err(io::Error::other)?;
    }

    let mut encrypted = tempfile::tempfile()?;
    let sealed = encrypt(&mut plain, &mut encrypted, &key, &mac_key, &iv)?;

    let b64 = |bytes: &[u8]| BASE64_STANDARD.encode(bytes);
    let detection = format!(
        r#"<?xml version="1.0" encoding="utf-8"?>
<ApplicationInfo xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" ToolVersion="1.8.7.0">
  <Name>{setup}</Name>
  <UnencryptedContentSize>{size}</UnencryptedContentSize>
  <FileName>IntunePackage.intunewin</FileName>
  <SetupFile>{setup}</SetupFile>
  <EncryptionInfo>
    <EncryptionKey>{key}</EncryptionKey>
    <MacKey>{mac_key}</MacKey>
    <InitializationVector>{iv}</InitializationVector>
    <Mac>{mac}</Mac>
    <ProfileIdentifier>ProfileVersion1</ProfileIdentifier>
    <FileDigest>{digest}</FileDigest>
    <FileDigestAlgorithm>SHA256</FileDigestAlgorithm>
  </EncryptionInfo>
</ApplicationInfo>"#,
        setup = escape(setup_file),
        size = sealed.plain_len,
        key = b64(&key),
        mac_key = b64(&mac_key),
        iv = b64(&iv),
        mac = b64(&sealed.mac),
        digest = b64(&sealed.plain_sha256),
    );

    let mut zip = ZipWriter::new(BufWriter::new(File::create(target)?));
    // Encrypted bytes don't compress.
    let stored = SimpleFileOptions::default()
        .compression_method(CompressionMethod::Stored)
        .large_file(encrypted.metadata()?.len() >= u64::from(u32::MAX));
    zip.start_file(CONTENTS, stored)?;
    io::copy(&mut encrypted, &mut zip)?;
    zip.start_file(METADATA, SimpleFileOptions::default())?;
    zip.write_all(detection.as_bytes())?;
    zip.finish()?.flush()
}

/// Checks a `.intunewin` file and unpacks its source folder into `target`.
pub fn extract(package: &Path, target: &Path) -> io::Result<()> {
    let mut outer = ZipArchive::new(BufReader::new(File::open(package)?))?;

    let mut xml = String::new();
    outer.by_name(METADATA)?.read_to_string(&mut xml)?;
    let secret = |name: &str| -> io::Result<Vec<u8>> {
        BASE64_STANDARD
            .decode(element(&xml, name)?)
            .map_err(|_| invalid(format!("{name} in Detection.xml isn't base64")))
    };
    let key: [u8; 32] = exact(secret("EncryptionKey")?)?;
    let mac_key: [u8; 32] = exact(secret("MacKey")?)?;

    let mut plain = tempfile::tempfile()?;
    let sealed = decrypt(&mut outer.by_name(CONTENTS)?, &mut plain, &key, &mac_key)?;
    if sealed.mac[..] != secret("Mac")? {
        return Err(invalid("the HMAC in Detection.xml doesn't match".into()));
    }
    if sealed.plain_sha256[..] != secret("FileDigest")? {
        return Err(invalid("the SHA-256 in Detection.xml doesn't match".into()));
    }
    if element(&xml, "UnencryptedContentSize")? != sealed.plain_len.to_string() {
        return Err(invalid("the size in Detection.xml doesn't match".into()));
    }

    ZipArchive::new(BufReader::new(plain))?.extract(target)?;
    Ok(())
}

struct Sealed {
    mac: [u8; MAC_LEN],
    plain_sha256: [u8; 32],
    plain_len: u64,
}

fn zip_folder(source: &Path, target: &mut File) -> io::Result<()> {
    let mut files = Vec::new();
    for entry in source.read_dir()? {
        let entry = entry?;
        if entry.file_type()?.is_file() {
            files.push(entry.path());
        }
    }
    files.sort();

    let mut zip = ZipWriter::new(BufWriter::new(&mut *target));
    for path in files {
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| invalid(format!("{} has an unusual name", path.display())))?;
        let mut file = File::open(&path)?;
        let options = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Deflated)
            .large_file(file.metadata()?.len() >= u64::from(u32::MAX));
        zip.start_file(name, options)?;
        io::copy(&mut file, &mut zip)?;
    }
    zip.finish()?.flush()?;
    target.seek(SeekFrom::Start(0))?;
    Ok(())
}

/// Writes HMAC, IV and encrypted bytes to `target`, and rewinds it.
fn encrypt(
    plain: &mut impl Read,
    target: &mut File,
    key: &[u8; 32],
    mac_key: &[u8; 32],
    iv: &[u8; BLOCK],
) -> io::Result<Sealed> {
    let mut cipher = cbc::Encryptor::<Aes256>::new(key.into(), iv.into());
    let mut mac = <Hmac<Sha256> as KeyInit>::new_from_slice(mac_key).expect("any length works");
    let mut sha = Sha256::new();
    let mut plain_len = 0u64;

    // The HMAC comes first in the file but is known last.
    target.write_all(&[0; MAC_LEN])?;
    target.write_all(iv)?;
    mac.update(iv);

    let mut buffer = vec![0u8; CHUNK + BLOCK];
    loop {
        let read = read_full(plain, &mut buffer[..CHUNK])?;
        sha.update(&buffer[..read]);
        plain_len += read as u64;

        // PKCS#7: always 1 to 16 bytes, each holding how many there are.
        let last = read < CHUNK;
        let len = if last {
            let padding = BLOCK - read % BLOCK;
            buffer[read..read + padding].fill(padding as u8);
            read + padding
        } else {
            read
        };
        cipher.encrypt_blocks(blocks(&mut buffer[..len]));
        mac.update(&buffer[..len]);
        target.write_all(&buffer[..len])?;
        if last {
            break;
        }
    }

    let mac: [u8; MAC_LEN] = mac.finalize().into_bytes().into();
    target.seek(SeekFrom::Start(0))?;
    target.write_all(&mac)?;
    target.seek(SeekFrom::Start(0))?;
    Ok(Sealed {
        mac,
        plain_sha256: sha.finalize().into(),
        plain_len,
    })
}

/// The reverse of [`encrypt`]. Fails if the HMAC in the file is wrong.
fn decrypt(
    sealed: &mut impl Read,
    target: &mut File,
    key: &[u8; 32],
    mac_key: &[u8; 32],
) -> io::Result<Sealed> {
    let mut stored_mac = [0u8; MAC_LEN];
    let mut iv = [0u8; BLOCK];
    sealed.read_exact(&mut stored_mac)?;
    sealed.read_exact(&mut iv)?;

    let mut cipher = cbc::Decryptor::<Aes256>::new(key.into(), (&iv).into());
    let mut mac = <Hmac<Sha256> as KeyInit>::new_from_slice(mac_key).expect("any length works");
    let mut sha = Sha256::new();
    let mut plain_len = 0u64;
    mac.update(&iv);

    let mut current = vec![0u8; CHUNK];
    let mut next = vec![0u8; CHUNK];
    let mut len = read_full(sealed, &mut current)?;
    if len == 0 {
        return Err(invalid("the package is empty".into()));
    }
    while len > 0 {
        if len % BLOCK != 0 {
            return Err(invalid("the package is cut off".into()));
        }
        let next_len = read_full(sealed, &mut next)?;
        mac.update(&current[..len]);
        cipher.decrypt_blocks(blocks(&mut current[..len]));

        let mut keep = len;
        if next_len == 0 {
            let padding = usize::from(current[len - 1]);
            if !(1..=BLOCK).contains(&padding) {
                return Err(invalid("the package can't be decrypted".into()));
            }
            keep -= padding;
        }
        sha.update(&current[..keep]);
        plain_len += keep as u64;
        target.write_all(&current[..keep])?;
        std::mem::swap(&mut current, &mut next);
        len = next_len;
    }

    mac.verify((&stored_mac).into())
        .map_err(|_| invalid("the package was changed or its HMAC is wrong".into()))?;
    target.seek(SeekFrom::Start(0))?;
    Ok(Sealed {
        mac: stored_mac,
        plain_sha256: sha.finalize().into(),
        plain_len,
    })
}

fn blocks(bytes: &mut [u8]) -> &mut [Block<Aes256>] {
    let (blocks, rest) = Block::<Aes256>::slice_as_chunks_mut(bytes);
    debug_assert!(rest.is_empty());
    blocks
}

/// Fills `buffer` as far as the input goes.
fn read_full(input: &mut impl Read, buffer: &mut [u8]) -> io::Result<usize> {
    let mut filled = 0;
    while filled < buffer.len() {
        match input.read(&mut buffer[filled..]) {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(filled)
}

fn element<'a>(xml: &'a str, name: &str) -> io::Result<&'a str> {
    xml.split_once(&format!("<{name}>"))
        .and_then(|(_, rest)| rest.split_once(&format!("</{name}>")))
        .map(|(value, _)| value)
        .ok_or_else(|| invalid(format!("Detection.xml has no {name}")))
}

fn exact<const N: usize>(bytes: Vec<u8>) -> io::Result<[u8; N]> {
    bytes
        .try_into()
        .map_err(|_| invalid("a key in Detection.xml has the wrong length".into()))
}

fn invalid(message: String) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn round_trip(content: &[u8]) {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source");
        fs::create_dir(&source).unwrap();
        fs::write(source.join("setup.exe"), content).unwrap();
        fs::write(source.join("install.cmd"), "setup.exe /S").unwrap();

        let package = dir.path().join("app.intunewin");
        write(&source, "install.cmd", &package).unwrap();
        let out = dir.path().join("out");
        extract(&package, &out).unwrap();
        assert_eq!(fs::read(out.join("setup.exe")).unwrap(), content);
        assert_eq!(fs::read(out.join("install.cmd")).unwrap(), b"setup.exe /S");
    }

    #[test]
    fn what_goes_in_comes_out() {
        round_trip(b"");
        round_trip(b"small");
        // Doesn't compress, so it spans several chunks.
        let mut large = vec![0u8; 3 * CHUNK + 5];
        getrandom::fill(&mut large).unwrap();
        round_trip(&large);
    }

    #[test]
    fn padding_is_right_around_block_and_chunk_edges() {
        for len in [0, 1, 15, 16, 17, CHUNK - 1, CHUNK, CHUNK + 1, 2 * CHUNK] {
            let plain = vec![7u8; len];
            let (key, mac_key, iv) = ([1; 32], [2; 32], [3; 16]);
            let mut sealed = tempfile::tempfile().unwrap();
            encrypt(&mut &plain[..], &mut sealed, &key, &mac_key, &iv).unwrap();
            let expected = MAC_LEN + BLOCK + (len / BLOCK + 1) * BLOCK;
            assert_eq!(sealed.metadata().unwrap().len(), expected as u64);

            let mut out = tempfile::tempfile().unwrap();
            decrypt(&mut sealed, &mut out, &key, &mac_key).unwrap();
            let mut back = Vec::new();
            out.read_to_end(&mut back).unwrap();
            assert_eq!(back, plain, "{len}");
        }
    }

    #[test]
    fn a_changed_package_is_refused() {
        let (key, mac_key) = ([1; 32], [2; 32]);
        let mut sealed = tempfile::tempfile().unwrap();
        encrypt(&mut &b"content"[..], &mut sealed, &key, &mac_key, &[3; 16]).unwrap();
        let mut bytes = Vec::new();
        sealed.read_to_end(&mut bytes).unwrap();
        bytes[MAC_LEN] ^= 1; // The IV: the padding stays right, so only the HMAC can tell.
        let mut out = tempfile::tempfile().unwrap();
        let error = decrypt(&mut &bytes[..], &mut out, &key, &mac_key)
            .err()
            .unwrap();
        assert!(error.to_string().contains("HMAC"));
    }
}
