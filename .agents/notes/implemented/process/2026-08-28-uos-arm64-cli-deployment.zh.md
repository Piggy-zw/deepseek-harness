# Agent Note: UOS ARM64 CLI 部署工具包

状态：已实现

[English](2026-08-28-uos-arm64-cli-deployment.md) | 中文

## 问题

UOS 20 ARM64 需要在完整源码树或 Web 表层进入内网前，先有一条可重复的离线 headless `dsh` CLI 路径。运行时必须匹配目标架构，并提供足够的独立证据来区分模型、工具、持久化、监听端口和 sandbox 路径是否正常。

## 决策

第一阶段部署保持在核心运行时之外：在原生 ARM64 runner 上构建 `node24-linux-arm64`，打包生成的 `manylinux_2_28_aarch64` runtime wheel，只传输离线交付目录。交付目录包含 wheel、许可证文件、构建清单、SHA-256 记录以及 `ops/uos/` 下的 POSIX 脚本。

`preflight.sh` 记录 UOS 主机信息，检查 aarch64、glibc 2.28 或更高版本、支持虚拟环境的 Python 3.10 或更高版本、可写的 home 存储、可选本地工具，以及可选的内部网关 `/models` 请求。它不会把 Bearer 密钥写入报告。

`smoke-headless.sh` 使用显式 `DSH_HOME` 和 workspace，并在模型检查前切换到该 workspace，使运行时的 workspace-write 根目录对齐；带模型运行必须显式设置 `DEEPSEEK_BASE_URL`，不会回退到公网端点。它验证 CLI 版本、帮助、headless 组合配置、可选模型输出、模型创建的精确文件内容、对 workspace 旁临时路径的拒绝写入、`.jsonl` 或 `.jsonl.zstd` 形式的会话持久化、没有新增监听 TCP 套接字、sandbox runner 可用性、耗时，以及 `/usr/bin/time` 存在时的最大常驻内存。无密钥模式只运行启动器检查，不假装执行了模型或会话。

`package-offline.sh` 只接受 Linux ARM64 manylinux wheel，复制双语部署说明、脚本和必要的许可证文件，为所有传输文件生成 `SHA256SUMS`，并在 `BUILD-MANIFEST.txt` 中记录源码 commit 和 tag。脚本拒绝意外的 wheel 文件名；除非传入 `--force`，否则不会覆盖已有目标文件。

部署指南要求把凭据放在环境或外部密钥存储中，在内网运行中显式关闭遥测，使用用户目录虚拟环境和显式 `$DSH_HOME`，并通过选择旧版本目录回滚。它不增加内网专用 profile，也不改变 profile 组合。

## 验证

脚本通过 shell 语法检查，并在开发主机上使用 `--help` 执行探针。仓库源码 CLI 通过 `--help`、`--version` 和 Web profile 配置 dump。Python SDK 源码测试在 `PYTHONPATH` 加入两个源码目录后通过。由于开发主机是 Windows x64，ARM64 可执行文件和 manylinux 兼容性仍由发布 runner 检查。

## 后果

UOS 可以在不安装 Node.js、pnpm 或源码 checkout 的情况下验证最小 CLI 路径。runtime wheel 继续作为唯一的架构专用二进制约定，脚本提供可重复的证据，并在迁移 TypeScript、Web、SDK 或 ACP 表层前提供明确的停止点。

wheel 在 UOS 工作站之外构建，必须与哈希和清单一起传输。缺少 `bwrap` 会记录为警告，因为 Linux runner 可能选择 Landlock；如果 smoke 报告 sandbox 不可用，则停止当前部署阶段。

## 替代方案

**传输完整源码 checkout。** 第一阶段不采用，因为它会在确认目标 CLI 行为前引入 Node、pnpm、原生 addon、依赖和构建差异。

**在 Windows x64 开发主机上构建 ARM64 可执行文件。** 不采用，因为 `node-pty` 和 manylinux glibc 约定需要原生 ARM64 Linux 构建或等价的原生 CI runner。

**为网关探测使用固定临时响应路径。** 不采用，因为可预测路径可能被其他本地进程替换；预检使用 `mktemp`，校验后删除响应文件。
