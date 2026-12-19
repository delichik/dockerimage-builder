#!/usr/bin/env bash
# Download, reuse or update DSH under a persistent SDK directory.
#
# Run as the paseo user: by the image build, and again by the entrypoint on
# every container start. DSH_VERSION may be "latest" or an exact version.
#
# Exit status:
#   0     a usable DSH is active (including registry-down/update-failure cases
#         where an already-installed version can be kept)
#   != 0  no usable DSH exists and the requested version could not be installed
set -Eeuo pipefail

readonly PACKAGE="@deepseek-ai/dsh"
readonly SDK_DIR="${DSH_SDK_DIR:-/opt/dsh}"
readonly REQUESTED="${DSH_VERSION:-latest}"
readonly COMPAT_PREFIX="${DSH_COMPAT_PREFIX:-0.3.}"
readonly VERSIONS_DIR="${SDK_DIR}/versions"
readonly STAGING_DIR="${SDK_DIR}/.staging"
readonly CURRENT_LINK="${SDK_DIR}/current"
readonly NPM_CACHE_DIR="${SDK_DIR}/.npm-cache"

log() { printf '[dsh-update] %s\n' "$*"; }
warn() { printf '[dsh-update] WARNING: %s\n' "$*" >&2; }
fail() { printf '[dsh-update] ERROR: %s\n' "$*" >&2; exit 1; }

# Semver as accepted by npm, without wildcards, path fragments or shell syntax.
readonly VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+([-.+][0-9A-Za-z.-]+)?$'

stage=""
cleanup() {
  if [[ -n "$stage" && -d "$stage" ]]; then
    rm -rf -- "$stage" 2>/dev/null || true
  fi
}
trap cleanup EXIT

matches_prefix() {
  [[ "$1" == "${COMPAT_PREFIX}"* ]]
}

install_complete() {
  local dir="$1" expected="$2" marker
  [[ -d "$dir" && -x "$dir/bin/dsh" && -f "$dir/.dsh-version" ]] || return 1
  marker="$(cat "$dir/.dsh-version" 2>/dev/null || true)"
  [[ "$marker" == "$expected" ]]
}

current_version() {
  local rel target marker
  rel="$(readlink "$CURRENT_LINK" 2>/dev/null || true)"
  [[ "$rel" == versions/* ]] || return 1
  target="${SDK_DIR}/${rel}"
  [[ -d "$target" && -x "$target/bin/dsh" && -f "$target/.dsh-version" ]] || return 1
  marker="$(cat "$target/.dsh-version" 2>/dev/null || true)"
  [[ -n "$marker" ]] || return 1
  printf '%s\n' "$marker"
}

switch_current() {
  local version="$1" tmp_link="${SDK_DIR}/.current.$$"
  rm -f -- "$tmp_link"
  ln -s "versions/${version}" "$tmp_link"
  mv -Tf -- "$tmp_link" "$CURRENT_LINK"
}

prune_versions() {
  local new_version="$1" old_rel="$2" kept_old="" dir name rel

  # Keep exactly one previous version for rollback, plus the new current.
  if [[ "$old_rel" == versions/* && "$old_rel" != "versions/${new_version}" && -d "${SDK_DIR}/${old_rel}" ]]; then
    kept_old="$old_rel"
  fi

  for dir in "$VERSIONS_DIR"/*; do
    [[ -d "$dir" ]] || continue
    name="${dir##*/}"
    rel="versions/${name}"
    if [[ "$name" == "$new_version" || "$rel" == "$kept_old" ]]; then
      continue
    fi
    log "removing older DSH version ${name}"
    rm -rf -- "$dir" || warn "could not remove older DSH version ${name}"
  done
}

if [[ "$REQUESTED" != "latest" && ! "$REQUESTED" =~ $VERSION_RE ]]; then
  fail "DSH_VERSION must be 'latest' or an exact version such as 0.3.0-rc.4; got '${REQUESTED}'"
fi
if [[ "$REQUESTED" != "latest" && -n "$COMPAT_PREFIX" ]] && ! matches_prefix "$REQUESTED"; then
  fail "DSH_VERSION=${REQUESTED} is outside DSH_COMPAT_PREFIX=${COMPAT_PREFIX}; update the plugin and prefix together"
fi

if ! mkdir -p -- "$VERSIONS_DIR" "$STAGING_DIR" "$NPM_CACHE_DIR"; then
  fail "cannot create persistent directories under ${SDK_DIR}"
fi
export npm_config_cache="$NPM_CACHE_DIR"
export npm_config_update_notifier=false

# A previous interrupted run may have left staging data. Only one container
# should write to a given SDK directory at a time.
for stale in "$STAGING_DIR"/*; do
  if [[ -d "$stale" ]]; then
    rm -rf -- "$stale" 2>/dev/null || true
  fi
done

existing_version="$(current_version 2>/dev/null || true)"
target="$REQUESTED"

if [[ "$REQUESTED" == "latest" ]]; then
  log "checking npm for ${PACKAGE}@latest"
  raw=""
  if ! raw="$(npm view "${PACKAGE}@latest" version --json \
      --fetch-retries=1 --fetch-timeout=30000 2>/dev/null)"; then
    if [[ -n "$existing_version" ]]; then
      warn "npm registry is unavailable; continuing with installed DSH ${existing_version}"
      exit 0
    fi
    fail "cannot resolve ${PACKAGE}@latest and no installed DSH is available"
  fi

  target="$(printf '%s\n' "$raw" | tail -n 1 | tr -d '\r"[:space:]')"
  if [[ ! "$target" =~ $VERSION_RE ]]; then
    if [[ -n "$existing_version" ]]; then
      warn "npm returned an unexpected version '${target}'; continuing with installed DSH ${existing_version}"
      exit 0
    fi
    fail "npm returned an unexpected version '${target}' and no installed DSH is available"
  fi

  if [[ -n "$COMPAT_PREFIX" ]] && ! matches_prefix "$target"; then
    if [[ -n "$existing_version" ]]; then
      warn "latest DSH is ${target}, outside DSH_COMPAT_PREFIX=${COMPAT_PREFIX}; keeping installed DSH ${existing_version}"
      exit 0
    fi
    fail "latest DSH is ${target}, outside DSH_COMPAT_PREFIX=${COMPAT_PREFIX}; pin a compatible version or update the plugin and prefix"
  fi
else
  log "using pinned DSH version ${target}"
fi

target_dir="${VERSIONS_DIR}/${target}"
target_rel="versions/${target}"
current_rel="$(readlink "$CURRENT_LINK" 2>/dev/null || true)"

if install_complete "$target_dir" "$target"; then
  if [[ "$current_rel" == "$target_rel" ]]; then
    log "DSH ${target} is already installed and active; skipping download"
    exit 0
  fi
  log "DSH ${target} is already installed; switching current without downloading"
  old_rel="$current_rel"
  if ! switch_current "$target"; then
    if [[ -n "$existing_version" ]]; then
      warn "could not activate cached DSH ${target}; keeping installed DSH ${existing_version}"
      exit 0
    fi
    fail "could not activate cached DSH ${target}"
  fi
  prune_versions "$target" "$old_rel"
  log "DSH ${target} is active at ${CURRENT_LINK} (no download needed)"
  exit 0
fi

if [[ -n "$existing_version" ]]; then
  log "DSH update available: ${existing_version} -> ${target}"
else
  log "first install of DSH ${target}"
fi

stage="$(mktemp -d "${STAGING_DIR}/${target}.XXXXXX")"
log "downloading ${PACKAGE}@${target}"

if ! npm install --global --prefix "$stage" \
    --no-audit --no-fund --fetch-retries=2 --fetch-timeout=60000 \
    --dangerously-allow-all-scripts \
    "${PACKAGE}@${target}"; then
  if [[ -n "$existing_version" ]]; then
    warn "failed to download DSH ${target}; keeping installed DSH ${existing_version}"
    exit 0
  fi
  fail "failed to download DSH ${target} and no installed DSH is available"
fi

staged_version=""
package_json="$stage/lib/node_modules/${PACKAGE}/package.json"
if [[ -x "$stage/bin/dsh" && -f "$package_json" ]]; then
  staged_version="$(node -p 'require(process.argv[1]).version' "$package_json" 2>/dev/null || true)"
fi

cli_version=""
if [[ -x "$stage/bin/dsh" ]]; then
  cli_version="$("$stage/bin/dsh" --version 2>/dev/null | tail -n 1 | tr -d '\r"[:space:]' || true)"
fi

if [[ "$staged_version" != "$target" || -z "$cli_version" || "$cli_version" != *"$target"* ]]; then
  if [[ -n "$existing_version" ]]; then
    warn "downloaded DSH ${target} failed validation (package='${staged_version}', cli='${cli_version}'); keeping installed DSH ${existing_version}"
    exit 0
  fi
  fail "downloaded DSH ${target} failed validation (package='${staged_version}', cli='${cli_version}')"
fi

printf '%s\n' "$target" > "$stage/.dsh-version"

if [[ -e "$target_dir" ]]; then
  rm -rf -- "$target_dir" || {
    warn "could not replace incomplete install at ${target_dir}"
    if [[ -n "$existing_version" ]]; then exit 0; fi
    fail "could not replace incomplete install at ${target_dir}"
  }
fi
if ! mv -- "$stage" "$target_dir"; then
  if [[ -n "$existing_version" ]]; then
    warn "could not move validated DSH into ${target_dir}; keeping installed DSH ${existing_version}"
    exit 0
  fi
  fail "could not move validated DSH into ${target_dir}"
fi
stage=""

old_rel="$(readlink "$CURRENT_LINK" 2>/dev/null || true)"
if ! switch_current "$target"; then
  if [[ -n "$existing_version" ]]; then
    warn "could not switch current to DSH ${target}; keeping installed DSH ${existing_version}"
    exit 0
  fi
  fail "could not switch current to DSH ${target}"
fi

prune_versions "$target" "$old_rel"
log "DSH ${target} is active at ${CURRENT_LINK}; previous version retained for rollback"
