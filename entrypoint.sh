#!/usr/bin/env bash
# Entrypoint for the Veilid node container.
#
# Startup order is chosen so that nothing waits on Let's Encrypt:
#   1. Start a port 80 listener. It serves /healthz and ACME challenge files from a webroot.
#   2. Render the Veilid config and start veilid-server.
#   3. In the background, issue and renew the certificate (HTTP-01 via the webroot).
#      Failures are retried. They never stop the container.
# The container exits only if veilid-server exits, so the platform can restart it.
set -euo pipefail

log() { printf '%s [entrypoint] %s\n' "$(date -u +%FT%TZ)" "$*"; }

: "${DOMAIN:?DOMAIN is required}"
: "${ACME_EMAIL:?ACME_EMAIL is required}"

# acme.sh also reads LOG_LEVEL as its own verbosity number. Move the value to
# VEILID_LOG_LEVEL and unset LOG_LEVEL so acme.sh never sees it.
export VEILID_LOG_LEVEL="${VEILID_LOG_LEVEL:-${LOG_LEVEL:-info}}"
unset LOG_LEVEL

ACME_SH="${ACME_SH:-/opt/acme.sh/acme.sh}"
ACME_HOME="${ACME_HOME:-/data/acme}"
ACME_WEBROOT="${ACME_WEBROOT:-/data/acme-webroot}"
TLS_DIR="${TLS_DIR:-/data/tls}"
VEILID_DIR="${VEILID_DIR:-/data/veilid}"
VEILID_CONF="$VEILID_DIR/veilid-server.conf"
TEMPLATE="${TEMPLATE:-/etc/veilid/veilid-server.conf.template}"
ACME_STAGING="${ACME_STAGING:-false}"
RENEW_CHECK_SECONDS="${RENEW_CHECK_SECONDS:-43200}"
CERT_RETRY_SECONDS="${CERT_RETRY_SECONDS:-300}"
RESTART_FLAG="$TLS_DIR/.restart-needed"

export DOMAIN
export PORT_PEER="${PORT_PEER:-5150}"
export PORT_WS="${PORT_WS:-5150}"
export ENABLE_UDP="${ENABLE_UDP:-true}"
export INSECURE_PROTECTED_STORE="${INSECURE_PROTECTED_STORE:-false}"

VEILID_PID=""
HTTP_PID=""
CERT_PID=""

acme_server() {
  if [[ "$ACME_STAGING" == "true" ]]; then echo "letsencrypt_test"; else echo "letsencrypt"; fi
}

# ---- port 80 listener -------------------------------------------------------

start_http() {
  socat TCP-LISTEN:80,fork,reuseaddr EXEC:/usr/local/bin/http-handler.sh &
  HTTP_PID=$!
  log "port 80 listener started (pid $HTTP_PID): /healthz and ACME webroot"
}

# ---- certificate (runs in the background) -----------------------------------

# Issues or renews the certificate and installs it into $TLS_DIR.
# Returns 0 on success (issued, or not yet due), 1 on failure.
# Sets CERT_CHANGED=1 when the installed files changed.
CERT_CHANGED=0
issue_and_install() {
  mkdir -p "$ACME_HOME" "$TLS_DIR" "$ACME_WEBROOT/.well-known/acme-challenge"
  CERT_CHANGED=0
  local rc=0

  # acme.sh exit codes: 0 = issued, 2 = not yet due for renewal (both are fine).
  "$ACME_SH" --home "$ACME_HOME" --issue --webroot "$ACME_WEBROOT" -d "$DOMAIN" \
    --keylength ec-256 --server "$(acme_server)" --accountemail "$ACME_EMAIL" || rc=$?
  if (( rc != 0 && rc != 2 )); then
    log "certificate issuance failed (acme.sh exit code $rc)"
    return 1
  fi

  "$ACME_SH" --home "$ACME_HOME" --install-cert -d "$DOMAIN" --ecc \
    --fullchain-file "$TLS_DIR/fullchain.pem.new" \
    --key-file "$TLS_DIR/privkey.pem.new" || { log "certificate install failed"; return 1; }

  if [[ ! -f "$TLS_DIR/fullchain.pem" ]] || ! cmp -s "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/fullchain.pem"; then
    mv "$TLS_DIR/fullchain.pem.new" "$TLS_DIR/fullchain.pem"
    mv "$TLS_DIR/privkey.pem.new" "$TLS_DIR/privkey.pem"
    chmod 600 "$TLS_DIR/privkey.pem"
    CERT_CHANGED=1
    log "certificate installed for $DOMAIN"
  fi
  rm -f "$TLS_DIR"/*.new
  return 0
}

# Runs in a background subshell. Errors are handled with `if`, so set -e does not
# end the loop. The main process restarts veilid-server when RESTART_FLAG appears.
cert_loop() {
  while true; do
    if issue_and_install; then
      if (( CERT_CHANGED == 1 )); then
        touch "$RESTART_FLAG"
      fi
      sleep "$RENEW_CHECK_SECONDS"
    else
      log "retrying certificate in ${CERT_RETRY_SECONDS}s"
      sleep "$CERT_RETRY_SECONDS"
    fi
  done
}

# ---- veilid-server ----------------------------------------------------------

render_config() {
  mkdir -p "$VEILID_DIR"
  envsubst '$DOMAIN $PORT_PEER $PORT_WS $ENABLE_UDP $VEILID_LOG_LEVEL $INSECURE_PROTECTED_STORE' \
    < "$TEMPLATE" > "$VEILID_CONF.tmp"
  mv "$VEILID_CONF.tmp" "$VEILID_CONF"
  chmod 600 "$VEILID_CONF"
  log "rendered $VEILID_CONF"
}

start_veilid() {
  log "starting veilid-server"
  veilid-server --config-file "$VEILID_CONF" &
  VEILID_PID=$!
}

stop_veilid() {
  if [[ -n "$VEILID_PID" ]] && kill -0 "$VEILID_PID" 2>/dev/null; then
    kill -TERM "$VEILID_PID" 2>/dev/null || true
    wait "$VEILID_PID" 2>/dev/null || true
  fi
}

on_term() {
  log "shutdown requested"
  stop_veilid
  if [[ -n "$HTTP_PID" ]]; then kill "$HTTP_PID" 2>/dev/null || true; fi
  if [[ -n "$CERT_PID" ]]; then kill "$CERT_PID" 2>/dev/null || true; fi
  exit 0
}
trap on_term TERM INT

main() {
  mkdir -p "$VEILID_DIR" "$TLS_DIR" "$ACME_WEBROOT/.well-known/acme-challenge"

  start_http
  render_config
  start_veilid

  cert_loop &
  CERT_PID=$!
  log "certificate loop started"

  while true; do
    sleep 30 &
    wait $! || true

    if ! kill -0 "$VEILID_PID" 2>/dev/null; then
      local rc=0
      wait "$VEILID_PID" || rc=$?
      log "veilid-server exited with code $rc"
      exit "$rc"
    fi

    if ! kill -0 "$HTTP_PID" 2>/dev/null; then
      log "port 80 listener stopped; restarting"
      start_http
    fi

    if [[ -f "$RESTART_FLAG" ]]; then
      rm -f "$RESTART_FLAG"
      log "certificate changed; restarting veilid-server to load it"
      stop_veilid
      render_config
      start_veilid
    fi
  done
}

main "$@"
