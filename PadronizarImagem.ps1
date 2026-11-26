<#
.SYNOPSIS
    Padroniza a imagem splash.bmp para o formato exigido pelo HackBGRT v2.6.0.
.DESCRIPTION
    Verifica se a imagem esta na resolucao alvo (padrao 1366x768) e codificada como Bitmap
    de 24 bits sem compressao (Format24bppRgb / BI_RGB / DIB 40 bytes). Caso contrario,
    cria um canvas com fundo preto puro (#000000), centraliza a logo preservando a nitidez
    pixel a pixel (ou redimensionando proporcionalmente se exceder o canvas) e salva em BMP 24-bpp.
#>

param(
    [string]$ImagePath = (Join-Path $PSScriptRoot "splash.bmp"),
    [int]$TargetWidth = 1366,
    [int]$TargetHeight = 768,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing

if (-not (Test-Path -LiteralPath $ImagePath)) {
    throw "Arquivo de imagem nao encontrado em: $ImagePath"
}

$fileBytes = [System.IO.File]::ReadAllBytes($ImagePath)
$memStream = New-Object System.IO.MemoryStream(,$fileBytes)
$srcImage  = [System.Drawing.Bitmap]::new($memStream)

try {
    $currentWidth  = $srcImage.Width
    $currentHeight = $srcImage.Height
    $currentFormat = $srcImage.PixelFormat

    $isBmpSignature = ($fileBytes.Length -ge 54) -and ($fileBytes[0] -eq 0x42) -and ($fileBytes[1] -eq 0x4D)
    $dibHeader      = if ($isBmpSignature) { [BitConverter]::ToInt32($fileBytes, 14) } else { 0 }
    $bppHeader      = if ($isBmpSignature) { [BitConverter]::ToInt16($fileBytes, 28) } else { 0 }
    $compression    = if ($isBmpSignature) { [BitConverter]::ToInt32($fileBytes, 30) } else { -1 }

    $isCompliant = (
        (-not $Force) -and
        $isBmpSignature -and
        ($dibHeader -eq 40) -and
        ($currentWidth -eq $TargetWidth) -and
        ($currentHeight -eq $TargetHeight) -and
        ($currentFormat -eq [System.Drawing.Imaging.PixelFormat]::Format24bppRgb) -and
        ($bppHeader -eq 24) -and
        ($compression -eq 0)
    )

    if ($isCompliant) {
        Write-Host "[OK] splash.bmp ja esta padronizado (${TargetWidth}x${TargetHeight}, 24-bpp BMP sem compressao)." -ForegroundColor Green
        return
    }

    Write-Host "[INFO] Padronizando splash.bmp (${currentWidth}x${currentHeight}, $currentFormat, ${bppHeader}-bpp) -> ${TargetWidth}x${TargetHeight} (24-bpp BMP Sem Compressao)..." -ForegroundColor Yellow

    $backupPath = Join-Path (Split-Path -Parent $ImagePath) "splash_original_backup.bmp"
    if (-not (Test-Path -LiteralPath $backupPath)) {
        [System.IO.File]::WriteAllBytes($backupPath, $fileBytes)
        Write-Host "[INFO] Backup da imagem original salvo em: $backupPath" -ForegroundColor DarkGray
    }

    # Deteccao rapida da bounding box nao-preta via LockBits
    $rect = New-Object System.Drawing.Rectangle(0, 0, $currentWidth, $currentHeight)
    $tmp = New-Object System.Drawing.Bitmap($currentWidth, $currentHeight, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $gTmp = [System.Drawing.Graphics]::FromImage($tmp)
    try {
        $gTmp.Clear([System.Drawing.Color]::Black)
        $gTmp.DrawImage($srcImage, 0, 0, $currentWidth, $currentHeight)
    } finally {
        $gTmp.Dispose()
    }

    $bmpData = $tmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $stride = [Math]::Abs($bmpData.Stride)
        $buf = New-Object byte[] ($stride * $currentHeight)
        [System.Runtime.InteropServices.Marshal]::Copy($bmpData.Scan0, $buf, 0, $buf.Length)

        $minX = $currentWidth; $maxX = -1; $minY = $currentHeight; $maxY = -1
        for ($y = 0; $y -lt $currentHeight; $y++) {
            $rowOffset = $y * $stride
            for ($x = 0; $x -lt $currentWidth; $x++) {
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
        $cropRect = New-Object System.Drawing.Rectangle($minX, $minY, ($maxX - $minX + 1), ($maxY - $minY + 1))
    } else {
        $cropRect = New-Object System.Drawing.Rectangle(0, 0, $currentWidth, $currentHeight)
    }

    $destBitmap = New-Object System.Drawing.Bitmap($TargetWidth, $TargetHeight, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $destBitmap.SetResolution(96, 96)
    $graphics = [System.Drawing.Graphics]::FromImage($destBitmap)
    try {
        $graphics.Clear([System.Drawing.Color]::FromArgb(0, 0, 0))
        if ($cropRect.Width -le $TargetWidth -and $cropRect.Height -le $TargetHeight) {
            $drawWidth  = $cropRect.Width
            $drawHeight = $cropRect.Height
            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
            $graphics.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::None
            $graphics.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::None
        } else {
            $scale      = [Math]::Min($TargetWidth / [double]$cropRect.Width, $TargetHeight / [double]$cropRect.Height)
            $drawWidth  = [int][Math]::Round($cropRect.Width * $scale)
            $drawHeight = [int][Math]::Round($cropRect.Height * $scale)
            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $graphics.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        }

        $destX = [int][Math]::Floor(($TargetWidth - $drawWidth) / 2.0)
        $destY = [int][Math]::Floor(($TargetHeight - $drawHeight) / 2.0)
        $destRect = New-Object System.Drawing.Rectangle($destX, $destY, $drawWidth, $drawHeight)
        $graphics.DrawImage($srcImage, $destRect, $cropRect, [System.Drawing.GraphicsUnit]::Pixel)
    } finally {
        $graphics.Dispose()
    }

    $tempPath = "$ImagePath.tmp"
    try {
        $destBitmap.Save($tempPath, [System.Drawing.Imaging.ImageFormat]::Bmp)
    } finally {
        $destBitmap.Dispose()
    }
    Move-Item -LiteralPath $tempPath -Destination $ImagePath -Force
    Write-Host "[OK] splash.bmp padronizado com sucesso para ${TargetWidth}x${TargetHeight} (24-bit BMP Sem Compressao, fundo #000000, logo centralizada em X=$destX, Y=$destY)." -ForegroundColor Green
} finally {
    $srcImage.Dispose()
    $memStream.Dispose()
}
