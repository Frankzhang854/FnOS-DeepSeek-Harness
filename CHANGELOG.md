# Changelog

## v0.3.15 — 2026-12-28

### 重新打包

- 修正 0.3.15 fpk 内的 `dsh-lib.sh`/`dsh-proxy.mjs` 为 0.3.13+ 版本（恢复 `trusted-cidrs` 参数与 IPv6 trusted-host）；此前上传的 fpk 误含 0.3.12 旧文件。
### 修复

- 权限守护不再写死 `/vol1`，自动发现所有 `/vol<N>` 卷根（`/vol1`、`/vol2`、`/vol00` 等）。
- 当 `DSH_HOME` 位于其他卷（如 `/vol2`）且飞牛把卷根重置为 `d---------` 时，也能自动 `chmod o+rx` 修复，解决图片/文件附件 `EACCES: permission denied, open '/vol2'` 上传失败。
- 启动自检检查实际 `DSH_HOME` 的每个祖先目录，而不是只检查 `/vol1`。
- `dsh-vol1-perm-setup.sh` 写入 `/etc/dsh-vol1-perm.volumes`，列出发现的所有卷根；卸载时一并清理。

### 保留

- 0.3.14 的 root 生命周期与 `runuser` 降权运行 DSH/反向代理。
- 0.3.13 的 HTTP 反向代理、可信 IP 段（CIDR）面板、IPv4/IPv6 双栈监听。
- 0.3.12 的虚拟网卡访问支持。
- 0.3.11 的 Node 升级逻辑修复。

### 验证

- 生命周期脚本 `bash -n`、helper `sh -n` 通过；
- 在 fnOS 设备上以 root 运行 setup 脚本成功，timer 为 active；
- 生成的 fpk 包含 0.3.15 manifest、新 helper 与 systemd 单元。

## v0.3.14 — 2026-12-24

### 新增

- 将 `/vol1` 权限修复融入安装包：
  - 安装/升级时执行 `chmod o+rx /vol1`；
  - 安装并启用 `dsh-vol1-perm.service` / `dsh-vol1-perm.timer`（每 30 秒检查）；
  - 新增 `appcenter/bin/dsh-vol1-perm`、`dsh-vol1-perm-setup.sh` 及 systemd 单元。
- 生命周期以 root 执行特权准备，`cmd/main` 和 `cmd/config_callback` 通过 `runuser` 降权到 `dsh-runner` 运行 DSH/反向代理。
- 卸载时清理 `/vol1` 权限守护文件。
- 控制面板 root 入口在页面渲染时幂等检查/补装权限守护。

### 保留

- 0.3.13 的 HTTP 反向代理、可信 IP 段（CIDR）面板、IPv4/IPv6 双栈监听。
- 0.3.12 的虚拟网卡访问支持。
- 0.3.11 的 Node 升级逻辑修复（按 DSH `engines.node` 选择最新兼容版本）。

### 验证

- 生命周期脚本 `bash -n` 通过；
- `dsh-vol1-perm-setup.sh` 以 root 运行成功，timer 为 active；
- `cmd/main status` 以 root 调用时成功降权到 `dsh-runner`；
- fpk 包含 0.3.14 manifest、root privilege 与新增守护文件。

## v0.3.13 — 2026-12-23

- 反向代理改为 Node HTTP 代理，支持 keep-alive、WebSocket、SSE；
- 支持控制面板填写可信 IP 段（CIDR），Host 命中网段时重写 Host/Origin；
- 支持 IPv4/IPv6 双栈监听；
- 修复反向代理下 token 登录和 WebSocket 转发；
- 保留 Node 升级逻辑修复。

## v0.3.12 — 2026-12-23

- 新增内置反向代理，DSH 内部监听 `127.0.0.1`；
- 对外监听 `0.0.0.0:<端口>`，支持 Tailscale、节点小宝、NetBird 等虚拟 IP 访问；
- 控制面板打开工作台时按当前访问主机重写 DSH 地址；
- 保留 Node 升级逻辑修复。

## v0.3.11 — 2026-12-23

- 修复 Node 更新脚本写死 v22 的问题；
- 按 DSH `engines.node` 使用 semver 选择最新兼容 Node；
- 面板和运行目录匹配放宽到所有 Node 大版本；
- 应用包版本号由 `0.3.10` 提升到 `0.3.11`。

## 0.3.10 及更早

- 原飞牛 fnOS 非官方打包基础版本（Node 22 离线负载、DSH 离线安装、面板更新检查）。

