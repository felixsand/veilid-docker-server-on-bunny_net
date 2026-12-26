# syntax=docker/dockerfile:1
# linux/amd64 only: Bunny Magic Containers supports AMD64 images.
FROM --platform=linux/amd64 debian:bookworm-slim@sha256:89752e4ca018819124905ecbc6990f385c0e2aab3b7cf7ccb104d7ad3fc5ab5b

ARG VEILID_VERSION=0.6.0
LABEL org.opencontainers.image.title="Veilid Server"
LABEL org.opencontainers.image.description="A minimal, persistent Veilid headless node with WSS and HTTP-01 TLS renewal"
LABEL org.opencontainers.image.version="1.0.0"
LABEL org.opencontainers.image.licenses="MIT AND MPL-2.0"

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl gettext-base openssl certbot socat; \
    curl -fsSL "https://packages.veilid.net/apt/pool/stable/main/veilid-server-${VEILID_VERSION}_amd64.deb" \
      -o /tmp/veilid-server.deb; \
    echo "3070643902de2002918be5f33a0837468a7064d5fdee9bbd0b78f1a70044c8af  /tmp/veilid-server.deb" | sha256sum -c -; \
    curl -fsSL "https://packages.veilid.net/apt/pool/stable/main/veilid-cli-${VEILID_VERSION}_amd64.deb" \
      -o /tmp/veilid-cli.deb; \
    echo "7af352bcfb632829b35a49462394fc088711cdd22bb63245d6c0a7d550e4c92d  /tmp/veilid-cli.deb" | sha256sum -c -; \
    apt-get install -y --no-install-recommends /tmp/veilid-server.deb /tmp/veilid-cli.deb; \
    command -v veilid-cli; \
    apt-get purge -y --auto-remove curl; \
    rm -f /tmp/veilid-server.deb /tmp/veilid-cli.deb; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /data; \
    chown veilid:veilid /data

COPY --chown=0:0 veilid-server.conf.template /etc/veilid/veilid-server.conf.template
COPY --chown=0:0 entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chown=0:0 http-handler.sh /usr/local/bin/http-handler.sh
RUN chmod 0555 /usr/local/bin/entrypoint.sh /usr/local/bin/http-handler.sh \
    && chmod 0444 /etc/veilid/veilid-server.conf.template

ENV TEMPLATE=/etc/veilid/veilid-server.conf.template \
    STORAGE_LIMIT_MB=9000 \
    ENABLE_UDP=true \
    VEILID_LOG_LEVEL=info \
    ACME_STAGING=true

WORKDIR /data
USER veilid:veilid

# HTTP-01 and health checks use unprivileged 8080 inside the container.
EXPOSE 8080/tcp 5150/tcp 5150/udp 8443/tcp

HEALTHCHECK --interval=30s --timeout=5s --start-period=20m --retries=3 \
  CMD python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).read()" || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
