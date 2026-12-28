#!/bin/bash
# app/bin/update.sh —— 检查并更新 DSH 与 Node 运行时
#
# 用法（两种都支持）：
#   /var/apps/deepseek-harness/target/bin/update.sh            # 给人看
#   DSH_PROGRESS=1 .../bin/update.sh                           # 给控制面板解析（带 @@ 标记）
#
# 日常不需要手动跑：应用每次启动都会在后台检测（24 小时节流），有新版本才下载。
# 更新完成后到应用中心「停止 → 启动」或点控制面板的「立即生效」，新版本才生效。
set -u
# 允许脱离生命周期环境手动运行
export TRIM_APPDEST="${TRIM_APPDEST:-/var/apps/deepseek-harness/target}"
export TRIM_PKGETC="${TRIM_PKGETC:-/var/apps/deepseek-harness/etc}"
export TRIM_PKGVAR="${TRIM_PKGVAR:-/var/apps/deepseek-harness/var}"
export TRIM_TEMP_LOGFILE="${TRIM_TEMP_LOGFILE:-/dev/null}"
. "$(dirname "$0")/dsh-lib.sh"
load_conf

# 机器可读标记（控制面板据此显示进度）
PROG=0
[ -n "${DSH_PROGRESS:-}" ] && PROG=1
mark() { [ "$PROG" = "1" ] && printf '%s\n' "$@"; return 0; }
mark "@@STEP:start"

echo "== DeepSeek Harness 更新 =="
ensure_node_runtime || { mark "@@STEP:error"; exit 1; }
BIN="$(node_bin)"
mkdir -p "$TRIM_PKGVAR/log"
UPDLOG="$TRIM_PKGVAR/log/update.log"

CUR_DSH=$(dsh_installed_version 2>/dev/null); CUR_DSH=${CUR_DSH:-未安装}
CUR_NODE=$(basename "$(runtime_dir)" 2>/dev/null | sed -E 's/^node-v([0-9.]+)-linux.*/\1/')
[ -z "$CUR_NODE" ] && CUR_NODE="$NODE_VERSION"
LATEST_DSH=$(dsh_latest_version)
LATEST_NODE=$(node_latest_version)
mark "@@CUR:${CUR_DSH}|${CUR_NODE}"
mark "@@NEW:${LATEST_DSH:-}|${LATEST_NODE:-}"
mark "@@STEP:query"

echo "当前：DSH $CUR_DSH / Node v$CUR_NODE"
echo "最新：DSH ${LATEST_DSH:-查询失败} / Node ${LATEST_NODE:+v}${LATEST_NODE:-查询失败}"
echo "npm:  $NPM_REGISTRY"
echo "node: $NODE_MIRROR"
echo

UPDATED=0

# ---------- 1) DSH：直接经 npm 升级，不动离线负载 ----------
if [ -z "$LATEST_DSH" ]; then
    echo "[1/2] 查询 DSH 最新版本失败（检查网络或 dsh.conf 里的 NPM_REGISTRY），跳过。"
elif [ "$LATEST_DSH" = "$CUR_DSH" ]; then
    echo "[1/2] DSH 已是最新（$CUR_DSH），跳过。"
else
    mark "@@STEP:dsh"
    echo "[1/2] 升级 DSH：$CUR_DSH → $LATEST_DSH ..."
    echo "[$(date '+%F %T')] 手动更新 DSH：$CUR_DSH → $LATEST_DSH" >> "$UPDLOG"
    if PATH="$BIN:$PATH" npm install -g --prefix "$TRIM_PKGVAR/dsh" \
        --registry "$NPM_REGISTRY" --no-fund --no-audit --loglevel notice \
        "@deepseek-ai/dsh@$LATEST_DSH" >> "$UPDLOG" 2>&1; then
        UPDATED=1
        echo "    完成，重启应用后生效。"
        echo "[$(date '+%F %T')] 手动更新 DSH 完成：$LATEST_DSH" >> "$UPDLOG"
    else
        echo "    失败，详见 $UPDLOG"
        echo "[$(date '+%F %T')] 手动更新 DSH 失败，保持 $CUR_DSH" >> "$UPDLOG"
        mark "@@STEP:error"
        mark "@@UPDATED:$UPDATED"
        exit 1
    fi
fi

# ---------- 2) Node：下载官方/镜像 tarball，解到 runtime/ ----------
if [ -z "$LATEST_NODE" ]; then
    echo "[2/2] 查询 Node 最新版本失败，跳过。"
elif [ "$LATEST_NODE" = "$CUR_NODE" ]; then
    echo "[2/2] Node 已是最新（v$CUR_NODE），跳过。"
else
    mark "@@STEP:node"
    echo "[2/2] 升级 Node：v$CUR_NODE → v$LATEST_NODE ..."
    tag=$(arch_tag)
    staging="$TRIM_PKGVAR/runtime/.staging-node-v$LATEST_NODE"
    rm -rf "$staging"
    mkdir -p "$staging"
    if curl -sL --max-time 900 -o "$staging/node.tar.xz" \
            "$NODE_MIRROR/v$LATEST_NODE/node-v$LATEST_NODE-linux-$tag.tar.xz" \
        && tar -xJf "$staging/node.tar.xz" -C "$staging" \
        && mv "$staging/node-v$LATEST_NODE-linux-$tag" "$TRIM_PKGVAR/runtime/node-v$LATEST_NODE-linux-$tag"; then
        rm -rf "$staging"
        UPDATED=1
        prune_old_runtimes
        echo "    完成，重启应用后生效（旧版本已清理）。"
        echo "[$(date '+%F %T')] 手动更新 Node 完成：v$LATEST_NODE" >> "$UPDLOG"
    else
        rm -rf "$staging"
        echo "    失败，保持 v$CUR_NODE。"
        echo "[$(date '+%F %T')] 手动更新 Node 失败，保持 v$CUR_NODE" >> "$UPDLOG"
        mark "@@STEP:error"
        mark "@@UPDATED:$UPDATED"
        exit 1
    fi
fi

mark "@@UPDATED:$UPDATED"
mark "@@STEP:done"

echo
if [ "$UPDATED" = "1" ]; then
    echo "已下载新版本。到应用中心「停止 → 启动」（或点控制面板的「立即生效」）后生效。"
else
    echo "全部已是最新，无需重启。"
fi
echo "日志：$UPDLOG"
exit 0
