# syntax=docker/dockerfile:1

ARG BLOOD_VERSION=0.0.26

FROM ubuntu:24.04 AS builder

ARG BLOOD_VERSION
ENV DEBIAN_FRONTEND=noninteractive \
    BLOOD_HOME=/root/.blood \
    PATH="/root/.blood/bin:${PATH}"

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        clang \
        curl \
        git \
        lld \
    && rm -rf /var/lib/apt/lists/*

COPY tools/ci/install-blood.sh /tmp/install-blood.sh
RUN chmod +x /tmp/install-blood.sh \
    && BLOOD_VERSION="${BLOOD_VERSION}" /tmp/install-blood.sh \
    && rm -f /tmp/install-blood.sh

WORKDIR /src

COPY workspace.blood package.lock ./
COPY pkg/ ./pkg/
COPY cli/ ./cli/
COPY vendor/fx-blood/core/ ./vendor/fx-blood/core/
COPY vendor/sap/ ./vendor/sap/

RUN blood pkg fetch \
    && mkdir -p /out \
    && blood build rp_cli.main --lto thin --opt 3 -o /out/rpce-blood \
    && chmod 0755 /out/rpce-blood

FROM ubuntu:24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive \
    REPOPROMPT_STATE_DIR=/state

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        git \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 rpce \
    && useradd --uid 10001 --gid 10001 --create-home --home-dir /home/rpce --shell /usr/sbin/nologin rpce \
    && mkdir -p /workspace /state \
    && chown -R rpce:rpce /workspace /state

COPY --from=builder /out/rpce-blood /usr/local/bin/rpce-blood
COPY LICENSE NOTICE /usr/share/doc/rpce-blood/

LABEL org.opencontainers.image.title="rpce-blood" \
      org.opencontainers.image.description="Pure Blood RepoPrompt CE backend, dual-era MCP stdio server, and CLI" \
      org.opencontainers.image.source="https://github.com/dsebban/rpce-blood" \
      org.opencontainers.image.url="https://github.com/dsebban/rpce-blood" \
      org.opencontainers.image.licenses="Apache-2.0"

USER rpce:rpce
WORKDIR /workspace

ENTRYPOINT ["/usr/local/bin/rpce-blood"]
CMD ["--backend", "headless"]
