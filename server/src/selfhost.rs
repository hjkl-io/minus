//! For someone running their own server: `minus-sync init` writes a
//! starting setup, and `minus-sync check` says whether a setup will work
//! and what to change when it will not.

use std::fmt::Write as _;
use std::path::Path;
use std::time::Duration;

use anyhow::{Context, Result, bail};
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use ring::rand::{SecureRandom, SystemRandom};

use crate::config::{Config, GOOGLE_CALLBACK_PATH, Settings};
use crate::crypto::EnvelopeCrypto;
use sqlx::postgres::PgPoolOptions;
use std::fs;
use std::fs::OpenOptions;
use std::path::PathBuf;

/// The relay the published app registers with. A server can only reach a
/// device through the relay the app on it uses.
pub const PUBLISHED_RELAY: &str = "https://relay.minus.email";

const GOOGLE_TOKEN_URL: &str = "https://oauth2.googleapis.com/token";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Good,
    /// The server runs, with something missing or worth knowing.
    Note,
    /// The server will not work until this is put right.
    Wrong,
}

#[derive(Debug, Clone)]
pub struct Finding {
    pub level: Level,
    pub about: &'static str,
    pub says: String,
}

#[derive(Debug, Default)]
pub struct Report {
    pub findings: Vec<Finding>,
}

impl Report {
    fn good(&mut self, about: &'static str, says: impl Into<String>) {
        self.add(Level::Good, about, says);
    }

    fn note(&mut self, about: &'static str, says: impl Into<String>) {
        self.add(Level::Note, about, says);
    }

    fn wrong(&mut self, about: &'static str, says: impl Into<String>) {
        self.add(Level::Wrong, about, says);
    }

    fn add(&mut self, level: Level, about: &'static str, says: impl Into<String>) {
        self.findings.push(Finding {
            level,
            about,
            says: says.into(),
        });
    }

    pub fn passed(&self) -> bool {
        self.findings
            .iter()
            .all(|finding| finding.level != Level::Wrong)
    }

    pub fn count(&self, level: Level) -> usize {
        self.findings
            .iter()
            .filter(|finding| finding.level == level)
            .count()
    }

    pub fn render(&self) -> String {
        let mut out = String::new();
        for finding in &self.findings {
            let mark = match finding.level {
                Level::Good => "ok   ",
                Level::Note => "note ",
                Level::Wrong => "WRONG",
            };
            let _ = writeln!(out, "{mark}  {}: {}", finding.about, finding.says);
        }
        let wrong = self.count(Level::Wrong);
        let _ = match wrong {
            0 => writeln!(out, "\nThe setup is ready."),
            1 => writeln!(
                out,
                "\nOne thing has to be put right before the server will work."
            ),
            n => writeln!(
                out,
                "\n{n} things have to be put right before the server will work."
            ),
        };
        out
    }
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
/// What can be said of a setup without reaching anything.
pub fn check_settings(settings: &Settings, config: &Config) -> Report {
    let mut report = Report::default();

    match settings.path.as_deref() {
        Some(path) => report.good("Settings", format!("read from {}", path.display())),
        None => report.note(
            "Settings",
            "no config file was found; the environment alone is used",
        ),
    }

    match config.master_key.as_deref() {
        None => report.wrong(
            "Encryption key",
            "master_encryption_key is not set. `minus-sync init` makes one, as does \
             `openssl rand -base64 32`",
        ),
        Some(key) => match EnvelopeCrypto::from_base64(key, config.master_key_id.clone()) {
            Ok(_) => report.good(
                "Encryption key",
                "set. Keep a copy somewhere safe: stored mail and sign-ins cannot be read \
                 without it",
            ),
            Err(_) => report.wrong(
                "Encryption key",
                "master_encryption_key must be 32 bytes written in base64",
            ),
        },
    }

    let base = config.public_base_url.as_deref();
    match base.map(url::Url::parse) {
        None => report.wrong(
            "Public address",
            "public_base_url is not set. It is the address the app is given, \
             for example https://mail.example.com",
        ),
        Some(Err(_)) => report.wrong("Public address", "public_base_url is not an address"),
        Some(Ok(url)) if url.scheme() != "https" => report.wrong(
            "Public address",
            "public_base_url must begin with https://. Google signs in only to a secure \
             address, and so does the app",
        ),
        Some(Ok(url)) if url.path() != "/" || url.query().is_some() => report.wrong(
            "Public address",
            "public_base_url must be the address alone, with nothing after the name",
        ),
        Some(Ok(url)) => report.good("Public address", url.as_str().trim_end_matches('/')),
    }

    match config.gmail.as_ref() {
        None => report.wrong(
            "Google sign-in",
            "gmail_oauth_client_id is not set. It comes from an OAuth client of the kind \
             \"Web application\" in your own Google Cloud project",
        ),
        Some(gmail) => {
            if gmail.client_secret.is_none() {
                report.wrong(
                    "Google sign-in",
                    "gmail_oauth_client_secret is not set. A \"Web application\" client has one",
                );
            }
            let expected = base.map(|base| format!("{base}{GOOGLE_CALLBACK_PATH}"));
            match expected {
                Some(expected) if expected != gmail.redirect_uri => report.wrong(
                    "Google sign-in",
                    format!(
                        "google_oauth_redirect_uri is {}, and this server answers at {expected}. \
                         Leave the setting out to have it follow public_base_url",
                        gmail.redirect_uri
                    ),
                ),
                _ => report.good(
                    "Google sign-in",
                    format!(
                        "the OAuth client must list {} among its authorised redirect URIs",
                        gmail.redirect_uri
                    ),
                ),
            }

            match (
                gmail.pubsub_topic.as_deref(),
                gmail.pubsub_verification_token.as_deref(),
            ) {
                (Some(_), None) => report.wrong(
                    "New mail",
                    "gmail_pubsub_topic is set without gmail_pubsub_verification_token, so \
                     what Gmail announces would be turned away. Set the token, and put the \
                     same one in the push subscription's address",
                ),
                (Some(topic), Some(_)) => report.good(
                    "New mail",
                    format!(
                        "Gmail announces it through {topic}. That the topic and its push \
                         subscription exist cannot be checked from here"
                    ),
                ),
                (None, _) => report.good(
                    "New mail",
                    format!(
                        "Gmail is asked every {} seconds. A Pub/Sub topic would make it \
                         arrive at once, and is not needed",
                        config.gmail_poll_seconds
                    ),
                ),
            }
        }
    }

    match config.push_relay_url.as_deref() {
        Some(relay) => report.good(
            "Notifications",
            format!(
                "through the relay {relay}. The text of an alert is sealed for the device \
                 it goes to; the relay cannot read it"
            ),
        ),
        None => report.note(
            "Notifications",
            format!(
                "none will be sent. Set push_relay_url = \"{PUBLISHED_RELAY}\" to have the \
                 published app told of new mail"
            ),
        ),
    }

    if config.database_url.is_none() {
        report.wrong(
            "Database",
            "database_url is not set. The server needs Postgres",
        );
    } else if !config.run_migrations {
        report.note(
            "Database",
            "run_migrations is off, so the tables are not made or brought up to date when \
             the server starts",
        );
    }

    report
}

/// The checks that reach something: the database, Google, the relay.
pub async fn check_reachable(config: &Config, report: &mut Report) {
    if let Some(url) = config.database_url.as_deref() {
        let connected = PgPoolOptions::new()
            .max_connections(1)
            .acquire_timeout(Duration::from_secs(10))
            .connect(url)
            .await;
        match connected {
            Ok(pool) => {
                match sqlx::query_scalar::<_, String>("SHOW server_version")
                    .fetch_one(&pool)
                    .await
                {
                    Ok(version) => report.good("Database", format!("reached, Postgres {version}")),
                    Err(error) => report.wrong("Database", format!("reached, but: {error}")),
                }
                pool.close().await;
            }
            Err(error) => report.wrong(
                "Database",
                format!("could not be reached with database_url: {error}"),
            ),
        }
    }

    let http = match reqwest::Client::builder()
        .timeout(Duration::from_secs(10))
        .build()
    {
        Ok(http) => http,
        Err(error) => {
            report.note("Network", format!("could not be used: {error}"));
            return;
        }
    };

    if let Some(gmail) = config.gmail.as_ref() {
        if let Some(secret) = gmail.client_secret.as_deref() {
            // A made-up sign-in code: Google refuses the code when it knows
            // the client, and refuses the client when it does not.
            let answer = http
                .post(GOOGLE_TOKEN_URL)
                .form(&[
                    ("grant_type", "authorization_code"),
                    ("code", "minus-sync-check"),
                    ("client_id", gmail.client_id.as_str()),
                    ("client_secret", secret),
                    ("redirect_uri", gmail.redirect_uri.as_str()),
                ])
                .send()
                .await;
            match answer {
                Err(error) => report.note(
                    "Google client",
                    format!("Google could not be reached to try it: {error}"),
                ),
                Ok(response) => {
                    let body: serde_json::Value = response.json().await.unwrap_or_default();
                    match google_verdict(&body) {
                        Some(true) => report.good("Google client", "Google knows it"),
                        Some(false) => report.wrong(
                            "Google client",
                            "Google does not know this client id and secret together. Copy \
                             both again from the OAuth client in Google Cloud",
                        ),
                        None => report.note(
                            "Google client",
                            format!("Google gave an answer this check does not know: {body}"),
                        ),
                    }
                }
            }
        }
    }

    if let Some(relay) = config.push_relay_url.as_deref() {
        match http.get(relay).send().await {
            Ok(response) if response.status().is_success() => report.good("Relay", "reached"),
            Ok(response) => report.wrong(
                "Relay",
                format!("{relay} answered {}", response.status().as_u16()),
            ),
            Err(error) => report.wrong("Relay", format!("{relay} could not be reached: {error}")),
        }
    }
}

/// What Google's answer to a made-up sign-in code says of the client:
/// known, unknown, or not something this understands.
fn google_verdict(body: &serde_json::Value) -> Option<bool> {
    match body.get("error").and_then(serde_json::Value::as_str) {
        Some("invalid_grant") => Some(true),
        Some("invalid_client") | Some("unauthorized_client") => Some(false),
        _ => None,
    }
}

fn random_bytes<const N: usize>() -> Result<[u8; N]> {
    let mut bytes = [0u8; N];
    SystemRandom::new()
        .fill(&mut bytes)
        .map_err(|_| anyhow::anyhow!("the system gave no random bytes"))?;
    Ok(bytes)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut out, byte| {
        let _ = write!(out, "{byte:02x}");
        out
    })
}

/// The files `init` writes, as text: the config file and the environment
/// file the compose setup reads.
pub struct Starter {
    pub config: String,
    pub environment: String,
}

/// A starting setup for a server at `domain`, with a new encryption key
/// and a new database password. `owner` is the user the server runs as, so
/// that it can read the config file: the owner of the folder written to.
pub fn starter(domain: &str, owner: Option<(u32, u32)>) -> Result<Starter> {
    let domain = domain
        .trim()
        .trim_start_matches("https://")
        .trim_end_matches('/');
    let valid = !domain.is_empty()
        && domain.contains('.')
        && domain
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-');
    if !valid {
        bail!("{domain:?} is not a domain name. Give one like mail.example.com");
    }
    let key = STANDARD.encode(random_bytes::<32>()?);
    let password = hex(&random_bytes::<24>()?);
    let pubsub_token = hex(&random_bytes::<24>()?);

    let config = format!(
        r#"# Settings of this Minus server. Keep the file private: it holds secrets.
# `minus-sync check` says whether the setup will work.

# The address the app is given.
public_base_url = "https://{domain}"

database_url = "postgres://minus:{password}@postgres:5432/minus"
run_migrations = true

# Stored mail and sign-ins are encrypted with this key. Keep a copy somewhere
# safe. Without it they cannot be read, and there is no way to get it back.
master_encryption_key = "{key}"

# The published app is told of new mail through this relay. The relay learns
# that there is news for a device, and nothing of the mail.
push_relay_url = "{PUBLISHED_RELAY}"

# The proxy in front of the server (Caddy, in this kit) writes each caller's
# address in this header, and the limits on how much one caller may ask go
# by it. Remove it if the server is reached without a proxy.
client_address_header = "X-Forwarded-For"

log_format = "json"

[gmail]
# From an OAuth client of the kind "Web application" in your own Google Cloud
# project, with https://{domain}{GOOGLE_CALLBACK_PATH}
# among its authorised redirect URIs.
oauth_client_id = ""
oauth_client_secret = ""

# How often Gmail is asked for new mail, in seconds.
poll_seconds = 60

# Optional: have Gmail announce new mail at once, through a Pub/Sub topic in
# the same project. Its push subscription delivers to
# https://{domain}/webhooks/gmail?token=<the token below>
# pubsub_topic = "projects/<project>/topics/<topic>"
# pubsub_verification_token = "{pubsub_token}"
"#
    );
    let (uid, gid) = owner.unwrap_or((10001, 10001));
    let environment = format!(
        "# Read by docker compose. Made by `minus-sync init`.\n\
         MINUS_DOMAIN={domain}\n\
         POSTGRES_PASSWORD={password}\n\
         MINUS_UID={uid}\n\
         MINUS_GID={gid}\n"
    );
    Ok(Starter {
        config,
        environment,
    })
}

/// Writes `minus.toml` and `.env` into `folder`, readable by their owner
/// alone. Nothing that is already there is written over.
pub fn init(domain: &str, folder: &Path) -> Result<Vec<PathBuf>> {
    use std::io::Write as _;
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

    let about = fs::metadata(folder)
        .with_context(|| format!("{} is not a folder that can be read", folder.display()))?;
    if !about.is_dir() {
        bail!("{} is not a folder", folder.display());
    }
    let files = starter(domain, Some((about.uid(), about.gid())))?;
    let targets = [
        (folder.join("minus.toml"), files.config),
        (folder.join(".env"), files.environment),
    ];
    for (path, _) in &targets {
        if path.exists() {
            bail!(
                "{} is already there, and it is not written over: it may hold the only copy \
                 of an encryption key",
                path.display()
            );
        }
    }
    let mut written = Vec::new();
    for (path, text) in targets {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .with_context(|| format!("write {}", path.display()))?;
        file.write_all(text.as_bytes())
            .with_context(|| format!("write {}", path.display()))?;
        written.push(path);
    }
    Ok(written)
}

#[cfg(test)]
mod tests;
