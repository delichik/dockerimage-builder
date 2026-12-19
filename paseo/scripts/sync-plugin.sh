#!/usr/bin/env bash
# Keep the paseo-dsh-direct plugin in this container aligned with the version
# baked into the image. Paseo must be running; the entrypoint calls this as
# the paseo user once /api/health succeeds.
set -Eeuo pipefail

PLUGIN_ID="${PASEO_DSH_PLUGIN_ID:-paseo-dsh-direct}"
PLUGIN_VERSION="${PASEO_DSH_PLUGIN_VERSION:-0.3.2}"
LISTEN="${PASEO_LISTEN:-0.0.0.0:6767}"
PORT="${LISTEN##*:}"
if [[ ! "$PORT" =~ ^[0-9]+$ ]]; then
  PORT=6767
fi
HOST="127.0.0.1:${PORT}"

log() { printf '[paseo-plugin] %s\n' "$*"; }
warn() { printf '[paseo-plugin] WARNING: %s\n' "$*" >&2; }
fail() { printf '[paseo-plugin] ERROR: %s\n' "$*" >&2; exit 1; }

paseo_remote() {
  paseo --host "$HOST" "$@"
}

# Output: present|version|enabled|status
read_plugin_state() {
  local raw state
  raw="$(paseo_remote plugin ls "$PLUGIN_ID" --json 2>/dev/null || true)"
  state="$(printf '%s' "$raw" | node -e '
let raw = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => { raw += chunk; });
process.stdin.on("end", () => {
  let items = [];
  try {
    const parsed = JSON.parse(raw);
    items = Array.isArray(parsed) ? parsed : [parsed];
  } catch {}
  const row = items.find((item) => item && item.id === process.argv[1]);
  if (!row) {
    process.stdout.write("false|-|false|missing\n");
    return;
  }
  const version =
    row.installation && row.installation.currentRevision
      ? String(row.installation.currentRevision)
      : "-";
  const enabled = row.enabled === true ? "true" : "false";
  const status = String(row.status || "unknown").replace(/[^a-z0-9_-]/gi, "_");
  process.stdout.write(`true|${version}|${enabled}|${status}\n`);
});
' "$PLUGIN_ID" 2>/dev/null || true)"
  printf '%s\n' "${state:-false|-|false|missing}"
}

load_state() {
  local state
  state="$(read_plugin_state)"
  IFS='|' read -r present installed_version enabled status <<< "$state" || true
  present="${present:-false}"
  installed_version="${installed_version:--}"
  enabled="${enabled:-false}"
  status="${status:-unknown}"
}

log "checking Paseo plugin ${PLUGIN_ID} (desired ${PLUGIN_VERSION})"
load_state

if [[ "$present" != "true" ]]; then
  log "installing npm:${PLUGIN_ID}@${PLUGIN_VERSION}"
  if ! paseo_remote plugin install "npm:${PLUGIN_ID}@${PLUGIN_VERSION}" --json >/dev/null; then
    fail "could not install npm:${PLUGIN_ID}@${PLUGIN_VERSION}"
  fi
  load_state
elif [[ "$installed_version" != "$PLUGIN_VERSION" ]]; then
  if [[ "$installed_version" == "-" ]]; then
    fail "plugin ${PLUGIN_ID} is not an npm-managed installation; remove/reinstall it or publish a matching image"
  fi
  log "updating ${PLUGIN_ID}: ${installed_version} -> ${PLUGIN_VERSION}"
  if ! paseo_remote plugin update "$PLUGIN_ID" --version "$PLUGIN_VERSION" --yes --json >/dev/null; then
    fail "could not update ${PLUGIN_ID} to ${PLUGIN_VERSION}"
  fi
  load_state
fi

if [[ "$present" != "true" || "$installed_version" != "$PLUGIN_VERSION" ]]; then
  fail "plugin state is unexpected after sync (present=${present}, version=${installed_version}, desired=${PLUGIN_VERSION})"
fi

if [[ "$enabled" != "true" ]]; then
  log "enabling plugin ${PLUGIN_ID}"
  if ! paseo_remote plugin enable "$PLUGIN_ID" --json >/dev/null; then
    fail "could not enable plugin ${PLUGIN_ID}"
  fi
  load_state
fi

if [[ "$status" != "running" ]]; then
  log "plugin ${PLUGIN_ID} status is ${status}; attempting reload"
  if ! paseo_remote plugin reload "$PLUGIN_ID" --json >/dev/null; then
    warn "plugin reload failed"
  fi
  load_state
fi

if [[ "$installed_version" == "$PLUGIN_VERSION" && "$enabled" == "true" && "$status" == "running" ]]; then
  log "plugin ${PLUGIN_ID}@${installed_version} is running; no changes needed"
  exit 0
fi

fail "plugin ${PLUGIN_ID}@${installed_version} is not running (enabled=${enabled}, status=${status}); inspect: paseo --host ${HOST} plugin logs ${PLUGIN_ID}"
