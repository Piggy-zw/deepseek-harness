# Agent Note: UOS ARM64 CLI deployment kit

Status: implemented

English | [中文](2026-08-28-uos-arm64-cli-deployment.zh.md)

## Problem

UOS 20 ARM64 deployments need a repeatable offline path for the headless `dsh` CLI before the full source tree or Web surface enters the intranet. The release runtime must match the target architecture and expose enough independent evidence to distinguish a working model, tool, persistence, listener, and sandbox path.

## Decision

Keep the first-stage deployment outside the core runtime: build `node24-linux-arm64` on a native ARM64 runner, package the resulting `manylinux_2_28_aarch64` runtime wheel, and transfer only an offline handoff directory. The handoff includes the wheel, license notices, a build manifest, SHA-256 records, and POSIX scripts under `ops/uos/`.

`preflight.sh` records UOS host facts, checks aarch64, glibc 2.28 or newer, Python 3.10 or newer with virtual-environment support, writable home storage, optional local tools, and an optional internal gateway `/models` request. It never writes the bearer key to the report.

`smoke-headless.sh` uses an explicit `DSH_HOME` and workspace, changes into that workspace before model-backed runs so the runtime's workspace-write root is aligned, requires an explicit `DEEPSEEK_BASE_URL` for model-backed runs (no public-endpoint fallback), and verifies the CLI version, help, composed headless configuration, optional model output, exact model-created file content, a denied write to a temporary workspace sibling, session persistence in either `.jsonl` or `.jsonl.zstd` form, no new listening TCP socket, sandbox runner availability, elapsed time, and maximum resident set size when `/usr/bin/time` exists. A keyless mode runs the launcher checks without pretending that a model or session was exercised.

`package-offline.sh` accepts only a Linux ARM64 manylinux wheel, copies the bilingual deployment guide, scripts, and required notices, emits `SHA256SUMS` for every transferred file, and records the source commit and tag in `BUILD-MANIFEST.txt`. The script rejects an unexpected wheel filename and refuses to overwrite an existing destination unless `--force` is supplied.

The deployment guide keeps credentials in the environment or an external secret store, disables telemetry explicitly for the intranet run, uses a user-owned virtual environment and explicit `$DSH_HOME`, and rolls back by selecting a previous version directory. It does not add an intranet-specific profile or alter profile composition.

## Verification

The scripts pass shell syntax checks and are exercised with `--help` on the development host. The repository source CLI passes `--help`, `--version`, and a Web profile configuration dump. The Python SDK source suite passes with its two source directories on `PYTHONPATH`. ARM64 executable and manylinux compatibility remain release-runner checks because the development host is Windows x64.

## Consequences

UOS can validate the smallest useful CLI path without Node.js, pnpm, or a source checkout. The runtime wheel remains the single architecture-specific binary contract, while the scripts provide reproducible evidence and a clear stop point before migrating TypeScript, Web, SDK, or ACP surfaces.

The wheel is built outside the UOS workstation and must be transferred with its hash and manifest. A missing `bwrap` is reported as a warning because Linux runner selection may use Landlock; a smoke failure that reports unavailable sandbox enforcement stops the deployment stage.

## Alternatives considered

**Transfer the full source checkout.** Rejected for the first stage because it adds Node, pnpm, native addon, dependency, and build variability before the target CLI behavior is known.

**Build the ARM64 executable on the Windows x64 workstation.** Rejected because `node-pty` and the manylinux glibc contract require a native ARM64 Linux build or an equivalent native CI runner.

**Use a fixed temporary response path for the gateway probe.** Rejected because a predictable path can be replaced by another local process; the preflight uses `mktemp` and removes the response after validation.
