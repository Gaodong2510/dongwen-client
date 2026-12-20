# Dongwen Client

**Dongwen** 是冬温官方全平台影院客户端（Flutter + `libmpv`），视觉采用纯黑影院风（Obsidian Cinema），支持：

- **冬温官方零配置直连**：直接用冬温账号密码登录 `www.dongwen.cc`，自动获取套餐线路（德国直连 / 春川 / 三网优化）、实时延迟测速、播放中无缝切线、本月流量查询与多端进度同步。
- **多服务端兼容**：同时支持添加任意 **Emby**、**Jellyfin**、**Plex**（含 `X-Plex-Token` 与 `Plex.tv` 网页 PIN 授权）服务器，一键切换。
- **影院级播放内核（`media_kit` / `libmpv`）**：全平台硬件解码、4K HEVC / HDR / 杜比视界、REMUX 原盘直出、内封 & 外挂字幕切换、音轨切换、倍速与长按 2x、桌面快捷键。
- **支持平台**：Windows、macOS、Linux、Android 手机/平板、Android TV（内置 Leanback 声明）、iOS / iPadOS。

## 打包发布（推荐 GitHub Actions）

已内置 [`.github/workflows/build.yml`](.github/workflows/build.yml)，推送仓库后打标签（如 `v1.0.0`）或在 Actions 页面手动触发 `workflow_dispatch`，即可自动云端构建：

- Windows (`dongwen-windows-x64.zip`)
- Linux (`dongwen-linux-x64.tar.gz`)
- macOS (`dongwen-macos.zip`)
- Android / Android TV (`*.apk`)
- iOS (`dongwen-ios-unsigned.ipa`，配合 Apple Developer 证书可直传 TestFlight / App Store)

## 本地运行与测试

```bash
flutter pub get
flutter analyze
flutter test
flutter run -d windows   # 或 linux / macos / android / ios
```
