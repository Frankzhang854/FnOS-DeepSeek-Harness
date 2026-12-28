#!/bin/bash
# app/ui/index.cgi —— 桌面图标入口：启动进度 / 控制面板 / 状态接口
#
# 路由（用查询串区分）：
#   默认                 → 未就绪：四步进度清单；已就绪：控制面板（版本 + 检查更新 + 立即生效）
#   ?state=json          → 启动进度 JSON（进度页每秒轮询）
#   ?state=panel         → 控制面板 JSON（面板每秒轮询）
#   ?action=check        → 后台执行 bin/update.sh（带进度标记）
#   ?action=apply        → 后台重启应用，使已下载的新版本生效
#
# 注意：fnOS 的 CGI 网关不会正确处理 "Status: 302" 响应头（会把头当正文显示），
#       因此这里必须返回 200 + 前端跳转，不能用服务端 302。

APPDIR="${DSH_CGI_APPDIR:-/var/apps/deepseek-harness}"
VAR="${DSH_CGI_VAR:-$APPDIR/var}"
BINDIR="$APPDIR/target/bin"
TARGET_FILE="$VAR/web.url"
UPD_LOG="$VAR/log/manual-update.log"
UPD_PID="$VAR/manual-update.pid"
UPD_START="$VAR/manual-update.start"
CIDR_FILE="$VAR/trusted-cidrs"

# ---------- 基础探测 ----------
node_ready() { ls -1d "$VAR"/runtime/node-v*/bin/node >/dev/null 2>&1; }
dsh_ready()  { [ -f "$VAR/dsh/lib/node_modules/@deepseek-ai/dsh/package.json" ]; }
dsh_running() {
    local p; p=$(cat "$VAR/dsh.pid" 2>/dev/null)
    [ -n "${p:-}" ] && [ -d "/proc/$p" ] || return 1
    p=$(cat "$VAR/proxy.pid" 2>/dev/null)
    [ -n "${p:-}" ] && [ -d "/proc/$p" ]
}
target_url() {
    [ -r "$TARGET_FILE" ] || return 0
    head -1 "$TARGET_FILE" 2>/dev/null | tr -d '\r\n'
}
installing() {
    local p
    [ -f "$VAR/.installing" ] || return 1
    p=$(cat "$VAR/install.pid" 2>/dev/null)
    [ -n "${p:-}" ] && [ -d "/proc/$p" ]
}
last_detail() {
    local f l
    if dsh_running; then f="$VAR/log/dsh.log"; else f="$VAR/log/install.log"; fi
    [ -r "$f" ] || return 0
    l=$(tail -60 "$f" 2>/dev/null | grep -E '^\[[0-9]{4}-' | tail -1)
    [ -z "$l" ] && l=$(tail -5 "$f" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
    l=$(printf '%s' "$l" | sed -E 's/^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\] //')
    printf '%s' "$l" | cut -c1-140
}

# ---------- 面板探测 ----------
cur_dsh_version() {
    local pj="$VAR/dsh/lib/node_modules/@deepseek-ai/dsh/package.json"
    [ -f "$pj" ] || { echo "—"; return; }
    sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$pj" | head -1
}
cur_node_version() {
    local d
    d=$(ls -1d "$VAR"/runtime/node-v*-linux-* 2>/dev/null | sort -V 2>/dev/null | tail -1)
    [ -n "$d" ] && basename "$d" | sed -E 's/^node-v([0-9.]+)-linux.*/\1/' || echo "—"
}
upd_running() {
    local p
    [ -f "$UPD_PID" ] || return 1
    p=$(cat "$UPD_PID" 2>/dev/null)
    [ -n "${p:-}" ] && [ -d "/proc/$p" ]
}

# 把 @@STEP / @@NEW / @@UPDATED 标记解析成面板状态
upd_fields() {
    local step=0 state="idle" newd="" newn="" updated="" detail="" elapsed=0
    local log="$UPD_LOG"
    if [ -r "$log" ]; then
        case "$(grep -o '@@STEP:[a-z]*' "$log" 2>/dev/null | tail -1)" in
            '@@STEP:start'|'@@STEP:query') step=1 ;;
            '@@STEP:dsh')  step=2 ;;
            '@@STEP:node') step=3 ;;
            '@@STEP:done') step=4 ;;
        esac
        newd=$(sed -n 's/.*@@NEW:\([^|]*\)|.*/\1/p' "$log" 2>/dev/null | tail -1)
        newn=$(sed -n 's/.*@@NEW:[^|]*|\(.*\)/\1/p' "$log" 2>/dev/null | tail -1)
        updated=$(sed -n 's/.*@@UPDATED:\([0-9]*\).*/\1/p' "$log" 2>/dev/null | tail -1)
        detail=$(grep -v '^@@' "$log" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -v '^日志：' | tail -1 | cut -c1-160)
    fi
    if [ -f "$UPD_START" ]; then
        elapsed=$(( $(date +%s) - $(cat "$UPD_START" 2>/dev/null || echo 0) ))
        # 已结束时按日志最后修改时间定格，避免数字一直涨
        if ! upd_running && [ -f "$UPD_LOG" ]; then
            _end=$(stat -c %Y "$UPD_LOG" 2>/dev/null || echo 0)
            _st=$(cat "$UPD_START" 2>/dev/null || echo 0)
            [ "$_end" -gt "$_st" ] && elapsed=$(( _end - _st ))
        fi
        [ "$elapsed" -lt 0 ] && elapsed=0
    fi
    if upd_running; then
        state="running"
    elif grep -q '@@STEP:done' "$log" 2>/dev/null; then
        [ "$updated" = "1" ] && state="done" || state="uptodate"
    elif [ -s "$log" ]; then
        # 既没跑也没产出完成标记，但有输出 → 脚本中途异常退出
        state="error"
    fi
    U_STEP=$step; U_STATE=$state; U_NEWD=$newd; U_NEWN=$newn; U_DETAIL=$detail; U_ELAPSED=$elapsed
}

# ---------- 后台动作（必要时降权到应用用户执行） ----------
RUNAS="dsh-runner"
spawn_as_app() { # $1=脚本路径 $2=额外环境（可为空）
    local script="$1" envx="${2:-}"
    if [ "$(id -u)" = "0" ]; then
        setsid su -s /bin/bash "$RUNAS" -c "${envx} exec bash '$script'" \
            >>"$UPD_LOG" 2>&1 < /dev/null &
    else
        setsid env $envx bash "$script" >>"$UPD_LOG" 2>&1 < /dev/null &
    fi
    echo $! > "$UPD_PID"
}

action_check() {
    upd_running && return 0
    mkdir -p "$VAR/log"
    : > "$UPD_LOG"
    date +%s > "$UPD_START"
    spawn_as_app "$BINDIR/update.sh" "DSH_PROGRESS=1"
    return 0
}

action_apply() {
    local rs="$VAR/.restart.sh"
    cat > "$rs" <<RS
#!/bin/bash
# 由控制面板「立即生效」触发：原地重启，使下载好的新版本生效
export TRIM_APPDEST="$APPDIR/target"
export TRIM_PKGVAR="$VAR"
export TRIM_PKGETC="$APPDIR/etc"
export TRIM_TEMP_LOGFILE="/dev/null"
. "$BINDIR/dsh-lib.sh"
load_conf
stop_dsh_quiet
sleep 1
ensure_node_runtime
start_dsh
RS
    chmod 700 "$rs"
    : > "$UPD_LOG"
    rm -f "$UPD_START"
    spawn_as_app "$rs" ""
    return 0
}

jesc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
hesc() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

# ---------- 路由 ----------
Q="${QUERY_STRING:-}${REQUEST_URI:+&${REQUEST_URI}}"

node_ready  && STAGE=1 || STAGE=0
dsh_ready   && STAGE=2
RUN=0
dsh_running && RUN=1 && [ "$STAGE" -ge 2 ] && STAGE=3
T=$(target_url)
[ -n "${T:-}" ] && STAGE=4
INST=0; installing && INST=1
ERR=0
if [ "$INST" = "0" ] && [ "$STAGE" -lt 4 ] && [ -f "$VAR/log/install.log" ]; then
    tail -6 "$VAR/log/install.log" 2>/dev/null | grep -q '失败' && ERR=1
fi
DETAIL=$(last_detail)

# 动作优先（GET/POST 均可）
case "$Q" in
    *action=check*)
        action_check
        echo "Content-Type: application/json; charset=utf-8"
        echo "Cache-Control: no-store"
        echo ""
        printf '{"ok":true}\n'
        exit 0 ;;
    *action=apply*)
        action_apply
        echo "Content-Type: application/json; charset=utf-8"
        echo "Cache-Control: no-store"
        echo ""
        printf '{"ok":true}\n'
        exit 0 ;;
    *action=trusted-cidrs*)
        BODY=$(head -c "${CONTENT_LENGTH:-0}" 2>/dev/null | tr -d '\r' | tr '\n,' '  ' | tr -s ' ')
        BODY=$(printf '%s' "$BODY" | tr -cd '0-9a-fA-F:./ ' | head -c 4096)
        BODY=$(printf '%s' "$BODY" | sed 's/^ *//; s/ *$//')
        mkdir -p "$VAR"
        tmp="$CIDR_FILE.tmp.$$"
        if printf '%s\n' "$BODY" > "$tmp" 2>/dev/null; then
            chown dsh-runner:dsh-runner "$tmp" 2>/dev/null
            chmod 644 "$tmp" 2>/dev/null
            mv -f "$tmp" "$CIDR_FILE"
            echo "Content-Type: application/json; charset=utf-8"
            echo "Cache-Control: no-store"
            echo ""
            printf '{"ok":true}\n'
        else
            rm -f "$tmp" 2>/dev/null
            echo "Content-Type: application/json; charset=utf-8"
            echo "Cache-Control: no-store"
            echo ""
            printf '{"ok":false}\n'
        fi
        exit 0 ;;
    *action=purge*)
        # 记录「卸载时是否同时删除数据」：标记文件存在 = 删除
        PURGEV=$(printf '%s' "$Q" | sed -n 's/.*[?&]v=\([01]\).*/\1/p')
        if [ "$PURGEV" = "1" ]; then
            : > "$VAR/uninstall-purge" 2>/dev/null
            chown dsh-runner:dsh-runner "$VAR/uninstall-purge" 2>/dev/null
        else
            rm -f "$VAR/uninstall-purge" 2>/dev/null
        fi
        if [ -f "$VAR/uninstall-purge" ]; then P=1; else P=0; fi
        echo "Content-Type: application/json; charset=utf-8"
        echo "Cache-Control: no-store"
        echo ""
        printf '{"ok":true,"purge":%d}\n' "$P"
        exit 0 ;;
esac

# 面板状态 JSON
case "$Q" in
    *state=panel*)
        upd_fields
        PURGE=0; [ -f "$VAR/uninstall-purge" ] && PURGE=1
        echo "Content-Type: application/json; charset=utf-8"
        echo "Cache-Control: no-store, no-cache, must-revalidate"
        echo ""
        printf '{"ready":%d,"running":%d,"url":"%s","port":"%s","cur_dsh":"%s","cur_node":"%s","purge":%d,"upd":{"state":"%s","step":%d,"detail":"%s","elapsed":%d,"new_dsh":"%s","new_node":"%s"}}\n' \
            "$STAGE" "$RUN" "$(jesc "${T:-}")" "$(cat "$APPDIR/etc/port" 2>/dev/null | tr -d '\r\n')" \
            "$(jesc "$(cur_dsh_version)")" "$(jesc "$(cur_node_version)")" \
            "$PURGE" \
            "$U_STATE" "$U_STEP" "$(jesc "$U_DETAIL")" "$U_ELAPSED" \
            "$(jesc "${U_NEWD:-}")" "$(jesc "${U_NEWN:-}")"
        exit 0 ;;
esac

# 启动进度 JSON
case "$Q" in
    *state=json*)
        echo "Content-Type: application/json; charset=utf-8"
        echo "Cache-Control: no-store, no-cache, must-revalidate"
        echo ""
        printf '{"stage":%d,"installing":%d,"error":%d,"url":"%s","detail":"%s","port":"%s"}\n' \
            "$STAGE" "$INST" "$ERR" "$(jesc "${T:-}")" "$(jesc "$DETAIL")" \
            "$(cat "$APPDIR/etc/port" 2>/dev/null | tr -d '\r\n')"
        exit 0 ;;
esac

echo "Content-Type: text/html; charset=utf-8"
echo "Cache-Control: no-store"
echo ""

# ================= 未就绪：四步进度清单 =================
if [ -z "${T:-}" ]; then
STEPS_HTML=""
add_step() {
    local cls ic
    if [ "$STAGE" -ge "$1" ]; then cls="done"; ic="&#10003;"
    elif [ "$STAGE" -eq "$(( $1 - 1 ))" ]; then cls="active"; ic="$1"
    else cls=""; ic="$1"; fi
    STEPS_HTML="$STEPS_HTML<li class=\"$cls\"><span class=\"ic\"><b>$ic</b></span><div><div class=\"tt\">$2</div><div class=\"dd\">$3</div></div></li>"
}
add_step 1 "应用文件与 Node 运行时" "解包应用、准备运行环境"
add_step 2 "装配 DSH 组件" "内置离线负载，约 17 秒"
add_step 3 "启动 Web 服务" "拉起 dsh web 进程，约 20 秒"
add_step 4 "生成访问地址" "拿到带 token 的入口后自动进入"
BAR_W=$(( STAGE * 25 ))
DETAIL_H=$(hesc "${DETAIL:-正在读取状态…}")

cat <<HTML
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>DeepSeek Harness 启动中</title>
<meta http-equiv="refresh" content="12">
<style>
*{box-sizing:border-box}
body{font-family:system-ui,-apple-system,"Segoe UI","Microsoft YaHei",sans-serif;background:#f3f4f6;color:#1f2937;margin:0;padding:48px 24px}
.wrap{max-width:560px;margin:0 auto;background:#fff;border:1px solid #e5e7eb;border-radius:12px;padding:28px 32px}
h1{font-size:17px;font-weight:500;margin:0 0 6px}
.sub{font-size:13px;color:#6b7280;margin:0 0 20px;line-height:1.6}
.bar{height:4px;background:#e5e7eb;border-radius:2px;overflow:hidden;margin:0 0 22px}
.bar i{display:block;height:100%;background:#2563eb;transition:width .5s ease}
ul{list-style:none;margin:0;padding:0}
li{display:flex;align-items:flex-start;gap:12px;padding:9px 0}
.ic{flex:0 0 20px;width:20px;height:20px;border-radius:50%;border:1.5px solid #d1d5db;display:flex;align-items:center;justify-content:center;margin-top:1px}
.ic b{font-size:12px;font-weight:500;color:#9ca3af}
li.done .ic{background:#2563eb;border-color:#2563eb}
li.done .ic b{color:#fff}
li.active .ic{border-color:#2563eb;border-top-color:transparent;animation:spin .8s linear infinite}
li.active .ic b{display:none}
@keyframes spin{to{transform:rotate(360deg)}}
.tt{font-size:13.5px;font-weight:500;line-height:1.5}
.dd{font-size:12px;color:#9ca3af;line-height:1.5;margin-top:2px}
li.done .dd,li.active .dd{color:#6b7280}
.detail{margin:18px 0 0;padding:10px 12px;background:#f9fafb;border:1px solid #f3f4f6;border-radius:8px;font-size:12px;color:#6b7280;line-height:1.6;word-break:break-all;min-height:38px}
.foot{font-size:12px;color:#9ca3af;margin:14px 0 0}
.err{margin:14px 0 0;font-size:12.5px;color:#a32d2d;line-height:1.6}
</style>
</head>
<body>
<div class="wrap">
  <h1 id="h1">正在启动 DeepSeek Harness</h1>
  <p class="sub" id="sub">首次启动在本机完成组件装配，无需联网；完成后会自动进入控制面板。</p>
  <div class="bar"><i id="bar" style="width:$BAR_W%"></i></div>
  <ul id="steps">$STEPS_HTML</ul>
  <p class="detail" id="detail">$DETAIL_H</p>
  <p class="err" id="err" style="display:none"></p>
  <p class="foot" id="foot">已用时 0 秒</p>
</div>
<script>
var ST={stage:$STAGE,installing:$INST,error:$ERR,url:"$(jesc "${T:-}")",detail:"$(jesc "$DETAIL")"};
var t0=Date.now(),fail=0;
var li=document.querySelectorAll('#steps li');
function paint(s){
  var i,el;
  for(i=0;i<li.length;i++){
    el=li[i];
    el.className=(s.stage>=(i+1))?'done':(s.stage===i?'active':'');
    el.querySelector('.ic').innerHTML=(s.stage>=(i+1))?'<b>\u2713</b>':'<b>'+(i+1)+'</b>';
  }
  document.getElementById('bar').style.width=(s.stage/4*100)+'%';
  if(s.detail)document.getElementById('detail').textContent=s.detail;
  if(s.error){
    document.getElementById('h1').textContent='启动未完成';
    document.getElementById('sub').textContent='后台任务已结束但服务没有起来，请查看日志后重新启动应用。';
    var e=document.getElementById('err');
    e.style.display='block';
    e.textContent='日志：/vol1/@appdata/deepseek-harness/log/install.log 与 log/dsh.log';
  }
  # 就绪后回到本 CGI 的默认路由（= 控制面板），而不是直接跳进工作台。
  # 这样用户第一次打开图标一定先看到控制面板，工作台由面板上的按钮进入。
  if(s.url){location.replace(location.pathname);}
}
paint(ST);
setInterval(function(){
  document.getElementById('foot').textContent='已用时 '+Math.round((Date.now()-t0)/1000)+' 秒'+(ST.error?'':' · 就绪后自动进入控制面板');
},1000);
function tick(){
  fetch(location.pathname+'?state=json&_='+Date.now(),{cache:'no-store'})
    .then(function(r){return r.json()})
    .then(function(s){fail=0;ST=s;paint(s);if(!s.url){setTimeout(tick,1000);}})
    .catch(function(){if(++fail>=4){location.reload();}else{setTimeout(tick,1500);}});
}
tick();
</script>
</body>
</html>
HTML
exit 0
fi

# ================= 已就绪：控制面板 =================
upd_fields
PORT=$(cat "$APPDIR/etc/port" 2>/dev/null | tr -d '\r\n'); [ -z "$PORT" ] && PORT="3080"

# 面板自身版本（取自包内 manifest，不硬编码，避免与包版本漂移）
PANEL_VER=$(sed -n 's/^version[[:space:]]*=[[:space:]]*//p' "$APPDIR/manifest" 2>/dev/null | head -1 | tr -d '\r\n')
[ -z "$PANEL_VER" ] && PANEL_VER="unknown"

# 安装实例 ID：manifest 的 mtime 每次安装都会变。
# 用途：浏览器 localStorage 里的「直进工作台」标记会跨卸载残留（按域名保存，清应用清不掉），
#       所以标记值不再存 '1'，而是存本次安装的 ID。升级/重装后 ID 变化 -> 旧标记立即作废
#       -> 面板会重新出现一次，用户重新勾选后才再次跳过。这样新版本的面板不会被旧偏好藏起来。
INST_ID=$(stat -c %Y "$APPDIR/manifest" 2>/dev/null || echo 0)

# 顺手同步「应用说明 / 设置页」里的控制面板地址。
# 为什么放在这里：cmd/main 以应用用户 dsh-runner 运行，而 /var/apps/<app>/manifest
# 属于 root，改不动；CGI 网关却是以 root 执行本脚本的，是运行期唯一能写的入口。
# 幂等（地址没变就不动），权限不足时静默跳过，不影响页面输出。
if [ "$(id -u)" = "0" ]; then
    # 页面渲染时确保 /vol1 权限守护存在（state/action 轮询跳过，避免频繁 systemctl）
    case "$Q" in
        *state=*|*action=*) ;;
        *)
            if [ -f "$BINDIR/dsh-vol1-perm-setup.sh" ]; then
                bash "$BINDIR/dsh-vol1-perm-setup.sh" >/dev/null 2>&1 || true
            fi
            ;;
    esac
    (
        TRIM_APPDEST="$APPDIR/target"
        TRIM_PKGVAR="$VAR"
        TRIM_PKGETC="$APPDIR/etc"
        . "$BINDIR/dsh-lib.sh" 2>/dev/null || exit 0
        refresh_app_text
    ) >/dev/null 2>&1
fi

CIDRS=$(cat "$CIDR_FILE" 2>/dev/null | tr '\r\n' '  ' | tr -s ' ' | sed 's/^ *//; s/ *$//')

cat <<HTML
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>DeepSeek Harness</title>
<script>window.__DSH={"url":"$(jesc "$T")","port":"$(jesc "$PORT")","running":$RUN,"cur_dsh":"$(jesc "$(cur_dsh_version)")","cur_node":"$(jesc "$(cur_node_version)")","sid":"$(jesc "$INST_ID")","ver":"$(jesc "$PANEL_VER")"};
window.__DSH_CIDRS="$(jesc "$CIDRS")";
function dshUrl(u){
  try{
    var x=new URL(u,location.origin), p=window.__DSH.port||x.port;
    if(location.protocol==='http:' && x.protocol==='http:'){
      x.hostname=location.hostname;
      x.port=p;
    }
    return x.href;
  }catch(e){ return u; }
}
try{
  var K='dsh_skip_panel', v=localStorage.getItem(K), S0=window.__DSH;
  if(v && v!==S0.sid){ localStorage.removeItem(K); }
  else if(v===S0.sid && location.search.indexOf('panel=1')===-1 && S0.url && S0.running){ location.replace(dshUrl(S0.url)); }
}catch(e){}</script>
HTML
cat <<'HTML2'
<style>
*{box-sizing:border-box}
body{font-family:system-ui,-apple-system,"Segoe UI","Microsoft YaHei",sans-serif;background:#f3f4f6;color:#1f2937;margin:0;padding:40px 24px}
.wrap{max-width:600px;margin:0 auto}
.card{background:#fff;border:1px solid #e5e7eb;border-radius:12px;padding:24px 26px;margin-bottom:14px}
.hd{display:flex;align-items:flex-start;justify-content:space-between;gap:16px}
h1{font-size:17px;font-weight:500;margin:0 0 6px}
.meta{font-size:12.5px;color:#6b7280;margin:0}
.chip{font-size:12px;padding:3px 10px;border-radius:999px;background:#eaf3de;color:#3b6d11;white-space:nowrap}
.chip.gray{background:#f1efe8;color:#5f5e5a}
.primary{width:100%;margin-top:18px;padding:12px 16px;font-size:14px;font-weight:500;color:#fff;background:#2563eb;border:0;border-radius:9px;cursor:pointer}
.primary:hover{background:#1d4ed8}
.row{display:flex;align-items:center;justify-content:space-between;gap:12px}
.t{font-size:14px;font-weight:500}
.hint{font-size:12px;color:#9ca3af}
.steps{display:flex;gap:8px;margin:16px 0 0}
.st{flex:1;font-size:12px;color:#9ca3af;padding-top:9px;border-top:2px solid #e5e7eb}
.st.done{color:#3b6d11;border-top-color:#639922}
.st.act{color:#185fa5;border-top-color:#2563eb}
.detail{margin:14px 0 0;padding:9px 12px;background:#f9fafb;border:1px solid #f3f4f6;border-radius:8px;font-size:12px;color:#6b7280;line-height:1.6;word-break:break-all;min-height:36px}
.cidr{width:100%;min-height:72px;margin-top:12px;padding:10px 12px;border:1px solid #d1d5db;border-radius:8px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12.5px;line-height:1.6;color:#1f2937;background:#fff;resize:vertical;box-sizing:border-box}
.acts{display:flex;gap:10px;margin-top:16px;flex-wrap:wrap}
.btn{padding:9px 16px;font-size:13px;font-weight:500;border-radius:8px;border:1px solid #d1d5db;background:#fff;color:#1f2937;cursor:pointer}
.btn:hover{background:#f9fafb}
.btn.blue{background:#2563eb;border-color:#2563eb;color:#fff}
.btn.blue:hover{background:#1d4ed8}
.btn:disabled{opacity:.5;cursor:default}
.ok{color:#3b6d11}
.warn{color:#a32d2d}
.foot{font-size:12.5px;color:#6b7280;display:flex;align-items:center;gap:7px;padding:2px 4px}
.foot input{margin:0}
.purl{font-size:12px;color:#9ca3af;margin:8px 4px 0;line-height:1.6}
.purl a{color:#2563eb;text-decoration:none;word-break:break-all}
</style>
</head>
<body>
<div class="wrap">
  <div class="card">
    <div class="hd">
      <div>
        <h1>DeepSeek Harness</h1>
        <p class="meta" id="meta"></p>
      </div>
      <span class="chip" id="chip">运行中</span>
    </div>
    <button class="primary" id="open">打开工作台</button>
  </div>

  <div class="card">
    <div class="row">
      <span class="t">可信 IP 段</span>
      <span class="hint">CIDR，空格/换行分隔</span>
    </div>
    <textarea id="cidrs" class="cidr" spellcheck="false" placeholder="例如：100.66.0.0/16 100.64.0.0/10 192.168.88.0/24"></textarea>
    <div class="acts"><button class="btn blue" id="savecidr">保存并生效</button></div>
    <p class="detail" id="cidrdetail" style="min-height:0">这些 IP 段用于匹配浏览器访问 DSH 时的 Host 地址；DSH 本身不支持 CIDR。命中后由应用反向代理自动改写 Host/Origin。无效条目会被忽略。</p>
  </div>

  <div class="card">
    <div class="row">
      <span class="t">更新</span>
      <span class="hint" id="hint">尚未检查</span>
    </div>
    <div class="steps">
      <div class="st" id="s1">查询版本</div>
      <div class="st" id="s2">下载 DSH</div>
      <div class="st" id="s3">下载 Node</div>
    </div>
    <p class="detail" id="detail">点「检查更新」查询官方最新版本；有新版会在后台下载，不会打断当前使用。</p>
    <div class="acts" id="acts">
      <button class="btn" id="check">检查更新</button>
    </div>
  </div>

  <div class="card">
    <div class="row">
      <span class="t">卸载</span>
      <span class="hint" id="phint">保留数据</span>
    </div>
    <label class="foot" style="margin-top:10px"><input type="checkbox" id="purge"> 卸载应用时同时删除数据（配置、插件、DSH 本体与 Node 运行时）</label>
    <p class="detail" id="pdetail" style="min-height:0">默认关闭：卸载只移除程序，数据保留，重装后配置与插件都在（但不会再走首次装配）。勾选后：卸载即彻底清空，下次安装是全新环境。</p>
  </div>

  <label class="foot"><input type="checkbox" id="skip"> 打开图标时直接进入工作台（应用升级后会先显示一次本页）</label>
  <p class="purl"><span id="pver" style="color:#6b7280;font-weight:500;margin-right:8px"></span>版本升级地址：<a id="purl" target="_blank" rel="noopener"></a>（建议收藏；勾选「直接进入工作台」后从这里随时回来）</p>
</div>
<script>
var BASE=location.pathname, S=window.__DSH, t0=0, timer=null, applied=false;
function $(id){return document.getElementById(id)}
$('meta').textContent='DSH '+S.cur_dsh+' · Node v'+S.cur_node+' · 端口 '+S.port;
function setSteps(n){
  var a=['s1','s2','s3'];
  for(var i=0;i<3;i++){
    var e=$(a[i]);
    e.className='st'+(n>i?' done':(n===i+1?' act':''));
  }
}
function fmt(s){return s<60?Math.round(s)+' 秒':Math.round(s/60)+' 分 '+Math.round(s%60)+' 秒'}
function acts(html){ $('acts').innerHTML=html; }
function paint(s){
  var u=s.upd||{};
  $('meta').textContent='DSH '+s.cur_dsh+' · Node v'+s.cur_node+' · 端口 '+s.port;
  $('chip').className='chip'+(s.running?'':' gray');
  $('chip').textContent=s.running?'运行中':'已停止';
  if(s.url) S.url=dshUrl(s.url);
  $('open').disabled=!s.running;
  $('open').textContent=s.running?'打开工作台':'服务已停止，请先在应用中心启动';
  if(applied && s.ready && s.url){
    $('detail').textContent='服务已重启，正在进入工作台…';
    location.replace(dshUrl(s.url)); return;
  }
  if(u.state==='running'){
    setSteps(u.step);
    $('hint').textContent='更新中…'+(u.elapsed?' 已用 '+fmt(u.elapsed):'');
    $('detail').textContent=u.detail||'正在执行…';
    acts('<button class="btn" disabled>更新中…</button>');
  } else if(u.state==='done'){
    setSteps(4);
    $('hint').innerHTML='<span class="ok">已下载，等待生效</span>';
    $('detail').textContent=(u.new_dsh?'DSH '+u.new_dsh+' ':'')+(u.new_node?'Node v'+u.new_node+' ':'')+'已就绪，重启应用后生效。';
    acts('<button class="btn blue" id="apply">立即生效（重启）</button><button class="btn" id="later">稍后重启</button>');
    $('apply').onclick=apply; $('later').onclick=function(){ acts('<button class="btn" id="check">重新检查</button><span style="font-size:12px;color:#9ca3af;align-self:center">下次启动应用时自动生效</span>'); bindCheck(); };
  } else if(u.state==='uptodate'){
    setSteps(4);
    $('hint').innerHTML='<span class="ok">已是最新</span>';
    $('detail').textContent='DSH '+s.cur_dsh+' 与 Node v'+s.cur_node+' 均已是官方最新版本。';
    acts('<button class="btn" id="check">重新检查</button>');
    bindCheck();
  } else if(u.state==='error'){
    setSteps(0);
    $('hint').innerHTML='<span class="warn">更新失败</span>';
    $('detail').textContent=(u.detail||'更新过程出错')+'（详见 /vol1/@appdata/deepseek-harness/log/update.log）';
    acts('<button class="btn" id="check">重试</button>');
    bindCheck();
  } else {
    setSteps(0);
    acts('<button class="btn" id="check">检查更新</button>');
    bindCheck();
  }
  if(u.state==='running'){ poll(1200); }
}
function bindCheck(){
  var b=$('check');
  if(b) b.onclick=function(){
    b.disabled=true; b.textContent='检查中…';
    $('detail').textContent='正在查询最新版本…';
    $('hint').textContent='查询中…';
    setSteps(1);
    fetch(BASE+'?action=check',{method:'POST'}).then(function(){ poll(800); }).catch(function(){ b.disabled=false; });
  };
}
function apply(){
  applied=true;
  acts('<button class="btn" disabled>正在重启…</button>');
  $('hint').textContent='重启中…';
  $('detail').textContent='正在停止并重新启动服务（约 20-30 秒），完成后会自动进入工作台。';
  setSteps(4);
  fetch(BASE+'?action=apply',{method:'POST'}).then(function(){ poll(2000); });
}
function poll(ms){
  clearTimeout(timer);
  timer=setTimeout(function(){
    fetch(BASE+'?state=panel&_='+Date.now(),{cache:'no-store'})
      .then(function(r){return r.json()})
      .then(function(s){ paint(s); })
      .catch(function(){ poll(2500); });
  }, ms||1400);
}
$('open').onclick=function(){ if(S.url) location.replace(dshUrl(S.url)); };
var sk=$('skip');
try{ sk.checked = localStorage.getItem('dsh_skip_panel')===S.sid; }catch(e){}
sk.onchange=function(){
  try{
    if(sk.checked){ localStorage.setItem('dsh_skip_panel', S.sid); }
    else { localStorage.removeItem('dsh_skip_panel'); }
  }catch(e){}
};
var PU=location.origin+BASE+'?panel=1';
$('purl').href=PU; $('purl').textContent=PU;
if($('pver')) $('pver').textContent='更新面板 v'+S.ver;

// 卸载时是否保留数据：勾选即写入标记文件，卸载脚本按它执行
var PG=$('purge');
function paintPurge(v){
  PG.checked=!!v;
  $('phint').textContent = v ? '卸载会删除数据' : '保留数据';
  $('phint').className = 'hint' + (v ? ' warn' : '');
}
PG.onchange=function(){
  var want=PG.checked?1:0;
  PG.disabled=true;
  fetch(BASE+'?action=purge&v='+want,{method:'POST',cache:'no-store'})
    .then(function(r){return r.json()})
    .then(function(s){ paintPurge(s.purge); })
    .catch(function(){ paintPurge(PG.checked?0:1); })
    .then(function(){ PG.disabled=false; });
};

var CI=$('cidrs'), CS=$('savecidr');
if(CI && CS){
  CI.value=window.__DSH_CIDRS||'';
  CS.onclick=function(){
    CS.disabled=true; CS.textContent='保存中…';
    fetch(BASE+'?action=trusted-cidrs',{method:'POST',headers:{'Content-Type':'text/plain'},body:CI.value})
      .then(function(r){return r.json()})
      .then(function(s){ $('cidrdetail').textContent = s.ok ? '已保存，新请求立即生效。' : '保存失败，请检查文件权限。'; })
      .catch(function(){ $('cidrdetail').textContent='保存失败'; })
      .then(function(){ CS.disabled=false; CS.textContent='保存并生效'; });
  };
}

fetch(BASE+'?state=panel&_='+Date.now(),{cache:'no-store'})
  .then(function(r){return r.json()})
  .then(function(s){ if(s.url) S.url=dshUrl(s.url); paint(s); paintPurge(s.purge); })
  .catch(function(){});
</script>
</body>
</html>
HTML2
exit 0
