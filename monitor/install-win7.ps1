#Requires -Version 2.0
<#
    Установка LANPager Monitor на Windows 7 (Windows PowerShell 2.0; без ConvertFrom-Json).
    Устанавливает в профиль текущего пользователя, добавляет HKCU Run. Администратор не нужен.

        install-win7.cmd
        install-win7.cmd -NoStart
        install-win7.cmd -NoAutoStart
        install-win7.cmd -InstallDir D:\Apps\LANPager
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
if ($RunKeyPath) { $runKeyPath = $RunKeyPath } else { $runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' }
$logPath = Join-Path $env:TEMP 'LANPager-monitor-install-win7.log'
function Log([string]$s) {
    Write-Host $s
    try { [IO.File]::AppendAllText($logPath, ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $s + "`r`n"), (New-Object Text.UTF8Encoding($true))) } catch { }
}

Log '=== LANPager Monitor: установка для Windows 7 ==='
Log ('PowerShell: ' + $PSVersionTable.PSVersion + '; OS: ' + [Environment]::OSVersion.Version)
if (-not (Test-Path $sourceExe)) { throw ('Не найден исполняемый файл: ' + $sourceExe) }
$InstallDir = [IO.Path]::GetFullPath($InstallDir)
$targetExe = Join-Path $InstallDir 'LANPager.exe'
$sourceFull = [IO.Path]::GetFullPath($sourceDir).TrimEnd('\')
$same = $sourceFull.Equals($InstallDir.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)

# Не перезаписываем исполняемый файл, если эта же установленная копия работает.
if (Test-Path $targetExe) {
    $procs = @()
    try { $procs = @(Get-WmiObject Win32_Process -Filter "Name='LANPager.exe'" | Where-Object { $_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath).Equals($targetExe,[StringComparison]::OrdinalIgnoreCase) }) } catch { }
    if ($procs.Count -gt 0) {
        if (-not $Update) { throw ('LANPager запущен из ' + $InstallDir + '. Выйдите через значок в трее → Выход и повторите (или запустите с -Update).') }
        foreach ($proc in $procs) { Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue; Log ('Остановлен LANPager (PID ' + $proc.ProcessId + ') для обновления') }
        Start-Sleep -Milliseconds 800
    }
}

if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null }
if (Test-Path (Join-Path $InstallDir 'LANPager.exe')) { Copy-Item (Join-Path $InstallDir 'LANPager.exe') (Join-Path $InstallDir 'LANPager.exe.bak') -Force -ErrorAction SilentlyContinue }
foreach ($name in @('LANPager.exe','LANPager.ico','send.ps1')) {
    $src = Join-Path $sourceDir $name
    if (Test-Path $src) {
        $dst = Join-Path $InstallDir $name
        if (-not ($same -and $src.Equals($dst,[StringComparison]::OrdinalIgnoreCase))) { Copy-Item $src $dst -Force; Log ('Скопирован: ' + $name) }
    }
}
foreach ($name in @('settings.json','schedule.json')) {
    $src = Join-Path $sourceDir $name; $dst = Join-Path $InstallDir $name
    if (-not (Test-Path $dst) -and (Test-Path $src) -and -not ($same -and $src.Equals($dst,[StringComparison]::OrdinalIgnoreCase))) {
        Copy-Item $src $dst -Force; Log ('Перенесены данные: ' + $name)
    }
}

# Обновляем только autoStart регулярным выражением: Windows PowerShell 2.0 не имеет ConvertFrom-Json.
if ($NoAutoStart) {
    Remove-ItemProperty -Path $runKeyPath -Name 'LANPager' -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
    $auto = $false
} else {
    if (-not (Test-Path $runKeyPath)) { New-Item -Path $runKeyPath -Force | Out-Null }
    Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $runKeyPath -Name 'LANPager' -Value ('"' + $targetExe + '"')
    $auto = $true
}
$settings = Join-Path $InstallDir 'settings.json'
try {
    if (Test-Path $settings) {
        $json = [IO.File]::ReadAllText($settings, [Text.Encoding]::UTF8)
    } else {
        $json = '{"port":8765,"secret":"CHANGE-ME-9f4c2e","checkIntervalSeconds":10,"closeToTray":true,"defaultFullScreen":true,"defaultLockSeconds":30}'
    }
    if ($json -match '"autoStart"\s*:\s*(true|false)') {
        $replacement = '"autoStart":' + $auto.ToString().ToLowerInvariant()
        $json = [regex]::Replace($json, '"autoStart"\s*:\s*(true|false)', $replacement, 1)
    } else {
        $trim = $json.Trim()
        if ($trim -eq '{}' -or $trim.Length -eq 0) { $json = '{"autoStart":' + $auto.ToString().ToLowerInvariant() + '}' }
        else { $json = [regex]::Replace($json, '\}\s*$', ',"autoStart":' + $auto.ToString().ToLowerInvariant() + '}') }
    }
    [IO.File]::WriteAllText($settings, $json, (New-Object Text.UTF8Encoding($true)))
} catch { Log ('Предупреждение: не удалось обновить settings.json: ' + $_.Exception.Message) }

if ($NoAutoStart) { Log 'Автозапуск выключен (-NoAutoStart)' } else { Log ('Автозапуск включён для текущего пользователя: ' + $targetExe) }
if (-not $NoStart) {
    $other = @(Get-Process -Name 'LANPager' -ErrorAction SilentlyContinue)
    if ($other.Count -gt 0) { Log 'LANPager уже работает; второй экземпляр не запускаю. Новая копия запустится при следующем входе.' }
    else { Start-Process -FilePath $targetExe -WorkingDirectory $InstallDir; Log 'LANPager запущен' }
}
Log '=== Установка завершена ==='
Write-Host ('Папка программы: ' + $InstallDir)
Write-Host ('Журнал: ' + $logPath)
