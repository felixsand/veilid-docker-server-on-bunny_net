# Veilid Server container for Bunny Magic Containers

A small `linux/amd64` container for one persistent Veilid headless node. The image includes Veilid Server 0.6.0, the matching `veilid-cli`, Certbot for HTTP-01 TLS issuance and renewal, and a tiny HTTP handler for ACME challenges and health checks. It runs as an unprivileged user and persists identity, certificate state, and ACME state under `/data`.

## Status and scope

This is a new 1.0.0 container build based on the supplied 0.6.0 deployment. It has shell and mocked-process tests. Bunny Magic Containers currently accepts `linux/amd64` images only.

## Requirements

- A public image reference reachable from Bunny (public GHCR or Docker Hub image works without saved registry credentials).
- A Bunny Magic Containers account and API key if using the API recipe below.
- A public hostname and the ability to manage its DNS at any DNS provider. Bunny DNS is not required.
- One Frankfurt region (for example), one instance, and one 10 GB persistent volume mounted at `/data` (trial accounts permit up to 30 GB per volume; verify current account limits).

## Quick start in the Bunny dashboard

1. Create a Magic Containers app using the public image reference, for example `ghcr.io/OWNER/veilid-server:1.0.0`. Use one instance in the selected Region; do not enable autoscaling or multiple regions for this single persistent identity.
2. Add one persistent volume at `/data`, 10 GB. The Veilid storage budget defaults to 9000 MiB; this is a limit for Veilid storage, not a hard quota over every file in `/data`.
3. Set `DOMAIN` to the public hostname and `ACME_EMAIL` to a contact address. Start with `ACME_STAGING=true`; the other defaults are `STORAGE_LIMIT_MB=9000`, `ENABLE_UDP=true`, and `VEILID_LOG_LEVEL=info`.
4. Add one **Anycast IPv4** endpoint with these port mappings:

   | Public/exposed port | Container port | Protocol | Purpose |
   | --- | ---: | --- | --- |
   | 80 | 8080 | TCP | HTTP-01 challenge and health endpoints |
   | 5150 | 5150 | TCP and UDP | Veilid peer traffic |
   | 8443 | 8443 | TCP | Veilid WSS |

5. Configure a startup probe as TCP port 8080, a liveness probe as TCP port 8080, and a readiness probe as HTTP GET `/readyz` on port 8080. `/healthz` only checks the HTTP process. `/readyz` returns success once a matching TLS certificate has been installed and the Veilid server process has been started.
6. After the Anycast endpoint is created, find its public IPv4 address. At your DNS provider, create an **A** record for `DOMAIN` pointing to that address. Do not proxy it through an HTTP-only CDN. Remove any stale AAAA record unless you have separately verified IPv6 reachability. DNS changes may take time to propagate.
7. Wait for DNS to resolve publicly and check the container logs. The certificate worker retries failures, so allow it time to issue the staging certificate. Verify `/healthz`, `/readyz`, and the WSS service.
8. After staging is healthy, use [Switch from staging to production](#switch-from-staging-to-production). Keep the same `/data` volume.

The WSS URL is advertised at `wss://DOMAIN:8443/ws`; keep the external port at 8443 for this default configuration.

## Check the node from the Bunny Console

The image includes `veilid-cli`, and the container runs as the `veilid` user. To inspect the running node from Bunny, open the app, select **Overview**, select a running pod, then choose the **Console** tab below the container list. At the shell prompt, run:

```sh
veilid-cli
```

The CLI opens an interactive view of the local node, including its attachment and peer activity. Type `help` in its command field for available commands. To show only the server log, start `veilid-cli -l`. Type `quit` to exit. If the CLI does not connect, confirm that you opened the console for the Veilid container and use `veilid-cli --help` to inspect available connection options.

[Bunny's Magic Containers Console guide](https://bunny.net/docs/magic-containers/console.md) explains how to open a pod console. The [Veilid CLI guide](https://veilid.gitlab.io/developer-book/admin/cli.html) describes its interface and commands. The CLI confirms the local node state; it does not prove that public DNS, Anycast routing, or external WSS is reachable. Keep using the external checks in [Verification](#verification).

## Bunny Magic Containers API recipe

The API base URL is `https://api.bunny.net/mc`; authentication uses the `AccessKey` header. The example uses `curl` and `jq` and makes one app, one container, one Frankfurt region, one Anycast endpoint, and one 10 GB volume. It expects a public image already available at `ghcr.io/OWNER/veilid-server:1.0.0`. Replace the example hostname/email and image owner/tag before running. Treat the API key as a secret and do not put it in source control or shell history.

Set variables in your shell (use a scoped Bunny API key where available):

```sh
export BUNNY_API_KEY='YOUR_BUNNY_API_KEY'
export DOMAIN='veilid.example.com'
export ACME_EMAIL='admin@example.com'
export IMAGE_OWNER='OWNER'
export IMAGE_TAG='1.0.0'
export IMAGE_REF="ghcr.io/${IMAGE_OWNER}/veilid-server:${IMAGE_TAG}"
API='https://api.bunny.net/mc'
```

Find the current Frankfurt region ID rather than hard-coding it:

```sh
REGIONS="$(curl -fsS -H "AccessKey: ${BUNNY_API_KEY}" "${API}/regions")"
REGION_ID="$(jq -er '.items[] | select(.name == "Frankfurt") | .id' <<<"${REGIONS}")"
printf 'Frankfurt region id: %s\n' "${REGION_ID}"
```

Resolve the public GitHub Container Registry image reference. For this API, the public GitHub registry selector is `github`:

```sh
IMAGE_RESULT="$(curl -fsS -X POST "${API}/registries/images/find" \
  -H "AccessKey: ${BUNNY_API_KEY}" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg image "${IMAGE_REF}" '{image:$image,registryIds:["github"]}')")"
REGISTRY_ID="$(jq -er '.items[0].registryId' <<<"${IMAGE_RESULT}")"
printf 'Image registry id: %s\n' "${REGISTRY_ID}"
```

Create and deploy the app. A single Anycast endpoint carries all three port mappings, so the resulting address can be used by the DNS A record:

```sh
APP_JSON="$(jq -nc \
  --arg owner "${IMAGE_OWNER}" --arg tag "${IMAGE_TAG}" \
  --arg image "${IMAGE_REF}" --arg registry "${REGISTRY_ID}" \
  --arg region "${REGION_ID}" --arg domain "${DOMAIN}" \
  --arg email "${ACME_EMAIL}" '
  {
    name:"veilid-node",
    runtimeType:"shared",
    terminationGracePeriodSeconds:60,
    autoScaling:{min:1,max:1},
    regionSettings:{allowedRegionIds:[$region],requiredRegionIds:[$region],maxAllowedRegions:1},
    volumes:[{name:"veilid-data",size:10}],
    containerTemplates:[{
      name:"veilid",
      image:$image,
      imageNamespace:$owner,
      imageName:"veilid-server",
      imageTag:$tag,
      imageRegistryId:$registry,
      imagePullPolicy:"always",
      volumeMounts:[{name:"veilid-data",mountPath:"/data"}],
      environmentVariables:[
        {name:"DOMAIN",value:$domain},
        {name:"ACME_EMAIL",value:$email},
        {name:"ACME_STAGING",value:"true"},
        {name:"STORAGE_LIMIT_MB",value:"9000"},
        {name:"ENABLE_UDP",value:"true"},
        {name:"VEILID_LOG_LEVEL",value:"info"}
      ],
      endpoints:[{
        displayName:"veilid-anycast",
        anycast:{type:"iPv4",portMappings:[
          {containerPort:8080,exposedPort:80,protocols:["tcp"]},
          {containerPort:5150,exposedPort:5150,protocols:["tcp","udp"]},
          {containerPort:8443,exposedPort:8443,protocols:["tcp"]}
        ]}
      }],
      probes:{
        startup:{tcpSocket:{request:{portNumber:8080}},periodSeconds:10,failureThreshold:120},
        readiness:{httpGet:{request:{path:"/readyz",portNumber:8080}},periodSeconds:10,timeoutSeconds:5,failureThreshold:3},
        liveness:{tcpSocket:{request:{portNumber:8080}},periodSeconds:30,timeoutSeconds:5,failureThreshold:3}
      }
    }]
  }')"

APP_RESULT="$(curl -fsS -X POST "${API}/apps" \
  -H "AccessKey: ${BUNNY_API_KEY}" -H 'Content-Type: application/json' \
  --data-binary "${APP_JSON}")"
APP_ID="$(jq -er '.id' <<<"${APP_RESULT}")"
printf 'Created app id: %s\n' "${APP_ID}"
```

Read the Anycast address after the app has been created:

```sh
curl -fsS -H "AccessKey: ${BUNNY_API_KEY}" \
  "${API}/apps/${APP_ID}/endpoints" \
  | jq -r '.items[] | select(.displayName == "veilid-anycast") | .publicIpAddresses[]?.address'
```

Create a DNS A record for `DOMAIN` with the returned IPv4 address. If the endpoint is not listed yet, wait for the deployment and query again. Then complete [Switch from staging to production](#switch-from-staging-to-production). The API schema and platform UI can change; confirm the returned image, region, endpoint and volume configuration before exposing the service.

## Switch from staging to production

Do this only after the staging deployment is healthy and the public hostname resolves to the Anycast IPv4 address. A staging certificate is intentionally not trusted by normal clients. The production certificate is requested automatically after `ACME_STAGING` is changed to `false`. Staging and production ACME accounts and certificates use separate directories, so they do not overwrite each other. Keep the existing `/data` volume attached throughout the change; it also holds the Veilid node identity.

### In the Bunny dashboard

1. Open the app and edit the container environment variables.
2. Change only `ACME_STAGING` from `true` to `false`; preserve `DOMAIN`, `ACME_EMAIL`, and any custom values.
3. Save/redeploy the container and confirm the same persistent volume remains mounted at `/data`.
4. Wait for the production certificate request to succeed and for the readiness probe to pass. Check logs for certificate installation and `Starting veilid-server`.
5. Verify the production TLS certificate using the check below.

### Through the Bunny API

The environment update endpoint takes a JSON object mapping variable names to string values. **It replaces the complete environment-variable set**, so include every variable you want to retain. The example below keeps the defaults used in the API setup above.

```sh
# Requires API, BUNNY_API_KEY, APP_ID, DOMAIN, and ACME_EMAIL from the API recipe.
APP_JSON="$(curl -fsS -H "AccessKey: ${BUNNY_API_KEY}" "${API}/apps/${APP_ID}")"
CONTAINER_ID="$(jq -er '.containerTemplates[] | select(.name == "veilid") | .id' <<<"${APP_JSON}")"

ENV_JSON="$(jq -nc \
  --arg domain "${DOMAIN}" --arg email "${ACME_EMAIL}" \
  '{DOMAIN:$domain,ACME_EMAIL:$email,ACME_STAGING:"false",STORAGE_LIMIT_MB:"9000",ENABLE_UDP:"true",VEILID_LOG_LEVEL:"info",RENEW_CHECK_SECONDS:"43200",CERT_RETRY_SECONDS:"300"}')"

curl -fsS -X PUT "${API}/apps/${APP_ID}/containers/${CONTAINER_ID}/env" \
  -H "AccessKey: ${BUNNY_API_KEY}" -H 'Content-Type: application/json' \
  --data-binary "${ENV_JSON}"

# Apply the updated configuration. Keep the same /data volume attached.
curl -fsS -X POST "${API}/apps/${APP_ID}/deploy" \
  -H "AccessKey: ${BUNNY_API_KEY}"
```

### Verify production

The readiness endpoint should return `ready` after the certificate is installed and the server process starts:

```sh
curl -fsS "http://${DOMAIN}/readyz"
```

Then verify the production certificate and hostname from outside Bunny:

```sh
openssl s_client -connect "${DOMAIN}:8443" \
  -servername "${DOMAIN}" -verify_hostname "${DOMAIN}" \
  -verify_return_error </dev/null
```

Look for `Verify return code: 0`. If certificate issuance fails, check that TCP 80 reaches the container, public DNS is correct, the email/domain values are valid, and the same persistent volume is still attached. Do not repeatedly force issuance; allow the retry loop to work and inspect the logs.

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

## Verification

- Confirm logs show certificate installation and `Starting veilid-server`.
- `curl -fsS http://DOMAIN/healthz` should return `ok`; `/readyz` should return `ready` after Veilid starts.
- Confirm UDP/TCP peer access on 5150 and test WSS at `wss://DOMAIN:8443/ws` from outside the platform.
- Confirm the WSS certificate is production-trusted after switching `ACME_STAGING=false`.
- Monitor CPU, memory, network egress, storage usage, volume attachment, certificate expiry, and restarts. A health probe does not prove that the public Anycast route or peer protocol is reachable.

## Tests

Run locally:

```sh
bash -n entrypoint.sh http-handler.sh
python3 -m unittest discover -s tests -v
```

The tests use mocked Certbot, Veilid, and listener processes. They validate shell behavior and handlers, not the actual Veilid binary, live ACME, a Docker build, Bunny routing, TLS renewal, or production traffic. The GitHub Actions workflow runs the tests and attempts an AMD64 Docker build.

## References

- Veilid Linux package instructions and release files: https://gitlab.com/veilid/veilid/-/blob/main/INSTALL.md and https://veilid.com/download/
- Bunny Magic Containers deploy and API docs: https://bunny.net/docs/magic-containers/deploy and https://bunny.net/docs/api-reference/magic-containers/overview
- Bunny regions, endpoints, volumes, health checks, console, and limits: https://bunny.net/docs/magic-containers/regions, https://bunny.net/docs/magic-containers/endpoints, https://bunny.net/docs/magic-containers/persistent-volumes, https://bunny.net/docs/magic-containers/health-checks, https://bunny.net/docs/magic-containers/console, https://bunny.net/docs/magic-containers/limits
- Veilid CLI usage: https://veilid.gitlab.io/developer-book/admin/cli.html
