use super::*;
use std::env;
use std::fs;

fn checked(file: &str) -> Report {
    let settings = Settings::from_parts(&[], file).expect("settings");
    let config = Config::from_settings(&settings).expect("config");
    check_settings(&settings, &config)
}

fn said(report: &Report, about: &str, level: Level) -> bool {
    report
        .findings
        .iter()
        .any(|finding| finding.about == about && finding.level == level)
}

#[test]
fn a_new_setup_lacks_only_the_google_client() {
    let files = starter("https://mail.example.com/", Some((501, 20))).expect("starter");
    let report = checked(&files.config);
    let wrong: Vec<_> = report
        .findings
        .iter()
        .filter(|finding| finding.level == Level::Wrong)
        .map(|finding| finding.about)
        .collect();
    assert_eq!(wrong, ["Google sign-in"]);
    assert!(said(&report, "Encryption key", Level::Good));
    assert!(said(&report, "Public address", Level::Good));
    assert!(said(&report, "Notifications", Level::Good));
    assert!(
        files
            .environment
            .contains("MINUS_DOMAIN=mail.example.com\n")
    );
    assert!(files.environment.contains("MINUS_UID=501\n"));
}

#[test]
fn with_the_google_client_filled_in_the_setup_is_ready() {
    let files = starter("mail.example.com", None).expect("starter");
    let config = files
        .config
        .replace("oauth_client_id = \"\"", "oauth_client_id = \"id\"")
        .replace("oauth_client_secret = \"\"", "oauth_client_secret = \"s\"");
    let report = checked(&config);
    assert!(report.passed(), "{}", report.render());
    // No topic: Gmail is asked, and that is a way that works.
    assert!(said(&report, "New mail", Level::Good));
}

#[test]
fn two_setups_do_not_share_a_key() {
    let one = starter("mail.example.com", None).expect("starter").config;
    let two = starter("mail.example.com", None).expect("starter").config;
    assert_ne!(one, two);
}

#[test]
fn a_name_that_is_not_a_domain_is_refused() {
    assert!(starter("localhost", None).is_err());
    assert!(starter("mail.example.com/path", None).is_err());
    assert!(starter("", None).is_err());
}

#[test]
fn what_is_wrong_is_said() {
    let report = checked(
        r#"
            public_base_url = "http://mail.example.com"
            master_encryption_key = "short"
            [gmail]
            oauth_client_id = "id"
            oauth_client_secret = "s"
            pubsub_topic = "projects/p/topics/t"
            "#,
    );
    assert!(!report.passed());
    assert!(said(&report, "Public address", Level::Wrong));
    assert!(said(&report, "Encryption key", Level::Wrong));
    assert!(said(&report, "New mail", Level::Wrong));
    assert!(said(&report, "Database", Level::Wrong));
    assert!(said(&report, "Notifications", Level::Note));
    assert!(report.render().contains("4 things have to be put right"));
}

#[test]
fn a_redirect_elsewhere_is_wrong() {
    let report = checked(
        r#"
            public_base_url = "https://mail.example.com"
            google_oauth_redirect_uri = "https://other.example.com/oauth/google/callback"
            [gmail]
            oauth_client_id = "id"
            oauth_client_secret = "s"
            "#,
    );
    assert!(said(&report, "Google sign-in", Level::Wrong));
}

#[test]
fn googles_answer_tells_a_known_client_from_an_unknown_one() {
    use serde_json::json;
    assert_eq!(
        google_verdict(&json!({"error": "invalid_grant"})),
        Some(true)
    );
    assert_eq!(
        google_verdict(&json!({"error": "invalid_client"})),
        Some(false)
    );
    assert_eq!(google_verdict(&json!({"error": "server_error"})), None);
}

#[test]
fn init_writes_private_files_and_never_over_one() {
    use std::os::unix::fs::PermissionsExt;
    let folder = env::temp_dir().join(format!("minus-init-{}", uuid::Uuid::new_v4()));
    fs::create_dir(&folder).expect("folder");
    let written = init("mail.example.com", &folder).expect("init");
    assert_eq!(written.len(), 2);
    for path in &written {
        let mode = fs::metadata(path).expect("file").permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
    }
    assert!(init("mail.example.com", &folder).is_err());
    fs::remove_dir_all(&folder).ok();
}
