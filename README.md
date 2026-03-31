# FaceRotate（随脸旋转）

[English](#english) · [截图](#截图--screenshots)

躺着刷手机时重力感应动不动乱转，只好常年锁死竖屏，让系统的自动旋转形同虚设？

**FaceRotate（随脸旋转）** 通过 TrueDepth 红外传感器识别人脸朝向来决定屏幕方向——侧躺时屏幕跟着你的脸走，不再被重力误转。

### 核心体验

- **按需单次红外感知**：仅在设备方向变化时触发一次红外姿态采样，不常驻摄像头、不触发隐私绿点、锁屏与息屏零采样；人脸姿态仅在内存中瞬时计算，不落盘、不上传。
- **自动让位与回退**：进入全屏视频或横屏游戏等仅横屏场景时自动让位；开启竖排方向锁定时保持旁观；遇到无脸、遮挡、超时或大幅倒置（`|roll| ≥ 135°`）时自动回退原生重力旋转。
- **自定义配置**：安装后前往 **设置 → 随脸旋转**，可查看实时状态并调整黑名单与检测参数（见下方截图）。

### 环境与安装

- **兼容环境**：配备 Face ID 的 iPhone / iPad，iOS 15.0 – 17.x，支持 `roothide` 与 `rootless`（`arm64` / `arm64e`）。
- **使用前提**：开启 **设置 → 面容 ID 与密码 → 注视感知功能**，并关闭控制中心的「竖排方向锁定」。
- **安装**：在 Sileo 或 Zebra 添加软件源 `https://repo.rusti.cc/ios/`，按越狱类型安装 `FaceRotate (roothide)` 或 `FaceRotate (rootless)`。

---

<a id="english"></a>

## English

[Screenshots](#截图--screenshots)

Keep Portrait Orientation Lock on 24/7 because auto-rotate goes haywire the moment you lie on your side in bed?

**FaceRotate** uses the TrueDepth infrared sensor to align screen orientation with your face instead of gravity alone—so auto-rotation is finally usable even when lying down.

### Highlights

- **On-Demand Infrared Polling**: Runs a single-shot IR pose sample only when device orientation changes—no continuous camera stream, no green privacy dot, and zero standby drain when locked or screen-off. Face pose data stays strictly in memory and is never saved or uploaded.
- **Automatic Yield & Fallback**: Automatically yields in landscape-only scenes such as fullscreen video or games, stays passive when Portrait Orientation Lock is enabled, and falls back to native gravity on no face, obstruction, timeout, or upside-down angles (`|roll| ≥ 135°`).
- **Configuration**: Open **Settings → FaceRotate** to inspect live status and adjust the app blacklist or detection parameters (see screenshots below).

### Compatibility & Installation

- **Compatibility**: Face ID iPhone / iPad on iOS 15.0 – 17.x, supporting `roothide` and `rootless` (`arm64` / `arm64e`).
- **Prerequisites**: Enable **Settings → Face ID & Passcode → Attention Aware Features** and turn off **Portrait Orientation Lock** in Control Center.
- **Install**: Add `https://repo.rusti.cc/ios/` in Sileo or Zebra and install `FaceRotate (roothide)` or `FaceRotate (rootless)`.

---

## 构建 / Build

使用 [theos-roothide](https://github.com/roothide/theos) 编译（切换 scheme 前需先 `make clean`，产物输出至 `packages/`）：

```bash
# roothide
THEOS=~/theos-roothide make clean
THEOS=~/theos-roothide make package THEOS_PACKAGE_SCHEME=roothide

# rootless
THEOS=~/theos-roothide make clean
THEOS=~/theos-roothide make package THEOS_PACKAGE_SCHEME=rootless
```

## 截图 / Screenshots

<p><img src="docs/screenshot-1.jpg" width="320" alt="FaceRotate settings: master switch, live status, app blacklist, detection tuning sliders"> <img src="docs/screenshot-2.jpg" width="320" alt="FaceRotate settings: debug log toggle, language, About, privacy note"></p>

## 反馈 / Support

- [starmoordev@gmail.com](mailto:starmoordev@gmail.com)
