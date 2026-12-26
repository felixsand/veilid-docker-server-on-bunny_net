#!/usr/bin/env bash
# Small HTTP/1.x responder for ACME HTTP-01 and container probes.
set -u
export LC_ALL=C
WEBROOT="${ACME_WEBROOT:-/data/acme-webroot}"
READY_FILE="${READY_FILE:-/tmp/veilid-ready}"
method=""
target=""

respond() {
  local status="$1" body="$2"
  printf 'HTTP/1.1 %s\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\n\r\n' "$status" "${#body}"
  if [[ "$method" != HEAD ]]; then printf '%s' "$body"; fi
}

IFS=' ' read -r -t 5 method target _ || exit 0
target="${target%%\?*}"
for ((i=0; i<100; i++)); do
  IFS= read -r -t 5 line || exit 0
  [[ "${line%$'\r'}" == '' ]] && break
  (( i == 99 )) && exit 0
done

case "$method" in
  GET|HEAD) ;;
  *) respond '405 Method Not Allowed' 'method not allowed'; exit 0 ;;
esac

case "$target" in
  /healthz)
    respond '200 OK' 'ok'
    ;;
  /readyz)
    if [[ -f "$READY_FILE" ]]; then
      respond '200 OK' 'ready'
    else
      respond '503 Service Unavailable' 'not ready'
    fi
    ;;
  /.well-known/acme-challenge/*)
    token="${target#/.well-known/acme-challenge/}"
    file="$WEBROOT/.well-known/acme-challenge/$token"
    if [[ "$token" =~ ^[A-Za-z0-9_-]+$ && -f "$file" && ! -L "$file" ]]; then
      body=$(cat "$file") || exit 1
      respond '200 OK' "$body"
    else
      respond '404 Not Found' 'not found'
    fi
    ;;
  *) respond '404 Not Found' 'not found' ;;
esac
