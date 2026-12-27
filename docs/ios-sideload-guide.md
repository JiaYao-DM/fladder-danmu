# iOS 未签名 `.ipa` 安装与续签指南

本项目通过 GitHub Actions `macos-latest` 自动编译 iOS 端（`flutter build ipa --no-codesign --flavor production`），产出标准未签名包 `FladderDanmu-iOS-<version>-Unsigned.ipa`。本指南说明如何在 iPhone / iPad（要求 **iOS 15.0+**）上签名安装、续签，以及首次使用与能力边界注意事项。

---

## 1. 获取 `.ipa` 安装包

1. 打开仓库页面：
   - **手动触发构建**：进入 **Actions → Build 3 Platforms (Windows / Android / iOS)**，点开最近一次绿灯任务，在页面底部 **Artifacts** 下载 `fladder-danmu-ios`，解压得到 `FladderDanmu-iOS-*-Unsigned.ipa`。
   - **版本发布**：进入仓库 **Releases** 页面直接下载 `.ipa` 附件。
2. 将 `.ipa` 传至 iPhone（AirDrop、局域网/iCloud 文件或 Safari 直接下载到「文件」App）。

---

## 2. 安装与续签方式（三选一）

### 方案 A：SideStore（免费 Apple ID 首选，支持设备端免电脑自动续签）
> 适合不想买开发者证书、又不想每 7 天插电脑的用户（限制：免费 Apple ID 同时最多激活 3 个侧载 App，每 7 天需续签一次）。

1. 按 [SideStore 官方文档](https://docs.sidestore.io/) 首次用电脑通过 AltServer 将 **SideStore** 装到 iPhone，并导入 pairing 文件与配置 WireGuard（StosVPN / 本地 loopback VPN）。
2. 打开 iPhone **设置 → 隐私与安全性 → 开发者模式** 并重启生效（iOS 16+ 必需）。
3. 打开 **SideStore**，点击左上角 **`+`**，选择下载好的 `FladderDanmu-iOS-*-Unsigned.ipa`，等待自动签名安装完成。
4. 后续每 7 天内（可配置 iOS「快捷指令」定时自动化）打开 loopback VPN 并在 SideStore 内点击 **Refresh All** 即可续签，**无需连接电脑**。

### 方案 B：个人年度 Apple 开发者证书 / 第三方签名工具（最省心，一年有效期）
> 如果你已有个人 Apple Developer 账号或一年期个人签名证书（`.p12` + `.mobileprovision`），无 7 天过期与 3-App 数量限制。

1. 使用 **Feather / 轻松签（ESign） / Sideloadly** 导入证书与描述文件。
2. 导入 `FladderDanmu-iOS-*-Unsigned.ipa`，保持独立 Bundle ID（`io.personal.fladderdanmu`，可与官方 Fladder 共存）。
3. 签名并安装，一年有效期内无需重复续签。

### 方案 C：Sideloadly / AltStore（免费 Apple ID，电脑端安装）
1. 在 Windows / macOS 安装 [Sideloadly](https://sideloadly.io/) 并用数据线连接 iPhone。
2. 拖入 `FladderDanmu-iOS-*-Unsigned.ipa`，输入 Apple ID 签名安装；首次打开前在 **设置 → 通用 → VPN 与设备管理** 中信任开发者证书。
3. 每 7 天需连接电脑续签一次。

---

## 3. 首次启动配置与权限确认

1. **本地网络权限**：首次启动并探测家庭局域网 Jellyfin / `danmu-api` 时，iOS 会弹出「允许查找并连接到本地网络上的设备」，请务必点 **允许**，否则局域网 HTTP 线路将被系统拦截。
2. **相机权限**：若通过二维码导入另一台设备分享的线路配置码，请在扫码时允许相机权限（也可以直接粘贴文本分享码）。
3. **播放器内核确认**：进入 **设置 → 播放器**，确保使用默认 **`media_kit (libmpv)`** 内核（不要切换至系统 `native_player`），否则横屏全屏时无法显示弹幕层。

---

## 4. iOS 端已知能力边界与使用注意

- **系统版本要求**：最低支持 **iOS 15.0**。
- **画中画（PiP）与 AirPlay / 外接显示**：iOS 系统原生 PiP 窗口与外接投屏不由 Flutter 视图树接管，**不支持叠加弹幕层**，仅支持 App 内全屏/半屏观看弹幕。
- **切后台与锁屏恢复**：iOS 切后台数秒后可能挂起 WebSocket 连接；回到前台时客户端会自动重连 `/socket`、重新执行 `GET /GetUtcTime` 校时，并通过 `GET /SyncPlay/List` + `Join` 自动恢复「一起看」房间状态。
- **4K / HDR 与高密度弹幕**：实际帧率与发热取决于机型芯片、片源码率与同屏弹幕密度；如遇老机型发烫，可在弹幕抽屉中适当降低「同屏密度上限」或「显示区域比例」。
