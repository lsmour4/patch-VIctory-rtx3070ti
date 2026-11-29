# Reusable Patch Kit — VIctory for Ryzen 7 5700X + RTX 3070 Ti (8 GB)

> 🌐 **Language:** [Português (README.md)](./README.md) | English

This repository contains a **2-tier reusable patch kit** that applies all empirically validated optimizations for **VIctory** (GTA VI Xbox Series X/S on Windows) tuned for **AMD Ryzen 7 5700X (8C/16T Zen 3) + NVIDIA GeForce RTX 3070 Ti (8 GB VRAM) + 32 GB RAM + SSD**.

> **Status:** validated on upstream `VIctory-NVIDIA-2026.11.29.01` (baseline `206978c`).

---

## Kit Files

- [`Apply-RTX3070Ti-Zen3-Patch.ps1`](./Apply-RTX3070Ti-Zen3-Patch.ps1) — Automatic **2-tier** patch applicator:
  1. **Tier 1 (`git apply --3way`):** applies [`rtx3070ti-zen3.patch`](./rtx3070ti-zen3.patch) directly when the upstream source matches closely.
  2. **Tier 2 (symbol anchors):** if a future VIctory release shifts lines or files, locates each function/block by anchor (`default_card_limits_mb`, `base_level`, `from_base`, `upload_from`, `resolve_jobs`, `SETTINGS`, etc.) and applies idempotently, reporting `MANUAL_REVIEW_NEEDED` if anything requires manual inspection.
- [`rtx3070ti-zen3.patch`](./rtx3070ti-zen3.patch) — Full unified diff for `VIctory-NVIDIA-2026.11.29.01`.

---

## How to Apply to Any VIctory Release

1. Extract or update the VIctory source tree (e.g., `c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.29.01`).
2. Run in PowerShell:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\victory-rtx3070ti-patch\Apply-RTX3070Ti-Zen3-Patch.ps1" -RepoDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.29.01" -GameDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK" -Build -Deploy
   ```
   - `-DryRun`: simulate without modifying files.
   - `-NoGitApply`: force Tier 2 symbol-anchor patching directly.

---

## Empirical Progress & Findings (Log Summary)

During real-world testing in *free-roam* and *cutscenes*, each bottleneck was isolated via `victory_gpu` telemetry logs:

1. **Storage (HDD → SSD + 24–32 GB Pagefile):**
   - On a mechanical HDD (`F:`), **`49,880` textures** were skipped as `unmapped` (`999 memory not there` in 5s).
   - Moving the game to an **SSD (`C:`)** dropped `memory not there` to **`75`**.

2. **Safe Mip-Bias (`VICTORY_MIP_BIAS=1`):**
   - Skips *mip 0* only on large placed 2D textures (`>= 2048px`, `>= 4 mips`), with safe SRV clamping (`TEXTURE2D` and `TEXTURE2DARRAY`) and `upload_from` / `title_span` deduplication.
   - Reduced texture VRAM footprint from **`12,728 MB` → `1,888–2,619 MB`**, preserving 1440p + DLSS sharpness.
   - *Quick runtime revert:* `.\victory.exe play --set VICTORY_MIP_BIAS=0`.

3. **Dedicated `<= 8 GiB` Card-Buffer Tier (`shadow.rs`):**
   - Tuned to `(0, (budget_mb * 18 / 100).clamp(512, 1344))` (512 KiB floor aligned with `#641`, `1,344 MiB` ceiling for 8 GB cards — `~1,110–1,304 MiB` on the RTX 3070 Ti DXGI budget).
   - **Measured impact:** eliminated **`17.0 ms/frame` of CPU `snapshots`** and **`13.3 ms/frame` of PC RAM scans** (`0.0 ms` in both). *(Lowering to `960 MB` caused `snapshots` to jump back to `11.1 ms`.)*

4. **Ryzen 7 5700X (8C/16T) CPU Contention & Batching:**
   - Running `8` `wide` threads + `8` `land` threads + `PASSES_HOT=1` caused contention across the 8 physical cores (`GetWriteWatch = 13.6 ms`, `submission lock = 5.0 ms`).
   - Tuning to **`VICTORY_WIDE_THREADS=4`**, **`VICTORY_LAND_THREADS=4`**, **`VICTORY_LAND_SKIP=1`**, **`VICTORY_PASSES_HOT=0`**, **`VICTORY_JOIN_PARTS=16`**, and **`VICTORY_JOIN_LISTS=96`** cut `GetWriteWatch` in half (**`5.1–5.4 ms`**) and zeroed `submission lock` (**`0.0 ms`**).
   - Compiler flags use `-C target-cpu=znver3` (`avx2`, `bmi2`, `fma`, `lzcnt`), `lto = "thin"`, and `codegen-units = 1` in `[profile.release]` (keeping `[profile.diag]` fast with `lto = false`).
   - `VICTORY_WARM_JOBS` (`14` on 5700X) is injected **only** into the child `victory preload` process, keeping `8` workers during gameplay for 32 GB RAM.

5. **"Phantom" `1,875 MB` Reserve in `--series-s`:**
   - The upstream default `VICTORY_CARD_ROOM_FOR_TARGETS_MB=3072` (sized for Series X) never released on Series S (where render targets peak around ~`1,197 MB`), holding back **`31,455` textures (`no room`)** and causing **`441 ms` of queue lock contention** every 5s.
   - Setting **`VICTORY_CARD_ROOM_FOR_TARGETS_MB=1280`** automatically under `--series-s` and **`VICTORY_TEXTURE_ROOM_PERCENT=85`** (FG on) / **`88`** (FG ready/off) dropped the phantom reserve to `0 MB`, keeping **`~1,084–1,157 MB` free** and **`167,921` textures** streamed.

6. **Final Measured Result (Series S + Patch):**
   - Improved from **`7–12 FPS`** (`64–136 ms/frame`, Series X) to **`16.5–20.8 native FPS`** (`48–60 ms/frame` — ~**33–41 perceived FPS** with FSR 3 Frame Generation `2X`) at **`76–78%`** GPU utilization.

---

## Recommended `F1` Menu Settings

- **`VIctory-NVIDIA-2026.11.29.01` Upstream Gains:** includes built-in `VICTORY_GPU_RO_SKIP=1` (`-69%` to `-94%` `waiting for flights`), `VICTORY_CARD_AWAKE=0`, `alias_rt`, `VICTORY_BVH_MISS=1`, and `VICTORY_NAN_SCRUB=1` on top of all patch optimizations below.
- **Profile:** `--series-s` provides the best FPS/VRAM balance on the RTX 3070 Ti (use `--dlss quality` to take advantage of GPU headroom).
- **FPS & Audio/Video Sync:** set **`FPS = 30`** in the `F1` menu (prevents video speedup above 30 FPS without the `SimRate` patch) and enable **`FRAME GENERATION = 2X FSR 3`** if desired.
- **Preload:** run **`PRELOAD SHADERS`** whenever updating `victory.exe` or the NVIDIA driver.
