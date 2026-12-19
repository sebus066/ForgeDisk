//! Requêtes HTTPS. Une adresse ou une redirection sans chiffrement est refusée.
use crate::{fail, Error, Result};
use std::io::Read;
use std::sync::LazyLock;
use std::time::Duration;

pub type Response = ureq::http::Response<ureq::Body>;

static AGENT: LazyLock<ureq::Agent> = LazyLock::new(|| {
    ureq::Agent::config_builder().https_only(true).http_status_as_error(false).user_agent("ForgeDisk")
        .timeout_resolve(Some(Duration::from_secs(10))).timeout_connect(Some(Duration::from_secs(10)))
        .timeout_recv_response(Some(Duration::from_secs(20))).build().into()
});

fn explain(error: ureq::Error) -> Error {
    Error(match error {
        ureq::Error::HostNotFound => "Serveur introuvable. Vérifie l'adresse et ta connexion à Internet.".into(),
        ureq::Error::RequireHttpsOnly(_) => "Ce serveur n'offre pas de connexion sécurisée.".into(),
        ureq::Error::Timeout(_) => "Ce serveur ne répond pas.".into(),
        ureq::Error::Io(_) | ureq::Error::ConnectionFailed => "Connexion impossible. Vérifie ta connexion à Internet.".into(),
        other => format!("Ce serveur ne répond pas : {other}"),
    })
}

pub fn get(url: &str, headers: &[(&str, &str)]) -> Result<Response> {
    let mut request = AGENT.get(url).header("Accept-Encoding", "identity").header("Cache-Control", "no-cache");
    for (name, value) in headers { request = request.header(*name, *value); }
    request.call().map_err(explain)
}

pub fn head(url: &str) -> Result<Response> { AGENT.head(url).header("Accept-Encoding", "identity").call().map_err(explain) }

/// Vrai si le lien est mort à coup sûr : fichier supprimé, page web à la place, certificat refusé. Une simple panne ne compte pas.
pub fn is_dead(url: &str) -> bool {
    match AGENT.head(url).header("Accept-Encoding", "identity").call() {
        Ok(r) => matches!(r.status().as_u16(), 404 | 410) || r.status() == 200 && header(&r, "content-type").is_some_and(|t| t.starts_with("text/html")),
        Err(ureq::Error::Io(e)) => e.to_string().to_lowercase().contains("certificate"),
        Err(e) => e.to_string().to_lowercase().contains("certificate"),
    }
}

pub fn header<'a>(response: &'a Response, name: &str) -> Option<&'a str> { response.headers().get(name)?.to_str().ok() }
pub fn length(response: &Response) -> Option<u64> { header(response, "content-length")?.parse().ok().filter(|n| *n > 0) }

/// Texte d'une page ou d'un petit fichier, 64 Mo au plus.
pub fn body(response: Response) -> Result<String> {
    let mut data = Vec::new();
    response.into_body().into_reader().take(64 << 20).read_to_end(&mut data).map_err(|_| Error("Réponse interrompue.".into()))?;
    Ok(String::from_utf8_lossy(&data).into_owned())
}

pub fn fetch(url: &str) -> Result<String> {
    let response = get(url, &[])?;
    if response.status() != 200 { return fail(format!("{url} ne répond pas.")) }
    body(response)
}

pub fn fetch_json(url: &str) -> Result<serde_json::Value> {
    serde_json::from_str(&fetch(url)?).map_err(|_| Error(format!("Réponse illisible de {url}.")))
}

/// Lance `work` sur chaque élément en parallèle et garde l'ordre.
pub fn parallel<T: Sync, R: Send>(items: &[T], work: impl Fn(&T) -> R + Sync) -> Vec<R> {
    std::thread::scope(|scope| {
        let running: Vec<_> = items.iter().map(|item| scope.spawn(|| work(item))).collect();
        running.into_iter().map(|r| r.join().expect("recherche interrompue")).collect()
    })
}
