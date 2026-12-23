# Veilid server on Bunny.net Magic Containers

Experimental single-node deployment of Veilid 0.6.0 with WSS and Let's Encrypt HTTP-01. DNS can be hosted anywhere. Includes the matching `veilid-cli` and an optional Docker Compose setup.

> **Status:** A previous image was exercised on Bunny with Veilid 0.6.0, WSS and an existing volume. This cleaned-up revision changes bootstrap and renewal supervision and has only been checked with offline tests, not built or deployed on Bunny. Test it with Let's Encrypt staging before production. It is not a security-reviewed production release.

## What is included

- AMD64 Debian image with Veilid server and CLI 0.6.0, acme.sh 3.0.7, and socat.
- A port 80 HTTP-01 webroot and `/healthz` liveness endpoint. No DNS-provider API credentials.
- WSS at `wss://<domain>:8443/ws`; TCP/WS and UDP on 5150.
- PKCS#8 private key conversion, needed by the tested Veilid build.
- Veilid logs to container output; certificate and node data persist under `/data`.
- Staging and production certificate/account state are separated by default.

## Requirements and security caveats

- An AMD64-capable Docker host or builder, an image registry reachable by Bunny, and a public DNS name under your control.
- A Bunny Magic Containers app in one region with a persistent volume mounted at `/data`. Configure a single instance. Concurrent replicas must not share the node identity or ACME state. Rolling deployments may briefly overlap and delay volume attachment.
- The tested Veilid 0.6.0 configuration uses insecure protected storage in this environment. **Node keys on the volume are not encrypted at rest by Veilid.** Restrict console, backup, registry, and volume access; encrypt backups separately.
- The image runs as root and has a small custom internet-facing HTTP handler. This is a convenience implementation, not a hardened public web server; review it before production.
- The pinned Veilid package checksums reproduce the bytes used in the original deployment, but have **not** been independently verified against authenticated upstream release metadata. The acme.sh 3.0.7 archive is version-pinned but **not checksum- or signature-verified**. That is an older release; review upstream advisories and authenticate/upgrade dependencies before production. The base image tag is also not digest-pinned.
- The repository's MIT licence covers this repository's files only. Veilid, acme.sh, Debian, and their dependencies retain their own licences. Review the upstream licences and packaging obligations before distribution. The repository owner should review the chosen licence and copyright notice before publishing.

## Build and publish

No build arguments are required. The Dockerfile pins the server and CLI versions and SHA-256 values consistently. It builds AMD64 only; an ARM Mac needs an AMD64 builder/emulation.

```sh
docker build --platform linux/amd64 -t veilid-node:0.6.0 .
```

Tag and push `veilid-node:0.6.0` to a registry you control, following your registry's instructions. Do not commit credentials or registry tokens. New releases should use new immutable tags, and the deployed digest should be recorded.

## Deploy on Bunny

1. Create a Magic Containers app from the image. Select one region and one instance. Mount a persistent volume at `/data`; do not store the node identity on ephemeral storage.
2. Set `DOMAIN` and `ACME_EMAIL`; set `ACME_STAGING=true` initially. Leave the other values at their defaults unless needed.
3. Create an Anycast endpoint with mappings TCP 80→80, TCP 5150→5150, UDP 5150→5150 (if enabled), and TCP 8443→8443. Point the domain's public A record to the Anycast IPv4. Remove any stale AAAA records unless IPv6 routing has been verified.
4. Allow port 80 to reach the container from the public internet. The entrypoint starts the HTTP listener and certificate worker **before** waiting for the first certificate. Once a matching key and certificate exist, it starts Veilid. Certificate failures are retried; check the logs rather than forcing issuance repeatedly.
5. If configuring a startup probe, use TCP 80 or HTTP `/healthz`. It reports that the HTTP handler is alive, **not** that Veilid is attached, WSS is ready, or the certificate is valid. Do not use it as the sole service-readiness check. If Bunny routing does not begin after this check passes, investigate platform health/endpoint configuration.
6. Confirm staging works (see Verification). Change `ACME_STAGING` to `false` and redeploy **using the same volume**. Staging uses `/data/acme-staging` and `/data/tls-staging`; production uses `/data/acme` and `/data/tls`. They do not overwrite each other's default paths. Existing production deployments using `/data/acme` and `/data/tls` remain compatible. Do not manually override both environments to the same paths. Verify the served issuer after switching.

The WSS URL uses port 8443 intentionally. In this Veilid 0.6.0 deployment the URL parser normalized away the default WSS port 443, and the server panicked while reading the advertised URL. The non-default port worked in the prior deployment. Restrictive networks may block 8443; using external 443 requires a different, tested solution or an upstream fix.

## Configuration

| Variable | Default | Description |
| --- | --- | --- |
| `DOMAIN` | required | Public hostname used for ACME and WSS. |
| `ACME_EMAIL` | required | ACME account contact. |
| `ACME_STAGING` | `true` | `true` uses Let's Encrypt staging; `false` uses production. |
| `STORAGE_LIMIT_MB` | `9000` | Veilid storage budget in MiB, not a volume quota. Reduce it on smaller volumes. |
| `ENABLE_UDP` | `true` | Enable UDP 5150; expose its Anycast mapping if enabled. |
| `VEILID_LOG_LEVEL` | `info` | Veilid terminal log level. `LOG_LEVEL` is a fallback and is removed from the ACME process environment. |
| `RENEW_CHECK_SECONDS` | `43200` | Time between successful renewal checks. |
| `CERT_RETRY_SECONDS` | `300` | Retry interval after errors; minimum 60 seconds. |

Internal path overrides `ACME_SH`, `ACME_HOME`, `TLS_DIR`, `ACME_WEBROOT`, `VEILID_DIR`, and `TEMPLATE` are intended for advanced users and tests. The config always places Veilid storage at `/data/veilid`; changing only `VEILID_DIR` changes the rendered-config location, not the stores. Keep production and staging paths distinct. The `ACME_HOME` default preserves the previous production deployment's account state.

The 9000 MiB budget is approximately 9.44 GB decimal. A 10 GB volume then has only about 0.56 GB decimal of nominal headroom, less filesystem overhead and other files. This is a limit, not a reservation or hard quota over every file. Monitor free space and reduce the budget if needed.

## Local Docker Compose

Copy `.env.example` to `.env`, set the hostname and contact, and run:

```sh
docker compose up --build -d
docker compose logs -f
```

A real public hostname must resolve to the machine receiving port 80 for HTTP-01, including staging. Localhost-only tests cannot validate ACME. Named volume `veilid-data` persists across ordinary restarts; **do not run `docker compose down -v` unless you deliberately want to delete the identity and certificate state**.

Compose has example caps of one CPU, 512 MiB RAM and 256 processes. These are conservative starting points for local Docker, not tested production sizing. They may cause throttling, OOM or process-limit failures under load; monitor and adjust. Compose settings do not automatically impose limits on Bunny.

## Verification

1. Check Bunny's current pod is Ready and its logs show `Starting veilid-server`, `Attach successful`, `PublicInternet ready`, and a WSS binding on 8443. Check `Storage settings` for the expected MiB budget.
2. From another machine, replace the example hostname and run:

```sh
curl -fsS http://veilid.example.com/healthz
```

3. With a **production** certificate, check the WSS upgrade:

```sh
curl -i -N --max-time 10 \
  -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  https://veilid.example.com:8443/ws
```

`101 Switching Protocols` confirms the TLS connection and WebSocket upgrade; interrupt after the response. A timeout after `101` is expected for an open connection. With staging, certificate trust fails by design; inspect the test issuer separately, and never disable verification for production testing.

4. In the container console, run `veilid-cli --help` or `veilid-cli`. The client may need the local IPC socket path specified with `--ipc-path`; inspect `veilid-cli --help` and locate the socket first. Keep the network client API disabled and do not expose it on an Anycast endpoint. Do not start a second server against the same stores.
5. Check renewal logs and the certificate expiration regularly. A `not due` result is not a renewal test. Practice renewal on a separate staging environment. Staging may be untrusted, and repeated failed validations can hit rate limits.

## Monitoring and resource safeguards

Magic Containers' displayed CPU and RAM are platform/package ceilings, not reservations or limits embedded in a Dockerfile. Bunny's documented standard dynamic runtime currently lists 8 CPUs and 32 GiB per instance (trial limits differ). CPU usage is billed by CPU time; RAM is billed in usage increments, and network egress is usage-based. Confirm current pricing and limits with Bunny: <https://docs.bunny.net/magic-containers/limits> and <https://docs.bunny.net/magic-containers/pricing>.

- Monitor sustained and peak CPU, memory, restarts/OOMs, ingress and egress, storage free space, and certificate expiry. Set budget or usage notifications if supported by your account and investigate spikes.
- Configure runtime-enforced limits in the platform if supported; don't assume Dockerfile metadata or local Compose settings enforce them on Bunny. Check actual controls with Bunny support if necessary.
- Start with one region and one replica. Avoid autoscaling clones that reuse one identity or ACME state.
- Bunny may report host CPU count differently from its CPU quota. Do not set language-runtime tuning variables unless the application supports them and measurements justify them.
- Maintain a securely encrypted backup of `/data`; it includes the node's private identity, TLS keys and ACME account. Deleting it changes the identity. Treat logs and console access as sensitive.

## Troubleshooting

- `/healthz` is OK but WSS fails: inspect current logs and certificate files, the 8443 mapping, and whether Veilid is attached. Liveness alone is not readiness.
- `Couldn't create TLS configuration`: confirm the private key is PKCS#8 (`BEGIN PRIVATE KEY`), matches the certificate, and is readable by the server. Never paste the key into an issue.
- Panic at `settings.rs:196`: verify the WSS URL uses the non-default port 8443. Do not assume every panic has this cause.
- Port 80 unreachable: check DNS (including AAAA), endpoint mapping, platform routing, and health configuration. A healthy local listener does not prove external reachability.
- Volume fails to attach during deployment: the old instance may still be releasing it. Inspect the platform system logs; do not delete the volume to clear the error.
- Empty Bunny log view: this image logs to stdout/stderr. Check the current instance and platform logging settings; `/healthz` can work even while Veilid is waiting for its certificate.

## Tests and contributions

Run `bash -n entrypoint.sh http-handler.sh` and `python3 -m unittest discover -s tests -v`. The tests use mock ACME and mock Veilid processes; they do not prove compatibility with the actual Veilid binary, Let's Encrypt, Docker, Bunny routing, renewal, or live traffic. Test those separately in staging. Contributions are welcome via issues and pull requests; follow SECURITY.md for sensitive reports.
