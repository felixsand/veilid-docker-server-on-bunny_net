# Bunny.net Magic Containers deployment example

This is an optional provider-specific walkthrough for the Veilid Server Docker image. **Bunny.net is only an example**: the image is MIT-licensed and can be used with any provider. Choose a deployment region close to you or your expected users. **Frankfurt, Germany is used below only as an example, not as a recommendation or requirement.**

The steps use one app instance and one 10 GB persistent volume mounted at `/data`. The volume holds the Veilid node identity, certificates, ACME state, and Veilid data. The internal `STORAGE_LIMIT_MB=9000` value is not a filesystem quota; monitor total volume usage and reduce the Veilid budget if you need more headroom.

For this API recipe, the example image is `ghcr.io/felixsand/veilid-server:1.0.0`. See the [main README](README.md) for provider-neutral image and deployment information.

## Requirements

- A Bunny Magic Containers account. An API key is needed only if you use the API recipe.
- A public hostname and the ability to manage its DNS records at any DNS provider. Bunny DNS is not required.
- An image reference Bunny can pull. For anonymous pulls, the GHCR package must be public.
- One selected region, one app instance, and one 10 GB persistent volume mounted at `/data`.

## Quick start in the Bunny dashboard

1. Create a Magic Containers app using the image reference, for example `ghcr.io/felixsand/veilid-server:1.0.0`. Choose the region closest to you or your expected users. **Frankfurt, Germany is only an example here.** Use one instance; do not enable autoscaling or multiple regions for this single persistent identity.
2. Add one persistent volume at `/data`, 10 GB. Keep the same volume attached across redeploys. The Veilid storage budget defaults to 9000 MiB; it is not a filesystem quota. Monitor total volume usage and reduce the budget if you need more headroom for certificates and other files.
3. Set `DOMAIN` to the public hostname and `ACME_EMAIL` to a contact address. Start with `ACME_STAGING=true`; the other defaults are `STORAGE_LIMIT_MB=9000`, `ENABLE_UDP=true`, and `VEILID_LOG_LEVEL=info`.
4. Add one **Anycast IPv4** endpoint with these port mappings:

   | Public/exposed port | Container port | Protocol | Purpose |
   | --- | ---: | --- | --- |
   | 80 | 8080 | TCP | HTTP-01 challenge and health endpoints |
   | 5150 | 5150 | TCP and UDP | Veilid peer traffic |
   | 8443 | 8443 | TCP | Veilid WSS |

5. Configure a startup probe as TCP port 8080, a liveness probe as TCP port 8080, and the readiness probe as HTTP GET `/healthz` on port 8080. **Do not use `/readyz` for Bunny readiness during first boot.** `/healthz` returns success as soon as the HTTP challenge/health listener is running and does not depend on a certificate. This lets HTTP-01 traffic reach the pod so Certbot can obtain the first certificate. `/readyz` intentionally returns 503 until a matching certificate is installed and the Veilid server has started; use it to verify full service readiness after bootstrap, not as the traffic-routing gate.
6. After the Anycast endpoint is created, find its public IPv4 address. At your DNS provider, create an **A** record for `DOMAIN` pointing to that address. Do not proxy it through an HTTP-only CDN. Remove any stale AAAA record unless you have separately verified IPv6 reachability. DNS changes may take time to propagate.
7. Wait for DNS to resolve publicly and check the container logs. The certificate worker retries failures, so allow it time to issue the staging certificate. Verify `/healthz`, `/readyz`, and the WSS service.
8. After staging is healthy, follow [Switch from staging to production](#switch-from-staging-to-production). Keep the same `/data` volume.

The WSS URL is advertised at `wss://DOMAIN:8443/ws`; keep the external port at 8443 for this default configuration.

## Check the node from the Bunny Console

The image includes `veilid-cli`, and the container runs as the `veilid` user. To inspect the running node, open the app, select **Overview**, select a running pod, then choose the **Console** tab below the container list. At the shell prompt, run:

```sh
veilid-cli
```

The CLI opens an interactive view of the local node, including its attachment and peer activity. Type `help` in its command field for available commands. To show only the server log, start `veilid-cli -l`. Type `quit` to exit. If the CLI does not connect, confirm that you opened the console for the Veilid container and use `veilid-cli --help` to inspect available connection options.

[Bunny's Magic Containers Console guide](https://bunny.net/docs/magic-containers/console.md) explains how to open a pod console. The [Veilid CLI guide](https://veilid.gitlab.io/developer-book/admin/cli.html) describes its interface and commands. The CLI confirms local node state; it does not prove that public DNS, Anycast routing, or external WSS is reachable.

## Bunny Magic Containers API recipe

The API base URL is `https://api.bunny.net/mc`; authentication uses the `AccessKey` header. The API returns short region IDs/names such as `DE` and `DK`, not city labels such as `Frankfurt` or `Copenhagen`. The default page size is 20; this recipe requests up to 1000 regions and prints each returned ID. Choose the ID for your preferred region from the live response. The example response you supplied includes `DE`; use it only if that is the region you want. The API response does not itself identify `DE` as the city of Frankfurt, so confirm the exact location in Bunny's dashboard if city-level placement matters. Treat the API key as a secret and do not put it in source control or shell history.

Set variables in your shell. Change the sample domain and email. This recipe expects the example GHCR package to be public or otherwise accessible to Bunny.

```sh
export BUNNY_API_KEY='YOUR_BUNNY_API_KEY'
export DOMAIN='veilid.example.com'
export ACME_EMAIL='admin@example.com'
export IMAGE_OWNER='felixsand'
export IMAGE_TAG='1.0.0'
export IMAGE_REF="ghcr.io/${IMAGE_OWNER}/veilid-server:${IMAGE_TAG}"
API='https://api.bunny.net/mc'
```

List regions with a larger page size (the default is 20 and the maximum is 1000):

```sh
REGIONS="$(curl -fsS -G "${API}/regions" -H "AccessKey: ${BUNNY_API_KEY}" --data-urlencode 'limit=1000')"
jq -r '.items[] | [.id,.name,.group,(.hasAnycastSupport|tostring),(.hasCapacity|tostring)] | @tsv' <<<"${REGIONS}"
echo "Returned $(jq '.items | length' <<<"${REGIONS}") of $(jq -r '.meta.totalItems' <<<"${REGIONS}") region records."
```

Choose the `id` value for the region you want from that output. For example, the response you supplied contains `DE`; set that code only if it matches your intended location. The API response has a `cursor` when another page is available. If it is non-empty, pass its value as the `nextCursor` query parameter to retrieve the next page. The response you supplied reports 42 total regions, so `limit=1000` should list them in one page.

```sh
export REGION_ID='DE'  # example only; replace with the ID you selected
if ! jq -e --arg id "${REGION_ID}" '.items[] | select(.id == $id)' <<<"${REGIONS}" >/dev/null; then
  echo "REGION_ID=${REGION_ID} was not in this response; check the ID or retrieve the next page." >&2
  exit 1
fi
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
        readiness:{httpGet:{request:{path:"/healthz",portNumber:8080}},periodSeconds:10,timeoutSeconds:5,failureThreshold:3},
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

The endpoint response may show `publicIpAddresses: null`; in the API output you provided, the usable endpoint value is in `publicHost` with the exposed port appended (for example, `192.119.172.69:80`). Extract the IPv4 part after the app has been created:

```sh
curl -fsS -H "AccessKey: ${BUNNY_API_KEY}" \
  "${API}/apps/${APP_ID}/endpoints" \
  | jq -r '.items[] | select(.displayName == "veilid-anycast") | .publicHost | split(":")[0]'
```

Create a DNS A record for `DOMAIN` with the returned IPv4 address. If the endpoint is not listed yet, wait for the deployment and query again. Then follow [Switch from staging to production](#switch-from-staging-to-production). The API schema and platform UI can change; confirm the returned image, selected region, endpoint, and 10 GB volume before exposing the service.

## Restart the app via the Bunny API

Use this when you want to restart the running app without changing its configuration. Bunny's [Restart Application API](https://bunny.net/docs/api-reference/magic-containers/applications/restart-application) triggers a restart of **all pods** for the app and requires an API key with the `MagicContainers.Update` permission. Expect a brief interruption while the pod is recreated; the persistent `/data` volume should remain attached.

This is different from `POST /apps/${APP_ID}/deploy`, which applies a changed app configuration. A restart does not fix incorrect DNS, port mappings, readiness settings, or an inaccessible ACME challenge. For initial certificate issuance, keep Bunny readiness on HTTP GET `/healthz` at container port 8080; use `/readyz` only to verify full readiness after the certificate is installed and Veilid has started.

The following uses `BUNNY_API_KEY`, `API`, and `APP_ID` from the API recipe above:

```sh
: "${BUNNY_API_KEY:?Set BUNNY_API_KEY first}"
: "${APP_ID:?Set APP_ID first}"
API="${API:-https://api.bunny.net/mc}"

curl -fsS -X POST "${API}/apps/${APP_ID}/restart" \
  -H "AccessKey: ${BUNNY_API_KEY}"
```

A successful response means Bunny accepted the restart request. Follow the app's system/application logs and confirm `/healthz` is responding while the certificate worker runs; after issuance, `/readyz` should report full readiness.

## Switch from staging to production

Do this only after the staging deployment is healthy and the public hostname resolves to the Anycast IPv4 address. A staging certificate is intentionally not trusted by normal clients. The production certificate is requested automatically after `ACME_STAGING` is changed to `false`. Staging and production ACME accounts and certificates use separate directories, so they do not overwrite each other. Keep the existing `/data` volume attached throughout the change; it also holds the Veilid node identity.

### In the Bunny dashboard

1. Open the app and edit the container environment variables.
2. Change only `ACME_STAGING` from `true` to `false`; preserve `DOMAIN`, `ACME_EMAIL`, and any custom values.
3. Save/redeploy the container and confirm the same persistent volume remains mounted at `/data`.
4. Wait for the production certificate request to succeed; then confirm `/readyz` returns `ready` and logs show certificate installation and `Starting veilid-server`. Keep Bunny's routing readiness probe on `/healthz`; it is intentionally independent of certificate state. The container can get stuck on this step (for example due to DNS updates not being propagated): If that happens, restart the container and check that `/readyz` returns `ready`. 
5. Verify the production TLS certificate using the check below.

### Through the Bunny API

The environment update endpoint takes a JSON object mapping variable names to string values. **It replaces the complete environment-variable set**, so include every variable you want to retain. The example below keeps the defaults used in the API recipe above.

```sh
APP_JSON="$(curl -fsS -H "AccessKey: ${BUNNY_API_KEY}" "${API}/apps/${APP_ID}")"
CONTAINER_ID="$(jq -er '.containerTemplates[] | select(.name == "veilid") | .id' <<<"${APP_JSON}")"

ENV_JSON="$(jq -nc \
  --arg domain "${DOMAIN}" --arg email "${ACME_EMAIL}" \
  '{DOMAIN:$domain,ACME_EMAIL:$email,ACME_STAGING:"false",STORAGE_LIMIT_MB:"9000",ENABLE_UDP:"true",VEILID_LOG_LEVEL:"info",RENEW_CHECK_SECONDS:"43200",CERT_RETRY_SECONDS:"300"}')"

curl -fsS -X PUT "${API}/apps/${APP_ID}/containers/${CONTAINER_ID}/env" \
  -H "AccessKey: ${BUNNY_API_KEY}" -H 'Content-Type: application/json' \
  --data-binary "${ENV_JSON}"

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

## References

- Bunny Magic Containers deploy and API docs: https://bunny.net/docs/magic-containers/deploy and https://bunny.net/docs/api-reference/magic-containers/overview
- Bunny Magic Containers [List Regions API](https://bunny.net/docs/api-reference/magic-containers/regions/list-regions) documents the `limit` and `nextCursor` query parameters.
- Bunny regions, endpoints, volumes, health checks, console, and limits: https://bunny.net/docs/magic-containers/regions, https://bunny.net/docs/magic-containers/endpoints, https://bunny.net/docs/magic-containers/persistent-volumes, https://bunny.net/docs/magic-containers/health-checks, https://bunny.net/docs/magic-containers/console, https://bunny.net/docs/magic-containers/limits
- Veilid CLI usage: https://veilid.gitlab.io/developer-book/admin/cli.html
