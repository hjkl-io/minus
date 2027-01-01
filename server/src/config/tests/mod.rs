use super::*;
use std::env;
use std::fs;

#[test]
fn the_environment_wins_over_the_file() {
    let settings = Settings::from_parts(
        &[("PORT", "9000")],
        "port = 7000\ndatabase_url = \"postgres://file/db\"\n",
    )
    .unwrap();
    let config = Config::from_settings(&settings).unwrap();
    assert_eq!(config.port, 9000);
    assert_eq!(config.database_url.as_deref(), Some("postgres://file/db"));
}

#[test]
fn a_table_names_the_settings_in_it() {
    let settings = Settings::from_parts(
        &[],
        r#"
            public_base_url = "https://mail.example.com/"
            run_migrations = true

            [gmail]
            oauth_client_id = "client"
            oauth_client_secret = "secret"
            poll_seconds = 5
            "#,
    )
    .unwrap();
    let config = Config::from_settings(&settings).unwrap();
    let gmail = config.gmail.clone().expect("gmail");
    assert_eq!(gmail.client_id, "client");
    assert_eq!(gmail.client_secret.as_deref(), Some("secret"));
    // The sign-in comes back to the server's own address.
    assert_eq!(
        gmail.redirect_uri,
        "https://mail.example.com/oauth/google/callback"
    );
    assert!(config.run_migrations);
    // No topic: the server asks Gmail itself, no oftener than allowed.
    assert!(config.polls_gmail());
    assert_eq!(config.gmail_poll_seconds, 15);
}

#[test]
fn an_empty_setting_is_unset() {
    let settings = Settings::from_parts(
        &[("DATABASE_URL", " ")],
        "[gmail]\noauth_client_id = \"\"\n",
    )
    .unwrap();
    let config = Config::from_settings(&settings).unwrap();
    assert!(config.database_url.is_none());
    assert!(config.gmail.is_none());
    assert!(!config.polls_gmail());
}

#[test]
fn a_setting_can_name_the_file_that_holds_it() {
    let path = env::temp_dir().join(format!("minus-key-{}", uuid::Uuid::new_v4()));
    fs::write(&path, "from-a-file\n").unwrap();
    let named = path.to_string_lossy().to_string();
    let settings =
        Settings::from_parts(&[("MASTER_ENCRYPTION_KEY_FILE", named.as_str())], "").unwrap();
    let config = Config::from_settings(&settings).unwrap();
    fs::remove_file(&path).ok();
    assert_eq!(config.master_key.as_deref(), Some("from-a-file"));
}

#[test]
fn a_topic_means_gmail_announces() {
    let settings = Settings::from_parts(
        &[
            ("GMAIL_OAUTH_CLIENT_ID", "client"),
            ("GOOGLE_OAUTH_REDIRECT_URI", "https://a.example/cb"),
            ("GMAIL_PUBSUB_TOPIC", "projects/p/topics/t"),
        ],
        "",
    )
    .unwrap();
    let config = Config::from_settings(&settings).unwrap();
    assert!(!config.polls_gmail());
    assert_eq!(config.gmail.unwrap().redirect_uri, "https://a.example/cb");
}

#[test]
fn a_list_is_not_a_setting() {
    assert!(Settings::from_parts(&[], "port = [1, 2]").is_err());
}
