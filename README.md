# FaceRotate（随脸旋转）

[简体中文](#简体中文) | [English](#english)

---

<a id="简体中文"></a>

## 简体中文

**FaceRotate（随脸旋转）** 是一款通过 TrueDepth 原深感红外传感器识别人脸朝向、从而取代或辅助传统重力自动旋转的 iOS 越狱插件，支持 **roothide** 与 **rootless** 越狱环境（`arm64` / `arm64e`）。

### 特性

- **人脸朝向判断**：根据 TrueDepth 红外传感器获取的人脸姿态 `roll` 角度计算目标屏幕方向，而非仅依赖重力感应。
- **按需单次轮询**：仅在方向仲裁需要时通过 `AttentionAwareness` 单次轮询，不持续占用传感器，不阻塞 SpringBoard 主线程。
- **可调参数与过滤**：支持应用黑名单、触发倾角阈值、滞回区间与防抖延迟调节，并提供实时运行状态与调试日志开关。
- **自动回退**：无人脸、传感器遮挡、超时或倾角过大（`|roll| >= 135°`）时自动回退至原生重力方向。

### 环境与使用前提

1. **设备要求**：配备 Face ID（TrueDepth 红外传感器）的 iPhone / iPad。
2. **系统版本**：iOS 15.0 – 17.x。
3. **系统设置**：需开启 **设置 → 面容 ID 与密码 → 注视感知功能**（否则自动回退至原生重力旋转）。
4. **控制中心**：需**关闭**「竖排方向锁定」（与原生自动旋转逻辑一致）。
5. **插件依赖**：`mobilesubstrate`、`preferenceloader`。

### 工作原理

1. 当系统方向发生变化或触发方向仲裁时，检查当前状态（插件总开关、锁屏/息屏状态、竖排锁定、前台 App 是否在黑名单、系统注视感知是否开启）。
2. 条件满足时，通过 `AttentionAwareness`（`AWAttentionAwarenessClient`，关闭连续检测模式，按需单次轮询）异步读取用户人脸 `roll` 角度。
3. 根据配置的触发倾角与滞回区间计算目标方向：
   - `|roll|` 处于竖屏回正区间 → 竖屏（Portrait）
   - `roll > 0` 且超出阈值 → 左横屏（LandscapeLeft）
   - `roll < 0` 且超出阈值 → 右横屏（LandscapeRight）
   - `|roll| >= 135°`、无人脸、遮挡或超时 → Fail-open 回退至原生重力方向
4. 经过防抖确认后，在 iOS 16–17 上通过 `SBTraitsInputsOrientationLockValidator` / `TRAArbiter`（iOS 15 上通过 `SBDeviceOrientationUpdateManager`）应用目标方向。

### 安装与隐私

- **安装**：在 Sileo 或 Zebra 中添加软件源 `https://repo.rusti.cc/ios/`，按越狱类型安装 `FaceRotate (roothide)` 或 `FaceRotate (rootless)`。
- **隐私说明**：人脸姿态数据仅在本地内存中用于实时方向计算，不会持久化存储或上传任何人脸特征、图像或姿态信息。

---

<a id="english"></a>

## English

**FaceRotate** is an iOS jailbreak tweak that determines screen orientation from face pose using the TrueDepth infrared sensor instead of gravity alone, supporting both **roothide** and **rootless** jailbreaks (`arm64` / `arm64e`).

### Features

- **Face-Aware Orientation**: Resolves target screen orientation from face `roll` angle via the TrueDepth infrared sensor rather than relying solely on gravity.
- **On-Demand Single Polling**: Uses `AttentionAwareness` single-shot polling only during orientation arbitration without continuous sensor usage or blocking the SpringBoard main thread.
- **Tunable Controls & Blacklist**: Customize trigger angle, hysteresis window, and debounce delay, exclude specific apps via the per-app blacklist, and inspect live status in Settings.
- **Automatic Fallback**: Automatically falls back to native gravity orientation when no face is detected, the sensor is obstructed, polling times out, or `|roll| >= 135°`.

### Requirements

1. **Device**: iPhone or iPad equipped with Face ID (TrueDepth infrared sensor).
2. **OS Version**: iOS 15.0 – 17.x.
3. **System Settings**: **Settings → Face ID & Passcode → Attention Aware Features** must be enabled (otherwise the tweak falls back to native gravity rotation).
4. **Control Center**: **Portrait Orientation Lock** must be off (matching native auto-rotation behavior).
5. **Dependencies**: `mobilesubstrate`, `preferenceloader`.

### How It Works

1. When an orientation change or arbitration occurs in SpringBoard, FaceRotate checks whether the tweak is active (enabled, screen unlocked/awake, Portrait Orientation Lock off, foreground app not in the blacklist, and Attention Aware Features enabled).
2. On-demand single polling via `AttentionAwareness` (`AWAttentionAwarenessClient`, without continuous detection) asynchronously reads the user's `roll` angle.
3. Based on the configured trigger angle and hysteresis window, the target orientation is resolved:
   - `|roll|` within the upright threshold → Portrait
   - `roll > 0` beyond threshold → LandscapeLeft
   - `roll < 0` beyond threshold → LandscapeRight
   - `|roll| >= 135°`, no face detected, sensor obstructed, or timeout → Fail-open fallback to native gravity orientation
4. After debounce confirmation, the resolved orientation is applied through `SBTraitsInputsOrientationLockValidator` / `TRAArbiter` on iOS 16–17, or `SBDeviceOrientationUpdateManager` on iOS 15.

### Installation & Privacy

- **Install**: Add `https://repo.rusti.cc/ios/` in Sileo or Zebra and install `FaceRotate (roothide)` or `FaceRotate (rootless)`.
- **Privacy**: Face pose data is processed strictly in memory for real-time orientation calculation and is never persisted or uploaded.

---

## 构建 / Build

使用 [theos-roothide](https://github.com/roothide/theos) 编译（`before-package::` 自动 `ldid -S` 重签名；切换 scheme 前需先 `make clean`，产物输出至 `packages/`）：

```bash
# roothide
THEOS=~/theos-roothide make clean
THEOS=~/theos-roothide make package THEOS_PACKAGE_SCHEME=roothide

# rootless
THEOS=~/theos-roothide make clean
THEOS=~/theos-roothide make package THEOS_PACKAGE_SCHEME=rootless
```

## 示例截图 / Screenshots

<p><img src="docs/screenshot-1.jpg" width="320" alt="The FaceRotate preference pane: master switch with running status, app blacklist, trigger angle / hysteresis / debounce sliders"> <img src="docs/screenshot-2.jpg" width="320" alt="The lower half: debug log toggle, language and About rows, privacy footnote"></p>

## 反馈 / Support

- [starmoordev@gmail.com](mailto:starmoordev@gmail.com)
