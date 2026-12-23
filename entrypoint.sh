#!/usr/bin/env bash
# Start HTTP-01 first, keep ACME retrying, then start Veilid when TLS exists.
set -euo pipefail
umask 077
log() { printf '%s [entrypoint] %s\n' "$(date -u +%FT%TZ)" "$*"; }
: "${DOMAIN:?Set DOMAIN to the public hostname}"
: "${ACME_EMAIL:?Set ACME_EMAIL to a contact address}"
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ && "$DOMAIN" == *.* && "$DOMAIN" != *..* ]] || { log 'Invalid DOMAIN'; exit 1; }
ACME_STAGING="${ACME_STAGING:-true}"
case "$ACME_STAGING" in
  true) acme_server=letsencrypt_test; default_acme_home=/data/acme-staging; default_tls=/data/tls-staging;;
  false) acme_server=letsencrypt; default_acme_home=/data/acme; default_tls=/data/tls;;
  *) log 'ACME_STAGING must be true or false'; exit 1;;
esac
ACME_SH="${ACME_SH:-/opt/acme.sh/acme.sh}"
ACME_HOME="${ACME_HOME:-$default_acme_home}"
export TLS_DIR="${TLS_DIR:-$default_tls}"
export ACME_WEBROOT="${ACME_WEBROOT:-/data/acme-webroot}"
VEILID_DIR="${VEILID_DIR:-/data/veilid}"
TEMPLATE="${TEMPLATE:-/etc/veilid/veilid-server.conf.template}"
RENEW_CHECK_SECONDS="${RENEW_CHECK_SECONDS:-43200}"
CERT_RETRY_SECONDS="${CERT_RETRY_SECONDS:-300}"
export STORAGE_LIMIT_MB="${STORAGE_LIMIT_MB:-9000}"
export ENABLE_UDP="${ENABLE_UDP:-true}"
export VEILID_LOG_LEVEL="${VEILID_LOG_LEVEL:-${LOG_LEVEL:-info}}"
# acme.sh uses LOG_LEVEL as a number, unlike Veilid.
unset LOG_LEVEL
export DOMAIN
for number in "$RENEW_CHECK_SECONDS" "$CERT_RETRY_SECONDS" "$STORAGE_LIMIT_MB"; do
  [[ "$number" =~ ^[0-9]+$ && "$number" != 0 ]] || { log 'Intervals and storage limit must be positive integers'; exit 1; }
done
case "$ENABLE_UDP" in true|false) ;; *) log 'ENABLE_UDP must be true or false'; exit 1;; esac
# The retry delay cannot be below a minute, to avoid excessive ACME requests.
(( 10#$CERT_RETRY_SECONDS >= 60 )) || { log 'CERT_RETRY_SECONDS must be at least 60'; exit 1; }
mkdir -p "$ACME_HOME" "$TLS_DIR" "$VEILID_DIR" "$ACME_WEBROOT/.well-known/acme-challenge"
VEILID_CONF="$VEILID_DIR/veilid-server.conf"
RESTART_FLAG="$(mktemp /tmp/veilid-cert-flag.XXXXXX)"
rm -f "$RESTART_FLAG"
HTTP_PID='' CERT_PID='' VEILID_PID=''

start_http() {
  socat TCP-LISTEN:80,fork,reuseaddr,max-children=32 EXEC:/usr/local/bin/http-handler.sh &
  HTTP_PID=$!
  log 'HTTP-01 and liveness listener starting on port 80'
}
valid_pair() {
  local cert="$1" key="$2" pub_cert pub_key
  [[ -s "$cert" && -s "$key" ]] || return 1
  pub_cert=$(openssl x509 -in "$cert" -noout -pubkey 2>/dev/null) || return 1
  pub_key=$(openssl pkey -in "$key" -pubout 2>/dev/null) || return 1
  [[ -n "$pub_cert" && "$pub_cert" == "$pub_key" ]]
}
issue_and_install() {
  local rc=0 changed=0
  "$ACME_SH" --home "$ACME_HOME" --issue --webroot "$ACME_WEBROOT" -d "$DOMAIN" \
    --keylength ec-256 --server "$acme_server" --accountemail "$ACME_EMAIL" || rc=$?
  if (( rc != 0 && rc != 2 )); then log "ACME issue/renew failed (exit $rc)"; return 1; fi
  rm -f "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/privkey.pem.new" "$TLS_DIR/privkey.pem.p8"
  "$ACME_SH" --home "$ACME_HOME" --install-cert -d "$DOMAIN" --ecc \
    --fullchain-file "$TLS_DIR/fullchain.pem.new" --key-file "$TLS_DIR/privkey.pem.new" \
    || { log 'ACME certificate installation failed'; return 1; }
  openssl pkcs8 -topk8 -nocrypt -in "$TLS_DIR/privkey.pem.new" -out "$TLS_DIR/privkey.pem.p8" \
    || { log 'PKCS#8 conversion failed'; return 1; }
  chmod 600 "$TLS_DIR/privkey.pem.p8" || return 1
  valid_pair "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/privkey.pem.p8" \
    || { log 'Certificate and private key do not match'; return 1; }
  if ! cmp -s "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/fullchain.pem" || \
     ! cmp -s "$TLS_DIR/privkey.pem.p8" "$TLS_DIR/privkey.pem"; then
    changed=1
    mv -f "$TLS_DIR/privkey.pem.p8" "$TLS_DIR/privkey.pem" || return 1
    mv -f "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/fullchain.pem" || return 1
    log "Installed certificate and PKCS#8 key for $DOMAIN"
  fi
  rm -f "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/privkey.pem.new" "$TLS_DIR/privkey.pem.p8"
  if (( changed )); then touch "$RESTART_FLAG" || return 1; fi
  return 0
}
cert_loop() {
  while true; do
    if issue_and_install; then sleep "$RENEW_CHECK_SECONDS"; else
      log "Retrying certificate in ${CERT_RETRY_SECONDS}s"
      sleep "$CERT_RETRY_SECONDS"
    fi
  done
}
start_veilid() {
  envsubst '$DOMAIN $TLS_DIR $STORAGE_LIMIT_MB $ENABLE_UDP $VEILID_LOG_LEVEL' < "$TEMPLATE" > "$VEILID_CONF.tmp"
  chmod 600 "$VEILID_CONF.tmp"
  mv "$VEILID_CONF.tmp" "$VEILID_CONF"
  log 'Starting veilid-server'
  veilid-server --config-file "$VEILID_CONF" &
  VEILID_PID=$!
}
stop_veilid() {
  if [[ -n "$VEILID_PID" ]] && kill -0 "$VEILID_PID" 2>/dev/null; then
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
  rm -f "$RESTART_FLAG"
}
trap cleanup EXIT
trap 'exit 0' TERM INT

start_http
cert_loop & CERT_PID=$!
log 'Certificate loop started'
# WSS requires a cert. Keep HTTP alive so initial HTTP-01 can pass.
until valid_pair "$TLS_DIR/fullchain.pem" "$TLS_DIR/privkey.pem"; do
  kill -0 "$HTTP_PID" 2>/dev/null || { log 'HTTP listener failed'; exit 1; }
  kill -0 "$CERT_PID" 2>/dev/null || { log 'Certificate worker failed'; exit 1; }
  log 'Waiting for a certificate before starting Veilid'
  sleep 10 & wait $! || true
done
rm -f "$RESTART_FLAG"
start_veilid
while true; do
  sleep 10 & wait $! || true
  if ! kill -0 "$VEILID_PID" 2>/dev/null; then
    rc=0; wait "$VEILID_PID" || rc=$?
    log "veilid-server exited with code $rc"
    (( rc != 0 )) || rc=1
    exit "$rc"
  fi
  kill -0 "$HTTP_PID" 2>/dev/null || { log 'HTTP listener failed'; exit 1; }
  kill -0 "$CERT_PID" 2>/dev/null || { log 'Certificate worker failed'; exit 1; }
  if [[ -f "$RESTART_FLAG" ]]; then
    rm -f "$RESTART_FLAG"
    log 'Certificate changed; restarting Veilid'
    stop_veilid
    start_veilid
  fi
done
