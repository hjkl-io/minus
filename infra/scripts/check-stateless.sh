#!/usr/bin/env bash
# Fails if the fly.io app config gains durable local state.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fly_config="$root/server/fly.toml"

if [[ ! -f "$fly_config" ]]; then
    echo "stateless check: missing $fly_config" >&2
    exit 1
fi

python3 - "$fly_config" <<'PY'
import sys
import tomllib

path = sys.argv[1]
with open(path, "rb") as handle:
    config = tomllib.load(handle)

problems = []
if "mounts" in config:
    problems.append("fly.toml defines [mounts]; the app must hold no local volume")
if "volumes" in config:
    problems.append("fly.toml defines volumes; durable state belongs in managed Postgres")
for key in ("DATA_DIR", "LOCAL_STORAGE_PATH", "ATTACHMENT_DIR"):
    if key in config.get("env", {}):
        problems.append(f"fly.toml env {key} implies local disk truth")

if problems:
    for problem in problems:
        print(f"stateless check FAILED: {problem}", file=sys.stderr)
    sys.exit(1)

print(f"stateless check passed: {path}")
PY
