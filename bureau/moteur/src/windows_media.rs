//! Clé d'installation Windows. Une ISO Windows copiée telle quelle ne démarre pas sur une clé : il faut une
//! partition FAT32 contenant ses fichiers. On la fabrique comme une image, dans un flux continu, pour
//! l'écrire et la vérifier exactement comme les autres. Démarre sur les PC en UEFI.
use crate::{command, fail, format_bytes, Cancel, Result};
use std::collections::HashSet;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

const SECTOR: u64 = 512;
const START: u64 = 2048;          // la partition commence à 1 Mio
const RESERVED: u64 = 32;
const FAT32_LIMIT: u64 = u32::MAX as u64;

// MARK: Source

/// Donne accès aux fichiers de l'ISO (ou d'un dossier, pour les essais), avec install.wim découpé si besoin.
pub fn with_source<T>(iso: &Path, cancel: &Cancel, body: impl FnOnce(&[(PathBuf, String)]) -> Result<T>) -> Result<T> {
    let limit = std::env::var("FORGEDISK_LIMITE_WIM").ok().and_then(|v| v.parse().ok()).unwrap_or(FAT32_LIMIT);
    let mount = if iso.is_dir() { None } else { Some(Mounted::new(iso)?) };
    let root = mount.as_ref().map_or(iso, |m| &m.path);
    let mut files = Vec::new();
    walk(root, "", &mut files)?;
    let names: HashSet<String> = files.iter().map(|f| f.1.to_lowercase()).collect();
    if !names.contains("sources/boot.wim") || !(names.contains("efi/boot/bootx64.efi") || names.contains("efi/boot/bootaa64.efi")) {
        return fail("Cette ISO n'est pas un disque d'installation de Windows pour PC en UEFI.");
    }
    let mut _temporary = None;
    if let Some(at) = files.iter().position(|f| f.1.eq_ignore_ascii_case("sources/install.wim")) {
        let size = files[at].0.metadata()?.len();
        if size > limit {
            let folder = Temporary::new()?;
            let free = fs4::available_space(&folder.0)?;
            if free < size + 1_000_000_000 {
                return fail(format!("Pas assez de place pour préparer Windows : il faut {}, il reste {}.",
                                    format_bytes(size + 1_000_000_000), format_bytes(free)));
            }
            split(&files[at].0, &folder.0, if limit == FAT32_LIMIT { 3800 } else { (limit >> 20).max(1) }, cancel)?;
            let parent = files.remove(at).1.rsplit_once('/').map(|p| p.0.to_string()).unwrap_or_default();
            let mut parts: Vec<_> = std::fs::read_dir(&folder.0)?.filter_map(|e| e.ok()).map(|e| e.path()).collect();
            parts.sort();
            if parts.is_empty() { return fail("La découpe de install.wim n'a rien produit.") }
            for part in parts { let name = file_name(&part); files.push((part, format!("{parent}/{name}"))) }
            _temporary = Some(folder);
        }
    }
    for (path, name) in &files {
        if path.metadata()?.len() > FAT32_LIMIT { return fail(format!("Le fichier {name} dépasse 4 Go et ne peut pas aller sur une clé FAT32.")) }
    }
    body(&files)
}

fn file_name(path: &Path) -> String { path.file_name().unwrap_or_default().to_string_lossy().into_owned() }

fn walk(folder: &Path, prefix: &str, files: &mut Vec<(PathBuf, String)>) -> Result<()> {
    let mut entries: Vec<_> = std::fs::read_dir(folder)?.collect::<std::io::Result<_>>()?;
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        let name = format!("{prefix}{}", entry.file_name().to_string_lossy());
        let kind = entry.file_type()?;
        if kind.is_dir() { walk(&entry.path(), &(name + "/"), files)? } else if kind.is_file() { files.push((entry.path(), name)) }
    }
    Ok(())
}

/// Dossier à nom imprévisible, accessible au seul utilisateur, supprimé à la fin.
struct Temporary(PathBuf);
impl Temporary {
    fn new() -> Result<Self> {
        use std::hash::{BuildHasher, Hasher};
        let token = std::collections::hash_map::RandomState::new().build_hasher().finish();
        // /tmp est souvent en mémoire sous Linux : trop petit pour install.wim.
        let base = if cfg!(target_os = "linux") { PathBuf::from("/var/tmp") } else { std::env::temp_dir() };
        let path = base.join(format!("forgedisk-{token:016x}"));
        #[allow(unused_mut)]
        let mut builder = std::fs::DirBuilder::new();
        #[cfg(unix)]
        { use std::os::unix::fs::DirBuilderExt; builder.mode(0o700); }
        builder.create(&path)?;
        Ok(Temporary(path))
    }
}
impl Drop for Temporary { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }

struct Mounted { path: PathBuf, #[cfg(windows)] iso: PathBuf, #[cfg(not(windows))] folder: PathBuf }

#[cfg(windows)]
impl Mounted {
    fn new(iso: &Path) -> Result<Self> {
        // Le chemin passe par l'environnement : aucun caractère ne peut être pris pour une commande.
        let output = Self::powershell(iso, "$i = Mount-DiskImage -ImagePath $env:FORGEDISK_ISO -Access ReadOnly -PassThru; \
            for ($n = 0; $n -lt 40; $n++) { $v = $i | Get-Volume; if ($v.DriveLetter) { $v.DriveLetter; break }; Start-Sleep -Milliseconds 250 }")?;
        let mut mounted = Mounted { path: PathBuf::new(), iso: iso.into() };   // refermée même en cas d'erreur
        let letter = output.trim().chars().next().filter(|c| c.is_ascii_alphabetic())
            .ok_or(crate::Error("Windows n'a pas réussi à ouvrir cette ISO.".into()))?;
        mounted.path = PathBuf::from(format!("{letter}:\\"));
        Ok(mounted)
    }
    fn powershell(iso: &Path, script: &str) -> Result<String> {
        let output = command("powershell").args(["-NoProfile", "-NonInteractive", "-Command", &format!("$ErrorActionPreference='Stop'; {script}")])
            .env("FORGEDISK_ISO", iso).output()?;
        if !output.status.success() { return fail("Windows n'a pas réussi à ouvrir cette ISO.") }
        Ok(String::from_utf8_lossy(&output.stdout).into_owned())
    }
}
#[cfg(windows)]
impl Drop for Mounted { fn drop(&mut self) { let _ = Self::powershell(&self.iso, "Dismount-DiskImage -ImagePath $env:FORGEDISK_ISO | Out-Null"); } }

#[cfg(not(windows))]
impl Mounted {
    fn new(iso: &Path) -> Result<Self> {
        let folder = Temporary::new()?;
        for kind in ["udf", "iso9660"] {
            let done = command("mount").args(["-o", "ro,loop,nosuid,nodev,noexec", "-t", kind]).arg(iso).arg(&folder.0).output()?.status.success();
            if done {
                if folder.0.join("sources").exists() || kind == "iso9660" {
                    let path = folder.0.clone();
                    std::mem::forget(folder);   // démonté puis supprimé par Mounted
                    return Ok(Mounted { folder: path.clone(), path });
                }
                let _ = command("umount").arg(&folder.0).output();
            }
        }
        fail("Le contenu de cette ISO est illisible.")
    }
}
#[cfg(not(windows))]
impl Drop for Mounted {
    fn drop(&mut self) {
        // remove_dir ne supprime qu'un dossier vide : si le démontage échoue, rien n'est touché.
        let _ = command("umount").arg(&self.folder).output();
        let _ = std::fs::remove_dir(&self.folder);
    }
}

fn split(wim: &Path, folder: &Path, megabytes: u64, cancel: &Cancel) -> Result<()> {
    let target = folder.join("install.swm");
    let mut tool = if cfg!(windows) {
        let mut c = command("dism");
        c.arg("/English").arg("/Split-Image").arg(format!("/ImageFile:{}", wim.display()))
            .arg(format!("/SWMFile:{}", target.display())).arg(format!("/FileSize:{megabytes}"));
        c
    } else {
        let mut c = command("wimlib-imagex");
        c.arg("split").arg(wim).arg(&target).arg(megabytes.to_string());
        c
    };
    let mut child = match tool.stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn() {
        Ok(child) => child,
        Err(_) => return fail("Cette version de Windows contient un fichier de plus de 4 Go. Pour le découper, il faut l'outil gratuit \
                               wimlib : installe le paquet « wimtools » (ou « wimlib-utils »), puis réessaie. Rien n'a été effacé."),
    };
    loop {
        if let Some(status) = child.try_wait()? {
            return if status.success() { Ok(()) } else { fail("La découpe de install.wim a échoué. Rien n'a été effacé.") };
        }
        if cancel.is_requested() { let _ = child.kill(); let _ = child.wait(); return cancel.check() }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
}

// MARK: Image FAT32

struct Extent { cluster: u64, clusters: u64 }
enum Content { Bytes(Vec<u8>), File(PathBuf, u64) }
struct Folder { path: String, parent: usize, entries: Vec<(String, bool, u64, usize)> }   // nom, dossier ?, taille, indice

pub struct Media { head: Vec<u8>, fat_sectors: u64, cluster_bytes: u64, extents: Vec<Extent>, contents: Vec<Content> }

impl Media {
    pub fn plan(files: &[(PathBuf, String)], disk: u64) -> Result<Media> {
        // Arborescence : le dossier 0 est la racine.
        let mut folders = vec![Folder { path: String::new(), parent: 0, entries: vec![] }];
        let mut sources = Vec::new();
        for (path, name) in files {
            let mut at = 0;
            let mut parts: Vec<&str> = name.split('/').collect();
            let leaf = parts.pop().unwrap_or_default();
            for part in parts {
                let full = format!("{}/{part}", folders[at].path);
                at = match folders.iter().position(|f| f.path.eq_ignore_ascii_case(&full)) {
                    Some(found) => found,
                    None => {
                        folders.push(Folder { path: full, parent: at, entries: vec![] });
                        let new = folders.len() - 1;
                        folders[at].entries.push((part.into(), true, 0, new));
                        new
                    }
                };
            }
            let size = path.metadata()?.len();
            folders[at].entries.push((leaf.into(), false, size, sources.len()));
            sources.push((path.clone(), size));
        }

        // Géométrie. FAT32 avec des secteurs de 512 octets s'arrête à 2 To.
        let sectors = (disk / SECTOR).min(u32::MAX as u64) / START * START;
        if sectors <= START * 2 { return fail("Ce disque est trop petit pour cette version de Windows.") }
        let partition = sectors - START;
        let per_cluster: u64 = match partition * SECTOR >> 30 { 0..=7 => 8, 8..=15 => 16, 16..=31 => 32, _ => 64 };
        let fat_sectors = ((partition - RESERVED) / per_cluster + 2).div_ceil(128);
        let clusters = (partition - RESERVED - 2 * fat_sectors) / per_cluster;
        let cluster_bytes = per_cluster * SECTOR;
        if clusters < 65525 { return fail("Ce disque est trop petit pour cette version de Windows.") }

        // Dossiers puis fichiers, chacun d'un seul tenant.
        let mut next = 2u64;
        let mut extents = Vec::new();
        let mut place = |bytes: u64| { let n = bytes.div_ceil(cluster_bytes); extents.push(Extent { cluster: next, clusters: n }); next += n; next - n };
        let mut records = Vec::new();   // emplacement de chaque dossier
        for (i, folder) in folders.iter().enumerate() {
            let mut used = HashSet::new();
            let names: Vec<_> = folder.entries.iter().map(|e| short_name(&e.0, &mut used)).collect();
            let size: usize = names.iter().map(|n| 32 * (1 + n.1.len().div_ceil(13))).sum::<usize>() + if i == 0 { 32 } else { 64 };
            records.push((place(size.max(1) as u64), names));
        }
        let places: Vec<u64> = sources.iter().map(|s| if s.1 == 0 { 0 } else { place(s.1) }).collect();
        if next - 2 > clusters { return fail("Ce disque est trop petit pour cette version de Windows.") }

        let mut contents = Vec::new();
        for (i, folder) in folders.iter().enumerate() {
            let mut data = Vec::new();
            if i == 0 { data.extend(record(b"FORGEDISK  ", 0x08, 0, 0)) } else {
                let parent = if folder.parent == 0 { 0 } else { records[folder.parent].0 };
                data.extend(record(b".          ", 0x10, records[i].0, 0));
                data.extend(record(b"..         ", 0x10, parent, 0));
            }
            for ((_, is_folder, size, index), (short, long)) in folder.entries.iter().zip(&records[i].1) {
                data.extend(long_records(short, long));
                let cluster = if *is_folder { records[*index].0 } else { places[*index] };
                data.extend(record(short, if *is_folder { 0x10 } else { 0x20 }, cluster, *size as u32));
            }
            contents.push(Content::Bytes(data));
        }
        contents.extend(sources.into_iter().filter(|s| s.1 > 0).map(|(p, s)| Content::File(p, s)));

        // Table de partitions, puis secteur de démarrage et sa copie.
        let mut head = vec![0u8; ((START + RESERVED) * SECTOR) as usize];
        let seed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(1, |d| d.as_nanos() as u32);
        head[440..444].copy_from_slice(&seed.to_le_bytes());
        head[446] = 0x80;
        head[447..450].copy_from_slice(&[0xfe, 0xff, 0xff]);
        head[450] = 0x0c;
        head[451..454].copy_from_slice(&[0xfe, 0xff, 0xff]);
        head[454..458].copy_from_slice(&(START as u32).to_le_bytes());
        head[458..462].copy_from_slice(&(partition as u32).to_le_bytes());
        head[510..512].copy_from_slice(&[0x55, 0xaa]);
        let mut boot = [0u8; 512];
        boot[..11].copy_from_slice(b"\xeb\x58\x90MSWIN4.1");
        boot[11..13].copy_from_slice(&512u16.to_le_bytes());
        boot[13] = per_cluster as u8;
        boot[14..16].copy_from_slice(&(RESERVED as u16).to_le_bytes());
        boot[16] = 2;
        boot[21] = 0xf8;
        boot[24..26].copy_from_slice(&63u16.to_le_bytes());
        boot[26..28].copy_from_slice(&255u16.to_le_bytes());
        boot[28..32].copy_from_slice(&(START as u32).to_le_bytes());
        boot[32..36].copy_from_slice(&(partition as u32).to_le_bytes());
        boot[36..40].copy_from_slice(&(fat_sectors as u32).to_le_bytes());
        boot[44..48].copy_from_slice(&2u32.to_le_bytes());
        boot[48] = 1;
        boot[50] = 6;
        boot[64] = 0x80;
        boot[66] = 0x29;
        boot[67..71].copy_from_slice(&seed.to_le_bytes());
        boot[71..90].copy_from_slice(b"FORGEDISK  FAT32   ");
        boot[90..92].copy_from_slice(&[0xeb, 0xfe]);   // pas de démarrage en ancien BIOS : on s'arrête là
        boot[510..512].copy_from_slice(&[0x55, 0xaa]);
        let mut info = [0u8; 512];
        info[..4].copy_from_slice(b"RRaA");
        info[484..488].copy_from_slice(b"rrAa");
        info[488..492].copy_from_slice(&((clusters - (next - 2)) as u32).to_le_bytes());
        info[492..496].copy_from_slice(&(next as u32).to_le_bytes());
        info[510..512].copy_from_slice(&[0x55, 0xaa]);
        for copy in [0, 6] {
            let at = ((START + copy) * SECTOR) as usize;
            head[at..at + 512].copy_from_slice(&boot);
            head[at + 512..at + 1024].copy_from_slice(&info);
        }
        Ok(Media { head, fat_sectors, cluster_bytes, extents, contents })
    }

    /// Longueur écrite : l'espace libre après le dernier fichier n'est pas touché.
    pub fn len(&self) -> u64 {
        self.head.len() as u64 + 2 * self.fat_sectors * SECTOR + self.extents.iter().map(|e| e.clusters).sum::<u64>() * self.cluster_bytes
    }
    pub fn is_empty(&self) -> bool { self.contents.is_empty() }

    pub fn reader(&self) -> MediaReader<'_> { MediaReader { media: self, stage: 0, current: Box::new(&self.head[..]) } }

    /// Table d'allocation : chaque élément est d'un seul tenant, le suivant est donc toujours voisin.
    fn fat(&self) -> FatReader<'_> { FatReader { extents: &self.extents, total: self.fat_sectors * 128, at: 0, extent: 0, pending: vec![], sent: 0 } }
}

/// Enchaîne l'en-tête, les deux tables d'allocation et les contenus complétés à la taille d'un groupe.
pub struct MediaReader<'a> { media: &'a Media, stage: usize, current: Box<dyn Read + 'a> }
impl Read for MediaReader<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        loop {
            let n = self.current.read(buffer)?;
            if n > 0 || buffer.is_empty() { return Ok(n) }
            self.stage += 1;
            self.current = match self.stage {
                1 | 2 => Box::new(self.media.fat()),
                s => {
                    let Some(content) = self.media.contents.get(s - 3) else { return Ok(0) };
                    let cluster = self.media.cluster_bytes;
                    let padding = |size: u64| std::io::repeat(0).take(size.div_ceil(cluster) * cluster - size);
                    match content {
                        Content::Bytes(data) => Box::new(data.chain(padding(data.len() as u64))),
                        Content::File(path, size) => Box::new(Exact { file: File::open(path)?, left: *size }.chain(padding(*size))),
                    }
                }
            };
        }
    }
}

/// Un fichier plus court que prévu décalerait tout le reste : c'est une erreur.
struct Exact { file: File, left: u64 }
impl Read for Exact {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        if self.left == 0 || buffer.is_empty() { return Ok(0) }
        let count = buffer.len().min(self.left as usize);
        let n = self.file.read(&mut buffer[..count])?;
        if n == 0 { return Err(std::io::ErrorKind::UnexpectedEof.into()) }
        self.left -= n as u64;
        Ok(n)
    }
}

struct FatReader<'a> { extents: &'a [Extent], total: u64, at: u64, extent: usize, pending: Vec<u8>, sent: usize }
impl Read for FatReader<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
        if self.sent == self.pending.len() {
            self.pending.clear();
            self.sent = 0;
            while self.at < self.total && self.pending.len() < 1 << 16 {
                while self.extents.get(self.extent).is_some_and(|e| self.at >= e.cluster + e.clusters) { self.extent += 1 }
                let value = match (self.at, self.extents.get(self.extent)) {
                    (0, _) => 0x0fff_fff8,
                    (1, _) => 0x0fff_ffff,
                    (at, Some(e)) if at + 1 == e.cluster + e.clusters => 0x0fff_ffff,
                    (at, Some(_)) => at as u32 + 1,
                    _ => 0,
                };
                self.pending.extend(value.to_le_bytes());
                self.at += 1;
            }
        }
        let n = buffer.len().min(self.pending.len() - self.sent);
        buffer[..n].copy_from_slice(&self.pending[self.sent..self.sent + n]);
        self.sent += n;
        Ok(n)
    }
}

/// Nom court 8.3 unique dans le dossier, et nom long en UTF-16 s'il en faut un.
fn short_name(name: &str, used: &mut HashSet<[u8; 11]>) -> ([u8; 11], Vec<u16>) {
    let allowed = |c: char| c.is_ascii_uppercase() || c.is_ascii_digit() || "!#$%&'()-@^_`{}~".contains(c);
    let (base, extension) = match name.rfind('.') { Some(i) if i > 0 => (&name[..i], &name[i + 1..]), _ => (name, "") };
    let clean = |s: &str| -> String { s.to_uppercase().chars().filter(|c| *c != ' ' && *c != '.').map(|c| if allowed(c) { c } else { '_' }).collect() };
    let (b, e) = (clean(base), clean(extension));
    let pack = |b: &str, e: &str| { let mut s = [b' '; 11]; s[..b.len()].copy_from_slice(b.as_bytes()); s[8..8 + e.len()].copy_from_slice(e.as_bytes()); s };
    let e: String = e.chars().take(3).collect();
    let exact = b == base && clean(extension) == extension && !b.is_empty() && b.len() <= 8 && extension.len() <= 3;
    let mut short = if exact { pack(&b, &e) } else { [b' '; 11] };
    let mut n = 1;
    while !exact && n < 1_000_000 {
        let tail = format!("~{n}");
        let start: String = b.chars().take(8 - tail.len()).collect();
        short = pack(&(start + &tail), &e);
        if !used.contains(&short) { break }
        n += 1;
    }
    used.insert(short);
    (short, if exact { vec![] } else { name.encode_utf16().collect() })
}

/// Entrées du nom long, dans l'ordre inverse, comme le veut le format.
fn long_records(short: &[u8; 11], long: &[u16]) -> Vec<u8> {
    let sum = short.iter().fold(0u8, |s, c| s.rotate_right(1).wrapping_add(*c));
    let count = long.len().div_ceil(13);
    let mut out = Vec::new();
    for i in (0..count).rev() {
        let mut chars = [0xffffu16; 13];
        for (slot, index) in chars.iter_mut().zip(i * 13..) {
            match index.cmp(&long.len()) { std::cmp::Ordering::Less => *slot = long[index], std::cmp::Ordering::Equal => *slot = 0, _ => {} }
        }
        let mut r = [0u8; 32];
        r[0] = (i + 1) as u8 | if i + 1 == count { 0x40 } else { 0 };
        r[11] = 0x0f;
        r[13] = sum;
        for (c, at) in chars.iter().zip([1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]) { r[at..at + 2].copy_from_slice(&c.to_le_bytes()) }
        out.extend(r);
    }
    out
}

fn record(short: &[u8; 11], attributes: u8, cluster: u64, size: u32) -> [u8; 32] {
    let mut r = [0u8; 32];
    r[..11].copy_from_slice(short);
    r[11] = attributes;
    let date = 0x5c21u16;   // 1er janvier 2026 : la date d'origine n'a pas d'importance ici
    for at in [16, 18, 24] { r[at..at + 2].copy_from_slice(&date.to_le_bytes()) }
    r[20..22].copy_from_slice(&((cluster >> 16) as u16).to_le_bytes());
    r[26..28].copy_from_slice(&(cluster as u16).to_le_bytes());
    r[28..].copy_from_slice(&size.to_le_bytes());
    r
}
