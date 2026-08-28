# UOS 20 ARM64 deployment kit

English | [中文](README.zh.md)

This directory contains the first-stage deployment kit for running the `dsh` headless CLI on UOS 20 ARM64. Build the `manylinux_2_28_aarch64` runtime wheel on a native Linux ARM64 runner, transfer the offline directory to UOS, and validate the installation before moving the full source tree.

## Build the handoff

Use the `node24-linux-arm64` target from the repository's native ARM64 workflow. The resulting wheel is named `deepseek_harness_runtime_bin-0.1.2a1-py3-none-manylinux_2_28_aarch64.whl` for this release.

The equivalent native ARM64 checkout command is:

```bash
pnpm install --frozen-lockfile
DSH_BUILD_CLIENT_PROFILE=official \
pnpm exec tsx scripts/build-exe-for-python-sdk.ts \
  --targets=node24-linux-arm64
python scripts/build-python-release.py \
  --package runtime \
  --platform linux-arm64 \
  --runtime-exe dist-exe/deepseek-harness-sdk-runtime-linux-arm64 \
  --output-dir dist-python
```

Run this on the native ARM64 CI runner or an equivalent ARM64 Linux build host. Do not use the Windows x64 workstation to produce the release wheel.

Run `package-offline.sh` from a checkout after the wheel is available:

```bash
ops/uos/package-offline.sh \
  --wheel dist-python/deepseek_harness_runtime_bin-0.1.2a1-py3-none-manylinux_2_28_aarch64.whl \
  --output dsh-uos-offline
```

The output contains the wheel, `SHA256SUMS`, `BUILD-MANIFEST.txt`, license notices, the bilingual deployment guide, and the two UOS scripts. It contains no source checkout or `node_modules`.

## Run the UOS preflight

Copy the output directory to UOS and run:

```bash
./preflight.sh --output ./dsh-uos-preflight.txt
```

For an internal compatible gateway, export the endpoint and key through the machine's secret store, then probe `/models`:

```bash
export DEEPSEEK_BASE_URL='https://<internal-gateway>/v1'
read -rsp 'API key: ' DEEPSEEK_API_KEY
export DEEPSEEK_API_KEY
printf '\n'
./preflight.sh --gateway "$DEEPSEEK_BASE_URL" --check-gateway
```

The report records host facts and pass/warn/fail results but never writes the key. Treat an architecture, glibc, Python/venv, or gateway failure as a stop for this stage. A missing `bwrap` is a warning; the runtime must then prove that its Landlock runner is usable during the smoke test. The model-backed smoke requires `DEEPSEEK_BASE_URL`; it never falls back to a public endpoint.

## Install and smoke-test the CLI

Verify the handoff before installation:

```bash
cd dsh-uos-offline
sha256sum -c SHA256SUMS
python3 -m venv "$HOME/dsh-uos-venv"
"$HOME/dsh-uos-venv/bin/python" -m pip install --no-index --no-deps \
  ./deepseek_harness_runtime_bin-0.1.2a1-py3-none-manylinux_2_28_aarch64.whl
export PATH="$HOME/dsh-uos-venv/bin:$PATH"
export DSH_HOME="$HOME/dsh-uos-home"
export DSH_TELEMETRY_DISABLED=1
mkdir -p "$DSH_HOME"
chmod 700 "$DSH_HOME"
dsh --version
dsh --help
dsh --profile headless --dump-default-config > /tmp/dsh-headless-config.yml
```

Run the keyless checks first:

```bash
./smoke-headless.sh --skip-model --workspace "$HOME/dsh-uos-workspace" --home "$DSH_HOME"
```

Then run the gateway-backed checks:

```bash
./smoke-headless.sh \
  --workspace "$HOME/dsh-uos-workspace" \
  --home "$DSH_HOME" \
  --model '<internal-model-id>' \
  --keep
```

The `--model` value is the expected model ID from the composed profile; it does not change configuration. The smoke script disables telemetry, runs dsh from the declared workspace (the runtime's sandbox root), independently verifies the model marker, the exact tool-created file, a denied write to a temporary sibling path, session persistence (`.jsonl` or `.jsonl.zstd`), absence of a new TCP listener, and explicit `SANDBOX_UNAVAILABLE` failures. A model response alone does not count as proof of the file operation.

If the gateway uses a model ID other than `deepseek-v4-flash`, create `$DSH_HOME/profiles/headless/cordis.patch.yml` with:

```yaml
- id: agent-default-model
  config:
    provider: deepseek-official
    model: '<internal-model-id>'
```

Keep the patch free of credentials. Pass the same model ID to `smoke-headless.sh --model` so the composed profile is checked.

## Acceptance and rollback

Accept the first stage only after two independent smoke runs pass, session files persist, the outside-workspace write is denied, the headless process exits, and sandbox enforcement is reported as `full` or an explicitly reviewed `partial`. `headless` opens no server; use `ss -ltn` as an independent check.

Keep each wheel and runtime in a versioned directory such as `$HOME/dsh-uos/versions/0.1.2a1`. Point a `current` symlink or wrapper at the selected virtual environment. Roll back by selecting the previous version; do not replace UOS system libraries.

Do not move the complete TypeScript checkout into the intranet until this CLI stage passes. A later source migration requires native ARM64 Node 24, pnpm 11.7, and separate validation for `node-pty`, `bwrap`/Landlock, Web, SDK, and ACP.
