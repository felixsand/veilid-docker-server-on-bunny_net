# Veilid Server Docker Image

A small `linux/amd64` container for running one persistent Veilid headless node. It includes Veilid Server 0.6.0, the matching `veilid-cli`, Certbot for HTTP-01 TLS issuance and renewal, and a lightweight HTTP handler for ACME challenges and health checks. It runs as an unprivileged user and persists identity, certificate state, ACME state, and Veilid data under `/data`.

## License and provider choice

This project is released under the MIT License (see [`LICENSE`](LICENSE)). You are free to use, modify, redistribute, and deploy this Docker image with any hosting or container provider, subject to the license. Bunny.net is **only one example provider**; using Bunny is not required.

Choose a deployment region close to you or your expected users when your provider offers a choice. Frankfurt is mentioned only as an example in the [Bunny.net deployment guide](BUNNY_MAGIC_CONTAINERS.md), not as a recommended or required location.

## Status and scope

The image targets `linux/amd64`. The maintainer has pushed `ghcr.io/felixsand/veilid-server:1.0.0` to GHCR; public access. The local test suite covers shell behavior with mocked processes, not the actual Veilid binary, live ACME, provider networking, TLS renewal, or production traffic. The GitHub Actions workflow runs tests and an AMD64 build, and the GHCR workflow publishes on `v*` release tags.

Before producing a production release, verify that the pinned Veilid 0.6.0 packages are available and authenticate their checksums. The package pins came from the supplied project and were not independently verified here.

## Deployment requirements

- A container platform capable of running the `linux/amd64` image.
- One persistent volume of **10 GB** mounted at `/data` for the node identity, certificates, ACME state, and Veilid data (size is flexible, but change Veilid server parameters accordingly).
- One instance for this single-node setup. Do not run multiple concurrent copies against the same node identity and data directory.
- A public hostname and control of its DNS records.
- Reachable inbound ports: TCP 80 for ACME HTTP-01 and health endpoints; TCP and UDP 5150 for Veilid peer traffic; TCP 8443 for Veilid WSS.

The default Veilid storage budget is `STORAGE_LIMIT_MB=9000` MiB. This is not a filesystem quota. Monitor total `/data` usage and reduce the budget if you need more space for certificates, logs, or other files.

## Quick start

1. Choose a provider and region close to you or your expected users. Create one service/instance using a published image or build the image yourself.
2. Attach a persistent 10 GB volume at `/data` and keep it attached across redeploys. The volume contains the node identity; do not replace or delete it unless you intend to create a new node.
3. Set `DOMAIN` to your public hostname and `ACME_EMAIL` to a contact address. Start with `ACME_STAGING=true`; after the staging deployment is healthy, change it to `false` and redeploy while retaining the same volume.
4. Configure the following default port mappings:

   | Public port | Container port | Protocol | Purpose |
   | ---: | ---: | --- | --- |
   | 80 | 8080 | TCP | HTTP-01 challenge and health endpoints |
   | 5150 | 5150 | TCP and UDP | Veilid peer traffic |
   | 8443 | 8443 | TCP | Veilid WSS |

5. If your platform supports health probes, use TCP port 8080 for startup/liveness and HTTP GET `/readyz` on port 8080 for readiness. `/healthz` confirms the HTTP handler is responsive; `/readyz` succeeds after a matching TLS certificate is installed and the Veilid process has started.
6. Point a DNS A record for `DOMAIN` at the public address assigned by your provider. Ensure TCP port 80 reaches the container for HTTP-01 and avoid HTTP-only proxying that would block Veilid traffic. Remove or verify any AAAA record if IPv6 is not configured.
7. Verify the staging certificate, `/healthz`, `/readyz`, peer ports, and WSS from outside the platform before switching to production.

For a worked provider-specific example, see the [Bunny.net Magic Containers deployment guide](BUNNY_MAGIC_CONTAINERS.md).

## Build and publish to GHCR

The example image reference is the Public `ghcr.io/felixsand/veilid-server:1.0.0`.

The included GitHub Actions release workflow tests the project and builds/publishes when a `v*` tag is pushed. It publishes the version with and without the leading `v` (for example `v1.0.1` and `1.0.1`).

The workflow uses the repository's `GITHUB_TOKEN`; it does not require a separately stored PAT. Check the package visibility and provider pull credentials before deploying.

## Local Docker Compose

Copy `.env.example` to `.env`, set the hostname and email, and run:

```sh
cp .env.example .env
# Edit .env values first.
docker compose up --build -d
docker compose logs -f
```

A public hostname must resolve to the machine receiving TCP port 80 for HTTP-01. UDP 5150 and TCP 5150/8443 must also be reachable. The named volume `veilid-data` persists node identity and certificates. Do not run `docker compose down -v` unless you intend to delete that data.

## Configuration

| Variable | Default | Description |
| --- | --- | --- |
| `DOMAIN` | required | Public hostname used for ACME and the advertised WSS URL. |
| `ACME_EMAIL` | required | Contact email for the ACME account. |
| `ACME_STAGING` | `true` | `true` uses Let's Encrypt staging; set `false` for production. |
| `STORAGE_LIMIT_MB` | `9000` | Veilid storage budget in MiB, not a filesystem quota. |
| `ENABLE_UDP` | `true` | Enables UDP peer transport on port 5150. |
| `VEILID_LOG_LEVEL` | `info` | Veilid log level: off, error, warn, info, debug, or trace. |
| `RENEW_CHECK_SECONDS` | `43200` | Seconds between successful renewal checks. |
| `CERT_RETRY_SECONDS` | `300` | Retry delay after a failure; minimum 60 seconds. |

## Inspect the node

The image includes `veilid-cli` and runs as the `veilid` user. Open a shell/console for the running container and start:

```sh
veilid-cli
```

Type `help` in its command field for available commands. To show only the server log, start `veilid-cli -l`; type `quit` to exit. Use `veilid-cli --help` if the CLI does not connect. The CLI reports local node state; it does not prove that public DNS, provider routing, or external WSS is reachable. See the [Veilid CLI guide](https://veilid.gitlab.io/developer-book/admin/cli.html).

## Verification

- Confirm logs show certificate installation and `Starting veilid-server`.
- `curl -fsS http://DOMAIN/healthz` should return `ok`; `/readyz` should return `ready` after Veilid starts.
- Confirm UDP/TCP peer access on 5150 and test WSS at `wss://DOMAIN:8443/ws` from outside the platform.
- Confirm the WSS certificate is production-trusted after switching `ACME_STAGING=false`.
- Monitor CPU, memory, network egress, storage usage, volume attachment, certificate expiry, and restarts. A health probe does not prove that public routing or peer protocol traffic is reachable.

## Tests

Run locally:

```sh
bash -n entrypoint.sh http-handler.sh
python3 -m unittest discover -s tests -v
```

The tests use mocked Certbot, Veilid, and listener processes. They validate shell behavior and handlers, not the actual Veilid binary, live ACME, provider networking, TLS renewal, or production traffic.

## References

- Veilid Linux package instructions and release files: https://gitlab.com/veilid/veilid/-/blob/main/INSTALL.md and https://veilid.com/download/
- Veilid CLI usage: https://veilid.gitlab.io/developer-book/admin/cli.html
- GitHub Container Registry: https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry
