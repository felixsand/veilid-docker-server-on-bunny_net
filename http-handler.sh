#!/usr/bin/env bash
# Serves one HTTP request per connection. Started by socat on port 80.
# Paths:
#   /healthz                               -> 200 "ok" (always, once the container runs)
#   /.well-known/acme-challenge/<token>    -> the challenge file from $ACME_WEBROOT, if it exists
#   anything else                          -> 404
set -u

WEBROOT="${ACME_WEBROOT:-/data/acme-webroot}"

respond() { # status-line, content-type, body
  local body="$3"
  printf 'HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
    "$1" "$2" "${#body}" "$body"
}

read -r method target _ || exit 0
method="${method%$'\r'}"
target="${target%$'\r'}"
target="${target%%\?*}"

# Read and discard the request headers.
while IFS= read -r line; do
  line="${line%$'\r'}"
  [[ -z "$line" ]] && break
done

if [[ "$method" != "GET" && "$method" != "HEAD" ]]; then
  respond "405 Method Not Allowed" "text/plain" "method not allowed"
  exit 0
fi

case "$target" in
  /healthz)
    respond "200 OK" "text/plain" "ok"
    ;;
  /.well-known/acme-challenge/*)
    token="${target##*/}"
    file="$WEBROOT/.well-known/acme-challenge/$token"
    if [[ "$token" =~ ^[A-Za-z0-9_-]+$ ]] && [[ -f "$file" ]]; then
      body="$(cat "$file")"
      respond "200 OK" "text/plain" "$body"
    else
      respond "404 Not Found" "text/plain" "not found"
    fi
    ;;
  *)
    respond "404 Not Found" "text/plain" "not found"
    ;;
esac
