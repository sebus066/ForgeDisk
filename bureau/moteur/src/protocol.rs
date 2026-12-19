//! Dialogue entre l'interface et l'agent, le seul programme qui touche aux disques : une ligne JSON par message.
use crate::{drives::Drive, flash, image::ImageInfo, Cancel, Error, KeepAwake, Progress};
use serde::{Deserialize, Serialize};
use std::io::{BufRead, Write};

#[derive(Clone, Serialize, Deserialize)]
pub struct Request { pub image: ImageInfo, pub drive: Drive }

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Message { Progress(Progress), Done(flash::Outcome), Error(String) }

fn say(message: &Message) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{}", serde_json::to_string(message).unwrap()).and_then(|_| out.flush());
}

/// Lit la demande sur l'entrée, flashe, et s'arrête si l'interface le demande ou disparaît.
pub fn serve() -> bool {
    let mut line = String::new();
    let request = std::io::stdin().lock().read_line(&mut line).ok().and_then(|_| serde_json::from_str::<Request>(&line).ok());
    let cancel = Cancel::default();
    let watcher = cancel.clone();
    std::thread::spawn(move || { let _ = std::io::stdin().lock().read_line(&mut String::new()); watcher.request(); });
    let _awake = KeepAwake::new();
    let outcome = match request {
        Some(r) => flash::run(&r.image, &r.drive, flash::Options::default(), &cancel, &mut |p| say(&Message::Progress(p))),
        None => Err(Error("Demande illisible.".into())),
    };
    let ok = outcome.is_ok();
    say(&match outcome { Ok(o) => Message::Done(o), Err(e) => Message::Error(e.0) });
    ok
}
