#!/bin/bash
# install_mac.sh — SamIME macOS 一键安装/升级（无需 .dmg、无需 sudo）
#
# 用法（复制到终端执行即可）：
#   curl -fsSL https://github.com/samaidev/samime_r/releases/latest/download/install_mac.sh | bash
#   bash install_mac.sh              # 本地执行（等同）
#   bash install_mac.sh uninstall    # 卸载
#
# 行为（全部在用户目录，不写系统目录、不需要管理员）：
#   1) 按 CPU 架构下载 SamIME-mac-{arm64,x64}.tar.gz
#   2) 引擎装到 ~/.samime/bin/samime（去掉隔离标记）
#   3) IMK 输入法装到 ~/Library/Input Methods/SamimeInputMethod.app
#   4) 注册 LaunchAgent（开机自启 + 常驻 + 菜单栏图标）
#   5) 刷新输入法缓存并提示如何添加输入源
#
# 与 Linux install.sh 对齐：同样的「下载 → 解压 → 安装 → 注册」流程，
# 只是 macOS 侧不需要 root，用 LaunchAgent 代替 systemd 用户服务。

set -euo pipefail

REPO="samaidev/samime_r"
BASE_URL="https://github.com/${REPO}/releases/latest/download"
SAMIME_HOME="$HOME/.samime"
BIN_DIR="$SAMIME_HOME/bin"
LABEL="dev.samime.engine"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
IMK_DIR="$HOME/Library/Input Methods"
IMK_APP="$IMK_DIR/SamimeInputMethod.app"
LOG="$SAMIME_HOME/service.log"
DEST_BIN="$BIN_DIR/samime"

blue() { printf '\033[1;34m[SamIME] %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[SamIME] %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31m[SamIME][错误] %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "本脚本只用于 macOS；Linux 请用 install.sh"

stop_agent() {
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null \
        || launchctl unload "$PLIST" 2>/dev/null || true
    pkill -x samime 2>/dev/null || true
    sleep 1
}

uninstall() {
    blue "[卸载] 停止 LaunchAgent ..."
    stop_agent
    rm -f "$PLIST"
    rm -rf "$IMK_APP"
    rm -rf "$SAMIME_HOME"
    killall -u "$(whoami)" cfprefsd 2>/dev/null || true
    blue "✓ 已卸载（系统设置里若还显示 SamIME，注销重登一次即消失）"
}
[ "${1:-}" = "uninstall" ] && { uninstall; exit 0; }

ARCH="$(uname -m)"
case "$ARCH" in
    arm64)  TARBALL="SamIME-mac-arm64.tar.gz" ;;
    x86_64) TARBALL="SamIME-mac-x64.tar.gz" ;;
    *) fail "不支持的架构：$ARCH（支持 arm64 / x86_64）" ;;
esac

command -v curl >/dev/null 2>&1 || fail "缺少 curl（macOS 自带；若被删请先恢复）"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/samime-install.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

blue "[1/5] 下载 $TARBALL ..."
curl -fL --retry 3 -o "$TMP/$TARBALL" "$BASE_URL/$TARBALL" \
    || fail "下载失败：$BASE_URL/$TARBALL"
[ -s "$TMP/$TARBALL" ] || fail "下载的文件为空"

blue "[2/5] 解压 ..."
tar -xzf "$TMP/$TARBALL" -C "$TMP" || fail "解压失败（文件损坏？）"
[ -f "$TMP/samime/samime" ] || fail "压缩包内容异常：缺少 samime 引擎"

blue "[3/5] 安装引擎到 $DEST_BIN ..."
mkdir -p "$BIN_DIR"
stop_agent
install -m 755 "$TMP/samime/samime" "$DEST_BIN"
xattr -dr com.apple.quarantine "$DEST_BIN" 2>/dev/null || true

blue "[4/5] 安装 IMK 输入法 bundle ..."
if [ -d "$TMP/samime/SamimeInputMethod.app" ]; then
    mkdir -p "$IMK_DIR"
    rm -rf "$IMK_APP"
    cp -R "$TMP/samime/SamimeInputMethod.app" "$IMK_APP"
    # 未公证的 bundle 首次运行会被 Gatekeeper 拦，去掉隔离标记
    xattr -dr com.apple.quarantine "$IMK_APP" 2>/dev/null || true
else
    warn "[4/5] 包内没有 SamimeInputMethod.app，跳过输入法 bundle（仅引擎）"
fi

blue "[5/5] 注册 LaunchAgent（开机自启 + 常驻 + 菜单栏图标）..."
mkdir -p "$HOME/Library/LaunchAgents" "$SAMIME_HOME"
cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST_BIN</string>
        <string>-mode=service</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$LOG</string>
    <key>StandardErrorPath</key>
    <string>$LOG</string>
</dict>
</plist>
PLIST_EOF

launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null \
    || launchctl load -w "$PLIST" 2>/dev/null \
    || warn "LaunchAgent 注册失败，可手动运行：$DEST_BIN -mode=service &"

# 让「系统设置 → 键盘 → 输入法」看到新装的 bundle
killall -u "$(whoami)" cfprefsd 2>/dev/null || true

cat <<TIP

✓ 安装完成
  - 引擎：$DEST_BIN（日志 $LOG）
  - 输入法：$IMK_APP
  - 菜单栏出现 SamIME 图标即正常（点它可开关自启 / 退出）
  - 最后一步系统限制无法纯命令行完成：系统设置 → 键盘 → 输入法 → +
    → 选 "SamIME" 添加。若列表里还没有它：注销并重新登录一次再添加。
  - 之后在菜单栏输入法菜单切到 SamIME 即可打中文。
  - 升级：重跑同一条命令；卸载：bash install_mac.sh uninstall
TIP
