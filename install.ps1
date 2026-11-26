<#
.SYNOPSIS
    Instalador Web e Local Automatizado - Windows 11 Boot Logo (HackBGRT v2.6.0).
.DESCRIPTION
    Altera a tela de boot (logo do Windows) de forma segura, idempotente e reversivel.
    Funciona tanto via execucao direta da web (irm <url> | iex) quanto localmente.

    Etapas executadas:
      1. Verifica privilegios de Administrador (auto-elevacao), arquitetura x64, UEFI, Secure Boot e BitLocker.
      2. Garante a interface grafica de boot do Windows ativa no BCD (bootux = standard).
      3. Obtem bootx64.efi (HackBGRT v2.6.0) e splash.bmp (logo Windows 11 branco com fundo preto) e padroniza em BMP 24-bit sem compressao.
      4. Monta a particao EFI (ESP) em uma letra livre (preferencialmente S:).
      5. Faz backup idempotente do bootloader original (bootmgfw-original.efi) e copia os arquivos para \EFI\HackBGRT\.
      6. Gera config.txt em ASCII puro (sem BOM).
      7. Configura {bootmgr} no BCD e valida todos os arquivos antes de desmontar a particao EFI.
#>

param(
    [string]$BaseUrl = "https://raw.githubusercontent.com/atiliodev/change_logo/main",
    [string]$FallbackBaseUrl = "https://atiliodev.github.io/change_logo",
    [string]$ImagePath = "",
    [string]$ImageUrl = "",
    [string]$Resolution = "",
    [switch]$Force,
    [switch]$NoRebootPrompt,
    [switch]$ElevatedChild
)

$ErrorActionPreference = "Stop"

# Garante suporte a TLS 1.2 / 1.3 no Windows PowerShell 5.1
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
        if ($ImagePath)      { $argList += @("-ImagePath", "`"$ImagePath`"") }
        if ($ImageUrl)       { $argList += @("-ImageUrl", "`"$ImageUrl`"") }
        if ($Resolution)     { $argList += @("-Resolution", "`"$Resolution`"") }
        if ($Force)          { $argList += "-Force" }
        if ($NoRebootPrompt) { $argList += "-NoRebootPrompt" }
        Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs
    } else {
        $escapedBase     = $BaseUrl.TrimEnd('/').Replace("'", "''")
        $escapedFallback = $FallbackBaseUrl.TrimEnd('/').Replace("'", "''")
        $paramParts      = @("-BaseUrl '$escapedBase'", "-FallbackBaseUrl '$escapedFallback'", "-ElevatedChild")
        if ($ImagePath)      { $paramParts += "-ImagePath '$($ImagePath.Replace("'", "''"))'" }
        if ($ImageUrl)       { $paramParts += "-ImageUrl '$($ImageUrl.Replace("'", "''"))'" }
        if ($Resolution)     { $paramParts += "-Resolution '$($Resolution.Replace("'", "''"))'" }
        if ($Force)          { $paramParts += "-Force" }
        if ($NoRebootPrompt) { $paramParts += "-NoRebootPrompt" }
        $paramString = $paramParts -join " "

        $bootstrap = @"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13 } catch { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
try {
    `$code = (Invoke-WebRequest -UseBasicParsing -Uri '$escapedBase/install.ps1').Content
} catch {
    `$code = (Invoke-WebRequest -UseBasicParsing -Uri '$escapedFallback/install.ps1').Content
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

function Download-Asset {
    param(
        [string]$FileName,
        [string]$DestinationPath,
        [string]$DirectUrl = ""
    )

    $urls = @()
    if ($DirectUrl) {
        $urls += $DirectUrl
    } else {
        $urls += "$($BaseUrl.TrimEnd('/'))/$FileName"
        if ($FallbackBaseUrl -and $FallbackBaseUrl -ne $BaseUrl) {
            $urls += "$($FallbackBaseUrl.TrimEnd('/'))/$FileName"
        }
    }

    $lastError = $null
    foreach ($u in $urls) {
        try {
            Write-Host "  -> Baixando $FileName de $u..." -ForegroundColor Gray
            Invoke-WebRequest -UseBasicParsing -Uri $u -OutFile $DestinationPath -TimeoutSec 60
            if ((Test-Path -LiteralPath $DestinationPath) -and ((Get-Item -LiteralPath $DestinationPath).Length -gt 0)) {
                return
            }
        } catch {
            $lastError = $_
            Write-Host "  [AVISO] Falha ao baixar de $u. Tentando alternativa..." -ForegroundColor DarkYellow
        }
    }
    throw "Nao foi possivel baixar '$FileName'. Verifique sua conexao com a internet. Detalhe: $lastError"
}

function Test-ValidUefiBinary {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 10240) { return $false }
    # Verifica assinatura DOS "MZ"
    if ($bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $false }
    $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($peOffset -lt 0 -or ($peOffset + 24) -ge $bytes.Length) { return $false }
    # Verifica assinatura "PE\0\0"
    if ($bytes[$peOffset] -ne 0x50 -or $bytes[$peOffset + 1] -ne 0x45 -or $bytes[$peOffset + 2] -ne 0x00 -or $bytes[$peOffset + 3] -ne 0x00) {
        return $false
    }
    # Verifica Machine AMD64 (0x8664)
    $machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
    if ($machine -ne 0x8664) { return $false }
    return $true
}

function Get-PrimaryScreenResolution {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        if ($bounds.Width -ge 640 -and $bounds.Height -ge 480) {
            return @{ Width = [int]$bounds.Width; Height = [int]$bounds.Height }
        }
    } catch {}

    try {
        $vc = Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop |
              Where-Object { $_.CurrentHorizontalResolution -ge 640 -and $_.CurrentVerticalResolution -ge 480 } |
              Select-Object -First 1
        if ($vc) {
            return @{ Width = [int]$vc.CurrentHorizontalResolution; Height = [int]$vc.CurrentVerticalResolution }
        }
    } catch {}

    return @{ Width = 1366; Height = 768 }
}

function Get-NonBlackBoundingBox {
    param([System.Drawing.Bitmap]$Bitmap)

    $w = $Bitmap.Width
    $h = $Bitmap.Height
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $tmp = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [System.Drawing.Graphics]::FromImage($tmp)
    try {
        $g.Clear([System.Drawing.Color]::Black)
        $g.DrawImage($Bitmap, 0, 0, $w, $h)
    } finally {
        $g.Dispose()
    }

    $bmpData = $tmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $stride = [Math]::Abs($bmpData.Stride)
        $buf = New-Object byte[] ($stride * $h)
        [System.Runtime.InteropServices.Marshal]::Copy($bmpData.Scan0, $buf, 0, $buf.Length)

        $minX = $w; $maxX = -1; $minY = $h; $maxY = -1
        for ($y = 0; $y -lt $h; $y++) {
            $rowOffset = $y * $stride
            for ($x = 0; $x -lt $w; $x++) {
                $idx = $rowOffset + ($x * 3)
                if ($buf[$idx] -gt 4 -or $buf[$idx + 1] -gt 4 -or $buf[$idx + 2] -gt 4) {
                    if ($x -lt $minX) { $minX = $x }
                    if ($x -gt $maxX) { $maxX = $x }
                    if ($y -lt $minY) { $minY = $y }
                    if ($y -gt $maxY) { $maxY = $y }
                }
            }
        }
    } finally {
        $tmp.UnlockBits($bmpData)
        $tmp.Dispose()
    }

    if ($maxX -ge $minX -and $maxY -ge $minY) {
        return New-Object System.Drawing.Rectangle($minX, $minY, ($maxX - $minX + 1), ($maxY - $minY + 1))
    }
    return New-Object System.Drawing.Rectangle(0, 0, $w, $h)
}

function Convert-ToCompliantSplashBmp {
    param(
        [string]$SourcePath,
        [string]$DestinationPath,
        [int]$TargetWidth,
        [int]$TargetHeight,
        [switch]$CompactForAutoResolution
    )

    Add-Type -AssemblyName System.Drawing
    $fileBytes = [System.IO.File]::ReadAllBytes($SourcePath)
    $memStream = New-Object System.IO.MemoryStream(,$fileBytes)
    $srcImage  = [System.Drawing.Bitmap]::new($memStream)

    try {
        $isBmpHeader = ($fileBytes.Length -ge 54) -and ($fileBytes[0] -eq 0x42) -and ($fileBytes[1] -eq 0x4D)
        $dibHeader   = if ($isBmpHeader) { [BitConverter]::ToInt32($fileBytes, 14) } else { 0 }
        $bppHeader   = if ($isBmpHeader) { [BitConverter]::ToInt16($fileBytes, 28) } else { 0 }
        $compression = if ($isBmpHeader) { [BitConverter]::ToInt32($fileBytes, 30) } else { -1 }

        if (
            (-not $CompactForAutoResolution) -and
            $isBmpHeader -and
            ($dibHeader -eq 40) -and
            ($srcImage.Width -eq $TargetWidth) -and
            ($srcImage.Height -eq $TargetHeight) -and
            ($srcImage.PixelFormat -eq [System.Drawing.Imaging.PixelFormat]::Format24bppRgb) -and
            ($bppHeader -eq 24) -and
            ($compression -eq 0)
        ) {
            if ($SourcePath -ne $DestinationPath) {
                Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath -Force
            }
            Write-Host "  [OK] splash.bmp ja esta padronizado (${TargetWidth}x${TargetHeight}, 24-bit BMP sem compressao)." -ForegroundColor Green
            return
        }

        $cropRect = Get-NonBlackBoundingBox -Bitmap $srcImage

        if ($CompactForAutoResolution) {
            # Para resolucao dinamica (resolution=0x0), gera um BMP 24-bit compacto com margem preta
            # para garantir centralizacao perfeita em qualquer modo GOP (800x600 ate 4K) sem cortes.
            $maxBox = 360
            $pad    = 32
            if ($cropRect.Width -le ($maxBox - $pad) -and $cropRect.Height -le ($maxBox - $pad)) {
                $drawW = $cropRect.Width
                $drawH = $cropRect.Height
                $canvasW = [Math]::Max(256, $drawW + $pad)
                $canvasH = [Math]::Max(256, $drawH + $pad)
                # Garante dimensoes pares para alinhamento limpo
                if (($canvasW % 2) -ne 0) { $canvasW++ }
                if (($canvasH % 2) -ne 0) { $canvasH++ }
                $pixelPerfect = $true
            } else {
                $scale = [Math]::Min(($maxBox - $pad) / [double]$cropRect.Width, ($maxBox - $pad) / [double]$cropRect.Height)
                $drawW = [int][Math]::Round($cropRect.Width * $scale)
                $drawH = [int][Math]::Round($cropRect.Height * $scale)
                $canvasW = $drawW + $pad
                $canvasH = $drawH + $pad
                if (($canvasW % 2) -ne 0) { $canvasW++ }
                if (($canvasH % 2) -ne 0) { $canvasH++ }
                $pixelPerfect = $false
            }
            $finalW = $canvasW
            $finalH = $canvasH
        } else {
            $finalW = $TargetWidth
            $finalH = $TargetHeight
            if ($cropRect.Width -le $finalW -and $cropRect.Height -le $finalH) {
                $drawW = $cropRect.Width
                $drawH = $cropRect.Height
                $pixelPerfect = $true
            } else {
                $scale = [Math]::Min($finalW / [double]$cropRect.Width, $finalH / [double]$cropRect.Height)
                $drawW = [int][Math]::Round($cropRect.Width * $scale)
                $drawH = [int][Math]::Round($cropRect.Height * $scale)
                $pixelPerfect = $false
            }
        }

        Write-Host "  -> Padronizando splash.bmp ($($srcImage.Width)x$($srcImage.Height)) -> ${finalW}x${finalH} (24-bit BMP, fundo #000000)..." -ForegroundColor Yellow

        $canvas = New-Object System.Drawing.Bitmap($finalW, $finalH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $canvas.SetResolution(96, 96)
        $graphics = [System.Drawing.Graphics]::FromImage($canvas)
        try {
            $graphics.Clear([System.Drawing.Color]::FromArgb(0, 0, 0))
            if ($pixelPerfect) {
                $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
                $graphics.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::None
                $graphics.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::None
            } else {
                $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $graphics.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $graphics.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            }

            $destX = [int][Math]::Floor(($finalW - $drawW) / 2.0)
            $destY = [int][Math]::Floor(($finalH - $drawH) / 2.0)
            $destRect = New-Object System.Drawing.Rectangle($destX, $destY, $drawW, $drawH)
            $graphics.DrawImage($srcImage, $destRect, $cropRect, [System.Drawing.GraphicsUnit]::Pixel)
        } finally {
            $graphics.Dispose()
        }

        $tempBmp = "$DestinationPath.tmp"
        try {
            $canvas.Save($tempBmp, [System.Drawing.Imaging.ImageFormat]::Bmp)
        } finally {
            $canvas.Dispose()
        }
        Move-Item -LiteralPath $tempBmp -Destination $DestinationPath -Force
        Write-Host "  [OK] splash.bmp padronizado em ${finalW}x${finalH} (Format24bppRgb, 24-bit BMP sem compressao)." -ForegroundColor Green
    } finally {
        $srcImage.Dispose()
        $memStream.Dispose()
    }
}

function Mount-EfiPartitionSafe {
    $candidates = @("S", "Z", "Y", "X", "W", "V", "T", "R", "Q", "P")

    # Se S: ja aponta para uma particao EFI montada anteriormente, desmonta antes de remontar limpo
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
        throw "Falha ao montar a particao do sistema EFI em ${chosen}:. Verifique se o Windows esta instalado em modo UEFI."
    }
    return $chosen
}

$tempWorkDir = $null
$efiDrive    = $null

try {
    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Cyan
    Write-Host "      ALTERADOR DE LOGO DO BOOT - WINDOWS 11 (HACKBGRT v2.6.0)    " -ForegroundColor Cyan
    Write-Host "==================================================================" -ForegroundColor Cyan

    # ==========================================================================
    # VERIFICACOES DE SEGURANCA (ARQUITETURA, UEFI, SECURE BOOT, BITLOCKER)
    # ==========================================================================
    Write-Host "`n[PRE-CHECK] Verificando compatibilidade do sistema..." -ForegroundColor Cyan

    if (-not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
        throw "Este instalador suporta apenas Windows 64-bit (x64/AMD64). Arquitetura detectada: $env:PROCESSOR_ARCHITECTURE"
    }
    Write-Host "  [OK] Arquitetura 64-bit (x64) detectada." -ForegroundColor Green

    try {
        $secureBootEnabled = Confirm-SecureBootUEFI
    } catch [System.PlatformNotSupportedException] {
        throw "Modo Legacy BIOS (MBR) detectado. O HackBGRT requer Windows instalado em modo UEFI (GPT)."
    } catch {
        $secureBootEnabled = $null
        Write-Host "  [AVISO] Nao foi possivel consultar o status do Secure Boot automaticamente." -ForegroundColor Yellow
    }

    if ($secureBootEnabled -eq $true) {
        Write-Host ""
        Write-Host "  [ATENCAO] O SECURE BOOT ESTA ATIVADO NESTE COMPUTADOR!" -ForegroundColor Red
        Write-Host "  O HackBGRT (bootx64.efi) exige o Secure Boot DESATIVADO na BIOS/UEFI." -ForegroundColor Yellow
        Write-Host "  Se voce continuar com o Secure Boot ativo, o PC pode exibir um alerta" -ForegroundColor Yellow
        Write-Host "  de seguranca na inicializacao ate que voce desative o Secure Boot." -ForegroundColor Yellow
        if (-not $Force) {
            $resp = Read-Host "  Deseja continuar mesmo assim? (S/N)"
            if ($resp -notmatch '^[sSyY]') {
                Write-Host "`n[CANCELADO] Nenhuma alteracao foi feita no sistema." -ForegroundColor Yellow
                Write-Host "Dica: Desative o Secure Boot na BIOS/UEFI e execute o comando novamente." -ForegroundColor Gray
                if ($ElevatedChild) { Read-Host "`nPressione ENTER para fechar" | Out-Null }
                exit 0
            }
        }
    } elseif ($secureBootEnabled -eq $false) {
        Write-Host "  [OK] Modo UEFI ativo e Secure Boot desativado." -ForegroundColor Green
    }

    # Verifica BitLocker em C: (para evitar pedido inesperado de chave de recuperacao)
    try {
        $bdeOutput = (& manage-bde -status C: 2>$null) -join "`n"
        if ($bdeOutput -match "Protection On|Prote.*Ativada") {
            Write-Host ""
            Write-Host "  [AVISO] BitLocker parece estar ATIVADO na unidade C:." -ForegroundColor Yellow
            Write-Host "  Alterar o bootloader pode solicitar a chave de recuperacao do BitLocker no proximo boot." -ForegroundColor Yellow
            Write-Host "  Recomendado: tenha sua chave de recuperacao em maos ou suspenda o BitLocker antes." -ForegroundColor Yellow
            if (-not $Force) {
                $respBde = Read-Host "  Deseja continuar? (S/N)"
                if ($respBde -notmatch '^[sSyY]') {
                    Write-Host "`n[CANCELADO] Nenhuma alteracao foi feita no sistema." -ForegroundColor Yellow
                    if ($ElevatedChild) { Read-Host "`nPressione ENTER para fechar" | Out-Null }
                    exit 0
                }
            }
        }
    } catch {}

    # ==========================================================================
    # 1. GARANTIA DA INTERFACE GRAFICA DO WINDOWS NO BCD (BOOTUX = STANDARD)
    # ==========================================================================
    Write-Host "`n[1/7] Garantindo interface grafica de boot do Windows (bootux ativo)..." -ForegroundColor Cyan

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = "SilentlyContinue"
    & cmd.exe /c 'bcdedit /deletevalue "{current}" bootux >nul 2>&1'
    & cmd.exe /c 'bcdedit /deletevalue "{globalsettings}" bootuxdisabled >nul 2>&1'
    & cmd.exe /c 'bcdedit /deletevalue "{current}" quietboot >nul 2>&1'
    $ErrorActionPreference = $prevErr

    & bcdedit /set "{current}" bootux standard | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Falha ao definir 'bcdedit /set {current} bootux standard'."
    }
    Write-Host "  [OK] Interface grafica de boot ativada (bootux = standard)." -ForegroundColor Green

    # ==========================================================================
    # 2. OBTENCAO DOS ARTEFATOS E PADRONIZACAO DO SPLASH.BMP
    # ==========================================================================
    Write-Host "`n[2/7] Preparando bootx64.efi e splash.bmp (Logo Windows 11)..." -ForegroundColor Cyan

    $localScriptDir = if ($PSScriptRoot -and (Test-Path -LiteralPath $PSScriptRoot)) { $PSScriptRoot } else { $null }
    $tempWorkDir    = Join-Path $env:TEMP ("change_logo_kit_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory -Path $tempWorkDir -Force | Out-Null

    # Resolve bootx64.efi (local ou web)
    $bootx64Work = Join-Path $tempWorkDir "bootx64.efi"
    $localBoot   = if ($localScriptDir) { Join-Path $localScriptDir "bootx64.efi" } else { $null }
    $localLoader = if ($localScriptDir) { Join-Path $localScriptDir "loader-x64.efi" } else { $null }

    if ($localBoot -and (Test-Path -LiteralPath $localBoot)) {
        Copy-Item -LiteralPath $localBoot -Destination $bootx64Work -Force
        Write-Host "  [OK] Usando bootx64.efi local." -ForegroundColor Green
    } elseif ($localLoader -and (Test-Path -LiteralPath $localLoader)) {
        Copy-Item -LiteralPath $localLoader -Destination $bootx64Work -Force
        Write-Host "  [OK] Usando loader-x64.efi local como bootx64.efi." -ForegroundColor Green
    } else {
        Download-Asset -FileName "bootx64.efi" -DestinationPath $bootx64Work
    }

    if (-not (Test-ValidUefiBinary -Path $bootx64Work)) {
        throw "O arquivo bootx64.efi baixado/local e invalido ou esta corrompido (nao e um binario UEFI x64 valido)."
    }
    Write-Host "  [OK] Integridade do binario UEFI x64 validada." -ForegroundColor Green

    # Resolve splash.bmp (ImagePath > ImageUrl > local > web)
    $rawSplashWork   = Join-Path $tempWorkDir "splash_raw.img"
    $finalSplashWork = Join-Path $tempWorkDir "splash.bmp"
    $localSplash     = if ($localScriptDir) { Join-Path $localScriptDir "splash.bmp" } else { $null }

    if ($ImagePath) {
        if (-not (Test-Path -LiteralPath $ImagePath)) {
            throw "Imagem personalizada nao encontrada em: $ImagePath"
        }
        Copy-Item -LiteralPath $ImagePath -Destination $rawSplashWork -Force
        Write-Host "  [OK] Usando imagem personalizada: $ImagePath" -ForegroundColor Green
    } elseif ($ImageUrl) {
        Download-Asset -FileName "splash_custom" -DestinationPath $rawSplashWork -DirectUrl $ImageUrl
    } elseif ($localSplash -and (Test-Path -LiteralPath $localSplash)) {
        Copy-Item -LiteralPath $localSplash -Destination $rawSplashWork -Force
        Write-Host "  [OK] Usando splash.bmp local." -ForegroundColor Green
    } else {
        Download-Asset -FileName "splash.bmp" -DestinationPath $rawSplashWork
    }

    # Detecta resolucao da tela principal e define estrategia ideal do HackBGRT
    $screen = Get-PrimaryScreenResolution
    Write-Host ("  -> Resolucao principal detectada: {0}x{1}" -f $screen.Width, $screen.Height) -ForegroundColor Gray

    if ($Resolution) {
        $configResolution = $Resolution
        if ($Resolution -match '^(\d+)x(\d+)$' -and [int]$Matches[1] -gt 0 -and [int]$Matches[2] -gt 0) {
            Convert-ToCompliantSplashBmp -SourcePath $rawSplashWork -DestinationPath $finalSplashWork -TargetWidth ([int]$Matches[1]) -TargetHeight ([int]$Matches[2])
        } else {
            Convert-ToCompliantSplashBmp -SourcePath $rawSplashWork -DestinationPath $finalSplashWork -TargetWidth 256 -TargetHeight 256 -CompactForAutoResolution
        }
    } elseif ($screen.Width -eq 1366 -and $screen.Height -eq 768) {
        # Modo exato do kit original (1366x768)
        $configResolution = "1366x768"
        Convert-ToCompliantSplashBmp -SourcePath $rawSplashWork -DestinationPath $finalSplashWork -TargetWidth 1366 -TargetHeight 768
    } else {
        # Modo universal para telas 1080p, 1440p, 4K, etc.: resolucao maxima nativa do GOP + logo compacto centralizado
        $configResolution = "0x0"
        Convert-ToCompliantSplashBmp -SourcePath $rawSplashWork -DestinationPath $finalSplashWork -TargetWidth 256 -TargetHeight 256 -CompactForAutoResolution
    }

    # ==========================================================================
    # 3. MONTAGEM SEGURA DA PARTICAO EFI
    # ==========================================================================
    Write-Host "`n[3/7] Montando a particao do sistema EFI..." -ForegroundColor Cyan
    $efiDrive = Mount-EfiPartitionSafe
    Write-Host "  [OK] Particao EFI montada em ${efiDrive}:\" -ForegroundColor Green

    $efiHackDir         = "${efiDrive}:\EFI\HackBGRT"
    $msBootDir          = "${efiDrive}:\EFI\Microsoft\Boot"
    $origBootloader     = Join-Path $msBootDir "bootmgfw.efi"
    $backupBootloaderMs = Join-Path $msBootDir "bootmgfw-original.efi"
    $backupBootloaderHb = Join-Path $efiHackDir "bootmgfw-original.efi"

    if (-not (Test-Path -LiteralPath $efiHackDir)) {
        New-Item -ItemType Directory -Path $efiHackDir -Force | Out-Null
    }

    # ==========================================================================
    # 4. BACKUP IDEMPOTENTE DO BOOTLOADER E COPIA DOS ARQUIVOS
    # ==========================================================================
    Write-Host "`n[4/7] Executando backup idempotente do bootloader e copiando arquivos..." -ForegroundColor Cyan

    if (-not (Test-Path -LiteralPath $backupBootloaderMs)) {
        if (-not (Test-Path -LiteralPath $origBootloader)) {
            throw "Bootloader original do Windows nao encontrado em: $origBootloader"
        }
        Copy-Item -LiteralPath $origBootloader -Destination $backupBootloaderMs -Force
        Write-Host "  -> Backup original criado em: $backupBootloaderMs" -ForegroundColor Green
    } else {
        Write-Host "  -> Backup original ja existente preservado em: $backupBootloaderMs" -ForegroundColor Green
    }

    Copy-Item -LiteralPath $backupBootloaderMs -Destination $backupBootloaderHb -Force
    Copy-Item -LiteralPath $bootx64Work        -Destination (Join-Path $efiHackDir "bootx64.efi") -Force
    Copy-Item -LiteralPath $finalSplashWork    -Destination (Join-Path $efiHackDir "splash.bmp") -Force
    Write-Host "  [OK] bootmgfw-original.efi, bootx64.efi e splash.bmp copiados para $efiHackDir." -ForegroundColor Green

    # ==========================================================================
    # 5. GERACAO DO CONFIG.TXT EM ASCII PURO (SEM BOM)
    # ==========================================================================
    Write-Host "`n[5/7] Gerando config.txt em ASCII puro (resolution=$configResolution)..." -ForegroundColor Cyan

    $configLines = [string[]]@(
        "debug=0",
        "log=0",
        "resolution=$configResolution",
        "image=n=1,path=\EFI\HackBGRT\splash.bmp",
        "boot=\EFI\Microsoft\Boot\bootmgfw-original.efi"
    )

    $efiConfigPath = Join-Path $efiHackDir "config.txt"
    [System.IO.File]::WriteAllLines($efiConfigPath, $configLines, [System.Text.Encoding]::ASCII)

    if ($localScriptDir -and (Test-Path -LiteralPath (Join-Path $localScriptDir "config.txt"))) {
        try {
            [System.IO.File]::WriteAllLines((Join-Path $localScriptDir "config.txt"), $configLines, [System.Text.Encoding]::ASCII)
        } catch {}
    }
    Write-Host "  [OK] config.txt gravado em ASCII puro em $efiConfigPath." -ForegroundColor Green

    # ==========================================================================
    # 6. CONFIGURACAO DO BOOTMGR NO BCD
    # ==========================================================================
    Write-Host "`n[6/7] Apontando {bootmgr} para \EFI\HackBGRT\bootx64.efi..." -ForegroundColor Cyan

    & bcdedit /set "{bootmgr}" path \EFI\HackBGRT\bootx64.efi | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Falha ao configurar o caminho do {bootmgr} no BCD."
    }
    Write-Host "  [OK] {bootmgr} configurado para \EFI\HackBGRT\bootx64.efi." -ForegroundColor Green

    # ==========================================================================
    # 7. VALIDACAO FINAL ANTES DE DESMONTAR A PARTICAO EFI
    # ==========================================================================
    Write-Host "`n[7/7] Validando arquivos na particao EFI antes de desmontar..." -ForegroundColor Cyan

    $requiredFiles = @(
        "${efiDrive}:\EFI\HackBGRT\bootx64.efi",
        "${efiDrive}:\EFI\HackBGRT\config.txt",
        "${efiDrive}:\EFI\HackBGRT\splash.bmp",
        "${efiDrive}:\EFI\HackBGRT\bootmgfw-original.efi",
        "${efiDrive}:\EFI\Microsoft\Boot\bootmgfw-original.efi"
    )

    foreach ($file in $requiredFiles) {
        if (-not (Test-Path -LiteralPath $file)) {
            throw "ERRO DE VALIDACAO: Arquivo obrigatorio ausente na particao EFI: $file"
        }
        $item = Get-Item -LiteralPath $file
        if ($item.Length -le 0) {
            throw "ERRO DE VALIDACAO: Arquivo vazio (0 bytes) na particao EFI: $file"
        }
        Write-Host ("  [OK] {0} ({1} bytes)" -f $file, $item.Length) -ForegroundColor Green
    }

    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor Green
    Write-Host "  LOGO DE BOOT ALTERADO COM SUCESSO!                              " -ForegroundColor Green
    Write-Host "  Reinicie o computador para ver o novo logo do Windows 11.       " -ForegroundColor Green
    Write-Host "==================================================================" -ForegroundColor Green
    Write-Host "  Para restaurar o original a qualquer momento, execute:" -ForegroundColor Gray
    Write-Host "  irm $BaseUrl/restore.ps1 | iex" -ForegroundColor White

    if (-not $NoRebootPrompt) {
        Write-Host ""
        $rebootAns = Read-Host "Deseja reiniciar o computador agora? (S/N)"
        if ($rebootAns -match '^[sSyY]') {
            Write-Host "Reiniciando o computador..." -ForegroundColor Cyan
            # Garante desmontagem antes de reiniciar
            if ($efiDrive) {
                & mountvol "${efiDrive}:" /D 2>$null | Out-Null
                $efiDrive = $null
            }
            if ($tempWorkDir -and (Test-Path -LiteralPath $tempWorkDir)) {
                Remove-Item -LiteralPath $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue
                $tempWorkDir = $null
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
    Write-Host "  [ERRO] Falha durante a instalacao do logo de boot:              " -ForegroundColor Red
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
    if ($tempWorkDir -and (Test-Path -LiteralPath $tempWorkDir)) {
        Remove-Item -LiteralPath $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
