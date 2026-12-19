use moteur::catalog::*;
use moteur::device::Device;
use moteur::image::{self, Kind};
use moteur::*;
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::Arc;

struct Folder(PathBuf);
impl Folder {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!("forgedisk-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        Folder(path)
    }
    fn write(&self, name: &str, data: &[u8]) -> PathBuf { let p = self.0.join(name); std::fs::create_dir_all(p.parent().unwrap()).unwrap(); std::fs::write(&p, data).unwrap(); p }
}
impl Drop for Folder { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

/// Disque en mémoire ; garde l'ordre des écritures.
struct Memory { data: Vec<u8>, order: Vec<u64> }
impl Device for Memory {
    fn size(&self) -> u64 { self.data.len() as u64 }
    fn block(&self) -> usize { 512 }
    fn write_at(&mut self, data: &[u8], offset: u64) -> Result<()> {
        assert!(data.len() % 512 == 0 && offset % 512 == 0, "écriture non alignée");
        self.data[offset as usize..offset as usize + data.len()].copy_from_slice(data);
        self.order.push(offset);
        Ok(())
    }
    fn read_at(&mut self, data: &mut [u8], offset: u64) -> Result<()> { data.copy_from_slice(&self.data[offset as usize..offset as usize + data.len()]); Ok(()) }
    fn sync(&mut self) -> Result<()> { Ok(()) }
}

/// Image de 9 Mo et quelques, avec une signature de table de partitions.
fn sample() -> Vec<u8> {
    let mut x = 7u32;
    let mut data: Vec<u8> = (0..9_000_700).map(|i| { x = x.wrapping_mul(1664525).wrapping_add(1013904223); if i / 100_000 % 3 == 0 { 0 } else { (x >> 24) as u8 } }).collect();
    data[510] = 0x55; data[511] = 0xaa;
    data
}

fn compressed(data: &[u8]) -> Vec<(&'static str, Kind, Vec<u8>)> {
    let mut gz = flate2::write::GzEncoder::new(vec![], flate2::Compression::fast()); gz.write_all(data).unwrap();
    let mut bz = bzip2::write::BzEncoder::new(vec![], bzip2::Compression::fast()); bz.write_all(data).unwrap();
    let mut xz = liblzma::write::XzEncoder::new(vec![], 0); xz.write_all(data).unwrap();
    let mut zip = zip::ZipWriter::new(std::io::Cursor::new(vec![]));
    let options = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    zip.start_file("lisez-moi.txt", options).unwrap(); zip.write_all(b"bonjour").unwrap();
    zip.start_file("image [1].img", options).unwrap(); zip.write_all(data).unwrap();
    vec![("a.img", Kind::Raw, data.to_vec()), ("a.gz", Kind::Gzip, gz.finish().unwrap()), ("a.bz2", Kind::Bzip2, bz.finish().unwrap()),
         ("a.xz", Kind::Xz, xz.finish().unwrap()), ("a.zst", Kind::Zstd, zstd::encode_all(data, 1).unwrap()), ("a.zip", Kind::Zip, zip.finish().unwrap().into_inner())]
}

#[test]
fn formats_et_ecriture() {
    let (folder, data) = (Folder::new("formats"), sample());
    for (name, kind, content) in compressed(&data) {
        let path = folder.write(name, &content);
        let info = image::inspect(&path).unwrap();
        assert_eq!(info.kind, kind);
        assert!(info.has_partition_table && !info.is_windows, "{name}");
        if matches!(kind, Kind::Raw | Kind::Xz | Kind::Zip) { assert_eq!(info.exact_size, Some(data.len() as u64), "{name}") }
        assert!(info.minimum_size <= data.len() as u64);
        let mut disk = Memory { data: vec![0xee; 12 << 20], order: vec![] };
        let open = |body: &mut dyn FnMut(&mut dyn Read) -> Result<()>| image::with_stream(&info, &Arc::default(), |r| body(r));
        let (length, sum) = flash::write(&mut disk, &open, &|_| None, info.exact_size, &Cancel::default(), &mut |_| {}).unwrap();
        assert_eq!(length, data.len().div_ceil(512) as u64 * 512);
        assert!(disk.data[..data.len()] == data[..], "{name} : contenu différent");
        assert!(disk.data[data.len()..length as usize].iter().all(|b| *b == 0) && disk.data[length as usize] == 0xee);
        assert_eq!(sum, Sha256::digest(&disk.data[..length as usize]).to_vec());
        assert_eq!(*disk.order.last().unwrap(), 0, "le début doit être écrit en dernier");
        // Disque trop petit : erreur, et la table de partitions n'est jamais posée.
        let mut small = Memory { data: vec![0; 8 << 20], order: vec![] };
        assert!(flash::write(&mut small, &open, &|_| None, None, &Cancel::default(), &mut |_| {}).is_err());
        assert!(small.data[510] == 0);
        // Archive coupée : erreur, jamais une fin normale.
        if kind != Kind::Raw {
            let cut = folder.write(&format!("coupe-{name}"), &content[..content.len() * 2 / 3]);
            let mut disk = Memory { data: vec![0; 12 << 20], order: vec![] };
            let outcome = image::inspect(&cut).and_then(|info| {
                let open = |body: &mut dyn FnMut(&mut dyn Read) -> Result<()>| image::with_stream(&info, &Arc::default(), |r| body(r));
                flash::write(&mut disk, &open, &|_| None, None, &Cancel::default(), &mut |_| {})
            });
            assert!(outcome.is_err() && disk.data[510] == 0, "{name} coupée acceptée");
        }
    }
    let stop = Cancel::default();
    stop.request();
    let info = image::inspect(&folder.0.join("a.img")).unwrap();
    let open = |body: &mut dyn FnMut(&mut dyn Read) -> Result<()>| image::with_stream(&info, &Arc::default(), |r| body(r));
    let mut disk = Memory { data: vec![0; 12 << 20], order: vec![] };
    assert_eq!(flash::write(&mut disk, &open, &|_| None, None, &stop, &mut |_| {}).unwrap_err().0, CANCELLED);
    assert!(disk.order.is_empty());
}

#[test]
fn images_refusees() {
    let folder = Folder::new("refus");
    let mut dmg = vec![1u8; 2048]; dmg[1536..1540].copy_from_slice(b"koly");
    assert!(image::inspect(&folder.write("a.dmg", &dmg)).unwrap_err().0.contains(".dmg"));
    assert!(image::inspect(&folder.write("vide.img", b"")).is_err());
    assert!(image::inspect(&folder.0).is_err());
    for count in [0, 2] {
        let mut zip = zip::ZipWriter::new(std::io::Cursor::new(vec![]));
        zip.start_file("a.txt", zip::write::SimpleFileOptions::default()).unwrap(); zip.write_all(b"x").unwrap();
        for i in 0..count { zip.start_file(format!("{i}.img"), zip::write::SimpleFileOptions::default()).unwrap(); zip.write_all(b"x").unwrap(); }
        assert!(image::inspect(&folder.write("a.zip", &zip.finish().unwrap().into_inner())).is_err());
    }
}

#[test]
fn cle_windows() {
    let folder = Folder::new("windows");
    folder.write("iso/efi/boot/bootx64.efi", &[7; 5000]);
    folder.write("iso/sources/boot.wim", &sample());
    folder.write("iso/sources/Un nom très long avec accents.dat", b"bonjour");
    folder.write("iso/sources/vide.txt", b"");
    folder.write("iso/setup.exe", &[3; 4096]);
    for i in 0..300 { folder.write(&format!("iso/support/fichier-numero-{i}.cab"), format!("contenu {i}").as_bytes()); }
    let size = 1u64 << 30;
    let image = windows_media::with_source(&folder.0.join("iso"), &Cancel::default(), |files| {
        let media = windows_media::Media::plan(files, size)?;
        let mut data = Vec::new();
        media.reader().read_to_end(&mut data)?;
        assert_eq!(data.len() as u64, media.len());
        Ok(data)
    }).unwrap();
    assert!(windows_media::Media::plan(&[(folder.0.join("iso/setup.exe"), "setup.exe".into())], 64 << 20).is_err(), "disque trop petit");
    // Laissée pour un contrôle par les outils du système (voir scripts d'essai).
    if let Ok(target) = std::env::var("FORGEDISK_IMAGE_TEMOIN") {
        let mut file = std::fs::File::create(target).unwrap();
        file.write_all(&image).unwrap();
        file.set_len(size).unwrap();
    }
    assert_eq!(&image[510..512], [0x55, 0xaa]);
    std::fs::remove_file(folder.0.join("iso/sources/boot.wim")).unwrap();
    assert!(windows_media::with_source(&folder.0.join("iso"), &Cancel::default(), |_| Ok(())).is_err(), "ISO quelconque acceptée");
}

#[test]
fn noms_et_empreintes() {
    use links::{checksum_in, is_image};
    for name in ["haos_rpi5-64-18.5.img.xz", "a.iso", "raspi-os.zip"] { assert!(is_image(name), "{name}") }
    for name in ["source.zip", "disque.vmdk.zip", "firmware.bin", "a.tar.gz", "img"] { assert_eq!(is_image(name), name == "img", "{name}") }
    let sum = "A".repeat(64);
    let small = sum.to_lowercase();
    for text in [format!("{sum}  a.iso"), format!("{sum} *./x/a.iso\n"), format!("SHA256 (a.iso) = {sum}"), sum.clone()] { assert_eq!(checksum_in(&text, "a.iso"), Some(small.clone()), "{text}") }
    assert_eq!(checksum_in(&format!("{sum}  b.iso"), "a.iso"), None);
    // Une adresse ne peut pas faire écrire hors du dossier de téléchargement.
    let url = url::Url::parse("https://a.fr/x%2F..%2F..%2Fpasswd%3A.img").unwrap();
    assert_eq!(links::file_name(&url), "x_.._.._passwd_.img");
    assert_eq!(natural("a9", "a10"), std::cmp::Ordering::Less);
    assert_eq!(natural("26.04", "25.10"), std::cmp::Ordering::Greater);
    assert_eq!(format_bytes(8_000_000_000), "8 Go");
    assert_eq!(format_bytes(1_234_000_000), "1,23 Go");
    for bad in ["http://a.fr/a.iso", "pas une adresse", "https://local/a.iso"] { assert!(links::resolve(bad).is_err(), "{bad}") }
}

#[test]
fn liste_gardee_hors_ligne() {
    let folder = Folder::new("liste");
    let file = folder.0.join("catalogue.json");
    fn good() -> Result<Vec<SystemImage>> {
        Ok(vec![SystemImage { family: Family::Pc, name: "Essai".into(), detail: "".into(), url: "https://a.fr/a.iso".into(), download_size: Some(1), extracted_size: None, checksum: Checksum::None, icon: None, devices: None }])
    }
    fn bad() -> Result<Vec<SystemImage>> { fail("muet") }
    let first = Listing::default().refresh(&[("Ubuntu", good), ("Debian", bad)], &file, &mut |_| {});
    assert_eq!((first.systems.len(), first.unavailable.clone()), (1, vec!["Debian".to_string()]));
    let stored = Listing::stored(&file);
    assert_eq!((stored.systems.len(), stored.checked), (1, first.checked));
    let mut old = stored.clone();
    old.checked = Some(5);
    let offline = old.refresh(&[("Ubuntu", bad)], &file, &mut |_| {});
    assert_eq!((offline.systems.len(), offline.checked), (1, Some(5)), "hors ligne, la date ne doit pas avancer");
}
