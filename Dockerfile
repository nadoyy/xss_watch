FROM debian:bookworm-slim

ARG DALFOX_VERSION=3.3.0
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl jq tzdata \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) a=x86_64 ;; \
      arm64) a=aarch64 ;; \
      *) echo "unsupported arch $arch"; exit 1 ;; \
    esac; \
    url="https://github.com/hahwul/dalfox/releases/download/v${DALFOX_VERSION}/dalfox-v${DALFOX_VERSION}-linux-${a}-musl.tar.gz"; \
    mkdir -p /tmp/dx; \
    curl -fsSL "$url" -o /tmp/dalfox.tar.gz; \
    tar -xzf /tmp/dalfox.tar.gz -C /tmp/dx; \
    install -m755 "$(find /tmp/dx -type f -name dalfox | head -n1)" /usr/local/bin/dalfox; \
    rm -rf /tmp/dx /tmp/dalfox.tar.gz; \
    dalfox --version

WORKDIR /app
COPY entrypoint.sh /app/entrypoint.sh
COPY targets.tx[t] /app/
RUN chmod +x /app/entrypoint.sh

ENTRYPOINT ["/app/entrypoint.sh"]
