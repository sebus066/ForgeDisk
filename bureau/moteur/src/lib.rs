//! Moteur commun aux versions Windows et Linux de ForgeDisk. Mêmes règles que la version Mac.
pub mod catalog;
pub mod device;
pub mod download;
pub mod drives;
pub mod flash;
pub mod image;
pub mod links;
pub mod net;
pub mod protocol;
pub mod sources;
pub mod windows_media;

use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Message destiné à l'utilisateur.
#[derive(Debug, Clone, PartialEq)]
pub struct Error(pub String);
pub type Result<T> = std::result::Result<T, Error>;
pub const CANCELLED: &str = "Flash annulé.";

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result { f.write_str(&self.0) }
}
impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self { Error(e.to_string()) }
}
pub fn fail<T>(text: impl Into<String>) -> Result<T> { Err(Error(text.into())) }

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Phase { Downloading, Checking, Preparing, Writing, Finishing, Verifying }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Progress { pub phase: Phase, pub fraction: Option<f64>, pub bytes: u64, pub speed: f64 }

/// Demande d'annulation partagée entre l'interface et le travail en cours.
#[derive(Clone, Default)]
pub struct Cancel(Arc<AtomicBool>);
impl Cancel {
    pub fn request(&self) { self.0.store(true, Ordering::SeqCst) }
    pub fn is_requested(&self) -> bool { self.0.load(Ordering::SeqCst) }
    pub fn check(&self) -> Result<()> { if self.is_requested() { fail(CANCELLED) } else { Ok(()) } }
}

/// Débit moyen, limité à une dizaine de rapports par seconde.
pub struct Meter<'a> { phase: Phase, send: &'a mut dyn FnMut(Progress), start: Instant, last: Option<Instant>, from: u64 }
impl<'a> Meter<'a> {
    pub fn new(phase: Phase, from: u64, send: &'a mut dyn FnMut(Progress)) -> Self {
        send(Progress { phase, fraction: Some(0.0), bytes: from, speed: 0.0 });
        Meter { phase, send, start: Instant::now(), last: None, from }
    }
    pub fn report(&mut self, bytes: u64, fraction: Option<f64>) {
        if self.last.is_some_and(|l| l.elapsed() < Duration::from_millis(100)) { return }
        self.last = Some(Instant::now());
        let speed = (bytes - self.from) as f64 / self.start.elapsed().as_secs_f64().max(0.001);
        (self.send)(Progress { phase: self.phase, fraction: fraction.map(|f| f.min(1.0)), bytes, speed });
    }
}

pub fn format_bytes(bytes: u64) -> String {
    let units = ["o", "ko", "Mo", "Go", "To"];
    let (mut value, mut unit) = (bytes as f64, 0);
    while value >= 999.5 && unit < 4 { value /= 1000.0; unit += 1 }
    let digits = if unit < 2 || value >= 100.0 { 0 } else if unit == 2 { 1 } else { 2 };
    let text = format!("{value:.digits$}");
    let text = if digits > 0 { text.trim_end_matches('0').trim_end_matches('.').to_string() } else { text };
    format!("{} {}", text.replace('.', ","), units[unit])
}

pub fn hex(bytes: &[u8]) -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() }

/// Lit exactement `buffer.len()` octets, sauf en fin de flux.
pub fn read_full(reader: &mut dyn std::io::Read, buffer: &mut [u8]) -> std::io::Result<usize> {
    let mut done = 0;
    while done < buffer.len() {
        match reader.read(&mut buffer[done..]) {
            Ok(0) => break,
            Ok(n) => done += n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(done)
}

/// Dossier des données de l'app (dernière liste connue) et des images téléchargées.
pub fn data_folder() -> std::path::PathBuf {
    #[cfg(windows)]
    let base = std::env::var_os("LOCALAPPDATA").map(std::path::PathBuf::from);
    #[cfg(not(windows))]
    let base = std::env::var_os("XDG_CACHE_HOME").map(std::path::PathBuf::from).filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::PathBuf::from(h).join(".cache")));
    base.unwrap_or_else(std::env::temp_dir).join("ForgeDisk")
}

/// Commande sans fenêtre noire sous Windows.
pub fn command(program: &str) -> std::process::Command {
    #[allow(unused_mut)]
    let mut command = std::process::Command::new(program);
    #[cfg(windows)]
    { use std::os::windows::process::CommandExt; command.creation_flags(0x0800_0000); }
    command.stdin(std::process::Stdio::null());
    command
}

/// Empêche la mise en veille tant que la valeur existe.
pub struct KeepAwake(#[cfg(target_os = "linux")] Option<std::process::Child>);
impl KeepAwake {
    #[cfg(target_os = "linux")]
    pub fn new() -> Self {
        KeepAwake(command("systemd-inhibit").args(["--what=idle:sleep", "--who=ForgeDisk", "--why=Flash d'un disque", "sleep", "86400"])
            .stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn().ok())
    }
    #[cfg(windows)]
    pub fn new() -> Self {
        use windows_sys::Win32::System::Power::*;
        unsafe { SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED); }
        KeepAwake()
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    pub fn new() -> Self { KeepAwake() }
}
impl Default for KeepAwake { fn default() -> Self { Self::new() } }
impl Drop for KeepAwake {
    fn drop(&mut self) {
        #[cfg(target_os = "linux")]
        if let Some(child) = &mut self.0 { let _ = child.kill(); let _ = child.wait(); }
        #[cfg(windows)]
        unsafe { windows_sys::Win32::System::Power::SetThreadExecutionState(windows_sys::Win32::System::Power::ES_CONTINUOUS); }
    }
}
