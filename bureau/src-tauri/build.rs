fn main() {
    // Windows réserve l'accès direct aux disques aux administrateurs : l'app le demande à l'ouverture.
    let windows = tauri_build::WindowsAttributes::new().app_manifest(include_str!("windows.manifest"));
    tauri_build::try_build(tauri_build::Attributes::new().windows_attributes(windows)).expect("préparation impossible");
}
