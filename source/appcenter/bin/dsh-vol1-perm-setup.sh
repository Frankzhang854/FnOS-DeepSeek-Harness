#!/bin/bash
# dsh-vol1-perm-setup.sh —— 需要 root：修复 DSH_HOME 所在卷根及祖先目录权限，并安装 systemd 守护。
# DSH_HOME 可能在 /vol1、/vol2……，这里不写死卷名。
set -u

if [ "$(id -u)" != "0" ]; then
    exit 0
fi

DIR=$(cd "$(dirname "$0")" && pwd)
LOG=""
if [ -n "${TRIM_PKGVAR:-}" ]; then
    mkdir -p "$TRIM_PKGVAR/log" 2>/dev/null
    LOG="$TRIM_PKGVAR/log/vol1-perm-setup.log"
fi
log() { [ -n "$LOG" ] && echo "[$(date '+%F %T')] $*" >> "$LOG" 2>/dev/null; }

# Collect DSH_HOME locations: current app data dir plus any existing
# dsh-home directories under /vol<number>/@appdata/deepseek-harness.
ROOTS=""
for r in "${TRIM_PKGVAR:-}" /vol[0-9]*/@appdata/deepseek-harness; do
    [ -n "$r" ] || continue
    case "$r" in
      /vol[0-9]*|/vol[0-9]*/*) [ -d "$r" ] || continue; ROOTS="$ROOTS $r" ;;
    esac
done
# Normalize to unique volume roots (/vol1, /vol2, ...).
VOLS=""
for r in $ROOTS; do
    vol=$(printf '%s' "$r" | sed -n 's#^\(/vol[0-9][0-9]*\).*#\1#p')
    [ -n "$vol" ] || continue
    case "$VOLS" in *" $vol "*) continue ;; esac
    VOLS="$VOLS $vol"
done
VOLS=$(printf '%s' "$VOLS" | sed 's/^ *//; s/ *$//')

# Write discovered volume roots for the helper.
if [ -n "$VOLS" ]; then
    printf '%s\n' "$VOLS" > /etc/dsh-vol1-perm.volumes 2>/dev/null || log "write volumes file failed"
fi

# Fix every discovered root and its ancestor chain.
for v in $VOLS; do
    p="$v"
    while [ -n "$p" ] && [ -d "$p" ]; do
        perms=$(stat -c %A "$p" 2>/dev/null)
        case "$perms" in
          d??????r?x) ;;
          *)
            chmod o+rx "$p" 2>/dev/null || log "chmod o+rx $p failed"
            ;;
        esac
        [ "$p" = "/" ] && break
        np=$(dirname "$p")
        [ "$np" = "$p" ] && break
        p="$np"
    done
done
log "processed volume roots: $VOLS"

install -m 755 "$DIR/dsh-vol1-perm" /usr/local/bin/dsh-vol1-perm 2>/dev/null || log "install helper failed"
install -m 644 "$DIR/dsh-vol1-perm.service" /etc/systemd/system/dsh-vol1-perm.service 2>/dev/null || log "install service failed"
install -m 644 "$DIR/dsh-vol1-perm.timer" /etc/systemd/system/dsh-vol1-perm.timer 2>/dev/null || log "install timer failed"

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >>"${LOG:-/dev/null}" 2>&1 || log "systemctl daemon-reload failed"
    systemctl enable --now dsh-vol1-perm.timer >>"${LOG:-/dev/null}" 2>&1 || log "enable timer failed"
    systemctl start dsh-vol1-perm.service >>"${LOG:-/dev/null}" 2>&1 || log "start service failed"
fi

exit 0
