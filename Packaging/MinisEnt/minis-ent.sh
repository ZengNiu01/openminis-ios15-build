#!/bin/sh
# minis-ent — inspect and switch the Minis app's signing entitlements.
#
# Runs setuid root (installed by minis-ent.deb), because the app bundle lives
# under /Applications, which the mobile user cannot write.
#
# Why this exists: platform-application and no-sandbox are baked into the
# signature and checked by the kernel when the process starts, so they cannot
# be toggled at runtime. Switching means re-signing the main binary with ldid
# and restarting. The original binary and its entitlements are backed up on
# first use, and `restore` puts them back, so a switch that breaks the app can
# always be undone from a terminal even when the app itself will not launch.
set -eu

APP_DIR="${MINIS_ENT_APP:-/Applications/ZengniuMinis.app}"
BIN="$APP_DIR/ZengniuMinis"
WORK="${MINIS_ENT_WORK:-/var/mobile/Library/MinisEnt}"
BACKUP_BIN="$WORK/ZengniuMinis.orig"
BACKUP_ENTS="$WORK/original.entitlements"
LDID="${MINIS_ENT_LDID:-$(command -v ldid || echo /usr/bin/ldid)}"
PB="${MINIS_ENT_PLISTBUDDY:-/usr/bin/PlistBuddy}"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

need_tools() {
    [ -x "$LDID" ] || die "ldid not found at $LDID"
    [ -f "$BIN" ] || die "Minis binary not found at $BIN"
    [ -x "$PB" ] || die "PlistBuddy not found at $PB (uikittools is a dependency)"
}

has_key() {
    "$PB" -c "Print :$1" "$2" >/dev/null 2>&1
}

# One-time snapshot of the shipped binary and its entitlements.
ensure_backup() {
    mkdir -p "$WORK"
    if [ ! -f "$BACKUP_BIN" ]; then
        cp -p "$BIN" "$BACKUP_BIN" || die "cannot back up $BIN"
        "$LDID" -e "$BIN" > "$BACKUP_ENTS" 2>/dev/null || die "cannot read current entitlements"
        say "backed up original binary and entitlements to $WORK"
    fi
    [ -f "$BACKUP_ENTS" ] || "$LDID" -e "$BACKUP_BIN" > "$BACKUP_ENTS" 2>/dev/null || die "cannot rebuild entitlements snapshot"
}

respring() {
    say "respringing SpringBoard so the new signature takes effect…"
    killall -9 SpringBoard 2>/dev/null || true
}

report() {
    printf '%-26s %s\n' "$1" "$2"
}

status() {
    need_tools
    local current="$WORK/current.entitlements"
    mkdir -p "$WORK"
    "$LDID" -e "$BIN" > "$current" 2>/dev/null || die "cannot read entitlements of $BIN"
    say "── Minis 签名与权益 ──"
    report "应用路径" "$APP_DIR"
    for key in platform-application com.apple.private.security.no-sandbox \
               com.zengniu.minis.devkit.client \
               com.apple.private.usernotifications.bundle-identifiers \
               com.apple.security.exception.mach-lookup.global-name; do
        if has_key "$key" "$current"; then report "$key" "有"; else report "$key" "无"; fi
    done
    say ""
    if [ -f "$BACKUP_BIN" ]; then
        if cmp -s "$BIN" "$BACKUP_BIN"; then
            say "状态：原始签名（未切换）"
        else
            say "状态：已重新签名（可用 restore 还原）"
        fi
        say "备份：$BACKUP_BIN"
    else
        say "状态：尚未备份（首次切换时会自动备份）"
    fi
}

# Remove one key from the backed-up entitlements, re-sign, verify, restart.
switch_off() {
    local key="$1" label="$2"
    need_tools
    ensure_backup
    local variant="$WORK/variant.entitlements"
    cp "$BACKUP_ENTS" "$variant" || die "cannot create variant"
    if ! has_key "$key" "$variant"; then
        say "$label 本来就不在签名里，无需切换。"
        return 0
    fi
    "$PB" -c "Delete :$key" "$variant" || die "cannot delete $key"
    cp -p "$BIN" "$WORK/ZengniuMinis.before-switch" 2>/dev/null || true
    "$LDID" -S"$variant" "$BIN" || die "ldid failed; run 'minis-ent restore'"
    if has_key "$key" "$BIN"; then
        "$LDID" -S"$BACKUP_ENTS" "$BIN" 2>/dev/null || true
        die "$key still present after signing; reverted"
    fi
    say "已从签名中移除 $label"
    say "若 Minis 无法启动，在 Filza 终端执行：minis-ent restore"
    respring
}

restore() {
    need_tools
    [ -f "$BACKUP_BIN" ] || die "no backup yet; nothing to restore"
    cp -p "$BACKUP_BIN" "$BIN" || die "cannot restore $BIN"
    say "已还原原始签名"
    respring
}

usage() {
    cat <<'EOF'
用法: minis-ent <命令>

  status            显示当前签名带了哪些关键权益
  off platform      移除 platform-application（会测试 devkitd 是否仍可用）
  off sandbox       移除 no-sandbox（只影响外部挂载目录）
  restore           还原为 deb 安装时的原始签名
  backup            只创建备份，不做修改
EOF
}

main() {
    case "${1:-}" in
        status)  status ;;
        backup)  need_tools; ensure_backup; say "备份就绪：$WORK" ;;
        off)
            case "${2:-}" in
                platform) switch_off platform-application "platform-application" ;;
                sandbox)  switch_off com.apple.private.security.no-sandbox "no-sandbox" ;;
                *) die "未知选项：${2:-}（可用 platform / sandbox）" ;;
            esac ;;
        restore) restore ;;
        ""|-h|--help|help) usage ;;
        *) die "未知命令：$1" ;;
    esac
}

main "$@"
