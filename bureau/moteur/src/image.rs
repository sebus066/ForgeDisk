//! Reconnaît une image d'après son contenu et la décompresse à la volée, sans outil extérieur.
use crate::{fail, read_full, Error, Result};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind { Raw, Gzip, Bzip2, Xz, Zstd, Zip }

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImageInfo {
    pub path: PathBuf,
    pub name: String,
    pub kind: Kind,
    pub file_size: u64,
    /// Taille décompressée, quand le format l'indique de façon fiable.
    pub exact_size: Option<u64>,
    /// Taille minimale certaine, pour refuser d'emblée un disque trop petit.
    pub minimum_size: u64,
    pub zip_entry: Option<String>,
    pub has_partition_table: bool,
    pub is_windows: bool,
}

const EXTENSIONS: [&str; 9] = ["img", "iso", "bin", "raw", "dd", "wic", "sdcard", "hddimg", "rpi-sdimg"];

pub fn inspect(path: &Path) -> Result<ImageInfo> {
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut file = File::open(path).map_err(|e| Error(format!("Impossible d'ouvrir {name} : {e}")))?;
    let meta = file.metadata()?;
    if !meta.is_file() { return fail("Ce n'est pas un fichier.") }
    let size = meta.len();
    if size == 0 { return fail("Ce fichier est vide.") }
    let head = bytes(&mut file, 0, 6);
    if size >= 512 && bytes(&mut file, size - 512, 4) == b"koly" {
        return fail("Les images .dmg d'Apple ne sont pas prises en charge. Convertis-la d'abord en image brute.");
    }
    let mut info = ImageInfo { path: path.into(), name, kind: Kind::Raw, file_size: size, exact_size: None,
                               minimum_size: 0, zip_entry: None, has_partition_table: false, is_windows: false };
    if head.starts_with(&[0x1f, 0x8b]) {
        info.kind = Kind::Gzip;
        // Le format ne garde la taille que modulo 4 Go : c'est un minimum, pas une certitude.
        info.minimum_size = little_endian(&bytes(&mut file, size.saturating_sub(4), 4));
    } else if head.starts_with(b"BZh") { info.kind = Kind::Bzip2 }
    else if head == [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0] {
        info.kind = Kind::Xz;
        info.exact_size = xz_size(&mut file, size);
        info.minimum_size = info.exact_size.unwrap_or(0);
    } else if head.starts_with(&[0x28, 0xb5, 0x2f, 0xfd]) { info.kind = Kind::Zstd }
    else if head.starts_with(b"PK\x03\x04") {
        info.kind = Kind::Zip;
        let (entry, total) = zip_image(path)?;
        info.zip_entry = Some(entry); info.exact_size = Some(total); info.minimum_size = total;
    } else { info.exact_size = Some(size); info.minimum_size = size }

    let mut sector = [0u8; 512];
    let got = with_stream(&info, &Arc::default(), |r| read_full(r, &mut sector).map_err(damaged))?;
    if got == 0 { return fail("Image vide ou illisible.") }
    info.has_partition_table = sector[510] == 0x55 && sector[511] == 0xaa;
    // Les ISO de Windows n'ont pas de table de partitions ; les autres systèmes récents en ont une.
    if info.kind == Kind::Raw && !info.has_partition_table && bytes(&mut file, 32769, 5) == b"CD001" {
        info.is_windows = looks_like_windows(&mut file);
    }
    Ok(info)
}

/// Cherche les noms des fichiers de démarrage de Windows dans les répertoires, placés au début de l'ISO.
/// Évite de monter l'ISO, ce qui demanderait des droits. Le contenu est recontrôlé avant d'effacer.
fn looks_like_windows(file: &mut File) -> bool {
    // L'éditeur est inscrit dans l'en-tête des ISO de Microsoft.
    if bytes(file, 32768 + 318, 128).to_ascii_uppercase().starts_with(b"MICROSOFT CORPORATION") { return true }
    let data: Vec<u8> = bytes(file, 0, 48 << 20).into_iter().filter(|b| *b != 0).map(|b| b.to_ascii_lowercase()).collect();
    let has = |needle: &str| data.windows(needle.len()).any(|w| w == needle.as_bytes());
    has("boot.wim") && (has("bootx64.efi") || has("bootaa64.efi"))
}

fn bytes(file: &mut File, offset: u64, count: usize) -> Vec<u8> {
    let mut buffer = vec![0; count];
    let n = file.seek(SeekFrom::Start(offset)).and_then(|_| read_full(file, &mut buffer)).unwrap_or(0);
    buffer.truncate(n);
    buffer
}

fn little_endian(bytes: &[u8]) -> u64 { bytes.iter().rev().fold(0, |v, b| v << 8 | *b as u64) }

/// Additionne les tailles inscrites dans l'index d'un fichier .xz à flux unique.
fn xz_size(file: &mut File, size: u64) -> Option<u64> {
    let footer = bytes(file, size.checked_sub(12)?, 12);
    if footer.len() != 12 || &footer[10..] != b"YZ" { return None }
    let index_size = (little_endian(&footer[4..8]) + 1) * 4;
    if index_size >= 64 << 20 || index_size + 24 >= size { return None }
    let index = bytes(file, size - 12 - index_size, index_size as usize);
    if index.len() as u64 != index_size || index[0] != 0 { return None }
    let mut at = 1;
    let mut number = || -> Option<u64> {
        let mut value = 0u64;
        for shift in (0..63).step_by(7) {
            let byte = *index.get(at)?;
            at += 1;
            value |= ((byte & 0x7f) as u64) << shift;
            if byte & 0x80 == 0 { return Some(value) }
        }
        None
    };
    let (mut total, mut packed) = (0u64, 0u64);
    for _ in 0..number()? {
        packed = packed.checked_add(number()?.checked_add(3)? / 4 * 4)?;
        total = total.checked_add(number()?)?;
    }
    // En-tête + blocs + index + pied = tout le fichier, sinon il y a plusieurs flux.
    (total > 0 && 12 + packed + index_size + 12 == size).then_some(total)
}

fn zip_image(path: &Path) -> Result<(String, u64)> {
    let mut archive = zip::ZipArchive::new(BufReader::new(File::open(path)?)).map_err(damaged)?;
    let mut images = Vec::new();
    for i in 0..archive.len() {
        let entry = archive.by_index_raw(i).map_err(damaged)?;
        let name = entry.name().to_string();
        let extension = name.rsplit('.').next().unwrap_or("").to_lowercase();
        if entry.size() > 0 && EXTENSIONS.contains(&extension.as_str()) && !name.starts_with("__MACOSX/") {
            images.push((name, entry.size()));
        }
    }
    match images.len() {
        0 => fail("Cette archive zip ne contient pas d'image disque."),
        1 => Ok(images.remove(0)),
        _ => fail("Cette archive zip contient plusieurs images. Décompresse-la et choisis la bonne."),
    }
}

pub fn damaged<E>(_: E) -> Error { Error("L'image compressée est abîmée ou incomplète.".into()) }

struct Counting { file: File, count: Arc<AtomicU64> }
impl Read for Counting {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        let n = self.file.read(buffer)?;
        self.count.fetch_add(n as u64, Ordering::Relaxed);
        Ok(n)
    }
}

/// Donne à `body` le contenu décompressé. `consumed` suit la lecture du fichier, pour la progression.
/// Une archive tronquée ou corrompue produit une erreur de lecture, jamais une fin normale.
pub fn with_stream<T>(info: &ImageInfo, consumed: &Arc<AtomicU64>, body: impl FnOnce(&mut dyn Read) -> Result<T>) -> Result<T> {
    let file = File::open(&info.path).map_err(|e| Error(format!("Impossible d'ouvrir l'image : {e}")))?;
    let input = BufReader::with_capacity(1 << 20, Counting { file, count: consumed.clone() });
    match info.kind {
        Kind::Raw => body(&mut { input }),
        Kind::Gzip => body(&mut flate2::bufread::MultiGzDecoder::new(input)),
        Kind::Bzip2 => body(&mut bzip2::bufread::MultiBzDecoder::new(input)),
        Kind::Xz => body(&mut liblzma::bufread::XzDecoder::new_multi_decoder(input)),
        Kind::Zstd => {
            let mut decoder = zstd::stream::read::Decoder::with_buffer(input)?;
            decoder.window_log_max(31)?;
            body(&mut decoder)
        }
        Kind::Zip => {
            drop(input);
            let mut archive = zip::ZipArchive::new(BufReader::new(File::open(&info.path)?)).map_err(damaged)?;
            let mut entry = archive.by_name(info.zip_entry.as_deref().unwrap_or("")).map_err(damaged)?;
            body(&mut entry)
        }
    }
}
