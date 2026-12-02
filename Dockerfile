# syntax=docker/dockerfile:1
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Home Inventory: server + Flutter web build in one small image.
#   docker build -t home-inventory .
#   docker buildx build --platform linux/amd64,linux/arm64 -t home-inventory .
#
# Build context must be the repository root (needs both server/ and app/).

ARG RUST_VERSION=1.100.1
ARG FLUTTER_VERSION=3.47.7

# ---------------------------------------------------------------------------
# 1. Rust server. Always runs on the build host's native arch and cross-compiles
#    for $TARGETARCH (fast multi-arch builds, no qemu for the compiler).
#    glibc (not musl) on purpose: the server tunes glibc malloc (see main.rs).
# ---------------------------------------------------------------------------
FROM --platform=$BUILDPLATFORM rust:${RUST_VERSION}-bookworm AS server
ARG TARGETARCH
ARG BUILDARCH
WORKDIR /src/server

RUN set -eux; \
    case "$TARGETARCH" in \
      amd64) echo x86_64-unknown-linux-gnu > /rust-target ;; \
      arm64) echo aarch64-unknown-linux-gnu > /rust-target ;; \
      *) echo "unsupported TARGETARCH=$TARGETARCH" >&2; exit 1 ;; \
    esac; \
    if [ "$TARGETARCH" != "$BUILDARCH" ]; then \
      case "$TARGETARCH" in \
        amd64) pkg=gcc-x86-64-linux-gnu ;; \
        arm64) pkg=gcc-aarch64-linux-gnu ;; \
      esac; \
      apt-get update; apt-get install -y --no-install-recommends "$pkg"; \
      rm -rf /var/lib/apt/lists/*; \
    fi; \
    rustup target add "$(cat /rust-target)"

# Cross-compilation environment (harmless when building natively).
ENV CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
    CC_aarch64_unknown_linux_gnu=aarch64-linux-gnu-gcc \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc

# Dependency-caching layer: build with stub sources first, so editing server
# code does not re-download and recompile every crate.
COPY server/Cargo.toml server/Cargo.lock ./
RUN set -eux; \
    # Native builds must use the plain `cc`, not the cross-prefixed one.
    if [ "$TARGETARCH" = "$BUILDARCH" ]; then \
      unset CC_aarch64_unknown_linux_gnu CC_x86_64_unknown_linux_gnu; \
    fi; \
    mkdir src; echo 'fn main() {}' > src/main.rs; : > src/lib.rs; \
    cargo build --release --locked --target "$(cat /rust-target)" || true

COPY server/migrations ./migrations
COPY server/src ./src
RUN set -eux; \
    touch src/main.rs src/lib.rs; \
    cargo build --release --locked --target "$(cat /rust-target)"; \
    install -D "target/$(cat /rust-target)/release/home-inventory-server" /out/home-inventory-server

# ---------------------------------------------------------------------------
# 2. Flutter web (wasm). The cirruslabs/flutter image has no 3.47.x tag, so
#    the pinned SDK is cloned from the official repo.
# ---------------------------------------------------------------------------
FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS web
ARG FLUTTER_VERSION
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates git curl unzip xz-utils libglu1-mesa \
    && rm -rf /var/lib/apt/lists/*
ENV FLUTTER_ROOT=/opt/flutter \
    PATH=/opt/flutter/bin:$PATH \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true \
    TAR_OPTIONS=--no-same-owner
RUN git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git "$FLUTTER_ROOT" \
    && git config --global --add safe.directory "$FLUTTER_ROOT" \
    && flutter config --no-analytics --enable-web \
    && flutter precache --web

WORKDIR /src/app
COPY app/pubspec.yaml app/pubspec.lock ./
RUN flutter pub get
COPY app/ ./
# drift codegen output is committed, but regenerate to be safe (same as CI).
RUN flutter pub get && dart run build_runner build --delete-conflicting-outputs
# drift web needs web/sqlite3.wasm and web/drift_worker.js (committed to the repo).
RUN test -f web/sqlite3.wasm && test -f web/drift_worker.js \
    && flutter build web --release --wasm

# ---------------------------------------------------------------------------
# 3. Tiny static busybox, only used for the container HEALTHCHECK (wget).
# ---------------------------------------------------------------------------
FROM busybox:1.37.0-musl AS busybox

# ---------------------------------------------------------------------------
# 4. Runtime: distroless cc (glibc + libgcc + CA certificates), non-root.
#    CA certs are needed: the server calls Open Food Facts over HTTPS and
#    reqwest/rustls verifies against the system trust store.
# ---------------------------------------------------------------------------
FROM gcr.io/distroless/cc-debian12:nonroot
ARG SOURCE_URL_LABEL=https://github.com/OWNER/REPO
LABEL org.opencontainers.image.title="home-inventory" \
      org.opencontainers.image.description="Self-hosted home food inventory server with web app" \
      org.opencontainers.image.licenses="AGPL-3.0-or-later" \
      org.opencontainers.image.source="${SOURCE_URL_LABEL}" \
      org.opencontainers.image.url="${SOURCE_URL_LABEL}"

COPY --from=server /out/home-inventory-server /usr/local/bin/home-inventory-server
COPY --from=web /src/app/build/web /web
COPY --from=busybox /bin/busybox /busybox

ENV WEB_DIR=/web \
    BIND=0.0.0.0:8080 \
    RUST_LOG=info
USER nonroot:nonroot
EXPOSE 8080
# Note: podman builds OCI images by default, which drop HEALTHCHECK; use
# `podman build --format docker`, or rely on the compose-file healthcheck.
# TODO(coordinator): a `home-inventory-server --healthcheck` subcommand would
# let us drop the busybox copy.
HEALTHCHECK --interval=30s --timeout=3s --start-period=20s --retries=3 \
  CMD ["/busybox", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]
ENTRYPOINT ["/usr/local/bin/home-inventory-server"]
