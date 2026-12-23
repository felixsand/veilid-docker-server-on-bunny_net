# Veilid server node with a Let's Encrypt certificate (HTTP-01 via webroot) for Bunny.net Magic Containers.
FROM debian:bookworm-slim

# Pin both the Veilid .deb and its SHA-256 checksum. See README "Build the image".
ARG VEILID_DEB_URL
ARG VEILID_DEB_SHA256
ARG ACME_SH_VERSION=3.0.7

ENV DEBIAN_FRONTEND=noninteractive \
    ACME_SH=/opt/acme.sh/acme.sh \
    ACME_HOME=/data/acme \
    ACME_WEBROOT=/data/acme-webroot \
    TLS_DIR=/data/tls \
    VEILID_DIR=/data/veilid \
    TEMPLATE=/etc/veilid/veilid-server.conf.template

# socat serves port 80 (health check and ACME challenge files).
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gettext-base openssl socat \
 && rm -rf /var/lib/apt/lists/*

# Install veilid-server from a checksum-verified package.
RUN test -n "$VEILID_DEB_URL" && test -n "$VEILID_DEB_SHA256" \
 && curl -fsSL "$VEILID_DEB_URL" -o /tmp/veilid.deb \
 && echo "$VEILID_DEB_SHA256  /tmp/veilid.deb" | sha256sum -c - \
 && apt-get update \
 && apt-get install -y --no-install-recommends /tmp/veilid.deb \
 && rm -rf /tmp/veilid.deb /var/lib/apt/lists/*

# Install acme.sh from a pinned release.
RUN curl -fsSL "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${ACME_SH_VERSION}.tar.gz" \
    | tar -xz -C /opt \
 && mv "/opt/acme.sh-${ACME_SH_VERSION}" /opt/acme.sh \
 && chmod +x /opt/acme.sh/acme.sh

COPY veilid-server.conf.template /etc/veilid/veilid-server.conf.template
COPY http-handler.sh /usr/local/bin/http-handler.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/http-handler.sh \
 && mkdir -p /data

# 80 serves /healthz and ACME challenges (always on). 5150 is the Veilid peer and WebSocket port.
# 443 is only used once WSS is enabled.
EXPOSE 80/tcp 5150/tcp 5150/udp 443/tcp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
