use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use anyhow::Result;
use minus_sync::app::build_app;
use minus_sync::backend::Backend;
use minus_sync::config::{Config, Settings};
use minus_sync::events::EventBus;
use minus_sync::queue::QueueWorker;
use minus_sync::selfhost;
use minus_sync::sync::{SyncService, SyncWorker};
use sqlx::postgres::PgPoolOptions;
use std::env;
use std::path::PathBuf;
use std::process;
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;

const USAGE: &str = "\
minus-sync                         run the server
minus-sync check [--offline]       say whether the setup will work
minus-sync init --domain NAME [--out FOLDER]
                                     write a starting minus.toml and .env
minus-sync --version

Settings come from the environment and from a config file: the one
MINUS_CONFIG names, else ./minus.toml, else /etc/minus/minus.toml.";

#[tokio::main]
async fn main() -> Result<()> {
    let arguments: Vec<String> = env::args().skip(1).collect();
    match arguments.first().map(String::as_str) {
        None | Some("serve") => serve().await,
        Some("check") => check(&arguments[1..]).await,
        Some("init") => init(&arguments[1..]),
        Some("--version" | "-V" | "version") => {
            println!("minus-sync {}", env!("CARGO_PKG_VERSION"));
            Ok(())
        }
        Some("--help" | "-h" | "help") => {
            println!("{USAGE}");
            Ok(())
        }
        Some(other) => {
            eprintln!("minus-sync does not know {other:?}.\n\n{USAGE}");
            process::exit(2);
        }
    }
}

/// Says what is right and wrong with the setup, and ends with a failure
/// when the server would not work.
async fn check(arguments: &[String]) -> Result<()> {
    let offline = match arguments {
        [] => false,
        [only] if only == "--offline" => true,
        _ => {
            eprintln!("{USAGE}");
            process::exit(2);
        }
    };
    let settings = Settings::load()?;
    let config = Config::from_settings(&settings)?;
    let mut report = selfhost::check_settings(&settings, &config);
    if !offline {
        selfhost::check_reachable(&config, &mut report).await;
    }
    print!("{}", report.render());
    if !report.passed() {
        process::exit(1);
    }
    Ok(())
}

fn init(arguments: &[String]) -> Result<()> {
    let mut domain = None;
    let mut folder = PathBuf::from(".");
    let mut rest = arguments.iter();
    while let Some(argument) = rest.next() {
        match (argument.as_str(), rest.next()) {
            ("--domain", Some(value)) => domain = Some(value.clone()),
            ("--out", Some(value)) => folder = value.into(),
            _ => {
                eprintln!("{USAGE}");
                process::exit(2);
            }
        }
    }
    let Some(domain) = domain else {
        eprintln!("init needs the server's domain name.\n\n{USAGE}");
        process::exit(2);
    };
    for path in selfhost::init(&domain, &folder)? {
        println!("wrote {}", path.display());
    }
    println!(
        "\nNext: put your Google OAuth client's id and secret in minus.toml, then run \
         `minus-sync check`."
    );
    Ok(())
}

async fn serve() -> Result<()> {
    let config = Config::from_env()?;
    init_tracing(config.json_logs);
    let config = Arc::new(config);

    let pool = match config.database_url.as_deref() {
        Some(url) => match PgPoolOptions::new()
            .max_connections(10)
            // A paused Fly Developer-plan cluster takes up to 25s to wake, and
            // startup migrations need it.
            .acquire_timeout(Duration::from_secs(30))
            .connect_lazy(url)
        {
            Ok(pool) => {
                if config.run_migrations {
                    sqlx::migrate!("./migrations").run(&pool).await?;
                    tracing::info!("database migrations applied");
                }
                Some(pool)
            }
            Err(error) => {
                tracing::error!(%error, "invalid DATABASE_URL; starting without Postgres");
                None
            }
        },
        None => {
            tracing::warn!("DATABASE_URL is unset; serving stub resolvers without Postgres");
            None
        }
    };

    let backend = match pool.as_ref() {
        Some(pool) => Some(Backend::new(pool.clone(), config.clone())?),
        None => None,
    };
    let bus = backend
        .as_ref()
        .map(|backend| backend.bus.clone())
        .unwrap_or_else(|| EventBus::new(1024));

    // Cross-replica subscription fan-out is independent of background workers:
    // every replica serving GraphQL subscriptions must relay Postgres events.
    if let Some(backend) = backend.as_ref() {
        match backend.bus.start_listener().await {
            Ok(()) => tracing::info!("postgres event fan-out listener started"),
            Err(error) => {
                tracing::error!(%error, "postgres event fan-out listener failed to start")
            }
        }
    }

    if config.run_workers {
        if let Some(backend) = backend.as_ref() {
            let worker_id = format!(
                "{}:{}",
                env::var("FLY_MACHINE_ID").unwrap_or_else(|_| "local".to_string()),
                uuid::Uuid::new_v4()
            );
            let queue_worker = QueueWorker::new(backend.clone(), worker_id);
            tokio::spawn(queue_worker.run());
            tracing::info!("outbound queue worker started");

            if backend.gmail.is_some() {
                let sync = Arc::new(SyncService::new(backend.clone()));
                tokio::spawn(SyncWorker::new(sync).run());
                tracing::info!("gmail watch re-arm worker started");
            }
        }
    }

    let app = build_app(pool, bus, config.grace_hold_seconds, backend);
    let address = SocketAddr::from(([0, 0, 0, 0], config.port));
    let listener = TcpListener::bind(address).await?;

    tracing::info!(
        %address,
        grace_hold_seconds = config.grace_hold_seconds,
        "minus-sync listening"
    );
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await?;
    Ok(())
}

fn init_tracing(json_logs: bool) {
    let filter = EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| EnvFilter::new("info,minus_sync=debug"));
    let builder = tracing_subscriber::fmt().with_env_filter(filter);

    if json_logs {
        builder.json().init();
    } else {
        builder.init();
    }
}
