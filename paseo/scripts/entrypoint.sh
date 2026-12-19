#!/usr/bin/env bash
# Container startup: persistent directories -> seed/check/update DSH -> start
# the official Paseo entrypoint in the background -> install/sync the DSH
# provider plugin once Paseo's HTTP health endpoint is ready.
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OFFICIAL_ENTRYPOINT="/usr/local/bin/paseo-docker-entrypoint"

log() { printf '[paseo-dsh] %s\n' "$*"; }
warn() { printf '[paseo-dsh] WARNING: %s\n' "$*" >&2; }

export HOME="${HOME:-/home/paseo}"
export PASEO_HOME="${PASEO_HOME:-${HOME}/.paseo}"
export DSH_HOME="${DSH_HOME:-${HOME}/.dsh}"
export DSH_SDK_DIR="${DSH_SDK_DIR:-/opt/dsh}"
export DSH_SEED_DIR="${DSH_SEED_DIR:-/opt/paseo-dsh/seed-dsh}"
export PASEO_LISTEN="${PASEO_LISTEN:-0.0.0.0:6767}"
export PASEO_DSH_EXECUTABLE="${PASEO_DSH_EXECUTABLE:-/opt/dsh/current/bin/dsh}"
export PATH="/opt/dsh/current/bin:${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"

# Preserve the official entrypoint's `docker run IMAGE COMMAND...` behaviour.
if [[ "$#" -gt 0 ]]; then
  exec "$OFFICIAL_ENTRYPOINT" "$@"
fi

run_as_paseo() {
  if [[ "$(id -u)" == "0" ]]; then
    gosu paseo "$@"
  else
    "$@"
  fi
}

ensure_dir() {
  local dir="$1" owner
  mkdir -p -- "$dir"
  if [[ "$(id -u)" == "0" ]]; then
    owner="$(stat -c '%u' -- "$dir")"
    if [[ "$owner" == "0" ]]; then
      chown -R paseo:paseo -- "$dir"
    fi
  fi
}

ensure_dir "$HOME"
ensure_dir "$PASEO_HOME"
ensure_dir "$DSH_HOME"
ensure_dir "$DSH_SDK_DIR"
ensure_dir /workspace

# The image carries the DSH version that was current when it was built. Copy
# that seed on first use so a brand-new/empty SDK directory needs no download.
# Existing SDK directories are left alone and handled by dsh-update.sh.
if [[ ! -e "$DSH_SDK_DIR/current" && ! -L "$DSH_SDK_DIR/current" \
      && -x "$DSH_SEED_DIR/current/bin/dsh" ]]; then
  log "initializing empty DSH SDK directory ${DSH_SDK_DIR} from the image seed (no download)"
  if run_as_paseo cp -a "$DSH_SEED_DIR/." "$DSH_SDK_DIR/"; then
    log "DSH seed copied; the automatic update check runs next"
  else
    warn "could not copy the DSH seed; the updater will try to download DSH"
  fi
fi

if ! run_as_paseo "$SCRIPT_DIR/dsh-update.sh"; then
  log "ERROR: DSH is not available; refusing to start Paseo without DSH" >&2
  exit 1
fi

log "ensuring Paseo plugins are enabled for this container"
if ! run_as_paseo paseo daemon config set pluginsEnabled true --home "$PASEO_HOME" --json >/dev/null; then
  warn "could not set pluginsEnabled=true; Paseo will keep running but the DSH provider may be unavailable"
fi

log "starting Paseo daemon (plugins are synced after /api/health is ready)"
"$OFFICIAL_ENTRYPOINT" "$@" &
paseo_pid=$!
stopping=0

forward_term() {
  stopping=1
  if kill -0 "$paseo_pid" 2>/dev/null; then
    log "shutdown requested; forwarding TERM to Paseo (PID ${paseo_pid})"
    kill -TERM "$paseo_pid" 2>/dev/null || true
  fi
}
trap forward_term TERM INT

health_port="${PASEO_LISTEN##*:}"
if [[ ! "$health_port" =~ ^[0-9]+$ ]]; then
  health_port=6767
fi
health_url="http://127.0.0.1:${health_port}/api/health"
ready=0

for ((attempt = 1; attempt <= 90; attempt++)); do
  if ((stopping)); then
    break
  fi
  if ! kill -0 "$paseo_pid" 2>/dev/null; then
    warn "Paseo exited before its health check passed"
    break
  fi
  if curl -fsS --max-time 2 "$health_url" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 1 || true
done

if ((ready)); then
  if ! run_as_paseo "$SCRIPT_DIR/sync-plugin.sh"; then
    warn "DSH plugin sync failed; Paseo keeps running. Check the log above and restart the container to retry."
  fi
elif (( ! stopping )); then
  warn "Paseo health check did not pass within 90s; skipping DSH plugin sync. Restart the container to retry."
fi

status=0
while true; do
  set +e
  wait "$paseo_pid"
  status=$?
  set -e
  if ! kill -0 "$paseo_pid" 2>/dev/null; then
    break
  fi
done

exit "$status"
