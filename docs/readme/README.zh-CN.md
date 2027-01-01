<div align="center">

<img src="../media/banner.png" alt="OpenFootball" width="100%" />

# OpenFootball

**100% 免费开源 3D 足球模拟器 — 零氪金、零 Pay-to-Win。**

[![下载 Windows 版](https://img.shields.io/badge/下载_Windows_版-GitHub_Releases-C9F227?style=for-the-badge&logo=windows&logoColor=0A1020&labelColor=0A1020)](https://github.com/polite-cat-2001/open_football/releases/latest)
[![Discord](https://img.shields.io/badge/Discord-加入社区-5865F2?style=for-the-badge&logo=discord&logoColor=white)](https://discord.gg/zjVjW58MHS)
[![YouTube](https://img.shields.io/badge/YouTube-实机演示-FF0000?style=for-the-badge&logo=youtube&logoColor=white)](https://www.youtube.com/@OpenFootball-Game)
[![X](https://img.shields.io/badge/X-@0penFootball-000000?style=for-the-badge&logo=x&logoColor=white)](https://x.com/0penFootball)
[![合作伙伴](https://img.shields.io/badge/合作伙伴-球场广告-F59E0B?style=for-the-badge&logoColor=0A1020&labelColor=0A1020)](https://polite-cat-2001.github.io/openfootball-ads)

<p>
  <a href="../../README.md">English</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.pt-BR.md">Português</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <a href="README.it.md">Italiano</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="README.tr.md">Türkçe</a> ·
  <a href="README.pl.md">Polski</a> ·
  <a href="README.nl.md">Nederlands</a> ·
  <a href="README.id.md">Bahasa Indonesia</a> ·
  <a href="README.vi.md">Tiếng Việt</a> ·
  <b>简体中文</b> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.ar.md">العربية</a> ·
  <a href="README.hi.md">हिन्दी</a> ·
  <a href="README.bn.md">বাংলা</a>
</p>

</div>

---

> ⚠️ **项目状态：早期 Pre-Alpha 测试版。** 游戏目前已可完整游玩（快速比赛、生涯模式、本地双人、局域网联机），并处于积极开发中。欢迎加入 [Discord](https://discord.gg/zjVjW58MHS) 参与测试并反馈建议！

## 项目简介

**OpenFootball** 是一款受经典足球游戏启发的免费开源 3D 足球模拟器。没有抽卡、没有内购、没有订阅，也没有付费数值加成——只有纯粹的绿茵对抗、深度生涯模式以及完善的社区补丁系统。

基于 **Godot 4** 与独立 **C++17** 比赛内核（**GDExtension**）打造，零第三方 DLL 依赖。

---

## 核心特性

- **100% 免费，拒绝 Pay-to-Win** — 零内购、零广告。
- **完全开源（Open Source）** — 开放透明的代码架构，与社区共同成长。
- **庞大足球数据库** — **125,000+ 名球员**、**4,786 支球队**（涵盖 **108 个国家/地区**、**287 个联赛**的 **4,540 家俱乐部**）以及 **全部 246 支国家队**。
- **生涯模式（Career Mode）** — 多级联赛升降级体系、真实赛制、国内杯赛、洲际赛事、阵容管理与多存档。
- **局域网（LAN）与本地双人联机（1P / 2P）** — 支持同机对战或局域网联机，**甚至可以直接使用你生涯模式中的球队与好友对决**！
- **社区补丁与模组系统（Datapacks & Overlays）** — 基础版无版权风险（虚构名称与程序化队徽），内置数据包管理器支持一键导入真实阵容、队名、队徽、球衣、脸型与音乐补丁。
- **内置 18 种语言** — 无需重启即可实时切换。
- **丰富的比赛与画面选项** — *真实 / 街机* 比赛节奏、完整战术板（Game Plan）、3D 球衣实时预览、点球大战与进球回放。

---

## 游戏截图

| 比赛实机 | 球衣选择（3D 预览） |
|---|---|
| ![比赛实机](../media/shot_match.jpg) | ![球衣选择](../media/shot_kits.jpg) |

| 战术阵容（Game Plan） | 内置 18 种语言 |
|---|---|
| ![战术阵容](../media/shot_gameplan.jpg) | ![语言选择](../media/shot_languages.jpg) |

---

## 下载与运行（Windows）

👉 **[下载最新 Windows 测试版（GitHub Releases）](https://github.com/polite-cat-2001/open_football/releases/latest)**

1. 在最新发布页下载 `OpenFootball-windows-x64.zip`。
2. 解压至任意目录。
3. 运行 `OpenFootball.exe`。

> **平台支持：** 当前提供 **Windows (x64)** 测试版；Linux、macOS 等平台已在计划中（C++17 内核已跨平台）。

---

## 操作说明

推荐使用 **手柄**（支持 Xbox / PlayStation 热插拔），同时也完整支持键盘。所有按键均可在 **设置 → 控制** 中自定义。

| 操作 | 手柄（Xbox / PS） | 键盘（默认） |
|---|---|---|
| 移动 | 左摇杆 / 十字键 | 方向键 `↑ ↓ ← →` |
| 短传 / 逼抢 | `A` / `✕` | `S` |
| 直塞 / 门将出击 | `Y` / `△` | `W` |
| 长传 / 铲球 | `B` / `○` | `A` |
| 射门 / 协防逼抢 | `X` / `□` | `D` |
| 切换球员 | `LB` / `L1` | `Q` |
| 冲刺 | `RB` / `R1` | `E` |
| 盘带 / 精细控球 | `RT` / `R2` | `C` |
| 特殊动作 / 搓射弧线 | `LT` / `L2` | `Z` |
| 暂停 / 菜单 | `Start` | `Esc` |

---

## 社区补丁（Datapacks）

- **数据库包（Database Datapacks）** — 替换联赛、俱乐部与球员数据库。
- **外观叠加包（Overlays）** — 按优先级叠加队名、队徽、球衣、脸型与音乐，并内置冲突解决界面。

可在游戏内 **设置 → 数据包** 直接导入 `.zip` / `.ofpatch`。

---

## 社区与反馈

- 💬 **[Discord](https://discord.gg/zjVjW58MHS)** · 📺 **[YouTube](https://www.youtube.com/@OpenFootball-Game)** · 𝕏 **[X (@0penFootball)](https://x.com/0penFootball)** · 🐛 **[GitHub Issues](https://github.com/polite-cat-2001/open_football/issues)** · 🤝 **[合作伙伴](https://polite-cat-2001.github.io/openfootball-ads)**

---

## 从源码构建

环境要求：**Godot 4.7+**、**CMake 3.21+**、**C++17** 编译器（无需任何外部 C++ 依赖库）。

```bash
cd gdextension
cmake --preset windows-x64
cmake --build --preset windows-x64
```

> **运行时数据库（`data/`）：** 约 300 MB 的 `data/` 目录未包含在 git 中。在 Godot 4.7+ 打开项目前，请从最新 [GitHub Release](https://github.com/polite-cat-2001/open_football/releases/latest) 复制 `data/` 目录到仓库根目录（或使用 `tools/` 脚本生成）。

---

## 致谢与许可证

- 比赛内核与基础动画数据源自开源项目 **[GameplayFootball](https://github.com/vi3itor/GameplayFootball)**（© Bastiaan Konings Schuiling，Apache License 2.0）。
- 第三方资源与许可详情见 [ASSET_CREDITS.md](../../ASSET_CREDITS.md)。
- 本项目采用 **[Apache License 2.0](../../LICENSE)** 开源许可。
