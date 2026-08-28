#!/usr/bin/env bash
set -Eeuo pipefail

# Assemble an offline handoff directory from one Linux ARM64 runtime wheel.

usage() {
  cat <<'EOF'
Usage: package-offline.sh --wheel PATH [--output DIR] [--force]

Options:
  --wheel PATH       manylinux_2_28_aarch64 runtime wheel to hand off
  --output DIR       output directory (default: ./dsh-uos-offline)
  --force            replace files with the same names in the output directory
  --help             show this help

The output includes the wheel, SHA256SUMS, BUILD-MANIFEST.txt, license notices,
the bilingual deployment guide, and the UOS preflight/smoke scripts. It does
not copy source or node_modules.
EOF
}

wheel=''
output='./dsh-uos-offline'
force=0
while (($#)); do
  case "$1" in
    --wheel) [[ $# -ge 2 ]] || { echo 'package: --wheel requires a path' >&2; exit 2; }; wheel=$2; shift 2 ;;
    --output) [[ $# -ge 2 ]] || { echo 'package: --output requires a path' >&2; exit 2; }; output=$2; shift 2 ;;
    --force) force=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "package: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$wheel" ]] || { echo 'package: --wheel is required' >&2; exit 2; }
[[ -f "$wheel" ]] || { echo "package: wheel not found: $wheel" >&2; exit 1; }
wheel="$(cd "$(dirname -- "$wheel")" && pwd -P)/$(basename -- "$wheel")"
repo_root="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
output="$(mkdir -p "$output" && cd "$output" && pwd -P)"

case "$(basename -- "$wheel")" in
  deepseek_harness_runtime_bin-*-py3-none-manylinux_2_28_aarch64.whl) ;;
  *) echo 'package: wheel filename must end in -py3-none-manylinux_2_28_aarch64.whl' >&2; exit 1 ;;
esac

copy_file() {
  local source=$1 destination=$2
  if [[ -e "$destination" && $force -ne 1 ]]; then
    echo "package: destination exists (use --force): $destination" >&2
    exit 1
  fi
  cp -f -- "$source" "$destination"
}

copy_file "$wheel" "$output/$(basename -- "$wheel")"
copy_file "$repo_root/LICENSE" "$output/LICENSE"
copy_file "$repo_root/THIRD_PARTY_NOTICES.md" "$output/THIRD_PARTY_NOTICES.md"
copy_file "$(dirname -- "${BASH_SOURCE[0]}")/preflight.sh" "$output/preflight.sh"
copy_file "$(dirname -- "${BASH_SOURCE[0]}")/smoke-headless.sh" "$output/smoke-headless.sh"
copy_file "$(dirname -- "${BASH_SOURCE[0]}")/README.md" "$output/README.md"
copy_file "$(dirname -- "${BASH_SOURCE[0]}")/README.zh.md" "$output/README.zh.md"
chmod 0755 "$output/preflight.sh" "$output/smoke-headless.sh"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$@"
  else
    echo 'package: sha256sum or shasum is required' >&2
    exit 1
  fi
}

(cd "$output" && sha256 "$(basename -- "$wheel")" LICENSE THIRD_PARTY_NOTICES.md README.md README.zh.md preflight.sh smoke-headless.sh > SHA256SUMS)

version="$(sed -n 's/^deepseek_harness_runtime_bin-\([^/]*\)-py3-none-manylinux_2_28_aarch64\.whl$/\1/p' <<<"$(basename -- "$wheel")")"
commit="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || printf unknown)"
tag="$(git -C "$repo_root" describe --tags --always --dirty 2>/dev/null || printf unknown)"
{
  printf 'package=deepseek-harness-runtime-bin\n'
  printf 'wheel=%s\n' "$(basename -- "$wheel")"
  printf 'wheel_version=%s\n' "${version:-unknown}"
  printf 'platform=linux-arm64\n'
  printf 'python_tag=py3-none-manylinux_2_28_aarch64\n'
  printf 'source_commit=%s\n' "$commit"
  printf 'source_tag=%s\n' "$tag"
  printf 'created_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'contents=wheel,LICENSE,THIRD_PARTY_NOTICES.md,README.md,README.zh.md,preflight.sh,smoke-headless.sh,SHA256SUMS\n'
} >"$output/BUILD-MANIFEST.txt"

echo "package: created $output"
echo "package: verify with (cd '$output' && sha256sum -c SHA256SUMS)"
