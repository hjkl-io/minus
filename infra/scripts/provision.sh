#!/usr/bin/env bash
# Idempotent provisioning wrapper for fly.io and managed Postgres.
#
# Credentials are supplied as environment variables. This script never
# prints secrets.
#
# Usage:
#   infra/scripts/provision.sh --fly
#   infra/scripts/provision.sh --postgres
#   infra/scripts/provision.sh --all
#
# FLY_APP names the app (minus-sync when unset) and FLY_ORG the fly.io
# organisation that owns it (your personal one when unset).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fly_app="${FLY_APP:-minus-sync}"
fly_org="${FLY_ORG:-personal}"
fly_region="${FLY_REGION:-fra}"
pg_app="${PG_APP:-minus-pg}"

die() {
    echo "provision: $*" >&2
    exit 1
}

require() {
    command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

provision_fly() {
    require flyctl
    if flyctl apps list --json | grep -q "\"Name\":\"${fly_app}\""; then
        echo "fly: app ${fly_app} already exists"
    else
        flyctl apps create "${fly_app}" --org "${fly_org}"
        echo "fly: created ${fly_app}"
    fi
    echo "fly: set DATABASE_URL and provider secrets with 'flyctl secrets set'"
    echo "fly: deploy from main with 'cd server && flyctl deploy --remote-only'"
}

provision_postgres() {
    require flyctl
    if flyctl mpg list --json 2>/dev/null | grep -q "\"Name\":\"${pg_app}\""; then
        echo "postgres: managed cluster ${pg_app} already exists"
    else
        flyctl mpg create --name "${pg_app}" --region "${fly_region}" --plan "${PG_PLAN:-dev-256}"
        echo "postgres: created ${pg_app}"
    fi
    echo "postgres: attach the connection string to the app as DATABASE_URL"
    echo "postgres: run migrations from server/ with 'sqlx migrate run'"
}

case "${1:---all}" in
    --fly) provision_fly ;;
    --postgres) provision_postgres ;;
    --all)
        provision_fly
        provision_postgres
        ;;
    *)
        die "unknown option: $1 (use --fly, --postgres, or --all)"
        ;;
esac
