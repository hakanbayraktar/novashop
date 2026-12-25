#!/usr/bin/env bash
# NovaShop — AWS 3-Tier Acil Geri Alma (Rollback) Betiği
set -euo pipefail

TARGET_TAG="${1:-v0.1.0}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "=== [NovaShop 3-Tier] ACİL ROLLBACK BAŞLATILIYOR ==="
echo "ℹ️ Geri dönülecek kararlı sürüm: ${TARGET_TAG}"

cd "$REPO_ROOT"

if ! docker image inspect "novashop-ui:${TARGET_TAG}" >/dev/null 2>&1; then
    echo "❌ HATA: novashop-ui:${TARGET_TAG} imajı bu sunucuda yok; rollback yapılamadı." >&2
    exit 1
fi

echo "1. Kararlı sürüme dönülüyor..."
NOVASHOP_UI_TAG="$TARGET_TAG" bash "$SCRIPT_DIR/compose-3tier.sh" deploy
echo "$TARGET_TAG" > .prev_ui_tag
echo "✅ Rollback tamamlandı: Stabil sürüm ($TARGET_TAG) devreye alındı."

echo "=== [NovaShop 3-Tier] Rollback Süreci Başarıyla Sonuçlandı ==="
