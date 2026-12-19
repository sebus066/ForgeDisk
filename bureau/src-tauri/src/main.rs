#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Fenêtre de ForgeDisk. Elle télécharge et affiche ; seul l'agent écrit sur les disques.
use moteur::catalog::{self, Listing, SystemImage};
use moteur::drives::{self, Drive};
use moteur::image::{self, ImageInfo};
use moteur::protocol::{Message, Request};
use moteur::{download, flash, links, sources, Cancel, Error, KeepAwake, Phase, Progress, Result, CANCELLED};
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, State, WindowEvent};
use tauri_plugin_dialog::DialogExt;

/// Ce que l'utilisateur veut flasher.
#[derive(Clone, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Choice { File(ImageInfo), System(SystemImage) }

#[derive(Default)]
struct App {
    listing: Mutex<Listing>,
    refreshing: AtomicBool,
    busy: AtomicBool,
    cancel: Mutex<Cancel>,
    agent: Mutex<Option<ChildStdin>>,
    choice: Mutex<Option<Choice>>,
}

#[derive(Serialize)]
struct SystemView<'a> { #[serde(flatten)] system: &'a SystemImage, downloaded: bool }
#[derive(Clone, Serialize, PartialEq)]
struct DriveView { #[serde(flatten)] drive: Drive, obstacle: Option<String> }

fn views(systems: &[SystemImage]) -> Vec<serde_json::Value> {
    let folder = download::folder();
    systems.iter().map(|system| serde_json::to_value(SystemView { system, downloaded: download::is_downloaded(system, &folder) }).unwrap()).collect()
}
fn listing_view(listing: &Listing, refreshing: bool) -> serde_json::Value {
    serde_json::json!({ "systems": views(&listing.systems), "checked": listing.checked, "unavailable": listing.unavailable,
                        "refreshing": refreshing, "stored": download::stored_bytes(&download::folder()) })
}

/// Exécute un travail bloquant sans figer la fenêtre.
async fn background<T: Send + 'static>(work: impl FnOnce() -> Result<T> + Send + 'static) -> std::result::Result<T, String> {
    tauri::async_runtime::spawn_blocking(work).await.map_err(|_| "Erreur interne.".to_string())?.map_err(|e| e.0)
}

#[tauri::command]
async fn context() -> serde_json::Value {
    let splitter = cfg!(windows) || std::env::var_os("PATH").is_some_and(|p| std::env::split_paths(&p).any(|d| d.join("wimlib-imagex").is_file()));
    serde_json::json!({ "platform": std::env::consts::OS, "splitter": splitter, "sheets": sheets() })
}

#[tauri::command]
async fn catalogue(app: State<'_, App>) -> std::result::Result<serde_json::Value, String> {
    Ok(listing_view(&app.listing.lock().unwrap(), app.refreshing.load(Ordering::SeqCst)))
}

#[tauri::command]
fn refresh(handle: AppHandle) {
    let app = handle.state::<App>();
    if app.busy.load(Ordering::SeqCst) || app.refreshing.swap(true, Ordering::SeqCst) { return }
    let previous = app.listing.lock().unwrap().clone();
    // Au tout premier lancement, les systèmes s'affichent au fur et à mesure. Ensuite, la liste change d'un coup.
    let first = previous.systems.is_empty();
    std::thread::spawn(move || {
        let app = handle.state::<App>();
        let listing = previous.refresh(sources::ALL, &catalog::storage(), &mut |partial| {
            if first { let _ = handle.emit("catalogue", listing_view(partial, true)); }
        });
        *app.listing.lock().unwrap() = listing.clone();
        app.refreshing.store(false, Ordering::SeqCst);
        let _ = handle.emit("catalogue", listing_view(&listing, false));
    });
}

#[tauri::command]
async fn resolve(text: String) -> std::result::Result<Vec<serde_json::Value>, String> {
    background(move || links::resolve(&text).map(|s| views(&s))).await
}

/// Taille absente du catalogue : on la demande au site, pour écarter les disques trop petits.
#[tauri::command]
async fn measure(system: SystemImage) -> std::result::Result<Option<u64>, String> {
    background(move || Ok(catalog::with_sizes(vec![system])[0].download_size)).await
}

#[tauri::command]
async fn inspect(path: PathBuf) -> std::result::Result<ImageInfo, String> { background(move || image::inspect(&path)).await }

#[tauri::command]
async fn pick(handle: AppHandle) -> std::result::Result<Option<PathBuf>, String> {
    background(move || Ok(handle.dialog().file().set_title("Choisis l'image à flasher")
        .add_filter("Images disque", &["img", "iso", "raw", "wic", "bin", "dd", "sdcard", "gz", "xz", "bz2", "zip", "zst"])
        .add_filter("Tous les fichiers", &["*"]).blocking_pick_file().and_then(|f| f.into_path().ok()))).await
}

#[tauri::command]
fn choose(app: State<App>, choice: Option<Choice>) { *app.choice.lock().unwrap() = choice }

fn drive_views(choice: &Option<Choice>) -> Result<Vec<DriveView>> {
    Ok(drives::list(false)?.into_iter().map(|drive| {
        let obstacle = match choice {
            None => None,
            Some(Choice::File(image)) => flash::obstacle(image.minimum_size, Some(&image.path), &drive),
            Some(Choice::System(system)) => flash::obstacle(system.minimum_drive_size(), None, &drive),
        };
        DriveView { drive, obstacle }
    }).collect())
}

#[tauri::command]
async fn disks(app: State<'_, App>) -> std::result::Result<Vec<DriveView>, String> {
    let choice = app.choice.lock().unwrap().clone();
    background(move || drive_views(&choice)).await
}

#[tauri::command]
async fn remove_images(app: State<'_, App>) -> std::result::Result<(), String> {
    if app.busy.load(Ordering::SeqCst) { return Err("Un flash est en cours.".into()) }
    background(|| {
        let folder = download::folder();
        if folder.exists() { std::fs::remove_dir_all(folder)? }
        Ok(())
    }).await
}

/// Descriptions et sites officiels, communs à toutes les versions de ForgeDisk.
fn sheets() -> &'static serde_json::Value {
    static SHEETS: std::sync::OnceLock<serde_json::Value> = std::sync::OnceLock::new();
    SHEETS.get_or_init(|| serde_json::from_str(include_str!("../../../Resources/fiches.json")).expect("fiches.json"))
}

/// Seules les pages connues s'ouvrent : Microsoft, les sites des fiches, les cartes d'Armbian, GitHub et la recherche web.
fn is_known_page(address: &str) -> bool {
    let simple = address.chars().all(|c| c.is_alphanumeric() || "-._~:/+%".contains(c));
    let sheets = sheets();
    simple && !address.is_empty() && (["https://www.microsoft.com/", "https://github.com/", "https://duckduckgo.com/", sheets["carte"]["site"].as_str().unwrap_or("-")].iter().any(|p| address.starts_with(p))
        || sheets["fiches"].as_array().is_some_and(|all| all.iter().any(|f| f["site"] == address)))
}

#[tauri::command]
fn open_page(address: String) -> std::result::Result<(), String> {
    if !is_known_page(&address) { return Err("Adresse refusée.".into()) }
    // Sous Windows, passer par l'Explorateur évite d'ouvrir le navigateur avec les droits d'administrateur.
    let program = if cfg!(windows) { "explorer.exe" } else if cfg!(target_os = "macos") { "open" } else { "xdg-open" };
    moteur::command(program).arg(address).spawn().map(|_| ()).map_err(|_| "Aucun navigateur trouvé.".into())
}

#[tauri::command]
fn cancel(app: State<App>) {
    app.cancel.lock().unwrap().request();
    if let Some(agent) = app.agent.lock().unwrap().as_mut() { let _ = agent.write_all(b"stop\n").and_then(|_| agent.flush()); }
}

#[tauri::command]
fn start(handle: AppHandle, choice: Choice, drive: Drive) -> std::result::Result<(), String> {
    let app = handle.state::<App>();
    if app.busy.swap(true, Ordering::SeqCst) { return Err("Un flash est déjà en cours.".into()) }
    let cancel = Cancel::default();
    *app.cancel.lock().unwrap() = cancel.clone();
    std::thread::spawn(move || {
        let awake = KeepAwake::new();
        let outcome = work(&handle, choice, drive, &cancel);
        drop(awake);
        let app = handle.state::<App>();
        *app.agent.lock().unwrap() = None;
        app.busy.store(false, Ordering::SeqCst);
        let _ = handle.emit("travail", match outcome {
            Ok(done) => Message::Done(done),
            Err(e) => Message::Error(e.0),
        });
        if let Some(window) = handle.get_webview_window("main") {
            if !window.is_focused().unwrap_or(true) { let _ = window.request_user_attention(Some(tauri::UserAttentionType::Informational)); }
        }
    });
    Ok(())
}

/// Rien n'est effacé tant que l'image n'est pas prête.
fn work(handle: &AppHandle, choice: Choice, drive: Drive, cancel: &Cancel) -> Result<flash::Outcome> {
    let image = match choice {
        Choice::File(image) => image,
        Choice::System(system) => {
            let path = download::run(&system, &download::folder(), cancel, &mut |p| { let _ = handle.emit("travail", Message::Progress(p)); })?;
            image::inspect(&path)?
        }
    };
    cancel.check()?;
    let _ = handle.emit("travail", Message::Progress(Progress { phase: Phase::Preparing, fraction: None, bytes: 0, speed: 0.0 }));
    let (mut child, _copy) = agent()?;
    let mut input = child.stdin.take().ok_or(Error("Agent injoignable.".into()))?;
    let mut request = serde_json::to_vec(&Request { image, drive }).map_err(|e| Error(e.to_string()))?;
    request.push(b'\n');
    input.write_all(&request).and_then(|_| input.flush())?;
    // Garder l'entrée ouverte : si la fenêtre disparaît, l'agent s'arrête de lui-même.
    *handle.state::<App>().agent.lock().unwrap() = Some(input);
    if cancel.is_requested() { self::cancel(handle.state()) }
    let mut last = None;
    for line in BufReader::new(child.stdout.take().ok_or(Error("Agent injoignable.".into()))?).lines() {
        match serde_json::from_str(&line?) {
            Ok(Message::Progress(p)) => { let _ = handle.emit("travail", Message::Progress(p)); }
            Ok(message) => last = Some(message),
            Err(_) => {}
        }
    }
    let status = child.wait()?;
    match last {
        Some(Message::Done(done)) => Ok(done),
        Some(Message::Error(text)) => moteur::fail(text),
        // pkexec : 126 quand la demande de mot de passe est fermée, 127 quand elle est refusée.
        _ if cancel.is_requested() || status.code() == Some(126) => moteur::fail(CANCELLED),
        _ if status.code() == Some(127) => moteur::fail("L'autorisation a été refusée. Rien n'a été effacé."),
        _ => moteur::fail("Le flash s'est arrêté sans explication. Le disque est peut-être incomplet."),
    }
}

/// Copie temporaire de l'agent, supprimée après usage.
struct Copy(Option<PathBuf>);
impl Drop for Copy { fn drop(&mut self) { if let Some(folder) = &self.0 { let _ = std::fs::remove_dir_all(folder); } } }

fn agent() -> Result<(Child, Copy)> {
    let name = if cfg!(windows) { "forgedisk-agent.exe" } else { "forgedisk-agent" };
    #[allow(unused_mut)]
    let mut path = std::env::current_exe()?.with_file_name(name);
    #[allow(unused_mut)]
    let mut copy = Copy(None);
    #[cfg(target_os = "linux")]
    let mut command = {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        if std::env::var_os("APPIMAGE").is_some() {
            // L'administrateur ne peut pas lire l'intérieur d'une AppImage : l'agent en sort le temps du flash.
            let folder = PathBuf::from(format!("/var/tmp/forgedisk-{}-{}", std::process::id(), catalog::now()));
            std::fs::DirBuilder::new().mode(0o700).create(&folder)?;
            copy = Copy(Some(folder.clone()));
            let target = folder.join(name);
            std::fs::copy(&path, &target)?;
            std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o700))?;
            path = target;
        }
        let mut command = std::process::Command::new("pkexec");
        command.arg(&path);
        // Les bibliothèques embarquées dans l'AppImage ne conviennent pas aux programmes du système.
        for key in ["LD_LIBRARY_PATH", "LD_PRELOAD"] { command.env_remove(key); }
        command
    };
    #[cfg(not(target_os = "linux"))]
    let mut command = moteur::command(&path.to_string_lossy());
    let child = command.arg("--agent").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()
        .map_err(|_| Error(if cfg!(target_os = "linux") { "L'outil pkexec, qui demande le mot de passe, est introuvable." } else { "Une partie de ForgeDisk manque. Réinstalle l'application." }.into()))?;
    Ok((child, copy))
}

/// Surveille les branchements, sauf pendant un flash.
fn watch(handle: AppHandle) {
    let mut known: Option<std::result::Result<Vec<DriveView>, String>> = None;
    loop {
        std::thread::sleep(std::time::Duration::from_secs(2));
        let app = handle.state::<App>();
        if app.busy.load(Ordering::SeqCst) { known = None; continue }
        let choice = app.choice.lock().unwrap().clone();
        let found = drive_views(&choice).map_err(|e| e.0);
        if known.as_ref() != Some(&found) {
            let _ = match &found { Ok(list) => handle.emit("disques", list), Err(text) => handle.emit("disques", serde_json::json!({ "error": text })) };
            known = Some(found);
        }
    }
}

fn main() {
    tauri::Builder::default().plugin(tauri_plugin_dialog::init()).manage(App::default())
        .setup(|app| {
            *app.state::<App>().listing.lock().unwrap() = Listing::stored(&catalog::storage());
            let handle = app.handle().clone();
            std::thread::spawn(move || watch(handle));
            Ok(())
        })
        .on_window_event(|window, event| if let WindowEvent::CloseRequested { api, .. } = event {
            // Fermer en plein flash laisserait un disque inutilisable.
            if window.state::<App>().busy.load(Ordering::SeqCst) { api.prevent_close(); let _ = window.emit("fermeture", ()); }
        })
        .invoke_handler(tauri::generate_handler![context, catalogue, refresh, resolve, measure, inspect, pick, choose, disks, remove_images, open_page, cancel, start])
        .run(tauri::generate_context!()).expect("ForgeDisk ne peut pas s'ouvrir");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pages() {
        for f in sheets()["fiches"].as_array().unwrap() {
            let site = f["site"].as_str().unwrap();
            assert!(site.is_empty() || is_known_page(site), "{site}");
        }
        for ok in ["https://www.armbian.com/boards/orangepi5", "https://github.com/a/b", "https://duckduckgo.com/LoLa+OS+1", "https://www.microsoft.com/fr-fr/software-download/windows11"] { assert!(is_known_page(ok), "{ok}") }
        for bad in ["", "file:///etc/passwd", "https://exemple.fr/", "https://github.com/a b", "https://github.com/\"&calc", "https://www.microsoft.com.exemple.fr/"] { assert!(!is_known_page(bad), "{bad}") }
    }
}
