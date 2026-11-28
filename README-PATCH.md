# Kit de Patch Reutilizavel — VIctory para Ryzen 7 5700X + RTX 3070 Ti (8 GB)

Este kit fica fora da pasta do codigo-fonte (`VIctory-NVIDIA-main`) para que voce possa baixar novas versoes do VIctory no futuro e reaplicar todas as otimizacoes automaticamente.

## Arquivos do Kit
- [rtx3070ti-zen3.patch](file:///f:/GTA6.Xbox.v1.0.2.1-CYBERLEEK/victory-rtx3070ti-patch/rtx3070ti-zen3.patch) — Diff unificado completo (para `git apply`).
- [Apply-RTX3070Ti-Zen3-Patch.ps1](file:///f:/GTA6.Xbox.v1.0.2.1-CYBERLEEK/victory-rtx3070ti-patch/Apply-RTX3070Ti-Zen3-Patch.ps1) — Aplicador automatico em **2 camadas**:
  1. **Camada 1 (`git apply --3way`):** Aplica o `.patch` diretamente se o codigo upstream ainda estiver compativel.
  2. **Camada 2 (Ancoras de Simbolos):** Se uma versao futura do VIctory mudar linhas/arquivos, o script localiza cada funcao por ancora (`default_card_limits_mb`, `base_level`, `from_base`, `upload_from`, `resolve_jobs`, `SETTINGS`, etc.) e aplica de forma idempotente, avisando claramente caso algum ponto exija revisao manual (`MANUAL_REVIEW_NEEDED`).

## Como Aplicar em uma Nova Versao do VIctory
1. Extraia ou atualize o codigo-fonte da nova versao do VIctory (por exemplo, em `c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.28.03`).
2. Abra o PowerShell e execute:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\victory-rtx3070ti-patch\Apply-RTX3070Ti-Zen3-Patch.ps1" -RepoDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.28.03" -GameDir "c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK" -Build -Deploy
   ```
   - Para apenas testar sem modificar nada: adicione `-DryRun`.
   - Se quiser forcar o modo por ancoras: adicione `-NoGitApply`.

## O que o Patch Otimiza
1. **CPU (Ryzen 7 5700X Zen 3):** Ativa `-C target-cpu=znver3` (AVX2/BMI2/FMA/LZCNT) e `lto = "thin"` + `codegen-units = 1` no perfil `release` (mantendo `[profile.diag]` rapido com `lto = false`).
2. **Buffers na GPU (`<= 8 GiB`):** Cria faixa dedicada de 8 GB em `shadow.rs` (`16%` do orcamento DXGI, limitado a `512..1280 MiB`), mantendo os buffers *write-target* na VRAM (~987–1159 MiB na RTX 3070 Ti) e zerando *snapshots* de CPU.
3. **Stream de Texturas (`VICTORY_MIP_BIAS=1`):** Pula o mip 0 apenas em texturas 2D *placed* grandes (`>= 2048px`, `>= 4 mips`), com *clamping* seguro de SRVs (`TEXTURE2D` e `TEXTURE2DARRAY`) e deduplicacao de uploads, cortando ~75% da VRAM de texturas sem reduzir a resolucao 1440p + DLSS.
   - *Para restaurar mip 0 temporariamente:* `.\victory.exe play --set VICTORY_MIP_BIAS=0` (ou no `victory-settings.txt`).
4. **Threads Zen 3, Batching, Series S & Preload:** `VICTORY_WIDE_THREADS=4`, `VICTORY_LAND_THREADS=4`, `VICTORY_LAND_SKIP=1`, `VICTORY_PASSES_HOT=0` (evita disputa nos 8 nucleos fisicos e corta `GetWriteWatch` pela metade), `VICTORY_JOIN_PARTS=16`, `VICTORY_JOIN_LISTS=96`, `VICTORY_HELPER_PRIORITY=1`, `VICTORY_CARD_ROOM_FOR_TARGETS_MB=1280` automatico no `--series-s` (libera ~1,8 GB de reserva fantasma), `VICTORY_TEXTURE_ROOM_PERCENT=85` (com Frame Gen) / `88` (com FG pronto/desligado) e `VICTORY_WARM_JOBS=14` apenas no processo filho `victory preload` (mantendo `8` workers em gameplay para os 32 GB de RAM).
