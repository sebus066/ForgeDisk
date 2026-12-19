use super::Drive;
use crate::device::Device;
use crate::{fail, Error, Result};
use std::ffi::c_void;
use std::mem::{size_of, zeroed};
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{null, null_mut};
use windows_sys::Win32::Foundation::*;
use windows_sys::Win32::Storage::FileSystem::*;
use windows_sys::Win32::System::Ioctl::*;
use windows_sys::Win32::System::SystemInformation::GetWindowsDirectoryW;
use windows_sys::Win32::System::IO::DeviceIoControl;

struct Handle(HANDLE);
unsafe impl Send for Handle {}
impl Drop for Handle { fn drop(&mut self) { unsafe { CloseHandle(self.0); } } }

fn wide(text: &str) -> Vec<u16> { text.encode_utf16().chain([0]).collect() }
fn narrow(text: &[u16]) -> String { String::from_utf16_lossy(text.split(|c| *c == 0).next().unwrap_or(&[])) }
fn last() -> Error { std::io::Error::last_os_error().into() }

fn create(path: &str, access: u32, flags: u32) -> Option<Handle> {
    let handle = unsafe { CreateFileW(wide(path).as_ptr(), access, FILE_SHARE_READ | FILE_SHARE_WRITE, null(), OPEN_EXISTING, flags, null_mut()) };
    (handle != INVALID_HANDLE_VALUE).then_some(Handle(handle))
}

/// Renvoie le nombre d'octets reçus.
fn control(handle: &Handle, code: u32, input: &[u8], output: &mut [u8]) -> Option<usize> {
    let mut got = 0;
    let ok = unsafe {
        DeviceIoControl(handle.0, code, input.as_ptr() as *const c_void, input.len() as u32,
                        output.as_mut_ptr() as *mut c_void, output.len() as u32, &mut got, null_mut())
    };
    (ok != 0).then_some(got as usize)
}

struct Volume { path: String, letters: String, label: String, disks: Vec<u32> }

/// Tous les volumes, même sans lettre, avec les disques physiques qui les portent.
fn volumes() -> Vec<Volume> {
    let mut found = Vec::new();
    let mut name = [0u16; 64];
    let search = unsafe { FindFirstVolumeW(name.as_mut_ptr(), name.len() as u32) };
    if search == INVALID_HANDLE_VALUE { return found }
    loop {
        let path = narrow(&name);   // \\?\Volume{…}\
        let disks = create(path.trim_end_matches('\\'), 0, 0).map(|h| extents(&h)).unwrap_or_default();
        let root = wide(&path);
        let (mut letters, mut label, mut length) = ([0u16; 512], [0u16; 64], 0);
        unsafe {
            GetVolumePathNamesForVolumeNameW(root.as_ptr(), letters.as_mut_ptr(), letters.len() as u32, &mut length);
            if !disks.is_empty() { GetVolumeInformationW(root.as_ptr(), label.as_mut_ptr(), label.len() as u32, null_mut(), null_mut(), null_mut(), null_mut(), 0); }
        }
        found.push(Volume { path, letters: narrow(&letters), label: narrow(&label), disks });
        if unsafe { FindNextVolumeW(search, name.as_mut_ptr(), name.len() as u32) } == 0 { break }
    }
    unsafe { FindVolumeClose(search); }
    found
}

fn extents(volume: &Handle) -> Vec<u32> {
    let mut buffer = vec![0u8; 4096];
    let Some(got) = control(volume, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, &[], &mut buffer) else { return vec![] };
    let count = u32::from_le_bytes(buffer[..4].try_into().unwrap()) as usize;
    // En-tête de 8 octets, puis des DISK_EXTENT de 24 octets commençant par le numéro du disque.
    (0..count).map(|i| 8 + i * 24).filter(|at| at + 4 <= got).map(|at| u32::from_le_bytes(buffer[at..at + 4].try_into().unwrap())).collect()
}

fn disks_of(path: &Path) -> Vec<u32> {
    let text: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let (mut mount, mut volume) = ([0u16; 1024], [0u16; 64]);
    unsafe {
        if GetVolumePathNameW(text.as_ptr(), mount.as_mut_ptr(), mount.len() as u32) == 0 { return vec![] }
        if GetVolumeNameForVolumeMountPointW(mount.as_ptr(), volume.as_mut_ptr(), volume.len() as u32) == 0 { return vec![] }
    }
    create(narrow(&volume).trim_end_matches('\\'), 0, 0).map(|h| extents(&h)).unwrap_or_default()
}

fn number(drive: &Drive) -> Option<u32> { drive.id.strip_prefix(r"\\.\PhysicalDrive")?.parse().ok() }

fn system_disks() -> Result<Vec<u32>> {
    let mut folder = [0u16; 300];
    let n = unsafe { GetWindowsDirectoryW(folder.as_mut_ptr(), folder.len() as u32) };
    let disks = if n > 0 { disks_of(Path::new(&narrow(&folder))) } else { vec![] };
    // Sans cette certitude, on ne propose rien du tout.
    if disks.is_empty() { fail("Disque système introuvable.") } else { Ok(disks) }
}

fn geometry(handle: &Handle) -> Option<(u64, usize)> {
    let mut g: DISK_GEOMETRY_EX = unsafe { zeroed() };
    let bytes = unsafe { std::slice::from_raw_parts_mut(&mut g as *mut _ as *mut u8, size_of::<DISK_GEOMETRY_EX>()) };
    control(handle, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, &[], bytes)?;
    Some((g.DiskSize as u64, g.Geometry.BytesPerSector as usize))
}

pub fn list(allow_virtual: bool) -> Result<Vec<Drive>> {
    let system = system_disks()?;
    let volumes = volumes();
    let mut found = Vec::new();
    for n in 0..64 {
        if system.contains(&n) { continue }
        let id = format!(r"\\.\PhysicalDrive{n}");
        let Some(handle) = create(&id, 0, 0) else { continue };
        let query = STORAGE_PROPERTY_QUERY { PropertyId: StorageDeviceProperty, QueryType: PropertyStandardQuery, AdditionalParameters: [0] };
        let query = unsafe { std::slice::from_raw_parts(&query as *const _ as *const u8, size_of::<STORAGE_PROPERTY_QUERY>()) };
        let mut buffer = vec![0u8; 4096];
        if control(&handle, IOCTL_STORAGE_QUERY_PROPERTY, query, &mut buffer).is_none() { continue }
        let d: STORAGE_DEVICE_DESCRIPTOR = unsafe { std::ptr::read_unaligned(buffer.as_ptr() as *const _) };
        let bus = d.BusType;
        let is_virtual = bus == BusTypeFileBackedVirtual || bus == BusTypeVirtual;
        // MMC désigne aussi les puces soudées : on exige alors un support amovible.
        let removable = bus == BusTypeUsb || bus == BusTypeSd || (bus == BusTypeMmc && d.RemovableMedia);
        if !(removable || allow_virtual && is_virtual) { continue }
        let text = |offset: u32| -> String {
            if offset == 0 || offset as usize >= buffer.len() { return String::new() }
            let bytes = buffer[offset as usize..].split(|b| *b == 0).next().unwrap_or(&[]);
            String::from_utf8_lossy(bytes).trim().to_string()
        };
        // Un lecteur de cartes vide n'a pas de taille.
        let Some((size, _)) = geometry(&handle).filter(|g| g.0 > 0) else { continue };
        let name = format!("{} {}", text(d.VendorIdOffset), text(d.ProductIdOffset)).trim().to_string();
        let mine = volumes.iter().filter(|v| v.disks.contains(&n));
        found.push(Drive {
            id, size, is_virtual, serial: text(d.SerialNumberOffset),
            name: if name.is_empty() { "Disque amovible".into() } else { name },
            bus: if is_virtual { "Virtuel" } else if bus == BusTypeUsb { "USB" } else { "SD" }.into(),
            writable: control(&handle, IOCTL_DISK_IS_WRITABLE, &[], &mut []).is_some() || unsafe { GetLastError() } != ERROR_WRITE_PROTECT,
            volumes: mine.map(|v| format!("{} {}", v.letters.trim_end_matches('\\'), v.label).trim().to_string()).filter(|t| !t.is_empty()).collect(),
        });
    }
    Ok(found)
}

pub struct Raw { handle: Handle, size: u64, block: usize, _volumes: Vec<Handle> }

pub fn open(drive: &Drive) -> Result<Box<dyn Device>> {
    let Some(number) = number(drive) else { return fail("Disque inconnu.") };
    if system_disks()?.contains(&number) { return fail("Ce disque est utilisé par le système.") }
    // Les volumes restent verrouillés jusqu'à la fin : Windows ne peut pas y écrire entre-temps.
    let mut locked = Vec::new();
    for volume in volumes().iter().filter(|v| v.disks.contains(&number)) {
        if volume.disks.iter().any(|d| *d != number) { return fail("Ce disque fait partie d'un volume réparti sur plusieurs disques.") }
        let handle = create(volume.path.trim_end_matches('\\'), GENERIC_READ | GENERIC_WRITE, 0).ok_or_else(last)?;
        let mut done = false;
        for _ in 0..20 {
            if control(&handle, FSCTL_LOCK_VOLUME, &[], &mut []).is_some() { done = true; break }
            std::thread::sleep(std::time::Duration::from_millis(250));
        }
        if !done {
            let name = if volume.letters.is_empty() { &volume.label } else { &volume.letters };
            return fail(format!("Le volume {name} est utilisé par un autre programme. Ferme les fichiers et les fenêtres ouverts dessus, puis réessaie."));
        }
        if control(&handle, FSCTL_DISMOUNT_VOLUME, &[], &mut []).is_none() { return Err(last()) }
        locked.push(handle);
    }
    let handle = create(&drive.id, GENERIC_READ | GENERIC_WRITE, FILE_FLAG_NO_BUFFERING | FILE_FLAG_WRITE_THROUGH)
        .ok_or_else(|| Error(format!("Impossible d'ouvrir le disque : {}", last())))?;
    let (size, block) = geometry(&handle).ok_or(Error("Taille du disque illisible.".into()))?;
    Ok(Box::new(Raw { handle, size, block, _volumes: locked }))
}

impl Raw {
    fn seek(&self, offset: u64) -> Result<()> {
        if unsafe { SetFilePointerEx(self.handle.0, offset as i64, null_mut(), FILE_BEGIN) } == 0 { Err(last()) } else { Ok(()) }
    }
}
impl Device for Raw {
    fn size(&self) -> u64 { self.size }
    fn block(&self) -> usize { self.block }
    fn write_at(&mut self, data: &[u8], offset: u64) -> Result<()> {
        self.seek(offset)?;
        let mut n = 0;
        if unsafe { WriteFile(self.handle.0, data.as_ptr(), data.len() as u32, &mut n, null_mut()) } == 0 { return Err(last()) }
        if n as usize != data.len() { return fail("le disque n'accepte plus de données") }
        Ok(())
    }
    fn read_at(&mut self, data: &mut [u8], offset: u64) -> Result<()> {
        self.seek(offset)?;
        let mut n = 0;
        if unsafe { ReadFile(self.handle.0, data.as_mut_ptr(), data.len() as u32, &mut n, null_mut()) } == 0 { return Err(last()) }
        if n as usize != data.len() { return fail("fin du disque") }
        Ok(())
    }
    fn sync(&mut self) -> Result<()> {
        // Certaines clés ne connaissent pas cette commande ; l'écriture directe ne passe de toute façon par aucun cache.
        if unsafe { FlushFileBuffers(self.handle.0) } == 0 {
            let code = unsafe { GetLastError() };
            if code != ERROR_INVALID_FUNCTION && code != ERROR_NOT_SUPPORTED { return Err(last()) }
        }
        Ok(())
    }
}
impl Drop for Raw {
    // Windows relit la nouvelle table de partitions.
    fn drop(&mut self) { control(&self.handle, IOCTL_DISK_UPDATE_PROPERTIES, &[], &mut []); }
}

pub fn eject(drive: &Drive) -> bool {
    if drive.is_virtual { return true }
    let Some(number) = number(drive) else { return false };
    std::thread::sleep(std::time::Duration::from_secs(1));
    for volume in volumes().iter().filter(|v| v.disks == [number]) {
        let Some(handle) = create(volume.path.trim_end_matches('\\'), GENERIC_READ | GENERIC_WRITE, 0) else { return false };
        if control(&handle, FSCTL_LOCK_VOLUME, &[], &mut []).is_none() || control(&handle, FSCTL_DISMOUNT_VOLUME, &[], &mut []).is_none() { return false }
        control(&handle, IOCTL_STORAGE_EJECT_MEDIA, &[], &mut []);
    }
    true
}

pub fn contains(drive: &Drive, file: &Path) -> bool { number(drive).is_some_and(|n| disks_of(file).contains(&n)) }
