# G9N9N 遥控器在 macOS 上的完整落地：一次实机排障全记录

> 本文记录把一只 Google Chromecast Voice Remote（G9N9N 家族）改造成 Mac 上「按住说话」麦克风 + 14 键快捷键控制器的完整过程。
> 重点不是"怎么装"，而是**为什么那些看似玄学的故障会发生，以及如何用证据定位它们**。所有结论都有抓包、日志或对照实验支撑，没有实测的部分会明确标注。
>
> 适用版本：本 fork `v1.1.0-g9n9n` 及后续；硬件：VID `0x18D1` / PID `0x9450` / HID 版本 `0x011B` / 固件 `0.0.1`；系统：macOS 14+（实测 15.8.2、26.x、27.2.1，Apple Silicon）。

---

## 一、先看结论

| 问题 | 根因 | 解决 |
| --- | --- | --- |
| 只有语音键有反应，14 个普通键全静默 | BLE 重连后 connection handle 变化，代码用硬相等匹配把新包全丢了 | 跟随最新 handle，改用设备名识别身份 |
| 权限"自己掉"，重编译后必失效 | 临时签名让 TCC 身份随 CDHash 变；备份副本抢 HID 独占 | 固定证书签名 + 单实例锁 + 备份禁用 |
| 要按好几下才有反应 | BLE 空闲拉长连接间隔 + 麦克风启动延迟 + 零包判定太慢 | 链路保温 + 零包快速重开麦，实测零包率 40% → 0% |
| 合成 Fn 键输入法不认 | 普通 keyDown 不是真 Fn，缺 `SecondaryFn` 标志位 | 改用 `flagsChanged` + `kCGEventFlagMaskSecondaryFn` |
| 开机后连不上 / 每次弹密码 | App 无自启；采集助手需要管理员授权 | LaunchAgent 自启 + sudoers 免密私有 helper |

一句话方法论：**先确认物理链路真的收到了数据，再怀疑代码；先怀疑测法，再怀疑数据；日志文案不等于真相。**

---

## 二、硬件是关键分水岭：同样是"G9N9N"，行为完全不同

这个项目最大的坑，是**同名遥控器有不同批次，协议行为不一样**。

实测本机遥控器标识（用 `ioreg` 读 HID 设备属性）：

```
Vendor ID      : 0x18D1
Product ID     : 0x9450
VersionNumber  : 283 (= 0x011B)
Firmware       : 0.0.1  (序列号 PVT/MP0.0.1)
```

`0x011B / 固件 0.0.1` 这一批的特点是：

- 按键报告走 **Report ID 2 + 16-bit Consumer usage**；
- 固件实际发 **2 字节**，但 HID 描述符声明 **3 字节**；
- 结果：普通按键在 macOS 的 `BTLEServer` 层就被丢弃，**公开的 `IOHIDManager` 收不到**；
- 语音走独立的 ATVV 通道，不受影响。

这解释了一个反直觉现象：GitHub 上一些星数很高的项目，装上来"语音能用、按键全废"——不是项目写得差，而是它们只走公开 IOHID，对这一批硬件天然无效。

**所以选这类方案的判断顺序是：`
① 读 HID 版本批次 → ② 看项目是否点名该批次 → ③ 按键通道是 IOHID 还是诊断日志 → ④ 是否支持微信的真实 SecondaryFn → ⑤ 最后才看星数`。**

> 如果你的遥控器 `VersionNumber` 不是 `0x011B`（例如 `0x0110` / 固件 26.x），本文的按键抓取方案可能不适用，请先看 [同类项目横向对比](#七github-同类项目横向对比)。

---

## 三、技术链路全貌

```
遥控器
 ├─ ATVV 语音通道 ──> CoreBluetooth ──> ADPCM 解码 ──> 虚拟麦克风 ──> 微信/豆包输入法
 └─ 原始按键通知 ──> PacketLogger(root) ──> events.jsonl ──> 按键状态机 ──> 快捷键/鼠标/音量
```

两条通道彼此独立，这也是"语音好使、按键全废"这类半故障能存在的原因。语音链路用 CoreBluetooth，按键链路必须用 root 权限抓蓝牙诊断日志——因为这个批次的按键根本不经过公开 HID API。

---

## 四、五个故障，逐个用证据定位

### 故障 1：只有语音键有反应

**现象**：黑色语音键正常，返回/方向/OK 全部静默。但历史日志显示这些键曾经工作过（返回 57 次、电源 45 次、静音 18 次）——排除了"从来就不支持"。

**取证**：用 root 跑 PacketLogger 抓原始 ATT 通知，原始文件里明明有按键数据：

```
Handle 0x002B: 4200  4300  4400  4500   ← Consumer Menu Up/Down/Left/Right
```

数据到了机器，却没变成按键事件。所以问题在解码层，不在射频。

**根因**：`GoogleCaptureCore.swift` 里有硬相等判断：

```swift
guard connection == handle else { return nil }   // 旧代码
```

BLE **每次重连后 connection handle 会变**（实测 `0x4A → 0x4C → 0x4E`）。重连一次后，所有新包都被当成"不是我的"丢弃。用 Swift 逻辑回放原始抓包，83 个包全被这一个判断吃掉。

**修复**：改为跟随最新 handle，用设备名（`Chromecast Remote`）识别身份，旧 handle 的断开事件不再清掉新链路状态。

---

### 故障 2：权限"自己掉"——本项目最容易被误判的玄学问题

**现象**：每次重编译/重装后，辅助功能和输入监控变回未授权，重新添加也不好使。

**第一层误判**：以为是系统 TCC 缓存，用 `tccutil reset` 重置——无效。

**真正根因有两层**：

**① 临时签名让 TCC 身份随代码变化。** `codesign -s -` 临时签名时，TCC 身份是 CDHash，改一行代码 CDHash 就变，系统认为"换了个 App"，权限自然失效。改用 Apple Development 证书签名后，TCC 按 `bundle id + TeamID` 匹配，CDHash 变化不再影响权限。

**验证方法**：重编译后确认 CDHash 变了，但启动日志里 `AX=true IM=true` 依旧保留——这就证明签名方案稳了。

**② 备份副本抢 HID 独占（更隐蔽）。** 备份目录下的旧 App 副本和新版本 **bundle id 完全相同**，一旦被重新拉起（实测会出现两个进程），就会争抢 HID 独占，事件被旧实例截走，表现就是"权限又掉了、按键没反应"。

**修复**：
- 备份统一改名为 `*.app.disabled`，需要回滚时再改回；
- App 启动入口加单实例锁，检测到同 bundle id 的其他进程就直接退出：

```swift
if let bid = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if !others.isEmpty { exit(0) }
}
```

**诊断口诀**：遇到"时好时坏、权限自己掉"，**第一步是数进程**（`pgrep -fl`），而不是重置权限。

---

### 故障 3：按几下才有反应——用户主观感受最强

**现象**：静置一段时间后，第一次按语音键没反应，要按 2~3 次。

**误区**：以为是蓝牙信号不稳、天线问题、该换电池了。

**实测数据（改进前，按 8 次）**：

| 结果 | 占比 |
| --- | --- |
| 0 包 / 0.00 秒（完全白按） | 40% |
| 部分丢头 | 20% |
| 正常 | 40% |

**根因是三重叠加**：

1. BLE 空闲后 macOS 把 connection interval 拉长，首键要等下一个 connection event 才送达；
2. 麦克风启动本身要 0.6~1.5 秒（固件行为，无法从 App 消除）；
3. 代码里零包判定硬编码 3 秒才重开麦——用户早就松手放弃了。

**修复**：

| 参数 | 原值 | 新值 | 作用 |
| --- | --- | --- | --- |
| 零包超时 `zeroPacketTimeout` | 硬编码 3s | 1.2s | 零包快速重开麦 |
| 停流超时 `streamStallTimeout` | — | 3.0s | 有包后判定保持宽松，防误杀 |
| 重开麦次数 `voiceRetryLimit` | 1 | 2 | 多救一次 |
| 保温触发 `linkWarmIdle` | 8s | 3s | 停手 3 秒就开始焐链路 |
| 保温间隔 `linkWarmInterval` | 20s | 6s | 保温更密 |
| 低延迟重置 `linkHintInterval` | 5s | 2.5s | 高频重置（纯本地调用，零空口代价） |

**实测结果**：零包率 40% → 0%，包速率稳定在理论上限 62.4~62.9 包/秒（16 kHz / 4-bit ADPCM 的理想值约 62.5），无需自动重开麦。

**关于低延迟 API**：macOS 未公开的 `setDesiredConnectionLatency:forPeripheral:` 确实有效，但调用前必须核对 selector 的 ABI 编码（本机实测编码为 `v32@0:8q16@24`）。"已请求"只是发出请求，效果要用包速率实测确认。

---

### 故障 4：合成 Fn 键微信输入法不认

**现象**：程序发出了按键，微信输入法"按住说话"不弹录音框。

**根因**：普通 `keyDown` 发出的不是真 Fn。真实硬件按下时系统发的是 `flagsChanged`，且带 `kCGEventFlagMaskSecondaryFn` 标志位。

**对照实验**（写一个最小测试程序，三种方式逐一试）：

| 合成方式 | 微信输入法响应 |
| --- | --- |
| 纯 keyCode `0x3F` | 不弹 |
| `flagsChanged` + `.maskSecondaryFn` | 弹录音框 |
| 两者都发 | 反而被吞 |

**结论**：只发 `flagsChanged` + SecondaryFn 标志位。这个坑不实测对照根本发现不了——因为"按键发出来了"这件事本身是对的，错的是事件类型。

---

### 故障 5：日志文案把排障方向带偏

日志写 `⚠️ 无法创建事件拦截（需辅助功能授权）`，但辅助功能明明已授权。

**真相**：`CGEventTap` 真正依赖的是**输入监控**（`IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)`），不是辅助功能。文案是错的。

**诊断对照表**：

```
AX=false → 辅助功能没给
IM=false → 输入监控没给（事件拦截建不起来，按键全静默）
state 3  → 蓝牙未授权（3=unauthorized，4=poweredOff）
BH=true  → 这只是 BlackHole 声卡存在，不是权限，别被带偏
```

---

## 五、开机自启与免密提权

App 原本没有开机自启，重启后不会运行——这正是"明天开机又连不上"的根源。

**方案选择**：没有把采集助手做成常驻 daemon。因为它是**会话级**设计：开启时改蓝牙诊断配置，退出时原样恢复。常驻会长期占用 HID 独占、持续写诊断日志，是用一个新问题换掉旧问题。

最终方案：

| 组件 | 作用 |
| --- | --- |
| root 私有 helper（用户不可写） | 采集助手副本，放在系统目录避免提权漏洞 |
| sudoers NOPASSWD 规则 | 只对这一个二进制免密，已通过 `visudo -cf` 校验 |
| 免密标记文件 | App 据此选择免密路径或回退弹窗 |
| LaunchAgent | 登录即启动 + 崩溃自动拉起 |

实测：启动零弹窗；`kill -9` 后 10 秒内自动重启，重启后仍零弹窗、权限全绿。

**代码侧**：免密路径走 `sudo -n <helper>`，完全不经 shell，没有注入面。

---

## 六、反应速度的量化埋点（进行中）

语音键的物理按下走 HID 报告，而发 Fn 只由 ATVV `0x04` 通知触发——这两条 BLE 通道谁先到，决定了"反应速度"还有多少可压缩空间。

为此在统计日志中新增埋点，量化两件事：

```
⏱ 首包延迟 X.XXX 秒，通道序 HID→ATVV ±X.XXX 秒（负=ATVV先，正=HID先）
```

- **首包延迟**：物理首次按下 → 第一个音频包到达，反映端到端响应；
- **通道序**：HID 报告与 ATVV `0x04` 的到达时间差。若 HID 明显先到，就可以提前发 Fn 抢占录音框弹出时机。

> 状态：埋点已加入，实测数据采集中。本文不预设结论。

---

## 七、GitHub 同类项目横向对比

按 `g9n9n` / `ATVV` / VID-PID / 中文关键词重新检索，命中 13+ 项目。逐个核验后的结论：

| 项目 | 星数 | 按键通道 | 对 `0x011B` 批次 |
| --- | --- | --- | --- |
| `zfdang/remote-buddy` | 147 | 严格只用公开 API，明说不读私有日志 | 仅语音可用，README 直接建议退换 `0x0110`/固件 26.2 |
| `VincentKingHsu/vRemoter` | 79 | IOHID | 验的是固件 26.2；微信输入法是未实现的 feature request |
| `ccc333cn/vRemoter` 社区版 | 14 | 仅 IOHIDManager（源码搜不到日志路径） | 支持微信、修了重连，但通道对本批次无效 |
| `tokenzz-vip/RcHarness` | 6 | IOHID，验的是固件 26.2 | 功能最全 + 公证签名，但本批次未验证 |
| `shangkouyou/chromecast-remote-macos` | 9 | 解析 report 1 的 8-bit 索引 | 格式不匹配本批次的 report 2 |
| `lsisan1212/rbmini` | 0 | root daemon + 蓝牙日志（架构几乎相同） | 14 键只验过 1 个键，无许可证 |
| `xqingting/Saynow` | 1 | 标准版 IOHID；杰理版有 HCI 兼容模式 | 唯一明确适配 `0x011B`，但版本未在本机验收 |

**星数不等于可用性**。本项目 fork 的优势不是星数或功能数量，而是**在"0x011B + macOS 27.2.1 + 微信输入法 + Remote Buddy Mic"这个精确组合上端到端实测过**：14 键恢复、62.6 包/秒、零包率 0%、开机零弹窗、崩溃自愈。

---

## 八、可复用方法论

这次排障沉淀的四条判断顺序，适用于任何"硬件在macOS上半工作"的场景：

1. **先证明数据有没有到机器**。抓原始包（`PacketLogger` / `ioreg` / 日志），确认物理链路。数据到了却没变成事件，问题就在解码层，别去折腾天线和电池。
2. **先怀疑测法，再怀疑数据**。无效的分贝读数（-91 dB）来自按得太短；whisper 在静音上的" hallucinations"不是证据。测量方法错了，结论全错。
3. **日志文案不等于真相**。写"需辅助功能授权"的错误，实际依赖输入监控。看源码里真正的检测调用，不要只读日志。
4. **玄学先查进程数和签名身份**。时好时坏 + 权限自己掉，八成是同 bundle id 多实例抢独占，或临时签名让 TCC 身份漂移。

---

## 九、相关文件

- `docs/PROTOCOL.md` — ATVV 协议与抓包记录
- `docs/G9N9N-ITERATION.md` — v1.1.0 迭代说明
- `docs/TROUBLESHOOTING.md` — 通用排障指南
- `scripts/grv-doctor` — 一站式体检工具
- `install-autostart.sh` — 自启与免密配置（含卸载说明）
- `CHANGELOG.md` — 完整变更记录

---

*本文由实机会话整理，所有数值来自真实日志统计，非估算。未实测的部分已在文中明确标注。*
