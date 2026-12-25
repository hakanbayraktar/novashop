#!/usr/bin/env bash
# NovaShop — LAB-12 İleri Terraform Doğrulama Betiği (AWS'ye bağlanmaz)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LAB_DIR="${1:-$REPO_ROOT/labs/LAB-12}"

fail() {
    echo "❌ HATA: $1" >&2
    exit 1
}

echo "=== [LAB-12] İleri Terraform Doğrulama Başlatılıyor ==="

for f in versions.tf main.tf outputs.tf starter/sg.tf starter/import.tf starter/moved.tf; do
    [ -f "$LAB_DIR/$f" ] || fail "$LAB_DIR/$f bulunamadı"
done
echo "✅ Lab dosyaları yerinde"

grep -Eq 'use_lockfile[[:space:]]*=[[:space:]]*true' "$LAB_DIR/versions.tf" || fail "S3 kilidi (use_lockfile) tanımlı değil"
grep -q 'terraform-aws-modules/vpc/aws' "$LAB_DIR/main.tf" || fail "Registry VPC modülü kullanılmıyor"
grep -Eq 'version[[:space:]]*=[[:space:]]*"~> 6\.0"' "$LAB_DIR/main.tf" || fail "Modül sürümü sabitlenmemiş"
if grep -Eq 'enable_nat_gateway[[:space:]]*=[[:space:]]*true' "$LAB_DIR/main.tf"; then
    fail "NAT Gateway açık (ücretli kaynak)"
fi
grep -q '^import {' "$LAB_DIR/starter/import.tf" || fail "import bloğu eksik"
grep -q '^moved {' "$LAB_DIR/starter/moved.tf" || fail "moved bloğu eksik"
echo "✅ Modül, remote state kilidi, import ve moved tanımları doğrulandı"

if command -v terraform >/dev/null 2>&1; then
    terraform -chdir="$LAB_DIR" fmt -check -recursive >/dev/null || fail "terraform fmt denetimi geçmedi"
    echo "✅ terraform fmt"
    if [ -d "$LAB_DIR/.terraform" ]; then
        terraform -chdir="$LAB_DIR" validate >/dev/null || fail "terraform validate geçmedi"
        echo "✅ terraform validate"
    else
        echo "ℹ️ terraform init yapılmadığı için validate atlandı"
    fi
else
    echo "ℹ️ Terraform CLI yüklü değil; yalnız dosya denetimi yapıldı"
fi

echo "=== [LAB-12] İleri Terraform Doğrulaması Başarılı ==="
