# Patch Reutilizável — VIctory para Ryzen 7 5700X + RTX 3070 Ti (8 GB)

> 🌐 **Idioma:** Português | [English (README_EN.md)](./README_EN.md)

Este repositório contém um **patch reutilizável em 2 camadas** para aplicar todas as otimizações descobertas e validadas empiricamente no **VIctory** (GTA VI Xbox Series X/S no Windows) para o conjunto **AMD Ryzen 7 5700X (8C/16T Zen 3) + NVIDIA GeForce RTX 3070 Ti (8 GB VRAM) + 32 GB RAM + SSD**.

> **Status:** validado sobre a base `VIctory-NVIDIA-2026.11.29.01` (commit `206978c`).

---

## Arquivos do Kit

- [`Apply-RTX3070Ti-Zen3-Patch.ps1`](./Apply-RTX3070Ti-Zen3-Patch.ps1) — Aplicador automático em **2 camadas**:
  1. **Camada 1 (`git apply --3way`):** aplica [`rtx3070ti-zen3.patch`](./rtx3070ti-zen3.patch) diretamente quando o código upstream está próximo da base.
  2. **Camada 2 (âncoras de símbolos):** caso uma versão futura do VIctory altere linhas ou arquivos, localiza cada função/bloco por âncora (`default_card_limits_mb`, `base_level`, `from_base`, `upload_from`, `resolve_jobs`, `SETTINGS`, etc.) e aplica de forma idempotente, sinalizando `MANUAL_REVIEW_NEEDED` se algo exigir revisão.
- [`rtx3070ti-zen3.patch`](./rtx3070ti-zen3.patch) — Diff unificado completo sobre `VIctory-NVIDIA-2026.11.29.01`.

---

## Como Aplicar em Qualquer Versão do VIctory

1. Extraia ou atualize o código-fonte do VIctory (ex.: `c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.29.01`).
2. No PowerShell, execute:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\victory-rtx3070ti-patch\Apply-RTX3070Ti-Zen3-Patch.ps1" -RepoDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.29.01" -GameDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK" -Build -Deploy
   ```
   - `-DryRun`: apenas simula sem alterar arquivos.
   - `-NoGitApply`: força a aplicação direta via Camada 2 (âncoras).

---

## Progresso e Descobertas Empíricas (Resumo dos Logs)

Durante os testes reais em *free-roam* e *cutscenes*, cada gargalo foi isolado pelos logs do `victory_gpu`:

1. **Armazenamento (HDD → SSD + Pagefile 24–32 GB):**
   - No HD mecânico (`F:`), **`49.880` texturas** foram puladas como `unmapped` (`999 memory not there` em 5s).
   - Ao mover o jogo para o **SSD (`C:`)**, `memory not there` despencou para **`75`**.

2. **Mip-Bias Seguro (`VICTORY_MIP_BIAS=1`):**
   - Pula o *mip 0* apenas em texturas 2D *placed* grandes (`>= 2048px`, `>= 4 mips`), com *clamping* seguro de SRVs (`TEXTURE2D` e `TEXTURE2DARRAY`) e deduplicação em `upload_from` / `title_span`.
   - Reduziu a pegada de texturas na placa de **`12.728 MB` → `1.888–2.619 MB`**, preservando resolução 1440p + DLSS.
   - *Reversão rápida em runtime:* `.\victory.exe play --set VICTORY_MIP_BIAS=0`.

3. **Faixa Dedicada de Buffers `<= 8 GiB` (`shadow.rs`):**
   - Calibrada para `(0, (budget_mb * 18 / 100).clamp(512, 1344))` (piso de 512 KiB alinhado ao `#641`, limite de `1.344 MiB` para placas de 8 GB — `~1.110–1.304 MiB` no orçamento DXGI da RTX 3070 Ti).
   - **Impacto medido:** zerou os **`17.0 ms/frame` de `snapshots`** na CPU e os **`13.3 ms/frame` de varredura na RAM do PC** (`0.0 ms` em ambos). *(Reduzir para `960 MB` fez `snapshots` voltar para `11.1 ms`.)*

4. **Contenção de CPU no Ryzen 7 5700X (8C/16T) e Batching:**
   - Usar `8` threads em `wide` + `8` em `land` + `PASSES_HOT=1` gerou disputa nos 8 núcleos físicos (`GetWriteWatch = 13.6 ms`, `submission lock = 5.0 ms`).
   - Ajustar para **`VICTORY_WIDE_THREADS=4`**, **`VICTORY_LAND_THREADS=4`**, **`VICTORY_LAND_SKIP=1`**, **`VICTORY_PASSES_HOT=0`**, **`VICTORY_JOIN_PARTS=16`** e **`VICTORY_JOIN_LISTS=96`** cortou `GetWriteWatch` pela metade (**`5.1–5.4 ms`**) e zerou `submission lock` (**`0.0 ms`**).
   - O compilador usa `-C target-cpu=znver3` (`avx2`, `bmi2`, `fma`, `lzcnt`), `lto = "thin"` e `codegen-units = 1` em `[profile.release]` (mantendo `[profile.diag]` rápido com `lto = false`).
   - `VICTORY_WARM_JOBS` (`14` no 5700X) é injetado **apenas** no subprocesso `victory preload`, mantendo `8` workers em gameplay para os 32 GB de RAM.

5. **Reserva "Fantasma" de `1.875 MB` no `--series-s`:**
   - O padrão `VICTORY_CARD_ROOM_FOR_TARGETS_MB=3072` (feito para Series X) nunca liberava a reserva no Series S (onde os *render targets* chegam a ~`1.197 MB`), travando **`31.455` texturas (`no room`)** e **`441 ms` de lock** a cada 5s.
   - Com **`VICTORY_CARD_ROOM_FOR_TARGETS_MB=1280`** automático no `--series-s` e **`VICTORY_TEXTURE_ROOM_PERCENT=85`** (FG ligado) / **`88`** (FG pronto/desligado), a reserva zerou (`0 MB`), mantendo **`~1.084–1.157 MB` livres** e **`167.921` texturas** carregadas.

6. **Resultado Final Medido (Series S + Patch):**
   - Saiu de **`7–12 FPS`** (`64–136 ms/frame`, Series X) para **`16.5–20.8 FPS` nativos** (`48–60 ms/frame` — ~**33–41 FPS apresentados** com FSR 3 Frame Generation `2X`) e GPU em **`76–78%`**.

---

## Recomendações de Uso no Menu `F1`

- **Base `VIctory-NVIDIA-2026.11.29.01`:** já traz de fábrica `VICTORY_GPU_RO_SKIP=1` (`-69%` a `-94%` em `waiting for flights`), `VICTORY_CARD_AWAKE=0`, `alias_rt`, `VICTORY_BVH_MISS=1` e `VICTORY_NAN_SCRUB=1` — somados a todos os ajustes abaixo do nosso patch.
- **Perfil:** `--series-s` entrega o melhor equilíbrio de FPS/VRAM na RTX 3070 Ti (use `--dlss quality` para aproveitar a folga da GPU).
- **FPS & Sincronização Áudio/Vídeo:** deixe **`FPS = 30`** no menu `F1` (evita acelerar o vídeo acima de 30 FPS sem o patch de `SimRate`) e ative **`FRAME GENERATION = 2X FSR 3`** se desejar fluidez dobrada.
- **Preload:** rode **`PRELOAD SHADERS`** sempre que atualizar o `victory.exe` ou o driver da NVIDIA.
