FROM --platform=linux/amd64 debian:bookworm-slim
ENV DEBIAN_FRONTEND=noninteractive

# Pinned AMD64 releases. Hashes match downloads used for this project; they have
# not been independently checked against authenticated upstream release metadata.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gettext-base openssl socat \
 && curl -fsSL https://packages.veilid.net/apt/pool/stable/main/veilid-server-0.6.0_amd64.deb -o /tmp/veilid-server.deb \
 && echo '3070643902de2002918be5f33a0837468a7064d5fdee9bbd0b78f1a70044c8af  /tmp/veilid-server.deb' | sha256sum -c - \
 && curl -fsSL https://packages.veilid.net/apt/pool/stable/main/veilid-cli-0.6.0_amd64.deb -o /tmp/veilid-cli.deb \
 && echo '7af352bcfb632829b35a49462394fc088711cdd22bb63245d6c0a7d550e4c92d  /tmp/veilid-cli.deb' | sha256sum -c - \
 && apt-get install -y --no-install-recommends /tmp/veilid-server.deb /tmp/veilid-cli.deb \
 && rm -rf /tmp/veilid-server.deb /tmp/veilid-cli.deb /var/lib/apt/lists/*

# This version is retained from the tested deployment. Its release archive is
# not authenticated here: see the supply-chain notes in README.md.
RUN curl -fsSL https://github.com/acmesh-official/acme.sh/archive/refs/tags/3.0.7.tar.gz -o /tmp/acme.tar.gz \
 && tar -xzf /tmp/acme.tar.gz -C /opt \
 && mv /opt/acme.sh-3.0.7 /opt/acme.sh \
 && chmod +x /opt/acme.sh/acme.sh \
 && rm /tmp/acme.tar.gz

ENV ACME_SH=/opt/acme.sh/acme.sh \
    TEMPLATE=/etc/veilid/veilid-server.conf.template
COPY veilid-server.conf.template /etc/veilid/veilid-server.conf.template
COPY http-handler.sh /usr/local/bin/http-handler.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/http-handler.sh
EXPOSE 80/tcp 5150/tcp 5150/udp 8443/tcp
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
