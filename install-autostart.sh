#!/bin/bash
# install-autostart.sh — 为 Google Remote Voice 配置「开机自启 + 免密提权」
#
# 做三件事：
#   1) 把采集助手复制到 root 私有路径 /usr/local/libexec/grv-capture
#      （不能放 /Applications：admin 组可写 = 提权漏洞）
#   2) 写入 /etc/sudoers.d/grv-capture，只对这一个二进制开 NOPASSWD
#   3) 安装并加载 LaunchAgent：登录即启动，崩溃自动拉起，全程零弹窗
#
# 支持两种运行方式（自动识别）：
#   A. 普通用户直接跑 → 脚本自己 sudo（输一次密码）
#   B. 已被提权（osascript / sudo bash 方式）→ 直接用 root 身份执行
#
# 卸载：
#   sudo rm -f /etc/sudoers.d/grv-capture /usr/local/libexec/grv-capture /usr/local/etc/grv-nopasswd
#   launchctl bootout gui/$(id -u)/com.zolo1978.googleremotevoice.agent 2>/dev/null
#   rm -f ~/Library/LaunchAgents/com.zolo1978.googleremotevoice.agent.plist

set -e

# WorkBuddy 等宿主会通过 BASH_ENV 注入 shell 包装器；提权到 root 后该包装器会崩。
# 清空它，保证后续子 bash 走纯净环境。
unset BASH_ENV ENV

APP="/Applications/Google Remote Voice.app"
HELPER_SRC="$APP/Contents/MacOS/GoogleRemoteCapture"
HELPER_DST="/usr/local/libexec/grv-capture"
SUDOERS="/etc/sudoers.d/grv-capture"
MARKER="/usr/local/etc/grv-nopasswd"
LABEL="com.zolo1978.googleremotevoice.agent"

# ---- 身份判定：以 root 运行时，要还原出真实用户（LaunchAgent 必须装在用户域）----
if [ "$(id -u)" -eq 0 ]; then
    RUN_USER="${SUDO_USER:-${GRV_TARGET_USER:-}}"
    [ -n "$RUN_USER" ] || { echo "❌ 无法确定目标用户，请用：GRV_TARGET_USER=\$(id -un) sudo -E bash $0"; exit 1; }
    RUN_UID=$(id -u "$RUN_USER")
    RUN_HOME=$(eval echo "~$RUN_USER")
    ROOT_CMD=""
else
    RUN_USER="$(id -un)"
    RUN_UID="$(id -u)"
    RUN_HOME="$HOME"
    ROOT_CMD="sudo"
fi

AGENT_DIR="$RUN_HOME/Library/LaunchAgents"
AGENT="$AGENT_DIR/$LABEL.plist"
LOG_DIR="$RUN_HOME/Library/Logs/GoogleRemoteVoice"

echo "==> 目标用户：$RUN_USER (uid=$RUN_UID)"
echo "==> 检查前置条件"
[ -x "$HELPER_SRC" ] || { echo "❌ 找不到采集助手：$HELPER_SRC"; exit 1; }
[ -d "$APP" ] || { echo "❌ 找不到应用：$APP"; exit 1; }

echo "==> [1/3] 安装 root 私有 helper 与 sudoers 规则"
$ROOT_CMD /bin/bash -c "
set -e
/usr/bin/install -d -m 755 -o root -g wheel /usr/local/libexec
/usr/bin/install -d -m 755 -o root -g wheel /usr/local/etc
/usr/bin/install -m 755 -o root -g wheel '$HELPER_SRC' '$HELPER_DST'

cat > '${SUDOERS}.tmp' <<'RULES'
Defaults:$RUN_USER !requiretty
$RUN_USER ALL=(root) NOPASSWD: $HELPER_DST
RULES
/usr/sbin/visudo -cf '${SUDOERS}.tmp' >/dev/null || { echo '❌ sudoers 语法校验失败，已中止'; rm -f '${SUDOERS}.tmp'; exit 1; }
mv '${SUDOERS}.tmp' '$SUDOERS'
chmod 440 '$SUDOERS'
chown root:wheel '$SUDOERS'

/usr/bin/touch '$MARKER'
chmod 644 '$MARKER'
echo '    ✅ helper 与 sudoers 已就位（visudo 校验通过）'
"

echo "==> [2/3] 验证免密通道"
# helper 无参数会立刻报「管理员授权和有效会话」——说明它已被 root 执行，即免密成功
OUT=$(sudo -n "$HELPER_DST" 2>&1 || true)
if echo "$OUT" | grep -q "管理员授权和有效会话"; then
    echo "    ✅ 免密通道生效（无密码以 root 启动 helper）"
else
    echo "    ⚠️ 未确认免密（输出：${OUT:0:80}）"
    echo "       若 App 启动时仍弹密码框，检查 /etc/sudoers.d/grv-capture 与标记文件"
fi

echo "==> [3/3] 安装开机自启"
mkdir -p "$AGENT_DIR" "$LOG_DIR"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/GoogleRemoteVoice</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/launchd.out.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/launchd.err.log</string>
</dict>
</plist>
PLIST

# plist 属主必须是真实用户，否则 launchd 拒绝加载
chown "$RUN_USER" "$AGENT" 2>/dev/null || true
chmod 644 "$AGENT"

# 已运行的实例先停掉，交给 launchd 托管
pkill -TERM -f "Google Remote Voice.app/Contents/MacOS/GoogleRemoteVoice" 2>/dev/null || true
sleep 1
launchctl bootout "gui/$RUN_UID/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$RUN_UID" "$AGENT"
launchctl enable "gui/$RUN_UID/$LABEL" 2>/dev/null || true
echo "    ✅ LaunchAgent 已加载"

echo
echo "==> 完成"
echo "    免密 helper : $HELPER_DST"
echo "    sudoers     : $SUDOERS"
echo "    自启配置    : $AGENT"
echo
echo "以后开机：App 自动启动 → 采集自动拉起 → 零弹窗。"
echo "验证：bash <repo>/scripts/grv-doctor"
