//! Liste des systèmes. Elle se met à jour seule ; une source muette garde sa dernière version connue.
use crate::{net, sources, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Family { Pc, Raspberry, Boards, Network, Tools, Link }

/// L'algorithme (MD5, SHA-256 ou SHA-512) se déduit de la longueur.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "value", rename_all = "lowercase")]
pub enum Checksum { Download(String), Extracted(String), Published(String), None }

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SystemImage {
    pub family: Family,
    pub name: String,
    pub detail: String,
    pub url: String,
    pub download_size: Option<u64>,
    pub extracted_size: Option<u64>,
    pub checksum: Checksum,
    pub icon: Option<String>,
    /// Modèles de Raspberry Pi acceptés, dans les mots de la liste officielle (« pi5-64bit »). Absent : pas encore relevés.
    #[serde(default)] pub devices: Option<Vec<String>>,
}

impl SystemImage {
    pub fn id(&self) -> String { format!("{:?}{}{}", self.family, self.name, self.url) }
    pub fn minimum_drive_size(&self) -> u64 { self.extracted_size.or(self.download_size).unwrap_or(0) }
    /// Distingue les versions d'un même nom de fichier dans le dossier de téléchargement.
    pub fn cache_key(&self) -> String {
        match &self.checksum {
            Checksum::Download(sum) | Checksum::Extracted(sum) => sum.chars().filter(|c| c.is_ascii_hexdigit()).take(12).collect(),
            _ => crate::hex(&Sha256::digest(self.url.as_bytes()))[..12].into(),
        }
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Snapshot { pub date: u64, pub systems: Vec<SystemImage> }

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct Listing {
    #[serde(default)] snapshots: HashMap<String, Snapshot>,
    /// Dernière recherche où au moins une source a répondu, en secondes depuis 1970.
    pub checked: Option<u64>,
    /// Sources muettes dont on n'a aucune version gardée.
    #[serde(skip)] pub unavailable: Vec<String>,
    #[serde(skip)] pub systems: Vec<SystemImage>,
}

pub fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()) }
pub fn storage() -> PathBuf { crate::data_folder().join("catalogue.json") }

pub type Load = fn() -> Result<Vec<SystemImage>>;

impl Listing {
    fn rebuild(&mut self) {
        let mut seen = HashSet::new();
        let mut systems = Vec::new();
        for (name, _) in sources::ALL {
            for system in self.snapshots.get(*name).iter().flat_map(|s| &s.systems) {
                // Le catalogue général recoupe nos sources officielles : elles passent devant.
                if (*name != "Quickemu" || !self.is_covered(system)) && seen.insert(system.id()) { systems.push(system.clone()) }
            }
        }
        self.systems = systems;
    }

    fn is_covered(&self, system: &SystemImage) -> bool {
        let own = |name: &str| self.snapshots.contains_key(name);
        let n = &system.name;
        let ends = |list: &[&str]| list.iter().any(|e| n.ends_with(e));
        own("Ubuntu") && n.strip_prefix("Ubuntu ").is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit()))
            || own("Arch Linux") && n.starts_with("Arch Linux")
            || own("Debian") && n.starts_with("Debian") && ends(&["GNOME", "KDE", "Xfce", "installation réseau"])
            || own("Fedora") && n.starts_with("Fedora") && ends(&["Workstation", "KDE"])
    }

    /// Dernière liste connue, affichée tout de suite et sans réseau.
    pub fn stored(file: &Path) -> Listing {
        let mut listing: Listing = std::fs::read(file).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        listing.rebuild();
        listing
    }

    pub fn refresh(mut self, sources: &[(&'static str, Load)], file: &Path, update: &mut dyn FnMut(&Listing)) -> Listing {
        self.unavailable.clear();
        let mut answered = false;
        let (sender, receiver) = std::sync::mpsc::channel();
        for (name, load) in sources.iter().copied() {
            let sender = sender.clone();
            // Une page qui change de forme ne doit faire tomber que sa propre source.
            std::thread::spawn(move || { let _ = sender.send((name, std::panic::catch_unwind(load).ok().and_then(|r| r.ok()))); });
        }
        drop(sender);
        for (name, systems) in receiver {
            match systems {
                Some(systems) if !systems.is_empty() => { self.snapshots.insert(name.into(), Snapshot { date: now(), systems }); answered = true }
                _ if !self.snapshots.contains_key(name) => self.unavailable.push(name.into()),
                _ => {}
            }
            self.rebuild();
            update(&self);
        }
        // Tout a échoué : sans doute pas de réseau. On ne prétend pas avoir vérifié.
        if answered {
            self.checked = Some(now());
            if let (Some(folder), Ok(data)) = (file.parent(), serde_json::to_vec(&self)) {
                let part = file.with_extension("part");
                let _ = std::fs::create_dir_all(folder);
                if std::fs::write(&part, data).is_ok() { let _ = std::fs::rename(part, file); }
            }
        }
        self
    }
}

/// Complète la taille des systèmes dont le catalogue ne la donne pas.
pub fn with_sizes(mut systems: Vec<SystemImage>) -> Vec<SystemImage> {
    let sizes = net::parallel(&systems, |s| match s.download_size {
        Some(size) => Some(size),
        None => net::head(&s.url).ok().filter(|r| r.status() == 200).and_then(|r| net::length(&r)),
    });
    for (system, size) in systems.iter_mut().zip(sizes) { system.download_size = size }
    systems
}

/// Comparaison où « 9 » vient avant « 10 », sans tenir compte des majuscules.
pub fn natural(a: &str, b: &str) -> Ordering {
    let (a, b) = (a.to_lowercase(), b.to_lowercase());
    let (mut x, mut y) = (a.as_str(), b.as_str());
    loop {
        match (x.chars().next(), y.chars().next()) {
            (None, None) => return Ordering::Equal,
            (None, _) => return Ordering::Less,
            (_, None) => return Ordering::Greater,
            (Some(c), Some(d)) if c.is_ascii_digit() && d.is_ascii_digit() => {
                let split = |s: &str| s.find(|c: char| !c.is_ascii_digit()).unwrap_or(s.len());
                let (n, m) = (split(x), split(y));
                let (p, q) = (x[..n].trim_start_matches('0'), y[..m].trim_start_matches('0'));
                match p.len().cmp(&q.len()).then(p.cmp(q)) { Ordering::Equal => {} other => return other }
                (x, y) = (&x[n..], &y[m..]);
            }
            (Some(c), Some(d)) if c != d => return c.cmp(&d),
            (Some(c), Some(d)) => (x, y) = (&x[c.len_utf8()..], &y[d.len_utf8()..]),
        }
    }
}
