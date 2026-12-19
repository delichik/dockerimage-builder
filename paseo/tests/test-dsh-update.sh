#!/usr/bin/env bash
# Behavioral tests for scripts/dsh-update.sh using a fake npm on PATH.
# Requirements: bash, coreutils (mktemp/mv -T), and Node.js for package.json validation.
set -Eeuo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
UPDATE_SCRIPT="${HERE}/../scripts/dsh-update.sh"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

mkdir -p "$TMP/bin" "$TMP/sdk"
REAL_LN="$(command -v ln)"
REAL_MV="$(command -v mv)"
REAL_READLINK="$(command -v readlink)"

# On Linux (the production platform) ln -s/readlink work natively. Git Bash on
# Windows without native-symlink privileges turns `ln -s` into a directory
# copy; emulate just the current->versions link in that environment so these
# behavioral tests can still run there.
mkdir -p "$TMP/probe/target"
if ln -s target "$TMP/probe/link" 2>/dev/null && [[ -L "$TMP/probe/link" && "$(readlink "$TMP/probe/link")" == "target" ]]; then
  :
else
  mkdir -p "$TMP/bin-emu"
  cat > "$TMP/bin-emu/ln" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-s" && "\$#" == 3 ]]; then
  printf '%s\\n' "\$2" > "\$3"
  exit 0
fi
exec "$REAL_LN" "\$@"
EOF
  cat > "$TMP/bin-emu/readlink" <<EOF
#!/usr/bin/env bash
if [[ "\$#" == 1 && "\$1" == */current ]]; then
  pointer="\${1%/*}/.current-target"
  [[ -f "\$pointer" ]] || exit 1
  cat "\$pointer"
  exit 0
fi
exec "$REAL_READLINK" "\$@"
EOF
  cat > "$TMP/bin-emu/mv" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-Tf" ]]; then
  source_path=""
  for arg in "\$@"; do
    if [[ "\$arg" == "--" ]]; then continue; fi
    dest_path="\$arg"
    if [[ "\$dest_path" == */current && -f "\$source_path" ]]; then
      target="\$(cat "\$source_path")"
      rm -f "\$source_path"
      printf '%s\\n' "\$target" > "\${dest_path%/*}/.current-target"
      exit 0
    fi
    source_path="\$dest_path"
  done
fi
exec "$REAL_MV" "\$@"
EOF
  chmod +x "$TMP/bin-emu/ln" "$TMP/bin-emu/readlink" "$TMP/bin-emu/mv"
  export PATH="$TMP/bin-emu:$PATH"
fi
rm -rf -- "$TMP/probe"

cat > "$TMP/bin/npm" <<'FAKE_NPM'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "${1:-}" == "view" ]]; then
  printf '%s\n' "${FAKE_LATEST:-}"
  [[ "${FAKE_VIEW_FAIL:-0}" == "1" ]] && exit 1
  exit 0
fi
if [[ "${1:-}" == "install" ]]; then
  echo "install $*" >> "${FAKE_INSTALL_LOG:?}"
  if [[ "${FAKE_INSTALL_FAIL:-0}" == "1" ]]; then
    echo "synthetic npm install failure" >&2
    exit 1
  fi
  prefix=""
  spec=""
  while [[ "$#" -gt 0 ]]; do
    if [[ "$1" == "--prefix" ]]; then
      prefix="$2"
      shift 2
      continue
    fi
    spec="$1"
    shift
  done
  [[ -n "$prefix" && -n "$spec" ]]
  target="${spec##*@}"
  mkdir -p "$prefix/lib/node_modules/@deepseek-ai/dsh" "$prefix/bin"
  printf '{"name":"@deepseek-ai/dsh","version":"%s"}\n' "${FAKE_PACKAGE_VERSION:-$target}" \
    > "$prefix/lib/node_modules/@deepseek-ai/dsh/package.json"
  cat > "$prefix/bin/dsh" <<EOF
#!/usr/bin/env bash
echo "${FAKE_CLI_VERSION:-$target}"
EOF
  chmod +x "$prefix/bin/dsh"
  exit 0
fi
echo "unexpected fake npm invocation: $*" >&2
exit 1
FAKE_NPM
chmod +x "$TMP/bin/npm"

export PATH="$TMP/bin:$PATH"
export FAKE_INSTALL_LOG="$TMP/install.log"
export DSH_SDK_DIR="$TMP/sdk"
unset DSH_VERSION || true
unset DSH_COMPAT_PREFIX || true

passed=0
failed=0
ok() { printf 'PASS: %s\n' "$*"; passed=$((passed + 1)); }
bad() { printf 'FAIL: %s\n' "$*" >&2; failed=$((failed + 1)); }

reset() {
  rm -rf -- "$TMP/sdk" "$FAKE_INSTALL_LOG"
  mkdir -p "$TMP/sdk"
  unset DSH_VERSION || true
  unset DSH_COMPAT_PREFIX || true
  unset FAKE_LATEST || true
  unset FAKE_INSTALL_FAIL || true
  unset FAKE_VIEW_FAIL || true
  unset FAKE_PACKAGE_VERSION || true
  unset FAKE_CLI_VERSION || true
}

run_update() {
  set +e
  output="$(bash "$UPDATE_SCRIPT" 2>&1)"
  rc=$?
  set -e
}

current_dsh() {
  printf '%s/%s/bin/dsh\n' "$DSH_SDK_DIR" "$(readlink "$DSH_SDK_DIR/current")"
}

reset
export FAKE_LATEST='"0.3.0-rc.4"'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.0-rc.4" && -x "$(current_dsh)" ]]; then
  ok "first run resolves and installs latest"
else
  bad "first run rc=$rc $output"
fi
[[ "$(wc -l < "$FAKE_INSTALL_LOG")" == 1 ]] && ok "first run makes one npm install" || bad "first install count"

run_update
if [[ $rc == 0 && "$output" == *"already installed and active; skipping download"* && "$(wc -l < "$FAKE_INSTALL_LOG")" == 1 ]]; then
  ok "restart skips installed target and makes no install call"
else
  bad "restart rc=$rc $output"
fi

export FAKE_LATEST='"0.3.1"'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.1" && -d "$DSH_SDK_DIR/versions/0.3.0-rc.4" ]]; then
  ok "upgrade switches current and retains the previous version"
else
  bad "upgrade rc=$rc $output"
fi

export FAKE_LATEST='"0.3.2"'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && -d "$DSH_SDK_DIR/versions/0.3.1" && ! -e "$DSH_SDK_DIR/versions/0.3.0-rc.4" ]]; then
  ok "next upgrade keeps only one previous version"
else
  bad "prune rc=$rc $output"
fi

export FAKE_LATEST='"0.4.0"'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && "$output" == *"outside DSH_COMPAT_PREFIX"* ]]; then
  ok "incompatible latest keeps the current version"
else
  bad "prefix guard rc=$rc $output"
fi

export FAKE_LATEST='garbage'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" ]]; then
  ok "malformed npm version keeps the current version"
else
  bad "garbage version rc=$rc $output"
fi

unset FAKE_LATEST
export FAKE_VIEW_FAIL=1
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && "$output" == *"registry is unavailable"* ]]; then
  ok "registry failure keeps the current version"
else
  bad "registry failure rc=$rc $output"
fi
unset FAKE_VIEW_FAIL

export FAKE_LATEST='"0.3.3"'
export FAKE_INSTALL_FAIL=1
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && "$output" == *"keeping installed DSH 0.3.2"* ]]; then
  ok "failed download keeps the current version"
else
  bad "download failure rc=$rc $output"
fi
unset FAKE_INSTALL_FAIL

export FAKE_LATEST='"0.3.4"'
export FAKE_CLI_VERSION='0.3.9'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && "$output" == *"failed validation"* ]]; then
  ok "mismatched downloaded CLI keeps the current version"
else
  bad "CLI validation rc=$rc $output"
fi
unset FAKE_CLI_VERSION

export FAKE_LATEST='"0.3.5"'
export FAKE_PACKAGE_VERSION='0.3.6'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.2" && "$output" == *"failed validation"* ]]; then
  ok "mismatched package.json version keeps the current version"
else
  bad "package validation rc=$rc $output"
fi
unset FAKE_PACKAGE_VERSION

export DSH_VERSION='0.3.2'
before="$(wc -l < "$FAKE_INSTALL_LOG")"
run_update
if [[ $rc == 0 && "$output" == *"already installed and active"* && "$(wc -l < "$FAKE_INSTALL_LOG")" == "$before" ]]; then
  ok "pinned cached version needs no view or install"
else
  bad "pinned cached rc=$rc $output"
fi

export DSH_VERSION='0.3.9'
export FAKE_LATEST='"0.4.0"'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.9" ]]; then
  ok "pinned version installs even when latest is incompatible"
else
  bad "pinned install rc=$rc $output"
fi

export DSH_VERSION='0.4.0'
run_update
if [[ $rc != 0 && "$output" == *"outside DSH_COMPAT_PREFIX"* ]]; then
  ok "pinned incompatible version is rejected"
else
  bad "pinned incompatible rc=$rc $output"
fi

export DSH_VERSION='../../bad'
run_update
if [[ $rc != 0 ]]; then
  ok "unsafe pinned version is rejected"
else
  bad "unsafe version rc=$rc"
fi
unset DSH_VERSION

reset
export FAKE_LATEST='"0.3.0-rc.4"'
export FAKE_INSTALL_FAIL=1
run_update
if [[ $rc != 0 && ! -e "$DSH_SDK_DIR/current" ]]; then
  ok "first install failure is fatal when no DSH exists"
else
  bad "first install failure rc=$rc $output"
fi

reset
export DSH_VERSION='0.3.0-rc.4'
run_update
if [[ $rc == 0 && -x "$(current_dsh)" && "$output" != *"checking npm for"* ]]; then
  ok "exact pinned install skips npm view"
else
  bad "exact pinned install rc=$rc $output"
fi

reset
export FAKE_LATEST='"0.3.0-rc.4"'
run_update
mkdir -p "$DSH_SDK_DIR/versions/0.3.1/bin"
printf '0.3.1\n' > "$DSH_SDK_DIR/versions/0.3.1/.dsh-version"
cat > "$DSH_SDK_DIR/versions/0.3.1/bin/dsh" <<'CACHED_DSH'
#!/usr/bin/env bash
echo 0.3.1
CACHED_DSH
chmod +x "$DSH_SDK_DIR/versions/0.3.1/bin/dsh"
export DSH_VERSION='0.3.1'
run_update
if [[ $rc == 0 && "$(readlink "$DSH_SDK_DIR/current")" == "versions/0.3.1" && "$output" == *"switching current without downloading"* ]]; then
  ok "cached non-current version activates without download"
else
  bad "cached switch rc=$rc $output"
fi

printf '\nRESULT: %d passed, %d failed\n' "$passed" "$failed"
exit "$failed"
