//! Agent de ForgeDisk, lancé par l'interface avec les droits nécessaires. Sert aussi aux essais.
use moteur::{catalog::Listing, *};
use std::path::Path;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    if args == ["--agent"] { std::process::exit(if protocol::serve() { 0 } else { 1 }) }
    if let Err(e) = run(&args) { eprintln!("Erreur : {e}"); std::process::exit(1) }
}

fn json(value: &impl serde::Serialize) { println!("{}", serde_json::to_string_pretty(value).unwrap()) }

fn run(args: &[&str]) -> Result<()> {
    let has = |flag: &str| args.contains(&flag);
    let mut last = None;
    let mut show = |p: Progress| if last != Some(p.phase) { last = Some(p.phase); eprintln!("{:?}", p.phase) };
    match args {
        ["disques", ..] => json(&drives::list(has("--virtuels"))?),
        ["image", path] => json(&image::inspect(Path::new(path))?),
        ["liste"] => {
            let file = std::env::temp_dir().join("forgedisk-essai.json");
            let listing = Listing::default().refresh(sources::ALL, &file, &mut |_| {});
            for s in &listing.systems { println!("{:?}\t{}\t{}\t{}\t{:?}", s.family, s.name, s.detail, s.url, s.download_size) }
            eprintln!("{} systèmes ; sans réponse : {:?}", listing.systems.len(), listing.unavailable);
        }
        ["lien", address] => json(&links::resolve(address)?),
        ["telecharger", address, folder] => {
            let system = links::resolve(address)?.remove(0);
            println!("{}", download::run(&system, Path::new(folder), &Cancel::default(), &mut show)?.display());
        }
        ["flasher", path, id, "--oui", ..] => {
            let options = flash::Options { allow_virtual: has("--virtuels"), corrupt: has("--essai-corruption") };
            let info = image::inspect(Path::new(path))?;
            let drive = drives::list(options.allow_virtual)?.into_iter().find(|d| d.id == *id).ok_or(Error("Disque absent de la liste.".into()))?;
            if options.corrupt && !drive.is_virtual { return fail("Essai réservé aux disques virtuels.") }
            if let Some(o) = flash::obstacle(info.minimum_size, Some(&info.path), &drive) { return fail(o) }
            json(&flash::run(&info, &drive, options, &Cancel::default(), &mut show)?);
        }
        _ => return fail("disques [--virtuels] | image FICHIER | liste | lien ADRESSE | telecharger ADRESSE DOSSIER | flasher FICHIER DISQUE --oui [--virtuels]"),
    }
    Ok(())
}
