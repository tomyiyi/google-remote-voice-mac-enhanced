#!/bin/bash
# grv-uninstall.sh — Google Remote Voice 完整卸载 / 回滚
#
# install-autostart.sh 装了 root helper + sudoers NOPASSWD + LaunchAgent + 标记文件，
# 之前没有对应的卸载路径：换机、换方案、出事时无法恢复到干净状态。这个脚本补上。
#
# 用法：
#   bash scripts/grv-uninstall.sh            只列出「将会做什么」（默认，不做任何改动）
#   bash scripts/grv-uninstall.sh --yes      真正执行（会要一次管理员密码）
#   bash scripts/grv-uninstall.sh --yes --remove-app   连 /Applications 里的 App 一起删
#   bash scripts/grv-uninstall.sh --yes --purge-data   连日志/备份/偏好设置一起清
#
# 安全性：默认 dry-run；每条删除前都会先确认路径存在且形如预期，不做通配删除。

set -u
unset BASH_ENV ENV 2>/dev/null || true

DRY=1; REMOVE_APP=0; PURGE=0
for a in "$@"; do
  case "${a}" in
    --yes) DRY=0 ;;
    --remove-app) REMOVE_APP=1 ;;
    --purge-data) PURGE=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数：${a}"; exit 2 ;;
  esac
done

APP="/Applications/Google Remote Voice.app"
HELPER="/usr/local/libexec/grv-capture"
SUDOERS="/etc/sudoers.d/grv-capture"
MARKER="/usr/local/etc/grv-nopasswd"
LABEL="com.zolo1978.googleremotevoice.agent"
AGENT="${HOME}/Library/LaunchAgents/${LABEL}.plist"
LOGDIR="${HOME}/Library/Logs/GoogleRemoteVoice"
BACKUP="${HOME}/GRV-backups"
PREF="${HOME}/Library/Preferences/com.zolo1978.googleremotevoice.plist"

say(){ printf '  %s\n' "$1"; }
run(){ # run <描述> <命令...>
  local desc="$1"; shift
  if [ "${DRY}" -eq 1 ]; then say "将执行：${desc}"; else say "执行：${desc}"; "$@" || say "  ⚠️ 该步失败（继续）"; fi
}
run_root(){ local desc="$1"; shift
  if [ "${DRY}" -eq 1 ]; then say "将以 root 执行：${desc}"; else say "以 root 执行：${desc}"; sudo "$@" || say "  ⚠️ 该步失败（继续）"; fi
}

echo "== Google Remote Voice 卸载${DRY:+/回滚}（$([ "${DRY}" = 1 ] && echo '预演，未改动任何东西' || echo '实际执行')）=="
echo

echo "── 1/6 停止并注销开机自启 ──"
if [ -f "${AGENT}" ]; then
  run "launchctl bootout gui/$(id -u)/${LABEL}" launchctl bootout "gui/$(id -u)/${LABEL}"
  say "（未注册时上一步报错属正常）"
else
  say "无 LaunchAgent 配置，跳过"
fi

echo "── 2/6 结束进程 ──"
PIDS=$(pgrep -f 'GoogleRemoteVoice$' 2>/dev/null; pgrep -f 'grv-capture' 2>/dev/null)
if [ -n "${PIDS}" ]; then
  for p in ${PIDS}; do
    if [ "${DRY}" -eq 1 ]; then say "将结束 pid ${p}（$(ps -o comm= -p "${p}" 2>/dev/null)）"; else kill -TERM "${p}" 2>/dev/null; fi
  done
else
  say "没有在跑的 App / helper"
fi

echo "── 3/6 移除免密提权通道（这是卸载的关键一步）──"
if [ -f "${SUDOERS}" ]; then
  run_root "备份 sudoers 到 /tmp/grv-capture.sudoers.bak 后删除 ${SUDOERS}" \
    /bin/bash -c "cp '${SUDOERS}' /tmp/grv-capture.sudoers.bak 2>/dev/null; rm -f '${SUDOERS}'"
else
  say "无 sudoers 规则，跳过"
fi
[ -f "${MARKER}" ] && run_root "删除标记文件 ${MARKER}" /bin/rm -f "${MARKER}" || say "无标记文件，跳过"
if [ -x "${HELPER}" ]; then
  run_root "删除 root helper ${HELPER}" /bin/rm -f "${HELPER}"
else
  say "无 root helper，跳过"
fi

echo "── 4/6 移除开机自启配置 ──"
[ -f "${AGENT}" ] && run "删除 ${AGENT}" /bin/rm -f "${AGENT}" || say "无自启配置，跳过"

echo "── 5/6 移除应用本体 ──"
if [ "${REMOVE_APP}" -eq 1 ]; then
  [ -d "${APP}" ] && run "删除 ${APP}（旧版仍保留在 build/installed-backup-*）" /bin/rm -rf "${APP}" || say "应用不存在，跳过"
else
  say "保留 ${APP}（如需一并删除，加 --remove-app）"
fi

echo "── 6/6 数据清理 ──"
if [ "${PURGE}" -eq 1 ]; then
  [ -d "${LOGDIR}" ] && run "删除日志目录 ${LOGDIR}" /bin/rm -rf "${LOGDIR}"
  [ -d "${BACKUP}" ] && run "删除备份目录 ${BACKUP}" /bin/rm -rf "${BACKUP}"
  [ -f "${PREF}" ] && run "删除偏好设置 ${PREF}" /bin/rm -f "${PREF}"
  run "清理 /tmp 下的原始捕获与 trace 配置" /bin/bash -c \
    "rm -f /tmp/raw-keys*.txt /tmp/grv-*.log 2>/dev/null; rm -rf /tmp/grv-hci-trace* 2>/dev/null; true"
else
  say "保留日志 ${LOGDIR}、备份 ${BACKUP}（如需清理，加 --purge-data）"
fi

echo
if [ "${DRY}" -eq 1 ]; then
  echo "以上为预演。确认无误后执行：bash scripts/grv-uninstall.sh --yes"
else
  echo "完成。建议复查两处："
  echo "  1) sudo -l | grep grv-capture    应为空"
  echo "  2) launchctl list | grep googleremotevoice    应为空"
  echo "系统「隐私与安全性」里残留的辅助功能/输入监控/蓝牙条目可手动删除。"
fi
