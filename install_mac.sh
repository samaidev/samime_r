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
HOOK_APP="$HOME/Applications/Samime.app"
HOOK_LABEL="dev.samime.hook"
HOOK_PLIST="$HOME/Library/LaunchAgents/$HOOK_LABEL.plist"
HOOK_LOG="$SAMIME_HOME/hook.log"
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
    launchctl bootout "gui/$(id -u)/$HOOK_LABEL" 2>/dev/null || true
    pkill -x Samime 2>/dev/null || true
    rm -f "$PLIST" "$HOOK_PLIST"
    rm -f "$HOME/Library/LaunchAgents/dev.samime.watch.plist" "$HOME/Library/LaunchAgents/dev.samime.plist"
    rm -rf "$IMK_APP" "$HOOK_APP"
    # 历史系统级/Applications 副本也一起清，否则注销后启动台还挂着旧白纸图标
    for p in "/Applications/SamimeInputMethod.app" "/Library/Input Methods/SamimeInputMethod.app"; do
        [ -e "$p" ] || continue
        if [ -w "$(dirname "$p")" ]; then rm -rf "$p"
        elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then sudo rm -rf "$p"
        else warn "残留 $p 需要手动清理：sudo rm -rf \"$p\""; fi
    done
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

blue "[1/6] 下载 $TARBALL ..."
curl -fL --retry 3 -o "$TMP/$TARBALL" "$BASE_URL/$TARBALL" \
    || fail "下载失败：$BASE_URL/$TARBALL"
[ -s "$TMP/$TARBALL" ] || fail "下载的文件为空"

blue "[2/6] 解压 ..."
tar -xzf "$TMP/$TARBALL" -C "$TMP" || fail "解压失败（文件损坏？）"
[ -f "$TMP/samime/samime" ] || fail "压缩包内容异常：缺少 samime 引擎"

blue "[3/6] 安装引擎到 $DEST_BIN ..."
mkdir -p "$BIN_DIR"
stop_agent
install -m 755 "$TMP/samime/samime" "$DEST_BIN"
xattr -dr com.apple.quarantine "$DEST_BIN" 2>/dev/null || true

blue "[4/6] 安装输入前端（辅助功能事件拦截）..."

ax_granted() {
    # TCC 是系统保护的库：没给「完全磁盘访问」时读不到，读不到就当未授权（给引导，不误判成功）
    local db="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
    [ -f "$db" ] || return 1
    command -v sqlite3 >/dev/null 2>&1 || return 1
    local v=""
    v="$(sqlite3 "$db" "select auth_value from access where client='dev.samime' and service='kTCCServiceAccessibility' limit 1" 2>/dev/null || true)"
    [ "$v" = "2" ] || return 1

    # 光看 auth_value 不够：macOS 的授权是绑在「签名 requirement」上的。
    # 老包是 ad-hoc 签名（requirement = cdhash），换成证书签名后旧记录匹配不上，
    # 现象就是「系统设置里勾着、脚本说已就绪，可就是打不出字」。
    # 所以把 TCC 里存的 requirement 和新 app 的 designated requirement 再比一遍。
    local app_req tcc_req
    app_req="$(codesign -d -r- "$HOOK_APP" 2>/dev/null | sed -n 's/^designated => //p')"
    [ -n "$app_req" ] || return 0
    tcc_req="$(python3 - "$db" <<'PY_REQ' 2>/dev/null || true
import os, sqlite3, subprocess, sys, tempfile
db = sys.argv[1]
try:
    row = sqlite3.connect(db).execute(
        "select csreq from access where client='dev.samime' and service='kTCCServiceAccessibility' limit 1").fetchone()
except Exception:
    sys.exit(1)
if not row or not row[0]:
    sys.exit(1)
p = tempfile.mktemp()
try:
    open(p, 'wb').write(row[0])
    r = subprocess.run(['/usr/bin/csreq', '-r', p, '-t'], capture_output=True, text=True)
    print((r.stdout or '').replace('designated => ', '').strip())
finally:
    try:
        os.unlink(p)
    except OSError:
        pass
PY_REQ
)"
    [ -n "$tcc_req" ] || return 0
    [ "$app_req" = "$tcc_req" ]
}

if [ -d "$TMP/samime/Samime.app" ]; then
    mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
    # 停旧前端：running 的二进制被覆盖会拿到旧映射，且新版要重新走 LaunchAgent
    launchctl bootout "gui/$(id -u)/$HOOK_LABEL" 2>/dev/null || true
    # 老版本自启（dev.samime.watch 手工兜底循环 / dev.samime 直接 exec）：
    # 只 bootout 不删文件的话，下次重启 launchd 会重新加载它们，
    # 和新 hook 抢同一个前端进程（两套保活互相打架，还可能拉起旧二进制）
    launchctl bootout "gui/$(id -u)/dev.samime.watch" 2>/dev/null || true
    launchctl bootout "gui/$(id -u)/dev.samime" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/dev.samime.watch.plist" "$HOME/Library/LaunchAgents/dev.samime.plist"
    pkill -x Samime 2>/dev/null || true
    sleep 1
    rm -rf "$HOOK_APP"
    cp -R "$TMP/samime/Samime.app" "$HOOK_APP"
    chmod 755 "$HOOK_APP/Contents/MacOS/Samime"
    xattr -dr com.apple.quarantine "$HOOK_APP" 2>/dev/null || true

    cat > "$HOOK_PLIST" <<HOOK_PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$HOOK_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HOOK_APP/Contents/MacOS/Samime</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>StandardOutPath</key>
    <string>$HOOK_LOG</string>
    <key>StandardErrorPath</key>
    <string>$HOOK_LOG</string>
</dict>
</plist>
HOOK_PLIST_EOF

    launchctl bootstrap "gui/$(id -u)" "$HOOK_PLIST" 2>/dev/null \
        || launchctl load -w "$HOOK_PLIST" 2>/dev/null \
        || warn "前端 LaunchAgent 注册失败，可手动运行：$HOOK_APP/Contents/MacOS/Samime &"
else
    warn "包内没有 Samime.app（旧版本包），本次只能装 IMK 路径"
fi

blue "[5/6] 安装 IMK 输入法 bundle ..."
if [ -d "$TMP/samime/SamimeInputMethod.app" ]; then
    mkdir -p "$IMK_DIR"
    rm -rf "$IMK_APP"
    cp -R "$TMP/samime/SamimeInputMethod.app" "$IMK_APP"
    # 未公证的 bundle 首次运行会被 Gatekeeper 拦，去掉隔离标记
    xattr -dr com.apple.quarantine "$IMK_APP" 2>/dev/null || true
    # [icon] 3.4.62 及更早的包只把 icon.icns 塞进 Resources，Info.plist 里没有
    # CFBundleIconFile —— Finder/启动台拿不到图标，就是一个白纸方块。
    # 包里带图标就在这里补上键（并按新 plist 重签，ad-hoc 即可）。
    IMK_PLIST="$IMK_APP/Contents/Info.plist"
    if [ -f "$IMK_APP/Contents/Resources/icon.icns" ] && [ -f "$IMK_PLIST" ]; then
        /usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$IMK_PLIST" >/dev/null 2>&1 \
            || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string icon.icns" "$IMK_PLIST" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile icon.icns" "$IMK_PLIST" 2>/dev/null \
            || warn "[icon] 写入 CFBundleIconFile 失败（bundle 仍是白纸图标）"
        codesign --force --deep --sign - "$IMK_APP" >/dev/null 2>&1 || true
    fi
else
    warn "[5/6] 包内没有 SamimeInputMethod.app，跳过输入法 bundle（仅引擎）"
fi

# 同一台机器上留下多份 Samime 是本脚本历史版本 + 系统级安装叠加的结果：
#   /Applications/SamimeInputMethod.app          （早期 PCGuy 塞进 /Applications 的）
#   /Library/Input Methods/SamimeInputMethod.app （早期 sudo 系统级安装）
# 它们版本停在旧号、图标也是白纸，启动台里就出现好几个「Samime」。
# 只保留本次装的（$IMK_APP），其余清掉；没有 root 权限时给出可复制的一行命令。
cleanup_stale_bundles() {
    for p in "$HOME/Applications/SamimeInputMethod.app" \
             "/Applications/SamimeInputMethod.app" \
             "/Library/Input Methods/SamimeInputMethod.app"; do
        [ -e "$p" ] || continue
        [ "$p" = "$IMK_APP" ] && continue
        v="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$p/Contents/Info.plist" 2>/dev/null || echo '?')"
        if [ -w "$(dirname "$p")" ]; then
            rm -rf "$p" && blue "  清理重复输入法 bundle：$p（旧版本 $v）"
        elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
            sudo rm -rf "$p" && blue "  清理重复输入法 bundle：$p（旧版本 $v）"
        else
            warn "  发现重复输入法 bundle：$p（旧版本 $v）；清掉请执行：sudo rm -rf \"$p\""
        fi
    done
}
cleanup_stale_bundles

# 让 Finder/启动台立刻按新 bundle 重算图标（否则可能还缓存着白纸）
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
for a in "$HOOK_APP" "$IMK_APP"; do
    [ -d "$a" ] || continue
    touch "$a"
    [ -x "$LSREG" ] && "$LSREG" -f "$a" >/dev/null 2>&1 || true
done

blue "[6/6] 注册 LaunchAgent（开机自启 + 常驻 + 菜单栏图标）..."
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

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$HOOK_APP/Contents/Info.plist" 2>/dev/null || echo unknown)"

if ax_granted; then
    AX_OK=1
else
    AX_OK=0
fi

cat <<TIP

✓ 安装完成（SamIME $VERSION）
  - 前端：$HOOK_APP（日志 $HOOK_LOG，LaunchAgent $HOOK_LABEL 开机自启 + 崩溃自动重拉）
  - 引擎：$DEST_BIN（日志 $LOG）
  - IMK 备用 bundle：$IMK_APP（无开发者证书时系统输入源里加不进去，仅备用）

TIP

if [ "$AX_OK" = "1" ]; then
    cat <<TIP2
  ✓ 辅助功能授权已就绪，直接打字即可（Shift 单击切中英）。
TIP2
else
    cat <<TIP3
  ⚠ 还差最后一步（macOS 系统保护，脚本无法代勾）：
    系统设置 → 隐私与安全性 → 辅助功能 → 勾选 "Samime"
    （窗口已为你打开；找不到条目就点左下的 +，选 $HOOK_APP）
    不勾这一步，程序会装着但拦不到键盘事件，等于打不出字。
TIP3
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true
fi

cat <<TIP4

  - 升级：重跑同一条命令（会先停旧进程再装，不用手动退出）
  - 卸载：bash install_mac.sh uninstall
TIP4
