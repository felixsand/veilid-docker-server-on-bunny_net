# Veilid node on Bunny.net Magic Containers

A Docker image that runs `veilid-server` with a Let's Encrypt certificate for your domain. The certificate uses the HTTP-01 challenge, served from a webroot by a small port 80 listener, so no DNS provider API is needed.

The container is designed so it never waits for Let's Encrypt before it starts serving. Port 80 is up from the first second, which matters because the platform's startup checks and the ACME challenge both need it.

## Contents

| File | Purpose |
| --- | --- |
| `Dockerfile` | Debian slim, veilid-server (checksum-verified .deb), acme.sh, socat |
| `entrypoint.sh` | Starts the port 80 listener and veilid-server, then issues and renews the certificate in the background |
| `http-handler.sh` | Answers port 80 requests: `/healthz` and ACME challenge files |
| `veilid-server.conf.template` | Veilid config template, filled from environment variables |
| `docker-compose.yml` | Local test run |
| `.env.example` | All environment variables; copy to `.env` for local use |
| `.dockerignore` | Keeps secrets and data out of the image |

## How it works

1. **Port 80 first.** `entrypoint.sh` starts socat on port 80. `http-handler.sh` answers `GET /healthz` with `200 ok`, and serves files from `/data/acme-webroot/.well-known/acme-challenge/` when they exist. Everything else gets a 404.
2. **Veilid starts without waiting for a certificate.** The config is rendered and veilid-server starts. WSS is off by default, so Veilid does not need the certificate to run.
3. **The certificate loop runs in the background.** acme.sh issues the certificate with `--webroot`, so the challenge file is served by the listener in step 1. If issuance fails, the loop retries after `CERT_RETRY_SECONDS` (default 300). It never stops the container.
4. **Renewal.** Every `RENEW_CHECK_SECONDS` (default 12 hours), acme.sh checks whether the certificate is due. If the certificate changed, the entrypoint restarts veilid-server to load it.
5. **Supervision.** The entrypoint restarts the port 80 listener if it stops. If veilid-server exits, the container exits too, so the platform restarts it.

Everything persistent lives under `/data`: certificate account, certificates, webroot, Veilid config, and Veilid's stores (node identity and routing data). Losing `/data` changes the node's identity and can hit Let's Encrypt rate limits.

## Prerequisites

- A Bunny.net account with Magic Containers enabled. Anycast endpoints are a paid feature.
- A domain you control, with DNS hosted anywhere. It must have an `A` record pointing to the Anycast IP.
- A container registry that Bunny can pull from, such as Bunny's container registry (preview), GHCR, or Docker Hub.
- The download URL and SHA-256 of a Veilid server `.deb` for `x86_64` or `aarch64`. Get these from the Veilid release page. The URL is not hard-coded, so you must provide it.

## Configuration

| Variable | Required | Default | Notes |
| --- | --- | --- | --- |
| `DOMAIN` | yes | | Hostname for the Anycast A record, for example `veilid.example.com` |
| `ACME_EMAIL` | yes | | Let's Encrypt account contact |
| `ACME_STAGING` | no | `false` | Set `true` first. Staging certificates are untrusted but avoid production rate limits |
| `PORT_PEER` | no | `5150` | Container port for TCP and UDP peer traffic |
| `PORT_WS` | no | `5150` | Container port for WebSocket. Same as `PORT_PEER` by default; see below |
| `ENABLE_UDP` | no | `true` | Set `false` to disable UDP |
| `VEILID_LOG_LEVEL` | no | `info` | Veilid terminal log level. `LOG_LEVEL` is accepted as a fallback |
| `INSECURE_PROTECTED_STORE` | no | `false` | Set `true` only if Veilid cannot find a secure keystore in the container (see Known gaps) |
| `RENEW_CHECK_SECONDS` | no | `43200` | How often the renewal check runs after a successful issuance |
| `CERT_RETRY_SECONDS` | no | `300` | How long to wait before retrying a failed issuance |
| `ACME_SH`, `ACME_HOME`, `ACME_WEBROOT`, `TLS_DIR`, `VEILID_DIR` | no | see Dockerfile | Paths; the defaults are on `/data` |

Build arguments: `VEILID_DEB_URL` and `VEILID_DEB_SHA256` (required), `ACME_SH_VERSION` (default `3.0.7`).

## Ports

| Purpose | Container port | Protocol | Anycast mapping | Required |
| --- | --- | --- | --- | --- |
| Health check and HTTP-01 challenge | 80 | TCP | 80 → 80 | yes, always on |
| Peer | 5150 | TCP | 5150 → 5150 | yes |
| Peer | 5150 | UDP | 5150 → 5150 | yes, unless `ENABLE_UDP=false` |
| WebSocket | `PORT_WS` | TCP | same as peer if the port matches; otherwise add a mapping | yes |
| WSS | 443 | TCP | 443 → 443 | only after you add the WSS block (see below) |
| Client API | 5959 | TCP | **never map** | no |

Port 80 must stay reachable from the internet. It serves the health check and the ACME challenge. If it is blocked, the certificate cannot be issued or renewed, and it expires after about 90 days.

Do not map 5959; it is the local admin API.

If Veilid fails to bind when TCP and WebSocket share a port, set `PORT_WS` to another port, such as 5160, and add a TCP mapping for it.

## Build the image

Use a Veilid `.deb` URL and checksum from the Veilid release you want, then:

```bash
docker build \
  --build-arg VEILID_DEB_URL="<url-to-veilid-server.deb>" \
  --build-arg VEILID_DEB_SHA256="<sha256>" \
  -t registry.example.com/yourname/veilid-node:0.6.0-3 .
docker push registry.example.com/yourname/veilid-node:0.6.0-3
```

Pin a version tag. Do not deploy `latest`. Use a new tag for each rebuild, so earlier tags stay available for rollback.

## Deploy on Bunny.net

1. **Register the image.** In the Magic Containers dashboard, add your registry under image registries and select the image and tag.
2. **Create the app.** Create a Magic Containers app named, for example, `veilid-node`.
3. **Set the region.** Choose one region. The Anycast IP is tied to the app, and one instance is simpler to reason about.
4. **Set scaling.** Set autoscaling min and max to **1**. Two instances would run with the same node identity.
5. **Add a volume.** Create a volume (a few GB is enough) and mount it at `/data`.
6. **Set environment variables.** Add everything from the Configuration table. Start with `ACME_STAGING=true`.
7. **Add an Anycast endpoint.** Create an Anycast endpoint for the container with these port mappings:
   - TCP `80` → `80`
   - TCP `5150` → `5150`
   - UDP `5150` → `5150` (unless you disabled UDP)
   - TCP `443` → `443` (only if WSS is enabled)
8. **Note the Anycast IP.** Copy the IP shown for the endpoint.
9. **Create the DNS record.** At your DNS provider, add an `A` record for `DOMAIN` pointing to the Anycast IP.
10. **Health check (optional).** If the Monitoring tab is available, set a Startup check to HTTP `GET /healthz` on port 80, or to TCP port 80. Port 80 is open from the first second, so the check should pass without waiting for a certificate. If the tab is not available, Bunny routes traffic anyway, and nothing in the image depends on it.
11. **Deploy.** Check the Logs tab. In order, you should see the port 80 listener, the rendered config, `starting veilid-server`, and the certificate loop. Certificate messages may show failures at first; the loop retries.
12. **Switch to production.** Once the staging certificate is issued, set `ACME_STAGING=false` and redeploy with a fresh `/data` volume only if you want a new node identity. Otherwise keep the volume and just change the variable. Confirm the certificate is trusted.

## Verify

```bash
# Health endpoint: should print "ok"
curl -s http://veilid.example.com/healthz

# Certificate: issuer should be Let's Encrypt, and the name must match DOMAIN
openssl s_client -connect veilid.example.com:443 -servername veilid.example.com </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates
```

Only use the 443 check if WSS is enabled. Otherwise, check the logs: Veilid should report its listeners and an attached state. Confirm the node is reachable from outside by testing its TCP port from a machine outside your network.

## Renewal

Let's Encrypt certificates last 90 days. acme.sh renews them about 30 days before expiry, and the check runs every 12 hours by default. Renewal uses the same port 80 listener. When the certificate changes, only veilid-server restarts. The container does not restart.

## Logs

- **Live view:** the app's Logs tab, Application tab. Bunny's docs conflict on history: one page says logs are kept for up to 5 days, another says only live streaming is supported. Check which applies in your dashboard.
- **Long-term:** enable log forwarding to a syslog endpoint under the app's Logging settings. Logs leave Bunny's network in plain text unless your receiver uses TLS.

## Security notes

- The Veilid node secret key is stored on `/data`. Protect volume access and the Bunny account. With `always_use_insecure_storage` in Veilid 0.6.0, the keys are stored unencrypted on the volume.
- Port 80 is open to the internet. It serves only `/healthz` and files in the challenge directory. Anything else returns 404.
- The container runs as root, which is needed to bind port 80. Consider a non-root user with `cap_net_bind_service` if you never enable WSS.
- The admin API listens on `127.0.0.1:5959` inside the container and is not exposed.
- Don't add SSH to this image without key-only authentication and a non-standard external port.

## Enabling WSS (optional)

WSS depends on your Veilid build. Some release builds omit it, according to one Veilid packaging project. Enable it only after you confirm your build supports it:

1. Add a `wss` block under `core.network.protocol` in the template, with `listen_address` on port 443 and a `path`. Point its certificate and key at `/data/tls/fullchain.pem` and `/data/tls/privkey.pem`. **Check the exact key names for your Veilid version before adding this.**
2. Set `PORT_WSS` (or hard-code 443 in the template).
3. Add the TCP 443 → 443 mapping on the Anycast endpoint.
4. Redeploy and check the `openssl s_client` output above.

## Known gaps (verify before production)

- **Config keys.** The template uses the Veilid 0.6.0 keys that `--dump-config` reports: `core.storage.directory`, `core.protected_store.allow_insecure_fallback`, and `tcp`/`ws` with `listen: true`. Run `veilid-server --config-file <file> --dump-config` against a rendered config to confirm them.
- **Config flag.** The entrypoint runs `veilid-server --config-file`. This flag exists in 0.6.0.
- **acme.sh webroot mode.** The entrypoint uses `--webroot /data/acme-webroot` and serves challenges from `/.well-known/acme-challenge/` on port 80. Confirm the first issuance succeeds in staging before switching to production.
- **Advertised address.** The node must publish the Anycast IP and the exposed ports. The template does not set a public address, so check how Veilid chooses its advertised address on Bunny, and set it explicitly if needed.
- **Secure keystore.** Veilid may need a secure keystore that the container does not have. If it fails to start for that reason, set `INSECURE_PROTECTED_STORE=true`. The keys are then stored unencrypted on the volume.
- **Anycast behaviour.** Test that TCP port 80 reaches the container through the Anycast IP, that TCP sessions stay on one instance, and that redeploys keep the same IP.
- **Not tested.** This package has not been built or run on Bunny. The port 80 handler has not been tested against Let's Encrypt.
