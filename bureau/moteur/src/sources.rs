//! Où trouver chaque système. Toutes les sources cherchent elles-mêmes la dernière version :
//! rien à changer dans ForgeDisk quand un projet publie.
use crate::catalog::{natural, with_sizes, Checksum, Family, Load, SystemImage};
use crate::links::{direct, github, sums};
use crate::{net, Result};
use regex::Regex;
use serde_json::Value;
use std::collections::{BTreeMap, HashMap, HashSet};

type Systems = Result<Vec<SystemImage>>;

/// L'ordre est celui de l'affichage.
pub const ALL: &[(&str, Load)] = &[
    ("Ubuntu", ubuntu), ("Linux Mint", mint), ("Debian", debian), ("Fedora", fedora), ("Arch Linux", arch), ("Quickemu", quickemu),
    ("Raspberry Pi", raspberry), ("Armbian", armbian), ("OPNsense", opnsense), ("OpenWrt", openwrt), ("IPFire", ipfire), ("VyOS", vyos),
    ("Proxmox", proxmox), ("XCP-ng", xcpng), ("TrueNAS", truenas), ("OpenMediaVault", openmediavault), ("Home Assistant", home_assistant),
    ("Tails", tails), ("Kali", kali), ("SystemRescue", system_rescue), ("GParted", gparted), ("Clonezilla", clonezilla), ("Rescuezilla", rescuezilla),
];

// MARK: Aides

fn re(pattern: &str) -> Regex { Regex::new(pattern).unwrap() }
fn text(value: &Value) -> &str { value.as_str().unwrap_or("") }
fn list(value: &Value) -> &[Value] { value.as_array().map_or(&[], |a| a) }
/// Certains catalogues écrivent les tailles entre guillemets.
fn number(value: &Value) -> Option<u64> { value.as_u64().or_else(|| value.as_str()?.parse().ok()) }
fn capture(pattern: &str, text: &str) -> String { re(pattern).captures(text).and_then(|c| c.get(1)).map_or(String::new(), |m| m.as_str().into()) }
fn edition(key: &str) -> Option<&'static str> {
    [("gnome", "GNOME"), ("kde", "KDE"), ("xfce", "Xfce"), ("cinnamon", "Cinnamon"), ("netinst", "installation réseau")]
        .iter().find(|e| e.0 == key).map(|e| e.1)
}

fn image(family: Family, name: impl Into<String>, detail: &str, url: impl Into<String>, size: Option<u64>, sum: &str) -> SystemImage {
    SystemImage { family, name: name.into(), detail: detail.into(), url: url.into(), download_size: size, extracted_size: None,
                  checksum: Checksum::Download(sum.to_lowercase()), icon: None, devices: None }
}

/// Dossiers numérotés d'une page d'index, du plus récent au plus ancien.
fn versions(address: &str) -> Result<Vec<String>> {
    let page = net::fetch(address)?;
    let found: HashSet<String> = re(r#"href="([0-9]+\.[0-9.]*[0-9])/""#).captures_iter(&page).map(|c| c[1].to_string()).collect();
    let mut found: Vec<_> = found.into_iter().collect();
    found.sort_by(|a, b| natural(b, a));
    Ok(found)
}

fn pick(files: &[(String, String)], folder: &str, family: Family, wanted: &[(&str, String, &str)]) -> Vec<SystemImage> {
    wanted.iter().filter_map(|(pattern, name, note)| {
        let (file, sum) = files.iter().find(|f| re(pattern).is_match(&f.0))?;
        Some(image(family, name.clone(), note, format!("{folder}{file}"), None, sum))
    }).collect()
}

/// Dernière version stable d'un projet GitHub qui contient le fichier voulu.
fn release(owner: &str, project: &str, pattern: &str, family: Family, note: &str, name: impl Fn(&str) -> String) -> Systems {
    let pattern = re(pattern);
    let images: Vec<_> = github(owner, project, None)?.into_iter()
        .filter(|i| !i.detail.ends_with("version d'essai") && pattern.is_match(&i.name)).collect();
    let Some(first) = images.first() else { return Ok(vec![]) };
    // Plusieurs variantes dans la même version : la dernière par ordre alphabétique est la plus récente.
    let best = images.iter().filter(|i| i.detail == first.detail).max_by(|a, b| natural(&a.name, &b.name)).unwrap_or(first);
    Ok(vec![SystemImage { family, name: name(&best.name), detail: note.into(), ..best.clone() }])
}

/// Image connue seulement par son adresse : taille et empreinte sont cherchées à côté du fichier.
fn describe(address: &str, name: String, note: &str, family: Family) -> Systems {
    Ok(vec![SystemImage { family, name, detail: note.into(), ..direct(address)? }])
}

// MARK: PC

fn ubuntu() -> Systems {
    let index = net::fetch_json("https://releases.ubuntu.com/streams/v1/com.ubuntu.releases:ubuntu.json")?;
    let mut releases = Vec::new();
    for (key, product) in index["products"].as_object().into_iter().flatten() {
        let parts: Vec<&str> = key.split(':').collect();   // com.ubuntu.releases:ubuntu:desktop:26.04:amd64
        if parts.len() != 5 || parts[2] != "desktop" || parts[4] != "amd64" { continue }
        let Some(versions) = product["versions"].as_object() else { continue };
        let Some(latest) = versions.keys().max_by(|a, b| natural(a, b)) else { continue };
        let item = &versions[latest]["items"]["iso"];
        if item.is_object() { releases.push((parts[3].to_string(), item.clone())) }
    }
    releases.sort_by(|a, b| natural(&b.0, &a.0));
    // Versions longue durée : avril des années paires.
    let is_lts = |v: &str| v.ends_with(".04") && v[..2].parse::<u32>().is_ok_and(|y| y % 2 == 0);
    let lts = releases.iter().find(|r| is_lts(&r.0));
    let newest = releases.first().filter(|r| lts.is_none_or(|l| l.0 != r.0));
    Ok([(lts, "Version longue durée, conseillée"), (newest, "Dernière version")].into_iter().filter_map(|(release, note)| {
        let (version, item) = release?;
        Some(image(Family::Pc, format!("Ubuntu {version}"), note, format!("https://releases.ubuntu.com/{}", item["path"].as_str()?),
                   number(&item["size"]), item["sha256"].as_str()?))
    }).collect())
}

fn fedora() -> Systems {
    let data = net::fetch_json("https://fedoraproject.org/releases.json")?;
    let releases: Vec<&Value> = list(&data).iter().filter(|r| text(&r["arch"]) == "x86_64" && text(&r["version"]).parse::<u32>().is_ok()
        && text(&r["link"]).ends_with(".iso")).collect();
    let Some(latest) = releases.iter().filter_map(|r| text(&r["version"]).parse::<u32>().ok()).max() else { return Ok(vec![]) };
    Ok([("Workstation", "Bureau GNOME"), ("KDE", "Bureau KDE Plasma")].into_iter().filter_map(|(variant, note)| {
        let r = releases.iter().find(|r| text(&r["version"]) == latest.to_string() && text(&r["variant"]) == variant)?;
        Some(image(Family::Pc, format!("Fedora {latest} {variant}"), note, text(&r["link"]), number(&r["size"]), r["sha256"].as_str()?))
    }).collect())
}

fn debian() -> Systems {
    let live = "https://cdimage.debian.org/debian-cd/current-live/amd64/iso-hybrid/";
    let installer = "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/";
    let files = net::parallel(&[live, installer], |f| sums(&format!("{f}SHA256SUMS")));
    let (live_files, installer_files) = (files[0].clone()?, files[1].clone()?);
    let official = re(r"^debian-(live-)?\d");
    Ok(with_sizes([
        ("gnome", "Bureau GNOME, utilisable sans installer", live, &live_files),
        ("kde", "Bureau KDE Plasma, utilisable sans installer", live, &live_files),
        ("xfce", "Bureau Xfce, léger, utilisable sans installer", live, &live_files),
        ("netinst", "Petit installateur, télécharge le reste", installer, &installer_files),
    ].into_iter().filter_map(|(key, note, folder, files)| {
        let (file, sum) = files.iter().find(|f| f.0.ends_with(&format!("-amd64-{key}.iso")) && official.is_match(&f.0))?;
        let version = file.split('-').find(|p| p.starts_with(|c: char| c.is_ascii_digit())).unwrap_or("");
        Some(image(Family::Pc, format!("Debian {version} {}", edition(key)?), note, format!("{folder}{file}"), None, sum))
    }).collect()))
}

fn mint() -> Systems {
    let root = "https://mirrors.edge.kernel.org/linuxmint/stable/";
    let page = net::fetch(root)?;
    let mut versions: Vec<String> = re(r#"href="([0-9.]+)/""#).captures_iter(&page).map(|c| c[1].to_string()).collect();
    versions.sort_by(|a, b| natural(b, a));
    // Un dossier peut exister avant la sortie officielle : on prend le premier qui est complet.
    for version in versions.iter().take(3) {
        let Ok(files) = sums(&format!("{root}{version}/sha256sum.txt")) else { continue };
        let found: Vec<_> = [("cinnamon", "Bureau Cinnamon, le plus courant"), ("xfce", "Bureau Xfce, léger")].into_iter().filter_map(|(key, note)| {
            let (file, sum) = files.iter().find(|f| f.0.contains(&format!("-{key}-64bit")) && f.0.ends_with(".iso") && !f.0.contains("beta"))?;
            Some(image(Family::Pc, format!("Linux Mint {version} {}", edition(key)?), note, format!("{root}{version}/{file}"), None, sum))
        }).collect();
        if !found.is_empty() { return Ok(with_sizes(found)) }
    }
    Ok(vec![])
}

fn arch() -> Systems {
    let root = "https://geo.mirror.pkgbuild.com/iso/latest/";
    Ok(with_sizes(pick(&sums(&format!("{root}sha256sums.txt"))?, root, Family::Pc,
                       &[(r"^archlinux-\d.*\.iso$", "Arch Linux".into(), "Installation en ligne de commande")])))
}

/// Catalogue général de distributions, refait chaque jour par le projet Quickemu.
fn quickemu() -> Systems {
    Ok(parse_quickemu(&net::fetch_json("https://github.com/quickemu-project/quickget_configs/releases/download/daily/quickget_data.json")?))
}

pub fn parse_quickemu(data: &Value) -> Vec<SystemImage> {
    let unstable = re("(?i)(beta|alpha|rc|unstable|nightly)");
    // BlendOS : adresse morte et pas d'empreinte (contrôlé en décembre 2026).
    let mut systems: Vec<&Value> = list(data).iter().filter(|s| text(&s["name"]) != "blendos").collect();
    systems.sort_by(|a, b| natural(text(&a["pretty_name"]), text(&b["pretty_name"])));
    let mut found = Vec::new();
    for system in systems {
        let key = text(&system["name"]);
        // Une version par édition ; deux pour la famille Ubuntu, dont une longue durée.
        let limit = if key.contains("ubuntu") { 2 } else { 1 };
        let mut kept: HashMap<&str, usize> = HashMap::new();
        for release in list(&system["releases"]) {
            let (variant, version) = (text(&release["edition"]), text(&release["release"]));
            if release["arch"].as_str().unwrap_or("x86_64") != "x86_64" || unstable.is_match(version) { continue }
            if kept.get(variant).copied().unwrap_or(0) >= limit { continue }
            let Some(web) = list(&release["iso"]).iter().chain(list(&release["img"])).map(|i| &i["web"]).find(|w| w["url"].is_string()) else { continue };
            let Some(url) = secure(text(&web["url"])) else { continue };
            if url.rsplit('/').next().unwrap_or("").contains("beta") { continue }
            *kept.entry(variant).or_default() += 1;
            let label = edition(variant).map_or(variant.replace('_', " "), String::from);
            let version = if version == "latest" { "" } else { version };
            let name = [text(&system["pretty_name"]), version, &label].into_iter().filter(|p| !p.is_empty()).collect::<Vec<_>>().join(" ");
            let note = DESCRIPTIONS.iter().find(|d| d.0 == key).map_or(text(&system["description"]), |d| d.1);
            let sum = text(&web["checksum"]).to_lowercase();
            let mut entry = image(if key == "ubuntu-server" { Family::Network } else { Family::Pc }, name, note, url, None, &sum);
            if ![32, 64, 128].contains(&sum.len()) { entry.checksum = Checksum::None }
            found.push(entry);
        }
    }
    found
}

fn secure(address: &str) -> Option<String> {
    let address = match address.split_once("://") { Some((_, rest)) => format!("https://{rest}"), None => return None };
    url::Url::parse(&address).ok().map(String::from)
}

/// Le catalogue décrit les systèmes en anglais ; un nouveau venu garde son texte d'origine.
const DESCRIPTIONS: &[(&str, &str)] = &[
    ("alma", "Serveur et poste de travail, compatible Red Hat"),
    ("alpine", "Très léger, orienté sécurité"),
    ("antix", "Rapide et léger, pour les vieux PC"),
    ("archcraft", "Arch Linux prêt à l'emploi, minimaliste"),
    ("artixlinux", "Arch Linux sans systemd"),
    ("athenaos", "Arch Linux pour la sécurité informatique"),
    ("batocera", "Console de jeux rétro"),
    ("biglinux", "Simple, basé sur Manjaro"),
    ("bodhi", "Léger, bureau Moksha"),
    ("cachyos", "Arch Linux optimisé pour la vitesse"),
    ("centos-stream", "Avant-goût de Red Hat Enterprise Linux"),
    ("chimeralinux", "Linux avec les outils de FreeBSD"),
    ("crunchbang++", "Debian minimaliste"),
    ("debian", "Stable et universel"),
    ("devuan", "Debian sans systemd"),
    ("dragonflybsd", "Système BSD"),
    ("easyos", "Expérimental, à base de conteneurs"),
    ("edubuntu", "Ubuntu pour l'école"),
    ("endeavouros", "Arch Linux facile à installer"),
    ("endless", "Simple, utilisable sans Internet"),
    ("fedora", "Récent et soigné"),
    ("freebsd", "Système BSD, serveur et bureau"),
    ("freedos", "Compatible DOS"),
    ("garuda", "Arch Linux pour le jeu"),
    ("gentoo", "Compilé sur mesure, pour experts"),
    ("ghostbsd", "FreeBSD avec un bureau"),
    ("gnomeos", "Aperçu du prochain GNOME"),
    ("kubuntu", "Ubuntu avec le bureau KDE"),
    ("lubuntu", "Ubuntu léger, bureau LXQt"),
    ("nixos", "Configuration décrite dans un fichier"),
    ("ubuntu", "Le plus répandu"),
    ("ubuntu-budgie", "Ubuntu avec le bureau Budgie"),
    ("ubuntu-cinnamon", "Ubuntu avec le bureau Cinnamon"),
    ("ubuntu-kylin", "Ubuntu pour la Chine"),
    ("ubuntu-mate", "Ubuntu avec le bureau MATE"),
    ("ubuntu-server", "Ubuntu pour serveur, sans bureau"),
    ("ubuntu-studio", "Ubuntu pour le son, l'image et la vidéo"),
    ("ubuntu-unity", "Ubuntu avec le bureau Unity"),
    ("xubuntu", "Ubuntu léger, bureau Xfce"),
];

// MARK: Raspberry Pi et autres cartes

/// Le catalogue public de l'outil officiel Raspberry Pi Imager.
fn raspberry() -> Systems {
    let found = parse_raspberry(&net::fetch_json("https://downloads.raspberrypi.com/os_list_imagingutility_v4.json")?);
    // Cette liste garde des images dont le fichier a disparu : on les écarte. 24 recherches à la fois.
    let mut living = Vec::new();
    for group in found.chunks(24) {
        let dead = net::parallel(group, |s| net::is_dead(&s.url));
        living.extend(group.iter().zip(dead).filter(|(_, dead)| !dead).map(|(s, _)| s.clone()));
    }
    Ok(living)
}

pub fn parse_raspberry(data: &Value) -> Vec<SystemImage> {
    fn walk(entries: &[Value], found: &mut Vec<SystemImage>) {
        for entry in entries {
            if let Some(children) = entry["subitems"].as_array() { walk(children, found); continue }
            let sum = |key: &str| Some(text(&entry[key]).to_lowercase()).filter(|s| s.len() == 64);
            // Sans empreinte, rien à vérifier : on ne propose pas.
            let checksum = match (sum("image_download_sha256"), sum("extract_sha256")) {
                (Some(s), _) => Checksum::Download(s), (_, Some(s)) => Checksum::Extracted(s), _ => continue,
            };
            let Some(url) = secure(text(&entry["url"])) else { continue };
            found.push(SystemImage {
                family: Family::Raspberry, name: text(&entry["name"]).into(), detail: text(&entry["description"]).split_whitespace().collect::<Vec<_>>().join(" "), url, checksum,
                download_size: number(&entry["image_download_size"]), extracted_size: number(&entry["extract_size"]), icon: secure(text(&entry["icon"])),
                devices: Some(list(&entry["devices"]).iter().map(|d| text(d).to_string()).collect()),
            });
        }
    }
    let mut found = Vec::new();
    walk(list(&data["os_list"]), &mut found);
    let mut seen = HashSet::new();
    found.retain(|s| seen.insert(s.id()));
    found
}

fn armbian() -> Systems { Ok(parse_armbian(&net::fetch_json("https://github.armbian.com/armbian-images.json")?)) }

pub fn parse_armbian(data: &Value) -> Vec<SystemImage> {
    let names = [("resolute", "Ubuntu 26.04"), ("noble", "Ubuntu 24.04"), ("trixie", "Debian 13"), ("forky", "Debian 14 (essai)"), ("sid", "Debian sid (instable)")];
    let mut boards: BTreeMap<&str, Vec<&Value>> = BTreeMap::new();
    for a in list(&data["assets"]) {
        let slug = text(&a["board_slug"]);
        if text(&a["file_extension"]) == "img.xz" && text(&a["file_application"]).is_empty() && !slug.starts_with("rpi") { boards.entry(slug).or_default().push(a) }
    }
    // Versions stables d'abord, puis l'image mise en avant par Armbian, puis le noyau le plus courant.
    let points = |table: &[(&str, u32)], key: &Value| table.iter().find(|t| t.0 == text(key)).map_or(0, |t| t.1);
    let stable = |a: &Value| text(&a["download_repository"]) == "archive";
    let score = |a: &Value| (if stable(a) { 100 } else { 0 }) + (if text(&a["promoted"]) == "true" { 50 } else { 0 })
        + points(&[("current", 20), ("vendor", 15), ("edge", 5)], &a["branch"]) + points(&[("trixie", 4), ("resolute", 3), ("noble", 2)], &a["distro"]);
    let label = |a: &Value| { let n = text(&a["board_name"]); if n.is_empty() { text(&a["board_slug"]).to_string() } else { n.to_string() } };
    let mut boards: Vec<_> = boards.into_values().collect();
    boards.sort_by(|a, b| natural(&label(a[0]), &label(b[0])));
    let (mut found, mut trials) = (Vec::new(), Vec::new());
    for assets in boards {
        let bare = |a: &Value| ["minimal", "server"].contains(&text(&a["variant"]));
        for (desktop, note) in [(true, "avec bureau"), (false, "sans bureau")] {
            let Some(a) = assets.iter().rev().filter(|a| bare(a) != desktop).max_by_key(|a| score(a)) else { continue };
            let (url, sum) = (text(&a["file_url"]), text(&a["file_url_sha"]));
            if !url.starts_with("https://") || !sum.starts_with("https://") { continue }
            let distro = text(&a["distro"]);
            let distro = names.iter().find(|n| n.0 == distro).map_or(distro, |n| n.1);
            let entry = SystemImage {
                family: Family::Boards, name: label(a), url: url.into(), download_size: number(&a["file_size"]), extracted_size: None,
                detail: format!("Armbian, {distro}, {note}{}", if stable(a) { "" } else { ", version d'essai" }),
                checksum: Checksum::Published(sum.into()), icon: secure(text(&a["company_logo"])), devices: None,
            };
            if stable(a) { found.push(entry) } else { trials.push(entry) }
        }
    }
    // Les cartes suivies par Armbian passent avant celles qui n'ont que des versions d'essai.
    found.extend(trials);
    found
}

// MARK: Pare-feu, routeurs et serveurs

fn opnsense() -> Systems {
    let root = "https://pkg.opnsense.org/releases/";
    let Some(v) = versions(root)?.into_iter().next() else { return Ok(vec![]) };
    let files = sums(&format!("{root}{v}/OPNsense-{v}-checksums-amd64.sha256"))?;
    Ok(with_sizes(pick(&files, &format!("{root}{v}/"), Family::Network, &[
        (r"-vga-amd64\.img\.bz2$", format!("OPNsense {v}"), "Pare-feu, installation avec écran et clavier"),
        (r"-serial-amd64\.img\.bz2$", format!("OPNsense {v} série"), "Pare-feu, installation par port série"),
        (r"-nano-amd64\.img\.bz2$", format!("OPNsense {v} nano"), "Pare-feu, fonctionne directement sur la clé ou la carte"),
    ])))
}

fn openwrt() -> Systems {
    let index = net::fetch_json("https://downloads.openwrt.org/.versions.json")?;
    let v = text(&index["stable_version"]);
    let folder = format!("https://downloads.openwrt.org/releases/{v}/targets/x86/64/");
    Ok(with_sizes(pick(&sums(&format!("{folder}sha256sums"))?, &folder, Family::Network, &[
        (r"-squashfs-combined-efi\.img\.gz$", format!("OpenWrt {v} x86 UEFI"), "Routeur, pour PC récents"),
        (r"-squashfs-combined\.img\.gz$", format!("OpenWrt {v} x86 BIOS"), "Routeur, pour PC anciens"),
    ])))
}

fn ipfire() -> Systems {
    let page = net::fetch("https://www.ipfire.org/downloads")?;
    let Some(m) = re(r#"https://downloads\.ipfire\.org/releases/[^"]*/ipfire-([0-9.]+)-core(\d+)-"#).captures(&page) else { return Ok(vec![]) };
    describe(&format!("{}x86_64.iso", &m[0]), format!("IPFire {} (mise à jour {})", &m[1], &m[2]), "Pare-feu pour PC", Family::Network)
}

fn vyos() -> Systems {
    release("vyos", "vyos-nightly-build", r"-generic-amd64\.iso$", Family::Network, "Routeur et pare-feu, version du jour",
            |n| format!("VyOS {}", capture(r"(\d{4}\.\d\d\.\d\d)", n)))
}

fn proxmox() -> Systems {
    let root = "https://enterprise.proxmox.com/iso/";
    let files = sums(&format!("{root}SHA256SUMS"))?;
    Ok(with_sizes([("proxmox-ve", "Proxmox VE", "Serveur de machines virtuelles"),
                   ("proxmox-backup-server", "Proxmox Backup Server", "Serveur de sauvegarde"),
                   ("proxmox-mail-gateway", "Proxmox Mail Gateway", "Filtrage du courrier")].into_iter().filter_map(|(key, name, note)| {
        let pattern = re(&format!(r"^{key}_([0-9.]+-[0-9]+)\.iso$"));
        let (file, sum) = files.iter().filter(|f| pattern.is_match(&f.0)).max_by(|a, b| natural(&a.0, &b.0))?;
        Some(image(Family::Network, format!("{name} {}", &pattern.captures(file)?[1]), note, format!("{root}{file}"), None, sum))
    }).collect()))
}

fn xcpng() -> Systems {
    let root = "https://updates.xcp-ng.org/isos/";
    let pattern = re(r"^xcp-ng-[0-9.]+-\d+(\.\d+)?\.iso$");
    for version in versions(root)?.iter().take(3) {
        let Ok(files) = sums(&format!("{root}{version}/SHA256SUMS")) else { continue };
        let Some((file, sum)) = files.iter().filter(|f| pattern.is_match(&f.0)).max_by(|a, b| natural(&a.0, &b.0)) else { continue };
        return Ok(with_sizes(vec![image(Family::Network, format!("XCP-ng {version}"), "Serveur de machines virtuelles", format!("{root}{version}/{file}"), None, sum)]));
    }
    Ok(vec![])
}

fn truenas() -> Systems {
    let page = net::fetch("https://www.truenas.com/download-truenas-community-edition/")?;
    let pattern = re(r#"https://[a-z.]+\.truenas\.net/[^"]*/TrueNAS-(?:SCALE-)?([0-9.]+)\.iso"#);
    let Some(m) = pattern.captures_iter(&page).max_by(|a, b| natural(&a[1], &b[1])) else { return Ok(vec![]) };
    describe(&m[0], format!("TrueNAS {}", &m[1]), "Serveur de stockage (NAS)", Family::Network)
}

fn openmediavault() -> Systems {
    let data = net::fetch_json("https://sourceforge.net/projects/openmediavault/best_release.json")?;
    let best = &data["release"];
    let file = text(&best["filename"]);
    if !file.ends_with("-amd64.iso") { return Ok(vec![]) }
    Ok(vec![image(Family::Network, format!("OpenMediaVault {}", capture(r"_([0-9.]+)-", file)), "Serveur de stockage (NAS), basé sur Debian",
                  format!("https://downloads.sourceforge.net/project/openmediavault{file}"), number(&best["bytes"]), text(&best["md5sum"]))])
}

fn home_assistant() -> Systems {
    release("home-assistant", "operating-system", r"^haos_generic-x86-64-.*\.img\.xz$", Family::Network, "Domotique, pour PC",
            |n| format!("Home Assistant OS {}", capture(r"-([0-9.]+)\.img", n)))
}

// MARK: Outils de dépannage et de sécurité

fn tails() -> Systems {
    let root = net::fetch_json("https://tails.net/install/v2/Tails/amd64/stable/latest.json")?;
    let Some(latest) = list(&root["installations"]).first() else { return Ok(vec![]) };
    Ok(list(&latest["installation-paths"]).iter().filter(|p| text(&p["type"]) == "img").flat_map(|p| list(&p["target-files"])).map(|f| {
        image(Family::Tools, format!("Tails {}", text(&latest["version"])), "Système anonyme qui ne laisse pas de trace", text(&f["url"]), number(&f["size"]), text(&f["sha256"]))
    }).collect())
}

fn kali() -> Systems {
    let root = "https://cdimage.kali.org/current/";
    let files = sums(&format!("{root}SHA256SUMS"))?;
    let v = files.first().map_or(String::new(), |f| capture(r"-(\d{4}\.\d)", &f.0));
    Ok(with_sizes(pick(&files, root, Family::Tools, &[
        (r"-installer-amd64\.iso$", format!("Kali Linux {v}"), "Tests de sécurité, installateur complet"),
        (r"-installer-netinst-amd64\.iso$", format!("Kali Linux {v} installation réseau"), "Tests de sécurité, télécharge le reste"),
    ])))
}

fn system_rescue() -> Systems {
    let page = net::fetch("https://www.system-rescue.org/Download/")?;
    let Some(m) = re(r#"https://[^"]*/systemrescue-([0-9.]+)-amd64\.iso"#).captures(&page) else { return Ok(vec![]) };
    describe(&m[0], format!("SystemRescue {}", &m[1]), "Dépannage de PC et récupération de fichiers", Family::Tools)
}

fn gparted() -> Systems { live("https://gparted.org/gparted-live/stable/CHECKSUMS.TXT", "gparted", "GParted Live", "Partitionnement de disques") }
fn clonezilla() -> Systems { live("https://clonezilla.org/downloads/stable/checksums-contents.php", "clonezilla", "Clonezilla Live", "Copie et sauvegarde de disques") }

fn live(address: &str, project: &str, name: &str, note: &str) -> Systems {
    let files = sums(address)?;
    let Some((file, sum)) = files.iter().find(|f| f.0.starts_with(&format!("{project}-live-")) && f.0.ends_with("-amd64.iso")) else { return Ok(vec![]) };
    let version = &file[project.len() + 6..file.len() - "-amd64.iso".len()];
    Ok(with_sizes(vec![image(Family::Tools, format!("{name} {version}"), note, format!("https://downloads.sourceforge.net/{project}/{file}"), None, sum)]))
}

fn rescuezilla() -> Systems {
    release("rescuezilla", "rescuezilla", r"-64bit\..*\.iso$", Family::Tools, "Copie et restauration de disques, avec interface graphique",
            |n| format!("Rescuezilla {}", capture(r"-([0-9.]+)-", n)))
}
