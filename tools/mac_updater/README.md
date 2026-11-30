# Community EA9 Firmware Updater — macOS (`tools/mac_updater`)

[中文说明请见下方 / Chinese Version Below](#community-ea9-%E5%9B%BA%E4%BB%B6%E6%9B%B4%E6%96%B0%E5%B7%A5%E5%85%B7--macos-%E7%89%88-toolsmac_updater)

> **Status: Experimental / Pre-release (`v0.0.1` updater bundling `v2.5.0` community firmware)**  
> Read-only USB operations have been verified on real hardware, **but end-to-end flashing and restore from this macOS app have NOT yet been live-tested on a physical LM-EA9**. Always take a 128 KB flash backup before writing, and use at your own risk.

---

## What Was Built

A native **macOS 13+ (Apple Silicon `arm64`)** Swift 6 / SwiftUI / `IOKit` HID port of the official `v2.5.0` Windows updater (`tools/win_updater`), with **zero third-party dependencies**:

- **Exact `v2.5.0` Firmware & Configuration Parity**
  - Bundles and SHA-256–verifies the official `v2.5.0` firmware payload (`ea9.bin`, `27,840` bytes).
  - Implements the full `v2.5.0` `CfgAnchor` lens table (8 aperture-dial slots `f/2.5–f/5.6`, `20–80 mm` exit pupil distance in `2.5 mm` steps, focal length `8–600 mm`, ASCII lens name, `f/6.3` homing reset row, hardware version `1` / `2`, and generated `0x3B` optical files).
  - Cross-verified against upstream `tools/cfgblock.py` (`scripts/verify_parity.py`) and covered by Swift XCTest + Python `unittest` suites.
- **Native Bilingual UI (English / 中文)**
  - Verbatim strings from `v2.5.0` `Strings.cs`, inline `v2.5.0` release notes (`changelog.txt` / `changelog.zh.txt`), and the `hw_version.jpg` hardware comparison sheet.
- **Safety Guards & Diagnostics**
  - **Multi-adapter guard:** Refuses to flash or restore if more than one `0483:575A` adapter is connected, and re-verifies the target device path before `START`.
  - **Flash-boundary preflight:** Ensures `0x5000 + transfer_bytes <= 0x16000` so an image can never spill into the `LOG` / NVM region.
  - **Post-flash `CMD_READ` echo detection:** Detects when the bootloader is still in post-write `DATA` echo mode and prompts to unplug/replug USB before reading.
  - **Close-during-flash guard:** Prevents closing the window while a USB write is in progress.
- **Presets & 128 KB Flash Backup / Restore**
  - **`Presets ▾`:** Read the current lens table directly from an adapter running community firmware (scanning ascending flash offsets so stale blocks in unerased tail flash are ignored), and Save/Load `.json` lens presets across updates.
  - **`Flash Backup ▾`:** Read-only 128 KB (`0x00000–0x20000`) full-flash dump with SAMD21 bootloader vector validation and `.sha256` sidecar manifest, plus **Restore Backup** restricted strictly to the application partition (`0x05000–0x16000` — the bootloader is never erased or overwritten).
- **CLI Utilities (built into the `EA9Updater` binary)**
  - `--check [--verbose]` (read-only HID version check with raw 64-byte TX/RX hex)
  - `--patch` (offline `.bin` patching without USB hardware)
  - `--dump --out <path>` (read-only 128 KB full-flash backup + `.sha256`)

---

## Caveats & Known Risks (Not Fully Live-Tested Yet)

1. **Write & Restore Paths Are Not Live-Tested on Hardware Yet:**
   - **Live-verified on real LM-EA9 hardware:** `CHECK` (`--check --verbose`), `Read from Adapter` (lens config decoding), and 128 KB `Flash Backup` (`CMD_READ`).
   - **Mock-tested only (not yet live-flashed via this macOS app):** `Write firmware` (`START` + `DATA` streaming) and `Restore Backup` (`0x05000–0x16000`). While the framing matches upstream `tools/ea9flash.py` and `Flasher.cs` and passes mock-channel unit tests, real macOS `IOKit` HID timing during a full ~28 KB write has not been tested on physical hardware yet.
2. **Always Back Up First:**
   - Before attempting a write, take a 128 KB backup via **`Flash Backup ▾ → Backup Flash…`** (or `--dump --out stock-backup.bin`) so you have a verified copy of your current firmware.
   - Note: If the adapter was previously flashed and you have not unplugged/replugged USB, the bootloader remains in `DATA` mode; always unplug and replug USB between writing and reading.
3. **Stale `CfgAnchor` After Downgrading to Shorter Stock Firmware:**
   - Stock `v1.8.0` (`20 KB`) is smaller than `v2.5.0` (`27.8 KB`). Flashing stock `v1.8.0` over `v2.5.0` leaves the tail `0x0A000+` unerased, so `Read from Adapter` will still see the old `CfgAnchor` at `0x0AD64` while stock `v1.8.0` is running.
4. **Platform & Gatekeeper:**
   - Currently built for **Apple Silicon (`arm64`) on macOS 13+** (not Universal/Intel).
   - Ad-hoc signed only (`codesign --sign -`); see `assets/README.txt` inside the `.dmg` for Gatekeeper steps (`Right-click → Open` or `xattr -cr`).

---

## Build Locally

```bash
cd tools/mac_updater
./build.sh
```

Output: `tools/mac_updater/out/Community EA9 Firmware Updater v2.5.0.app` and `.dmg`.

---

## Credits & Citations

- **Original Project, Firmware & `v2.5.0` Reference Implementation:**  
  [`weiziqian/E-mount-impl-on-Techart-EA9`](https://github.com/weiziqian/E-mount-impl-on-Techart-EA9) — all LM-EA9 reverse-engineering, custom SAMD21 E-mount firmware, `cfgblock.py`, `ea9flash.py`, and the `v2.5.0` Windows updater (`tools/win_updater`).
- **128 KB Flash Backup/Restore, `CMD_READ` Bootloader Findings & Lens Config Presets:**  
  Inspired by [`firebbi-ux/E-mount-impl-on-Techart-EA9`](https://github.com/firebbi-ux/E-mount-impl-on-Techart-EA9) (including the `CMD_READ` full-flash dump/app-only restore design, SAMD21 vector validation, post-`START` `DATA`-mode lesson, and lens preset import/export workflow).
- **Flash-Boundary Preflight & Multi-Adapter Safety Guard:**  
  Inspired by [`chantskevin/E-mount-impl-on-Techart-EA9`](https://github.com/chantskevin/E-mount-impl-on-Techart-EA9) (`APP_BASE + transfer_size <= LOG_BASE` preflight and multi-device USB guard).

---
---

# Community EA9 固件更新工具 — macOS 版 (`tools/mac_updater`)

> **当前状态：实验性预览版（更新工具 `v0.0.1`，内置 `v2.5.0` 社区固件）**  
> 只读 USB 操作已在实机 LM-EA9 上验证通过，**但通过本 macOS 工具直接写入固件（刷机）与恢复备份尚未在真实硬件上完成端到端实测**。刷写前请务必先执行 128 KB 全闪存备份，风险自负。

---

## 已实现功能

基于官方 `v2.5.0` Windows 更新工具（`tools/win_updater`）的原生 **macOS 13+（Apple Silicon `arm64`）** Swift 6 / SwiftUI / `IOKit` HID 移植版本，**零第三方依赖**：

- **与 `v2.5.0` 固件及配置完全对齐**
  - 内置并校验官方 `v2.5.0` 固件（`ea9.bin`，`27,840` 字节，SHA-256 锁定）。
  - 完整实现 `v2.5.0` `CfgAnchor` 镜头配置块（8 组光圈拨轮槽位 `f/2.5–f/5.6`、出瞳距离 `20–80 mm` / `2.5 mm` 步进、焦距 `8–600 mm`、ASCII 镜头名称、`f/6.3` 重置归位行、硬件版本 `1` / `2` 选择及 `0x3B` 光学文件生成）。
  - 通过上游 `tools/cfgblock.py` 交叉一致性校验（`scripts/verify_parity.py`），并附带 Swift XCTest 与 Python `unittest` 单元测试。
- **原生双语界面（English / 中文）**
  - 完整沿用 `v2.5.0` `Strings.cs` 文案、内嵌更新日志（`changelog.txt` / `changelog.zh.txt`）与硬件版本对比图（`hw_version.jpg`）。
- **安全防护与诊断**
  - **多设备连接保护：** 检测到多个 `0483:575A` 转接环时拒绝写入或恢复，并在发送 `START` 前再次核验目标设备路径。
  - **闪存边界预检：** 强制校验 `0x5000 + transfer_bytes <= 0x16000`，防止固件溢出覆盖 `LOG` / NVM 区域。
  - **`CMD_READ` 回显检测：** 若 Bootloader 仍处于刷机后的 `DATA` 回显模式，会拦截读取并提示重新插拔 USB。
  - **刷机防误关保护：** 写入过程中阻止关闭应用窗口。
- **镜头预设与 128 KB 闪存备份 / 恢复**
  - **`Presets ▾`（预设）：** 支持直接从已刷社区固件的转接环中读取当前镜头表（按地址升序扫描有效 `CfgAnchor`，避免误读未擦除尾部的历史残留块），并支持 `.json` 格式导入/导出镜头预设。
  - **`Flash Backup ▾`（闪存备份）：** 只读导出完整 128 KB（`0x00000–0x20000`）闪存镜像并校验 SAMD21 Bootloader 向量表及生成 `.sha256` 校验文件；支持将备份**仅恢复至应用程序分区（`0x05000–0x16000`）**，绝不擦写 Bootloader。
- **内置命令行模式（`EA9Updater` 二进制）**
  - `--check [--verbose]`（只读 HID 版本检查，支持打印 64 字节收发十六进制帧）
  - `--patch`（离线生成已写入镜头配置的 `.bin`，无需连接硬件）
  - `--dump --out <path>`（只读导出 128 KB 全闪存备份 + `.sha256`）

---

## 注意事项与已知风险（尚未完成实机写入验证）

1. **写入与恢复流程尚未经实机端到端验证：**
   - **已在实机 LM-EA9 上验证：** `CHECK`（`--check --verbose`）、`从转接环读取配置`（`Read from Adapter`）以及 128 KB 闪存备份（`CMD_READ`）。
   - **仅通过模拟测试（尚未用本 macOS 工具实机刷写）：** `写入固件`（`START` + `DATA` 流式传输）与 `恢复备份`（`0x05000–0x16000`）。虽然协议帧格式与上游 `tools/ea9flash.py` / `Flasher.cs` 完全一致且通过了模拟通道单元测试，但 macOS `IOKit` HID 在约 28 KB 连续写入时的真实硬件时序尚未实测。
2. **刷机前务必先备份：**
   - 进行任何写入操作前，请先通过 **`闪存备份 ▾ → 备份闪存…`**（或 `--dump --out stock-backup.bin`）保存当前完整 128 KB 备份。
   - 注意：Bootloader 在发送 `START` 写入后会停留在 `DATA` 模式，如需再次读取或备份，必须先拔插 USB 线重启转接环。
3. **退回更小体积的原厂固件后的 `CfgAnchor` 残留现象：**
   - 原厂 `v1.8.0`（`20 KB`）小于社区版 `v2.5.0`（`27.8 KB`）。若在 `v2.5.0` 基础上刷回原厂 `v1.8.0`，`0x0A000+` 区域不会被擦除，`从转接环读取配置` 仍会读到 `0x0AD64` 处残留的旧配置块（对原厂固件运行无影响）。
4. **运行环境与 Gatekeeper 提示：**
   - 当前仅针对 **Apple Silicon（`arm64`）macOS 13+** 编译（暂非 Intel 通用包）。
   - 仅使用临时签名（`codesign --sign -`），首次打开如遇系统拦截，请按 `.dmg` 内 `README.txt` 指引右键打开或执行 `xattr -cr`。

---

## 本地构建

```bash
cd tools/mac_updater
./build.sh
```

构建产物位于 `tools/mac_updater/out/Community EA9 Firmware Updater v2.5.0.app` 与 `.dmg`。

---

## 致谢与引用

- **原作者、核心固件与 `v2.5.0` 上游参考实现：**  
  [`weiziqian/E-mount-impl-on-Techart-EA9`](https://github.com/weiziqian/E-mount-impl-on-Techart-EA9) —— 完成 LM-EA9 逆向、SAMD21 E-mount 开源固件、`cfgblock.py`、`ea9flash.py` 以及 `v2.5.0` Windows 更新工具（`tools/win_updater`）。
- **128 KB 闪存备份/恢复、`CMD_READ` 协议经验与镜头预设功能参考：**  
  致谢 [`firebbi-ux/E-mount-impl-on-Techart-EA9`](https://github.com/firebbi-ux/E-mount-impl-on-Techart-EA9)（借鉴了 `CMD_READ` 全闪存备份、仅限应用区的安全恢复、SAMD21 向量校验、`START` 后需重插拔 USB 的经验总结以及镜头预设导入导出流程）。
- **闪存边界预检与多设备连接防护参考：**  
  致谢 [`chantskevin/E-mount-impl-on-Techart-EA9`](https://github.com/chantskevin/E-mount-impl-on-Techart-EA9)（借鉴了 `APP_BASE + transfer_size <= LOG_BASE` 边界预检与多转接环防误刷校验）。
