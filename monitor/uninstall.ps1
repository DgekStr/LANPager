#Requires -Version 3.0
<#
    Удаление установленной копии LANPager для текущего пользователя.
        uninstall.cmd
        .\uninstall.ps1 -KeepFiles   # только отключить автозапуск, оставить расписание и файлы
        .\uninstall.ps1 -Force      # без вопроса подтверждения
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
    Add-Type -AssemblyName System.Windows.Forms
    $what = if ($KeepFiles) { 'Отключить автозапуск LANPager и оставить файлы/расписание?' } else { 'Отключить автозапуск и удалить LANPager вместе с локальными настройками и расписанием?' }
    $r = [System.Windows.Forms.MessageBox]::Show($what, 'LANPager — удаление', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question, [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
    if ($r -ne [System.Windows.Forms.DialogResult]::Yes) { Write-Host 'Отменено — изменений нет.'; exit 3 }
}

Remove-ItemProperty -Path $runKeyPath -Name 'LANPager' -ErrorAction SilentlyContinue
Remove-ItemProperty -Path $runKeyPath -Name 'RemoteMsgMonitor' -ErrorAction SilentlyContinue
Write-Host 'Автозапуск LANPager отключён.'

if (-not $KeepFiles -and (Test-Path -LiteralPath $InstallDir)) {
    $exe = Join-Path $InstallDir 'LANPager.exe'
    $running = @()
    try { $running = @(Get-CimInstance Win32_Process -Filter "Name='LANPager.exe'" -ErrorAction Stop | Where-Object { $_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath).Equals($exe,[StringComparison]::OrdinalIgnoreCase) }) }
    catch { try { $running = @(Get-WmiObject Win32_Process -Filter "Name='LANPager.exe'" | Where-Object { $_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath).Equals($exe,[StringComparison]::OrdinalIgnoreCase) }) } catch { } }
    if ($running.Count -gt 0) {
        Write-Host 'Закройте LANPager через значок в системном трее → Выход, затем повторите удаление.' -ForegroundColor Yellow
        exit 1
    }
    Remove-Item -LiteralPath $InstallDir -Recurse -Force
    Write-Host "Удалена папка $InstallDir"
} elseif ($KeepFiles) { Write-Host "Файлы оставлены: $InstallDir" }
Write-Host 'LANPager удалён.' -ForegroundColor Green
