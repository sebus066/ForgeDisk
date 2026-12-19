use super::Drive;
use crate::device::Device;
use crate::{command, fail, Error, Result};
use serde::Deserialize;
use std::fs::{File, OpenOptions};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{FileExt, MetadataExt, OpenOptionsExt};
use std::path::Path;

#[derive(Deserialize)]
struct Node {
    path: String,
    #[serde(rename = "type")] kind: String,
    size: Option<u64>,
    #[serde(default)] ro: bool,
    #[serde(default)] rm: bool,
    #[serde(default)] hotplug: bool,
    tran: Option<String>,
    vendor: Option<String>,
    model: Option<String>,
    serial: Option<String>,
    label: Option<String>,
    #[serde(default)] mountpoints: Vec<Option<String>>,
    #[serde(default)] children: Vec<Node>,
}
#[derive(Deserialize)]
struct Listing { blockdevices: Vec<Node> }

impl Node {
    fn all(&self) -> Vec<&Node> { std::iter::once(self).chain(self.children.iter().flat_map(|c| c.all())).collect() }
    fn mounts(&self) -> Vec<String> { self.all().iter().flat_map(|n| n.mountpoints.iter().flatten().cloned()).collect() }
}

fn nodes() -> Result<Vec<Node>> {
    let output = command("lsblk").env("LC_ALL", "C.UTF-8")
        .args(["-J", "-b", "-o", "PATH,TYPE,SIZE,RO,RM,HOTPLUG,TRAN,VENDOR,MODEL,SERIAL,LABEL,MOUNTPOINTS"]).output()
        .map_err(|_| Error("L'outil lsblk est introuvable.".into()))?;
    serde_json::from_slice::<Listing>(&output.stdout).map(|l| l.blockdevices)
        .map_err(|_| Error("La liste des disques est illisible. ForgeDisk demande util-linux 2.37 ou plus récent.".into()))
}

/// Un disque qui porte autre chose qu'un volume ouvert par le bureau sert au système : on n'y touche pas.
fn is_system(node: &Node) -> bool {
    node.mounts().iter().any(|m| !["/media/", "/run/media/", "/mnt/"].iter().any(|p| m.starts_with(p)) && m != "/mnt")
}

/// Une puce eMMC soudée apparaît comme une carte SD : le noyau donne le vrai type.
fn is_sd_card(path: &str) -> bool {
    let name = path.trim_start_matches("/dev/");
    name.starts_with("mmcblk") && std::fs::read_to_string(format!("/sys/block/{name}/device/type")).is_ok_and(|t| t.trim() == "SD")
}

pub fn list(allow_virtual: bool) -> Result<Vec<Drive>> {
    Ok(nodes()?.iter().filter_map(|node| {
        let is_virtual = node.kind == "loop";
        let usb = node.tran.as_deref() == Some("usb");
        let card = is_sd_card(&node.path);
        let removable = node.kind == "disk" && (usb || card || (node.rm && node.hotplug));
        let size = node.size.unwrap_or(0);
        if !(removable || allow_virtual && is_virtual) || size == 0 || is_system(node) { return None }
        // Un lecteur de CD ou une disquette n'est pas un disque à flasher.
        if ["/dev/sr", "/dev/fd", "/dev/zram", "/dev/ram"].iter().any(|p| node.path.starts_with(p)) { return None }
        let text = |t: &Option<String>| t.as_deref().unwrap_or("").trim().to_string();
        let name = format!("{} {}", text(&node.vendor), text(&node.model)).trim().to_string();
        Some(Drive {
            id: node.path.clone(), size, is_virtual, writable: !node.ro, serial: text(&node.serial),
            name: if !name.is_empty() { name } else if card { "Carte SD".into() } else { "Disque amovible".into() },
            bus: if card { "SD" } else if usb { "USB" } else if is_virtual { "Virtuel" } else { "Amovible" }.into(),
            volumes: node.all().iter().filter_map(|n| n.label.clone()).filter(|l| !l.is_empty()).collect(),
        })
    }).collect())
}

fn find(id: &str) -> Result<Node> {
    nodes()?.into_iter().find(|n| n.path == id).ok_or(Error("Le disque a été débranché.".into()))
}

pub struct Raw { file: File, size: u64, block: usize }

pub fn open(drive: &Drive) -> Result<Box<dyn Device>> {
    let node = find(&drive.id)?;
    if is_system(&node) { return fail("Ce disque est utilisé par le système.") }
    let mut mounts = node.mounts();
    mounts.sort_by_key(|m| std::cmp::Reverse(m.len()));
    for mount in mounts {
        let output = command("umount").arg("--").arg(&mount).output()?;
        if !output.status.success() { return fail(format!("Impossible de démonter {mount}. Ferme les fichiers ouverts sur ce disque, puis réessaie.")) }
    }
    // O_EXCL sur un disque : refusé si une partition est encore montée ou utilisée.
    let open = || OpenOptions::new().read(true).write(true).custom_flags(libc::O_EXCL | libc::O_DIRECT | libc::O_CLOEXEC).open(&drive.id);
    let mut file = open();
    for _ in 0..10 {
        if !matches!(&file, Err(e) if e.raw_os_error() == Some(libc::EBUSY)) { break }
        std::thread::sleep(std::time::Duration::from_millis(300));   // udev examine parfois encore le disque
        file = open();
    }
    let file = file.map_err(|e| Error(match e.raw_os_error() {
        Some(libc::EBUSY) => "Ce disque est encore utilisé par un autre programme.".into(),
        _ => format!("Impossible d'ouvrir le disque : {e}"),
    }))?;
    let (mut size, mut block) = (0u64, 0i32);
    const BLKGETSIZE64: libc::c_ulong = 0x8008_1272;
    const BLKSSZGET: libc::c_ulong = 0x1268;
    let ok = unsafe { libc::ioctl(file.as_raw_fd(), BLKGETSIZE64 as _, &mut size) == 0 && libc::ioctl(file.as_raw_fd(), BLKSSZGET as _, &mut block) == 0 };
    if !ok || block <= 0 { return fail("Taille du disque illisible.") }
    Ok(Box::new(Raw { file, size, block: block as usize }))
}

impl Device for Raw {
    fn size(&self) -> u64 { self.size }
    fn block(&self) -> usize { self.block }
    fn write_at(&mut self, data: &[u8], offset: u64) -> Result<()> { Ok(self.file.write_all_at(data, offset)?) }
    fn read_at(&mut self, data: &mut [u8], offset: u64) -> Result<()> { Ok(self.file.read_exact_at(data, offset)?) }
    fn sync(&mut self) -> Result<()> { Ok(self.file.sync_all()?) }
}

pub fn eject(drive: &Drive) -> bool {
    if drive.is_virtual { return true }
    // Le bureau a pu remonter les nouvelles partitions dès la fermeture du disque.
    let _ = command("udevadm").args(["settle", "--timeout=5"]).output();
    let Ok(node) = find(&drive.id) else { return true };
    if is_system(&node) { return false }
    for mount in node.mounts() { let _ = command("umount").arg("--").arg(mount).output(); }
    let _ = command("udisksctl").args(["power-off", "--no-user-interaction", "-b", &drive.id]).output();
    find(&drive.id).map_or(true, |n| n.mounts().is_empty())
}

pub fn contains(drive: &Drive, file: &Path) -> bool {
    let Ok(device) = std::fs::metadata(file).map(|m| m.dev()) else { return false };
    let Ok(node) = find(&drive.id) else { return false };
    let found = node.all().iter().any(|n| std::fs::metadata(&n.path).is_ok_and(|m| m.rdev() == device));
    found
}
