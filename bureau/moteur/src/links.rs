//! Transforme une adresse collée en images à flasher : lien direct, dépôt GitHub, ou « auteur/projet ».
use crate::catalog::{Checksum, Family, SystemImage};
use crate::{fail, net, Error, Result};
use regex::Regex;
use serde_json::Value;
use url::Url;

pub fn resolve(text: &str) -> Result<Vec<SystemImage>> {
    let text = text.trim();
    if Regex::new(r"^[\w-][\w-]*/[\w.-]+$").unwrap().is_match(text) {
        let (owner, project) = text.split_once('/').unwrap();
        return github(owner, project, None);
    }
    let address = if text.contains("://") { text.to_string() } else { format!("https://{text}") };
    let url = Url::parse(&address).ok().filter(|u| u.host_str().is_some_and(|h| h.contains('.')))
        .ok_or(Error("Cette adresse n'est pas valide.".into()))?;
    if url.scheme() != "https" { return fail("L'adresse doit commencer par https://") }
    let path: Vec<&str> = url.path().split('/').filter(|p| !p.is_empty()).collect();
    if matches!(url.host_str(), Some("github.com" | "www.github.com")) && path.len() >= 2 {
        let project = path[1].trim_end_matches(".git");
        if path.len() >= 6 && path[2..4] == ["releases", "download"] {
            // Lien direct vers un fichier publié : l'API en donne l'empreinte.
            if let Ok(found) = github(path[0], project, Some(path[4])) {
                if let Some(image) = found.into_iter().find(|i| i.name == file_name(&url)) { return Ok(vec![image]) }
            }
            return Ok(vec![direct(url.as_str())?]);
        }
        if path.len() >= 5 && path[2..4] == ["releases", "tag"] { return github(path[0], project, Some(path[4])) }
        // /raw/ et /blob/ désignent un fichier, le reste désigne le dépôt.
        if path.len() < 5 || !["raw", "blob"].contains(&path[2]) { return github(path[0], project, None) }
        if path[2] == "blob" { return Ok(vec![direct(&address.replacen("/blob/", "/raw/", 1))?]) }
    }
    Ok(vec![direct(url.as_str())?])
}

/// Dernier élément de l'adresse, lisible et sans caractère dangereux pour un nom de fichier.
pub fn file_name(url: &Url) -> String {
    let last = url.path().rsplit('/').next().unwrap_or("");
    let mut bytes = Vec::new();
    let mut rest = last.bytes();
    while let Some(b) = rest.next() {
        if b == b'%' {
            let digits: Vec<u8> = rest.by_ref().take(2).collect();
            bytes.push(std::str::from_utf8(&digits).ok().and_then(|d| u8::from_str_radix(d, 16).ok()).unwrap_or(b'_'));
        } else { bytes.push(b) }
    }
    String::from_utf8_lossy(&bytes).chars().map(|c| if c.is_alphanumeric() || "._+~-() ".contains(c) { c } else { '_' }).collect()
}

pub fn github(owner: &str, project: &str, tag: Option<&str>) -> Result<Vec<SystemImage>> {
    let base = format!("https://api.github.com/repos/{owner}/{project}/releases");
    let address = match tag { Some(tag) => format!("{base}/tags/{tag}"), None => format!("{base}?per_page=10") };
    let response = net::get(&address, &[("Accept", "application/vnd.github+json")])?;
    match response.status().as_u16() {
        200 => {}
        404 => return fail("Dépôt introuvable. Les dépôts privés ne sont pas pris en charge."),
        403 | 429 => return fail("GitHub limite les demandes pour le moment. Réessaie dans une heure."),
        code => return fail(format!("GitHub a répondu par une erreur ({code}).")),
    }
    let data: Value = serde_json::from_str(&net::body(response)?).map_err(|_| Error("Réponse illisible.".into()))?;
    releases(&data, project)
}

pub fn releases(data: &Value, project: &str) -> Result<Vec<SystemImage>> {
    let releases = match data { Value::Array(list) => list.iter().collect(), one => vec![one] };
    let mut found = Vec::new();
    for release in releases {
        if release["draft"] == true { continue }
        let trial = if release["prerelease"] == true { ", version d'essai" } else { "" };
        for asset in release["assets"].as_array().into_iter().flatten() {
            let (Some(name), Some(url)) = (asset["name"].as_str(), asset["browser_download_url"].as_str()) else { continue };
            if !is_image(name) { continue }
            let sum = asset["digest"].as_str().and_then(|d| d.strip_prefix("sha256:"));
            found.push(SystemImage {
                family: Family::Link, name: name.into(), url: url.into(), download_size: asset["size"].as_u64(), extracted_size: None, icon: None, devices: None,
                detail: format!("{project} {}{trial}", release["tag_name"].as_str().unwrap_or("")),
                checksum: sum.map_or(Checksum::None, |s| Checksum::Download(s.to_lowercase())),
            });
        }
    }
    if found.is_empty() { fail("Ce dépôt ne publie pas d'image disque dans ses « releases ».") } else { Ok(found) }
}

/// « haos_rpi5-64-18.5.img.xz » oui ; « source.zip », « disque.vmdk.zip » ou « firmware.bin » non.
pub fn is_image(name: &str) -> bool {
    const IMAGES: [&str; 6] = ["img", "iso", "raw", "wic", "sdcard", "hddimg"];
    let name = name.to_lowercase();
    let parts: Vec<&str> = name.split('.').collect();
    let last = parts[parts.len() - 1];
    if IMAGES.contains(&last) { return true }
    if !["gz", "xz", "bz2", "zst", "zip"].contains(&last) { return false }
    let inner = if parts.len() > 1 { parts[parts.len() - 2] } else { "" };
    if IMAGES.contains(&inner) { return true }
    if ["tar", "vmdk", "vdi", "vhdx", "qcow2", "ova"].contains(&inner) { return false }
    ["image", "sdcard", "raspi", "raspberry", "rpi"].iter().any(|w| name.contains(w))
}

pub fn direct(address: &str) -> Result<SystemImage> {
    let url = Url::parse(address).map_err(|_| Error("Cette adresse n'est pas valide.".into()))?;
    let response = net::head(address)?;
    let code = response.status().as_u16();
    let accepted = (200..300).contains(&code);
    // Certains serveurs refusent HEAD : on laissera le téléchargement trancher.
    if !accepted && ![403, 405, 501].contains(&code) {
        return fail(if code == 404 { "Aucun fichier à cette adresse.".into() } else { format!("Le serveur a répondu par une erreur ({code}).") });
    }
    if accepted && net::header(&response, "content-type").is_some_and(|t| t.starts_with("text/html")) {
        return fail("Cette adresse mène à une page web, pas à une image. Copie le lien du fichier lui-même.");
    }
    let name = file_name(&url);
    Ok(SystemImage {
        family: Family::Link, detail: url.host_str().unwrap_or("").into(), url: address.into(),
        download_size: net::length(&response).filter(|_| accepted), extracted_size: None, icon: None, devices: None,
        checksum: published_checksum(&url, &name).map_or(Checksum::None, Checksum::Download), name,
    })
}

/// Cherche l'empreinte là où les projets la publient d'habitude, à côté du fichier.
fn published_checksum(url: &Url, name: &str) -> Option<String> {
    let mut clean = url.clone();
    clean.set_query(None);
    clean.set_fragment(None);
    let mut candidates = vec![format!("{clean}.sha256"), format!("{clean}.sha256sum")];
    for file in ["SHA256SUMS", "sha256sums", "sha256sums.txt", "sha256sum.txt", "SHA256SUMS.txt"] { candidates.push(clean.join(file).ok()?.into()) }
    net::parallel(&candidates, |c| checksum_in(&net::fetch(c).ok()?, name)).into_iter().flatten().next()
}

fn is_sum(word: &str) -> bool { word.len() == 64 && word.bytes().all(|b| b.is_ascii_hexdigit()) }
fn words(line: &str) -> Vec<&str> { line.split([' ', '\t', '*', '(', ')', '=']).filter(|w| !w.is_empty()).collect() }

pub fn checksum_in(text: &str, name: &str) -> Option<String> {
    let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    for line in &lines {
        let words = words(line);
        let Some(sum) = words.iter().find(|w| is_sum(w)) else { continue };
        // Un fichier .sha256 peut ne contenir que l'empreinte, sans nom.
        let names: Vec<&str> = words.iter().filter(|w| *w != sum && **w != "SHA256").map(|w| w.rsplit('/').next().unwrap()).collect();
        if names.contains(&name) || (names.is_empty() && lines.len() == 1) { return Some(sum.to_lowercase()) }
    }
    None
}

/// Fichier d'empreintes au format GNU (« sha  nom ») ou BSD (« SHA256 (nom) = sha »).
pub fn sums(address: &str) -> Result<Vec<(String, String)>> {
    Ok(net::fetch(address)?.lines().filter_map(|line| {
        let words: Vec<&str> = words(line).into_iter().filter(|w| *w != "SHA256").collect();
        let sum = words.iter().find(|w| is_sum(w))?;
        let name = words.iter().find(|w| *w != sum)?;
        (words.len() == 2 && !name.contains('/')).then(|| (name.to_string(), sum.to_string()))
    }).collect())
}
