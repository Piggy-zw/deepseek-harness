#!/usr/bin/env bash
set -Eeuo pipefail

# Collect a portable UOS/Linux host report before installing a dsh runtime.

usage() {
  cat <<'EOF'
Usage: preflight.sh [options]

Options:
  --output PATH       Write the report to PATH (default: ./dsh-uos-preflight-<timestamp>.txt)
  --gateway URL       Probe URL/models with DEEPSEEK_API_KEY
  --check-gateway     Probe ${DEEPSEEK_BASE_URL}/models using the exported API key
  --help              Show this help

The script never writes outside --output and never includes the API key in the report.
EOF
}

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
output="./dsh-uos-preflight-${timestamp}.txt"
gateway="${DEEPSEEK_BASE_URL:-}"
check_gateway=0

while (($#)); do
  case "$1" in
    --output)
      [[ $# -ge 2 ]] || { echo "preflight: --output requires a path" >&2; exit 2; }
      output=$2
      shift 2
      ;;
    --gateway)
      [[ $# -ge 2 ]] || { echo "preflight: --gateway requires a URL" >&2; exit 2; }
      gateway=$2
      shift 2
      ;;
    --check-gateway)
      check_gateway=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "preflight: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mkdir -p "$(dirname -- "$output")"
: >"$output"

exec > >(tee "$output")
exec 2>&1

pass=0
warn=0
fail=0

section() { printf '\n== %s ==\n' "$1"; }
record() { printf '%-7s %s\n' "$1" "$2"; }

section "metadata"
printf 'generated_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'host=%s\n' "$(hostname 2>/dev/null || printf unknown)"
printf 'user=%s\n' "$(id -un 2>/dev/null || printf unknown)"
printf 'cwd=%s\n' "$PWD"

section "operating-system"
printf 'uname_m=%s\n' "$(uname -m 2>/dev/null || printf unavailable)"
printf 'uname_r=%s\n' "$(uname -r 2>/dev/null || printf unavailable)"
if [[ -r /proc/cpuinfo ]]; then
  processor="$(sed -n -e 's/^model name[[:space:]]*:[[:space:]]*//p' -e 's/^Processor[[:space:]]*:[[:space:]]*//p' -e 's/^Hardware[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)"
  printf 'processor=%s\n' "${processor:-unavailable}"
else
  printf 'processor=unavailable\n'
fi
if [[ -r /proc/meminfo ]]; then
  memory_kib="$(sed -n 's/^MemTotal:[[:space:]]*\([0-9][0-9]*\).*/\1/p' /proc/meminfo | head -1)"
  printf 'memory_total_kib=%s\n' "${memory_kib:-unavailable}"
else
  printf 'memory_total_kib=unavailable\n'
fi
if [[ -r /etc/os-release ]]; then
  sed -n 's/^\(PRETTY_NAME\|NAME\|VERSION_ID\)=/\1=/p' /etc/os-release
else
  record WARN '/etc/os-release is unavailable'
  warn=$((warn + 1))
fi

section "runtime-prerequisites"
arch="$(uname -m 2>/dev/null || true)"
if [[ "$arch" == aarch64 || "$arch" == arm64 ]]; then
  pass=$((pass + 1)); record PASS "architecture is $arch"
else
  fail=$((fail + 1)); record FAIL "architecture is aarch64 (found ${arch:-unknown})"
fi

glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null || true)"
printf 'glibc=%s\n' "${glibc:-unavailable}"
glibc_version="${glibc#glibc }"
if [[ "$glibc_version" =~ ^[0-9]+\.[0-9]+$ ]] && [[ "$(printf '%s\n' "$glibc_version" 2.28 | sort -V | head -1)" == 2.28 ]]; then
  pass=$((pass + 1)); record PASS "glibc >= 2.28"
else
  fail=$((fail + 1)); record FAIL "glibc >= 2.28 (found ${glibc_version:-unknown})"
fi

python_bin="$(command -v python3 || true)"
printf 'python3=%s\n' "${python_bin:-missing}"
if [[ -n "$python_bin" ]]; then
  python_version="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
  printf 'python_version=%s\n' "${python_version:-unavailable}"
  if [[ "$python_version" =~ ^[0-9]+\.[0-9]+$ ]] && [[ "$(printf '%s\n' "$python_version" 3.10 | sort -V | head -1)" == 3.10 ]]; then
    pass=$((pass + 1)); record PASS "Python >= 3.10"
  else
    fail=$((fail + 1)); record FAIL "Python >= 3.10 (found ${python_version:-unknown})"
  fi
  venv_probe="$(mktemp -d "${TMPDIR:-/tmp}/dsh-uos-venv.XXXXXX")"
  if python3 -m venv --clear "$venv_probe" >/dev/null 2>&1; then
    pass=$((pass + 1)); record PASS 'python3 can create a virtual environment'
  else
    fail=$((fail + 1)); record FAIL 'python3 can create a virtual environment (install python3-venv/ensurepip)'
  fi
  rm -rf "$venv_probe"
else
  fail=$((fail + 1)); record FAIL 'python3 is installed'
fi

if [[ -d "$HOME" && -w "$HOME" ]]; then
  pass=$((pass + 1)); record PASS "HOME is writable: $HOME"
else
  fail=$((fail + 1)); record FAIL "HOME is writable: ${HOME:-unset}"
fi

section "optional-sandbox-and-tools"
if command -v bwrap >/dev/null 2>&1; then
  pass=$((pass + 1)); record PASS "bwrap found at $(command -v bwrap)"
  bwrap --version 2>/dev/null | head -1 || true
else
  warn=$((warn + 1)); record WARN 'bwrap not found; dsh must select its Landlock runner'
fi
if command -v curl >/dev/null 2>&1; then
  pass=$((pass + 1)); record PASS "curl found at $(command -v curl)"
else
  warn=$((warn + 1)); record WARN 'curl not found; gateway probe is unavailable'
fi
if command -v ss >/dev/null 2>&1; then
  pass=$((pass + 1)); record PASS "ss found at $(command -v ss)"
else
  warn=$((warn + 1)); record WARN 'ss not found; smoke script cannot prove no listener'
fi

section "filesystem-and-limits"
df -h "$HOME" || { warn=$((warn + 1)); record WARN 'df failed'; }
ulimit -a || { warn=$((warn + 1)); record WARN 'ulimit query failed'; }

section "model-gateway"
if [[ -n "$gateway" ]]; then
  printf 'gateway=%s\n' "$gateway"
else
  printf 'gateway=unset\n'
fi
if ((check_gateway)); then
  if [[ -z "$gateway" ]]; then
    fail=$((fail + 1)); record FAIL '--check-gateway requires --gateway or DEEPSEEK_BASE_URL'
  elif [[ -z "${DEEPSEEK_API_KEY:-}" ]]; then
    fail=$((fail + 1)); record FAIL 'DEEPSEEK_API_KEY is set for gateway probe'
  elif ! command -v curl >/dev/null 2>&1; then
    fail=$((fail + 1)); record FAIL 'curl is available for gateway probe'
  else
    gateway_models="${gateway%/}/models"
    gateway_response="$(mktemp "${TMPDIR:-/tmp}/dsh-uos-gateway.XXXXXX.json")"
    gateway_status=0
    curl --fail --silent --show-error --connect-timeout 10 --max-time 30 \
      --header "Authorization: Bearer ${DEEPSEEK_API_KEY}" \
      "$gateway_models" >"$gateway_response" || gateway_status=$?
    if ((gateway_status == 0)); then
      pass=$((pass + 1)); record PASS "GET $gateway_models succeeded"
      if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys; data=json.load(open(sys.argv[1])); assert isinstance(data,dict)' "$gateway_response" \
          && record PASS 'gateway returned a JSON object' || { warn=$((warn + 1)); record WARN 'gateway response was not a JSON object'; }
      fi
    else
      fail=$((fail + 1)); record FAIL "GET $gateway_models failed (curl exit $gateway_status)"
    fi
    rm -f "$gateway_response"
  fi
else
  record INFO 'gateway probe skipped; pass --check-gateway to run it'
fi

section "result"
printf 'pass=%d\nwarn=%d\nfail=%d\nreport=%s\n' "$pass" "$warn" "$fail" "$output"
if ((fail > 0)); then
  record FAIL 'preflight failed'
  exit 1
fi
record PASS 'preflight completed'
