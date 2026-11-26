<#
.SYNOPSIS
    Restauracao Web e Local do Boot Original do Windows (Rollback UEFI/BCD).
.DESCRIPTION
    Monta a particao do sistema EFI com seguranca, restaura bootmgfw-original.efi
    para \EFI\Microsoft\Boot\bootmgfw.efi (quando disponivel), reconfigura o BCD
    ({bootmgr}) para \EFI\Microsoft\Boot\bootmgfw.efi e desmonta a particao EFI.
#>

param(
    [string]$BaseUrl = "https://raw.githubusercontent.com/atiliodev/change_logo/main",
    [string]$FallbackBaseUrl = "https://atiliodev.github.io/change_logo",
    [switch]$NoRebootPrompt,
    [switch]$ElevatedChild
)

$ErrorActionPreference = "Stop"

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

# ==============================================================================
# 0. AUTO-ELEVACAO DE PRIVILEGIOS (ADMINISTRADOR) - LOCAL OU VIA WEB (IRM | IEX)
# ==============================================================================
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[INFO] Solicitando privilegios de Administrador..." -ForegroundColor Yellow

    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-ElevatedChild")
        if ($NoRebootPrompt) { $argList += "-NoRebootPrompt" }
        Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs
    } else {
        $escapedBase     = $BaseUrl.TrimEnd('/').Replace("'", "''")
        $escapedFallback = $FallbackBaseUrl.TrimEnd('/').Replace("'", "''")
        $paramParts      = @("-BaseUrl '$escapedBase'", "-FallbackBaseUrl '$escapedFallback'", "-ElevatedChild")
        if ($NoRebootPrompt) { $paramParts += "-NoRebootPrompt" }
        $paramString = $paramParts -join " "

        $bootstrap = @"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
try {
    `$code = (Invoke-WebRequest -UseBasicParsing -Uri '$escapedBase/restore.ps1').Content
} catch {
    `$code = (Invoke-WebRequest -UseBasicParsing -Uri '$escapedFallback/restore.ps1').Content
}
if (`$code -is [byte[]]) { `$code = [System.Text.Encoding]::UTF8.GetString(`$code) }
`$code = `$code.TrimStart([char]0xFEFF)
& ([scriptblock]::Create(`$code)) $paramString
"@
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($bootstrap))
        Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encoded) -Verb RunAs
    }
    exit 0
}

function Mount-EfiPartitionSafe {
    $candidates = @("S", "Z", "Y", "X", "W", "V", "T", "R", "Q", "P")
    if (Test-Path "S:\EFI\Microsoft\Boot") {
        & mountvol S: /D 2>$null | Out-Null
    }
    $chosen = $null
    foreach ($letter in $candidates) {
        if (-not (Test-Path "${letter}:\")) {
            $chosen = $letter
            break
        }
    }
    if (-not $chosen) {
        throw "Nenhuma letra de unidade livre disponivel para montar a particao EFI."
    }
    & mountvol "${chosen}:" /S
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path "${chosen}:\EFI\Microsoft\Boot")) {
        & mountvol "${chosen}:" /D 2>$null | Out-Null
        throw "Falha ao montar a particao do sistema EFI em ${chosen}:."
    }
    return $chosen
}

$efiDrive = $null

try {
    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Cyan
    Write-Host "      RESTAURACAO DO BOOTLOADER ORIGINAL DO WINDOWS (UEFI/BCD)    " -ForegroundColor Cyan
    Write-Host "==================================================================" -ForegroundColor Cyan

    # 1. Montagem da particao EFI
    Write-Host "`n[1/4] Montando particao do sistema EFI..." -ForegroundColor Cyan
    $efiDrive = Mount-EfiPartitionSafe
    Write-Host "  [OK] Particao EFI montada em ${efiDrive}:\" -ForegroundColor Green

    $msBootDir          = "${efiDrive}:\EFI\Microsoft\Boot"
    $efiHackDir         = "${efiDrive}:\EFI\HackBGRT"
    $targetBootmgfw     = Join-Path $msBootDir "bootmgfw.efi"
    $backupBootloaderMs = Join-Path $msBootDir "bootmgfw-original.efi"
    $backupBootloaderHb = Join-Path $efiHackDir "bootmgfw-original.efi"

    # 2. Restauracao do bootmgfw-original.efi
    Write-Host "`n[2/4] Verificando e restaurando o bootloader original do Windows..." -ForegroundColor Cyan

    if (Test-Path -LiteralPath $backupBootloaderMs) {
        Copy-Item -LiteralPath $backupBootloaderMs -Destination $targetBootmgfw -Force
        Write-Host "  -> Restaurado de '$backupBootloaderMs' para '$targetBootmgfw'." -ForegroundColor Green
    } elseif (Test-Path -LiteralPath $backupBootloaderHb) {
        Copy-Item -LiteralPath $backupBootloaderHb -Destination $targetBootmgfw -Force
        Write-Host "  -> Restaurado de '$backupBootloaderHb' para '$targetBootmgfw'." -ForegroundColor Green
    } elseif (Test-Path -LiteralPath $targetBootmgfw) {
        Write-Host "  -> Arquivo '$targetBootmgfw' ja presente na particao EFI." -ForegroundColor Green
    } else {
        throw "Nenhum arquivo bootmgfw.efi ou backup bootmgfw-original.efi foi encontrado na particao EFI!"
    }

    # 3. Reconfiguracao do BCD ({bootmgr})
    Write-Host "`n[3/4] Restaurando caminho padrao do {bootmgr} no BCD..." -ForegroundColor Cyan

    & bcdedit /set "{bootmgr}" path \EFI\Microsoft\Boot\bootmgfw.efi | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Falha ao reconfigurar o caminho do {bootmgr} no BCD."
    }
    Write-Host "  [OK] {bootmgr} restaurado para \EFI\Microsoft\Boot\bootmgfw.efi." -ForegroundColor Green

    # 4. Validacao final
    Write-Host "`n[4/4] Validando integridade do bootloader restaurado..." -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $targetBootmgfw)) {
        throw "ERRO CRITICO: O arquivo $targetBootmgfw nao foi encontrado apos a restauracao!"
    }
    $bootItem = Get-Item -LiteralPath $targetBootmgfw
    if ($bootItem.Length -le 0) {
        throw "ERRO CRITICO: O arquivo $targetBootmgfw esta vazio (0 bytes)!"
    }
    Write-Host ("  [OK] {0} ({1} bytes)" -f $targetBootmgfw, $bootItem.Length) -ForegroundColor Green

    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Green
    Write-Host "   BOOT ORIGINAL DO WINDOWS RESTAURADO COM SUCESSO!               " -ForegroundColor Green
    Write-Host "==================================================================" -ForegroundColor Green

    if (-not $NoRebootPrompt) {
        Write-Host ""
        $rebootAns = Read-Host "Deseja reiniciar o computador agora? (S/N)"
        if ($rebootAns -match '^[sSyY]') {
            if ($efiDrive) {
                & mountvol "${efiDrive}:" /D 2>$null | Out-Null
                $efiDrive = $null
            }
            Restart-Computer -Force
            exit 0
        }
    }

    if ($ElevatedChild) {
        Read-Host "`nPressione ENTER para fechar" | Out-Null
    }
}
catch {
    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Red
    Write-Host "  [ERRO] Falha durante a restauracao do boot original:            " -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "==================================================================" -ForegroundColor Red
    if ($ElevatedChild) {
        Read-Host "`nPressione ENTER para fechar" | Out-Null
    }
    exit 1
}
finally {
    if ($efiDrive) {
        Write-Host "`nDesmontando particao EFI (${efiDrive}:)..." -ForegroundColor Cyan
        & mountvol "${efiDrive}:" /D 2>$null | Out-Null
    }
}
