<#
.SYNOPSIS
    Aplica as otimizacoes RTX 3070 Ti (8 GB) + Ryzen 7 5700X (Zen 3) a qualquer versao futura do codigo-fonte do VIctory.

.DESCRIPTION
    Estrategia em 2 camadas:
      - Camada 1 (Exata / 3-way): tenta aplicar `rtx3070ti-zen3.patch` via `git apply`.
      - Camada 2 (Resiliente a versoes futuras): se o codigo upstream mudou de linhas/contexto,
        aplica cada arquivo de forma independente e idempotente via ancoras de simbolos Rust/TOML/PS1.

.PARAMETER RepoDir
    Pasta do codigo-fonte do VIctory (padrao: c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.28.03).

.PARAMETER GameDir
    Pasta do jogo onde fica `game_scarlett_master.exe` (padrao: c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK).

.PARAMETER Build
    Executa `cargo test --locked -p victory` (testes de play/warm/build_config) e `cargo build --release --locked -p victory` apos aplicar o patch.

.PARAMETER Deploy
    Faz backup idempotente de `victory.exe` -> `victory.exe.bak` e copia `target\release\victory.exe` para `$GameDir` com validacao SHA-256.

.PARAMETER DryRun
    Apenas simula e reporta o status por arquivo sem gravar alteracoes.

.PARAMETER NoGitApply
    Pula a Camada 1 (`git apply`) e testa/aplica diretamente via ancoras de simbolos (Camada 2).
#>
[CmdletBinding()]
param(
    [string]$RepoDir = 'c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK\VIctory-NVIDIA-2026.11.28.03',
    [string]$GameDir = 'c:\Games\GTA6.Xbox.v1.0.2.1-CYBERLEEK',
    [switch]$Build,
    [switch]$Deploy,
    [switch]$DryRun,
    [switch]$NoGitApply
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$PatchFile = Join-Path $PSScriptRoot 'rtx3070ti-zen3.patch'

if (-not (Test-Path -LiteralPath $RepoDir)) {
    throw "RepoDir nao encontrado: $RepoDir"
}
$RepoDir = (Resolve-Path -LiteralPath $RepoDir).Path

function Read-TextRaw([string]$Path) {
    [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-TextRaw([string]$Path, [string]$Content) {
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
}

function Detect-Newline([string]$Text) {
    if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
}

function Normalize-LF([string]$Text) {
    $Text -replace "`r`n", "`n"
}

function Restore-Newline([string]$Text, [string]$Nl) {
    $lf = Normalize-LF $Text
    if ($Nl -eq "`r`n") { $lf -replace "`n", "`r`n" } else { $lf }
}

function Replace-OnceRegex([string]$Text, [string]$Pattern, [string]$Replacement) {
    $rx = [regex]::new($Pattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
    $m = $rx.Match($Text)
    if (-not $m.Success) { return $null }
    $rx.Replace($Text, $Replacement, 1)
}

function Test-AllAlreadyApplied([string]$Root) {
    $checks = @(
        @{ Path = 'Cargo.toml'; Has = 'lto = "thin"' },
        @{ Path = '.cargo\config.toml'; Has = 'target-cpu=znver3' },
        @{ Path = 'crates\victory-gpu\src\shadow.rs'; Has = 'EIGHT_GIB_MB' },
        @{ Path = 'crates\victory-gpu\src\resource.rs'; Has = 'fn parse_mip_bias' },
        @{ Path = 'crates\victory-gpu\src\descriptor\host.rs'; Has = 'fn from_base(desc: &mut D3D12_SHADER_RESOURCE_VIEW_DESC, base: u32, own_mips: u32)' },
        @{ Path = 'crates\victory-gpu\src\texture.rs'; Has = 'fn effective_upload_first' },
        @{ Path = 'apps\victory\src\warm.rs'; Has = 'fn resolve_jobs' },
        @{ Path = 'apps\victory\src\play.rs'; Has = '"VICTORY_CARD_ROOM_FOR_TARGETS_MB"' },
        @{ Path = 'scripts\play-foxhound.ps1'; Has = 'VICTORY_CARD_ROOM_FOR_TARGETS_MB' },
        @{ Path = 'crates\victory-gpu\src\cores.rs'; Has = 'fn parse_helper_priority' }
    )
    foreach ($c in $checks) {
        $p = Join-Path $Root $c.Path
        if (-not (Test-Path -LiteralPath $p)) { return $false }
        if (-not (Read-TextRaw $p).Contains($c.Has)) { return $false }
    }
    $true
}

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result([string]$File, [string]$Status, [string]$Detail) {
    $results.Add([pscustomobject]@{ File = $File; Status = $Status; Detail = $Detail })
}

# --- Tier 1: Git Apply (Exact / 3-way) ---
$usedGitApply = $false
if ((-not $NoGitApply) -and (Test-Path -LiteralPath $PatchFile) -and (Get-Command git -ErrorAction SilentlyContinue)) {
    if (Test-AllAlreadyApplied $RepoDir) {
        Write-Host "Todas as otimizacoes ja estao presentes em $RepoDir." -ForegroundColor Green
        $usedGitApply = $true
        foreach ($f in @('Cargo.toml','.cargo/config.toml','apps/victory/tests/build_config.rs','crates/victory-gpu/src/shadow.rs','crates/victory-gpu/src/resource.rs','crates/victory-gpu/src/descriptor/host.rs','crates/victory-gpu/src/texture.rs','apps/victory/src/warm.rs','apps/victory/src/play.rs','scripts/play-foxhound.ps1','crates/victory-gpu/src/cores.rs')) {
            Add-Result $f 'ALREADY_APPLIED' 'Ja presente no codigo-fonte'
        }
    } else {
        $isGitRepo = Test-Path -LiteralPath (Join-Path $RepoDir '.git')
        Push-Location $RepoDir
        try {
            $checkArgs = if ($isGitRepo) { @('apply', '--check', '--3way', $PatchFile) } else { @('apply', '--check', $PatchFile) }
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $null = & git @checkArgs 2>&1
                $gitCheckExit = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevEap
            }
            if ($gitCheckExit -eq 0) {
                if (-not $DryRun) {
                    $applyArgs = if ($isGitRepo) { @('apply', '--3way', $PatchFile) } else { @('apply', $PatchFile) }
                    & git @applyArgs
                    if ($LASTEXITCODE -ne 0) { throw "git apply falhou com codigo $LASTEXITCODE" }
                }
                $usedGitApply = $true
                $stat = & git apply --numstat $PatchFile
                foreach ($line in $stat) {
                    $parts = $line -split "`t"
                    if ($parts.Count -ge 3) {
                        Add-Result $parts[2] ($(if ($DryRun) { 'WOULD_APPLY_GIT' } else { 'APPLIED_GIT' })) 'Patch aplicado via git apply'
                    }
                }
            } else {
                Write-Host 'Camada 1 (git apply) encontrou diferencas de contexto; iniciando Camada 2 (ancoras de simbolos)...' -ForegroundColor Yellow
            }
        } finally {
            Pop-Location
        }
    }
}

# --- Tier 2: Version-Resilient Symbol / Anchor Patching ---
function Patch-File([string]$RelPath, [scriptblock]$Handler) {
    $full = Join-Path $RepoDir ($RelPath -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full)) {
        $out = & $Handler $null $full
    } else {
        $raw = Read-TextRaw $full
        $nl = Detect-Newline $raw
        $norm = Normalize-LF $raw
        $out = & $Handler $norm $full
        if ($out.Status -eq 'APPLIED_ANCHOR') {
            if ($DryRun) {
                $out.Status = 'WOULD_APPLY_ANCHOR'
            } else {
                Write-TextRaw $full (Restore-Newline $out.Content $nl)
            }
        }
    }
    Add-Result $RelPath $out.Status $out.Detail
}

if (-not $usedGitApply) {

    # 1. Cargo.toml
    Patch-File 'Cargo.toml' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('lto = "thin"') -and $text -match '\[profile\.diag\][\s\S]*?lto = false') {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'Perfis release e diag ja configurados' }
        }
        $t = $text
        if (-not $t.Contains('lto = "thin"')) {
            $t2 = Replace-OnceRegex $t '(\[profile\.release\][^\[]*?debug\s*=\s*"[^"]+"\n)' "`$1lto = `"thin`"`ncodegen-units = 1`n"
            if ($null -eq $t2) {
                $t2 = Replace-OnceRegex $t '(\[profile\.release\]\n)' "`$1lto = `"thin`"`ncodegen-units = 1`n"
            }
            if ($null -eq $t2) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora [profile.release] nao encontrada' } }
            $t = $t2
        }
        if ($t -match '\[profile\.diag\]' -and -not ($t -match '\[profile\.diag\][\s\S]*?lto = false')) {
            $t2 = Replace-OnceRegex $t '(\[profile\.diag\]\n(?:inherits\s*=\s*"release"\n)?)' "`$1lto = false`ncodegen-units = 16`n"
            if ($null -eq $t2) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora [profile.diag] nao encontrada' } }
            $t = $t2
        }
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'ThinLTO release + diag override aplicados' }
    }

    # 2. .cargo/config.toml
    Patch-File '.cargo/config.toml' {
        param($text, $full)
        if ($null -eq $text) {
            if (-not $DryRun) {
                Write-TextRaw $full "[target.x86_64-pc-windows-msvc]`r`nrustflags = [`"-C`", `"target-cpu=znver3`"]`r`n"
                return @{ Status = 'APPLIED_ANCHOR'; Detail = '.cargo/config.toml criado com znver3' }
            }
            return @{ Status = 'WOULD_APPLY_ANCHOR'; Detail = 'Criaria .cargo/config.toml com znver3' }
        }
        if ($text.Contains('target-cpu=znver3')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'target-cpu=znver3 ja presente' }
        }
        if ($text -match '\[target\.x86_64-pc-windows-msvc\]') {
            return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Secao [target.x86_64-pc-windows-msvc] ja existe com outras rustflags' }
        }
        $t = $text.TrimEnd() + "`n`n[target.x86_64-pc-windows-msvc]`nrustflags = [`"-C`", `"target-cpu=znver3`"]`n"
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'rustflags znver3 adicionado' }
    }

    # 3. apps/victory/tests/build_config.rs
    Patch-File 'apps/victory/tests/build_config.rs' {
        param($text, $full)
        $expected = @'
use std::path::PathBuf;

fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .and_then(|p| p.parent())
        .expect("workspace root")
        .to_path_buf()
}

fn section_entries(toml_text: &str, section: &str) -> Vec<(String, String)> {
    let target_header = format!("[{section}]");
    let mut in_section = false;
    let mut out = Vec::new();
    for raw in toml_text.lines() {
        let line = raw.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            in_section = line == target_header;
            continue;
        }
        if in_section && let Some((k, v)) = line.split_once('=') {
            out.push((k.trim().to_owned(), v.trim().to_owned()));
        }
    }
    out
}

fn get_entry<'a>(entries: &'a [(String, String)], key: &str) -> Option<&'a str> {
    entries.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str())
}

#[test]
fn release_profile_enables_thin_lto_and_single_cgu() {
    let cargo_toml = std::fs::read_to_string(repo_root().join("Cargo.toml")).expect("read Cargo.toml");
    let release = section_entries(&cargo_toml, "profile.release");
    assert_eq!(get_entry(&release, "debug"), Some("\"line-tables-only\""));
    assert_eq!(get_entry(&release, "lto"), Some("\"thin\""));
    assert_eq!(get_entry(&release, "codegen-units"), Some("1"));
}

#[test]
fn diag_profile_overrides_lto_and_cgus_for_fast_iteration() {
    let cargo_toml = std::fs::read_to_string(repo_root().join("Cargo.toml")).expect("read Cargo.toml");
    let diag = section_entries(&cargo_toml, "profile.diag");
    assert_eq!(get_entry(&diag, "inherits"), Some("\"release\""));
    assert_eq!(get_entry(&diag, "lto"), Some("false"));
    assert_eq!(get_entry(&diag, "codegen-units"), Some("16"));
}

#[test]
fn cargo_config_preserves_xtask_alias_and_targets_znver3() {
    let config_toml =
        std::fs::read_to_string(repo_root().join(".cargo").join("config.toml")).expect("read .cargo/config.toml");
    let alias = section_entries(&config_toml, "alias");
    assert_eq!(get_entry(&alias, "xtask"), Some("\"run --quiet --package xtask --\""));

    let msvc = section_entries(&config_toml, "target.x86_64-pc-windows-msvc");
    assert_eq!(get_entry(&msvc, "rustflags"), Some("[\"-C\", \"target-cpu=znver3\"]"));

    if cfg!(all(target_arch = "x86_64", target_os = "windows", target_env = "msvc"))
        && std::env::var_os("RUSTFLAGS").is_none()
    {
        for (feature, enabled) in [
            ("avx2", cfg!(target_feature = "avx2")),
            ("bmi2", cfg!(target_feature = "bmi2")),
            ("fma", cfg!(target_feature = "fma")),
            ("lzcnt", cfg!(target_feature = "lzcnt")),
        ] {
            assert!(
                enabled,
                "znver3 ISA extension `{feature}` must be active under .cargo/config.toml"
            );
        }
    }
}
'@
        if ($null -eq $text) {
            if ($DryRun) { return @{ Status = 'WOULD_APPLY_ANCHOR'; Detail = 'Criaria build_config.rs' } }
            Write-TextRaw $full ((Normalize-LF $expected) + "`n")
            return @{ Status = 'APPLIED_ANCHOR'; Content = $expected; Detail = 'Teste de configuracao criado' }
        }
        if ($text.Contains('release_profile_enables_thin_lto_and_single_cgu')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'build_config.rs ja presente' }
        }
        return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'build_config.rs existe com conteudo diferente' }
    }

    # 4. crates/victory-gpu/src/shadow.rs
    Patch-File 'crates/victory-gpu/src/shadow.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('EIGHT_GIB_MB') -and $text.Contains('clamp(512, 1280)')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'Faixa <= 8 GiB (16%, 512..1280 MiB) ja presente' }
        }
        if ($text.Contains('EIGHT_GIB_MB')) {
            $t = $text.Replace('(budget_mb * 12 / 100).clamp(512, 896)', '(budget_mb * 16 / 100).clamp(512, 1280)')
            $t = $t.Replace('(budget_mb * 16 / 100).clamp(768, 1280)', '(budget_mb * 16 / 100).clamp(512, 1280)')
            $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(4 * GIB)), (16, 512));', 'assert_eq!(default_card_limits_mb(Some(4 * GIB)), (16, 655));')
            $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(4 * GIB)), (16, 768));', 'assert_eq!(default_card_limits_mb(Some(4 * GIB)), (16, 655));')
            $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(6169 * MIB)), (16, 740));', 'assert_eq!(default_card_limits_mb(Some(6169 * MIB)), (16, 987));')
            $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(7249 * MIB)), (16, 869));', 'assert_eq!(default_card_limits_mb(Some(7249 * MIB)), (16, 1159));')
            $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(8 * GIB)), (16, 896));', 'assert_eq!(default_card_limits_mb(Some(8 * GIB)), (16, 1280));')
            return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'Faixa <= 8 GiB atualizada para (16%, 512..1280 MiB)' }
        }
        $t = Replace-OnceRegex $text '(fn default_card_limits_mb\(local_vram_budget: Option<u64>\) -> \(u64, u64\) \{\n(?:.*\n)*?\s*let budget_mb = budget_bytes >> 20;\n)\s*const TWELVE_GIB_MB: u64 = 12 \* 1024;\n\s*const TWENTY_GIB_MB: u64 = 20 \* 1024;\n\s*if budget_mb <= TWELVE_GIB_MB \{' "`$1    const EIGHT_GIB_MB: u64 = 8 * 1024;`n    const TWELVE_GIB_MB: u64 = 12 * 1024;`n    const TWENTY_GIB_MB: u64 = 20 * 1024;`n    if budget_mb <= EIGHT_GIB_MB {`n        (16, (budget_mb * 16 / 100).clamp(512, 1280))`n    } else if budget_mb <= TWELVE_GIB_MB {"
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora default_card_limits_mb nao encontrada' } }
        $t = $t.Replace('assert_eq!(default_card_limits_mb(Some(8 * GIB)), (16, 1474));',
            "assert_eq!(default_card_limits_mb(Some(4 * GIB)), (16, 655));`n        assert_eq!(default_card_limits_mb(Some(6169 * MIB)), (16, 987));`n        assert_eq!(default_card_limits_mb(Some(7249 * MIB)), (16, 1159));`n        assert_eq!(default_card_limits_mb(Some(8 * GIB)), (16, 1280));`n        assert_eq!(default_card_limits_mb(Some(8193 * MIB)), (16, 1474));`n        assert_eq!(default_card_limits_mb(Some(10 * GIB)), (16, 1843));")
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'Faixa <= 8 GiB (16%, 512..1280 MiB) aplicada' }
    }

    # 5. crates/victory-gpu/src/resource.rs
    Patch-File 'crates/victory-gpu/src/resource.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn parse_mip_bias')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'VICTORY_MIP_BIAS ja presente' }
        }
        $helpers = @'
#[cfg(windows)]
fn parse_mip_bias(raw: Option<&str>) -> u32 {
    raw.and_then(|v| v.trim().parse::<u32>().ok())
        .map_or(0, |b| b.min(4))
}

/// Minimum mip level kept on the card for large (`>= 2048` on either side,
/// `>= 4` mips) placed 2D textures the title fills (`VICTORY_MIP_BIAS`, 0 to 4;
/// 0: off).
#[cfg(windows)]
pub(crate) fn mip_bias() -> u32 {
    static BIAS: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
    *BIAS.get_or_init(|| parse_mip_bias(std::env::var("VICTORY_MIP_BIAS").ok().as_deref()))
}

#[cfg(windows)]
pub(crate) fn biased_first_for(desc: &ResourceDesc, first: u32, bias: u32) -> u32 {
    const TEXTURE_2D: u32 = 3;
    if bias == 0
        || !fills(desc)
        || desc.dimension != TEXTURE_2D
        || desc.depth_or_array_size != 1
        || desc.mip_levels < 4
        || desc.sample_count > 1
        || (desc.width < 2048 && desc.height < 2048)
    {
        return first;
    }
    first.max(bias.min(u32::from(desc.mip_levels) - 1))
}

#[cfg(windows)]
fn base_level_for(desc: &ResourceDesc, first: u32, bias: u32) -> u32 {
    const TEXTURE_2D: u32 = 3;
    let first = biased_first_for(desc, first, bias);
    if first == 0
        || !fills(desc)
        || desc.dimension != TEXTURE_2D
        || desc.depth_or_array_size != 1
        || desc.mip_levels <= 1
        || desc.sample_count > 1
    {
        return 0;
    }
    let Some(t) = texture_layout(desc).filter(|t| t.planes.len() == 1) else {
        return 0;
    };
    let layout = &t.planes[0].layout;
    if layout.desc.swizzle.xor() {
        return 0;
    }
    let block = u64::from(layout.desc.block.max(1));
    let mut base = read_from(layout, first).min(u32::from(desc.mip_levels) - 1);
    let whole = |side: u64| side != 0 && side.is_multiple_of(block);
    while base > 0 && !(whole(desc.width >> base) && whole(u64::from(desc.height) >> base)) {
        base -= 1;
    }
    base
}

#[cfg(windows)]
fn base_level(desc: &ResourceDesc, first: u32) -> u32 {
    base_level_for(desc, first, mip_bias())
}

#[cfg(windows)]
fn hosted_base_for(desc: &ResourceDesc, wanted: u32, viewed: u32, bias: u32) -> u32 {
    let first = wanted.min(viewed);
    if first != u32::MAX {
        base_level_for(desc, first, bias)
    } else if bias > 0 {
        base_level_for(desc, 0, bias)
    } else {
        0
    }
}

#[cfg(windows)]
fn placed_bytes_from_for(desc: &[u32; 14], first: u32, bias: u32) -> Option<u64> {
    let whole = placed_bytes(desc)?;
    if first == 0 && bias == 0 {
        return Some(whole);
    }
    // SAFETY: 56 bytes in the description's layout.
    let d = unsafe { desc.as_ptr().cast::<ResourceDesc>().read_unaligned() };
    let first = if first == 0 && bias > 0 {
        base_level_for(&d, 0, bias)
    } else {
        biased_first_for(&d, first, bias)
    };
    if first == 0 {
        return Some(whole);
    }
    let Some(t) = texture_layout(&d).filter(|t| t.planes.len() == 1) else {
        return Some(whole);
    };
    let layout = &t.planes[0].layout;
    Some(layout.bytes_from(read_from(layout, first)).min(whole))
}
'@
        $t = Replace-OnceRegex $text '#\[cfg\(windows\)\]\nfn base_level\(desc: &ResourceDesc, first: u32\) -> u32 \{[\s\S]*?\n\}' (Normalize-LF $helpers)
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora fn base_level nao encontrada' } }

        $pbf = @'
#[cfg(windows)]
pub(crate) fn placed_bytes_from(desc: &[u32; 14], first: u32) -> Option<u64> {
    let bias = mip_bias();
    if !held_only() || (first == 0 && bias == 0) {
        return placed_bytes(desc);
    }
    type Known = std::collections::HashMap<([u32; 14], u32), Option<u64>>;
    thread_local! {
        static KNOWN: std::cell::RefCell<Known> = std::cell::RefCell::default();
    }
    KNOWN.with(|known| {
        *known.borrow_mut().entry((*desc, first)).or_insert_with(|| {
            placed_bytes_from_for(desc, first, bias)
        })
    })
}
'@
        $t = Replace-OnceRegex $t '#\[cfg\(windows\)\]\npub\(crate\) fn placed_bytes_from\(desc: &\[u32; 14\], first: u32\) -> Option<u64> \{[\s\S]*?\n\}' (Normalize-LF $pbf)
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora placed_bytes_from nao encontrada' } }

        $t = Replace-OnceRegex $t 'let first = wanted\.min\(viewed\);\n\s*if first != u32::MAX \{\n\s*base = base_level\(&r\.desc, first\);\n\s*\}' 'base = hosted_base_for(&r.desc, wanted, viewed, mip_bias());'
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora hosted wanted.min(viewed) nao encontrada' } }

        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'VICTORY_MIP_BIAS + guards NPOT/sweep aplicados' }
    }

    # 6. crates/victory-gpu/src/descriptor/host.rs
    Patch-File 'crates/victory-gpu/src/descriptor/host.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn from_base(desc: &mut D3D12_SHADER_RESOURCE_VIEW_DESC, base: u32, own_mips: u32)')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'from_base clamping ja presente' }
        }
        $t = Replace-OnceRegex $text 'from_base\(desc, copy\.base\);' "// SAFETY: a live resource.`n                    let own = unsafe { texture.GetDesc() };`n                    from_base(desc, copy.base, u32::from(own.MipLevels));"
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora from_base(desc, copy.base) nao encontrada' } }

        $newFromBase = @'
fn from_base(desc: &mut D3D12_SHADER_RESOURCE_VIEW_DESC, base: u32, own_mips: u32) {
    let own_mips = own_mips.max(1);
    let adjust = |most: &mut u32, levels: &mut u32, clamp: &mut f32| {
        let lost = base.saturating_sub(*most);
        *most = most.saturating_sub(base).min(own_mips - 1);
        let max_levels = own_mips - *most;
        if *levels != u32::MAX {
            *levels = levels.saturating_sub(lost).clamp(1, max_levels);
        }
        *clamp = (*clamp - base as f32).max(0.0);
    };
    match desc.ViewDimension {
        D3D12_SRV_DIMENSION_TEXTURE2D => {
            // SAFETY: matches ViewDimension.
            let t = unsafe { &mut desc.Anonymous.Texture2D };
            adjust(&mut t.MostDetailedMip, &mut t.MipLevels, &mut t.ResourceMinLODClamp);
        }
        D3D12_SRV_DIMENSION_TEXTURE2DARRAY => {
            // SAFETY: matches ViewDimension.
            let t = unsafe { &mut desc.Anonymous.Texture2DArray };
            adjust(&mut t.MostDetailedMip, &mut t.MipLevels, &mut t.ResourceMinLODClamp);
        }
        _ => {}
    }
}
'@
        $t = Replace-OnceRegex $t 'fn from_base\(desc: &mut D3D12_SHADER_RESOURCE_VIEW_DESC, base: u32\) \{[\s\S]*?\n\}' (Normalize-LF $newFromBase)
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora fn from_base nao encontrada' } }
        $t = $t.Replace('from_base(&mut desc, 3);', 'from_base(&mut desc, 3, 6);')
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'from_base TEXTURE2D/TEXTURE2DARRAY clamping aplicado' }
    }

    # 7. crates/victory-gpu/src/texture.rs
    Patch-File 'crates/victory-gpu/src/texture.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn effective_upload_first')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'upload_from/title_span clamping ja presente' }
        }
        $helpers = @'
fn effective_upload_first(held_only: bool, first: u32, base: u32) -> u32 {
    if held_only { first.max(base) } else { 0 }
}

fn upload_first_for(resource: This, first: u32) -> (bool, u32) {
    let held = crate::resource::held_only();
    let base = if held { crate::resource::made_copy(resource).map_or(0, |c| c.base) } else { 0 };
    (held, effective_upload_first(held, first, base))
}

'@
        $t = Replace-OnceRegex $text '(pub\(crate\) fn upload_listed\(list: &HostList, resource: This, first: u32\) -> bool \{\n)\s*let first = if crate::resource::held_only\(\) \{ first \} else \{ 0 \};' ("$helpers`$1    let (_, first) = upload_first_for(resource, first);")
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora upload_listed nao encontrada' } }

        $t = Replace-OnceRegex $t '(pub\(crate\) fn upload_from\(list: &HostList, resource: This, first: u32\) \{\n)\s*let first = if crate::resource::held_only\(\) \{ first \} else \{ 0 \};' "`$1    let (held, mut first) = upload_first_for(resource, first);"
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora upload_from nao encontrada' } }

        $t = Replace-OnceRegex $t 'if !list\.first_use\(resource as usize\) && staged_from\(resource\) <= first \{\n\s*return;\n\s*\}\n\s*let Some\(copy\) = crate::resource::host_copy\(resource\) else \{\n\s*return;\n\s*\};' @'
let first_on_list = list.first_use(resource as usize);
    if !first_on_list && staged_from(resource) <= first {
        return;
    }
    let Some(copy) = crate::resource::host_copy(resource) else {
        return;
    };
    if held && copy.base > first {
        first = copy.base;
        if !list.first_use(upload_key(resource, first)) || (!first_on_list && staged_from(resource) <= first) {
            return;
        }
    }
'@
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora host_copy em upload_from nao encontrada' } }

        $spanCode = @'
fn span_bytes_for(layout: &victory_formats::texture::Layout, first: u32, base: u32) -> u64 {
    let from = crate::resource::read_from(layout, first)
        .max(base)
        .min(layout.mips.len().saturating_sub(1) as u32);
    layout.bytes_from(from)
}

pub(crate) fn title_span(resource: This, first: u32) -> Option<(u64, u64)> {
    let (memory, desc) = crate::resource::texture_memory(resource)?;
    let layout = crate::resource::texture_layout(&desc)?;
    let layout = &layout.planes[0].layout;
    let base = crate::resource::made_copy(resource).map_or(0, |c| c.base);
    Some((memory as u64, span_bytes_for(layout, first, base)))
}
'@
        $t = Replace-OnceRegex $t 'pub\(crate\) fn title_span\(resource: This, first: u32\) -> Option<\(u64, u64\)> \{[\s\S]*?\n\}' (Normalize-LF $spanCode)
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora title_span nao encontrada' } }
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'upload_from/title_span clamping aplicado' }
    }

    # 8. apps/victory/src/warm.rs
    Patch-File 'apps/victory/src/warm.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn resolve_jobs')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'VICTORY_WARM_JOBS ja presente' }
        }
        $helpers = @'
fn parse_warm_jobs(raw: Option<&str>) -> Option<usize> {
    raw.and_then(|v| v.trim().parse::<usize>().ok())
}

fn env_warm_jobs() -> Option<usize> {
    parse_warm_jobs(std::env::var("VICTORY_WARM_JOBS").ok().as_deref())
}

fn resolve_jobs(jobs: Option<usize>, env_jobs: Option<usize>, cores: usize) -> usize {
    jobs.or(env_jobs.map(|n| n.clamp(1, 64)))
        .unwrap_or(cores.saturating_mul(2) / 3)
        .max(1)
}
'@
        $t = Replace-OnceRegex $text '(fn folder\(\) -> Result<PathBuf> \{[\s\S]*?\n\})' ("`$1`n`n" + (Normalize-LF $helpers))
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora fn folder em warm.rs nao encontrada' } }
        $t = $t.Replace('let jobs = jobs.unwrap_or(cores * 2 / 3).max(1);', 'let jobs = resolve_jobs(jobs, env_warm_jobs(), cores);')
        $t = $t.Replace('let threads = jobs.unwrap_or_else(|| std::thread::available_parallelism().map_or(4, |n| n.get()) * 2 / 3).max(1);',
            "let cores = std::thread::available_parallelism().map_or(4, |n| n.get());`n    let threads = resolve_jobs(jobs, env_warm_jobs(), cores);")
        if (-not $t.Contains('resolve_jobs(jobs, env_warm_jobs(), cores)')) {
            return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Locais de calculo de threads em warm.rs mudaram' }
        }
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'VICTORY_WARM_JOBS aplicado em warm.rs' }
    }

    # 9. apps/victory/src/play.rs
    Patch-File 'apps/victory/src/play.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn default_warm_jobs') -and $text.Contains('("VICTORY_WIDE_THREADS", "4")') -and $text.Contains('("VICTORY_LAND_THREADS", "4")') -and $text.Contains('("VICTORY_PASSES_HOT", "0")') -and $text.Contains('("VICTORY_JOIN_PARTS", "16")') -and $text.Contains('("VICTORY_JOIN_LISTS", "96")') -and $text.Contains('"VICTORY_CARD_ROOM_FOR_TARGETS_MB"') -and $text.Contains('"VICTORY_MIP_BIAS"') -and $text.Contains('if framegen { "85" } else { "88" }')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'Launcher defaults, threads Zen 3 e Series S room ja presentes' }
        }
        $t = $text
        if (-not $t.Contains('"VICTORY_JOIN_LISTS"')) {
            $t = Replace-OnceRegex $t '(\("VICTORY_JOIN_PARTS",\s*"(?:8|16)"\),)' "(`"VICTORY_JOIN_PARTS`", `"16`"),`n    (`"VICTORY_JOIN_LISTS`", `"96`"),"
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora VICTORY_JOIN_PARTS nao encontrada' } }
        } else {
            $t = $t.Replace('("VICTORY_JOIN_PARTS", "8"),', '("VICTORY_JOIN_PARTS", "16"),')
        }
        if ($t.Contains('"VICTORY_PASSES_HOT"')) {
            $t = $t.Replace('("VICTORY_PASSES_HOT", "1"),', '("VICTORY_PASSES_HOT", "0"),')
        }
        $t = $t.Replace('("VICTORY_WIDE_THREADS", "8"),', '("VICTORY_WIDE_THREADS", "4"),')
        $t = $t.Replace('("VICTORY_LAND_THREADS", "8"),', '("VICTORY_LAND_THREADS", "4"),')
        $extraMap = @()
        if (-not $t.Contains('"VICTORY_HELPER_PRIORITY"')) { $extraMap += '    ("VICTORY_HELPER_PRIORITY", "1"),' }
        if (-not $t.Contains('"VICTORY_WIDE_THREADS"')) { $extraMap += '    ("VICTORY_WIDE_THREADS", "4"),' }
        if (-not $t.Contains('"VICTORY_LAND_THREADS"')) { $extraMap += '    ("VICTORY_LAND_THREADS", "4"),' }
        if (-not $t.Contains('"VICTORY_LAND_SKIP"')) { $extraMap += '    ("VICTORY_LAND_SKIP", "1"),' }
        if (-not $t.Contains('"VICTORY_PASSES_HOT"')) { $extraMap += '    ("VICTORY_PASSES_HOT", "0"),' }
        if ($extraMap.Count -gt 0) {
            $t = Replace-OnceRegex $t '(\("VICTORY_MAP_THREADS",\s*"1"\),)' ("`$1`n" + ($extraMap -join "`n"))
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora VICTORY_MAP_THREADS nao encontrada' } }
        }
        if (-not $t.Contains('"VICTORY_MIP_BIAS"')) {
            $t = Replace-OnceRegex $t '(\("VICTORY_QUEUE_HOST_TEXTURES",\s*"0"\),)' "`$1`n    (`"VICTORY_MIP_BIAS`", `"1`"),"
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora VICTORY_QUEUE_HOST_TEXTURES nao encontrada' } }
        }
        if (-not $t.Contains('"VICTORY_CARD_ROOM_FOR_TARGETS_MB"')) {
            $t = Replace-OnceRegex $t '(if !series_s \{\s*match res \{\s*"1440" => set\("VICTORY_NATIVE_1440P", "1"\),\s*"1080to1440" => set\("VICTORY_RENDER_1080P", "1"\),\s*_ => \{\}\s*\}\s*\})' "`$1 else {`n        set(`"VICTORY_CARD_ROOM_FOR_TARGETS_MB`", `"1280`");`n    }"
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora if !series_s nao encontrada' } }
        }
        if (-not $t.Contains('"VICTORY_WARM_JOBS"')) {
            $t = Replace-OnceRegex $t '(\s*"VICTORY_LOG",)' "`$1`n    `"VICTORY_WARM_JOBS`","
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora KEPT VICTORY_LOG nao encontrada' } }
        }
        if (-not $t.Contains('fn default_warm_jobs')) {
            $t = Replace-OnceRegex $t '(pub\(crate\) fn preload\(exe: &Path\) \{)' "fn default_warm_jobs(parallelism: Option<usize>) -> usize {`n    parallelism.map_or(4, |n| n.saturating_sub(2).max(1))`n}`n`n`$1`n    let warm_jobs = default_warm_jobs(std::thread::available_parallelism().ok().map(|n| n.get()));"
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora preload(exe) nao encontrada' } }
            $t = Replace-OnceRegex $t 'std::process::Command::new\(program\)\s*\.arg\("preload"\)\s*\.arg\(&folder\)\s*(?://[^\n]*\n\s*)?\.env_remove\("VICTORY_LOG_FILE"\)\s*\.status\(\)' @'
let mut cmd = std::process::Command::new(program);
        cmd.arg("preload")
            .arg(&folder)
            // Its own lines in this window; the start's log is the title's.
            .env_remove("VICTORY_LOG_FILE");
        if std::env::var_os("VICTORY_WARM_JOBS").is_none_or(|v| v.is_empty()) {
            cmd.env("VICTORY_WARM_JOBS", warm_jobs.to_string());
        }
        cmd.status()
'@
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora Command::new em preload nao encontrada' } }
        }
        $t = $t.Replace('if framegen { "80" } else { "86" }', 'if framegen { "85" } else { "88" }')
        $t = $t.Replace('if framegen { "78" } else { "80" }', 'if framegen { "85" } else { "88" }')
        $t = $t.Replace('assert_eq!((get("VICTORY_FRAMEGEN"), get("VICTORY_FRAMEGEN_X")), (Some("1"), Some("0")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("86"));', 'assert_eq!((get("VICTORY_FRAMEGEN"), get("VICTORY_FRAMEGEN_X")), (Some("1"), Some("0")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("88"));')
        $t = $t.Replace('assert_eq!((get("VICTORY_FRAMEGEN"), get("VICTORY_FRAMEGEN_X")), (Some("1"), Some("0")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("80"));', 'assert_eq!((get("VICTORY_FRAMEGEN"), get("VICTORY_FRAMEGEN_X")), (Some("1"), Some("0")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("88"));')
        $t = $t.Replace('assert_eq!((get("VICTORY_DLSS_MODE"), get("VICTORY_FRAMEGEN_X")), (Some("performance"), Some("6")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("80"));', 'assert_eq!((get("VICTORY_DLSS_MODE"), get("VICTORY_FRAMEGEN_X")), (Some("performance"), Some("6")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("85"));')
        $t = $t.Replace('assert_eq!((get("VICTORY_DLSS_MODE"), get("VICTORY_FRAMEGEN_X")), (Some("performance"), Some("6")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("78"));', 'assert_eq!((get("VICTORY_DLSS_MODE"), get("VICTORY_FRAMEGEN_X")), (Some("performance"), Some("6")));' + "`n" + '        assert_eq!(get("VICTORY_TEXTURE_ROOM_PERCENT"), Some("85"));')
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'Launcher defaults, threads Zen 3, batching, preload jobs e Series S room aplicados' }
    }

    # 10. scripts/play-foxhound.ps1
    Patch-File 'scripts/play-foxhound.ps1' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains("VICTORY_MIP_BIAS = '1'") -and $text.Contains("VICTORY_WIDE_THREADS = '4'") -and $text.Contains("VICTORY_LAND_THREADS = '4'") -and $text.Contains("VICTORY_PASSES_HOT = '0'") -and $text.Contains("VICTORY_JOIN_PARTS = '16'") -and $text.Contains("VICTORY_JOIN_LISTS = '96'") -and $text.Contains('VICTORY_CARD_ROOM_FOR_TARGETS_MB') -and $text.Contains('VICTORY_WARM_JOBS') -and $text.Contains("if (`$FrameGen) { '85' } else { '88' }")) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'play-foxhound.ps1 ja atualizado' }
        }
        $t = $text
        if (-not $t.Contains("VICTORY_JOIN_LISTS = '96'")) {
            $t = $t.Replace("VICTORY_JOIN_PARTS = '8'", "VICTORY_JOIN_PARTS = '16'; VICTORY_JOIN_LISTS = '96'")
        }
        $t = $t.Replace("VICTORY_PASSES_HOT = '1'", "VICTORY_PASSES_HOT = '0'")
        $t = $t.Replace("VICTORY_WIDE_THREADS = '8'", "VICTORY_WIDE_THREADS = '4'")
        $t = $t.Replace("VICTORY_LAND_THREADS = '8'", "VICTORY_LAND_THREADS = '4'")
        $mapExtras = @()
        if (-not $t.Contains("VICTORY_HELPER_PRIORITY = '1'")) { $mapExtras += "VICTORY_HELPER_PRIORITY = '1'" }
        if (-not $t.Contains("VICTORY_WIDE_THREADS = '4'")) { $mapExtras += "VICTORY_WIDE_THREADS = '4'" }
        if (-not $t.Contains("VICTORY_LAND_THREADS = '4'")) { $mapExtras += "VICTORY_LAND_THREADS = '4'" }
        if (-not $t.Contains("VICTORY_LAND_SKIP = '1'")) { $mapExtras += "VICTORY_LAND_SKIP = '1'" }
        if (-not $t.Contains("VICTORY_PASSES_HOT = '0'")) { $mapExtras += "VICTORY_PASSES_HOT = '0'" }
        if ($mapExtras.Count -gt 0) {
            $t = $t.Replace("VICTORY_MAP_THREADS = '1'", "VICTORY_MAP_THREADS = '1'; " + ($mapExtras -join '; '))
        }
        if (-not $t.Contains("VICTORY_MIP_BIAS = '1'")) {
            $t = $t.Replace("VICTORY_LEVELS_ON_DEMAND = '0'", "VICTORY_LEVELS_ON_DEMAND = '0'; VICTORY_MIP_BIAS = '1'")
        }
        if (-not $t.Contains('VICTORY_CARD_ROOM_FOR_TARGETS_MB')) {
            $t = Replace-OnceRegex $t "(if \(-not \`$SeriesS\) \{\s*if \(\`$Res -eq '1440'\) \{[^}]+\}\s*elseif \(\`$Res -eq '1080to1440'\) \{[^}]+\}\s*\})" "`$1`nelse { `$settings.VICTORY_CARD_ROOM_FOR_TARGETS_MB = '1280' }"
            if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora if (-not $SeriesS) em play-foxhound.ps1 nao encontrada' } }
        }
        $t = $t.Replace("if (`$FrameGen) { '80' } else { '86' }", "if (`$FrameGen) { '85' } else { '88' }")
        $t = $t.Replace("if (`$FrameGen) { '78' } else { '80' }", "if (`$FrameGen) { '85' } else { '88' }")
        if (-not $t.Contains("'VICTORY_WARM_JOBS'")) {
            $t = Replace-OnceRegex $t "(\`$paths = [^\n]*'VICTORY_FIDELITYFX_DIR')" "`$1, 'VICTORY_WARM_JOBS'"
        }
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora paths em play-foxhound.ps1 nao encontrada' } }
        if (-not $t.Contains('hadWarmJobs')) {
            $t = Replace-OnceRegex $t "(& \`$victory preload \([^\n]+\)[^\n]*)" @'
$hadWarmJobs = Test-Path Env:VICTORY_WARM_JOBS
        $prevWarmJobs = $env:VICTORY_WARM_JOBS
        if ([string]::IsNullOrWhiteSpace($env:VICTORY_WARM_JOBS)) {
            $env:VICTORY_WARM_JOBS = [string][Math]::Max([Environment]::ProcessorCount - 2, 1)
        }
        try {
            $1
        }
        finally {
            if ($hadWarmJobs) { $env:VICTORY_WARM_JOBS = $prevWarmJobs }
            else { Remove-Item Env:VICTORY_WARM_JOBS -ErrorAction SilentlyContinue }
        }
'@
        }
        if ($null -eq $t -or -not ($t.Contains('VICTORY_WARM_JOBS') -and $t.Contains("VICTORY_HELPER_PRIORITY = '1'") -and $t.Contains("VICTORY_MIP_BIAS = '1'") -and $t.Contains("VICTORY_WIDE_THREADS = '4'") -and $t.Contains("VICTORY_LAND_THREADS = '4'") -and $t.Contains("VICTORY_PASSES_HOT = '0'") -and $t.Contains("VICTORY_JOIN_PARTS = '16'") -and $t.Contains("VICTORY_JOIN_LISTS = '96'") -and $t.Contains('VICTORY_CARD_ROOM_FOR_TARGETS_MB'))) {
            return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancoras PS1 nao encontradas' }
        }
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'Paridade PowerShell + defaults Zen 3 + Series S room aplicados' }
    }

    # 11. crates/victory-gpu/src/cores.rs
    Patch-File 'crates/victory-gpu/src/cores.rs' {
        param($text, $full)
        if ($null -eq $text) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Arquivo ausente' } }
        if ($text.Contains('fn parse_helper_priority')) {
            return @{ Status = 'ALREADY_APPLIED'; Detail = 'parse_helper_priority ja presente' }
        }
        $replacement = @'
fn parse_helper_priority(raw: Option<&str>) -> Option<i32> {
    raw.and_then(|v| v.trim().parse::<i32>().ok()).map(|p| p.clamp(-2, 2))
}

fn helper_priority() -> Option<i32> {
    static PRIORITY: std::sync::OnceLock<Option<i32>> = std::sync::OnceLock::new();
    *PRIORITY.get_or_init(|| parse_helper_priority(std::env::var("VICTORY_HELPER_PRIORITY").ok().as_deref()))
}
'@
        $t = Replace-OnceRegex $text 'fn helper_priority\(\) -> Option<i32> \{[\s\S]*?\n\}' (Normalize-LF $replacement)
        if ($null -eq $t) { return @{ Status = 'MANUAL_REVIEW_NEEDED'; Detail = 'Ancora helper_priority nao encontrada' } }
        return @{ Status = 'APPLIED_ANCHOR'; Content = $t; Detail = 'parse_helper_priority extraido' }
    }
}

Write-Host "`n=== RESUMO DO PATCH ===" -ForegroundColor Cyan
$results | Format-Table -AutoSize

$manual = @($results | Where-Object { $_.Status -eq 'MANUAL_REVIEW_NEEDED' })
if ($manual.Count -gt 0) {
    throw "$($manual.Count) arquivo(s) precisam de revisao manual antes da compilacao."
}

if ($Build) {
    $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
    Push-Location $RepoDir
    try {
        Write-Host "`n=== TESTANDO & COMPILANDO (znver3 + ThinLTO) ===" -ForegroundColor Cyan
        & cargo test --locked -p victory --test build_config
        if ($LASTEXITCODE -ne 0) { throw "Testes build_config falharam ($LASTEXITCODE)" }
        & cargo test --locked -p victory --bin victory -- play::tests:: warm::tests::
        if ($LASTEXITCODE -ne 0) { throw "Testes victory falharam ($LASTEXITCODE)" }
        & cargo build --release --locked -p victory
        if ($LASTEXITCODE -ne 0) { throw "Build release falhou ($LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
}

if ($Deploy) {
    $srcExe = Join-Path $RepoDir 'target\release\victory.exe'
    $dstExe = Join-Path $GameDir 'victory.exe'
    $bakExe = Join-Path $GameDir 'victory.exe.bak'
    if (-not (Test-Path -LiteralPath $srcExe)) { throw "Executavel nao encontrado em $srcExe (rode com -Build)" }
    if ((Test-Path -LiteralPath $dstExe) -and -not (Test-Path -LiteralPath $bakExe)) {
        Copy-Item -LiteralPath $dstExe -Destination $bakExe
        Write-Host "Backup criado: $bakExe"
    }
    Copy-Item -LiteralPath $srcExe -Destination $dstExe -Force
    $h1 = (Get-FileHash -LiteralPath $srcExe -Algorithm SHA256).Hash
    $h2 = (Get-FileHash -LiteralPath $dstExe -Algorithm SHA256).Hash
    if ($h1 -ne $h2) { throw "Falha na verificacao SHA-256 ($h1 != $h2)" }
    Write-Host "Deploy concluido em $dstExe (SHA256=$h2)" -ForegroundColor Green
}
