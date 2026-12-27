# 上游 Fladder 同步与维护指引

本文档记录 **Fladder Danmu** 相对上游 [DonutWare/Fladder](https://github.com/DonutWare/Fladder) 的基线、模块化隔离边界、最小侵入挂载点及未来同步上游更新的标准步骤。

---

## 1. 上游基线

- **上游仓库**：`https://github.com/DonutWare/Fladder`
- **基线分支与提交**：`develop@de564a66414e04212e388f2278cee6afd91e1ca2`
- **Flutter SDK 版本**：由 `.fvmrc` 固定（当前为 `3.50.1`）
- **开源协议**：GPL-3.0（保留上游 `LICENSE` 与版权声明）

---

## 2. 模块隔离边界

所有新增核心业务均独立放置在以下 4 个目录及对应测试目录中，同步上游时不会与上游业务文件产生直接冲突：

| 自研目录 | 职责 | 对应测试目录 |
| :--- | :--- | :--- |
| `lib/playback_core/` | 高精度播放时间轴外推、串行播控协调器 | `test/playback_core/` |
| `lib/network_routes/` | 多线路模型/探测/断流续播、安全配置分享、安全 Token 存储、日志脱敏 | `test/network_routes/` |
| `lib/danmaku/` | 双源弹幕仓库（本地 XML + `danmu-api`）、调度器、`canvas_danmaku` 叠加层与设置抽屉 | `test/danmaku/` |
| `lib/syncplay/` | Jellyfin `10.10.7` 原生 SyncPlay 校时、传输层、状态机、胶囊与房间面板 | `test/syncplay/` |

---

## 3. 最小侵入修改的上游文件清单

同步上游发生冲突时，只需重点检查以下挂载点：

1. **三端标识与构建配置**
   - `android/app/build.gradle`、`android/app/src/main/AndroidManifest.xml`
   - `ios/Runner.xcodeproj/project.pbxproj`、`ios/Runner/Info.plist`
   - `windows/windows_setup.iss`、`windows/runner/Runner.rc`、`windows/runner/main.cpp`
   - `lib/util/notification_service.dart`、`lib/util/deep_link_helper.dart`、`lib/util/update_checker.dart`
   - `pubspec.yaml`、`pubspec.lock`、`.gitignore`、`.github/workflows/`
2. **多线路与播放器挂载点**
   - `lib/providers/connectivity_provider.dart`（多线路择优 + 播中保活 + 断流续播）
   - `lib/providers/api_provider.dart`（使用当前选中线路 URL）
   - `lib/wrappers/players/lib_mpv.dart`（上报时间轴与播放错误）
   - `lib/providers/video_player_provider.dart`（支持 `autoPlay` 与命令协调器）
   - `lib/wrappers/media_control_wrapper.dart`（系统媒体键收口至命令协调器）
   - `lib/providers/settings/video_player_settings_provider.dart`（暴露 `setPlayerOptions`）
   - `lib/screens/settings/client_settings_page.dart`（多线路与配置分享入口）
3. **弹幕与 SyncPlay UI / WebSocket 挂载点**
   - `lib/screens/video_player/video_player.dart`、`lib/screens/video_player/video_player_next_wrapper.dart`（视频层与控制层之间显式渲染 `overlays`）
   - `lib/screens/video_player/video_player_controls.dart`（弹幕开关/抽屉按钮 + SyncPlay 胶囊）
   - `lib/providers/jellyfin_websocket_provider.dart`（独立的 `syncPlayWebSocketEventsProvider` 广播流，未改动上游 `JellyfinWebSocketEvent` 穷举分支）
   - `lib/screens/shared/nested_sliver_appbar.dart`、`lib/widgets/navigation_scaffold/components/top_navigation_bar.dart`（顶部一起看入口按钮）
   - `lib/bootstrap/platform/base_app_wrapper.dart`（回前台触发 `recoverAfterResume`）

---

## 4. 同步上游更新的标准步骤

```bash
# 1. 首次添加上游 remote（只做一次）
git remote add upstream https://github.com/DonutWare/Fladder.git

# 2. 拉取上游最新 develop 分支
git fetch upstream develop

# 3. 切出同步工作分支，不要直接在 main 上硬合
git checkout -b chore/sync-upstream-$(date +%Y%m%d)

# 4. 合并指定上游提交（推荐 merge 而非 force-push，保留公开仓库提交历史）
git merge <upstream-commit-sha>
```

解决上述挂载点冲突后，按顺序执行验收：

1. 检查 `.fvmrc` 中的 Flutter 版本是否随上游升级，并同步更新本地 SDK。
2. 执行锁依赖安装与代码生成：
   ```bash
   flutter pub get
   flutter gen-l10n
   ```
3. 执行格式检查、静态分析与全部单元测试：
   ```bash
   dart format --output=none --set-exit-if-changed lib/playback_core lib/network_routes lib/danmaku lib/syncplay
   flutter analyze --no-pub
   flutter test --no-pub test/pip_manager_test.dart test/playback_core test/network_routes test/danmaku test/syncplay
   ```
4. 运行隐私扫描确认未引入任何个人地址/凭据，确认无误后再合并回 `main` 并触发 `Build 3 Platforms` 云构建验证三端安装包。
