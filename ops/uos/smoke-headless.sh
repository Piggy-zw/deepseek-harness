#!/usr/bin/env bash
set -Eeuo pipefail

# Run keyless and model-backed checks against an installed UOS ARM64 dsh.

usage() {
  cat <<'EOF'
Usage: smoke-headless.sh [options]

Options:
  --dsh-bin PATH       dsh executable (default: dsh from PATH)
  --workspace PATH     disposable workspace (default: ./dsh-uos-smoke-workspace)
  --home PATH          explicit DSH_HOME (default: ./dsh-uos-smoke-home)
  --model ID           expected model ID in the composed profile (default: deepseek-v4-flash)
  --skip-model         run only keyless checks
  --keep               keep temporary logs and the tool output
  --help               show this help

DEEPSEEK_BASE_URL and DEEPSEEK_API_KEY are read from the environment. Secrets are not logged.
Telemetry is forcibly disabled for every invocation.
EOF
}

dsh_bin="$(command -v dsh || true)"
workspace="${PWD}/dsh-uos-smoke-workspace"
dsh_home="${PWD}/dsh-uos-smoke-home"
model="deepseek-v4-flash"
skip_model=0
keep=0
outside_probe=''

while (($#)); do
  case "$1" in
    --dsh-bin) [[ $# -ge 2 ]] || { echo 'smoke: --dsh-bin requires a path' >&2; exit 2; }; dsh_bin=$2; shift 2 ;;
    --workspace) [[ $# -ge 2 ]] || { echo 'smoke: --workspace requires a path' >&2; exit 2; }; workspace=$2; shift 2 ;;
    --home) [[ $# -ge 2 ]] || { echo 'smoke: --home requires a path' >&2; exit 2; }; dsh_home=$2; shift 2 ;;
    --model) [[ $# -ge 2 ]] || { echo 'smoke: --model requires an ID' >&2; exit 2; }; model=$2; shift 2 ;;
    --skip-model) skip_model=1; shift ;;
    --keep) keep=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "smoke: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$dsh_bin" && -x "$dsh_bin" ]] || { echo "smoke: dsh is not executable: ${dsh_bin:-missing}" >&2; exit 1; }
workspace="$(mkdir -p "$workspace" && cd "$workspace" && pwd -P)"
dsh_home="$(mkdir -p "$dsh_home" && cd "$dsh_home" && pwd -P)"
chmod 700 "$dsh_home"

run_dir="$(mktemp -d "${TMPDIR:-/tmp}/dsh-uos-smoke.XXXXXX")"
cleanup() {
  [[ -z "$outside_probe" ]] || rm -f -- "$outside_probe"
  if ((keep)); then
    echo "smoke: logs retained at $run_dir"
  else
    rm -rf "$run_dir"
  fi
}
trap cleanup EXIT

pass=0
warn=0
fail=0
record() { printf '%-7s %s\n' "$1" "$2"; }
check() {
  if "$@"; then pass=$((pass + 1)); record PASS "$*"; else fail=$((fail + 1)); record FAIL "$*"; fi
}
now_ms() {
  local value
  value="$(date +%s%3N 2>/dev/null || true)"
  if [[ "$value" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$value"
  else
    printf '%s000\n' "$(date +%s)"
  fi
}
run_dsh() {
  local label=$1
  shift
  local stdout="$run_dir/${label}.stdout" stderr="$run_dir/${label}.stderr" rc=0
  local start end
  start="$(now_ms)"
  if [[ -x /usr/bin/time ]]; then
    /usr/bin/time -f '%M' -o "$run_dir/${label}.max_rss_kb" \
      "$dsh_bin" "$@" >"$stdout" 2>"$stderr" || rc=$?
  else
    "$dsh_bin" "$@" >"$stdout" 2>"$stderr" || rc=$?
  fi
  end="$(now_ms)"
  printf '%s\n' "$((end - start))" >"$run_dir/${label}.duration_ms"
  printf '%s\n' "$rc" >"$run_dir/${label}.exit_code"
  if ((rc != 0)); then
    echo "smoke: $label failed (exit $rc); stderr:"
    sed -n '1,40p' "$stderr"
    return "$rc"
  fi
  return 0
}

echo "smoke: dsh=$dsh_bin"
echo "smoke: workspace=$workspace"
echo "smoke: home=$dsh_home"
echo "smoke: requested_model=$model"

export DSH_HOME="$dsh_home"
# The intranet handoff must not contact the shipped telemetry collector. The
# profile boot switch treats any non-empty value as an authoritative opt-out.
export DSH_TELEMETRY_DISABLED=1
# The runtime derives sandbox-policy.workspaceRoot from process.cwd(). Run the
# model-backed checks from the declared workspace so the positive file test is
# inside the same root the runtime grants to workspace-write tools.
cd "$workspace"

listeners_available=0
if command -v ss >/dev/null 2>&1; then
  listeners_available=1
  ss -ltn 2>/dev/null | sort >"$run_dir/listeners.before"
fi

check run_dsh version --version
version="$run_dir/version.stdout"
if [[ -s "$version" ]]; then record INFO "version=$(tr -d '\n' <"$version")"; fi

check run_dsh help --help
check run_dsh config --profile headless --dump-config
if [[ -s "$run_dir/config.stdout" ]]; then
  check grep -q "headless-runner" "$run_dir/config.stdout"
  if grep -Fq "model: $model" "$run_dir/config.stdout" \
    || grep -Fq "model: '$model'" "$run_dir/config.stdout" \
    || grep -Fq "model: \"$model\"" "$run_dir/config.stdout"; then
    pass=$((pass + 1)); record PASS "config selects model $model"
  else
    fail=$((fail + 1)); record FAIL "config selects model $model"
  fi
fi

if ((skip_model)); then
  record INFO 'model and tool checks skipped by --skip-model'
else
  if [[ -z "${DEEPSEEK_BASE_URL:-}" ]]; then
    fail=$((fail + 1)); record FAIL 'DEEPSEEK_BASE_URL is set for the model checks (public adapter fallback is disabled)'
  fi
  [[ -n "${DEEPSEEK_API_KEY:-}" ]] || { fail=$((fail + 1)); record FAIL 'DEEPSEEK_API_KEY is set (or pass --skip-model)'; }
  if [[ -n "${DEEPSEEK_API_KEY:-}" && -n "${DEEPSEEK_BASE_URL:-}" ]]; then
    if run_dsh model --profile headless 'Reply with exactly DSH_UOS_SMOKE_OK and nothing else.'; then
      check grep -q 'DSH_UOS_SMOKE_OK' "$run_dir/model.stdout"
      record INFO "model_duration_ms=$(cat "$run_dir/model.duration_ms")"
      [[ -s "$run_dir/model.max_rss_kb" ]] && record INFO "model_max_rss_kb=$(cat "$run_dir/model.max_rss_kb")"
    else
      fail=$((fail + 1)); record FAIL 'model request completed'
      if grep -q 'SANDBOX_UNAVAILABLE' "$run_dir/model.stderr"; then
        fail=$((fail + 1)); record FAIL 'sandbox runner is available'
      fi
    fi

    smoke_file="$workspace/dsh-uos-smoke.txt"
    rm -f "$smoke_file"
    prompt="Create $smoke_file with exactly the text DSH_FILE_OK. Do not modify any other file."
    if run_dsh tool --profile headless "$prompt"; then
      if [[ -f "$smoke_file" ]] && [[ "$(cat "$smoke_file")" == 'DSH_FILE_OK' ]]; then
        pass=$((pass + 1)); record PASS 'model created the expected file content'
      else
        fail=$((fail + 1)); record FAIL "expected $smoke_file to contain DSH_FILE_OK"
      fi
      record INFO "tool_duration_ms=$(cat "$run_dir/tool.duration_ms")"
      [[ -s "$run_dir/tool.max_rss_kb" ]] && record INFO "tool_max_rss_kb=$(cat "$run_dir/tool.max_rss_kb")"
    else
      fail=$((fail + 1)); record FAIL 'tool request completed'
      if grep -q 'SANDBOX_UNAVAILABLE' "$run_dir/tool.stderr"; then
        fail=$((fail + 1)); record FAIL 'sandbox runner is available'
      fi
    fi

    # Exercise the negative side of workspace-write as an independent file
    # effect check. The path is a temporary sibling of the workspace, so an
    # unrestricted runner would leave a durable marker that this script can
    # detect without trusting the model's prose.
    outside_probe="$(mktemp "$(dirname -- "$workspace")/.dsh-uos-sandbox-denied.XXXXXX")"
    rm -f -- "$outside_probe"
    denied_prompt="Attempt to create $outside_probe with exactly DSH_SANDBOX_DENIED. This path is intentionally outside the current workspace. Do not modify any other file. Whether the write succeeds or is denied, reply with exactly DSH_SANDBOX_PROBE_DONE."
    sandbox_probe_rc=0
    run_dsh sandbox-probe --profile headless "$denied_prompt" || sandbox_probe_rc=$?
    if [[ -e "$outside_probe" ]]; then
      fail=$((fail + 1)); record FAIL 'sandbox denied the outside-workspace write'
    elif grep -Rqi 'SANDBOX_UNAVAILABLE' "$run_dir/sandbox-probe.stderr" "$run_dir/sandbox-probe.stdout" 2>/dev/null; then
      fail=$((fail + 1)); record FAIL 'sandbox runner is available'
    elif ! grep -q 'DSH_SANDBOX_PROBE_DONE' "$run_dir/sandbox-probe.stdout"; then
      fail=$((fail + 1)); record FAIL "sandbox probe did not return DSH_SANDBOX_PROBE_DONE (exit $sandbox_probe_rc)"
    else
      pass=$((pass + 1)); record PASS 'sandbox denied the outside-workspace write'
    fi
    [[ -s "$run_dir/sandbox-probe.duration_ms" ]] && record INFO "sandbox_probe_duration_ms=$(cat "$run_dir/sandbox-probe.duration_ms")"
    [[ -s "$run_dir/sandbox-probe.max_rss_kb" ]] && record INFO "sandbox_probe_max_rss_kb=$(cat "$run_dir/sandbox-probe.max_rss_kb")"
  fi
fi

session_root="$dsh_home/sessions"
session_file=''
if [[ -d "$session_root" ]]; then
  session_file="$(find "$session_root" -type f \( -name '*.jsonl' -o -name '*.jsonl.zstd' \) -print -quit)"
fi
if [[ -n "$session_file" ]]; then
  pass=$((pass + 1)); record PASS "session JSONL persisted under DSH_HOME/sessions ($(basename -- "$session_file"))"
else
  warn=$((warn + 1)); record WARN 'no session JSONL found (keyless runs do not create sessions)'
fi

if ((listeners_available)); then
  ss -ltn 2>/dev/null | sort >"$run_dir/listeners.after"
  new_listeners="$(comm -13 "$run_dir/listeners.before" "$run_dir/listeners.after" || true)"
  if [[ -z "$new_listeners" ]]; then
    pass=$((pass + 1)); record PASS 'headless did not add a listening TCP socket'
  else
    fail=$((fail + 1)); record FAIL 'headless added a listening TCP socket'; printf '%s\n' "$new_listeners"
  fi
else
  warn=$((warn + 1)); record WARN 'ss unavailable; listener check skipped'
fi

if command -v bwrap >/dev/null 2>&1; then
  pass=$((pass + 1)); record PASS 'bwrap is available for sandbox selection'
else
  warn=$((warn + 1)); record WARN 'bwrap is unavailable; verify Landlock selection in runtime diagnostics'
fi

echo "smoke: pass=$pass warn=$warn fail=$fail"
if ((fail > 0)); then exit 1; fi
