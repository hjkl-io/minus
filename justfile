set shell := ["bash", "-euo", "pipefail", "-c"]

# The recipes are the contract for checks: what CI runs, run the same way
# here. Rust recipes need the tools of `nix develop`; Swift recipes need
# Docker, because the logic packages are tested on Linux.

default:
    @just --list

# Compiling the screens and the app bundle is left out: only a Mac can.
# Everything CI checks that this machine can.
ci: ci-rust ci-swift

# The server. Run it when a change touches server/ or schema/.
ci-rust: source-check fmt-check lint test-rust schema-check

# The apps' logic. Run it when a change touches core/, ios/, swift/ or schema/.
ci-swift: source-check test-swift

# File length and inline tests: the rules no linter here checks.
source-check:
    python3 scripts/source-check

# Format the server.
fmt:
    cd server && cargo fmt --all

fmt-check:
    cd server && cargo fmt --all -- --check

# The licences of the server's dependencies, which its image carries. Run
# it when Cargo.lock changes; it fails on a licence about.toml does not name.
notices:
    cd server && nix shell nixpkgs#cargo-about -c cargo about generate -c about.toml about.hbs -o THIRD-PARTY-NOTICES.md

# Clippy with warnings as errors.
lint:
    cd server && cargo clippy --all-targets --all-features -- -D warnings

# With TEST_DATABASE_URL set it uses that database; without, it starts a
# Postgres in Docker and removes it afterwards.
# The server's tests, against Postgres.
test-rust:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -z "${TEST_DATABASE_URL:-}" ]; then
      name="minus-test-pg-$$"
      docker run -d --rm --name "$name" -e POSTGRES_PASSWORD=test \
        -p 127.0.0.1::5432 postgres:17 >/dev/null
      trap 'docker stop "$name" >/dev/null' EXIT
      port="$(docker port "$name" 5432/tcp | head -1 | sed 's/.*://')"
      for _ in $(seq 1 60); do
        docker exec "$name" pg_isready -q -U postgres && break
        sleep 0.5
      done
      export TEST_DATABASE_URL="postgres://postgres:test@127.0.0.1:${port}/postgres"
      export TEST_KILL9_DATABASE_URL="${TEST_DATABASE_URL}?options=-csearch_path%3Dminus_kill9"
    fi
    cd server && cargo test --all-targets

# The GraphQL contract is frozen: the server must still export schema/schema.graphql.
schema-check:
    cd server && cargo run -q --bin export-schema -- --check ../schema/schema.graphql

# As CI's swift-core job runs them. A parse finds a mistyped brace and no
# more: the screens are compiled only on a Mac.
# The shared core and the apps' logic on Linux, and a parse of the screens.
test-swift:
    #!/usr/bin/env bash
    set -euo pipefail
    # The sources are mounted read-only and built in a copy inside the
    # container, so nothing it writes is left here, owned by root.
    docker run --rm -v "$PWD:/repo:ro" swift:6.0 bash -euo pipefail -c '
      apt-get update >/dev/null
      apt-get install -y --no-install-recommends libsqlite3-dev python3 rsync >/dev/null
      mkdir /src
      rsync -a --exclude .build /repo/core /repo/ios /repo/swift /repo/schema /src/
      cd /src/core
      python3 scripts/generate-graphql-types.py --check
      python3 scripts/validate-graphql-operations.py
      swift build && swift test
      cd /src/ios
      swift build --target MinusEmailIOS && swift test
      cd /src/ios/Sources/MinusEmailIOSUI
      find . -name "*.swift" -print0 | xargs -0 swiftc -parse
    '
