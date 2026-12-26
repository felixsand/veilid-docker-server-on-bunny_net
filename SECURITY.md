# Security policy

This image exposes a public peer-to-peer node and an HTTP-01 challenge listener.
Please do not include node keys, TLS private keys, ACME account data, API keys,
or sensitive logs in public issues.

Report vulnerabilities through the repository host's private vulnerability
reporting feature. Repository maintainers should enable that feature and add a
monitored security contact before public release.

## Deployment safeguards

- Use one instance in one region. Do not clone or autoscale the volume-backed
  node identity or ACME state.
- Restrict access to the Bunny account, image registry, and mounted volume.
- Keep an encrypted, access-controlled backup of `/data`; it contains the
  node identity, protected-store files, TLS key, and ACME account state.
- Veilid protected-store key material is stored on disk in this headless Linux
  setup. Bunny volume encryption is not a substitute for access control or
  encrypted backups.
- Keep port 80 reachable for HTTP-01. Expose only the listed service ports;
  do not expose Veilid's local client API.
- Test certificate issuance against staging before switching to production.
- Rebuild regularly and review upstream Veilid and Debian security advisories.
