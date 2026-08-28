# UOS 20 ARM64 部署工具包

[English](README.md) | 中文

本目录提供在 UOS 20 ARM64 上运行 `dsh` headless CLI 的第一阶段部署工具。先在原生 Linux ARM64 runner 上构建 `manylinux_2_28_aarch64` runtime wheel，再把离线目录传入 UOS；CLI 验收通过后再考虑迁移完整源码树。

## 构建交付目录

使用仓库原生 ARM64 workflow 的 `node24-linux-arm64` 目标。本版本生成的 wheel 文件名为 `deepseek_harness_runtime_bin-0.1.2a1-py3-none-manylinux_2_28_aarch64.whl`。

等价的原生 ARM64 checkout 构建命令为：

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

这些命令应在原生 ARM64 CI runner 或等价的 ARM64 Linux 构建机运行，不要在 Windows x64 开发主机上生成发布 wheel。

wheel 生成后，在 checkout 根目录运行 `package-offline.sh`：

```bash
ops/uos/package-offline.sh \
  --wheel dist-python/deepseek_harness_runtime_bin-0.1.2a1-py3-none-manylinux_2_28_aarch64.whl \
  --output dsh-uos-offline
```

输出目录包含 wheel、`SHA256SUMS`、`BUILD-MANIFEST.txt`、许可证文件、双语部署说明和两个 UOS 脚本，不包含源码 checkout 或 `node_modules`。

## 执行 UOS 预检

把输出目录复制到 UOS 后运行：

```bash
./preflight.sh --output ./dsh-uos-preflight.txt
```

内部兼容网关需要通过机器密钥存储导出地址和密钥，再探测 `/models`：

```bash
export DEEPSEEK_BASE_URL='https://<internal-gateway>/v1'
read -rsp 'API key: ' DEEPSEEK_API_KEY
export DEEPSEEK_API_KEY
printf '\n'
./preflight.sh --gateway "$DEEPSEEK_BASE_URL" --check-gateway
```

报告只记录主机信息和通过/警告/失败结果，不写入密钥。架构、glibc、Python/venv 或网关失败时停止本阶段。缺少 `bwrap` 只产生警告；后续 smoke 测试必须证明 Landlock runner 可用。带模型的 smoke 必须设置 `DEEPSEEK_BASE_URL`，不会回退到公网端点。

## 安装并验收 CLI

安装前先校验交付目录：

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

先运行不调用模型的检查：

```bash
./smoke-headless.sh --skip-model --workspace "$HOME/dsh-uos-workspace" --home "$DSH_HOME"
```

再运行网关检查：

```bash
./smoke-headless.sh \
  --workspace "$HOME/dsh-uos-workspace" \
  --home "$DSH_HOME" \
  --model '<internal-model-id>' \
  --keep
```

`--model` 是组合配置中预期的模型 ID，不会修改配置。smoke 脚本会先关闭遥测，再从指定 workspace 启动 dsh（该目录就是运行时的 sandbox 根），独立验证模型标记、工具创建的精确文件、对 workspace 旁临时路径的拒绝写入、`.jsonl` 或 `.jsonl.zstd` 会话持久化、没有新增 TCP 监听，以及明确的 `SANDBOX_UNAVAILABLE` 失败。模型回复本身不算文件操作证据。

如果网关使用的模型 ID 不是 `deepseek-v4-flash`，创建 `$DSH_HOME/profiles/headless/cordis.patch.yml`：

```yaml
- id: agent-default-model
  config:
    provider: deepseek-official
    model: '<internal-model-id>'
```

patch 中不要保存凭据。把相同的模型 ID 传给 `smoke-headless.sh --model`，以检查组合后的 profile。

## 验收与回滚

两次独立 smoke 运行成功、会话文件持久化、workspace 外写入被拒绝、headless 进程退出，并且 sandbox 报告为 `full` 或已审查的 `partial` 后，才接受第一阶段。headless 不打开服务端口；使用 `ss -ltn` 独立确认。

每个版本保存在 `$HOME/dsh-uos/versions/0.1.2a1` 之类的目录，通过 `current` 符号链接或 wrapper 选择虚拟环境。回滚只切换到旧版本，不替换 UOS 系统库。

CLI 阶段通过前不要把完整 TypeScript checkout 带入内网。后续源码迁移需要原生 ARM64 Node 24、pnpm 11.7，并分别验证 `node-pty`、`bwrap`/Landlock、Web、SDK 和 ACP。
