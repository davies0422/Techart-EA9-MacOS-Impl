Community EA9 Firmware Updater v2.5.0 — macOS
=============================================

Native macOS (Apple Silicon, macOS 13+) firmware updater for the Techart LM-EA9
autofocus adapter, bundling the official v2.5.0 community release firmware.

1. Install & First Launch (macOS Gatekeeper)
--------------------------------------------
1. Drag "Community EA9 Firmware Updater v2.5.0.app" into Applications (or run it directly).
2. Because this open-source app is ad-hoc signed (not Apple-notarized), macOS may warn
   that the developer cannot be verified on first launch:
   - Right-click the app in Finder -> Open -> Open, OR
   - Open System Settings -> Privacy & Security -> click "Open Anyway".

2. Flashing Your Adapter
------------------------
1. Connect the LM-EA9 adapter to your Mac by USB (NOT mounted on the camera).
2. Wait for the Adapter row to show "Connected, bootloader version x.y.z".
3. Choose Adapter version (2 is default; choose 1 only for v1 hardware that cannot focus
   at infinity — click "How to choose?" to see the hardware photo).
4. Enter each lens's focal length (8–600 mm), optional ASCII lens name, and exit pupil
   distance (20–80 mm in 2.5 mm steps; auto-preselected when you type a focal length)
   in the aperture row (f2.5–f5.6) you want to use to select it on camera.
5. Click "Write firmware", review the confirmation dialog, and wait until the success
   dialog appears. Unplug the USB cable once writing finishes.

Switching lenses & resetting homing on camera:
- Set the camera to a slot's aperture (f2.5–f5.6) and press the shutter to switch to
  that lens; then set the aperture back to wide open before shooting.
- Set the camera to f6.3 and press the shutter to reset motor homing if infinity focus
  is off.

3. Optional CLI Usage
---------------------
The app binary inside the bundle supports read-only USB diagnostics and offline patching:

  APP="/Applications/Community EA9 Firmware Updater v2.5.0.app/Contents/MacOS/EA9Updater"

  # Read-only USB HID check (add --verbose to print raw 64-byte TX/RX hex frames)
  "$APP" --check --verbose

  # Offline patch export (no USB device needed)
  "$APP" --patch --hw 2 --slot f2.5:35:32.5:"Summicron 35" --slot f2.8:50:47.5:"Sonnar 50" --out patched.bin

  # Read-only 128 KB full-flash backup (+ .sha256 manifest)
  "$APP" --dump --out ea9-backup.bin

4. Presets & Flash Backup (GUI)
-------------------------------
- Use "Presets" to read the current lens table from an adapter running Community firmware,
  or save/load .json lens presets across firmware updates.
- Use "Flash Backup" to save a validated 128 KB backup (.bin + .sha256) or restore a saved
  backup back to the application region (0x05000–0x16000; bootloader is never modified).


=============================================
Community EA9 固件更新工具 v2.5.0 — macOS 版
=============================================

适用于 Apple Silicon Mac（macOS 13+）的原生 TECHART LM-EA9 社区固件 v2.5.0 更新工具。

一、安装与首次打开（macOS 安全性提示）
------------------------------------
1. 将 “Community EA9 Firmware Updater v2.5.0.app” 拖入“应用程序”文件夹（或直接运行）。
2. 本开源工具未经过 Apple 开发者公证，首次打开时 macOS 可能拦截：
   - 在访达中右键点击 App → 选择“打开” → 再点“打开”；或
   - 打开“系统设置” → “隐私与安全性” → 点击“仍要打开”。

二、写入固件步骤
----------------
1. 用 USB 线将 LM-EA9 转接环连接到 Mac（请勿装在相机机身上）。
2. 等待界面显示“已连接，引导程序版本 x.y.z”。
3. 选择转接环硬件版本（默认版本 2；仅版本 1 硬件且无法对焦无穷远时选版本 1，可点“如何选择？”查看对比图）。
4. 在对应光圈行（f2.5–f5.6）中填写镜头焦距（8–600 mm）、英文镜头名称（可选）及出瞳距离
   （20–80 mm，步进 2.5 mm，输入焦距后会自动推荐）。
5. 点击“写入固件”，确认配置后等待进度条完成，提示成功后拔下 USB 线。

相机上切换镜头与重置马达归位：
- 换镜头：将相机光圈调至对应行的光圈（f2.5–f5.6）并按一次快门，转接环会重启并切换；
  再次拍摄前请把光圈调回最大。
- 重置归位：将相机光圈调至 f6.3 并按一次快门，转接环会清除已存归位并重新寻找无穷远限位。

三、命令行工具（可选）
----------------------
  APP="/Applications/Community EA9 Firmware Updater v2.5.0.app/Contents/MacOS/EA9Updater"

  # 只读检测 USB HID 引导程序版本（加 --verbose 可打印原始 64 字节收发十六进制帧）
  "$APP" --check --verbose

  # 离线生成打好配置的固件文件（不写入设备）
  "$APP" --patch --hw 2 --slot f2.5:35:32.5:"Summicron 35" --slot f2.8:50:47.5:"Sonnar 50" --out patched.bin

  # 只读备份完整 128 KB 闪存（含 .sha256 校验文件）
  "$APP" --dump --out ea9-backup.bin

四、镜头预设与闪存备份（图形界面）
----------------------------------
- 点击“镜头预设”可从已连接转接环读取当前社区固件的镜头配置，或保存/加载 .json 预设文件。
- 点击“固件备份”可备份完整 128 KB 闪存（.bin + .sha256），或从备份恢复应用区固件（0x05000–0x16000，引导程序不会被修改）。
