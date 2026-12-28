# FnOS-DeepSeek-Harness\n\nDeepSeek Harness 的飞牛 fnOS 非官方打包（x86_64 / ARM64）。

本仓库提供可编辑源码、版本变更记录，以及可在 fnOS 应用中心手动安装的 `.fpk` 安装包（发布在 GitHub Releases）。

> 非官方社区打包，与 DeepSeek 官方无关。上游项目：[deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness)。

## 最新版本

当前版本：**v0.3.15**

- Release：<https://github.com/Frankzhang854/FnOS-DeepSeek-Harness/releases/tag/v0.3.15>
- 安装包：`deepseek-harness-0.3.15-all.fpk`
- 更新记录：[CHANGELOG.md](CHANGELOG.md)

发布包为未签名 fpk，适合本机侧载/调试。

## 主要功能

- 内置 Node.js 运行时与 DSH 离线安装负载，首次启动可离线完成安装。
- 首次启动后自动检测并更新 DSH 与 Node 运行时（需要联网，走可配置的镜像源）。
- 内置 HTTP 反向代理：
  - 对外监听 IPv4 `0.0.0.0:<端口>` 和 IPv6 `[::]:<端口>`；
  - DSH 只监听内部回环端口（默认 `127.0.0.1:3081`）；
  - 支持 HTTP keep-alive、WebSocket、SSE；
  - 支持通过节点小宝、Tailscale、NetBird 等虚拟 IP 访问。
- 控制面板「可信 IP 段」：
  - 填写 CIDR 后，代理对命中网段的 Host 自动重写 Host/Origin，使 DSH 接受；
  - 支持 IPv4 / IPv6 CIDR，保存后立即生效；
  - 不命中网段的 Host 仍按 DSH 自身的精确 trustedHosts 规则校验。
- 附件权限修复（0.3.15 起支持所有 `/vol<N>` 卷根）：
- 安装/升级时自动修复 `/vol1` 可读权限；
- 0.3.15 起权限守护自动发现所有 `/vol<N>` 卷根（`/vol1`、`/vol2`、`/vol00` 等），DSH_HOME 位于其他卷时同样修复；
- 安装 `dsh-vol1-perm.timer` 每 30 秒检查，防止飞牛把 `/vol1` 重置为不可读；
  - 解决图片/文件上传时的 `EACCES: permission denied, open '/vol1'`。
- 适配 fnOS 的 root 生命周期：只有安装/升级/启动前的特权准备以 root 执行，DSH 与反向代理服务本身降权到 `dsh-runner` 运行。

## 安装

1. 在飞牛 fnOS 应用中心选择「手动安装」，上传 Release 中的 `.fpk` 文件。
2. 按向导选择服务端口（默认 `3080`）并安装。
3. 安装完成后启动应用。
4. 打开应用控制面板：
   ```text
   http://<NAS_IP>:5666/cgi/ThirdParty/deepseek-harness/index.cgi/?panel=1
   ```
5. 首次打开时，应用会确认/安装 `/vol1` 权限守护；也可以手动检查：
   ```bash
   stat -c '%A %a %U:%G' /vol1
   systemctl is-active dsh-vol1-perm.timer
   ```

> 从旧版本升级时，建议先在应用中心停止应用，再安装新 fpk；数据目录默认保留。

## 访问 DSH

安装启动后，默认 DSH 对外端口是 `3080`：

```text
http://<NAS_IP>:3080/
```

也可以通过虚拟网卡访问，例如：

```text
http://<节点小宝虚拟IP>:3080/
http://<Tailscale IP>:3080/
http://<NetBird IP>:3080/
```

如果通过虚拟 IP 访问返回 `403`，在控制面板的「可信 IP 段」中填写对应的 CIDR，例如：

```text
100.66.0.0/16
100.64.0.0/10
192.168.88.0/24
```

多个网段可用空格、逗号或换行分隔。填写后点击「保存并生效」，代理会热加载，无需重启应用。

> 「可信 IP 段」匹配的是浏览器访问 DSH 时使用的 **Host IP**，不是客户端来源 IP。`0.0.0.0/0` 或 `::/0` 会信任所有 IPv4/IPv6 Host，请只在可信网络使用。

## 控制面板说明

控制面板提供：

- **打开工作台**：进入 DSH Web UI。
- **更新**：检查/下载 DSH 与 Node 官方更新；下载完成后点击「立即生效」重启应用。
- **可信 IP 段**：填写 CIDR 并保存。
- **卸载**：控制卸载时是否保留应用数据。

## 常用命令

### 查看监听与进程

```bash
# 对外代理和 DSH 内部监听
ss -ltnp | grep -E ':3080\b|:3081\b'

# 当前 DSH 与代理进程
ps -o user,pid,cmd -p "$(cat /vol1/@appdata/deepseek-harness/dsh.pid)" \
      -p "$(cat /vol1/@appdata/deepseek-harness/proxy.pid)"
```

正常情况下：

- `0.0.0.0:3080` 和 `[::]:3080` 为反向代理；
- `127.0.0.1:3081` 为 DSH；
- 两个进程的用户都应为 `dsh-runner`。

### 检查 /vol1 权限守护

```bash
stat -c '%A %a %U:%G' /vol1
systemctl is-active dsh-vol1-perm.timer
systemctl status dsh-vol1-perm.timer --no-pager
```

正常预期：

- `/vol1` 的 other 位包含 `r-x`（例如 `d------r-x`）；
- timer 为 `active`；
- `systemctl status` 中 `Trigger` 会在 30 秒内再次运行。

手动执行一次检查：

```bash
sudo /usr/local/bin/dsh-vol1-perm
```

### 日志

```bash
tail -n 100 /vol1/@appdata/deepseek-harness/log/dsh.log
tail -n 100 /vol1/@appdata/deepseek-harness/log/proxy.log
tail -n 100 /vol1/@appdata/deepseek-harness/log/update.log
tail -n 100 /vol1/@appdata/deepseek-harness/log/install.log
tail -n 100 /vol1/@appdata/deepseek-harness/log/vol1-perm-setup.log
```

### 配置

配置文件位于：

```text
/vol1/@appconf/deepseek-harness/dsh.conf
```

常用可选项：

```bash
# npm 源 / Node 下载镜像
NPM_REGISTRY="https://registry.npmmirror.com"
NODE_MIRROR="https://registry.npmmirror.com/-/binary/node"

# 反向代理对外监听地址（默认 0.0.0.0；0.0.0.0/:: 同时监听 IPv4+IPv6）
# DSH_PROXY_BIND="0.0.0.0"

# DSH 内部端口（默认 3081，不能与对外端口相同）
# DSH_INTERNAL_PORT="3081"

# 精确可信 Host（CIDR 请用控制面板的「可信 IP 段」）
# DSH_TRUSTED_HOSTS="192.168.1.10"

# 公告地址（官方远程连接二维码/登录链接使用）
# DSH_PUBLIC_URL="http://<NAS_IP>:3080/"
```

修改配置后重启应用生效。可信 IP 段保存在：

```text
/vol1/@appdata/deepseek-harness/trusted-cidrs
```

### 重启/更新

- 应用中心：停止 → 启动。
- 控制面板：下载更新后点击「立即生效」。
- DSH 本体与 Node 运行时由应用内更新脚本管理；应用包版本（`0.3.15`）需要安装新的 fpk 才会变化。

### 手动重装 /vol1 守护

```bash
# 需要 root
bash /vol1/@appcenter/deepseek-harness/bin/dsh-vol1-perm-setup.sh
```

### 卸载

在 fnOS 应用中心卸载即可。`uninstall_callback` 会停用并移除：

- `/etc/systemd/system/dsh-vol1-perm.timer`
- `/etc/systemd/system/dsh-vol1-perm.service`
- `/usr/local/bin/dsh-vol1-perm`

是否删除 DSH 数据由控制面板「卸载」选项决定，默认保留。

## 从源码构建

本仓库 `source/` 包含可编辑源码，但不包含约 150MB 的 `runtime/`、`dsh-offline/` 二进制离线负载。完整 fpk 请从 Releases 下载；如需自行打包，需要：

- fnOS 设备上的 `fnpack`（例如 `/usr/trim/bin/fnpack`）；
- 与架构匹配的 `runtime/node-v22.22.2-linux-<arch>.tar.xz`；
- `dsh-offline/` 离线负载。

在设备上准备一个 fnpack 工程目录（`manifest`、`app/`、`cmd/`、`config/`、`wizard/`、图标），把 `source/` 中对应文件放入后执行：

```bash
fnpack build --nosign
```

生成的 `.fpk` 为未签名包，仅用于本机安装/调试。

## 注意事项

- **非官方打包**：与 DeepSeek 官方无关；请自行评估安全风险。
- **未签名 fpk**：GitHub Release 中的包使用 `--nosign` 生成，适合侧载；正式分发/上架需要开发者证书签名。
- **root 生命周期**：为安装 `/vol1` 权限守护，应用包使用 `run-as=root` 的生命周期脚本；DSH 和反向代理已通过 `runuser` 降权到 `dsh-runner`。由于官方应用商店通常不接受 root 生命周期，本包定位为本机侧载。
- **HTTPS 混合内容**：如果 fnOS 面板使用 `https://<NAS_IP>:5667` 访问，而 DSH 是 HTTP `3080`，浏览器可能拦截窗口内的 HTTP iframe。请使用 HTTP 面板（5666）访问，或在浏览器新标签页直接打开 DSH 地址。
- **网络暴露**：端口 `3080` 会监听全部网卡；不要直接暴露到不可信公网。远程访问建议使用 Tailscale/NetBird/节点小宝或可信反向代理，并保留 DSH 登录认证。
- **可信 IP 段**：只信任 Host IP 命中网段的请求，不代表免登录；不要填写过宽网段。
- **/vol1 权限**：飞牛可能重置 `/vol1` 权限；本包通过 `dsh-vol1-perm.timer` 每 30 秒恢复 `o+rx`。如上传图片仍失败，先检查该 timer 和 `dsh-attach-perm.log`。
- **升级覆盖**：应用包升级可能覆盖脚本；升级后请检查 timer 是否仍 active，必要时重新安装/运行 setup 脚本。
- **数据备份**：升级/卸载前请备份 `/vol1/@appdata/deepseek-harness` 和 `/vol1/@appconf/deepseek-harness`。

## 目录结构

```text
.
├── README.md
├── CHANGELOG.md
└── source/
    ├── appcenter/          # 安装到 /vol1/@appcenter/deepseek-harness/
    ├── var-apps/           # manifest、cmd、config、wizard、图标
    ├── appconf/            # dsh.conf 示例
    ├── original-scripts/   # 0.3.13 基线备份
├── PATCH.diff          # 0.3.14 → 0.3.15 差异
    └── SHA256SUMS.txt      # 关键文件校验和
```

## 版本管理

- 版本号遵循 `MAJOR.MINOR.PATCH`，当前为 `0.3.15`。
- 每个版本使用 Git tag（如 `v0.3.15`）并在 GitHub Releases 发布对应 `.fpk` 和校验文件。
- 变更记录见 [CHANGELOG.md](CHANGELOG.md)。
- 历史版本保留在 Releases 中，不覆盖已发布资产。

## 致谢

- 上游 DSH 项目：[deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness)
- 原飞牛非官方打包作者与社区
