# 源码说明

本目录是 DeepSeek Harness 飞牛 fnOS 非官方打包的 0.3.15 可编辑源码，包括：

- `appcenter/`：安装到 `/vol1/@appcenter/deepseek-harness/` 的程序文件（脚本、UI、配置）
- `var-apps/`：安装到 `/var/apps/deepseek-harness/` 的 manifest、生命周期脚本、wizard、图标
- `appconf/dsh.conf`：配置示例
- `original-scripts/`：0.3.14 基线脚本备份
- `PATCH.diff`：0.3.14 → 0.3.15 修改
- `SHA256SUMS.txt`：关键文件校验和

本目录不包含 `runtime/` 与 `dsh-offline/` 二进制离线负载；完整安装包见 GitHub Releases。
