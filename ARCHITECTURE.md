# FaceRotate Architecture & Developer Guide

本文档面向后续开发者与 AI 助手，用于快速定位代码、排查 Hook 冲突、理解跨进程边界与真机排障入口。

---

## 1. 进程与产物边界

打包为一个 `.deb`，按进程职责拆分为一个 SpringBoard dylib 与一个 PreferenceBundle：

| 产物 | Filter / 加载目标 | 职责 |
| --- | --- | --- |
| `FaceRotate.dylib` | `Bundles: com.apple.springboard` | 拦截方向仲裁（iOS 16+ TraitsArbiter / iOS 15 传统路径）、按需触发 TrueDepth 红外人脸 roll 采样、防抖与滞回映射、黑名单与仅横屏场景自动让路、Darwin 遥测广播、按需诊断快照、静默检查更新 |
| `FaceRotatePrefs.bundle` | `com.apple.Preferences`（PreferenceLoader） | 设置页 UI、实时运行状态与最近采样展示、灵敏度与防抖调优、App 黑名单管理、三语切换（中/英/俄） |

---

## 2. 目录地图与模块职责

```text
facerotate/
├── Makefile                        # Theos 构建配置（支持 roothide / rootless，含 -Isrc/* 搜索路径）
├── control                         # Debian 包元数据（before-package 自动派生 .roothide / .rootless 包名）
├── diag.sh                         # 真机诊断与控制脚本（运行快照、--probe 主动探测、远程开关 debugLog、拉取日志）
├── FaceRotate.plist                # SpringBoard Filter
├── ARCHITECTURE.md                 # 本文件（架构地图、Hook 清单与开发约束）
├── README.md                       # 面向用户的双语说明与截图
├── docs/                           # README 截图
├── layout/                         # PreferenceBundle Info.plist/图标与 PreferenceLoader 入口
└── src/
    ├── Shared/                     # 跨进程共享协议
    │   └── FRCommon.h              # 域名、Darwin 通知名、状态位掩码、偏好键/范围/默认值、64-bit 采样编解码、版本号比较
    ├── SpringBoard/                # SpringBoard 注入侧
    │   ├── Tweak.xm                # 薄胶水：TraitsArbiterPath / LegacyOrientationPath Logos Hook 与 %ctor/%dtor
    │   ├── FROrientationArbiter.{h,m} # 仲裁编排器：TRAArbiter/Legacy 登记、防抖人脸轮询、方向驱动与过渡期延迟
    │   ├── FRFaceSensor.{h,m}      # AttentionAwareness 私有接口封装、串行轮询队列、XPC 异常恢复、roll -> 设备方向映射
    │   ├── FRSBContext.{h,m}       # 配置加载与热重载、系统状态查询、仅横屏场景检测、Darwin 遥测、统一日志与按需诊断快照、trustcache 注册
    │   └── FRUpdateCheck.{h,m}     # 后台静默检查更新与匿名版本上报（写入 uc.latest 供设置页展示）
    └── Prefs/                      # PreferenceLoader 设置页侧
        ├── FaceRotatePrefs.m       # 主设置页控制器（状态卡片、参数滑块、重置与关于/更新入口）
        ├── FRPrefsSupport.{h,m}    # CFPreferences 读写、PSSpecifier 辅助、遥测文案格式化、跳转系统设置
        ├── FRLoc.{h,m}             # 中/英/俄本地化与语言切换（单一解析状态，避免多 TU 重复）
        └── FRAppListController.{h,m} # 黑名单 App 选择与搜索控制器
```

---

## 3. Hook 清单（冲突排查表）

### `FaceRotate.dylib` → `com.apple.springboard`

启动时根据运行时类存在性二选一激活（互斥）：

| Hook 组（源文件 `Tweak.xm`） | 生效版本 | 目标 ObjC 类 | Hook 方法 | 方式 |
| --- | --- | --- | --- | --- |
| `TraitsArbiterPath` | iOS 16+ | `TRAArbiter` | `-setNeedsUpdateArbitrationWithContext:`, `-_setNeedsUpdateArbitrationWithReason:animated:` | Logos `%hook` |
| `TraitsArbiterPath` | iOS 16+ | `SBTraitsSceneParticipantDelegate` | `-updatePreferencesForParticipant:updater:` | Logos `%hook` |
| `TraitsArbiterPath` | iOS 16+ | `SBTraitsInputsOrientationLockValidator` | `-validateInputs:withContext:` | Logos `%hook` |
| `LegacyOrientationPath` | iOS 15 | `SBDeviceOrientationUpdateManager` | `-_enqueueOrientationUpdateToDeviceOrientation:` | Logos `%hook` |

---

## 4. 快速定位表（改什么去哪找）

| 修改场景 | 直接打开的文件 |
| --- | --- |
| 偏好键、参数范围/默认值、Darwin 通道名、位掩码、64-bit 采样格式 | `src/Shared/FRCommon.h` |
| iOS 16+ / iOS 15 方向仲裁 Hook 入口与 Darwin 通知注册 | `src/SpringBoard/Tweak.xm` |
| 防抖窗口、方向覆盖状态机、强制重算驱动与过渡期延迟 | `src/SpringBoard/FROrientationArbiter.m` |
| TrueDepth 单次轮询、AttentionAwareness XPC 恢复、roll 角度滞回映射 | `src/SpringBoard/FRFaceSensor.m` |
| 锁屏/竖排锁定/黑名单/仅横屏场景判定、偏好热重载、遥测与诊断快照 | `src/SpringBoard/FRSBContext.m` |
| 静默更新检查、遥测签名与状态持久化 | `src/SpringBoard/FRUpdateCheck.m` |
| 设置页分组、状态展示、滑块调优、重置默认值 | `src/Prefs/FaceRotatePrefs.m` |
| 偏好持久化封装、遥测文案格式化、跳转系统「面容 ID 与注视」 | `src/Prefs/FRPrefsSupport.m` |
| 三语词条（zh/en/ru）与语言切换 | `src/Prefs/FRLoc.m` |
| App 黑名单列表、搜索与筛选 | `src/Prefs/FRAppListController.m` |
| 真机状态诊断、注视感知探测与日志控制 | `diag.sh`、`src/SpringBoard/FRSBContext.m` |

---

## 5. 数据、线程与 Hook 防坑边界

1. **ObjC++ / ObjC 符号边界**：`src/SpringBoard/Tweak.xm` 为 Objective-C++（`.xm`），其余实现文件为 Objective-C（`.m`）。凡被 `Tweak.xm` 引入且暴露 C 函数的头文件（`FRSBContext.h`、`FRFaceSensor.h`、`FROrientationArbiter.h`、`FRUpdateCheck.h`）**必须**使用 `#ifdef __cplusplus extern "C" { #endif` 包裹，否则链接时报未定义符号。
2. **双系统路径隔离**：`Tweak.xm` 同时维护 iOS 16+ `TraitsArbiterPath` 与 iOS 15 `LegacyOrientationPath`，启动时按运行时类存在性二选一激活；修改方向仲裁或触发逻辑时需确认两条路径语义一致。
3. **零常驻轮询与串行传感器队列**：`FRFaceSensor` 仅在重力方向变化且未命中绕过条件（锁屏、竖排锁定、黑名单、仅横屏场景）时按需单次采样，所有 `AWAttentionAwarenessClient` 生命周期与 XPC 恢复必须在 `gPollQueue` 上串行执行。
4. **仅横屏应用自动让路**：`FRSBContext` 缓存前台场景支持的旋转掩码；仅支持横屏的 App（如横屏游戏/全屏播放器）会自动让路给原生重力旋转，无需强迫用户手加黑名单。
5. **跨进程状态零磁盘 I/O**：SpringBoard -> Preferences 的实时状态与最近一次采样通过 Darwin `notify_set_state` 传递两个 64-bit 整数（`FR_NOTE_RUNTIME_STATE`、`FR_NOTE_LAST_SAMPLE`），禁止改成高频写 plist。
6. **更新检查线程安全与固定盐值**：`FRUpdateCheck` 中 `NSURLSession` 回调必须切回 `UCQueue()` 再读写 `gUCInFlight` 与状态；`UC_SALT` 为应用级固定盐值（服务端 `telemetryd` 已配置应用级 `salt`），发新版本无需轮换。
7. **UI 零入 SpringBoard**：`src/Prefs/` 下所有文件仅编译进 `FaceRotatePrefs.bundle`，禁止被 `FaceRotate.dylib` 引用。

---

## 6. 诊断与真机观测

- **零磁盘常驻遥测**：Darwin 通道 `com.starmoor.facerotate.state` 与 `com.starmoor.facerotate.sample` 传递 64-bit 状态位和最近采样结果。
- **按需 JSON 快照**：发送 `com.starmoor.facerotate.diag`，SpringBoard 立即导出当前运行路径、精确 bypass 原因（`disabled` / `portrait_lock` / `screen_locked` / `blacklisted_fg` / `landscape_only_scene` / `none`）、前台 App 与 `sceneMask`、`overrideOri` vs `lastRawNonFlat`、生效配置及最近一次人脸采样详情至 `jbroot("/tmp/facerotate_diag.json")`。

```bash
# 查看 Darwin 遥测与 SpringBoard 运行快照
bash /Users/natexu/MyProjects/iOS/tweaks/facerotate/diag.sh

# 主动探测 TrueDepth / 注视感知状态后再打印快照
bash /Users/natexu/MyProjects/iOS/tweaks/facerotate/diag.sh --probe

# 远程开关调试日志（默认关，零磁盘 I/O）并热重载
bash /Users/natexu/MyProjects/iOS/tweaks/facerotate/diag.sh --debug on
bash /Users/natexu/MyProjects/iOS/tweaks/facerotate/diag.sh --debug off

# 拉取文件日志与最近 5 分钟 [FaceRotate] os_log
bash /Users/natexu/MyProjects/iOS/tweaks/facerotate/diag.sh --logs
```

---

## 7. 构建

```bash
export THEOS=~/theos-roothide
make clean && make package THEOS_PACKAGE_SCHEME=roothide
make clean && make package THEOS_PACKAGE_SCHEME=rootless
```
