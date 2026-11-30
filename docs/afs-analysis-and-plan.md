# Stock v1.8.0 vs. Community v2.5.0 Analysis & AF-S Improvement Plan

[中文版](./afs-analysis-and-plan.zh.md)

> **Status:** Research & planning only — no firmware or updater code changes have been made yet.  
> **Baseline:** Community firmware `v2.5.0` (`d2a6317`) vs. live 128 KB flash dump of stock TECHART LM-EA9 `v1.8.0` (`ea9-flash-backup-1.8-stock.bin`).

---

## 1. Forensic Inspection of the Stock `v1.8.0` Flash Backup

File inspected: `ea9-flash-backup-1.8-stock.bin` (`131,072` bytes = 128 KB, full SAMD21E17A flash `0x00000–0x20000`).

- **Full dump SHA-256:** `71cabde30a29a3c2c9e05b60b21927db43f650206383cd4b69d7e999e6445802`
- **Bootloader `[0x00000..0x05000)` SHA-256:** `bc6a0aee144677f115e5208e5a8a0c6b14fe2cd5f891f3a23c7fee1418ca1128`

### Flash Memory Map

| Flash Range | Size | Contents & Verification |
|---|---:|---|
| `0x00000–0x03704` | 14,084 B | **Factory TECHART USB HID Bootloader** — intact (`SP=0x20001690`, `Reset=0x0000012D`). |
| `0x04000–0x0412B` | 299 B | **Bootloader metadata & factory NVM** — `0x04000` starts with `01 08 00` (recorded version **`1.8.0`**); `0x04100` holds factory calibration/persistent data. |
| `0x05000–0x09FFF` | 20,480 B | **Genuine Stock `v1.8.0` Application Image** (`SP=0x20002AB0`, `Reset=0x00006145`) — confirmed by embedded ASF4 debug paths (`../hal/src/hal_flash.c`, `hal_pwm.c`, `hal_spi_m_sync.c`, `hal_timer.c`, `hal_usart_async.c`, `hpl_eic.c`), E-mount message `0x07` (`pl[0]=0x02`, BCD version `0x18` = `v1.8`), lens name `"TECHART LM-EA9"` (`0x09C0F`), and PID table at `0x09E90–0x09EC4` (`Kp=500`, `Ki=150`, `Kd=300`, `max_duty=1280`, `min_duty=200`). |
| `0x0A000–0x0BCC0` | 7,360 B | **Unerased tail of a previously flashed `v2.5.0` image** (still containing `CfgAnchor` at `0x0AD64`). Because stock `1.8.0` is `20,480` B while `v2.5.0` is `27,840` B, the official Techart updater only overwrote `0x05000–0x09FFF` and left `0x0A000+` intact. Harmless to stock `1.8.0`, though `Read from Adapter` will still detect the stale `CfgAnchor` at `0x0AD64` while stock `1.8.0` is installed. |
| `0x0C040–0x20000` | 81,856 B | **Leftover `CMD_READ` packets** (`95 27 68 18 03 03 <addr>`) physically written into unused flash during an earlier pre-fix backup attempt without unplugging after a flash. Harmless to both stock `1.8.0` (never accesses `0x0C000+`) and `v2.5.0` ([`src/cfg.c`](../src/cfg.c) validates `r[0] == type && r[1] == r[2]` at `0x1C100`/`0x1C200` and erases the 256 B row before writing). |

> **Backup & Restore Note:** Restoring `0x05000–0x16000` from this dump cleanly boots stock `v1.8.0`. If a pristine stock-only image (without the leftover `0x0A000+` tail) is ever needed, the exact stock `v1.8.0` application partition is the `20,480`-byte slice `0x05000–0x09FFF`.

---

## 2. Stock `v1.8.0` vs. Community `v2.5.0` — Technical Diff

| Dimension | Stock `v1.8.0` (verified from dump) | Community `v2.5.0` ([`src/`](../src/)) |
|---|---|---|
| **App Image Size** | `20,480` B (`0x05000–0x09FFF`) | `27,840` B (`0x05000–0x0BCC0`) |
| **Device Class (`0x07 pl[0]`)** | `0x02` (adapter/legacy class) — modern Sony bodies send **only `Move` (`0x1D`) + `Stop` (`0x1C`)** in stills AF | `0x01` (**native lens class**) — enables full native AF commands (`Scan` `0x1F`, `Drive` `0x3C`, timed release move `0x34`, video AF) ([`src/emount_packets.c`](../src/emount_packets.c)) |
| **Capability Bitmap (`0x01`)** | Minimal: `ff 9f 60 7d 80 07 08 50` (no `0x22/0x2E` queries, no `0x2F`, no `0x34/0x35`, no `0x3A/0x3B`, no `0x3C`) | Full native set: `ff 9f 20 5d 82 60 18 5e` (adds `0x22`, `0x2E`, `0x2F`, `0x34`, `0x35`, `0x3A/0x3B`, `0x3C`; drops unhandled IDs) |
| **Optical / PDAF Profile** | Single cloned Canon EF 40 mm f/2.8 STM descriptor in `0x08` (no `0x3A/0x3B` file) → **off-axis PDAF bias outside the central 1/3 vertical band** | Per-slot generated `0x3B` optical file (`20–80` mm exit pupil distance in `2.5` mm steps) + 8 lens slots selectable via aperture dial |
| **Control Loop Rate & Law** | **11 ms** step, 4-rung staircase outer loop + incremental PID (`Kp=500, Ki=150, Kd=300 ÷ 200`, floor `200`, cap `±1280`), no feedforward | **5 ms** step, continuous velocity profile (`stop_ms=30`) + feedforward (`ff_div=40, ff_offset=134, tau_ms=26`) + adaptive stiction boost + P-only velocity feedback (no D noise) ([`src/main.c`](../src/main.c)) |
| **Post-Arrival Hold** | **Flat `300 ms` active closed-loop hold** after every move (compensates for floating H-bridge with no hardware brake) | **None (`0 ms`)** — cuts coil drive immediately once within `±12` counts (`3` units) and `< 500` counts/s for `2` steps (`~10 ms`) ([`src/servo.c`](../src/servo.c)) |
| **`0x06` Position Reporting** | Measured position without forward extrapolation | While moving, `pl[2..3]` sends `at + forecast06(left, m)` — an **upper-bound** full-duty reach with no deceleration modeled, capped at target ([`src/emount.c`](../src/emount.c)) |
| **Homing & QoL** | Re-homes on every boot | Stored `HOME` in NVM (`0x1C200`), `f/6.3` shutter homing reset, MF auto-return to infinity, `XDETECT` shutdown fix |

---

## 3. Root-Cause Analysis: Why AF-S Can Misbehave on `v2.5.0`

AF-S issues on `v2.5.0` compared to stock `v1.8.0` trace back to **three firmware control/protocol differences** (plus one optical factor):

1. **Zero post-arrival active hold (`0 ms` vs. stock `300 ms`)**
   - The EA9 H-bridge floats its outputs when idle (**no mechanical or electrical brake**).
   - In [`src/servo.c`](../src/servo.c), `servo_move_rel()` exits immediately after `arrive_steps = 2` settled steps (~10 ms) and posts `1D 00` ("move complete").
   - Under lens weight, tilt, or helicoid gear backlash, the mechanism can relax or rebound slightly after drive release — *after* the camera has already received arrival confirmation.

2. **Optimistic `forecast06()` lead during static AF-S `Move` commands**
   - [`forecast06()`](../src/emount.c) computes an upper bound assuming full-duty acceleration with no deceleration modeled, capped at target. This prevents lag and over-commanding during **AF-C** tracking.
   - However, during static **AF-S** single-shot moves (`EM_REC_MOVE` modes `0` and `3`), reporting `target` one frame *early* while the motor is still physically decelerating/settling can mislead the body’s AF-S confirmation or trigger premature next-step decisions.
   - *Prior community lesson:* `firebbi-ux` experimented with both active hold (`hold_ms = 150` ms) and forecast suppression on `v2.4.0` (`af-s-fix--mimic-the-original`), but commit `017eb57` left `em_no_forecast` unwired in `status06_focus()`, inadvertently disabling AF-C prediction as well. Any fix we implement must wire and test the flag explicitly so AF-C remains untouched.

3. **Native-class (`0x07 pl[0] = 0x01`) AF command mix (`Scan` `0x1F` / `Drive` `0x3C` / `0x34`)**
   - Stock `v1.8.0` (`pl[0] = 0x02`) only receives `Move` (`0x1D`) and `Stop` (`0x1C`).
   - Because `v2.5.0` declares native class (`0x01`), newer Sony bodies may use CDAF fine-sweep `Scan` (`0x1F`) or timed release moves (`0x34`) during AF-S. If a particular body is sensitive to brushed-DC speed ripple or gear backlash during a `Scan` sweep, it can manifest as AF-S hunting/pulsing.

4. **Optical / Exit Pupil Distance (XPD) mismatch (off-axis only)**
   - If AF-S locks accurately in the center but consistently front- or back-focuses off-axis, the cause is usually the lens slot’s XPD value (or spherical-aberration focus shift on fast f/1.4–f/1.5 rangefinder lenses) rather than the servo loop.

---

## 4. Proposed Incremental Fix & Validation Plan

All work below would sit cleanly on top of **`v2.5.0`** (preserving stored `HOME`, `f/6.3` reset, 8-slot configuration, `XDETECT` shutdown, and the macOS updater), with full rollback to either official `v2.5.0` or the backed-up stock `v1.8.0`.

### Phase 0 — Reproduce & Classify the Exact Symptom (No Code Changes)
Record:
- [ ] Sony camera body model & firmware version
- [ ] Lens(es) tested (focal length, aperture, weight)
- [ ] Exact AF-S failure mode on `v2.5.0` vs. stock `v1.8.0`:
  - Hunting / pulsing without locking?
  - Green focus box confirmed, but final photo is slightly front/back-focused (rebound)?
  - Only misses off-center (XPD)?
  - Only happens in AF-S, or also in AF-C?

### Phase 1 — Toolchain & Reproducible `v2.5.0` Baseline Build
- [ ] Choose build path (currently `arm-none-eabi-gcc` is not installed locally):
  - **Option A (Local):** Install `arm-none-eabi-gcc` + SAM D21 ASF4 headers (`$(HOME)/opt/asf4/samd21`) for fast local iteration (`make hosttest && make release`).
  - **Option B (CI):** Add a Linux GitHub Actions workflow compiling `make release` and validating with `verify_image.py` / `cfgblock.py`.
- [ ] Confirm `make hosttest` passes locally and `make release` produces a verified, log-free baseline binary matching `v2.5.0`.

### Phase 2 — Fix A: Configurable Post-Arrival Closed-Loop Hold (`src/servo.h`, `src/servo.c`, `src/main.c`)
- [ ] Add `uint16_t hold_ms;` to `struct servo_cfg`:
  - `STOCK.hold_ms = 150` ms (tunable candidate: `100–200` ms)
  - `Scan` approach, `Scan` sweep, and `Drive` explicitly set `hold_ms = 0` so AF-C and sweeps stay responsive.
- [ ] In `servo_move_rel()`:
  - Once `servo_settled()` holds for `arrive_steps`, stay under closed-loop control for `hold_ms`.
  - If rebound/gravity pushes position outside `tolerance`, reset the hold timer and drive back to target.
  - Keep checking `abort()` and `retarget()` on every control step during the hold so a new AF-C target or `Stop` interrupts immediately with zero added latency.
- [ ] Add host simulator tests in `tools/hosttest/` covering:
  - Backlash/rebound disturbance injected during hold (verifies recovery before `SERVO_OK`)
  - Immediate `abort()` and `retarget()` exit during hold
  - Zero hold delay when `hold_ms == 0` (`Scan` / `Drive`)

### Phase 3 — Fix B: Properly Scoped `forecast06()` Gate for Static AF-S Moves (`src/emount.c`, `src/main.c`)
- [ ] Gate `forecast06()` inside `status06_focus()` via an explicit flag enabled **only** for static non-silent `EM_REC_MOVE` (modes `0` / `3`) and cleared on leg completion, retarget, `Scan`, `Drive`, or `0x34` timed moves.
- [ ] Add host unit tests proving:
  - Static AF-S `Move` reports exact measured position `at` in `0x06 pl[2..3]`
  - `Scan`, `Drive`, and retargeted AF-C moves retain full `forecast06()` prediction

### Phase 4 — Optional Fallback Investigation (Only If Phases 2–3 Are Insufficient)
- [ ] If a body still hunts specifically during CDAF `Scan` (`0x1F`), inspect `focus_scan()` run-up/braking tolerances or test a build-time comparison of `0x07 pl[0] = 0x01` vs. `0x02` (noting `0x02` trades away video AF).

### Phase 5 — Safe Hardware A/B Verification
- [ ] Package test build via `tools/mac_updater/build.sh --firmware build/ea9-rebuild-release.bin`.
- [ ] A/B test on camera across AF-S (center + off-axis, single-shot + close-to-infinity) and AF-C (moving subject + video).
- [ ] Keep official `v2.5.0` and `ea9-flash-backup-1.8-stock.bin` on hand for instant 1-click rollback.
