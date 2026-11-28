# Changelog

## 1.4.0-g9n9n — 2026-11-29（tomyiyi fork）

**修掉「每 46 秒断连重连」的自伤**：把 `linkHintInterval` 从 1.0s 提到 15.0s。

- **根因**：bluetoothd 日志显示每次 `setDesiredConnectionLatency` 都会真实发起一次 LE 连接参数更新（`min10/max30/latency0/timeout2000`），而这批样机固件从不接受 → 原实现每秒发一次 hint，等于让栈每秒重试一次被拒的参数更新，最终把链路拖断。
- **实测对比**（同一台机器、同一遥控器）：
  - 旧版：49.5h 内 2686 次重连，间隔恒为 46s，24h 1902 次；语音零包率 19%（42/213），自动重开麦 41 次全部无效。
  - 新版：部署后 **14 分钟 0 次重连**（旧逻辑应断约 18 次），期间 **86 次参数更新尝试**均未拖垮链路；按键 16 次、语音 15 次全部正常，**零包率 0%**；首包 P50 仍为 0.331s（未回退）。
- `Engine.googleTick()` helper 拉起改**指数退避 + 熔断**（5→10→20→40→60s 封顶，连续 6 轮失败停手并提示），避免 helper 崩溃时每 5s fork 一个 root 进程。
- 「等待遥控器重连」日志降噪：前 3 次 + 每 10 次各记一条（原先逐条落盘会到 3MB/2 天）。
- `scripts/grv-doctor` 6 项 → **10 项**：新增证书有效期倒计时、蓝牙掉线抖动、全量零包率、日志体积与 `/tmp` 明文捕获、sudoers 作用域校验、遥控器电量读数；合并重复的"本会话/全量"语音统计并重新编号；`--fix` 增加日志轮转与原始捕获清理。
- 电量读数定性：bluetoothd 恒定上报 `Battery -88%`，核算为固件按 0–255 刻度上报、被 HID 的 0–100 百分比语义按有符号解析（0xA8=168 → −88）。非电池故障，第 9 项标黄并给出"按行为判断换电池"的替代判据。
- 新增 `scripts/grv-uninstall.sh`：完整卸载/回滚（默认 dry-run，`--yes` 才执行，含 sudoers 备份与收尾自检）。

## 1.3.0-g9n9n — 2026-11-26（tomyiyi fork）

**全自动睡眠/唤醒恢复**：休眠唤醒后 root helper (grv-capture) 挂掉、需手动点"开始接收"的问题彻底解决。

- `Engine.googleTick()` 新增 helper 存活检查（每 5s）：检测免密通道就绪且 `pgrep grv-capture` 无进程时，直接 `sudo -n /usr/local/libexec/grv-capture` 无感拉起，复用既有 NOPASSWD sudoers 规则（Option B：无新权限、零弹窗、无需 LaunchAgent 改动）。
- 关机/重启/休眠三场景均可自动恢复：开机 LaunchAgent 拉起主 App → `googleTick` 5s 内探测并拉起 helper → 按键/语音即时可用，全程无需人工干预。
- 实测：合盖休眠 30min 后开盖，5s 内 helper 自动重建，14 键 + 语音即时响应。

## 1.2.1-g9n9n — 2026-11-26（tomyiyi fork）

反应速度专题**结案版**：用实测数据确认已到物理下限，并把埋点改成如实呈现，停止无效调参。

- 修复 v1.2.0 埋点的误导输出：`0x08` 与 HID 语音报告在本批次从未出现，原 `-1.000 / +0.000` 是哨兵值却被读成时间。v1.2.1 改为文字标注（"仅ATVV单通道（无HID报告）" / "无0x08请求（固件直接推流）"）。
- **实测结论**：连续 12 次首包延迟 0.328~0.390s（中位 0.358s），包速率 62.3~63.7/s，零包 0 次；通道序恒 0、握手段与麦克风段事件均不存在 → 该批次为 **ATVV 单通道固件**（`0x04` 后直接推流），0.358s 全部是遥控器麦克风物理启动 + BLE 唤醒，App 侧无可压缩等待。
- 公开报告 `docs/G9N9N-FIELD-REPORT.md`：§六 从"进行中/不预设结论"改为实测结案；§二 新增「固件能不能升级」——三条路径（Google 官方 / 杰理 RCSP OTA / 拆机烧录）全部不适用，且出厂报告格式无法通过升级改变，明确不建议刷机。
- 功能与权限无变动；TeamID 不变，重签后 AX/IM/tap 全绿、开机零弹窗。

## 1.2.0-g9n9n — 2026-11-26（tomyiyi fork）

- 反应速度埋点：语音松开时输出「首包延迟」与「HID→ATVV 通道时序」，量化端到端响应与两条 BLE 通道的到达先后（`⏱` 日志行）。
- 链路保温调优：低延迟偏好重置间隔 2.5s → 1.0s（纯本地调用零空口代价）；保温触发 3s → 2s、间隔 6s → 4s。
- 新增面向公众的完整技术报告 [docs/G9N9N-FIELD-REPORT.md](docs/G9N9N-FIELD-REPORT.md)：硬件批次分水岭、五个故障的抓包取证与根因、GitHub 同类项目横向对比、可复用方法论。README 已接入导航。

## 1.1.0-g9n9n — 2026-11-26（tomyiyi fork）

基于上游 `x402spark-jpg/google-remote-voice-mac-enhanced` v1.0.2 的实机迭代，面向 **G9N9N / Chromecast Voice Remote（VID 0x18D1 / PID 0x9450 / 固件 0.0.1）** + 微信输入法「按住说话」。完整说明见 [docs/G9N9N-ITERATION.md](docs/G9N9N-ITERATION.md)。

- 修复 BLE 重连后连接句柄变化（`0x4A → 0x4C → 0x4E`）导致普通按键被全部静默丢弃的问题：设备身份改由设备名锁定并跟随最新句柄，旧句柄的断开事件不再清掉新链路。现象是「只有语音键有用」。
- 修复 Fn 合成键不被微信输入法识别：改用带 `kCGEventFlagMaskSecondaryFn` 的 `flagsChanged` 事件。
- 呼叫速度：零包判定 3s → 1.2s（停流判定保留 3s），零包最多自动重开麦 2 次；空闲 3s 后每 6s 发一次 ATVV 能力请求保温，2.5s 重置低延迟偏好。实测零包率 40% → 0%，包速率 62.4–62.9/s。
- 修复权限「自己掉」：根因是备份副本被重新拉起争抢 HID 独占。加单实例锁，重复实例直接退出。
- 开机自启 + 免密提权：`install-autostart.sh` 安装 root 私有 helper、仅对该二进制生效的 sudoers NOPASSWD 规则与 LaunchAgent（`RunAtLoad` + `KeepAlive{SuccessfulExit=false}`）。实测零弹窗启动、`kill -9` 后 10s 自愈。保留采集助手的会话级语义，未改 daemon 常驻。
- 新增 `scripts/grv-doctor`：签名/实例/备份/权限/采集/免密/自启/语音质量一站式体检，`--fix` 与 `--restart`。
- `build.sh` 兼容 Xcode 27 的 SwiftUI 宏插件新路径（自动补 `-plugin-path`）。

## 1.0.2 — 2026-11-23

### Enhanced（本仓库增强）

- 修复「语音键正常、普通按键只登记不执行」的复发：遥控器频繁断连触发连接刷新时，助手只重启 PacketLogger 并发送 disconnected，应用端随即清除独占标记，但 HID 独占从未释放、也没有新的 seized 事件补报，导致映射被永久暂停。现在刷新成功与重新绑定（connected）时，只要仍持有独占就重报 seized；应用端无需改动即可恢复。
- 注册 HID 设备移除回调：断开的旧实例及时关闭并移出独占列表，修复 seized 计数随重连次数无限增长（实测 80 分钟 13→16）。
- 排查记录见 docs/reconnect-button-capture.md。

## 1.0.1 — 2026-11-23

### Enhanced（本仓库增强）

- 默认按键更新（googleDefaultsVersion 2）：电源 F12→**Tab**、YouTube F9→**⌘C**、Netflix F10→**⌘V**、输入源 Tab→**⌘A**（来自实测自定义布局）。旧配置自动迁移：仅升级仍等于 v1 旧默认的键，用户自定义/已清除的映射一律保留，迁移前备份 `config.json.before-google-defaults-v2.json`。
- 文档更新：PacketLogger 取 **Additional Tools for Xcode 27.2 正式版**（Apple 官方签名）实测安装验证；README/ALLINONE 默认按键表同步。
- 新增迁移单元测试（旧默认升级、自定义保留、清除键不复活）。

## Unreleased

### Enhanced（本仓库增强）

- 输出设备可配置：`Config.outputDeviceName`（默认 Remote Buddy Mic）替换四处硬编码设备查找（含 2 秒 watchdog），语音可灌入豆包能识别的 USB-transport 回环设备，无需安装 BlackHole 或重启。
- `postKey` 改为真实按下左修饰键 keyDown/keyUp 序列（含纯修饰键组合如左⌘+左⇧），修复豆包等输入法「按住说话」组合键不触发（仅给主键挂 flags 无效）。
- 一体安装包 `Packaging/build-pkg.sh`：打包 App + 捆绑 `RemoteBuddyMic.driver`（GPL-3.0-only，附许可证/修改声明/对应源码信息）+ postinstall 重启 CoreAudio；安装向导引导 PacketLogger 下载与权限授权。
- 实测打通 `0x011B`/固件 0.0.1 批次在 macOS 26.5.1 的语音 + 14 键全链路（root 独占成功、14/14 按键捕获、豆包出字）。
- 新增 `docs/ALLINONE.md`、`docs/DOUBAO.md`。

### 上游

- 支持第二批次遥控器（固件 0.0.1）的按键报告布局：输入特征 `0x002B`、16 位小端 Consumer usage；解码按 handle 区分两种已验证布局，保留 `0x0046` 旧布局与全部旧测试。
- macOS 26+ 普通应用独占 HID 被系统拒绝（kIOReturnNotPermitted，实测 26.6）：独占改由 root 采集助手在接收会话内执行，经 seized/seize-failed 事件同步；停止/崩溃自动解除，BLE 重连自动补独占。修复"按键只登记不执行、只有语音键可用"。
- connected 事件不再清除独占状态：独占由助手持有并跨连接绑定持续有效，仅 disconnected/stopped/error 清除。
- 新增 30 项第二布局单元检查（合计 96/96 通过），完整排查记录见 docs/new-batch-remote-and-macos26.md。

- 移除普通按键接收会话的 12 小时强制停止限制；保持接收直至手动停止、退出或发生需要停止恢复的异常。

- 长按实测95.07秒、4726包、19次保活、一次Handy结果；结束伴随蓝牙断开，明确不保证固定时长。

- 长按语音按实际会话ID每5秒发送ATVV保活；松开/断线/退出取消，增加音频断流保护。
- 默认在应用启动且设备、权限和工具就绪后自动开启普通按键接收；取消/手动停止后本次不重复自动请求。
- 开始语音及保活时重新申请低延迟，避免闲置后连接退慢。

- 新增麦克风固定音量滑杆（0–24dB），自动保存；推荐18dB，比初次修复提高约6dB。

- 为目标 Google 遥控器请求低延迟连接；本地对照从约32恢复到49.92包/秒，退出释放请求，加入运行时ABI检查。
- 蓝牙通知在回调当下复制/消费数据，避免延迟读取可变 characteristic.value。
- 取消24倍AGC、噪声门和提升EQ，使用固定增益、高通与只衰减限幅；音频核心可独立测试。

- YouTube / Netflix 支持选择应用、网址或录制快捷键，增加测试按钮。
- 打开动作只响应按下，配置兼容旧版本。

## 0.1.0 — 2026-10-31

- 从 MIT mi-remote-mapper 扩展为 Google Chromecast Voice Remote 专版，保留历史与归属。
- Google ATVV 写入属性、连续流、ADPCM nibble 顺序与控制同步适配。
- 按需 Apple PacketLogger 接收，支持 IOHID 不转交的单字节报告。
- 14 个普通实体键配置与检测计数，独立语音键，扩展索引折叠展示。
- 键盘、鼠标、滚轮与媒体动作；返回默认 Backspace。
- 多键差分、重复去重、缺失松开保护、原生输入独占和恢复。
- 管理员工具私有验签快照、设置备份恢复、父进程存活检测与异常恢复记录。
- 独立应用身份、配置及日志路径；公开仓库不含本机配置、抓包、录音、签名身份或 Apple 工具。
- 无特权测试与 macOS CI；管理员及硬件检查另行执行。
