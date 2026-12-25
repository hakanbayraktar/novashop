#!/usr/bin/env bash
# NovaShop 3-Tier Compose Helper
# Enforces the 3tier.secure.yml hardening overlay.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

action="${1:-config}"
shift || true

# DB_PASSWORD sırayla şu dosyadan okunur: $NOVASHOP_ENV_FILE, .env, deploy/compose/.env
ENV_FILE="${NOVASHOP_ENV_FILE:-.env}"
if [[ -z "${NOVASHOP_ENV_FILE:-}" && ! -f "$ENV_FILE" && -f deploy/compose/.env ]]; then
  ENV_FILE="deploy/compose/.env"
fi

compose_args=(
  -p novashop-3tier
  -f deploy/compose/3tier.base.yml
  -f deploy/compose/3tier.secure.yml
)
if [[ -r "$ENV_FILE" ]]; then
  compose_args=(--env-file "$ENV_FILE" "${compose_args[@]}")
fi

require_password() {
  local value="${DB_PASSWORD:-}"
  if [[ -z "$value" && -r "$ENV_FILE" ]]; then
    value="$(grep -E '^DB_PASSWORD=' "$ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
  fi
  value="${value#[\"\']}"
  value="${value%[\"\']}"
  case "$value" in
    ''|'<'*'>'|CHANGE_ME|changeme|example|password|REPLACE_WITH_SECRETS_MANAGER_GENERATED_PASSWORD)
      printf 'DB_PASSWORD tanımlı değil. Depo kökünde .env dosyasına DB_PASSWORD=<parolanız> yazın (örnek: cp config/project.env.example .env).\n' >&2
      exit 2
      ;;
  esac
}

case "$action" in
  config)
    require_password
    # --quiet: çözülmüş ortam değişkenleri (parola) ekrana basılmaz
    docker compose "${compose_args[@]}" config --quiet
    echo "Compose yapılandırması geçerli."
    ;;
  up)
    require_password
    docker compose "${compose_args[@]}" up --build --detach --wait "$@"
    ;;
  deploy)
    # up ile aynıdır, ancak var olan imajı yeniden derlemez
    require_password
    docker compose "${compose_args[@]}" up --detach --wait --remove-orphans "$@"
    ;;
  down)
    docker compose "${compose_args[@]}" down "$@"
    ;;
  *)
    printf 'Usage: %s [config|up|deploy|down] [docker compose options]\n' "$0" >&2
    exit 2
    ;;
esac
