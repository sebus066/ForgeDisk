//! Disques amovibles. Le disque du système et les disques internes ne sont jamais proposés.
use crate::device::Device;
use crate::Result;
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Drive {
    pub id: String,
    pub name: String,
    pub size: u64,
    pub bus: String,
    pub volumes: Vec<String>,
    pub writable: bool,
    pub is_virtual: bool,
    /// Distingue deux disques de même modèle branchés l'un après l'autre.
    pub serial: String,
}

#[cfg(target_os = "linux")]
#[path = "linux.rs"]
mod system;
#[cfg(windows)]
#[path = "windows.rs"]
mod system;
/// Ailleurs (Mac de développement) : aucun disque, la version Mac a son propre moteur.
#[cfg(not(any(target_os = "linux", windows)))]
mod system {
    use super::*;
    pub fn list(_: bool) -> Result<Vec<Drive>> { Ok(vec![]) }
    pub fn open(_: &Drive) -> Result<Box<dyn Device>> { crate::fail("Utilise la version Mac de ForgeDisk.") }
    pub fn eject(_: &Drive) -> bool { false }
    pub fn contains(_: &Drive, _: &Path) -> bool { false }
}

pub fn list(allow_virtual: bool) -> Result<Vec<Drive>> { system::list(allow_virtual) }
/// Démonte les volumes du disque, puis l'ouvre en accès exclusif.
pub fn open(drive: &Drive) -> Result<Box<dyn Device>> { system::open(drive) }
/// Vrai si le disque peut être retiré sans autre geste.
pub fn eject(drive: &Drive) -> bool { system::eject(drive) }
pub fn contains(drive: &Drive, file: &Path) -> bool { system::contains(drive, file) }
