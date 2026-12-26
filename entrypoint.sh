#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

log() { printf '%s [entrypoint] %s\n' "$(date -u +%FT%TZ)" "$*"; }
: "${DOMAIN:?Set DOMAIN to the public hostname}"
: "${ACME_EMAIL:?Set ACME_EMAIL to a contact address}"
[[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,63}$ && "$DOMAIN" != *..* ]] \
  || { log 'Invalid DOMAIN: use a public DNS hostname'; exit 1; }

ACME_STAGING="${ACME_STAGING:-true}"
case "$ACME_STAGING" in
  true) ACME_HOME="${ACME_HOME:-/data/certbot-staging}"; TLS_DIR="${TLS_DIR:-/data/tls-staging}"; STAGING_ARGS=(--staging) ;;
  false) ACME_HOME="${ACME_HOME:-/data/certbot}"; TLS_DIR="${TLS_DIR:-/data/tls}"; STAGING_ARGS=() ;;
  *) log 'ACME_STAGING must be true or false'; exit 1 ;;
esac
ACME_WEBROOT="${ACME_WEBROOT:-/data/acme-webroot}"
VEILID_DIR="${VEILID_DIR:-/data/veilid}"
TEMPLATE="${TEMPLATE:-/etc/veilid/veilid-server.conf.template}"
CERTBOT_BIN="${CERTBOT_BIN:-/usr/bin/certbot}"
RENEW_CHECK_SECONDS="${RENEW_CHECK_SECONDS:-43200}"
CERT_RETRY_SECONDS="${CERT_RETRY_SECONDS:-300}"
STORAGE_LIMIT_MB="${STORAGE_LIMIT_MB:-9000}"
ENABLE_UDP="${ENABLE_UDP:-true}"
VEILID_LOG_LEVEL="${VEILID_LOG_LEVEL:-info}"
export DOMAIN TLS_DIR ACME_WEBROOT STORAGE_LIMIT_MB ENABLE_UDP VEILID_LOG_LEVEL
unset LOG_LEVEL || true

for number in "$RENEW_CHECK_SECONDS" "$CERT_RETRY_SECONDS" "$STORAGE_LIMIT_MB"; do
  case "$number" in
    ''|*[!0123456789]*) log 'Intervals and storage limit must be positive integers'; exit 1 ;;
  esac
  (( 10#$number > 0 )) || { log 'Intervals and storage limit must be positive integers'; exit 1; }
done
case "$ENABLE_UDP" in true|false) ;; *) log 'ENABLE_UDP must be true or false'; exit 1 ;; esac
(( 10#$CERT_RETRY_SECONDS >= 60 )) || { log 'CERT_RETRY_SECONDS must be at least 60'; exit 1; }

mkdir -p "$ACME_HOME/config" "$ACME_HOME/work" "$ACME_HOME/logs" \
  "$TLS_DIR" "$VEILID_DIR" "$ACME_WEBROOT/.well-known/acme-challenge"
VEILID_CONF="$VEILID_DIR/veilid-server.conf"
READY_FILE="${READY_FILE:-/tmp/veilid-ready}"
export READY_FILE
RESTART_FLAG="$(mktemp /tmp/veilid-cert-flag.XXXXXX)"
rm -f "$RESTART_FLAG" "$READY_FILE"
HTTP_PID='' CERT_PID='' VEILID_PID=''

start_http() {
  socat TCP-LISTEN:8080,fork,reuseaddr,max-children=32 EXEC:/usr/local/bin/http-handler.sh &
  HTTP_PID=$!
  sleep 1
  kill -0 "$HTTP_PID" 2>/dev/null || { log 'HTTP listener failed to start'; return 1; }
  log 'HTTP-01 and health listener active on container port 8080'
}

valid_pair() {
  local cert="$1" key="$2" pub_cert pub_key
  [[ -s "$cert" && -s "$key" ]] || return 1
  pub_cert=$(openssl x509 -in "$cert" -noout -pubkey 2>/dev/null) || return 1
  pub_key=$(openssl pkey -in "$key" -pubout 2>/dev/null) || return 1
  [[ -n "$pub_cert" && "$pub_cert" == "$pub_key" ]]
}

install_certificate() {
  local source="$ACME_HOME/config/live/$DOMAIN" cert="$TLS_DIR/fullchain.pem" key="$TLS_DIR/privkey.pem"
  local changed=0
  [[ -s "$source/fullchain.pem" && -s "$source/privkey.pem" ]] || return 1
  cp -L "$source/fullchain.pem" "$cert.new"
  openssl pkcs8 -topk8 -nocrypt -in "$source/privkey.pem" -out "$key.new"
  chmod 600 "$key.new"
  valid_pair "$cert.new" "$key.new" || { log 'Certificate and private key do not match'; rm -f "$cert.new" "$key.new"; return 1; }
  if ! cmp -s "$cert.new" "$cert" || ! cmp -s "$key.new" "$key"; then
    changed=1
    mv -f "$key.new" "$key"
    mv -f "$cert.new" "$cert"
    log "Installed TLS certificate for $DOMAIN"
  else
    rm -f "$cert.new" "$key.new"
  fi
  if (( changed )); then touch "$RESTART_FLAG"; fi
}

request_certificate() {
  "$CERTBOT_BIN" --config-dir "$ACME_HOME/config" --work-dir "$ACME_HOME/work" \
    --logs-dir "$ACME_HOME/logs" certonly --non-interactive --agree-tos \
    --email "$ACME_EMAIL" --webroot --webroot-path "$ACME_WEBROOT" \
    --cert-name "$DOMAIN" --key-type ecdsa --elliptic-curve secp256r1 \
    -d "$DOMAIN" "${STAGING_ARGS[@]}"
}

cert_loop() {
  while true; do
    local rc=0
    if [[ -s "$ACME_HOME/config/live/$DOMAIN/fullchain.pem" ]]; then
      "$CERTBOT_BIN" --config-dir "$ACME_HOME/config" --work-dir "$ACME_HOME/work" \
        --logs-dir "$ACME_HOME/logs" renew --non-interactive || rc=$?
    else
      request_certificate || rc=$?
    fi
    if (( rc == 0 )); then
      install_certificate || rc=$?
    fi
    if (( rc == 0 )); then
      sleep "$RENEW_CHECK_SECONDS"
    else
      log "Certificate request/renewal failed (exit $rc); retrying in ${CERT_RETRY_SECONDS}s"
      sleep "$CERT_RETRY_SECONDS"
    fi
  done
}

start_veilid() {
  envsubst '$DOMAIN $TLS_DIR $STORAGE_LIMIT_MB $ENABLE_UDP $VEILID_LOG_LEVEL' \
    < "$TEMPLATE" > "$VEILID_CONF.tmp"
  chmod 600 "$VEILID_CONF.tmp"
  mv "$VEILID_CONF.tmp" "$VEILID_CONF"
  log 'Starting veilid-server'
  veilid-server --config-file "$VEILID_CONF" &
  VEILID_PID=$!
  touch "$READY_FILE"
}

stop_veilid() {
  if [[ -n "$VEILID_PID" ]] && kill -0 "$VEILID_PID" 2>/dev/null; then
    rm -f "$READY_FILE"
    kill -TERM "$VEILID_PID" 2>/dev/null || true
    wait "$VEILID_PID" 2>/dev/null || true
  fi
  VEILID_PID=''
}

cleanup() {
  trap - TERM INT EXIT
  stop_veilid
  [[ -z "$CERT_PID" ]] || kill "$CERT_PID" 2>/dev/null || true
  [[ -z "$HTTP_PID" ]] || kill "$HTTP_PID" 2>/dev/null || true
  rm -f "$READY_FILE" "$RESTART_FLAG"
}
trap cleanup EXIT
trap 'exit 0' TERM INT

start_http
cert_loop & CERT_PID=$!
log 'Certificate renewal worker started'
until valid_pair "$TLS_DIR/fullchain.pem" "$TLS_DIR/privkey.pem"; do
  kill -0 "$HTTP_PID" 2>/dev/null || { log 'HTTP listener exited'; exit 1; }
  kill -0 "$CERT_PID" 2>/dev/null || { log 'Certificate worker exited'; exit 1; }
  log 'Waiting for a certificate before starting Veilid'
  sleep 10 & wait $! || true
done
start_veilid

while true; do
  sleep 5 & wait $! || true
  if ! kill -0 "$VEILID_PID" 2>/dev/null; then
    rc=0; wait "$VEILID_PID" || rc=$?
    log "veilid-server exited with code $rc"
    (( rc != 0 )) || rc=1
    exit "$rc"
  fi
  kill -0 "$HTTP_PID" 2>/dev/null || { log 'HTTP listener exited'; exit 1; }
  kill -0 "$CERT_PID" 2>/dev/null || { log 'Certificate worker exited'; exit 1; }
  if [[ -f "$RESTART_FLAG" ]]; then
    rm -f "$RESTART_FLAG"
    log 'Certificate changed; restarting Veilid'
    stop_veilid
    start_veilid
  fi
done
