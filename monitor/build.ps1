#Requires -Version 5.1
<#
    Сборка LANPager.exe штатным компилятором C# из .NET Framework 4
    (есть на любой Windows 10/11 — ничего дополнительно устанавливать не нужно).

        .\build.ps1        # собрать
        .\build.ps1 -Run   # собрать и запустить
#>
param([switch] $Run)

$ErrorActionPreference = 'Stop'
$src      = Join-Path $PSScriptRoot 'src\LANPager.cs'
$out      = Join-Path $PSScriptRoot 'LANPager.exe'
$icon     = Join-Path $PSScriptRoot 'LANPager.ico'
$manifest = Join-Path $PSScriptRoot 'app.manifest'

# ---------- 1. компилятор ----------
$csc = @("$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe", "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe") |
       Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $csc) { throw 'Не найден csc.exe (.NET Framework 4). Установите .NET Framework 4.x.' }

# ---------- 2. иконка: тёмно-синий квадрат с белым «!» ----------
function New-Icon([string] $path) {
    Add-Type -AssemblyName System.Drawing
    $sizes = @(16, 32, 48)
    $frames = @()
    foreach ($s in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap($s, $s)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $bg = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(20, 40, 80))
        $g.FillRectangle($bg, 0, 0, $s, $s)
        $f = New-Object System.Drawing.Font('Segoe UI', [single]($s * 0.72), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment = [System.Drawing.StringAlignment]::Center
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString('!', $f, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF(0, 0, $s, $s)), $sf)
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $frames += , $ms.ToArray()
        $g.Dispose(); $bmp.Dispose(); $ms.Dispose()
    }
    $o = New-Object System.IO.MemoryStream
    $w = New-Object System.IO.BinaryWriter($o)
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$frames.Count)
    $offset = 6 + 16 * $frames.Count
    for ($i = 0; $i -lt $frames.Count; $i++) {
        $w.Write([byte]$sizes[$i]); $w.Write([byte]$sizes[$i]); $w.Write([byte]0); $w.Write([byte]0)
        $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$frames[$i].Length); $w.Write([uint32]$offset)
        $offset += $frames[$i].Length
    }
    foreach ($f in $frames) { $w.Write([byte[]]$f) }
    [System.IO.File]::WriteAllBytes($path, $o.ToArray())
    $w.Dispose(); $o.Dispose()
}
New-Icon $icon

# ---------- 3. сборка ----------
$cscArgs = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/warn:4', '/codepage:65001',
    "/win32manifest:$manifest", "/win32icon:$icon", "/out:$out",
    '/r:System.Web.Extensions.dll', $src
)
& $csc $cscArgs
if ($LASTEXITCODE -ne 0) { throw "Ошибка компиляции (код $LASTEXITCODE)" }
Write-Host ("Готово: {0}  ({1} КБ)" -f $out, [math]::Round((Get-Item $out).Length / 1KB)) -ForegroundColor Green
if ($Run) { Start-Process -FilePath $out }
