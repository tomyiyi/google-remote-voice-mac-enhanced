# G9N9N 实机迭代说明（v1.4.0-g9n9n）

本 fork 从 `x402spark-jpg/google-remote-voice-mac-enhanced` v1.0.2 分出，只做一件事：把上游项目在 **G9N9N / Chromecast Voice Remote（VID `0x18D1` / PID `0x9450` / 固件 `0.0.1`）** 上的实机链路，从「能用」调到「关机/重启/休眠三场景全自动、零弹窗、崩溃自愈」。

上游的协议实现与许可证完整保留；本文件只记录增量。

## 实机环境

| 项 | 值 |
|---|---|
| 系统 | macOS 27.2.1 / Apple Silicon |
| 遥控器 | G9N9N（Chromecast Voice Remote），固件 0.0.1 |
| HID 布局 | 输入特征 `0x002B`，16 位小端 Consumer usage；兼容旧 `0x0046` |
| 输入法 | 微信输入法「按住说话」 |
| 虚拟麦克风 | Remote Buddy Mic（USB-transport）；BlackHole 为可选替代 |
| 权限 | 辅助功能 / 输入监控 / 蓝牙 |

## 本版修复的七个问题

| # | 现象 | 根因 | 改动 |
|---|---|---|---|
| 1 | 只有语音键有效，方向键/返回键全部静默失效 | BLE 重连后连接句柄变化（实测 `0x4A → 0x4C → 0x4E`），PacketLogger 不补发 `Connected:` 行，解码器用 `connection == handle` 做闸门，把后续全部按键丢弃 | `Sources/GoogleCaptureCore.swift`：设备身份由设备名锁定，跟随最新句柄；旧句柄的断开事件不再清掉新链路 |
| 2 | 微信输入法不弹出「按住说话」 | Fn 键不是普通按键，必须是带 `kCGEventFlagMaskSecondaryFn` 的 `flagsChanged` 事件 | `Sources/Engine.swift`：新增 `postFn()`，`keycode == 0x3F` 走 `flagsChanged` + SecondaryFn |
| 3 | 「按几下才有反应」、呼叫慢 | BLE 空闲后连接间隔被拉长；麦克风启动需 0.6–1.5s；原零包判定硬编码 3s | `Sources/VoiceSession.swift` 拆分零包/停流超时（1.2s / 3.0s）；`Engine.swift` 空闲保温（每 4s 一次 ATVV 能力请求；低延迟偏好 **v1.4.0 起改为 15s** 一次，见第 7 条），零包最多自动重开麦 2 次 |
| 4 | 权限反复「自己掉」 | `~/GRV-backups` 里的旧副本被重新拉起，同 bundle id 争抢 HID 独占，事件被旧实例截走 | `Sources/main.swift` 加单实例锁：已有实例直接退出；备份改 `.app.disabled` |
| 5 | 每次启动弹管理员密码框、重启后不启动 | 采集助手需要 root；项目原本没有开机自启 | `Sources/GoogleCapture.swift` 增加 `sudo -n` 免密分流；新增 `install-autostart.sh` 与 LaunchAgent，**保留会话级采集语义**（不改 daemon 常驻） |
| 6 | **休眠唤醒后需手动点"开始接收"** | 休眠导致 root helper (`grv-capture`) 进程挂掉，LaunchAgent 只管主 App，helper 无自愈机制 | `Sources/Engine.swift` `googleTick()` 新增 helper 存活检查（每 5s）：免密通道就绪且 `pgrep grv-capture` 无进程时，`sudo -n /usr/local/libexec/grv-capture` 无感拉起 |
| 7 | **每 46 秒周期性断连重连**（24h 1902 次） | `setDesiredConnectionLatency` 每次调用都会真的发起一次 LE 连接参数更新，这批样机固件从不接受；原实现每秒发一次 → 栈每秒重试一次被拒的参数更新，最终拖断链路（45 次 ≈ 46s） | `Engine.swift` `linkHintInterval` 1.0s → 15.0s；`等待遥控器重连` 日志降噪；helper 拉起改指数退避 + 熔断 |
| 附 | Xcode 27 编译报 `StateMacro could not be found` | SwiftUI 宏插件被移到 platform 目录 | `build.sh` 自动探测并补 `-plugin-path` |

## 实测结果

- 语音包速率 **62.4–62.9 包/秒**（理论值 62.5）；零包率从 **40% 降到 0%**；自动重开麦 0 次。
- 空闲 7 分钟后首按（深度休眠冷启动）**5/5 正常**，包括 21 包 / 0.33 秒的极短按压。
- `kill -9` 主进程后，launchd **10 秒内自动拉起**；重启后 `AX=true IM=true tap=true`、语音握手完成、**零密码弹窗**。
- 方向键解码恢复，事件流可稳定看到 `[方向 上] → ↑`、`[返回] → Delete`。
- **休眠/唤醒自动恢复**：合盖休眠 30min 后开盖，**5s 内 helper 自动重建**，14 键 + 语音即时响应，全程无需人工干预。

## 安装与自动化

```bash
# 1. 按上游文档完成 App / PacketLogger / 虚拟麦克风安装
./build.sh                       # Apple Silicon + Xcode 27+
# 2. 替换 /Applications/Google Remote Voice.app（保持证书签名）
# 3. 一次性配置免密 + 自启（只弹这一次密码）
sudo bash install-autostart.sh
```

脚本做三件事：

1. 把采集助手复制到 **root 私有**路径 `/usr/local/libexec/grv-capture`（不可放在 `/Applications`，admin 组可写会构成提权面）。
2. 写 `/etc/sudoers.d/grv-capture`，仅对这一个二进制开 `NOPASSWD`，并用 `visudo -cf` 校验；落标记文件 `/usr/local/etc/grv-nopasswd`。
3. 安装 `~/Library/LaunchAgents/com.zolo1978.googleremotevoice.agent.plist`：`RunAtLoad` + `KeepAlive{SuccessfulExit=false}` + `ThrottleInterval=10`。

App 侧检测标记存在即走 `/usr/bin/sudo -n <helper>`（不经过 shell），否则回退原来的管理员授权弹窗。

> 为什么不做成 root daemon：采集助手是**会话级**设计——开启时改蓝牙诊断配置、退出时恢复。常驻会长期占用 HID 独占并持续写诊断日志，属于用新问题换旧问题。

## 排障

```bash
bash scripts/grv-doctor          # 6 类检查
bash scripts/grv-doctor --fix    # 清理多余实例 + 禁用备份副本
bash scripts/grv-doctor --restart
```

常见判定：

- 日志出现 `state 3` → 蓝牙未授权；在「隐私与安全性 → 蓝牙」删旧条目后重新 `+` 添加。
- `IM=false` → 「输入监控」未授权；日志里「需辅助功能授权」是**错误文案**，实际查的是 `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)`。
- `AX=true IM=true` 但按键无反应 → 先 `pgrep -f GoogleRemoteVoice` 数实例，再看备份目录有没有 `.app` 残留。
- 签名必须用 **Apple Development 证书**：证书签名按 `TeamID` 匹配 TCC，改代码重编译 CDHash 变化也不会掉权限；ad-hoc 签名按 cdhash 匹配，重编译即失效。

## 卸载本机自动化

```bash
sudo rm -f /etc/sudoers.d/grv-capture /usr/local/libexec/grv-capture /usr/local/etc/grv-nopasswd
launchctl bootout "gui/$(id -u)/com.zolo1978.googleremotevoice.agent" 2>/dev/null
rm -f ~/Library/LaunchAgents/com.zolo1978.googleremotevoice.agent.plist
```

## 边界与致谢

- 仅验证 Apple Silicon + macOS 14+；Intel 未验证。
- PacketLogger 受 Apple 许可约束，须自行从 Additional Tools for Xcode 获取，本仓库不分发。
- 虚拟麦克风驱动、协议实现、图标与文档版权归各自上游作者，详见 `LICENSE`、`THIRD_PARTY_NOTICES.md`、`LICENSES/`。
- 感谢 `zolo1978/google-remote-voice-mac` 原始实现，以及 `x402spark-jpg/google-remote-voice-mac-enhanced` 的第二批次布局与 root seize 方案。
