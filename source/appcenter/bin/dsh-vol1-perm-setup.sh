#!/bin/bash
# dsh-vol1-perm-setup.sh —— 需要 root：立即修复 /vol1 可读权限，并安装 systemd 守护。
# 由 install/upgrade 回调（root）或控制面板 root 入口幂等调用。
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

if chmod o+rx /vol1 2>/dev/null; then
    log "chmod o+rx /vol1 ok"
else
    log "chmod o+rx /vol1 failed"
fi

install -m 755 "$DIR/dsh-vol1-perm" /usr/local/bin/dsh-vol1-perm 2>/dev/null || log "install helper failed"
install -m 644 "$DIR/dsh-vol1-perm.service" /etc/systemd/system/dsh-vol1-perm.service 2>/dev/null || log "install service failed"
install -m 644 "$DIR/dsh-vol1-perm.timer" /etc/systemd/system/dsh-vol1-perm.timer 2>/dev/null || log "install timer failed"

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >>"${LOG:-/dev/null}" 2>&1 || log "systemctl daemon-reload failed"
    systemctl enable --now dsh-vol1-perm.timer >>"${LOG:-/dev/null}" 2>&1 || log "enable timer failed"
    systemctl start dsh-vol1-perm.service >>"${LOG:-/dev/null}" 2>&1 || log "start service failed"
fi

exit 0
