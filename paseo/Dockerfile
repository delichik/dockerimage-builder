# syntax=docker/dockerfile:1.7
#
# Paseo daemon/web UI + Node 24 + DeepSeek Harness (DSH).
#
# The GitHub Actions workflow resolves the latest Paseo, DSH and
# paseo-dsh-direct versions on every manual run and passes them as build args.
# Local builds default to the versions that were latest when this file was
# written; override the args below to build against other versions.

ARG PASEO_IMAGE=ghcr.io/getpaseo/paseo:0.22.0
ARG NODE_IMAGE=node:24.22.3-bookworm-slim

FROM ${NODE_IMAGE} AS node24
FROM ${PASEO_IMAGE}

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG PASEO_VERSION=0.22.0
ARG DSH_VERSION=latest
ARG DSH_COMPAT_PREFIX=0.3.
ARG PASEO_DSH_PLUGIN_ID=paseo-dsh-direct
ARG PASEO_DSH_PLUGIN_VERSION=0.3.2

LABEL org.opencontainers.image.title="Paseo + DeepSeek Harness" \
      org.opencontainers.image.description="Official Paseo daemon/web UI with Node 24 and an auto-updating, persistently cached DeepSeek Harness provider" \
      org.opencontainers.image.version="paseo-${PASEO_VERSION}-dsh-${DSH_VERSION}"

# Keep the child image as root: the official Paseo entrypoint uses root only
# for first-run directory setup and then drops the daemon to the paseo user.
# hadolint ignore=DL3002,DL3066
USER root

# DSH 0.3.x requires Node ^24.22.3 || >=26.13.1. Official Paseo 0.22.0 ships
# Node 22.24.0. Paseo's runtime lives in /opt/paseo; replace only /usr/local
# with the official Node 24 toolchain. Paseo supports Node >=22.16.0 and its
# native dependencies (including node-pty 1.2) use N-API.
COPY --from=node24 /usr/local /usr/local

RUN set -eux; \
    node -e 'const v=process.versions.node.split(".").map(Number); const ok=(v[0]===24 && (v[1]>22 || (v[1]===22 && v[2]>=3))) || v[0]>26 || (v[0]===26 && (v[1]>13 || (v[1]===13 && v[2]>=1))); if(!ok){ console.error("Node "+process.versions.node+" does not satisfy DSH engines ^24.22.3 || >=26.13.1"); process.exit(1); } console.log("Node "+process.versions.node+" satisfies DSH engines");'; \
    npm --version; \
    ln -sfn /opt/paseo/packages/cli/bin/paseo /usr/local/bin/paseo; \
    test -x /usr/local/bin/paseo; \
    test -x /usr/local/bin/paseo-docker-entrypoint; \
    test -f /etc/paseo-server-entry; \
    actual_version="$(paseo --version 2>/dev/null | tail -n 1 | tr -d '\r"[:space:]')"; \
    echo "Paseo ${actual_version}"; \
    test "${actual_version}" = "${PASEO_VERSION}"; \
    install -d -o paseo -g paseo -m 0755 /opt/dsh /home/paseo/.dsh

COPY --chmod=0755 scripts/ /opt/paseo-dsh/

# Install the requested DSH version once at image build time as a seed. The
# entrypoint copies this seed into an empty persistent SDK directory without
# touching the network. Runtime updates still resolve DSH_VERSION (default:
# latest) and only download when a newer compatible version exists.
RUN set -eux; \
    gosu paseo env \
      DSH_SDK_DIR=/opt/dsh \
      DSH_VERSION="${DSH_VERSION}" \
      DSH_COMPAT_PREFIX="${DSH_COMPAT_PREFIX}" \
      /opt/paseo-dsh/dsh-update.sh; \
    mv /opt/dsh /opt/paseo-dsh/seed-dsh; \
    install -d -o paseo -g paseo -m 0755 /opt/dsh; \
    rm -rf /opt/paseo-dsh/seed-dsh/.npm-cache /opt/paseo-dsh/seed-dsh/.staging; \
    test -x /opt/paseo-dsh/seed-dsh/current/bin/dsh; \
    /opt/paseo-dsh/seed-dsh/current/bin/dsh --version

ENV DSH_SDK_DIR=/opt/dsh \
    DSH_HOME=/home/paseo/.dsh \
    DSH_SEED_DIR=/opt/paseo-dsh/seed-dsh \
    DSH_VERSION=latest \
    DSH_COMPAT_PREFIX=${DSH_COMPAT_PREFIX} \
    PASEO_DSH_PLUGIN_ID=${PASEO_DSH_PLUGIN_ID} \
    PASEO_DSH_PLUGIN_VERSION=${PASEO_DSH_PLUGIN_VERSION} \
    PASEO_DSH_EXECUTABLE=/opt/dsh/current/bin/dsh \
    PATH=/opt/dsh/current/bin:${PATH} \
    npm_config_cache=/opt/dsh/.npm-cache \
    npm_config_update_notifier=false

WORKDIR /workspace
EXPOSE 6767

ENTRYPOINT ["/usr/bin/tini", "--", "/opt/paseo-dsh/entrypoint.sh"]
