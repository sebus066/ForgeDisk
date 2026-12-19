//! Télécharge une image, reprend un téléchargement interrompu et contrôle l'empreinte.
use crate::catalog::{Checksum, SystemImage};
use crate::{fail, format_bytes, hex, image, links, net, read_full, Cancel, Error, Meter, Phase, Progress, Result, CANCELLED};
use digest::DynDigest;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{sync_channel, RecvTimeoutError};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub fn folder() -> PathBuf { crate::data_folder().join("images") }

/// Le nom contient l'empreinte : une nouvelle version ne peut pas être confondue avec l'ancienne.
fn destination(system: &SystemImage, folder: &Path) -> Result<PathBuf> {
    let url = url::Url::parse(&system.url).map_err(|_| Error("Cette adresse n'est pas valide.".into()))?;
    Ok(folder.join(format!("{}-{}", system.cache_key(), links::file_name(&url))))
}

pub fn is_downloaded(system: &SystemImage, folder: &Path) -> bool {
    // Sans empreinte, rien ne dit que le fichier gardé est encore le bon : on ne le réutilise pas.
    system.checksum != Checksum::None && destination(system, folder).is_ok_and(|d| d.exists())
}

pub fn stored_bytes(folder: &Path) -> u64 {
    std::fs::read_dir(folder).into_iter().flatten().flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum()
}

fn new_hasher(sum: &str) -> Box<dyn DynDigest + Send> {
    match sum.len() { 32 => Box::new(md5::Md5::default()), 128 => Box::new(sha2::Sha512::default()), _ => Box::new(sha2::Sha256::default()) }
}

/// Renvoie une image complète et vérifiée.
pub fn run(system: &SystemImage, folder: &Path, cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<PathBuf> {
    let target = destination(system, folder)?;
    if is_downloaded(system, folder) { return Ok(target) }
    std::fs::create_dir_all(folder)?;
    let mut part = target.clone().into_os_string();
    part.push(".part");
    let part = PathBuf::from(part);
    if system.checksum == Checksum::None {
        // Une reprise pourrait mélanger deux versions sans qu'on s'en aperçoive.
        let _ = std::fs::remove_file(&part);
        let _ = std::fs::remove_file(&target);
    }
    send(Progress { phase: Phase::Downloading, fraction: Some(0.0), bytes: 0, speed: 0.0 });
    let checksum = match &system.checksum {
        Checksum::Published(address) => {
            let name = system.url.rsplit('/').next().unwrap_or("");
            let sum = net::fetch(address).ok().and_then(|t| links::checksum_in(&t, name))
                .ok_or(Error("L'empreinte officielle de cette image est introuvable. Réessaie plus tard.".into()))?;
            Checksum::Download(sum)
        }
        other => other.clone(),
    };
    let wanted = match &checksum { Checksum::Download(s) | Checksum::Extracted(s) => s.clone(), _ => String::new() };

    // L'empreinte couvre tout le fichier : on relit ce qui est déjà là.
    let mut file = OpenOptions::new().create(true).truncate(false).read(true).write(true).open(&part)
        .map_err(|_| Error("Impossible d'écrire dans le dossier de téléchargement.".into()))?;
    let mut hasher = new_hasher(&wanted);
    let mut received = 0u64;
    let mut buffer = vec![0u8; 4 << 20];
    loop {
        cancel.check()?;
        let n = read_full(&mut file, &mut buffer)?;
        if n == 0 { break }
        hasher.update(&buffer[..n]);
        received += n as u64;
    }
    if system.download_size.is_some_and(|s| received > s) { restart(&mut file, &mut *hasher, &mut received)? }
    if let Some(size) = system.download_size {
        let needed = size.saturating_sub(received) + 1_000_000_000;   // on laisse toujours 1 Go à l'ordinateur
        let free = fs4::available_space(folder).unwrap_or(u64::MAX);
        if free < needed { return fail(format!("Pas assez de place sur l'ordinateur : il faut {}, il reste {}.", format_bytes(needed), format_bytes(free))) }
    }
    if received == 0 || Some(received) != system.download_size {
        transfer(system, &mut file, &mut *hasher, &mut received, cancel, send)?;
    }
    file.sync_all()?;
    drop(file);

    send(Progress { phase: Phase::Checking, fraction: None, bytes: received, speed: 0.0 });
    let actual = match &checksum {
        Checksum::Download(_) => hex(&hasher.finalize()),
        Checksum::Extracted(_) => extracted_hash(&part, &wanted, system.extracted_size, cancel, send)?,
        _ => String::new(),
    };
    if actual != wanted {
        let _ = std::fs::remove_file(&part);
        return fail("Le fichier téléchargé ne correspond pas à l'empreinte officielle. Il a été supprimé, rien n'a été flashé.");
    }
    std::fs::rename(&part, &target)?;
    Ok(target)
}

fn restart(file: &mut File, hasher: &mut dyn DynDigest, received: &mut u64) -> Result<()> {
    use std::io::Seek;
    file.set_len(0)?;
    file.rewind()?;
    hasher.reset();
    *received = 0;
    Ok(())
}

fn transfer(system: &SystemImage, file: &mut File, hasher: &mut dyn DynDigest, received: &mut u64, cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<()> {
    let retry = if system.checksum == Checksum::None { "Relance-le." } else { "Relance-le, il reprendra où il en était." };
    let range = format!("bytes={received}-");
    let headers: Vec<(&str, &str)> = if *received > 0 { vec![("Range", &range)] } else { vec![] };
    let response = net::get(&system.url, &headers)?;
    match response.status().as_u16() {
        200 => restart(file, hasher, received)?,   // le serveur renvoie tout depuis le début
        206 if net::header(&response, "content-range").is_some_and(|r| r.starts_with(&format!("bytes {received}-"))) => {}
        206 | 416 => {   // le morceau gardé ne correspond plus au fichier du serveur
            restart(file, hasher, received)?;
            return fail("Le fichier a changé sur le serveur. Relance le téléchargement.");
        }
        code => return fail(format!("Le serveur a répondu par une erreur ({code}).")),
    }
    let expected = net::length(&response).map(|n| *received + n).or(system.download_size);
    // La lecture a son propre fil : un serveur qui se tait ne bloque ni l'annulation ni l'app.
    let (sender, receiver) = sync_channel::<std::io::Result<Vec<u8>>>(8);
    std::thread::spawn(move || {
        let mut reader = response.into_body().into_reader();
        loop {
            let mut chunk = vec![0u8; 256 << 10];
            let message = reader.read(&mut chunk).map(|n| { chunk.truncate(n); chunk });
            let last = !matches!(&message, Ok(c) if !c.is_empty());
            if sender.send(message).is_err() || last { break }
        }
    });
    let mut meter = Meter::new(Phase::Downloading, *received, send);
    let mut heard = Instant::now();
    loop {
        // Le fichier partiel reste, pour reprendre plus tard.
        if cancel.is_requested() { return fail(CANCELLED) }
        match receiver.recv_timeout(Duration::from_millis(200)) {
            Ok(Ok(chunk)) if chunk.is_empty() => break,
            Ok(Ok(chunk)) => {
                file.write_all(&chunk).map_err(|e| Error(format!("Écriture impossible sur l'ordinateur : {e}")))?;
                hasher.update(&chunk);
                *received += chunk.len() as u64;
                heard = Instant::now();
                meter.report(*received, expected.map(|t| *received as f64 / t as f64));
            }
            Err(RecvTimeoutError::Timeout) if heard.elapsed() < Duration::from_secs(60) => {}
            _ => return fail(format!("Le téléchargement s'est interrompu. {retry}")),
        }
    }
    if expected.is_some_and(|t| t != *received) { return fail(format!("Le téléchargement s'est interrompu. {retry}")) }
    Ok(())
}

/// Une archive abîmée est traitée comme une mauvaise empreinte : le fichier sera supprimé.
fn extracted_hash(path: &Path, wanted: &str, size: Option<u64>, cancel: &Cancel, send: &mut dyn FnMut(Progress)) -> Result<String> {
    let Ok(info) = image::inspect(path) else { return Ok("illisible".into()) };
    let mut hasher = new_hasher(wanted);
    let mut meter = Meter::new(Phase::Checking, 0, send);
    let outcome = image::with_stream(&info, &Arc::default(), |reader| {
        let (mut buffer, mut total) = (vec![0u8; 4 << 20], 0u64);
        loop {
            cancel.check()?;
            let n = read_full(reader, &mut buffer).map_err(image::damaged)?;
            if n == 0 { return Ok(()) }
            hasher.update(&buffer[..n]);
            total += n as u64;
            meter.report(total, size.map(|t| total as f64 / t as f64));
        }
    });
    cancel.check()?;
    Ok(if outcome.is_ok() { hex(&hasher.finalize()) } else { "illisible".into() })
}
