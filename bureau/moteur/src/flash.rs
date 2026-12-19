//! Écriture d'un flux sur un disque, puis relecture complète.
use crate::device::{Aligned, Device};
use crate::drives::{self, Drive};
use crate::image::{self, ImageInfo, Kind};
use crate::{fail, format_bytes, hex, read_full, windows_media, Cancel, Error, Meter, Phase, Progress, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Read;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Arc};
use std::time::Instant;

pub const CHUNK: usize = 4 << 20;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Outcome { pub bytes: u64, pub sha256: String, pub seconds: f64, pub ejected: bool, pub bootable: bool }

/// Raison pour laquelle cette image ne peut pas aller sur ce disque.
pub fn obstacle(minimum: u64, file: Option<&std::path::Path>, drive: &Drive) -> Option<String> {
    if !drive.writable { return Some("Protégé en écriture".into()) }
    if minimum > drive.size { return Some("Trop petit pour cette image".into()) }
    if file.is_some_and(|f| drives::contains(drive, f)) { return Some("Contient l'image à flasher".into()) }
    None
}

#[derive(Default, Clone, Copy)]
pub struct Options { pub allow_virtual: bool, pub corrupt: bool }

/// Bloquant. Tous les contrôles passent avant d'effacer quoi que ce soit.
pub fn run(info: &ImageInfo, drive: &Drive, options: Options, cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<Outcome> {
    let start = Instant::now();
    send(Progress { phase: Phase::Preparing, fraction: None, bytes: 0, speed: 0.0 });
    // L'image a pu changer depuis l'affichage, et le numéro du disque changer de main.
    if image::inspect(&info.path)? != *info { return fail("L'image a été modifiée depuis sa sélection. Choisis-la à nouveau.") }
    let check = || -> Result<()> {
        if !drives::list(options.allow_virtual)?.contains(drive) {
            return fail("Le disque a changé ou a été débranché. Choisis-le à nouveau.");
        }
        match obstacle(info.minimum_size, Some(&info.path), drive) { Some(o) => fail(o + "."), None => Ok(()) }
    };
    check()?;

    let (bytes, sha256) = if info.is_windows {
        windows_media::with_source(&info.path, cancel, |root| {
            let media = windows_media::Media::plan(root, drive.size)?;
            check()?;
            let total = media.len();
            let open = |body: &mut dyn FnMut(&mut dyn Read) -> Result<()>| body(&mut media.reader());
            write_and_verify(drive, &open, &|_| None, Some(total), options, cancel, send)
        })?
    } else {
        let consumed: Arc<AtomicU64> = Arc::default();
        let open = |body: &mut dyn FnMut(&mut dyn Read) -> Result<()>| image::with_stream(info, &consumed, |r| body(r));
        let fraction = |_: u64| (info.kind != Kind::Zip)
            .then(|| consumed.load(Ordering::Relaxed) as f64 / info.file_size as f64);
        write_and_verify(drive, &open, &fraction, info.exact_size, options, cancel, send)?
    };
    let ejected = drives::eject(drive);
    Ok(Outcome { bytes, sha256, seconds: start.elapsed().as_secs_f64(), ejected,
                 bootable: info.has_partition_table || info.is_windows })
}

type Open<'a> = dyn Fn(&mut dyn FnMut(&mut dyn Read) -> Result<()>) -> Result<()> + Sync + 'a;

fn write_and_verify(drive: &Drive, open: &Open, fraction: &(dyn Fn(u64) -> Option<f64> + Sync), exact: Option<u64>,
                    options: Options, cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<(u64, String)> {
    cancel.check()?;
    let mut device = drives::open(drive)?;
    if device.size() != drive.size { return fail("Le disque ouvert n'est pas celui choisi.") }
    if device.block() == 0 || CHUNK % device.block() != 0 { return fail("Taille du disque illisible.") }
    let (length, digest) = write(&mut *device, open, fraction, exact, cancel, send)?;
    if options.corrupt { let mut junk = Aligned::new(4096); junk.fill(0x5a); device.write_at(&junk, 1 << 20)?; }
    verify(&mut *device, length, &digest, cancel, send)?;
    Ok((length, hex(&digest)))
}

pub fn write(device: &mut dyn Device, open: &Open, fraction: &(dyn Fn(u64) -> Option<f64> + Sync), exact: Option<u64>,
             cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<(u64, Vec<u8>)> {
    let block = device.block();
    let mut first: Option<Aligned> = None;
    let mut first_length = 0;
    let mut hash = Sha256::new();
    let mut offset = 0u64;
    std::thread::scope(|scope| -> Result<()> {
        // La décompression tourne en parallèle de l'écriture, avec quatre tampons qui circulent.
        let (full_in, full_out) = mpsc::sync_channel::<Result<(Aligned, usize)>>(4);
        let (empty_in, empty_out) = mpsc::channel::<Aligned>();
        for _ in 0..4 { let _ = empty_in.send(Aligned::new(CHUNK)); }
        scope.spawn(move || {
            let outcome = open(&mut |reader| {
                // L'autre bout fermé signifie un arrêt : on s'arrête sans bruit.
                while let Ok(mut buffer) = empty_out.recv() {
                    let n = read_full(reader, &mut buffer)
                        .map_err(|e| if e.raw_os_error().is_some() { Error(format!("Lecture de l'image impossible : {e}")) } else { image::damaged(e) })?;
                    if n == 0 || full_in.send(Ok((buffer, n))).is_err() { break }
                }
                Ok(())
            });
            if let Err(e) = outcome { let _ = full_in.send(Err(e)); }
        });
        let mut meter = Meter::new(Phase::Writing, 0, send);
        for item in full_out {
            cancel.check()?;
            let (mut buffer, count) = item?;
            // Le disque n'écrit que des blocs entiers : on complète le dernier avec des zéros.
            let length = count.div_ceil(block) * block;
            buffer[count..length].fill(0);
            if offset + length as u64 > device.size() { return fail("L'image décompressée est plus grande que le disque.") }
            hash.update(&buffer[..length]);
            if offset == 0 {
                // Le début (table de partitions) est écrit en dernier : un flash interrompu
                // ne laisse pas un disque qui semble prêt.
                let mut zero = Aligned::new(CHUNK);
                std::mem::swap(&mut zero, &mut buffer);
                first = Some(zero);
                first_length = length;
            }
            device.write_at(&buffer[..length], offset).map_err(|e| Error(format!("Erreur d'écriture à {} : {e}", format_bytes(offset))))?;
            offset += length as u64;
            let _ = empty_in.send(buffer);
            meter.report(offset, exact.map(|t| offset as f64 / t as f64).or_else(|| fraction(offset)));
        }
        Ok(())
    })?;
    let Some(first) = first else { return fail("Image vide.") };
    cancel.check()?;
    send(Progress { phase: Phase::Finishing, fraction: None, bytes: offset, speed: 0.0 });
    let unconfirmed = |e: Error| Error(format!("Le disque n'a pas confirmé l'écriture : {e}"));
    device.sync().map_err(unconfirmed)?;
    device.write_at(&first[..first_length], 0)?;
    device.sync().map_err(unconfirmed)?;
    Ok((offset, hash.finalize().to_vec()))
}

fn verify(device: &mut dyn Device, length: u64, expected: &[u8], cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<()> {
    let mut buffer = Aligned::new(CHUNK);
    let mut hash = Sha256::new();
    let mut offset = 0u64;
    let mut meter = Meter::new(Phase::Verifying, 0, send);
    while offset < length {
        cancel.check()?;
        let count = (length - offset).min(CHUNK as u64) as usize;
        device.read_at(&mut buffer[..count], offset).map_err(|e| Error(format!("Relecture impossible à {} : {e}", format_bytes(offset))))?;
        hash.update(&buffer[..count]);
        offset += count as u64;
        meter.report(offset, Some(offset as f64 / length as f64));
    }
    if hash.finalize().as_slice() != expected {
        return fail("La vérification a échoué : le contenu relu ne correspond pas à l'image. \
                     La carte ou la clé est probablement défectueuse, ou sa capacité est fausse.");
    }
    Ok(())
}
