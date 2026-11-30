# AGENTS.md — E-mount Implementation on Techart LM-EA9 & macOS Updater Port

This guide captures the domain architecture, binary formats, USB HID protocol, and hard-won lessons from building and upgrading the native macOS updater (`tools/mac_updater/`) so other AI coding tools and contributors can get up to speed immediately.

---

## 1. Project Overview & Hardware Logic

This repository implements open-source Sony E-mount autofocus firmware for the **Techart LM-EA9** (Leica M → Sony E autofocus adapter), plus desktop firmware updaters for Windows (`tools/win_updater/`) and macOS (`tools/mac_updater/`).

### How the Adapter Works
- **Hardware:** Microchip/Atmel **SAM D21E17A** (ARM Cortex-M0+, 48 MHz, 128 KB Flash, 16 KB SRAM), brushed DC motor driving a helicoid (4.5 mm travel, dual parallel H-bridges on TCC0 PWM), and a 14-bit absolute magnetic encoder on SPI.
- **Role:** Manual Leica M lenses have no electronic contacts. The adapter moves the entire lens along the optical axis while impersonating a native Sony E-mount AF lens over SERCOM1 UART (750 kbaud). The Sony camera's on-sensor phase-detect AF (PDAF) decides the target focus position; the adapter acts as the closed-loop focus actuator and reports position/completion events back.
- **Why Exit Pupil Distance (XPD) Matters:** Sony's on-sensor PDAF pixel pairs split light left/right. Stock LM-EA9 firmware reports a single hardcoded optical profile (Canon EF 40 mm f/2.8 STM) for every lens, which introduces off-axis vignetting bias and restricts accurate AF to the central third of the frame. This firmware patches a per-lens **296-byte Sony message `0x3B` (`LF`) optical file** tuned to each lens's focal length and exit pupil distance, restoring edge-to-edge PDAF accuracy.

### Flash Layout & Why Flashing Is Safe
| Address Range | Size | Owner | Notes |
| --- | --- | --- | --- |
| `0x00000` – `0x05000` | 20 KB | **Factory Bootloader** | Untouched by updates; owns USB HID (`0483:575A`) completely. |
| `0x05000` – `0x20000` | 108 KB | **Application Firmware** | Plain unencrypted/unsigned ARM Cortex-M binary linked at `0x5000`. |

- The bootloader always runs on USB connection and does **not** depend on the application firmware to enumerate over USB.
- Even an interrupted flash or bad application image can always be recovered by unplugging, reconnecting via USB (off-camera), and re-flashing either this community firmware or Techart's stock firmware.

---

## 2. Firmware Binary & Patching Logic (`v2.5.0`)

Release firmware images are not compiled per user on the fly; instead, the updater embeds one verified release `firmware.bin` and patches its in-place **`CfgAnchor`** configuration struct before flashing.

### Verified `v2.5.0` Release Firmware Facts
- **Source:** Extracted from official `Community.EA9.Firmware.Updater.v2.5.0.exe` (.NET PE manifest resource `firmware.bin`) and paired with assets from git tag `v2.5.0` (`changelog.txt`, `changelog.zh.txt`, `assets/hw_version.jpg`).
- **Size:** `27,840` bytes (`CfgAnchor` at offset `0x05d64`, `hw_version = 2`).
- **Pinned `firmware.bin` SHA-256:** `0380f7a6b1a556c8e6fb994fc76b0beac8c36059eef469369265d91335c917ed`.
- **Version Guard:** Message `0x07` template in the firmware carries a BCD version byte (`0x25` for `v2.5.0`, `0x24` for `v2.4.0`). Because `v2.4.0` and `v2.5.0` share the exact same 2,908-byte `CfgAnchor` layout, `tools/mac_updater/scripts/extract_fw.py` explicitly verifies `0x25` (and rejects `0x24` or debug markers `BTPA`/`DRY0`/`BOFF`) so stale binaries cannot slip into a `v2.5.0` build.

### `struct lens_cfg` (`CfgAnchor`) Binary Layout — 2,908 Bytes
Reference implementation: `tools/win_updater/cfgblock.py` and `tools/gen_optical.py`.

- **Header (12 bytes):**
  - `0..9`: ASCII magic `"CfgAnchor\0"` (10 bytes, must appear **exactly once** in `firmware.bin`).
  - `10`: `hw_version` (`2` default, or `1` for HW v1 units that cannot reach infinity).
  - `11`: `pad` (must be `0`).
- **8 Lens Slots × 362 bytes = 2,896 bytes:**
  - `0..1`: `focal_mm` (`uint16` LE; `0` = unset, else `8...600`).
  - `2..65`: `name` (64-byte NUL-padded printable ASCII `0x20...0x7E`, max 63 chars, last byte always `0x00`; blank defaults to `"Community EA9 Adapter"`).
  - `66..361`: `optical_file` (296-byte Sony `LF` chunk with XOR u32-LE checksum at bytes `292..295`, or 296 zero bytes when `focal_mm == 0`).

### Critical `v2.5.0` Rules (Do Not Regress)
1. **2.5 mm Exit Pupil Steps as Integer Tenths (`xpd10`):**
   - 25 choices: `200, 225, 250, ..., 800` (representing `20` to `80` mm in `2.5` mm steps). Stored as integer tenths to avoid floating-point/locale decimal-separator bugs (`225 -> "22.5"`, `300 -> "30"`).
   - `autoXpd(focalMm)`: `<=30 -> 300`, `<=35 -> 350`, `<=40 -> 400`, `<=50 -> 450`, `<=60 -> 500`, `else -> 600`.
   - **Banker's Rounding (Round-Half-To-Even):** Type-0 near/infinity values compute `round((xpd10 + 45) * 1.5)` and `round(xpd10 * 1.5)`. Half-mm choices produce exact `.5` halves (e.g., `225 * 1.5 = 337.5 -> 338`, `475 * 1.5 = 712.5 -> 712`). Swift **must** use `.rounded(.toNearestOrEven)` to stay bit-for-bit identical to Python `round()` and C# `Math.Round`.
2. **Unified 8-Slot Table & No Slot-0 Promotion:**
   - Single Lens mode was removed in `v2.5.0`. Every configuration uses the 8 aperture rows:
     - Slots `0..7`: `f2.5, f2.8, f3.2, f3.5, f4.0, f4.5, f5.0, f5.6`.
     - Read-only 9th row: `f6.3` → **Reset motor homing / 重置马达归位** (triggering shutter at `f6.3` restarts the adapter and re-homes its infinity end stop).
   - **Do NOT move a lone configured slot into slot 0.** If a user configures only `f4.0` (slot 4), it must stay in slot 4 (the firmware falls back to the first populated slot at boot).
3. **Aperture Switching on Camera:**
   - Set camera aperture to a slot's aperture (`f2.5–f5.6`) and press the shutter → adapter restarts into that lens profile; set aperture back to widest (`f2.0`) before shooting.

---

## 3. USB HID Bootloader Protocol

Reference implementations: `tools/ea9flash.py`, `tools/win_updater/src/Flasher.cs`, `tools/mac_updater/Sources/EA9Core/Flasher.swift` & `IOKitHid.swift`.

- **USB IDs:** `VID = 0x0483`, `PID = 0x575A` (adapter must be connected off-camera via USB).
- **Framing:** 64-byte HID reports (zero-padded). Every command begins with the 4-byte magic `95 27 68 18`.
  - **Check version (`CHECK`):** TX `95 27 68 18 02 02 00 ...` → RX `95 27 68 18 02 02 <v0> <v1> <v2> ...` (e.g. `01 08 00` = bootloader `1.8.0`).
  - **Start flash (`START`):** TX `95 27 68 18 01 01 <v0> <v1> <v2> 00 ...` (declaring `[2, 5, 0]`) → RX echoes `95 27 68 18 01 01 ...`.
  - **Write image (`WRITE`):** Pad image up to a 1024-byte multiple (`ceil(len/1024)*1024`, minimum 1024 for empty), then append **one extra 64-byte zero block** (`total = limit + 64`). Send 64 bytes per report; wait for reply after each chunk.
- **macOS `IOKit` Specifics:**
  - `IOHIDDeviceSetReport` uses report ID `0` with exact 64-byte buffer (unlike Windows HID `WriteFile`, which prepends a leading `0x00` report-ID byte making 65 bytes).
  - Incoming reports are delivered via an `IOHIDDeviceRegisterInputReportCallback` on a dedicated `CFRunLoop` thread, synchronized into `RunLoopContext` with `NSLock` + `DispatchSemaphore`.
  - Always drain stale incoming reports before `CHECK` and `START`.
  - Live-verified against real LM-EA9 hardware (`bootloader version 1.8.0`).

---

## 4. Native macOS Port (`tools/mac_updater/`)

Built as a **zero-dependency** native macOS 13.0+ (`arm64`) SwiftPM package using only system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `Combine`, `IOKit.hid`, `CryptoKit` in tests) and Python 3 stdlib for build/verification scripts.

### Directory Layout
```text
tools/mac_updater/
├── Package.swift                      # SwiftPM manifest (EA9Core lib, EA9Updater exe, EA9CoreTests)
├── build.sh                           # End-to-end offline/online build, test, parity, codesign & DMG packager
├── assets/
│   └── README.txt                     # Bilingual (EN/ZH) Gatekeeper, usage, and CLI guide staged into DMG root
├── scripts/
│   ├── extract_fw.py                  # Extracts & verifies v2.5.0 firmware.bin from .exe (or raw .bin)
│   ├── test_extract_fw.py             # 8 Python unittest cases covering PE parsing, 0x25 guard, debug markers, SHA-256
│   └── verify_parity.py               # Runs EA9Updater --patch-test and verifies byte parity with v2.5.0 cfgblock.py
├── Sources/
│   ├── EA9Core/
│   │   ├── Firmware.swift             # CfgAnchor locator/validator, resource loader, declaredVersion = [2, 5, 0]
│   │   ├── Flasher.swift              # Bootloader protocol state machine + optional [TX]/[RX] hex logger
│   │   ├── IOKitHid.swift             # IOKit HID manager/device enumeration, dedicated run-loop receive queue
│   │   ├── LensConfig.swift           # 2,908-byte CfgAnchor validation, encoding, bilingual describe()
│   │   ├── OpticalFile.swift          # 296-byte LF optical file generator, xpdChoices (25), xpdText, parseXpd10
│   │   ├── PatchCLI.swift             # Pure unit-tested parser for headless `--patch` CLI arguments
│   │   ├── Strings.swift              # Verbatim EN/ZH strings from v2.5.0 tools/win_updater/src/Strings.cs
│   │   └── UpdaterViewModel.swift     # MainActor state machine: 2s HID polling, single-CHECK, async flash, FIFO alerts
│   └── EA9Updater/
│       ├── EA9UpdaterApp.swift        # Entry point: GUI + `--check [--verbose]` + `--patch` + `--patch-test`
│       ├── MainView.swift             # SwiftUI window: release notes, HW picker, 8-slot + f6.3 Grid, alerts
│       └── HelpSheetView.swift        # Modal help sheets (adapter v1/v2 photo, switching/f6.3, exit pupil)
├── Tests/EA9CoreTests/                # 53 XCTest unit tests covering all modules and golden SHA-256 vectors
├── firmware/                          # (git-ignored) cached .exe, extracted ea9.bin, changelogs, hw_version.jpg
└── out/                               # (git-ignored) built .app bundle and compressed .dmg
```

### Key Implementation Details & Lessons Learned
1. **SwiftUI `.alert(isPresented:)` Async Queue Promotion (`UpdaterViewModel.swift` / `MainView.swift`):**
   - If the user clicks close while flashing (`pleaseWait` alert appears) and flashing finishes before dismissal, `enqueueAlert` queues the completion/error alert (deduplicating repeated `pleaseWait` clicks).
   - **Gotcha:** Synchronously swapping `activeAlert` inside SwiftUI's dismissal setter keeps `isPresented == true` with no `true -> false -> true` edge, causing AppKit/SwiftUI to drop the second alert permanently. `dismissActiveAlert()` therefore sets `activeAlert = nil` synchronously and schedules `presentNextQueuedAlertIfNeeded()` via `DispatchQueue.main.async` on the next run-loop tick.
2. **IOKit Semaphore & Close-Race Accounting (`IOKitHid.swift`):**
   - When `RunLoopContext.receive(timeoutMs:)` pops immediately from a non-empty `queue`, it also calls `_ = semaphore.wait(timeout: .now())` so semaphore permits never drift ahead of queue length.
   - In the `.timedOut` branch under lock, it re-checks `if closed` and throws `FlasherError.deviceClosed` rather than returning `nil`.
3. **Overflow-Safe Decimal XPD Parsing (`OpticalFile.swift`):**
   - `parseXpd10` uses `multipliedReportingOverflow(by: 10)` and `addingReportingOverflow` so huge numeric CLI strings (e.g. `999999999999999999`) return `nil` cleanly instead of trapping with `SIGTRAP`.
4. **Non-Sandboxed Bundle & Gatekeeper:**
   - macOS App Sandbox blocks raw `IOKit` USB HID access to vendor-specific HID devices (`0483:575A`). The `.app` is intentionally non-sandboxed and ad-hoc signed (`codesign --force --deep --sign -`).
   - Because it is ad-hoc signed rather than Apple-notarized, `assets/README.txt` (staged into the `.dmg` root) documents Gatekeeper bypass (`Right-click → Open` or `xattr -dr com.apple.quarantine`) in English and Chinese.
5. **macOS Sandbox Note for AI Agents Running `swift` / `hdiutil`:**
   - Running `swift test`, `swift build`, `codesign`, or `hdiutil` inside a restricted terminal sandbox fails because `swiftc` writes to `/var/folders/.../C/clang/ModuleCache` and `hdiutil` attaches disk images outside the workspace. Run those build/test/DMG commands outside the sandbox, while `git` and `python3` commands work fine sandboxed.

---

## 5. Building, Testing & CLI Usage

### Build & Package Everything (`.app` + `.dmg`)
```bash
# Uses cached tools/mac_updater/firmware/Community.EA9.Firmware.Updater.v2.5.0.exe if present,
# otherwise downloads from GitHub Releases (or pass --exe /path/to/updater.exe):
tools/mac_updater/build.sh
```
`build.sh` runs 7 stages automatically:
1. Extracts & verifies `firmware.bin` (pinned SHA-256 + `0x07 = 0x25` + `CfgAnchor` + vector table).
2. Extracts UTF-8 `changelog.txt`, `changelog.zh.txt`, and `hw_version.jpg` from git tag `v2.5.0`.
3. Runs all 8 Python `unittest` tests (`test_extract_fw.py`) and all 53 Swift `XCTest` tests (`swift test`).
4. Builds the optimized `release` `arm64` binary.
5. Runs `verify_parity.py` (`EA9Updater --patch-test` validated byte-for-byte against `v2.5.0:tools/win_updater/cfgblock.py`).
6. Assembles `out/Community EA9 Firmware Updater v2.5.0.app`, lints `Info.plist`, ad-hoc signs, and runs `codesign --verify --deep --strict`.
7. Builds `out/Community EA9 Firmware Updater v2.5.0.dmg` (with `.app`, `Applications` symlink, and `README.txt`) and runs `hdiutil verify`.

### Running Tests Directly
```bash
python3 -B -m unittest tools/mac_updater/scripts/test_extract_fw.py -v
swift test --package-path tools/mac_updater
```

### CLI Modes (Built into the `.app` Executable)
```bash
BIN="tools/mac_updater/out/Community EA9 Firmware Updater v2.5.0.app/Contents/MacOS/EA9Updater"

# Read-only bootloader connectivity check with raw 64-byte [TX]/[RX] HID hex frames:
"$BIN" --check --verbose

# Headless offline firmware patching (no adapter needed; supports 2.5 mm XPD steps):
"$BIN" --patch --hw 2 --slot f2.5:35:32.5:"Voigtlander 35" --slot f2.8:50:47.5:"Sonnar 50" --out /tmp/patched.bin
```

---

## 6. How to Upgrade `tools/mac_updater/` for a Future Upstream Release (e.g., `v2.6.0`)

1. Fetch upstream tags and inspect the diff in `tools/win_updater/` and `tools/gen_optical.py`:
   ```bash
   git diff v2.5.0..v2.6.0 -- tools/win_updater/ tools/gen_optical.py src/emount_packets.c
   ```
2. Update `tools/mac_updater/scripts/extract_fw.py` & `test_extract_fw.py`:
   - Bump `GIT_TAG`, `EXPECTED_VERSION_BCD` (e.g. `0x26`), and pin the new official `firmware.bin` SHA-256 (run once with `--allow-unpinned-sha` on the official `.exe` to inspect and pin).
3. Sync Swift sources in `tools/mac_updater/Sources/`:
   - `Firmware.swift`: bump `declaredVersion`.
   - `Strings.swift`: sync verbatim with upstream `tools/win_updater/src/Strings.cs`.
   - `OpticalFile.swift` / `LensConfig.swift`: port any formula, slot, or validation changes and update SHA-256 golden digests in `Tests/EA9CoreTests/`.
   - `MainView.swift` / `HelpSheetView.swift` / `UpdaterViewModel.swift`: match any UI changes in `MainForm.cs` / `HelpPage.cs`.
4. Update `tools/mac_updater/scripts/verify_parity.py`, `tools/mac_updater/assets/README.txt`, and version strings in `tools/mac_updater/build.sh`.
5. Run `tools/mac_updater/build.sh` end-to-end and confirm all Python tests, Swift tests, cross-tool parity, `codesign`, and `hdiutil verify` pass.

---

## 7. Repository Guardrails

- **Scope isolation:** Keep macOS updater code strictly inside `tools/mac_updater/` (and design/plan docs in `docs/superpowers/`). Never alter upstream firmware (`src/`) or Windows updater (`tools/win_updater/`) when working on the macOS port.
- **No binary artifacts in Git:** `tools/mac_updater/firmware/` and `tools/mac_updater/out/` are git-ignored. Never commit `.exe`, `.bin`, `.app`, or `.dmg` files.
- **Zero third-party dependencies:** Both Swift targets and Python scripts must rely strictly on Apple system frameworks and Python 3 stdlib.
