#!/usr/bin/env bash
# *.BASE_DOMAIN için ACM sertifikası bulur ya da oluşturur, doğrulama kaydını
# Cloudflare'e yazar ve sertifika ISSUED olana kadar bekler.
#
# Neden: devopsatolyesi.com, "includeSubDomains" içeren bir HSTS başlığı
# gönderiyor. Ana siteye bir kez girmiş tarayıcılar novashop1/elk1/grafana1/
# prometheus1 adreslerini zorla HTTPS ile açar; ALB'de 443 yoksa bağlantı
# zaman aşımına düşer. Bu yüzden ALB'ye HTTPS dinleyicisi ekliyoruz.
#
# Gerekli ortam değişkenleri: AWS_REGION, BASE_DOMAIN, CLOUDFLARE_API_TOKEN,
# CLOUDFLARE_ZONE_ID. Çıktı: sertifika ARN'i stdout'a (son satır).
set -euo pipefail

DOMAIN="*.${BASE_DOMAIN}"
log() { echo "$*" >&2; }

find_cert() {
  aws acm list-certificates --region "$AWS_REGION" \
    --certificate-statuses ISSUED PENDING_VALIDATION \
    --query "CertificateSummaryList[?DomainName=='${DOMAIN}'] | sort_by(@, &Status) | [0].CertificateArn" \
    --output text
}

ARN=$(find_cert)
if [ -z "$ARN" ] || [ "$ARN" = "None" ]; then
  log "ACM sertifikası isteniyor: $DOMAIN"
  ARN=$(aws acm request-certificate --region "$AWS_REGION" \
    --domain-name "$DOMAIN" --validation-method DNS \
    --idempotency-token novashop1 \
    --query CertificateArn --output text)
fi
log "Sertifika: $ARN"

STATUS=$(aws acm describe-certificate --region "$AWS_REGION" --certificate-arn "$ARN" \
  --query Certificate.Status --output text)

if [ "$STATUS" != "ISSUED" ]; then
  # Doğrulama kaydı birkaç saniye içinde oluşur.
  for _ in $(seq 1 20); do
    REC=$(aws acm describe-certificate --region "$AWS_REGION" --certificate-arn "$ARN" \
      --query 'Certificate.DomainValidationOptions[0].ResourceRecord.[Name,Value]' --output text)
    [ -n "$REC" ] && [ "$REC" != "None" ] && break
    sleep 3
  done
  NAME=$(echo "$REC" | awk '{print $1}' | sed 's/\.$//')
  VALUE=$(echo "$REC" | awk '{print $2}' | sed 's/\.$//')
  [ -n "$NAME" ] && [ -n "$VALUE" ] || { log "Doğrulama kaydı alınamadı"; exit 1; }

  CF="https://api.cloudflare.com/client/v4/zones/$CLOUDFLARE_ZONE_ID/dns_records"
  AUTH=(-H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" -H "Content-Type: application/json")
  BODY="{\"type\":\"CNAME\",\"name\":\"$NAME\",\"content\":\"$VALUE\",\"ttl\":60,\"proxied\":false}"
  ID=$(curl -s "${AUTH[@]}" "$CF?name=$NAME" | jq -r '.result[0].id // empty')
  if [ -n "$ID" ]; then
    RESP=$(curl -s -X PUT "${AUTH[@]}" "$CF/$ID" --data "$BODY")
  else
    RESP=$(curl -s -X POST "${AUTH[@]}" "$CF" --data "$BODY")
  fi
  [ "$(echo "$RESP" | jq -r '.success')" = "true" ] \
    || { log "Cloudflare doğrulama kaydı yazılamadı: $(echo "$RESP" | jq -c '.errors')"; exit 1; }
  log "Doğrulama kaydı yazıldı: $NAME"

  log "Sertifikanın doğrulanması bekleniyor (birkaç dakika sürebilir)..."
  aws acm wait certificate-validated --region "$AWS_REGION" --certificate-arn "$ARN"
fi

log "Sertifika hazır (ISSUED)."
echo "$ARN"
