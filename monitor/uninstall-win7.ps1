#Requires -Version 2.0
<#
    Удаление LANPager Monitor для Windows 7 (PowerShell 2.0, текущий пользователь).
        uninstall-win7.cmd
        .\uninstall-win7.ps1 -KeepFiles
        .\uninstall-win7.ps1 -Force
#>
param(
    [string] $InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\LANPager'),
    [switch] $KeepFiles,
    [switch] $Force
)
$ErrorActionPreference = 'Stop'
$runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$InstallDir = [IO.Path]::GetFullPath($InstallDir)
if (-not $Force) {
    $what = if ($KeepFiles) { 'Отключить автозапуск LANPager? Файлы и расписание останутся.' } else { 'Отключить автозапуск и удалить LANPager вместе с настройками и расписанием?' }
    $answer = Read-Host ($what + ' (y/n)')
    if ($answer -notmatch '^(y|Y|д|Д)$') { Write-Host 'Отменено — изменений нет.'; exit 3 }
}
$exe = Join-Path $InstallDir 'LANPager.exe'
try {
    $running = @(Get-WmiObject Win32_Process -Filter "Name='LANPager.exe'" | Where-Object { $_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath).Equals($exe,[StringComparison]::OrdinalIgnoreCase) })
} catch { $running = @() }
if ($running.Count -gt 0) {
    Write-Host 'LANPager запущен. Выйдите через значок в трее → Выход и повторите удаление.' -ForegroundColor Yellow
    exit 1
}
Remove-ItemProperty -Path $runKeyPath -Name 'LANPager' -ErrorAction SilentlyContinue
Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
Write-Host 'Автозапуск отключён.'
if (-not $KeepFiles -and (Test-Path $InstallDir)) { Remove-Item $InstallDir -Recurse -Force; Write-Host ('Удалена папка ' + $InstallDir) }
elseif ($KeepFiles) { Write-Host ('Файлы оставлены: ' + $InstallDir) }
Write-Host 'LANPager удалён.' -ForegroundColor Green
