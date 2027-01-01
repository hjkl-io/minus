use std::fs;
use std::path::PathBuf;
use std::process::ExitCode;

use minus_sync::events::EventBus;
use minus_sync::graphql::build_schema;
use std::env;

const DEFAULT_PATH: &str = "../schema/schema.graphql";

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let check = args.iter().any(|arg| arg == "--check");
    let path = args
        .iter()
        .find(|arg| !arg.starts_with("--"))
        .map_or_else(|| PathBuf::from(DEFAULT_PATH), PathBuf::from);

    let schema = build_schema(EventBus::new(8));
    let sdl = schema.sdl();

    if check {
        return match fs::read_to_string(&path) {
            Ok(existing) if existing == sdl => ExitCode::SUCCESS,
            Ok(_) => {
                eprintln!(
                    "GraphQL contract drift: {} does not match the server schema. \
                     Run `cargo run --bin export-schema` and commit the result.",
                    path.display()
                );
                ExitCode::FAILURE
            }
            Err(error) => {
                eprintln!("cannot read {}: {error}", path.display());
                ExitCode::FAILURE
            }
        };
    }

    match fs::write(&path, sdl) {
        Ok(()) => {
            println!("wrote {}", path.display());
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("cannot write {}: {error}", path.display());
            ExitCode::FAILURE
        }
    }
}
