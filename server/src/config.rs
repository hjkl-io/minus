use std::collections::HashMap;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use std::env;
use std::fs;

/// Where Google sends a sign-in back to, under the server's public address.
pub const GOOGLE_CALLBACK_PATH: &str = "/oauth/google/callback";

/// The config file looked for when `MINUS_CONFIG` does not name one.
const CONFIG_FILES: [&str; 2] = ["minus.toml", "/etc/minus/minus.toml"];

/// Where settings come from. Each has one name, written in capitals in the
/// environment (`DATABASE_URL`) and in small letters in the config file
/// (`database_url`, or `url` under `[database]`: a table's name is put
/// before its keys). The environment wins over the file.
///
/// Any setting can instead name a file that holds it, by adding `_FILE` to
/// the name (`MASTER_ENCRYPTION_KEY_FILE=/run/secrets/key`), which is how
/// container secrets are given. A setting that is empty counts as unset.
#[derive(Debug, Clone, Default)]
pub struct Settings {
    env: HashMap<String, String>,
    file: HashMap<String, String>,
    /// The config file that was read, if one was.
    pub path: Option<PathBuf>,
}

impl Settings {
    /// The process environment, and the config file if there is one:
    /// the file `MINUS_CONFIG` names, else `minus.toml` here, else
    /// `/etc/minus/minus.toml`.
    pub fn load() -> Result<Self> {
        let env: HashMap<String, String> = env::vars().collect();
        let path = match env.get("MINUS_CONFIG").filter(|p| !p.trim().is_empty()) {
            Some(named) => {
                let path = PathBuf::from(named);
                if !path.is_file() {
                    bail!("MINUS_CONFIG names {named:?}, which is not a file");
                }
                Some(path)
            }
            None => CONFIG_FILES
                .iter()
                .map(Path::new)
                .find(|path| path.is_file())
                .map(Path::to_path_buf),
        };
        let file = match path.as_deref() {
            Some(path) => {
                let text = fs::read_to_string(path)
                    .with_context(|| format!("read the config file {}", path.display()))?;
                parse_config_file(&text)
                    .with_context(|| format!("in the config file {}", path.display()))?
            }
            None => HashMap::new(),
        };
        Ok(Self { env, file, path })
    }

    /// For tests and tools: an environment and a config file's text.
    pub fn from_parts(env: &[(&str, &str)], file: &str) -> Result<Self> {
        Ok(Self {
            env: env
                .iter()
                .map(|(name, value)| (name.to_string(), value.to_string()))
                .collect(),
            file: parse_config_file(file)?,
            path: None,
        })
    }

    /// A setting by its name in capitals. `None` when it is unset or empty.
    pub fn get(&self, name: &str) -> Result<Option<String>> {
        let named_file = format!("{name}_FILE");
        for source in [&self.env, &self.file] {
            if let Some(value) = source.get(name).filter(|value| !value.trim().is_empty()) {
                return Ok(Some(value.clone()));
            }
            if let Some(path) = source.get(&named_file).filter(|p| !p.trim().is_empty()) {
                let value = fs::read_to_string(path.trim())
                    .with_context(|| format!("read {path:?}, which {named_file} names"))?;
                let value = value.trim_end_matches(['\n', '\r']).to_string();
                if !value.trim().is_empty() {
                    return Ok(Some(value));
                }
            }
        }
        Ok(None)
    }
}

/// A config file as settings by name: keys in capitals, a table's name put
/// before the keys in it.
fn parse_config_file(text: &str) -> Result<HashMap<String, String>> {
    let table: toml::Table = text.parse().context("the file is not valid TOML")?;
    let mut settings = HashMap::new();
    flatten("", &table, &mut settings)?;
    Ok(settings)
}

fn flatten(prefix: &str, table: &toml::Table, into: &mut HashMap<String, String>) -> Result<()> {
    for (key, value) in table {
        let name = format!("{prefix}{}", key.to_ascii_uppercase().replace('-', "_"));
        match value {
            toml::Value::String(text) => {
                into.insert(name, text.clone());
            }
            toml::Value::Integer(number) => {
                into.insert(name, number.to_string());
            }
            toml::Value::Boolean(flag) => {
                into.insert(name, flag.to_string());
            }
            toml::Value::Table(inner) => flatten(&format!("{name}_"), inner, into)?,
            _ => bail!("{key} must be text, a whole number, true or false"),
        }
    }
    Ok(())
}

#[derive(Debug, Clone)]
pub struct GmailConfig {
    pub client_id: String,
    pub client_secret: Option<String>,
    pub redirect_uri: String,
    pub pubsub_topic: Option<String>,
    pub pubsub_verification_token: Option<String>,
}

#[derive(Debug, Clone)]
pub struct Config {
    pub port: u16,
    pub database_url: Option<String>,
    pub json_logs: bool,
    pub run_migrations: bool,
    /// Optional deployment-level dispatch grace, in seconds. `0` (default)
    /// keeps the retract window entirely client-side. Non-zero defers
    /// dispatch for up to 30s without a schema change.
    pub grace_hold_seconds: u32,
    pub master_key: Option<String>,
    pub master_key_id: String,
    pub gmail: Option<GmailConfig>,
    /// The relay that reaches the published app (`PUSH_RELAY_URL`): it
    /// carries sealed alerts to devices that can open them and a silent
    /// "there is news" to the rest. Without it no device is told of mail.
    pub push_relay_url: Option<String>,
    pub app_redirect_uri: Option<String>,
    /// The header a proxy in front of this server writes the caller's
    /// address in (`CLIENT_ADDRESS_HEADER`), such as `X-Forwarded-For`.
    /// Set it only behind a proxy: without one a caller could write the
    /// header itself and pass for anyone.
    pub client_address_header: Option<String>,
    pub public_base_url: Option<String>,
    /// Background workers are disabled in tests and can be disabled in a
    /// one-off migration job.
    pub run_workers: bool,
    pub sync_initial_message_limit: u32,
    /// How often Gmail is asked for news when it does not announce it
    /// (`GMAIL_POLL_SECONDS`, 15 to 3600; 60 unless set).
    pub gmail_poll_seconds: u64,
}

impl Config {
    /// The settings of this run: the environment, and under it the config
    /// file when there is one. See [`Settings`].
    pub fn from_env() -> Result<Self> {
        Self::from_settings(&Settings::load()?)
    }

    pub fn from_settings(s: &Settings) -> Result<Self> {
        let port = match s.get("PORT")? {
            Some(raw) => raw
                .parse::<u16>()
                .with_context(|| format!("PORT must be a valid TCP port, got {raw:?}"))?,
            None => 8080,
        };

        let database_url = s.get("DATABASE_URL")?;

        let json_logs = s
            .get("LOG_FORMAT")?
            .is_some_and(|value| value.eq_ignore_ascii_case("json"));

        let run_migrations = s
            .get("RUN_MIGRATIONS")?
            .is_some_and(|value| matches!(value.as_str(), "1" | "true" | "TRUE" | "yes"));

        let grace_hold_seconds = match s.get("GRACE_HOLD_SECONDS")? {
            Some(raw) => raw
                .parse::<u32>()
                .with_context(|| format!("GRACE_HOLD_SECONDS must be an integer, got {raw:?}"))?
                .min(30),
            None => 0,
        };

        let master_key = s.get("MASTER_ENCRYPTION_KEY")?;
        let master_key_id = s
            .get("MASTER_ENCRYPTION_KEY_ID")?
            .unwrap_or_else(|| "kek-local".to_string());

        let public_base_url = s
            .get("PUBLIC_BASE_URL")?
            .map(|url| url.trim().trim_end_matches('/').to_string());

        // The address Google sends a sign-in back to is this server's own,
        // so it follows from the public address unless it is given.
        let redirect_uri = match s.get("GOOGLE_OAUTH_REDIRECT_URI")? {
            Some(uri) => Some(uri),
            None => public_base_url
                .as_deref()
                .map(|base| format!("{base}{GOOGLE_CALLBACK_PATH}")),
        };
        let gmail = match (s.get("GMAIL_OAUTH_CLIENT_ID")?, redirect_uri) {
            (Some(client_id), Some(redirect_uri)) => Some(GmailConfig {
                client_id,
                client_secret: s.get("GMAIL_OAUTH_CLIENT_SECRET")?,
                redirect_uri,
                pubsub_topic: s.get("GMAIL_PUBSUB_TOPIC")?,
                pubsub_verification_token: s.get("GMAIL_PUBSUB_VERIFICATION_TOKEN")?,
            }),
            _ => None,
        };

        let app_redirect_uri = s.get("MINUS_APP_REDIRECT_URI")?;

        let run_workers = !s
            .get("RUN_WORKERS")?
            .is_some_and(|value| matches!(value.as_str(), "0" | "false" | "FALSE" | "no"));
        let sync_initial_message_limit = s
            .get("SYNC_INITIAL_MESSAGE_LIMIT")?
            .and_then(|value| value.parse::<u32>().ok())
            .unwrap_or(1000)
            .clamp(1, 5000);
        let gmail_poll_seconds = s
            .get("GMAIL_POLL_SECONDS")?
            .and_then(|value| value.parse::<u64>().ok())
            .unwrap_or(60)
            .clamp(15, 3600);

        Ok(Self {
            port,
            database_url,
            json_logs,
            run_migrations,
            grace_hold_seconds,
            master_key,
            master_key_id,
            gmail,
            push_relay_url: s
                .get("PUSH_RELAY_URL")?
                .map(|url| url.trim().trim_end_matches('/').to_string())
                .filter(|url| !url.is_empty()),
            app_redirect_uri,
            client_address_header: s
                .get("CLIENT_ADDRESS_HEADER")?
                .map(|name| name.trim().to_string())
                .filter(|name| !name.is_empty()),
            public_base_url,
            run_workers,
            sync_initial_message_limit,
            gmail_poll_seconds,
        })
    }

    /// How new mail is learned of: Gmail announces it when a Pub/Sub topic
    /// is set, and otherwise this server asks Gmail at an interval.
    pub fn polls_gmail(&self) -> bool {
        self.gmail
            .as_ref()
            .is_some_and(|gmail| gmail.pubsub_topic.is_none())
    }

    /// The master key is mandatory whenever Postgres is configured: without it
    /// cached bodies and tokens cannot be encrypted, and starting anyway would
    /// risk writing plaintext.
    pub fn require_master_key(&self) -> Result<&str> {
        self.master_key.as_deref().ok_or_else(|| {
            anyhow::anyhow!(
                "MASTER_ENCRYPTION_KEY is required when DATABASE_URL is set; \
                 generate one with `openssl rand -base64 32`"
            )
        })
    }
}

#[cfg(test)]
mod tests;
