#Requires -Version 3.0
<#
    Установка программы LANPager (текущего пользователя, без прав администратора).
    По умолчанию: %LOCALAPPDATA%\Programs\LANPager + автозапуск при входе в Windows.

        install.cmd
        .\install.ps1 -NoStart       # установить и включить автозапуск, но не запускать сейчас
        .\install.ps1 -NoAutoStart   # установить без автозапуска
        .\install.ps1 -InstallDir D:\Apps\LANPager
#>
param(
    [string] $InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\LANPager'),
    [switch] $NoStart,
[switch] $NoAutoStart,
[switch] $Update,
[string] $RunKeyPath = ''   # для тестов: другой ключ реестра
)

$ErrorActionPreference = 'Stop'
$sourceDir = $PSScriptRoot
$sourceExe = Join-Path $sourceDir 'LANPager.exe'
$exeName = 'LANPager.exe'
if ($RunKeyPath) { $runKeyPath = $RunKeyPath } else { $runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
$logPath = Join-Path $env:TEMP 'LANPager-monitor-install.log'
function Log([string]$s) {
    Write-Host $s
    try { [IO.File]::AppendAllText($logPath, ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $s + "`r`n"), (New-Object Text.UTF8Encoding($true))) } catch { }
}

Log '=== LANPager: установка программы ==='
if (-not (Test-Path -LiteralPath $sourceExe)) { throw "Не найден $sourceExe. Распакуйте весь комплект LANPager и повторите установку." }

$InstallDir = [IO.Path]::GetFullPath($InstallDir)
$sourceFull = [IO.Path]::GetFullPath($sourceDir).TrimEnd('\')
$targetFull = $InstallDir.TrimEnd('\')
$sameFolder = $sourceFull.Equals($targetFull, [StringComparison]::OrdinalIgnoreCase)
$targetExe = Join-Path $InstallDir $exeName

# Не перезаписываем файл, из которого прямо сейчас работает программа.
if (Test-Path -LiteralPath $targetExe) {
    $running = @()
    try {
        $running = @(Get-CimInstance Win32_Process -Filter "Name='LANPager.exe'" -ErrorAction Stop | Where-Object { $_.ExecutablePath -and ([IO.Path]::GetFullPath($_.ExecutablePath).Equals($targetExe, [StringComparison]::OrdinalIgnoreCase)) })
    } catch {
        try { $running = @(Get-WmiObject Win32_Process -Filter "Name='LANPager.exe'" | Where-Object { $_.ExecutablePath -and ([IO.Path]::GetFullPath($_.ExecutablePath).Equals($targetExe, [StringComparison]::OrdinalIgnoreCase)) }) } catch { }
    }
    if ($running.Count -gt 0) {
        if (-not $Update) { throw "LANPager запущен из '$InstallDir'. Выйдите через значок в трее → Выход, затем повторите установку (или запустите с -Update)." }
        foreach ($proc in $running) { Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue; Log ("Остановлен LANPager (PID " + $proc.ProcessId + ") для обновления") }
        Start-Sleep -Milliseconds 800
    }
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
if (Test-Path -LiteralPath (Join-Path $InstallDir 'LANPager.exe')) { Copy-Item -LiteralPath (Join-Path $InstallDir 'LANPager.exe') -Destination (Join-Path $InstallDir 'LANPager.exe.bak') -Force -ErrorAction SilentlyContinue }
$files = @('LANPager.exe', 'LANPager.ico', 'send.ps1')
foreach ($name in $files) {
    $src = Join-Path $sourceDir $name
    if (Test-Path -LiteralPath $src) {
        $dst = Join-Path $InstallDir $name
        if (-not ($sameFolder -and $src.Equals($dst, [StringComparison]::OrdinalIgnoreCase))) {
            Copy-Item -LiteralPath $src -Destination $dst -Force
            Log "Скопирован файл: $name"
        }
    }
}

# Сохраняем пользовательские настройки и расписание. Если это первая установка — переносим их из исходной папки.
foreach ($name in @('settings.json', 'schedule.json')) {
    $dst = Join-Path $InstallDir $name
    $src = Join-Path $sourceDir $name
    if (-not (Test-Path -LiteralPath $dst) -and (Test-Path -LiteralPath $src) -and -not ($sameFolder -and $src.Equals($dst, [StringComparison]::OrdinalIgnoreCase))) {
        Copy-Item -LiteralPath $src -Destination $dst -Force
        Log "Перенесены пользовательские данные: $name"
    }
}

# Включаем/выключаем автозапуск через HKCU Run (не требует UAC) и синхронизируем settings.json.
if ($NoAutoStart) {
    Remove-ItemProperty -Path $runKeyPath -Name 'LANPager' -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
} else {
    Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
    New-Item -Path $runKeyPath -Force | Out-Null
    Set-ItemProperty -Path $runKeyPath -Name 'LANPager' -Value ('"' + $targetExe + '"')
}

$settingsPath = Join-Path $InstallDir 'settings.json'
try {
    if (Test-Path -LiteralPath $settingsPath) {
        $s = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        $s = [pscustomobject]@{ port=8765; secret='CHANGE-ME-9f4c2e'; checkIntervalSeconds=10; closeToTray=$true; autoStart=$false; defaultFullScreen=$true; defaultLockSeconds=30 }
    }
    $s | Add-Member -NotePropertyName autoStart -NotePropertyValue (-not $NoAutoStart) -Force
    [IO.File]::WriteAllText($settingsPath, ($s | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding($true)))
} catch { Log ('Предупреждение: не удалось обновить autoStart в settings.json: ' + $_.Exception.Message) }

if ($NoAutoStart) { Log 'Автозапуск выключен (-NoAutoStart)' } else { Log "Автозапуск включён для текущего пользователя: $targetExe" }
if (-not $NoStart) {
    Start-Process -FilePath $targetExe -WorkingDirectory $InstallDir
    Log 'LANPager запущен'
}
Log '=== Установка завершена ==='
Write-Host "Папка программы: $InstallDir"
Write-Host "Журнал: $logPath"
