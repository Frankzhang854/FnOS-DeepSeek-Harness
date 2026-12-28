#!/bin/bash
# dsh-lib.sh —— DeepSeek Harness 飞牛应用共享函数库
# 由 cmd/ 生命周期脚本 source。不要直接执行。

# 应用包内置的离线 Node 版本（仅首次解包/回退用；线上最新版由 node_latest_version 决定）
NODE_VERSION="22.22.2"
DSH_PKG="@deepseek-ai/dsh"

# ---------- 配置 ----------
load_conf() {
    # 应用用户可能没有家目录，npm 缓存/配置全部重定向到应用数据目录
    export HOME="$TRIM_PKGVAR/home"
    export npm_config_cache="$TRIM_PKGVAR/.npm-cache"
    mkdir -p "$HOME" "$npm_config_cache"
    NPM_REGISTRY="https://registry.npmmirror.com"
    NODE_MIRROR="https://registry.npmmirror.com/-/binary/node"
    CONF_FILE="$TRIM_PKGETC/dsh.conf"
    if [ -f "$CONF_FILE" ]; then
        # shellcheck disable=SC1090
        . "$CONF_FILE"
    fi
    # 版本索引与下载目录同源（dsh.conf 若改了 NODE_MIRROR，索引自动跟随）
    NODE_INDEX="$NODE_MIRROR/index.json"
    # 让 DSH 及其子进程（npm/pnpm 装插件）默认也走配置的镜像源
    export npm_config_registry="$NPM_REGISTRY"
}

# ---------- 端口 ----------
# 优先级：向导值 wizard_port > 配置文件 port= > manifest service_port(3080)
dsh_port() {
    local p=""
    if [ -n "$wizard_port" ]; then
        p="$wizard_port"
    elif [ -f "$TRIM_PKGETC/port" ]; then
        p="$(cat "$TRIM_PKGETC/port" 2>/dev/null)"
    fi
    case "$p" in
        ''|*[!0-9]*) p="3080" ;;
    esac
    if [ "$p" -lt 1024 ] || [ "$p" -gt 65535 ]; then
        p="3080"
    fi
    echo "$p"
}

save_port() {
    mkdir -p "$TRIM_PKGETC"
    dsh_port > "$TRIM_PKGETC/port" 2>/dev/null || echo "3080" > "$TRIM_PKGETC/port"
}

# ---------- 反向代理 / 内部端口 ----------
# DSH 的 --host 只接受一个具体本机 IP（拒绝 0.0.0.0），所以对外由内置 TCP
# 反向代理监听所有网卡，DSH 自己只监听回环地址的内部端口。
dsh_proxy_bind() {
    echo "${DSH_PROXY_BIND:-0.0.0.0}"
}

# DSH 内部后端端口：默认 3081，必须与对外端口不同
dsh_internal_port() {
    local ext p
    ext=$(dsh_port)
    p="${DSH_INTERNAL_PORT:-3081}"
    case "$p" in ''|*[!0-9]*) p=3081 ;; esac
    if [ "$p" -lt 1024 ] || [ "$p" -gt 65535 ] || [ "$p" = "$ext" ]; then
        p=$((ext + 1))
        [ "$p" -gt 65535 ] && p=$((ext - 1))
    fi
    echo "$p"
}

# DSH 公告地址（--public-url）。默认用物理局域网 IP + 对外端口，
# 这样 web.url 仍是浏览器可访问的地址，而不是 127.0.0.1 内部端口。
dsh_public_url() {
    local u="${DSH_PUBLIC_URL:-}"
    if [ -z "$u" ]; then
        u="http://$(lan_ip):$(dsh_port)/"
    fi
    echo "$u"
}

# 反向代理访问时允许的 Host 列表（每行一个）。
# 默认包含物理 IP、主机名、dsh.conf 中的 DSH_TRUSTED_HOSTS，以及本机所有
# 非回环 IPv4（tun0 / tailscale0 等虚拟网卡地址会自动加入）。
dsh_trusted_hosts() {
    local h ip seen=" "
    local -a cands=()
    for h in ${DSH_TRUSTED_HOSTS:-}; do
        cands+=("$h")
    done
    cands+=("$(lan_ip)")
    h=$(hostname 2>/dev/null) && cands+=("$h")
    while IFS= read -r ip; do
        [ -n "$ip" ] && cands+=("$ip")
    done < <(ip -4 -o addr show 2>/dev/null | awk '$2 != "lo" {print $4}' | cut -d/ -f1)
    # IPv6 地址按 DSH trustedHosts 要求使用方括号形式；排除 link-local
    while IFS= read -r ip; do
        [ -n "$ip" ] || continue
        ip="${ip%%%*}"
        case "$ip" in fe80:*) continue ;; esac
        cands+=("[$ip]")
    done < <(ip -6 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1)
    for h in "${cands[@]}"; do
        [ -n "$h" ] || continue
        case "$seen" in *" $h "*) continue ;; esac
        seen="$seen$h "
        echo "$h"
    done
}

# ---------- 局域网 IP ----------
lan_ip() {
    local ip
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
    if [ -z "$ip" ]; then
        ip=$(hostname -I 2>/dev/null | awk '{print $1}')
    fi
    [ -z "$ip" ] && ip="127.0.0.1"
    echo "$ip"
}

# ---------- 控制面板地址 / 应用说明文本 ----------
# 面板的固定地址（?panel=1 始终跳过"直接进入工作台"）
panel_url() {
    local port
    port=$(cat "$TRIM_PKGETC/port" 2>/dev/null | tr -d '\r\n')
    case "$port" in ''|*[!0-9]*) port=3080 ;; esac
    printf 'http://%s/cgi/ThirdParty/deepseek-harness/index.cgi/?panel=1' "$(lan_ip)"
}

# 写设置页提示（wizard/config），地址与端口按当前实况填入
write_wizard_config() {
    local f="$1" url="$2" port="$3"
    cat > "$f" <<EOF
[
  {
    "stepTitle": "DeepSeek Harness 设置",
    "items": [
      {
        "type": "tips",
        "helpText": "版本升级地址：${url}（已按本机当前 IP 自动填写，可直接复制到浏览器打开；建议收藏。修改端口后需在应用中心重启应用才能生效。卸载应用时是否连带删除数据，可在应用控制面板「卸载」一栏切换，默认保留。）"
      },
      {
        "type": "text",
        "field": "wizard_port",
        "label": "服务端口",
        "initValue": "${port}",
        "rules": [
          {
            "required": true,
            "message": "请输入端口号"
          },
          {
            "pattern": "^[0-9]{2,5}$",
            "message": "请输入 2-5 位数字端口"
          }
        ]
      }
    ]
  }
]
EOF
    chmod 644 "$f" 2>/dev/null
}

# 把控制面板地址写进「应用说明」(manifest 的 desc) 与「设置页提示」(wizard/config)。
# 这两个文件是静态文本，打包时无法预知 NAS 的 IP，所以安装时、以及每次启动时
# 按当前局域网 IP 重写一遍 —— DHCP 换了地址也能自动跟上。
# 幂等实现：先剥掉上一次追加的「控制面板地址：…」再重新追加，不会越写越长。
#
# 注意：目录布局有两处 ——
#   应用描述/说明（manifest、wizard/、cmd/）在 /var/apps/<app>/
#   程序本体（bin/、ui/）在 $TRIM_APPDEST（= /vol1/@appcenter/<app>）
# 两处都尝试写，按真实路径去重（target 是指向 appcenter 的软链）。
refresh_app_text() {
    local port url r real w
    port=$(cat "$TRIM_PKGETC/port" 2>/dev/null | tr -d '\r\n')
    case "$port" in ''|*[!0-9]*) port=3080 ;; esac
    url=$(panel_url)

    local seen=" "
    for r in "${TRIM_APPDEST:-}" /var/apps/deepseek-harness; do
        [ -n "$r" ] && [ -d "$r" ] || continue
        real=$(readlink -f "$r" 2>/dev/null || echo "$r")
        case "$seen" in *" $real "*) continue ;; esac
        seen="$seen$real "

        # ---- 应用介绍（manifest: desc）→ 不再重写 ----
        # desc 里放的是根相对地址 /cgi/ThirdParty/deepseek-harness/index.cgi/?panel=1，
        # 应用中心与桌面同源，点击即按当前访问方式（IP / 主机名）解析，安装完立刻可点，
        # 也不受 manifest 属 root 无法写入的限制。

        # ---- 2) 设置页提示（wizard/config） ----
        w="$r/wizard/config"
        if [ -d "$r/wizard" ] && { [ -w "$w" ] || [ -w "$r/wizard" ]; }; then
            write_wizard_config "$w" "$url" "$port"
        fi
    done
    return 0
}

# ---------- Node 运行时（内置，按架构解包） ----------
arch_tag() {
    case "$(uname -m)" in
        x86_64)  echo "x64" ;;
        aarch64) echo "arm64" ;;
        *) echo "" ;;
    esac
}

# 当前生效的 Node 运行时目录
# 优先使用已落地的最高版本（后台自动升级会把新版本解到 runtime/node-v<版本>-linux-<arch>），
# 找不到再回退到应用包内置版本。这样"重启应用后生效"才真正生效。
runtime_dir() {
    local base tag best
    tag=$(arch_tag)
    base="$TRIM_PKGVAR/runtime"
    best=""
    if [ -n "$tag" ] && [ -d "$base" ]; then
        best=$(ls -1d "$base"/node-v*-linux-"$tag" 2>/dev/null | sort -V 2>/dev/null | tail -1)
    fi
    if [ -n "$best" ] && [ -x "$best/bin/node" ]; then
        echo "$best"
    else
        echo "$base/node-v$NODE_VERSION-linux-$(arch_tag)"
    fi
}

node_bin() {
    echo "$(runtime_dir)/bin"
}

# 只保留当前生效的 Node 运行时，删掉升级遗留的旧版本（每个约 30-60MB）
prune_old_runtimes() {
    local keep d
    keep="$(basename "$(runtime_dir)")"
    for d in "$TRIM_PKGVAR"/runtime/node-v*-linux-*; do
        [ -d "$d" ] || continue
        [ "$(basename "$d")" = "$keep" ] && continue
        rm -rf "$d" 2>/dev/null
    done
}

# 确保已从应用包内置压缩包解出对应架构的 Node；返回 0 成功
ensure_node_runtime() {
    local tag dir tarball
    tag=$(arch_tag)
    if [ -z "$tag" ]; then
        echo "不支持的 CPU 架构: $(uname -m)" > "$TRIM_TEMP_LOGFILE" 2>/dev/null
        return 1
    fi
    dir="$(runtime_dir)"
    if [ -x "$dir/bin/node" ]; then
        prune_old_runtimes
        return 0
    fi
    tarball="$TRIM_APPDEST/runtime/node-v$NODE_VERSION-linux-$tag.tar.xz"
    if [ ! -f "$tarball" ]; then
        echo "应用包缺少内置 Node 运行时: node-v$NODE_VERSION-linux-$tag.tar.xz" > "$TRIM_TEMP_LOGFILE" 2>/dev/null
        return 1
    fi
    mkdir -p "$TRIM_PKGVAR/runtime"
    if ! tar -xJf "$tarball" -C "$TRIM_PKGVAR/runtime" 2>>"$TRIM_PKGVAR/log/install.log"; then
        echo "解压内置 Node 运行时失败" > "$TRIM_TEMP_LOGFILE" 2>/dev/null
        return 1
    fi
    chmod -R u+rwX "$dir"
    [ -x "$dir/bin/node" ] || { echo "Node 解压后不可用" > "$TRIM_TEMP_LOGFILE" 2>/dev/null; return 1; }
    prune_old_runtimes
    return 0
}

# ---------- pnpm（DSH 安装插件时需要 spawn pnpm） ----------
# 独立目录存放，避免跟随 Node 运行时升级而丢失
ensure_pnpm() {
    local bin log pnpmbin
    bin="$(node_bin)"
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log"
    pnpmbin="$TRIM_PKGVAR/pnpm/bin"
    [ -x "$pnpmbin/pnpm" ] && return 0
    echo "[$(date "+%F %T")] 正在安装 pnpm..." >> "$log/install.log"
    if PATH="$bin:$PATH" npm install -g --prefix "$TRIM_PKGVAR/pnpm" \
        --registry "$NPM_REGISTRY" --no-fund --no-audit --loglevel error \
        pnpm >> "$log/install.log" 2>&1; then
        echo "[$(date "+%F %T")] pnpm 安装完成 ($( "$pnpmbin/pnpm" --version 2>/dev/null ))" >> "$log/install.log"
        return 0
    fi
    echo "[$(date "+%F %T")] pnpm 安装失败，插件安装功能不可用" >> "$log/install.log"
    return 1
}

# ---------- DSH 安装 / 更新 ----------
# 离线包目录（fpk 内置）：shared-js.tar.xz + overlay-<arch>.tar.xz
offline_dir() {
    echo "$TRIM_APPDEST/dsh-offline"
}

# 离线安装：解共享 JS 树 + 叠加当前架构平台包，全过程不联网
# 成功返回 0；离线负载缺失/损坏返回 1（由调用方回退在线 npm）
install_dsh_offline() {
    local tag od var log ver
    tag=$(arch_tag)
    [ -z "$tag" ] && return 1
    od="$(offline_dir)"
    var="$TRIM_PKGVAR"
    log="$var/log"
    mkdir -p "$log"
    [ -f "$od/shared-js.tar.xz" ] || return 1
    [ -f "$od/overlay-$tag.tar.xz" ] || return 1

    echo "[$(date '+%F %T')] 离线安装：解压共享 JS 树（不联网）..." >> "$log/install.log"
    rm -rf "$var/dsh"
    mkdir -p "$var/dsh"
    if ! tar -xJf "$od/shared-js.tar.xz" -C "$var" >> "$log/install.log" 2>&1; then
        echo "[$(date '+%F %T')] 离线安装：共享树解压失败" >> "$log/install.log"
        return 1
    fi
    echo "[$(date '+%F %T')] 离线安装：叠加 $tag 平台包..." >> "$log/install.log"
    if ! tar -xJf "$od/overlay-$tag.tar.xz" -C "$var" >> "$log/install.log" 2>&1; then
        echo "[$(date '+%F %T')] 离线安装：平台包叠加失败" >> "$log/install.log"
        return 1
    fi

    # 生成与 npm -g 等价的 bin/dsh 入口
    mkdir -p "$var/dsh/bin"
    chmod +x "$var/dsh/lib/node_modules/@deepseek-ai/dsh/lib/bin.js" 2>/dev/null
    ln -sf ../lib/node_modules/@deepseek-ai/dsh/lib/bin.js "$var/dsh/bin/dsh"

    if ! dsh_installed; then
        echo "[$(date '+%F %T')] 离线安装：入口校验失败" >> "$log/install.log"
        return 1
    fi

    # 启动自检：真正拉起一次，确认本平台原生模块齐全。
    # 踩过的坑：x64 平台包曾漏掉 node-addon-require-builtin / sharp-libvips / ripgrep，
    # 解压和入口校验都通过，但一启动就 MODULE_NOT_FOUND，表现为"装完点开没反应"。
    local spid sport slog nbin
    nbin="$(node_bin)/node"          # node_bin 返回 bin 目录，这里要可执行文件
    [ -x "$nbin" ] || nbin="$(runtime_dir)/bin/node"
    sport=$(( (RANDOM % 500) + 39500 ))
    slog="$log/smoke.log"
    ( cd "$var/dsh" && exec "$nbin" \
        "$var/dsh/lib/node_modules/@deepseek-ai/dsh/lib/bin.js" \
        web --no-open --host 127.0.0.1 --port "$sport" > "$slog" 2>&1 ) &
    spid=$!
    sleep 12
    if ! kill -0 "$spid" 2>/dev/null || ! grep -q 'dsh web: http' "$slog" 2>/dev/null; then
        kill -9 "$spid" 2>/dev/null
        echo "[$(date '+%F %T')] 离线安装：启动自检失败（本平台原生模块可能不全），详见 log/smoke.log" >> "$log/install.log"
        return 1
    fi
    kill "$spid" 2>/dev/null
    wait "$spid" 2>/dev/null
    echo "[$(date '+%F %T')] 离线安装：启动自检通过" >> "$log/install.log"

    ver=$(dsh_installed_version 2>/dev/null)
    echo "[$(date '+%F %T')] 离线安装完成：DSH ${ver:-unknown}（全程未联网）" >> "$log/install.log"
    return 0
}

# 首次安装（优先离线，失败回退在线下载约 600MB）
install_dsh() {
    local bin log
    bin="$(node_bin)"
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log" "$TRIM_PKGVAR/dsh"

    if install_dsh_offline; then
        return 0
    fi

    echo "[$(date '+%F %T')] 离线负载不可用，回退在线 npm 安装（约 600MB）..." >> "$log/install.log"
    PATH="$bin:$PATH" npm install -g --prefix "$TRIM_PKGVAR/dsh" \
        --registry "$NPM_REGISTRY" --no-fund --no-audit --loglevel info \
        "$DSH_PKG@latest" >> "$log/install.log" 2>&1
}

# 已安装则返回 0
dsh_installed() {
    [ -x "$TRIM_PKGVAR/dsh/lib/node_modules/$DSH_PKG/lib/bin.js" ]
}

# 已安装的 DSH 版本号
dsh_installed_version() {
    local pj="$TRIM_PKGVAR/dsh/lib/node_modules/$DSH_PKG/package.json"
    [ -f "$pj" ] || return 1
    sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$pj" | head -1
}

# npm 上最新版本号（查不到返回空）
dsh_latest_version() {
    local bin v
    bin="$(node_bin)"
    v=$(PATH="$bin:$PATH" npm view "$DSH_PKG" version --registry "$NPM_REGISTRY" 2>/dev/null | tail -1 | tr -d '[:space:]')
    case "$v" in
        ''|*[!0-9a-zA-Z.+-]*) echo "" ;;
        *) echo "$v" ;;
    esac
}

# 读取已安装 DSH 声明的 Node 引擎范围（例如 "^24.22.3 || >=26.13.1"）
# 读不到时返回 "*"，避免因缺少 package.json 而误判
dsh_node_engine() {
    local pj nbin
    pj="$TRIM_PKGVAR/dsh/lib/node_modules/$DSH_PKG/package.json"
    [ -f "$pj" ] || { echo "*"; return 0; }
    nbin="$(runtime_dir)/bin/node"
    [ -x "$nbin" ] || { echo "*"; return 0; }
    "$nbin" -e '
        const fs = require("fs");
        try {
            const p = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
            const r = p.engines && p.engines.node;
            process.stdout.write(typeof r === "string" && r.trim() ? r.trim() : "*");
        } catch (_) { process.stdout.write("*"); }
    ' "$pj" 2>/dev/null || echo "*"
}

# 当前 DSH 允许的最新 Node 版本号（查不到返回空）
# 用 npmmirror 的 index.json（按版本倒序），不要用 latest-v<主版本>.x/ 目录列表——
# 那是 JS 渲染页，且镜像里堆了历史全量版本，grep 出来的不是最新版。
# 按已安装 DSH 的 engines.node 范围挑选（semver 用运行时自带的 npm 依赖），
# 例如 "^24.22.3 || >=26.13.1" 会选到 26.x 最新版；没有 semver 时退回最高版本。
node_latest_version() {
    local index req nbin semver_dir best
    index=$(curl -sL --max-time 25 "$NODE_INDEX" 2>/dev/null) || return 0
    [ -n "$index" ] || return 0
    req=$(dsh_node_engine)
    nbin="$(runtime_dir)/bin/node"
    semver_dir="$(runtime_dir)/lib/node_modules/npm/node_modules/semver"
    if [ -x "$nbin" ] && [ -d "$semver_dir" ]; then
        best=$(printf '%s' "$index" | "$nbin" -e '
            const fs = require("fs");
            const semver = require(process.argv[1]);
            const req = process.argv[2] || "*";
            let raw = "";
            try { raw = fs.readFileSync(0, "utf8"); } catch (_) {}
            const versions = Array.from(raw.matchAll(/"version"\s*:\s*"v(\d+\.\d+\.\d+)"/g), m => m[1]);
            const best = semver.maxSatisfying(versions, req);
            if (best) process.stdout.write(best);
        ' "$semver_dir" "$req" 2>/dev/null)
        if [ -n "$best" ]; then
            echo "$best"
            return 0
        fi
        # 明确有引擎范围但没有任何满足版本时返回空，避免装错大版本
        [ "$req" != "*" ] && return 0
    fi
    printf '%s' "$index" | grep -oE '"version":"v[0-9]+\.[0-9]+\.[0-9]+"' | head -1 \
        | sed -E 's/"version":"v([0-9.]+)"/\1/'
}

# 检测 Node 与 DSH 是否有新版本，结果写入 update-check.log（不下载）
check_updates() {
    local log cur_dsh new_dsh cur_node new_node
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log"
    cur_dsh=$(dsh_installed_version 2>/dev/null); cur_dsh=${cur_dsh:-unknown}
    new_dsh=$(dsh_latest_version)
    cur_node=$(runtime_dir 2>/dev/null | sed -E 's#.*/node-v([0-9.]+)-linux.*#\1#')
    [ -z "$cur_node" ] && cur_node="$NODE_VERSION"
    new_node=$(node_latest_version)
    {
        echo "[$(date "+%F %T")] 版本检测：DSH 已装 $cur_dsh / 最新 ${new_dsh:-查询失败}；Node 已装 v$cur_node / 最新 ${new_node:+v}${new_node:-查询失败}"
    } >> "$log/update-check.log"
    if [ -n "$new_dsh" ] && [ "$new_dsh" != "$cur_dsh" ]; then
        echo "[$(date "+%F %T")] 发现 DSH 新版本 $new_dsh（当前 $cur_dsh），将后台更新" >> "$log/update-check.log"
    fi
    if [ -n "$new_node" ] && [ "$new_node" != "$cur_node" ]; then
        echo "[$(date "+%F %T")] 发现 Node 新版本 v$new_node（当前 v$cur_node），将后台下载" >> "$log/update-check.log"
    fi
}

# 后台跟随官方更新（每次 start 触发，24h 节流）—— setsid 脱离进程组，防止被 appcenter 连坐杀掉
# 先比对已装版本与 npm 最新版本，相同则只记一行日志，不重复下载
background_update_dsh() {
    local bin stamp log
    bin="$(node_bin)"
    stamp="$TRIM_PKGVAR/.dsh-update-stamp"
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log"
    if [ -f "$stamp" ] && [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
        return 0
    fi
    touch "$stamp"
    DSHBIN_DIR="$bin" DSHPREFIX="$TRIM_PKGVAR/dsh" DSHREG="$NPM_REGISTRY" DSHLOG="$log/update.log" \
    setsid bash -c '
        PJ="$DSHPREFIX/lib/node_modules/@deepseek-ai/dsh/package.json"
        cur=$(grep -m1 "\"version\"" "$PJ" 2>/dev/null | sed "s/.*: *\"//; s/\".*//")
        PATH="$DSHBIN_DIR:$PATH"
        latest=$(npm view "@deepseek-ai/dsh" version --registry "$DSHREG" 2>/dev/null | tail -1 | tr -d "[:space:]")
        if [ -z "$latest" ]; then
            echo "[$(date "+%F %T")] 查询最新版本失败，跳过本次 DSH 更新检查" >> "$DSHLOG"
            exit 0
        fi
        if [ "$latest" = "$cur" ]; then
            echo "[$(date "+%F %T")] DSH 已是最新 $cur，无需更新" >> "$DSHLOG"
            exit 0
        fi
        echo "[$(date "+%F %T")] 发现 DSH 新版本 $latest（当前 $cur），开始后台更新..." >> "$DSHLOG"
        npm install -g --prefix "$DSHPREFIX" \
            --registry "$DSHREG" --no-fund --no-audit --loglevel notice \
            "@deepseek-ai/dsh@latest" >> "$DSHLOG" 2>&1 \
            && echo "[$(date "+%F %T")] DSH 已更新到 $latest（重启应用后生效）" >> "$DSHLOG"
    ' >/dev/null 2>&1 < /dev/null &
}

# 后台检查 Node 更新（下载新版，重启应用后生效）
background_update_node() {
    local tag stamp log
    tag=$(arch_tag)
    [ -z "$tag" ] && return 0
    stamp="$TRIM_PKGVAR/.node-update-stamp"
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log"
    if [ -f "$stamp" ] && [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
        return 0
    fi
    touch "$stamp"
    DSHLIB="$TRIM_APPDEST/bin/dsh-lib.sh" \
    DSTAG="$tag" DSMIRROR="$NODE_MIRROR" DSINDEX="$NODE_INDEX" DSVAR="$TRIM_PKGVAR" DSNODEVER="$NODE_VERSION" DSHLOG="$log/update.log" \
    TRIM_APPDEST="$TRIM_APPDEST" TRIM_PKGVAR="$TRIM_PKGVAR" TRIM_PKGETC="${TRIM_PKGETC:-}" TRIM_TEMP_LOGFILE="${TRIM_TEMP_LOGFILE:-/dev/null}" \
    setsid bash -c '
        . "$DSHLIB"
        load_conf
        log="$DSHLOG"
        tag="$DSTAG"
        latest=$(node_latest_version)
        if [ -z "$latest" ]; then
            exit 0
        fi
        # 已经下载过就直接返回
        if [ -x "$DSVAR/runtime/node-v$latest-linux-$tag/bin/node" ]; then
            exit 0
        fi
        cur=$(ls -1d "$DSVAR"/runtime/node-v*-linux-"$tag" 2>/dev/null | sort -V 2>/dev/null | tail -1 | sed -E "s#.*/node-v([0-9.]+)-linux.*#\\1#")
        [ -z "$cur" ] && cur="$DSNODEVER"
        if [ "$latest" = "$cur" ]; then
            exit 0
        fi
        echo "[$(date "+%F %T")] 发现 Node 新版本 v$latest（当前 v$cur），后台下载..." >> "$log"
        # 官方/镜像目录结构是 node/v<版本>/node-v<版本>-linux-<arch>.tar.xz
        url="$DSMIRROR/v$latest/node-v$latest-linux-$tag.tar.xz"
        staging="$DSVAR/runtime/.staging-node-v$latest"
        rm -rf "$staging"
        mkdir -p "$staging"
        if curl -sL --max-time 900 -o "$staging/node.tar.xz" "$url" \
            && tar -xJf "$staging/node.tar.xz" -C "$staging" \
            && mv "$staging/node-v$latest-linux-$tag" "$DSVAR/runtime/node-v$latest-linux-$tag" 2>/dev/null; then
            rm -rf "$staging"
            echo "[$(date "+%F %T")] Node v$latest 已就绪，重启应用后生效" >> "$log"
        else
            echo "[$(date "+%F %T")] Node v$latest 下载/解压失败，保持 v$cur" >> "$log"
            rm -rf "$staging"
        fi
    ' >/dev/null 2>&1 < /dev/null &
}

# ---------- 启动 / 停止 / 状态 ----------
start_dsh() {
    local bin port dshbin log pid internal_port public_url proxy_bind proxy_script internal_authority
    local h
    local -a dsh_args=()
    bin="$(node_bin)"
    port=$(dsh_port)
    internal_port=$(dsh_internal_port)
    public_url=$(dsh_public_url)
    proxy_bind=$(dsh_proxy_bind)
    internal_authority="$(lan_ip):$port"
    log="$TRIM_PKGVAR/log"
    mkdir -p "$log" "$TRIM_PKGVAR/workspace"
    dshbin="$TRIM_PKGVAR/dsh/bin/dsh"
    [ -x "$dshbin" ] || dshbin="$TRIM_PKGVAR/dsh/lib/node_modules/$DSH_PKG/lib/bin.js"
    proxy_script="$TRIM_APPDEST/bin/dsh-proxy.mjs"

    stop_dsh_quiet
    rm -f "$log/dsh.log" "$log/proxy.log"

    cd "$TRIM_PKGVAR/workspace" || cd "$TRIM_PKGVAR"
    export PATH="$TRIM_PKGVAR/pnpm/bin:$bin:$PATH"
    export DSH_HOME="$TRIM_PKGVAR/dsh-home"
    export DSH_BIN="$dshbin"
    dsh_args=(web --no-open --host 127.0.0.1 --port "$internal_port" --public-url "$public_url")
    while IFS= read -r h; do
        [ -n "$h" ] && dsh_args+=(--trusted-host "$h")
    done < <(dsh_trusted_hosts)
    PIDFILE="$TRIM_PKGVAR/dsh.pid" \
    setsid bash -c '
        echo $$ > "$PIDFILE"
        exec "$@"
    ' _ "$dshbin" "${dsh_args[@]}" >> "$log/dsh.log" 2>&1 < /dev/null &

    # 对外反向代理：0.0.0.0:<对外端口> -> 127.0.0.1:<内部端口>
    if [ -f "$proxy_script" ]; then
        PROXY_PIDFILE="$TRIM_PKGVAR/proxy.pid" \
        setsid bash -c '
            echo $$ > "$PROXY_PIDFILE"
            exec "$@"
        ' _ "$bin/node" "$proxy_script" "$proxy_bind" "$port" "127.0.0.1" "$internal_port" \
            "$TRIM_PKGVAR/trusted-cidrs" "$internal_authority" \
            >> "$log/proxy.log" 2>&1 < /dev/null &
    else
        echo "[$(date "+%F %T")] 缺少反向代理脚本: $proxy_script" >> "$log/proxy.log"
    fi

    # 启动 IM 桥（dsh-im-channel 插件，若已安装）—— setsid 脱离进程组
    # 幂等：插件自身会先探测 8899 端口，已在运行则不重复启动
    BRIDGEDIR="$TRIM_PKGVAR/dsh-home/profiles/web/node_modules/dsh-im-channel"
    if [ -f "$BRIDGEDIR/src/index.js" ]; then
        BRIDGEDIR="$BRIDGEDIR" BRIDGELOG="$log/bridge.log" \
        setsid bash -c '
            cd "$BRIDGEDIR" || exit 1
            exec node src/index.js
        ' >> "$log/bridge.log" 2>&1 < /dev/null &
    fi

    # 后台等待就绪并保存带 token 的访问地址（launch.cgi 用）—— setsid 脱离进程组
    URLFILE="$TRIM_PKGVAR/web.url" DSHLOG="$log/dsh.log" PIDFILE="$TRIM_PKGVAR/dsh.pid" \
    setsid bash -c '
        for i in $(seq 1 300); do
            sleep 1
            line=$(grep -m1 -oE "https?://[^ ]*\?token=[A-Za-z0-9_-]+" "$DSHLOG" 2>/dev/null | tail -1)
            if [ -n "$line" ]; then
                printf "%s\n" "$line" > "$URLFILE"
                chmod 755 "$(dirname "$URLFILE")" 2>/dev/null
                chmod 644 "$URLFILE" 2>/dev/null
                exit 0
            fi
            kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null || exit 1
        done
    ' >/dev/null 2>&1 < /dev/null &
    return 0
}

stop_dsh_quiet() {
    local pid proxy_pid
    # 停掉对外反向代理（先释放对外端口）
    if [ -f "$TRIM_PKGVAR/proxy.pid" ]; then
        proxy_pid=$(cat "$TRIM_PKGVAR/proxy.pid" 2>/dev/null)
        [ -n "$proxy_pid" ] && kill "$proxy_pid" 2>/dev/null
        sleep 1
        [ -n "$proxy_pid" ] && kill -9 "$proxy_pid" 2>/dev/null
        rm -f "$TRIM_PKGVAR/proxy.pid"
    fi
    # 停掉 IM 桥（dsh-im-channel 状态服务端口）
    fuser -k 8899/tcp 2>/dev/null
    # 同时终止后台安装器（若有）
    # 关键：安装器自身会调用 start_dsh -> stop_dsh_quiet，而 install.pid 里存的就是
    # 安装器自己的 $$。若不加守卫，安装器会把自己 kill -9 掉，导致安装完成后永远
    # 起不来、且 .installing/install.pid 残留（表现：应用中心点启动后自动关闭）。
    if [ -z "${DSH_IN_INSTALLER:-}" ] && [ -f "$TRIM_PKGVAR/install.pid" ]; then
        ipid=$(cat "$TRIM_PKGVAR/install.pid" 2>/dev/null)
        if [ -n "${ipid:-}" ] && [ "$ipid" != "$$" ]; then
            kill -9 "$ipid" 2>/dev/null
        fi
        rm -f "$TRIM_PKGVAR/install.pid" "$TRIM_PKGVAR/.installing"
    fi
    if [ -f "$TRIM_PKGVAR/dsh.pid" ]; then
        pid=$(cat "$TRIM_PKGVAR/dsh.pid" 2>/dev/null)
        [ -n "$pid" ] && kill "$pid" 2>/dev/null
        sleep 1
        [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null
        rm -f "$TRIM_PKGVAR/dsh.pid"
    fi
}

dsh_status() {
    local pid proxy_pid
    [ -f "$TRIM_PKGVAR/dsh.pid" ] || return 3
    pid=$(cat "$TRIM_PKGVAR/dsh.pid" 2>/dev/null)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 3
    [ -f "$TRIM_PKGVAR/proxy.pid" ] || return 3
    proxy_pid=$(cat "$TRIM_PKGVAR/proxy.pid" 2>/dev/null)
    [ -n "$proxy_pid" ] && kill -0 "$proxy_pid" 2>/dev/null || return 3
    return 0
}
